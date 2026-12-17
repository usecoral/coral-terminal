import CoralCrash
import XCTest
@testable import CoralTerminal

/// When the "Rate Coral Terminal" card shows (Figma RV1, RV2): `RatingSchedule` alone, no window.
final class RatingScheduleTests: XCTestCase {
    private let day: TimeInterval = 24 * 3600
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let v1 = AppVersion(version: "0.2.15", build: 39)
    private let v2 = AppVersion(version: "0.2.16", build: 40)

    /// Installed with `v1` at `start`, updated to `v2` `after` days later.
    private func updated(after days: Double, _ change: (inout RatingSchedule) -> Void = { _ in })
        -> (RatingSchedule, RatingSchedule.Launch, Date) {
        var s = RatingSchedule()
        _ = s.launch(v1, now: start)
        s.quit()
        change(&s)
        let now = start.addingTimeInterval(days * day)
        let launch = s.launch(v2, now: now)
        return (s, launch, now)
    }

    private func since(_ launch: RatingSchedule.Launch) -> Date? {
        guard case .updated(_, let previousSince) = launch else { return nil }
        return previousSince
    }

    func testFirstLaunchOnlyNotesTheInstall() {
        var s = RatingSchedule()
        XCTAssertEqual(s.launch(v2, now: start), .first)
        XCTAssertEqual(s.installedAt, start)
        XCTAssertEqual(s.lastVersion, v2)
        XCTAssertEqual(s.launch(v2, now: start.addingTimeInterval(day)), .same, "the same version again shows nothing")
    }

    func testSomeoneFromBeforeTheCardGetsTheUpdateNotAFirstLaunch() {
        var s = RatingSchedule()
        let folderMade = start.addingTimeInterval(-30 * day)
        let launch = s.launch(v2, now: start, existingSince: folderMade)
        XCTAssertEqual(launch, .updated(from: v2, previousSince: folderMade))
        XCTAssertEqual(s.installedAt, folderMade, "they've used it since the folder was made")
        XCTAssertEqual(s.opening(.update(previousSince: since(launch)), now: start, whatsNewOn: true, crashed: false),
                       .whatsNew)
        XCTAssertEqual(s.launch(v2, now: start.addingTimeInterval(60), existingSince: folderMade), .same,
                       "only once: the version is noted now")
    }

    func testANewerVersionIsAnUpdateAndShowsWhatsNewOnce() {
        let (s0, launch, now) = updated(after: 10)
        var s = s0
        XCTAssertEqual(launch, .updated(from: v1, previousSince: start))
        XCTAssertEqual(s.opening(.update(previousSince: since(launch)), now: now, whatsNewOn: true, crashed: false), .whatsNew)
        XCTAssertEqual(s.launch(v2, now: now.addingTimeInterval(60)), .same, "the next launch of it doesn't show it again")
    }

    func testOnlyANewerBuildCounts() {
        var s = RatingSchedule()
        _ = s.launch(v2, now: start)
        XCTAssertEqual(s.launch(AppVersion(version: "0.2.16", build: 41), now: start + day),
                       .updated(from: v2, previousSince: start), "a higher build of the same version")
        XCTAssertEqual(s.launch(v1, now: start + 2 * day), .same, "going back is not an update")
        XCTAssertTrue(AppVersion(version: "0.2.10", build: 1) > AppVersion(version: "0.2.9", build: 99), "numbers, not text")
    }

    func testStarsWaitSevenDaysFromInstall() {
        let (early, launch, now) = updated(after: 6.9)
        XCTAssertFalse(early.asksAfterUpdate(now: now, previousSince: since(launch), crashed: false))
        let (late, launch2, now2) = updated(after: 7)
        XCTAssertTrue(late.asksAfterUpdate(now: now2, previousSince: since(launch2), crashed: false))
    }

    func testStarsAtMostOnceInSixtyDays() {
        let (s0, launch, now) = updated(after: 30) { $0.asked(now: self.start.addingTimeInterval(-40 * self.day)) }
        XCTAssertTrue(s0.asksAfterUpdate(now: now, previousSince: since(launch), crashed: false), "asked 70 days ago")
        var s = s0
        s.asked(now: now.addingTimeInterval(-59 * day))
        XCTAssertFalse(s.asksAfterUpdate(now: now, previousSince: since(launch), crashed: false))
        s.asked(now: now.addingTimeInterval(-60 * day))
        XCTAssertTrue(s.asksAfterUpdate(now: now, previousSince: since(launch), crashed: false))
    }

