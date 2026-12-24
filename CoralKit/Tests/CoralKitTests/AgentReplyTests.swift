import Foundation
import XCTest
@testable import CoralKit

final class AgentReplyTests: XCTestCase {
    static let artifact = """
        I built a page that shows four animated options side by side: https://claude.ai/artifact/N3zToYtkTViQp8mJBkgMF3
        Nothing in the repo changed; it's a standalone prototype page.
        **The 3D feeling comes from three things the options share:**
        - a soft top highlight
        - a darker bottom edge
        - a drop shadow
        """

    func testRealMessageDropsTheColonLine() {
        let lead = AgentReply.lead(Self.artifact)
        XCTAssertTrue(lead.isCut)
        XCTAssertEqual(lead.text, """
            I built a page that shows four animated options side by side: https://claude.ai/artifact/N3zToYtkTViQp8mJBkgMF3
            Nothing in the repo changed; it's a standalone prototype page.
            """)
        XCTAssertEqual(AgentReply.links(Self.artifact).map(\.label), ["Artifact"])
    }

    func testColonLineDroppedEvenWhenItFits() {
        let text = "Done.\nHere is what changed:\n- " + String(repeating: "item ", count: 60)
        XCTAssertEqual(AgentReply.lead(text).text, "Done.")
    }

    func testShortTextIsWhole() {
        let lead = AgentReply.lead("All set.\nTwo lines.")
        XCTAssertEqual(lead.text, "All set.\nTwo lines.")
        XCTAssertFalse(lead.isCut)
        XCTAssertFalse(AgentReply.lead("Only a list follows:").isCut)
    }

    func testWholeSentencesFromALongParagraph() {
        let text = "First sentence is short. " + String(repeating: "Then a much longer sentence goes on. ", count: 10)
        let lead = AgentReply.lead(text, limit: 100)
        XCTAssertTrue(lead.isCut)
        XCTAssertEqual(lead.text, "First sentence is short. Then a much longer sentence goes on. Then a much longer sentence goes on.")
    }

    func testSentenceEndInsideALinkOrCodeIsNotAnEnd() {
        XCTAssertEqual(AgentReply.sentences("See [v1. notes](https://a.com/x.y) now. Then `a. b` too."),
                       ["See [v1. notes](https://a.com/x.y) now.", "Then `a. b` too."])
        XCTAssertEqual(AgentReply.sentences("Use e.g. this one. Next."), ["Use e.g. this one.", "Next."])
    }

    func testLongFirstSentenceCutsAtAWord() {
        let text = String(repeating: "word ", count: 80)
        let lead = AgentReply.lead(text, limit: 50)
        XCTAssertTrue(lead.isCut)
        XCTAssertTrue(lead.text.hasSuffix("word…"))
        XCTAssertLessThanOrEqual(lead.text.count, 51)
    }

    func testCutNeverSplitsALinkOrURL() {
        let text = "Open the [design review notes](https://example.com/a/b/c) and https://example.com/very/long/path then more words here"
        let cut = AgentReply.wordCut(text, limit: 30)
        XCTAssertEqual(cut, "Open the…")
        let url = AgentReply.wordCut(text, limit: 70)
        XCTAssertEqual(url, "Open the [design review notes](https://example.com/a/b/c) and…")
    }

    func testStopsAtCodeFenceAndLineCount() {
        XCTAssertEqual(AgentReply.lead("Ran it.\n```\nlog\n```").text, "Ran it.")
        XCTAssertEqual(AgentReply.lead("a\nb\nc\nd\ne").text, "a\nb\nc")
        XCTAssertTrue(AgentReply.lead("a\nb\nc\nd\ne").isCut)
    }

    func testLinksAreLabelledDedupedAndCapped() {
        let text = """
            PR: [here](https://github.com/acme/coral/pull/412). Fixes https://github.com/acme/coral/issues/7, \
            see https://www.apple.com/mac/ (and https://github.com/acme/coral/pull/412). \
            Also https://claude.ai/code/artifact/abc and ftp://nope.
            """
        let links = AgentReply.links(text)
        XCTAssertEqual(links.map(\.label), ["PR #412", "Issue #7", "apple.com"])
        XCTAssertEqual(links.map(\.url.absoluteString), [
            "https://github.com/acme/coral/pull/412",
            "https://github.com/acme/coral/issues/7",
            "https://www.apple.com/mac/",
        ])
    }

    func testLinkTrimsTrailingPunctuationButKeepsBalancedParens() {
        let links = AgentReply.links("Read https://en.wikipedia.org/wiki/Bezier_(curve). And (https://a.dev/x).")
        XCTAssertEqual(links.map(\.url.absoluteString),
                       ["https://en.wikipedia.org/wiki/Bezier_(curve)", "https://a.dev/x"])
        XCTAssertEqual(AgentReply.label(URL(string: "https://claude.ai/code/artifact/abc")!), "Artifact")
        XCTAssertEqual(AgentReply.label(URL(string: "https://www.figma.com/design/AbC/Coral?node-id=1-2")!), "Figma")
        XCTAssertEqual(AgentReply.label(URL(string: "https://figma.com/file/x")!), "Figma")
    }

