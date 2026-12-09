import XCTest
@testable import CoralTerminal

/// Every ask card answered with the keyboard alone, through `AskCardState` (U.4). Nothing is sent anywhere;
/// these check the answer each card would hand back.
@MainActor
final class AskCardTests: XCTestCase {
    private func card(_ id: String) -> AskCardState {
        guard let fixture = AskFixtures.fixture(id) else {
            XCTFail("no fixture \(id)")
            return AskCardState(request: AskFixtures.q1.request)
        }
        return AskCardState(request: fixture.request)
    }

    @discardableResult
    private func type(_ text: String, into state: AskCardState) -> AskKeyResult {
        var last = AskKeyResult.ignored
        for c in text { last = state.handle(c == " " ? .space : .char(c)) }
        return last
    }

    func testEverySectionFiveCardHasAFixture() {
        XCTAssertEqual(AskFixtures.all.map(\.id),
                       ["Q1", "Q2", "Q3", "Q4", "Q5", "Q6", "Q7", "Q8", "P1", "P2",
                        "A1", "A2", "A3", "A4", "A5", "A6", "A7"])
        XCTAssertEqual(Set(AskFixtures.all.map(\.request.id)).count, 17)
    }

    // MARK: Q1

    func testPickOneByNumberThenReturn() {
        let state = card("Q1")
        var answers: [AskAnswer] = []
        state.onAnswer = { answers.append($0) }
        XCTAssertEqual(state.handle(.char("2")), .handled)
        XCTAssertEqual(state.focus, 1)
        XCTAssertNil(state.answer)
        let result = state.handle(.return)
        XCTAssertEqual(result, .answered(.questions([QuestionAnswer(picks: [1])])))
        XCTAssertEqual(answers, [.questions([QuestionAnswer(picks: [1])])])
        // Answered once: later keys do nothing.
        XCTAssertEqual(state.handle(.return), .ignored)
        XCTAssertEqual(answers.count, 1)
    }

    func testPickOneArrowsMoveTheFocus() {
        let state = card("Q1")
        state.handle(.down)
        XCTAssertEqual(state.focus, 1)
        state.handle(.up)
        state.handle(.up)
        XCTAssertEqual(state.focus, 0)
        XCTAssertEqual(state.handle(.return).answer, .questions([QuestionAnswer(picks: [0])]))
    }

    func testTypingLettersStartsYourOwnWords() {
        let state = card("Q1")
        type("Do both", into: state)
        XCTAssertEqual(state.field, .ownWords)
        XCTAssertEqual(state.ownWords, "Do both")
        XCTAssertEqual(state.focus, 2, "the Something else row takes the focus")
        state.handle(.delete)
        type("h", into: state)
        XCTAssertEqual(state.handle(.return).answer, .questions([QuestionAnswer(ownWords: "Do both")]))
    }

    func testOwnWordsRowByNumberAndEscLeavesTheField() {
        let state = card("Q1")
        state.handle(.char("3"))
        XCTAssertEqual(state.field, .ownWords)
        XCTAssertEqual(state.handle(.escape), .handled)
        XCTAssertNil(state.field)
        // A second Esc does nothing in U.
        XCTAssertEqual(state.handle(.escape), .ignored)
        XCTAssertNil(state.answer)
        // An empty own words answer isn't sent.
        XCTAssertEqual(state.handle(.return), .handled)
        XCTAssertNil(state.answer)
    }

    // MARK: Q2

    func testPickSeveral() {
        let state = card("Q2")
        state.handle(.char("1"))
        state.handle(.char("3"))
        XCTAssertEqual(state.picked, [0, 2])
        XCTAssertEqual(state.focus, 2)
        state.handle(.down)
        XCTAssertEqual(state.handle(.space), .handled, "Space picks the focused option")
        XCTAssertEqual(state.picked, [0, 2, 3])
        state.handle(.char("1"))
        XCTAssertEqual(state.picked, [2, 3], "a number toggles")
        XCTAssertEqual(state.handle(.return).answer, .questions([QuestionAnswer(picks: [2, 3])]))
    }

    func testPickSeveralNeedsAPick() {
        let state = card("Q2")
        XCTAssertEqual(state.handle(.return), .handled)
        XCTAssertNil(state.answer)
    }

