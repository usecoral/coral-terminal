import Foundation
import XCTest
@testable import CoralKit

final class BatonSummaryTests: XCTestCase {
    let start = Date(timeIntervalSince1970: 1_000_000)

    func run(_ states: [BatonPhase.State] = [], current: Int? = nil, ended: Date? = nil, spent: Double = 0,
             cap: Double = 0, handoffs: Int = 0, questions: Int = 0, folder: String = "/Users/me/coral") -> BatonRun {
        BatonRun(folder: folder, startedAt: start, endedAt: ended,
                 phases: states.enumerated().map { BatonPhase(title: "P\($0.offset)", state: $0.element) },
                 currentPhase: current, spentUSD: spent, limits: SafetyLimits(spendCapUSD: cap), handoffs: handoffs,
                 questionsWaiting: questions)
    }

    func testDoneCount() {
        XCTAssertEqual(BatonSummary.doneCount(run([.done, .active, .done, .failed])), 2)
        XCTAssertEqual(BatonSummary.doneCount(run()), 0)
    }

    func testProgress() {
        XCTAssertEqual(BatonSummary.progress(run([.done, .active, .pending, .pending], current: 1)), "Phase 2 of 4")
        XCTAssertEqual(BatonSummary.progress(run([.done, .done, .done, .failed], current: 3, ended: start)), "3 of 4 phases done")
        XCTAssertEqual(BatonSummary.progress(run([.done, .pending])), "1 of 2 phases done")
        XCTAssertEqual(BatonSummary.progress(run([.done], current: 0, ended: start)), "Done")
        XCTAssertEqual(BatonSummary.progress(run([.active], current: 0)), "In progress")
        XCTAssertEqual(BatonSummary.progress(run([.failed], current: 0, ended: start)), "Not done")
        XCTAssertEqual(BatonSummary.progress(run()), "")
    }

    func testSpend() {
        XCTAssertEqual(BatonSummary.spend(run(spent: 1.2, cap: 10)), "$1.20 of $10")
        XCTAssertEqual(BatonSummary.spend(run(spent: 1.2, cap: 2.5)), "$1.20 of $2.5")
        XCTAssertEqual(BatonSummary.spend(run(spent: 1.2)), "$1.20")
    }

    func testSpendFraction() {
        XCTAssertEqual(try XCTUnwrap(BatonSummary.spendFraction(run(spent: 2.5, cap: 10))), 0.25, accuracy: 1e-9)
        XCTAssertEqual(BatonSummary.spendFraction(run(spent: 15, cap: 10)), 1)
        XCTAssertEqual(BatonSummary.spendFraction(run(spent: -1, cap: 10)), 0)
        XCTAssertNil(BatonSummary.spendFraction(run(spent: 3)))
    }

    func testDuration() {
        func text(_ seconds: TimeInterval, ended: Bool = true) -> String {
            let at = start.addingTimeInterval(seconds)
            return BatonSummary.duration(run(ended: ended ? at : nil), now: at)
        }
        XCTAssertEqual(text(45), "45 s")
        XCTAssertEqual(text(59.9), "59 s")
        XCTAssertEqual(text(60), "1 min")
        XCTAssertEqual(text(12 * 60 + 30), "12 min")
        XCTAssertEqual(text(2 * 3600 + 5 * 60), "2 h 5 min")
        XCTAssertEqual(text(3 * 3600 + 20), "3 h")
        XCTAssertEqual(text(-5), "0 s")
        XCTAssertEqual(text(125, ended: false), "2 min")
        // Ended runs ignore `now`.
        XCTAssertEqual(BatonSummary.duration(run(ended: start.addingTimeInterval(30)), now: start.addingTimeInterval(9999)), "30 s")
    }

    func testSharedJudgements() {
        XCTAssertTrue(BatonSummary.isComplete(run([.done, .done])))
        XCTAssertFalse(BatonSummary.isComplete(run([.done, .failed])))
        XCTAssertFalse(BatonSummary.isComplete(run([])))
        XCTAssertTrue(BatonSummary.isBlock("Phase 2: Blocked git push origin main"))
        XCTAssertFalse(BatonSummary.isBlock("Phase 2: chose SQLite"))
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(BatonSummary.reportTitle(BatonRun(startedAt: start, endedAt: start.addingTimeInterval(599))), "Run ended")
        XCTAssertEqual(BatonSummary.reportTitle(BatonRun(startedAt: start, endedAt: start.addingTimeInterval(600))),
                       "While you were away")
    }