    func testDontAskAgainIsForever() {
        let (s0, launch, now) = updated(after: 400) { $0.stopAsking() }
        XCTAssertFalse(s0.asksAfterUpdate(now: now, previousSince: since(launch), crashed: false))
        XCTAssertEqual(s0.opening(.update(previousSince: since(launch)), now: now, whatsNewOn: false, crashed: false), nil)
        XCTAssertEqual(s0.opening(.update(previousSince: since(launch)), now: now, whatsNewOn: true, crashed: false), .whatsNew,
                       "What's new still shows; only the asking stops")
    }

    func testNoStarsAfterACrash() {
        // A crash asked about while the version before ran.
        let (s0, launch, now) = updated(after: 20) { $0.crashed(now: self.start.addingTimeInterval(5 * self.day)) }
        XCTAssertFalse(s0.asksAfterUpdate(now: now, previousSince: since(launch), crashed: false))
        // One from before that version started doesn't count.
        let (s1, launch1, now1) = updated(after: 20) { $0.crashed(now: self.start.addingTimeInterval(-1)) }
        XCTAssertTrue(s1.asksAfterUpdate(now: now1, previousSince: since(launch1), crashed: false))
        // One this launch knows of (waiting, or asked about).
        XCTAssertFalse(s1.asksAfterUpdate(now: now1, previousSince: since(launch1), crashed: true))
    }

    func testWhatsNewOffStillLetsTheStarsCome() {
        let (s, launch, now) = updated(after: 10)
        XCTAssertEqual(s.opening(.update(previousSince: since(launch)), now: now, whatsNewOn: false, crashed: false), .stars)
        let (young, launch2, now2) = updated(after: 2)
        XCTAssertNil(young.opening(.update(previousSince: since(launch2)), now: now2, whatsNewOn: false, crashed: false))
    }

    func testHelpOpensTheStarsWhateverTheSchedule() {
        var s = RatingSchedule()
        _ = s.launch(v2, now: start)
        s.stopAsking()
        s.asked(now: start)
        s.crashed(now: start)
        XCTAssertEqual(s.opening(.asked, now: start, whatsNewOn: false, crashed: true), .stars)
    }

    @MainActor
    func testStoreKeepsTheScheduleInItsDefaults() throws {
        let suite = "RatingScheduleTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let at = start, version = v2
        let store = RatingStore(defaults: defaults)
        store.update {
            _ = $0.launch(version, now: at)
            $0.asked(now: at)
            $0.stopAsking()
        }
        let again = RatingStore(defaults: defaults).schedule
        XCTAssertEqual(again.lastVersion, version)
        XCTAssertEqual(again.installedAt, at)
        XCTAssertEqual(again.lastAsked, at)
        XCTAssertTrue(again.neverAsk)
    }

    func testGoingBackKeepsTheMark() {
        var s = RatingSchedule()
        _ = s.launch(v2, now: start)
        XCTAssertEqual(s.launch(v1, now: start + day), .same)
        XCTAssertEqual(s.lastVersion, v2, "an older version doesn't become the mark")
        XCTAssertEqual(s.versionSince, start)
        XCTAssertEqual(s.launch(v2, now: start + 2 * day), .same, "back to the newer one is not a second update")
    }

    func testARunThatNeverQuitCountsAsACrash() {
        // Installed, ran, and the next launch finds the run never quit: no stars right after that update.
        let (crashed, launch, now) = updated(after: 20) { $0.running = true }
        XCTAssertEqual(crashed.lastCrash, now, "the run before never quit")
        XCTAssertFalse(crashed.asksAfterUpdate(now: now, previousSince: since(launch), crashed: false))
        // The same, with the run quitting as it should.
        let (clean, launch2, now2) = updated(after: 20)
        XCTAssertNil(clean.lastCrash)
        XCTAssertTrue(clean.asksAfterUpdate(now: now2, previousSince: since(launch2), crashed: false))
    }

    // MARK: The card's rating

    @MainActor
    func testAChangedRetryIsANewRatingAndAnUnchangedOneIsNot() {
        let ask = RatingAsk(stage: .stars, version: "0.2.16", highlights: [], versions: "Coral Terminal 0.2.16 (40) · macOS 27.2 · Mac15,6")
        ask.reduceMotion = { true }
        ask.pick(stars: 5)
        ask.handle = "@devsam"
        ask.text = "So fast."
        ask.setQuote(true)
        ask.quote(as: .handle)
        ask.sendingStarted()
        let first = ask.noteID
        ask.failed("Couldn't send.")
        ask.sendingStarted()
        XCTAssertEqual(ask.noteID, first, "the same rating again keeps its id, so a lost reply can't make two")
        ask.failed("Couldn't send.")
        ask.setQuote(false)
        ask.sendingStarted()
        XCTAssertNotEqual(ask.noteID, first, "taking back the quote must not be dropped as a duplicate")
        XCTAssertEqual(ask.note.quote, Feedback.Quote.none)
    }