    // MARK: Q3

    func testSketchArrowsAndANote() {
        let state = card("Q3")
        state.handle(.down)
        XCTAssertEqual(state.focus, 1, "↓ shows the next sketch")
        state.handle(.tab)
        XCTAssertEqual(state.field, .note)
        type("Keep it under 300 px wide", into: state)
        state.handle(.down)
        XCTAssertEqual(state.focus, 2, "↑↓ still change the sketch from the note")
        XCTAssertEqual(state.handle(.return).answer,
                       .questions([QuestionAnswer(picks: [2], note: "Keep it under 300 px wide")]))
    }

    // MARK: Q4 and Q5

    func testSeveralQuestionsStepForwardAndBack() {
        let state = card("Q4")
        XCTAssertEqual(state.step, 1, "the fixture starts on step 2")
        state.handle(.left)
        XCTAssertEqual(state.step, 0)
        XCTAssertEqual(state.focus, 0, "step 1 keeps its answer")
        state.handle(.char("2"))
        state.handle(.return)
        XCTAssertEqual(state.step, 1)
        state.handle(.backTab)
        XCTAssertEqual(state.step, 0)
        state.handle(.tab)
        XCTAssertEqual(state.step, 1)
        state.handle(.right)
        XCTAssertEqual(state.step, 2, "→ keeps the focused option and moves on")
        state.handle(.char("2"))
        state.handle(.return)
        XCTAssertTrue(state.isReview)
        XCTAssertNil(state.answer, "the review comes before anything is sent")
        XCTAssertEqual(state.answers, [QuestionAnswer(picks: [1]), QuestionAnswer(picks: [0]), QuestionAnswer(picks: [1])])
        state.handle(.left)
        XCTAssertEqual(state.step, 2)
        state.handle(.return)
        XCTAssertEqual(state.handle(.return).answer, .questions([
            QuestionAnswer(picks: [1]), QuestionAnswer(picks: [0]), QuestionAnswer(picks: [1]),
        ]))
    }

    func testReviewListsEveryAnswerAndChangeReturnsToAStep() {
        let state = card("Q5")
        XCTAssertTrue(state.isReview)
        guard case .questions(let ask) = state.request.content else { return XCTFail() }
        let rows = zip(state.answers, ask.questions).map { QuestionCard.describe($0, $1) }
        XCTAssertEqual(rows, ["p95 latency", "The bench results page", "Orange when over 200 ms"])
        // "Change" on the second row.
        state.handle(.char("2"))
        XCTAssertEqual(state.step, 1)
        XCTAssertFalse(state.isReview)
        state.handle(.char("2"))
        state.handle(.return)
        XCTAssertTrue(state.isReview, "every other step is answered, so it goes back to the review")
        XCTAssertEqual(state.handle(.return).answer, .questions([
            QuestionAnswer(picks: [0]), QuestionAnswer(picks: [1]), QuestionAnswer(picks: [0]),
        ]))
    }

    // MARK: Q6

    func testJustType() {
        let state = card("Q6")
        XCTAssertEqual(state.field, .ownWords, "a question with no options starts in its field")
        type("MIT, same as the repo", into: state)
        state.handle(.shiftReturn)
        type("Link LICENSE", into: state)
        XCTAssertEqual(state.handle(.return).answer,
                       .questions([QuestionAnswer(ownWords: "MIT, same as the repo\nLink LICENSE")]))
    }

    // MARK: Q7

    func testSecretKeepsOnlyItsLength() {
        let state = card("Q7")
        XCTAssertEqual(state.request.content, .secret(SecretAsk(question: "Stripe test key for the checkout tests")),
                       "the payload holds the question only")
        // Typing goes to the secure field, never through the card's own text.
        XCTAssertEqual(state.handle(.char("s")), .ignored)
        XCTAssertEqual(state.handle(.return), .ignored)
        state.insert("sk_test_123")
        XCTAssertNil(state.field)
        XCTAssertNil(state.answer)
        state.sendSecret("")
        XCTAssertNil(state.answer, "nothing to send")
        state.sendSecret("sk_test_4eC39HqLyjWDarjtT1zdp7dc")
        XCTAssertEqual(state.answer, .secret(characters: 32))
        XCTAssertFalse(String(describing: state.answer as Any).contains("sk_test"), "the value is never kept")
        XCTAssertEqual(state.answer?.toastLine(for: state.request), "Gave the secret, 32 characters, not kept · sample, nothing sent")
    }