    func testHeadlineParts() {
        XCTAssertEqual(BatonSummary.headlineParts(run([.done, .pending], spent: 1.5, handoffs: 0, questions: 1)),
                       ["1 of 2 phases done", "1 question waiting", "$1.50 spent"])
    }

    func testHeadline() {
        XCTAssertEqual(BatonSummary.headline(run([.done, .done, .done, .failed], spent: 4.2, handoffs: 2, questions: 3)),
                       "3 of 4 phases done · 2 handoffs · 3 questions waiting · $4.20 spent")
        XCTAssertEqual(BatonSummary.headline(run([.done, .pending], spent: 0, handoffs: 1, questions: 1)),
                       "1 of 2 phases done · 1 handoff · 1 question waiting · $0.00 spent")
        XCTAssertEqual(BatonSummary.headline(run([.done], spent: 1)), "Phase done · $1.00 spent")
        XCTAssertEqual(BatonSummary.headline(run([.failed], spent: 1)), "Phase not done · $1.00 spent")
        XCTAssertEqual(BatonSummary.headline(run()), "$0.00 spent")
    }

    func testShortSHA() {
        XCTAssertEqual(BatonSummary.shortSHA("0123456789abcdef"), "0123456")
        XCTAssertEqual(BatonSummary.shortSHA("abc"), "abc")
    }

    func testFolderName() {
        XCTAssertEqual(BatonSummary.folderName(run(folder: "/Users/me/coral")), "coral")
        XCTAssertEqual(BatonSummary.folderName(run(folder: "/Users/me/coral/")), "coral")
        XCTAssertEqual(BatonSummary.folderName(run(folder: "")), "")
        XCTAssertEqual(BatonSummary.folderName(run(folder: "/")), "/")
    }

    func planRun(left: Int? = 61, used: Int? = 22, keep: Int = 20) -> BatonRun {
        BatonRun(startedAt: start, phases: [BatonPhase(title: "A", state: .done), BatonPhase(title: "B")],
                 spentUSD: 6.8, limits: SafetyLimits(spendCapUSD: 10, keepWeekPercent: keep), billing: .plan,
                 weekLeftPercent: left, weekUsedPercent: used)
    }

    func testPlanRun() {
        let r = planRun()
        XCTAssertTrue(BatonSummary.onPlan(r))
        XCTAssertEqual(BatonSummary.budget(r), "week 61% left")
        XCTAssertNil(BatonSummary.budget(planRun(left: nil)))
        XCTAssertEqual(BatonSummary.weekFraction(r), 0.61)
        XCTAssertEqual(BatonSummary.weekStopLine(r), "Stops at 20% left")
        XCTAssertNil(BatonSummary.weekStopLine(planRun(keep: 0)))
        XCTAssertNil(BatonSummary.spendFraction(r))
        let line = BatonSummary.headline(r)
        XCTAssertTrue(line.contains("used 22% of the week"), line)
        XCTAssertFalse(line.contains("$"), line)
        XCTAssertFalse(BatonSummary.headline(planRun(used: nil)).contains("used"))
    }

    func testNonPlanRunUnchanged() throws {
        let r = run([.done], spent: 6.8, cap: 10)
        XCTAssertFalse(BatonSummary.onPlan(r))
        XCTAssertEqual(BatonSummary.budget(r), "$6.80 of $10")
        XCTAssertNil(BatonSummary.budget(run([.done])))
        XCTAssertEqual(BatonSummary.budget(run([.done], spent: 1.2)), "$1.20")
        XCTAssertNil(BatonSummary.weekFraction(r))
        XCTAssertNil(BatonSummary.weekStopLine(r))
        XCTAssertEqual(try XCTUnwrap(BatonSummary.spendFraction(r)), 0.68, accuracy: 0.0001)
        XCTAssertTrue(BatonSummary.headline(r).hasSuffix("$6.80 spent"))
    }
}
