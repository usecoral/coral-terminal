#if MISSIONS
import XCTest
@testable import CoralTerminal

/// MS2.2: 30 fixture plans against one sample repo, each with the shape Coral must give it.
final class MissionShaperTests: XCTestCase {
    /// The sample repo's files (`git ls-files`).
    private let files = [
        "api/billing/plans.ts", "api/billing/checkout.ts", "api/webhooks/stripe.ts", "api/webhooks/retry.ts", "api/auth/login.ts",
        "web/checkout/page.tsx", "web/checkout/form.tsx", "web/plans/page.tsx", "web/shared/button.tsx",
        "docs/billing.md", "README.md", "package.json", "db/migrations/001.sql", "db/migrations/002.sql", "tests/billing.test.ts",
    ]

    /// A step: "key:folder,folder" or "key:folder<waits" (waits-for after `<`).
    private func s(_ text: String) -> MissionShaper.Step {
        let (head, waits) = text.contains("<") ? (String(text.split(separator: "<")[0]), String(text.split(separator: "<")[1])) : (text, nil)
        let parts = head.split(separator: ":", maxSplits: 1).map(String.init)
        return .init(key: parts[0], scope: parts[1].split(separator: ",").map(String.init), waitsFor: waits)
    }

    private func summary(_ shape: MissionShaper.Shape) -> String {
        switch shape {
        case .one(.singleStep): "one single"
        case .one(.overlap(let a, let b, let path)): "one overlap \(a) \(b) \(path)"
        case .one(.small(let files)): "one small \(files)"
        case .one(.sequential): "one sequential"
        case .one(.oneAtOnce): "one oneAtOnce"
        case .one(.taste(let folders, let times)): "one taste \(folders) \(times)"
        case let .split(atOnce, waves, crowded):
            "split \(atOnce) " + waves.map { "[" + $0.joined(separator: ",") + "]" }.joined() + (crowded ? " crowded" : "")
        }
    }

    private let fixtures: [(name: String, steps: [String], max: Int, want: String)] = [
        ("one step", ["a:api"], 3, "one single"),
        ("two separate folders", ["a:api/webhooks", "b:web/checkout"], 3, "split 2 [a,b]"),
        ("the same folder", ["a:api", "b:api"], 3, "one overlap a b api"),
        ("one inside the other", ["a:api", "b:api/webhooks"], 3, "one overlap a b api"),
        ("the whole project", ["a:.", "b:web"], 3, "one overlap a b ."),
        ("a trailing slash", ["a:web/", "b:web/checkout"], 3, "one overlap a b web"),
        ("a prefix that isn't a folder", ["a:web/check", "b:web/checkout"], 3, "split 2 [a,b]"),
        ("too small", ["a:docs", "b:README.md"], 3, "one small 2"),
        ("small but one is new", ["a:docs", "b:mobile"], 3, "split 2 [a,b]"),
        ("a chain of two", ["a:api/webhooks", "b:web/checkout<a"], 3, "one sequential"),
        ("a chain of three", ["a:api/webhooks", "b:web/checkout<a", "c:db<b"], 3, "one sequential"),
        ("a fork", ["a:api/billing", "b:web/checkout<a", "c:web/plans<a"], 3, "split 2 [a][b,c]"),
        ("one agent at once", ["a:api/webhooks", "b:web/checkout"], 1, "one oneAtOnce"),
        ("three steps, two at once", ["a:api", "b:web", "c:db"], 2, "split 2 [a,b,c]"),
        ("three steps, three at once", ["a:api", "b:web", "c:db"], 3, "split 3 [a,b,c]"),
        ("six steps is crowded", ["a:api/billing", "b:api/webhooks", "c:web/checkout", "d:web/plans", "e:db", "f:docs"], 3,
         "split 3 [a,b,c,d,e,f] crowded"),
        ("five steps isn't", ["a:api/billing", "b:api/webhooks", "c:web/checkout", "d:web/plans", "e:db"], 3,
         "split 3 [a,b,c,d,e]"),
        ("an overlap in a later pair", ["a:api", "b:web", "c:web/plans"], 3, "one overlap b c web"),
        ("one of several folders overlaps", ["a:api/billing,web/plans", "b:web/plans"], 3, "one overlap a b web/plans"),
        ("several folders, none shared", ["a:api/billing,db/migrations", "b:web/checkout,web/plans"], 3, "split 2 [a,b]"),
        ("three tiny folders", ["a:api/auth", "b:web/shared", "c:tests"], 3, "one small 3"),
        ("exactly four files", ["a:api/webhooks", "b:web/checkout"], 2, "split 2 [a,b]"),
        ("a chain beside a free step", ["a:api/billing", "b:web/checkout<a", "c:db"], 3, "split 2 [a,c][b]"),
        ("two chains", ["a:api/billing", "b:web/checkout<a", "c:db", "d:docs<c"], 3, "split 2 [a,c][b,d]"),
        ("an overlap beats a chain", ["a:api", "b:api/billing<a"], 3, "one overlap a b api"),
        ("an overlap beats small", ["a:docs", "b:docs"], 3, "one overlap a b docs"),
        ("small beats a chain", ["a:README.md", "b:docs<a"], 3, "one small 2"),
        ("two new folders", ["a:mobile", "b:desktop"], 3, "split 2 [a,b]"),
        ("the whole project beside a new folder", ["a:.", "b:mobile"], 3, "one overlap a b ."),
        ("a chain beats one at once", ["a:api/webhooks", "b:web/checkout<a"], 1, "one sequential"),
    ]

    func testThirtyFixturePlansGiveTheirShapes() {
        XCTAssertEqual(fixtures.count, 30)
        XCTAssertEqual(Set(fixtures.map(\.name)).count, 30, "each fixture says something of its own")
        for fixture in fixtures {
            let shape = MissionShaper.shape(fixture.steps.map(s), files: files, maxAgents: fixture.max)
            XCTAssertEqual(summary(shape), fixture.want, fixture.name)
        }
    }

    func testTheReasonsReadAsPlainWords() {
        XCTAssertEqual(MissionShaper.Reason.overlap("api", "web", path: "web/plans").words, "api and web both change web/plans: one agent")
        for reason in [MissionShaper.Reason.singleStep, .small(files: 2), .sequential, .oneAtOnce] {
            XCTAssertFalse(reason.words.contains("—"))
            XCTAssertTrue(reason.words.hasSuffix("one agent"))
        }
    }
}
#endif