    func testBlocks() {
        let text = """
            I built a page: https://claude.ai/artifact/abc
            Nothing in the repo changed.

            **The 3D feeling comes from three things:**
            - a soft top highlight
            * a darker bottom edge
            **How they differ.** Option A is quiet.
            ## Next
            1. Pick one
            2) Ship it
            ```swift
            let x = 1

              y()
            ```
            Done.
            """
        XCTAssertEqual(AgentReply.blocks(text), [
            .paragraph("I built a page: https://claude.ai/artifact/abc\nNothing in the repo changed."),
            .heading("The 3D feeling comes from three things:"),
            .list([.init(marker: "•", text: "a soft top highlight"), .init(marker: "•", text: "a darker bottom edge")]),
            .paragraph("**How they differ.** Option A is quiet."),
            .heading("Next"),
            .list([.init(marker: "1.", text: "Pick one"), .init(marker: "2.", text: "Ship it")]),
            .code("let x = 1\n\n  y()"),
            .paragraph("Done."),
        ])
    }

    func testBoldColonAfterMarkersIsAHeadingAndUnclosedFenceRunsOn() {
        XCTAssertEqual(AgentReply.blocks("**Files**:\n```\nlog"), [.heading("Files:"), .code("log")])
        XCTAssertEqual(AgentReply.blocks("**a** and **b**"), [.paragraph("**a** and **b**")])
    }

    func testALongerFenceKeepsTheBlocksInsideIt() {
        XCTAssertEqual(AgentReply.blocks("````message\nRun\n```\nnpm test\n```\nThanks\n````\nDone."),
                       [.code("Run\n```\nnpm test\n```\nThanks"), .paragraph("Done.")])
        XCTAssertEqual(AgentReply.blocks("```\na\n`````\nb"), [.code("a"), .paragraph("b")])
    }

    func testLeadKeepsParagraphBreaks() {
        XCTAssertEqual(AgentReply.lead("One.\n\nTwo.\n" + String(repeating: "x ", count: 200)).text, "One.\n\nTwo.")
        XCTAssertEqual(AgentReply.lead("One.\n## Next\n" + String(repeating: "x ", count: 200)).text, "One.")
    }

    static let checks = """
        I ran the site checks against production myself:

        | Test | Result |
        |---|---|
        | Yearly with a valid pass | Yearly only, **$72** ✓ |
        | Yearly with an edited pass | $96 ✓ |
        | Monthly with a pass | $12, no discount ✓ |
        | Old link without a plan | Both plans shown ✓ |

        So tests 2, 3 and 4 from my list are done. What's left needs you in the app:

        1. **Reset the offer first.** Run this so the countdown starts fresh:
           `! defaults delete app.usecoral.Coral proOfferDeadline; defaults delete app.usecoral.Coral proOfferPass`
        2. **Launch a Debug build** with `-onboarding -onboardingStep 9 -proOffer YES`, without `-demo`.
        3. **Optional full purchase:**
           - Finish the checkout with your card.
        """

    func testRealReplyWithATableAndACommandUnderAnItem() {
        XCTAssertEqual(AgentReply.blocks(Self.checks), [
            .paragraph("I ran the site checks against production myself:"),
            .table(.init(header: ["Test", "Result"], rows: [
                ["Yearly with a valid pass", "Yearly only, **$72** ✓"],
                ["Yearly with an edited pass", "$96 ✓"],
                ["Monthly with a pass", "$12, no discount ✓"],
                ["Old link without a plan", "Both plans shown ✓"],
            ])),
            .paragraph("So tests 2, 3 and 4 from my list are done. What's left needs you in the app:"),
            .list([
                .init(marker: "1.", text: "**Reset the offer first.** Run this so the countdown starts fresh:",
                      code: "! defaults delete app.usecoral.Coral proOfferDeadline; defaults delete app.usecoral.Coral proOfferPass"),
                .init(marker: "2.", text: "**Launch a Debug build** with `-onboarding -onboardingStep 9 -proOffer YES`, without `-demo`."),
                .init(marker: "3.", text: "**Optional full purchase:**"),
                .init(marker: "•", text: "Finish the checkout with your card.", level: 1),
            ]),
        ])
        XCTAssertEqual(AgentReply.lead(Self.checks).text, "I ran the site checks against production myself:")
    }

    func testTableCellsShortRowsAndPipesInCode() {
        let text = "a | b | c\n:--|:-:|--:\n| `x|y` | z \\| w\n\nAfter."
        XCTAssertEqual(AgentReply.blocks(text), [
            .table(.init(header: ["a", "b", "c"], rows: [["`x|y`", "z | w", ""]])),
            .paragraph("After."),
        ])
        // No separator row: just text.
        XCTAssertEqual(AgentReply.blocks("| a | b |\nnext"), [.paragraph("| a | b |\nnext")])
        XCTAssertEqual(AgentReply.lead("| a |\n|---|\n" + String(repeating: "| x |\n", count: 9)).isCut, true)
    }

    func testFenceUnderAnItemAndALooseList() {
        let text = "1. Run:\n\n   ```\n   npm i\n     --save\n   ```\n\n2. Then `npm test`\n\n`git push`"
        XCTAssertEqual(AgentReply.blocks(text), [
            .list([.init(marker: "1.", text: "Run:", code: "npm i\n  --save"),
                   .init(marker: "2.", text: "Then `npm test`")]),
            .code("git push"),
        ])
    }

    /// Indented items nest one level per indent, lettered items count as items, and going back out returns.
    func testNestedAndLetteredItems() {
        let text = "- **Opening:** it plays on its own:\n  a. Three terminals appear.\n  b. The headline rises.\n- **Skipping:** a key skips it."
        guard case .list(let items) = AgentReply.blocks(text).first else { return XCTFail("not a list") }
        XCTAssertEqual(items.map(\.marker), ["•", "a.", "b.", "•"])
        XCTAssertEqual(items.map(\.level), [0, 1, 1, 0])
        XCTAssertEqual(items[1].text, "Three terminals appear.")
    }
}
