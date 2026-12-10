import CoralKit
import CoralParts
import Observation
import XCTest
@testable import CoralTerminal

/// P2.8 (docs/36 §7.3, §8.3): when a view's `data` commands run. A clock of the test's own stands in
/// for time, so ten minutes of a board pass in a moment; the command is a stand-in too (the broker's own checks are
/// `PartsLiveDataTests`).
@MainActor
final class ModDataFeedTests: XCTestCase {
    private var feed: ModDataFeed!
    private var clock: Double = 0
    private var end: Double = 600
    private var ended = false
    private var runs: [Double] = []
    private var reply: Result<CommandReply, BrokerRefusal> = .success(.output(stdout: Data("[]".utf8), stderr: Data(), exitCode: 0))
    private let target = ModDataFeed.Target(mod: "board", project: "p1")

    override func setUp() async throws {
        feed = ModDataFeed()
        clock = 0
        end = 600
        ended = false
        runs = []
        feed.now = { [unowned self] in Date(timeIntervalSince1970: clock) }
        feed.random = { _ in 0 }
        feed.sleep = { [unowned self] seconds in
            guard clock + seconds < end else {
                ended = true
                throw CancellationError()
            }
            clock += seconds
            await Task.yield()
        }
        feed.run = { [unowned self] _, _ in
            runs.append(clock)
            return reply
        }
    }

