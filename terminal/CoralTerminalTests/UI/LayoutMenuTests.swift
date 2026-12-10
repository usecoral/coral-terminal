import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P4.2 step L11 (`docs/36` §10.13, Figma L11.1 to L11.4): the terminal's right-click menu and Coral's notices, in
/// herdr's words. The root says `terminal_menu` and `toast` as a mod's folder and nothing else does; the file is
/// written back as it was said; the menu opens first over a program that takes the mouse unless the terminal sends
/// right-clicks to it; a menu sits at the pointer inside the window; each mod is told what it draws for by the names
/// the guide gives; and Coral's own notices are never a mod's.
@MainActor
final class LayoutMenuTests: XCTestCase {
    private func layout(_ root: String) throws -> CoralLayout {
        try CoralLayout.load(Data("""
            { "name": "x", "api": 2, "root": \(root),
              "sidebar": ["coral/tabs", "coral/projects"],
              "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
            """.utf8))
    }

    private func window(_ keys: String) -> String {
        #"{ "type": "column"\#(keys), "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "row", "children": [ { "type": "block", "content": "coral/sidebar" }, { "type": "block", "content": "coral/canvas" } ] } ] }"#
    }

    private func why(_ root: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        do {
            _ = try layout(root)
            XCTFail("it loaded", file: file, line: line)
            return ""
        } catch {
            return (error as? CoralLayout.LoadError)?.words ?? "\(error)"
        }
    }

    // MARK: The file