    func testSecretCanStillGoToTerminal() {
        let state = card("Q7")
        var flips = 0
        state.onFlipToTerminal = { flips += 1 }
        XCTAssertEqual(state.handle(.commandE), .handled)
        XCTAssertEqual(flips, 1)
        XCTAssertNil(state.answer)
    }

    // MARK: Q8

    func testQuestionAfterAMessage() {
        let state = card("Q8")
        state.handle(.char("2"))
        XCTAssertEqual(state.handle(.return).answer, .questions([QuestionAnswer(picks: [1])]))
    }

    // MARK: P1 and P2

    func testPlanAutoMode() {
        XCTAssertEqual(card("P1").handle(.char("1")).answer, .plan(.autoMode, note: nil))
    }

    func testPlanAskBeforeEdits() {
        XCTAssertEqual(card("P1").handle(.char("2")).answer, .plan(.askBeforeEdits, note: nil))
    }

    func testKeepPlanningSendsTheNoteWordForWord() {
        let state = card("P1")
        state.handle(.char("3"))
        XCTAssertTrue(state.keepPlanning)
        XCTAssertEqual(state.field, .note)
        let note = "Skip the warm-up on start. Fill the cache lazily instead."
        type(note, into: state)
        XCTAssertEqual(state.handle(.return).answer, .plan(.keepPlanning, note: note))
    }

    func testKeepPlanningCardStartsOnTheNoteAndEscGoesBack() {
        let state = card("P2")
        XCTAssertTrue(state.keepPlanning)
        XCTAssertEqual(state.handle(.return), .handled, "an empty note isn't sent")
        XCTAssertNil(state.answer)
        state.handle(.commandO)
        XCTAssertTrue(state.planExpanded)
        state.handle(.escape)
        XCTAssertFalse(state.keepPlanning)
        XCTAssertEqual(state.handle(.char("1")).answer, .plan(.autoMode, note: nil))
    }

    func testPlanFoldsAfterItsFirstSection() {
        let outline = PlanOutline(AskFixtures.plan)
        XCTAssertEqual(outline.foldAt, 4)
        XCTAssertEqual(outline.hiddenSections, 2)
        XCTAssertEqual(outline.title, "Make search p95 under 200 ms")
        XCTAssertEqual(outline.counts, ["3 steps", "2 files"])
    }

    // MARK: Approvals

    func testCommandAllowAlwaysDeny() {
        XCTAssertEqual(card("A1").handle(.commandReturn).answer, .permission(.allowOnce))
        XCTAssertEqual(card("A1").handle(.optionCommandReturn).answer, .permission(.always))
        XCTAssertEqual(card("A1").handle(.commandDelete).answer, .permission(.deny))
        let state = card("A1")
        XCTAssertEqual(state.handle(.return), .ignored, "a bare ↵ never allows")
        XCTAssertEqual(state.handle(.char("y")), .ignored)
        XCTAssertNil(state.answer)
    }

    func testFileChangeOpensTheFullDiffInPlace() {
        let state = card("A2")
        XCTAssertFalse(state.diffExpanded)
        // A bare D types into the message box; ⌥D opens the diff.
        XCTAssertEqual(state.handle(.char("d")), .ignored)
        XCTAssertFalse(state.diffExpanded)
        state.handle(.optionD)
        XCTAssertTrue(state.diffExpanded)
        state.handle(AskKey(base: .character("D"), option: true, shift: true))
        XCTAssertFalse(state.diffExpanded)
        XCTAssertEqual(state.handle(.optionCommandReturn).answer, .permission(.always))
    }

    func testWebsite() {
        XCTAssertEqual(card("A3").handle(.commandReturn).answer, .permission(.allowOnce))
        XCTAssertEqual(WebsiteCard.split("https://supabase.com/docs/guides/database/indexes").host, "supabase.com")
    }