    private func manifest(every: String? = "60s", granted: Bool = false) throws -> PartManifest {
        let every = (every.map { #", "every": "\#($0)""# } ?? "") + (granted ? #", "scope": "granted""# : "")
        return try PartManifest.read(Data(#"""
        { "id": "board", "name": "B", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [
          { "argv": ["gh", "pr", "list"]\#(every) }, { "argv": ["git", "log"]\#(every) }, { "argv": ["gh", "pr", "merge"] } ] } }
        """#.utf8))
    }

    private func spec(_ manifest: PartManifest, _ json: String = #"{ "prs": { "run": "gh pr list", "parse": "json" } }"#) {
        feed.setSpec("board", ModData.read(json), manifest: manifest)
    }

    /// Until `done` holds; a failure after two seconds.
    private func until(file: StaticString = #filePath, line: UInt = #line, _ done: () -> Bool) async {
        for _ in 0..<1_000 where !done() { try? await Task.sleep(for: .milliseconds(2)) }
        if !done() { XCTFail("timed out waiting", file: file, line: line) }
    }

    /// Lets what the main actor has queued (an observed change, a loop's next step) run, without a clock.
    private func drain() async {
        for _ in 0..<50 { await Task.yield() }
    }

    /// Until the clock reached `end`, or nothing more will run on its own.
    private func waitForTheClock(file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<2_000 where !ended && feed.isTicking {
            try? await Task.sleep(for: .milliseconds(2))
        }
        await feed.settle()
    }

    func testItRunsOnShowThenOnItsEveryNeverUnderTheFloor() async throws {
        spec(try manifest())
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(runs, stride(from: 0.0, to: 600, by: 60).map { $0 }, "once when it shows, then every 60 s")
        XCTAssertEqual(feed.values(target)["prs"], .array([]))
        XCTAssertEqual(feed.values(target)["runs"]?["prs"]?["loading"], .bool(false))

        // A manifest that says less than the floor (the check refuses it, but the feed doesn't lean on that) still
        // waits the floor between runs.
        var fast = try manifest()
        fast.powers.runs[0].every = 1
        runs = []
        clock = 0
        ended = false
        feed.update(active: [])
        feed.forget("board")
        spec(fast)
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(runs.count, 60)
        XCTAssertTrue(zip(runs, runs.dropFirst()).allSatisfy { $1 - $0 >= Double(PartManifest.everyFloor) })
    }

    func testSomeOfEveryIsAddedAtRandomNeverTaken() async throws {
        feed.random = { $0.upperBound }
        spec(try manifest())
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(runs, stride(from: 0.0, to: 600, by: 66).map { $0 })
    }

    func testNothingRunsOffScreenOrWhileTheMacSleeps() async throws {
        spec(try manifest())
        // Not on screen: no clock at all.
        feed.update(active: [])
        await drain()
        XCTAssertFalse(feed.isTicking)
        XCTAssertEqual(runs, [])
        // Asleep: nothing; awake: what came due.
        feed.setAsleep(true)
        feed.update(active: [target])
        await drain()
        XCTAssertFalse(feed.isTicking)
        XCTAssertEqual(runs, [])
        XCTAssertFalse(feed.refresh(target), "a refresh runs nothing while the Mac sleeps")
        feed.setAsleep(false)
        end = 130
        await waitForTheClock()
        XCTAssertEqual(runs, [0, 60, 120])
        // Off screen again: the clock may run on, nothing does.
        feed.update(active: [])
        end = 10_000
        ended = false
        await drain()
        XCTAssertFalse(feed.isTicking)
        XCTAssertEqual(runs, [0, 60, 120])
        XCTAssertFalse(feed.refresh(target), "a refresh of a view that isn't on screen runs nothing")
    }

    func testFailuresWaitLongerEachTime() async throws {
        reply = .success(.output(stdout: Data(), stderr: Data("gh: not logged in\nmore".utf8), exitCode: 4))
        spec(try manifest())
        end = 900
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(runs, [0, 120, 360, 840], "60 s doubled after each failure")
        XCTAssertEqual(feed.values(target)["runs"]?["prs"]?["error"], .string("exit 4: gh: not logged in"))
        XCTAssertEqual(feed.values(target)["runs"]?["prs"]?["code"], .number(4))
        XCTAssertEqual(feed.values(target)["runs"]?["prs"]?["stderr"], .string("gh: not logged in\nmore"))
        XCTAssertEqual(feed.values(target)["prs"], .null, "a failed run keeps the last data")
    }

    func testARefusalIsNotAskedAgainOnAClock() async throws {
        reply = .failure(BrokerRefusal("\"gh pr list\" is not a command under powers.runs"))
        spec(try manifest())
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(runs, [0])
        XCTAssertEqual(feed.values(target)["runs"]?["prs"]?["error"], .string("\"gh pr list\" is not a command under powers.runs"))
        // A refresh asks once more (after the floor); another within the gap asks nothing.
        ended = false
        end = clock + Double(PartManifest.everyFloor) + 1
        XCTAssertTrue(feed.refresh(target, key: "prs"))
        XCTAssertFalse(feed.refresh(target, key: "prs"))
        XCTAssertFalse(feed.refresh(target, key: "nothing-by-that-name"))
        await waitForTheClock()
        XCTAssertEqual(runs.count, 2)

        // A refusal the broker says may pass (two runs already) is tried again, later each time.
        reply = .failure(BrokerRefusal("2 of its commands run already", counts: false, retryable: true))
        runs = []
        clock = 0
        end = 900
        ended = false
        feed.update(active: [])
        feed.forget("board")
        spec(try manifest())
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(runs, [0, 120, 360, 840])

        // A refusal for good waits for a new yes: then it runs again at once.
        reply = .failure(BrokerRefusal("the mod's powers changed since your yes, so it asks again", counts: false))
        runs = []
        clock = 0
        end = 900
        ended = false
        feed.update(active: [])
        feed.forget("board")
        spec(try manifest())
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(runs, [0])
        reply = .success(.output(stdout: Data("[]".utf8), stderr: Data(), exitCode: 0))
        ended = false
        end = clock + Double(PartManifest.everyFloor) + 1
        feed.clearRefusals()
        await waitForTheClock()
        XCTAssertEqual(runs, [0, Double(PartManifest.everyFloor)], "a new yes runs it again as soon as the floor allows")
        XCTAssertEqual(feed.values(target)["runs"]?["prs"]?["error"], .null)
    }

    /// A data entry runs with no press, so only a command with `every` (which the card shows) feeds data: one only a
    /// button runs (`gh pr merge`), or one no command matches, is dropped with a reason and never runs.
    func testOnlyACommandThatRepeatsFeedsData() async throws {
        let dropped = feed.setSpec("board", ModData.read(#"{ "merge": { "run": "gh pr merge" }, "nope": { "run": "gh issue list" }, "gh": { "run": "gh pr" } }"#),
                                   manifest: try manifest())
        XCTAssertEqual(dropped, ["data.gh: \"gh pr\" names 2 commands under powers.runs",
                                 "data.merge: \"gh pr merge\": data runs only a command with every in mod.json",
                                 "data.nope: \"gh issue list\" is not a command under powers.runs; it declares \"gh pr list\", \"git log\", \"gh pr merge\""])
        XCTAssertFalse(feed.hasRuns("board"))
        feed.update(active: [target])
        await drain()
        XCTAssertFalse(feed.isTicking)
        XCTAssertEqual(runs, [])
        XCTAssertEqual(feed.values(target), [:])
        // With every, but the manifest a command with none: dropped too.
        XCTAssertEqual(feed.setSpec("board", ModData.read(#"{ "prs": { "run": "gh pr list" } }"#), manifest: try manifest(every: nil)).count, 1)
        XCTAssertFalse(feed.hasRuns("board"))
    }

    /// A refresh while a run waits its turn (behind another project's) runs it once, not once per refresh.
    func testARefreshWhileWaitingItsTurnRunsOnce() async throws {
        end = 0  // each clock stops after its first run
        spec(try manifest())
        let other = ModDataFeed.Target(mod: "board", project: "p2")
        var waiting: [CheckedContinuation<Void, Never>] = []
        var calls: [String] = []
        feed.run = { target, _ in
            calls.append(target.project)
            if target.project == "p1" { await withCheckedContinuation { waiting.append($0) } }
            return .success(.output(stdout: Data("[]".utf8), stderr: Data(), exitCode: 0))
        }
        feed.update(active: [target])
        await until { !waiting.isEmpty }
        // p2's loop now waits its turn behind p1's run, and is woken by a refresh.
        feed.update(active: [target, other])
        await until { feed.waiting("board") == 1 }
        XCTAssertTrue(feed.refresh(other))
        waiting.removeFirst().resume()
        await until { calls.count >= 2 && !feed.isTicking }
        await feed.settle()
        XCTAssertEqual(calls, ["p1", "p2"], "p2 ran once")
        feed.update(active: [])
    }

    /// A refresh while one entry's run is on its way: the run ends, the loop plans again, and each entry runs; nothing
    /// passes the turn back and forth, and it settles.
    func testARefreshWhileARunIsOnItsWayDoesNotBounce() async throws {
        end = Double(PartManifest.everyFloor) + 1  // the refreshed run comes after the floor; then each clock stops
        spec(try manifest(), #"{ "a": { "run": "gh pr list" }, "b": { "run": "git log" } }"#)
        var hold: CheckedContinuation<Void, Never>?
        var calls: [String] = []
        feed.run = { _, request in
            calls.append(request.run)
            if calls.count == 1 { await withCheckedContinuation { hold = $0 } }
            return .success(.output(stdout: Data(), stderr: Data(), exitCode: 0))
        }
        feed.update(active: [target])
        await until { hold != nil }
        XCTAssertEqual(calls, ["gh pr list"])
        // Woken while "a" runs: it plans again when that run ends.
        XCTAssertTrue(feed.refresh(target, key: "a"))
        hold?.resume()
        await until { calls.count >= 3 && !feed.isTicking }
        await feed.settle()
        XCTAssertEqual(calls.sorted(), ["gh pr list", "gh pr list", "git log"], "b once, a again for the refresh")
        XCTAssertFalse(feed.isTicking, "settled: nothing is due on its own before the clock ends")
        XCTAssertEqual(feed.values(target)["runs"]?["a"]?["loading"], .bool(false))
        XCTAssertEqual(feed.values(target)["runs"]?["b"]?["loading"], .bool(false))
        feed.update(active: [])
    }

    /// Loops woken from two sources (a refresh, then a new yes) while one waits its turn behind another project's run:
    /// each entry runs once, and it settles.
    func testLoopsReplacedTwiceWhileWaitingTheirTurnSettle() async throws {
        end = 0  // each clock stops after what is due now
        spec(try manifest(), #"{ "a": { "run": "gh pr list" }, "b": { "run": "git log" } }"#)
        let other = ModDataFeed.Target(mod: "board", project: "p2")
        var hold: CheckedContinuation<Void, Never>?
        var calls: [String] = []
        feed.run = { target, request in
            calls.append(target.project + " " + request.run)
            if calls.count == 1 { await withCheckedContinuation { hold = $0 } }
            return .success(.output(stdout: Data(), stderr: Data(), exitCode: 0))
        }
        feed.update(active: [target])
        await until { hold != nil }
        // p2's loop waits its turn for "a" behind p1's run.
        feed.update(active: [target, other])
        await until { feed.waiting("board") == 1 }
        XCTAssertTrue(feed.refresh(other, key: "a"))
        feed.clearRefusals()
        hold?.resume()
        await until { calls.count >= 4 && !feed.isTicking }
        await feed.settle()
        XCTAssertEqual(calls.sorted(), ["p1 gh pr list", "p1 git log", "p2 gh pr list", "p2 git log"])
        XCTAssertFalse(feed.isTicking, "settled")
        for key in ["a", "b"] { XCTAssertEqual(feed.values(other)["runs"]?[key]?["loading"], .bool(false)) }
        feed.update(active: [])
    }

    /// A view refreshing on its clock never pushes its run to the back of the line: a loop woken while it waits its
    /// turn keeps its place, so the projects run in the order they asked.
    func testARefreshKeepsItsPlaceInLine() async throws {
        end = 0  // each clock stops after what is due now
        feed.limits.refreshGap = 0
        spec(try manifest())
        let p2 = ModDataFeed.Target(mod: "board", project: "p2"), p3 = ModDataFeed.Target(mod: "board", project: "p3")
        var hold: CheckedContinuation<Void, Never>?
        var calls: [String] = []
        feed.run = { target, _ in
            calls.append(target.project)
            if calls.count == 1 { await withCheckedContinuation { hold = $0 } }
            return .success(.output(stdout: Data("[]".utf8), stderr: Data(), exitCode: 0))
        }
        feed.update(active: [target])
        await until { hold != nil }
        feed.update(active: [target, p2])
        await until { feed.waiting("board") == 1 }
        feed.update(active: [target, p2, p3])
        await until { feed.waiting("board") == 2 }
        // p2 asks again and again while it waits, ahead of p3.
        for _ in 0..<5 { XCTAssertTrue(feed.refresh(p2)) }
        await drain()
        XCTAssertEqual(feed.waiting("board"), 2)
        hold?.resume()
        await until { calls.count >= 3 && !feed.isTicking }
        await feed.settle()
        XCTAssertEqual(calls, ["p1", "p2", "p3"], "p2 kept its place")
        feed.update(active: [])
    }

    /// A mod trading a tab's job ids back and forth can't fetch logs back to back: when the tab last ran is kept across
    /// jobs, and a new job runs at once only after the floor.
    func testAJobFlipWaitsTheFloor() async throws {
        let tabs = Tabs()
        tabs.list = [ModDataFeed.Tab(id: "t1", agent: true, branch: "main", name: "Claude 1")]
        feed.tabs = { _ in tabs.list }
        let jobManifest = try PartManifest.read(Data(#"""
        { "id": "board", "name": "B", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [
          { "argv": ["gh", "run", "view", "--job", "{job:int 0..9007199254740991}", "--log-failed"], "every": "1h", "cwd": "tab" } ] } }
        """#.utf8))
        feed.setSpec("board", ModData.read(#"{ "logs": { "run": "gh run view", "parse": "text", "each": "agents", "values": { "job": "$job" } } }"#),
                     manifest: jobManifest)
        var jobs: [String] = []
        feed.run = { [unowned self] _, request in
            runs.append(clock)
            jobs.append(request.values["job"] ?? "?")
            return .success(.output(stdout: Data("log".utf8), stderr: Data(), exitCode: 0))
        }
        end = 30
        feed.update(active: [target])
        feed.setJobs(target, ["t1": "1"])
        await until { runs.count == 1 && !feed.isTicking }
        await feed.settle()
        XCTAssertEqual(runs, [0])
        // Flipped, flipped back, dropped and set again, all at once: one run, when the floor ends.
        ended = false
        feed.setJobs(target, ["t1": "2"])
        feed.setJobs(target, ["t1": "1"])
        feed.setJobs(target, [:])
        feed.setJobs(target, ["t1": "2"])
        XCTAssertEqual(feed.jobLogs(target).count, 0, "the old job's log is gone at once")
        await waitForTheClock()
        XCTAssertEqual(runs, [0, Double(PartManifest.everyFloor)])
        XCTAssertEqual(jobs, ["1", "2"])
        feed.update(active: [])
    }

    /// A yes taken back: what any entry gave (not only a granted one) shows no more, and the next sync drops it; its
    /// clock stays, so a yes given again runs nothing early. A run on its way when it goes stores nothing.
    func testATakenBackYesDropsValuesButNotClocks() async throws {
        reply = .success(.output(stdout: Data("[1]".utf8), stderr: Data(), exitCode: 0))
        spec(try manifest())
        end = 1
        var holds = true
        feed.grantHolds = { _ in holds }
        feed.yesGiven = { _ in holds }
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(feed.values(target)["prs"], .array([.number(1)]))
        holds = false
        XCTAssertEqual(feed.values(target)["prs"], .null, "hidden at once")
        feed.update(active: [])
        holds = true
        XCTAssertEqual(feed.values(target)["prs"], .null, "dropped by the sync, not only hidden")
        ended = false
        end = 30
        feed.update(active: [target])
        await until { !feed.isTicking }
        XCTAssertEqual(runs, [0], "given again within every: nothing ran early")
        feed.update(active: [])

        // Taken back while a run is on its way: what it gives is stored nowhere.
        let p2 = ModDataFeed.Target(mod: "board", project: "p2")
        var hold: CheckedContinuation<Void, Never>?
        feed.run = { _, _ in
            await withCheckedContinuation { hold = $0 }
            return .success(.output(stdout: Data("[2]".utf8), stderr: Data(), exitCode: 0))
        }
        ended = false
        feed.update(active: [p2])
        await until { hold != nil }
        holds = false
        hold?.resume()
        await feed.settle()
        await until { !feed.isTicking }
        holds = true
        XCTAssertEqual(feed.values(p2)["prs"], .null)
        feed.update(active: [])
    }

    /// Its window closed (or the mod paused) with the yes still given: what it gave is hidden, not dropped, and its
    /// clock kept; open again, it shows and runs nothing early.
    func testAClosedWindowHidesValuesAndKeepsClocks() async throws {
        reply = .success(.output(stdout: Data("[1]".utf8), stderr: Data(), exitCode: 0))
        spec(try manifest())
        end = 1
        var open = true
        feed.grantHolds = { _ in open }
        feed.update(active: [target])
        await waitForTheClock()
        open = false
        XCTAssertEqual(feed.values(target)["prs"], .null, "hidden while the window is closed")
        feed.update(active: [])
        open = true
        XCTAssertEqual(feed.values(target)["prs"], .array([.number(1)]), "kept")
        ended = false
        end = 30
        feed.update(active: [target])
        await until { !feed.isTicking }
        XCTAssertEqual(runs, [0], "open again within every: nothing ran early")
        feed.update(active: [])
    }

    /// A refresh never beats the floor after an entry's last run: it runs as soon as the floor allows.
    func testARefreshNeverBeatsTheFloor() async throws {
        spec(try manifest())
        end = 1
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(runs, [0])
        ended = false
        end = 30
        XCTAssertTrue(feed.refresh(target))
        await waitForTheClock()
        XCTAssertEqual(runs, [0, Double(PartManifest.everyFloor)])
        feed.update(active: [])
    }

    /// A new version that keeps an entry as it was keeps the answer its old version's run brings; one that changed the
    /// entry drops it, and its new entry runs for itself.
    func testANewVersionKeepsAnIdenticalEntrysRunOnly() async throws {
        end = 0
        spec(try manifest())
        var holds: [CheckedContinuation<Void, Never>] = []
        var calls = 0
        feed.run = { _, _ in
            calls += 1
            let n = calls
            await withCheckedContinuation { holds.append($0) }
            return .success(.output(stdout: Data("[\(n)]".utf8), stderr: Data(), exitCode: 0))
        }
        feed.update(active: [target])
        await until { holds.count == 1 }
        spec(try manifest())
        holds.removeFirst().resume()
        await feed.settle()
        await until { !feed.isTicking }
        XCTAssertEqual(feed.values(target)["prs"], .array([.number(1)]), "the same entry: its answer stands")
        XCTAssertEqual(calls, 1)

        // Changed while its run is on its way: that answer is for nobody.
        feed.update(active: [])
        feed.forget("board")
        spec(try manifest())
        feed.update(active: [target])
        await until { holds.count == 1 }
        spec(try manifest(), #"{ "prs": { "run": "gh pr list", "parse": "lines" } }"#)
        holds.removeFirst().resume()
        await until { holds.count == 1 && calls == 3 }
        XCTAssertEqual(feed.values(target)["prs"], .array([]), "the old entry's answer was dropped")
        holds.removeFirst().resume()
        await feed.settle()
        await until { !feed.isTicking }
        XCTAssertEqual(feed.values(target)["prs"], .array([.string("[3]")]))
        feed.update(active: [])
    }

    /// A mod forgotten while its run is on its way draws nothing more when the run ends.
    func testAForgottenModDrawsNothingMore() async throws {
        end = 0
        spec(try manifest())
        var hold: CheckedContinuation<Void, Never>?
        feed.run = { _, _ in
            await withCheckedContinuation { hold = $0 }
            return .success(.output(stdout: Data("[1]".utf8), stderr: Data(), exitCode: 0))
        }
        var drawn = 0
        feed.changed = { _ in drawn += 1 }
        feed.update(active: [target])
        await until { hold != nil }
        feed.forget("board")
        drawn = 0
        hold?.resume()
        await feed.settle()
        await drain()
        XCTAssertEqual(drawn, 0)
        XCTAssertNil(feed.versions[target])
        XCTAssertFalse(feed.isTicking)
    }

    func testOneModRunsOneDataCommandAtATime() async throws {
        end = 0  // each clock stops after its first run
        spec(try manifest(), #"{ "a": { "run": "gh pr list" }, "b": { "run": "git log" } }"#)
        var now = 0, most = 0
        var waiting: [CheckedContinuation<Void, Never>] = []
        feed.run = { _, _ in
            now += 1
            most = max(most, now)
            await withCheckedContinuation { waiting.append($0) }
            now -= 1
            return .success(.output(stdout: Data(), stderr: Data(), exitCode: 0))
        }
        // Two projects, two entries each: four runs want to start.
        feed.update(active: [target, ModDataFeed.Target(mod: "board", project: "p2")])
        for _ in 0..<4 {
            for _ in 0..<200 where waiting.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
            XCTAssertEqual(waiting.count, 1)
            waiting.removeFirst().resume()
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(most, 1)
        feed.update(active: [])
    }

    func testANewVersionKeepsWhatIsTheSameAndForgetsTheRest() async throws {
        reply = .success(.output(stdout: Data("[1]".utf8), stderr: Data(), exitCode: 0))
        spec(try manifest(), #"{ "a": { "run": "gh pr list", "parse": "json" }, "b": { "run": "git log", "parse": "json" } }"#)
        end = 1
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(feed.values(target)["a"], .array([.number(1)]))
        feed.update(active: [])
        spec(try manifest(), #"{ "a": { "run": "gh pr list", "parse": "json" }, "b": { "run": "git log", "parse": "text" } }"#)
        await feed.settle()
        XCTAssertEqual(feed.values(target)["a"], .array([.number(1)]))
        XCTAssertEqual(feed.values(target)["b"], .string(""), "changed: back to its placeholder until it runs")
        feed.forget("board")
        XCTAssertEqual(feed.values(target), [:])
        XCTAssertFalse(feed.active.contains(target))
    }

    // MARK: Per tab and across projects (docs/39 section 2.4, Lane A2; the user, 2026-11-14)

    @Observable
    final class Tabs {
        var list: [ModDataFeed.Tab] = []
    }

    private func perTab(_ entry: String = #"{ "prs": { "run": "gh pr list", "parse": "json", "each": "agents", "values": {} } }"#) throws -> Tabs {
        let tabs = Tabs()
        tabs.list = [ModDataFeed.Tab(id: "t1", agent: true, branch: "main", name: "Claude 1"),
                     ModDataFeed.Tab(id: "t2", agent: true, branch: "wt/fix", name: "Claude 2"),
                     ModDataFeed.Tab(id: "s1", agent: false, branch: "main", name: "zsh")]
        feed.tabs = { _ in tabs.list }
        spec(try manifest(), entry)
        return tabs
    }

    /// `each: "agents"` runs once per agent tab, each on the entry's own `every` and never under the floor, with the tab
    /// named in the request; its value is keyed by tab id, with each one's status under `runs.<key>.tabs`.
    func testEachRunsOncePerAgentTabOnItsEvery() async throws {
        _ = try perTab()
        var asked: [String?] = []
        feed.run = { [unowned self] _, request in
            runs.append(clock)
            asked.append(request.tab)
            return .success(.output(stdout: Data(#"{"n":\#(asked.count)}"#.utf8), stderr: Data(), exitCode: 0))
        }
        end = 125
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(runs, [0, 0, 60, 60, 120, 120], "two agent tabs, each every 60 s; never the Terminal")
        XCTAssertEqual(Set(asked.compactMap { $0 }), ["t1", "t2"])
        let values = feed.values(target)
        guard case .object(let byTab)? = values["prs"] else { return XCTFail("a map by tab") }
        XCTAssertEqual(Set(byTab.keys), ["t1", "t2"])
        XCTAssertNotNil(values["runs"]?["prs"]?["tabs"]?["t1"]?["updatedAt"]?.string)
        XCTAssertEqual(values["runs"]?["prs"]?["loading"], .bool(false))

        // `"tabs"` takes the Terminal too.
        feed.update(active: [])
        feed.forget("board")
        runs = []
        clock = 0
        ended = false
        end = 1
        _ = try perTab(#"{ "prs": { "run": "gh pr list", "parse": "json", "each": "tabs" } }"#)
        feed.run = { [unowned self] _, _ in runs.append(clock); return reply }
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(runs.count, 3)
    }

    /// A tab that closes is gone from the map at once and runs no more; a new one runs.
    func testEachDropsAClosedTab() async throws {
        let tabs = try perTab()
        end = 1
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(runs.count, 2)
        tabs.list.removeFirst()
        tabs.list.append(ModDataFeed.Tab(id: "t3", agent: true, branch: "dev", name: "Claude 3"))
        // The feed hears the change on its own (it observes the tabs it read), and plans t3 at once.
        for _ in 0..<500 where runs.count < 3 { try await Task.sleep(for: .milliseconds(2)) }
        await feed.settle()
        guard case .object(let byTab)? = feed.values(target)["prs"] else { return XCTFail("a map by tab") }
        XCTAssertEqual(Set(byTab.keys), ["t2", "t3"])
        XCTAssertNil(feed.values(target)["runs"]?["prs"]?["tabs"]?["t1"])
        XCTAssertEqual(runs.count, 3, "t3 ran once; t1 never again")
    }

    /// A `$branch` entry skips a tab with no branch: `null`, and nothing runs for it.
    func testEachSkipsATabWithNoBranch() async throws {
        let tabs = try perTab(#"{ "prs": { "run": "gh pr list", "parse": "json", "each": "agents", "values": { "b": "$branch" } } }"#)
        tabs.list[1] = ModDataFeed.Tab(id: "t2", agent: true, branch: "", name: "Claude 2")
        var branches: [String] = []
        feed.run = { [unowned self] _, request in runs.append(clock); branches.append(request.values["b"] ?? "?"); return reply }
        end = 1
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(branches, ["main"])
        XCTAssertEqual(feed.values(target)["prs"]?["t2"], .null)
    }

    /// `scope: "granted"` runs in every project with a yes while the mod shows in one of them, and a copy sees exactly
    /// those projects; a project whose yes is taken back leaves at once, with what it gave. Never one without a yes.
    func testGrantedRunsInEveryProjectWithAYesAndNoOther() async throws {
        // Only a command whose mod.json says so may run in every project.
        let refused = feed.setSpec("board", ModData.read(#"{ "all": { "run": "gh pr list", "scope": "granted" } }"#), manifest: try manifest())
        XCTAssertTrue(refused.first?.contains("only when its command says \"scope\": \"granted\"") == true)
        spec(try manifest(granted: true), #"{ "all": { "run": "gh pr list", "parse": "json", "scope": "granted" }, "mine": { "run": "git log", "parse": "lines" } }"#)
        var where_: [String] = []
        var everyProject: [Bool] = []
        feed.run = { [unowned self] target, request in
            runs.append(clock)
            where_.append(target.project + " " + request.run)
            everyProject.append(request.everyProject)
            return .success(.output(stdout: Data(#""\#(target.project)""#.utf8), stderr: Data(), exitCode: 0))
        }
        let p2 = ModDataFeed.Target(mod: "board", project: "p2"), p3 = ModDataFeed.Target(mod: "board", project: "p3")
        end = 1
        // Granted in p1 and p2 (not p3); shown in p1.
        feed.update(active: [target], granted: [target, p2])
        await waitForTheClock()
        XCTAssertEqual(Set(where_), ["p1 gh pr list", "p2 gh pr list", "p1 git log"], "the granted entry in each project with a yes; the other only here")
        XCTAssertEqual(feed.values(target)["all"], .object(["p1": .string("p1"), "p2": .string("p2")]))
        XCTAssertEqual(everyProject.filter { $0 }.count, 2, "the broker is told which runs are every-project ones")
        XCTAssertNil(feed.values(target)["all"]?["p3"])
        XCTAssertNotNil(feed.values(target)["runs"]?["all"]?["projects"]?["p2"])
        // The yes in p2 taken back: gone from the map at once, and nothing of p2's kept.
        let before = feed.versions[target] ?? 0
        feed.update(active: [target], granted: [target])
        XCTAssertEqual(feed.values(target)["all"], .object(["p1": .string("p1")]))
        XCTAssertNil(feed.values(target)["runs"]?["all"]?["projects"]?["p2"])
        XCTAssertGreaterThan(feed.versions[target] ?? 0, before, "the copy draws again")
        // A yes taken back counts before the next update: hidden at once (`grantHolds`).
        feed.update(active: [target], granted: [target, p2])
        var holds = true
        feed.grantHolds = { $0.project != "p2" || holds }
        holds = false
        XCTAssertNil(feed.values(target)["all"]?["p2"])
        // The copy's own project without its yes: the map shows nothing, whatever the other projects hold.
        feed.grantHolds = { $0.project != "p1" }
        XCTAssertEqual(feed.values(target)["all"], .object([:]))
        feed.grantHolds = { _ in true }
        // Shown nowhere: nothing granted runs, even with yeses.
        feed.update(active: [], granted: [target, p2, p3])
        XCTAssertTrue(feed.granted.isEmpty)
        XCTAssertFalse(feed.isTicking)
    }


    /// A tab's title or status changing plans nothing; its branch changing starts its run over at once.
    func testOnlyARealTabChangePlansAgain() async throws {
        let tabs = try perTab()
        end = 1
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertEqual(runs.count, 2)
        _ = feed.values(target)
        let version = feed.versions[target]
        tabs.list = tabs.list
        await drain()
        XCTAssertEqual(feed.versions[target], version, "the same tabs: nothing drawn, nothing run")
        ended = false
        end = 30
        tabs.list[0] = ModDataFeed.Tab(id: "t1", agent: true, branch: "wt/other", name: "Claude 1")
        await until { runs.count >= 3 }
        await waitForTheClock()
        XCTAssertEqual(runs, [0, 0, Double(PartManifest.everyFloor)], "t1 on another branch ran again as soon as its floor allowed")
    }

    /// A keyed entry's whole map is held to one value's cap: past it, the rest are null and the entry says truncated.
    func testAKeyedMapIsCappedAsOneValue() async throws {
        let big = "\"" + String(repeating: "x", count: ModData.valueBytes / 2 + 10) + "\""
        reply = .success(.output(stdout: Data(big.utf8), stderr: Data(), exitCode: 0))
        _ = try perTab()
        end = 1
        feed.update(active: [target])
        await waitForTheClock()
        let values = feed.values(target)
        guard case .object(let byTab)? = values["prs"] else { return XCTFail("a map") }
        XCTAssertEqual(byTab.values.filter { $0 != .null }.count, 1)
        XCTAssertEqual(values["runs"]?["prs"]?["truncated"], .bool(true))
    }


    /// Hidden and shown again: a granted entry keeps what it gave and its clock, so nothing runs early; a yes taken
    /// back is what wipes it. A tab change while hidden wipes nothing.
    func testHidingKeepsValuesAndClocks() async throws {
        spec(try manifest(granted: true), #"{ "all": { "run": "gh pr list", "parse": "json", "scope": "granted" } }"#)
        reply = .success(.output(stdout: Data("[7]".utf8), stderr: Data(), exitCode: 0))
        let p2 = ModDataFeed.Target(mod: "board", project: "p2")
        end = 1
        feed.update(active: [target], granted: [target, p2])
        await waitForTheClock()
        XCTAssertEqual(runs.count, 2)
        feed.update(active: [], granted: [target, p2])
        feed.update(active: [target], granted: [target, p2])
        try await Task.sleep(for: .milliseconds(30))
        await feed.settle()
        XCTAssertEqual(runs.count, 2, "shown again within every: nothing ran early")
        XCTAssertEqual(feed.values(target)["all"]?["p2"], .array([.number(7)]))
        // Taken back while hidden: gone.
        feed.update(active: [], granted: [target, p2])
        feed.grantHolds = { $0.project != "p2" }
        feed.update(active: [target], granted: [target])
        XCTAssertNil(feed.values(target)["all"]?["p2"])
    }

    func testATabChangeWhileHiddenWipesNothing() async throws {
        let tabs = try perTab()
        end = 1
        feed.update(active: [target])
        await waitForTheClock()
        XCTAssertNotEqual(feed.values(target)["prs"]?["t1"], .null)
        feed.update(active: [])
        tabs.list.append(ModDataFeed.Tab(id: "t9", agent: true, branch: "x", name: "Claude 9"))
        await drain()
        feed.update(active: [target])
        XCTAssertNotEqual(feed.values(target)["prs"]?["t1"], .null, "t1 kept what it showed")
    }

    /// A tab's branch changing while its run is on its way: what that run gives is for the old branch, and dropped.
    func testABranchChangeWhileLoadingDropsTheOldValue() async throws {
        let tabs = try perTab(#"{ "prs": { "run": "gh pr list", "parse": "json", "each": "agents", "values": { "b": "$branch" } } }"#)
        tabs.list = [ModDataFeed.Tab(id: "t1", agent: true, branch: "main", name: "Claude 1")]
        var hold: CheckedContinuation<Void, Never>?
        var asked: [String] = []
        feed.run = { [unowned self] _, request in
            asked.append(request.values["b"] ?? "")
            if asked.count == 1 { await withCheckedContinuation { hold = $0 } }
            runs.append(clock)
            return .success(.output(stdout: Data("\"\(request.values["b"] ?? "")\"".utf8), stderr: Data(), exitCode: 0))
        }
        end = 30
        feed.update(active: [target])
        await until { hold != nil }
        tabs.list = [ModDataFeed.Tab(id: "t1", agent: true, branch: "dev", name: "Claude 1")]
        await drain()
        hold?.resume()
        await until { asked.count >= 2 }
        await feed.settle()
        XCTAssertEqual(asked, ["main", "dev"])
        XCTAssertEqual(feed.values(target)["prs"]?["t1"], .string("dev"), "never main's answer under the dev branch")
    }

    /// A refresh's whole fan-out counts against the mod's budget; a granted entry runs in 32 projects at most.
    func testRefreshFanOutIsBudgetedAndGrantedIsCapped() async throws {
        spec(try manifest(granted: true), #"{ "all": { "run": "gh pr list", "parse": "json", "scope": "granted" } }"#)
        let many = Set((0..<40).map { ModDataFeed.Target(mod: "board", project: String(format: "p%02d", $0)) } + [target])
        end = 1
        feed.update(active: [target], granted: many)
        XCTAssertEqual(feed.granted.count, 32)
        await waitForTheClock()
        feed.limits.refreshGap = 0
        feed.limits.refreshParts = 40
        XCTAssertTrue(feed.refresh(target))
        XCTAssertFalse(feed.refresh(target), "32 parts spent; 32 more would pass the budget of 40")
        await feed.settle()
    }

    /// A keyed entry keeps nothing past its whole cap: the part that would pass it holds no value.
    func testAKeyedPartPastTheCapIsNotKept() async throws {
        let big = "\"" + String(repeating: "y", count: ModData.valueBytes / 2 + 10) + "\""
        reply = .success(.output(stdout: Data(big.utf8), stderr: Data(), exitCode: 0))
        _ = try perTab()
        end = 1
        feed.update(active: [target])
        await waitForTheClock()
        let statuses = feed.values(target)["runs"]?["prs"]?["tabs"]
        let errors = ["t1", "t2"].compactMap { statuses?[$0]?["error"]?.string }
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(errors[0].contains("is over"))
    }

}