    @MainActor
    func testTheCardSendsOnlyWhatItShows() throws {
        let ask = RatingAsk(stage: .stars, version: "0.2.16", highlights: [], versions: "Coral Terminal 0.2.16 (40) · macOS 27.2 · Mac15,6")
        ask.reduceMotion = { true }
        ask.pick(stars: 5)
        ask.toggle(.fast)
        ask.toggle(.other)
        XCTAssertEqual(ask.ring, .text, "Something else goes to the field")
        ask.handle = "@devsam"
        ask.text = "So fast."
        ask.setQuote(true)
        ask.quote(as: .handle)
        var note = try ask.note.checked()
        XCTAssertEqual(note.rating, 5)
        XCTAssertEqual(note.tags, ["fast", "other"])
        XCTAssertEqual(note.xHandle, "devsam")
        XCTAssertEqual(note.quote, .handle)
        XCTAssertNil(note.email)
        // Down to 2 stars: the love picks go, and a handle cleared drops the handle quote.
        ask.pick(stars: 2)
        ask.handle = ""
        note = try ask.note.checked()
        XCTAssertEqual(note.tags, ["other"])
        XCTAssertEqual(note.quote, .anonymous)
        ask.setQuote(false)
        XCTAssertEqual(try ask.note.checked().quote, Feedback.Quote.none, "unticked, nothing about quoting goes")
    }

    @MainActor
    func testCardKeys() {
        let ask = RatingAsk(stage: .stars, version: "0.2.16", highlights: [], versions: "v")
        ask.reduceMotion = { true }
        var closedBy: RatingAsk.Closing?
        ask.closed = { closedBy = $0 }
        XCTAssertTrue(ask.key(code: 21, characters: "4", command: false, shift: false, isRepeat: false, typing: false))
        XCTAssertEqual(ask.stars, 4, "1 to 5 pick a star")
        XCTAssertFalse(ask.key(code: 13, characters: "w", command: true, shift: false, isRepeat: false, typing: false),
                       "a ⌘ key goes on to the menus")
        XCTAssertTrue(ask.key(code: 53, characters: "", command: false, shift: false, isRepeat: false, typing: false))
        XCTAssertEqual(closedBy, .notNow, "Esc on the stars is Not now")
    }

    @MainActor
    func testWhatsNewClosesOnceAndAsksOnce() async throws {
        let ask = RatingAsk(stage: .updated, version: "0.2.16", highlights: [], versions: "v")
        var asked = 0, closed = 0
        ask.asksAfterWhatsNew = {
            asked += 1
            try? await Task.sleep(for: .milliseconds(50))
            return false
        }
        ask.closed = { _ in closed += 1 }
        ask.whatsNewDone()
        ask.whatsNewDone()
        ask.escape()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(asked, 1, "a second ×, Esc or See all while it decides does nothing")
        XCTAssertEqual(closed, 1)
    }

    @MainActor
    func testSentGivesTheKeysBack() {
        let ask = RatingAsk(stage: .stars, version: "0.2.16", highlights: [], versions: "v")
        ask.reduceMotion = { true }
        var gaveBack = false
        ask.giveBackKeys = { gaveBack = true }
        ask.pick(stars: 3)
        ask.clickedIn()
        ask.ring = .send
        ask.sent()
        XCTAssertEqual(ask.stage, .sent)
        XCTAssertFalse(ask.hasKeys, "the terminal has the keys again, and the 8 s close can run")
        XCTAssertNil(ask.ring)
        XCTAssertTrue(gaveBack)
    }

    @MainActor
    func testQuotingNeedsWords() throws {
        let ask = RatingAsk(stage: .stars, version: "0.2.16", highlights: [], versions: "v")
        ask.reduceMotion = { true }
        ask.pick(stars: 5)
        ask.setQuote(true)
        XCTAssertFalse(ask.quoteOK, "nothing to quote yet")
        ask.text = "Love the notch."
        ask.setQuote(true)
        XCTAssertTrue(ask.quoteOK)
        ask.text = "  "
        XCTAssertFalse(ask.quoteOK, "emptied, the permission goes")
        XCTAssertEqual(try ask.note.checked().quote, Feedback.Quote.none)
    }

    @MainActor
    func testHandleAndRefusalWords() {
        let ask = RatingAsk(stage: .form, version: "0.2.16", highlights: [], versions: "v")
        ask.handle = "@sa\u{301}m"
        XCTAssertFalse(ask.handleUsable, "ASCII only, as the server")
        ask.handle = "@sam_9"
        XCTAssertTrue(ask.handleUsable)
        XCTAssertEqual(RatingAsk.words(for: FeedbackSender.Failure.refused(400)), "Couldn't send that. Check the X handle and email.")
        XCTAssertEqual(RatingAsk.words(for: FeedbackSender.Failure.network), FeedbackAsk.words(for: FeedbackSender.Failure.network))
    }
}