    /// herdr's words on the root, as the gallery says them: read, brought to the window's views, written back.
    func testTheRootSaysTheMenuAndTheNotices() throws {
        let loaded = try layout(window(#", "terminal_menu": "sesh-term-menu", "toast": "sesh-toast""#))
        XCTAssertEqual(loaded.root.menu, "sesh-term-menu")
        XCTAssertEqual(loaded.root.notices, "sesh-toast")
        XCTAssertEqual(loaded.menuView?.part, "sesh-term-menu")
        XCTAssertEqual(loaded.noticeView?.part, "sesh-toast")
        // The card that asks before a layout from someone else counts both among the mods it brings.
        XCTAssertEqual(Set(loaded.viewsWithHeader.map(\.part)), ["sesh-term-menu", "sesh-toast"])
        XCTAssertEqual(try CoralLayout.load(JSONEncoder().encode(loaded)), loaded)
        let text = loaded.root.fileText(indent: "")
        XCTAssertTrue(text.contains(#""terminal_menu": "sesh-term-menu", "toast": "sesh-toast""#), text)
        // One mod may be both, as the sample is.
        let both = try layout(window(#", "terminal_menu": "quiet", "toast": "quiet""#))
        XCTAssertEqual(both.viewsWithHeader.map(\.part), ["quiet"])
        // Neither said: Coral's own.
        XCTAssertNil(try layout(window("")).menuView)
    }

    func testOnlyTheRootSaysThemAndOnlyAsAFolder() {
        XCTAssertTrue(why(#"{ "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "row", "terminal_menu": "m", "children": [ { "type": "block", "content": "coral/sidebar" }, { "type": "block", "content": "coral/canvas" } ] } ] }"#)
            .contains("only root says terminal_menu and toast"))
        XCTAssertTrue(why(window(#", "toast": { "mod": "t" }"#)).contains("toast is a mod's folder name"))
        XCTAssertTrue(why(window(#", "terminal_menu": "../menu""#)).contains("terminal_menu is a mod's folder name"))
        XCTAssertTrue(why(window(#", "terminal_menu": "Menu""#)).contains("lowercase letters, digits and dashes"))
        XCTAssertFalse(LayoutNode.notYet.contains("terminal_menu"))
        XCTAssertFalse(LayoutNode.notYet.contains("toast"))
    }

    // MARK: The right-click

    /// The user's pick, 2026-11-14: the menu first, as herdr's; the program gets the click only while the terminal
    /// sends it there and the program takes the mouse; ⇧ opens the menu always.
    func testTheMenuOpensFirst() {
        XCTAssertTrue(SurfaceView.menuOpens(toProgram: false, captured: true, shift: false), "an agent that takes the mouse")
        XCTAssertTrue(SurfaceView.menuOpens(toProgram: false, captured: false, shift: false))
        XCTAssertTrue(SurfaceView.menuOpens(toProgram: true, captured: false, shift: false), "a shell at its prompt")
        XCTAssertFalse(SurfaceView.menuOpens(toProgram: true, captured: true, shift: false), "vim, ticked")
        XCTAssertTrue(SurfaceView.menuOpens(toProgram: true, captured: true, shift: true), "⇧ right-click")
    }

    /// A menu's top left is at the pointer, as a native menu's, and it stays inside the window: above or left of the
    /// pointer near the far edges.
    func testAMenuSitsAtThePointerInsideTheWindow() {
        let window = CGSize(width: 1000, height: 700), size = CGSize(width: 220, height: 260)
        // Two points clear of the pointer, so what the mod draws first is never under it.
        XCTAssertEqual(TerminalMenuLayer.frame(size: size, at: CGPoint(x: 300, y: 200), in: window).origin, CGPoint(x: 302, y: 202))
        let corner = TerminalMenuLayer.frame(size: size, at: CGPoint(x: 900, y: 600), in: window)
        XCTAssertEqual(corner.origin, CGPoint(x: 678, y: 338))
        XCTAssertFalse(corner.contains(CGPoint(x: 900, y: 600)))
        let huge = TerminalMenuLayer.frame(size: CGSize(width: 2000, height: 2000), at: CGPoint(x: 10, y: 10), in: window)
        XCTAssertEqual(huge.origin, CGPoint(x: 8, y: 8))
    }

    /// What a menu's button runs: the terminal's own, then the tab's, by name; never Hand off, which types into the
    /// agent, and nothing that sends words.
    func testWhatAMenuRuns() {
        XCTAssertEqual(TerminalMenuAction.actions, ["terminal.copy", "terminal.paste", "terminal.select_all", "terminal.clear",
                                                    "terminal.right_click"] + PaneHeaderAction.actions)
        XCTAssertFalse(TerminalMenuAction.actions.contains { $0.contains("hand") || $0.contains("send") || $0.contains("type") })
        XCTAssertEqual(NoticeAction.actions, ["notice.act", "notice.close"])
        XCTAssertEqual(PartFiles.places.menuActions, TerminalMenuAction.actions)
        XCTAssertEqual(PartFiles.places.noticeActions, NoticeAction.actions)
    }

    /// A drag or ⌥↑ in a list never runs a command of the menu or the notices, as it never runs a header's (L8).
    func testAReorderNeverRunsTheirCommands() {
        let list = PartNode("stack", children: [PartNode("text"), PartNode("text")])
        for action in TerminalMenuAction.actions + NoticeAction.actions {
            var node = list
            node.props["reorder"] = PartAction(action).value
            XCTAssertNil(PartReorderList.signal(for: node, key: "a", from: 0, to: 1), action)
        }
        var node = list
        node.props["reorder"] = PartAction("layout.toggle", args: ["id": .string("logs")]).value
        XCTAssertNotNil(PartReorderList.signal(for: node, key: "a", from: 0, to: 1))
    }

    // MARK: What each is told

    func testWhatAMenuIsToldOfTheTerminal() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let tab = try XCTUnwrap(model.tabs.first { $0.isAgent })
        let open = UUID()
        let data = PartData.menu(model, tab: tab, open: open, dark: true, face: .terminal, switches: true, changes: false, selection: true, toProgram: false)
        guard case .object(let object) = data, case .object(let target)? = object["target"] else { return XCTFail("no target") }
        XCTAssertEqual(object["slot"], .string(PartGuide.menu))
        XCTAssertEqual(Set(target.keys), Set(PartGuide.targetFields.map(\.name)))
        XCTAssertEqual(target["tab"], .string(tab.id))
        // Each right-click is its own: a tree drawn for the last one is never pressed for this one.
        XCTAssertEqual(target["open"], .string(open.uuidString))
        XCTAssertEqual(target["selection"], .bool(true))
        XCTAssertEqual(target["face"], .string("terminal"))
        XCTAssertEqual(Set(object.keys), Set(PartGuide.data.map(\.name) + ["target"]))
    }

    func testWhatANoticesModIsTold() {
        let model = WorkspaceModel(source: SampleWorkspace())
        let toast = Toast(text: "Moved to Search speed", action: "Undo", key: "⌘Z", plain: true)
        guard case .object(let object) = PartData.notice(model, toast: toast, dark: false),
              case .object(let notice)? = object["notice"] else { return XCTFail("no notice") }
        XCTAssertEqual(object["slot"], .string(PartGuide.notice))
        XCTAssertEqual(Set(notice.keys), Set(PartGuide.noticeFields.map(\.name)))
        XCTAssertEqual(notice["id"], .string(toast.id.uuidString))
        XCTAssertEqual(notice["level"], .string("info"))
        // No action: no `action` or `key` field, as herdr's props leave them out.
        guard case .object(let plain)? = (PartData.notice(model, toast: Toast(text: "Copied"), dark: false)).object?["notice"] else { return XCTFail() }
        XCTAssertNil(plain["action"])
    }

    /// Notices fail closed: only the ones marked plain go to a layout's mod, and none of those names a path, the
    /// clipboard, an ask or whether words reached an agent. A new notice is Coral's until it is marked.
    func testOnlyPlainNoticesGoToAMod() throws {
        XCTAssertFalse(Toast(text: "Copied ~/code/secret").plain)
        XCTAssertEqual(Toast(text: "Moved", plain: true).level, "info")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CoralTerminal")
        let files = try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".swift") }
        var plain: [String] = []
        for file in files {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            for (index, line) in lines.enumerated() where line.contains("plain: true") && !line.contains("SquareButton") {
                // The Toast( it closes may start a line or two above.
                let near = lines[max(0, index - 2)...index].joined(separator: " ")
                guard let start = near.range(of: "Toast(text:", options: .backwards) else { continue }
                let said = String(near[start.lowerBound...])
                plain.append(said)
                for word in ["path", "Copied", "clipboard", "Allowed", "answer", "Sent to", "Pasted", "reach", "hook", "layout file"] {
                    XCTAssertFalse(said.contains(word), "\(file): \(said)")
                }
            }
        }
        // Moved (twice: in a project, and to another in All), ungrouped, grouped, opened, started, reopened, added
        // (twice), undid, switched, not in this build (twice), the sample; the text's size and the chat's (K3+++);
        // History's undid or redid, and its start over at the cap (V1.1); a gallery install's Undo or Restore (P8.4).
        XCTAssertEqual(plain.count, 19, plain.joined(separator: "\n"))
    }

    // MARK: The guide

    func testTheGuideSaysTheMenuAndTheNotices() throws {
        var template = Array((NSTemporaryDirectory() + "menu.XXXXXX").utf8CString)
        let root = URL(fileURLWithPath: try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) }))
        defer { try? FileManager.default.removeItem(at: root) }
        let guide = PartGuide.agentsMarkdown(PartFiles.guideHost(for: ConfigFolder(url: root.appendingPathComponent("Config"))))
        for line in ["`\"terminal_menu\": \"<folder>\"`", "`button(\"Copy\", { action: { action: \"terminal.copy\" } })`",
                     "the mod never sees the selection or the clipboard", "on a link Coral's menu always opens",
                     "`\"toast\": \"<folder>\"`", "runs `notice.act`", "Only plain notices come to it",
                     "the terminal clicked as `target`: " + PartGuide.targetFields.map { "`\($0.name)`" }.joined(separator: ", ")] {
            XCTAssertTrue(guide.contains(line), line)
        }
        XCTAssertFalse(guide.contains("\u{2014}"))
    }
}

private extension JSONValue {
    var object: [String: JSONValue]? {
        if case .object(let fields) = self { return fields }
        return nil
    }
}