    /// The site as it will be reached: a scheme that isn't https and a port that isn't the scheme's own both show.
    func testWebsiteShowsSchemeAndPort() {
        XCTAssertEqual(WebsiteCard.split("http://example.com/a").host, "http://example.com")
        XCTAssertEqual(WebsiteCard.split("https://example.com:8443/a").host, "example.com:8443")
        XCTAssertEqual(WebsiteCard.split("https://example.com:443/a").host, "example.com")
        XCTAssertEqual(WebsiteCard.split("http://example.com:80").host, "http://example.com")
        XCTAssertEqual(WebsiteCard.split("ftp://files.example.com:2121/x").host, "ftp://files.example.com:2121")
        XCTAssertEqual(WebsiteCard.split("https://user@evil.example/a").host, "evil.example")
    }

    func testProductionToolHasNoAlways() {
        let state = card("A4")
        XCTAssertEqual(state.handle(.optionCommandReturn), .ignored)
        XCTAssertNil(state.answer)
        XCTAssertEqual(state.handle(.commandReturn).answer, .permission(.allowOnce))
    }

    func testFormValuesReachTheAnswer() {
        let state = card("A5")
        state.handle(.tab)
        XCTAssertEqual(state.formFocus, 0)
        state.handle(.down)
        state.handle(.tab)
        XCTAssertEqual(state.formFocus, 1)
        state.handle(.commandDelete)
        type("Search p95 regressed", into: state)
        state.handle(.tab)
        state.handle(.space)
        XCTAssertEqual(state.handle(.return).answer, .form(.sent([
            "Team": .choice("Search"),
            "Title": .text("Search p95 regressed"),
            "Notify the team": .flag(false),
        ])))
    }

    func testFormEscLeavesAFieldAndNeverDeclines() {
        let state = card("A5")
        state.handle(.tab)
        XCTAssertEqual(state.handle(.escape), .handled)
        XCTAssertNil(state.formFocus)
        XCTAssertNil(state.answer)
        // Nothing to leave: Esc goes on (to the sidebar), never answering.
        XCTAssertEqual(state.handle(.escape), .ignored)
        XCTAssertNil(state.answer)
        let empty = AskCardState(request: AskRequest(id: "form-0", agent: AskFixtures.claude,
                                                     content: .form(FormAsk(server: "Linear", fields: []))))
        XCTAssertEqual(empty.handle(.escape), .ignored)
        XCTAssertNil(empty.answer)
        XCTAssertEqual(empty.handle(.commandDelete).answer, .form(.declined))
    }

    func testFormCommandDeleteDeclines() {
        XCTAssertEqual(card("A5").handle(.commandDelete).answer, .form(.declined))
        // On a picker or a switch too.
        let state = card("A5")
        state.handle(.tab)
        XCTAssertEqual(state.formFocus, 0)
        XCTAssertEqual(state.handle(.commandDelete).answer, .form(.declined))
    }

    func testFormCommandDeleteInATextFieldClearsIt() {
        let state = card("A5")
        state.focus(.form(1))
        XCTAssertEqual(state.handle(.commandDelete), .handled)
        XCTAssertNil(state.answer)
        XCTAssertEqual(state.formValues[1], .text(""))
        state.handle(.escape)
        XCTAssertEqual(state.handle(.commandDelete).answer, .form(.declined))
    }

    func testAutoModeAllowOnceRetriesOneCall() {
        XCTAssertEqual(card("A6").handle(.commandReturn).answer, .permission(.allowOnce))
        XCTAssertEqual(card("A6").handle(.optionCommandReturn), .ignored)
        XCTAssertEqual(card("A6").handle(.commandDelete).answer, .permission(.deny))
    }

    func testMoreAccessAllowForThisTask() {
        XCTAssertEqual(card("A7").handle(.commandReturn).answer, .permission(.allowForTask))
        XCTAssertEqual(card("A7").handle(.optionCommandReturn), .ignored)
    }

    // MARK: Copy

    func testNoEmDashInFixturesOrSummaries() {
        for fixture in AskFixtures.all {
            XCTAssertFalse(String(describing: fixture.request).contains("\u{2014}"), fixture.id)
        }
    }
}
