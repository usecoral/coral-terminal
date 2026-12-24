import AppKit
import SwiftUI
import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// Plan F.6 (docs/36 §9.2): the catalog lists every block in `UI/Blocks`, each is drawn by its own view there, takes
/// plain values only, and the views it was taken from now draw with it.
@MainActor
final class BlockCatalogTests: XCTestCase {
    private static let ui = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("CoralTerminal/UI")
    private static let blocks = ui.appendingPathComponent("Blocks")

    private static func swiftFiles(in folder: URL) throws -> [URL] {
        try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    private static func declares(_ type: String, in text: String) -> Bool {
        text.contains(type) && TrustLayerTests.code(text).contains { $0.range(of: #"\bstruct \#(type)\b"#, options: .regularExpression) != nil }
    }

    func testTheCatalogListsEachBlock() {
        XCTAssertEqual(CoralBlock.allCases.map(\.name), [
            "coral/stat", "coral/list-row", "coral/agent-row", "coral/code", "coral/banner", "coral/empty-state",
            "coral/header", "coral/note", "coral/markdown", "coral/code-file", "coral/code-row", "coral/key-hints",
            "coral/menu-row", "coral/filter-chip", "coral/small-button", "coral/project-title",
            "coral/strip-tabs", "coral/strip-button", "coral/status-card", "coral/headline", "coral/ranked-row",
        ])
        for block in CoralBlock.allCases {
            XCTAssertTrue(block.view.hasSuffix("Block"), block.name)
            XCTAssertFalse(block.summary.isEmpty, block.name)
            // Lifted from a view the window had, or drawn for mods from Figma (B3) and named as such.
            XCTAssertEqual(block.takenFrom.isEmpty, CoralBlock.drawnForMods.contains(block), "\(block.name) is taken from an existing view")
        }
    }

    /// Each block is its own file in `UI/Blocks`, and nothing there is left out of the catalog.
    func testEveryBlockFileIsInTheCatalog() throws {
        let files = try Self.swiftFiles(in: Self.blocks)
        let names = Set(files.map { $0.deletingPathExtension().lastPathComponent })
        XCTAssertEqual(names, Set(CoralBlock.allCases.map(\.view) + ["BlockCatalog", "BlockTree", "BlockDerived"]))
        for block in CoralBlock.allCases {
            let text = try String(contentsOf: Self.blocks.appendingPathComponent("\(block.view).swift"), encoding: .utf8)
            XCTAssertTrue(Self.declares(block.view, in: text), "\(block.view).swift declares \(block.view)")
        }
    }

    /// Blocks take plain values and view content, so a data source or a Part can fill them: no model, actions or
    /// window state, by name or through the environment. The environment gives them only how to draw.
    func testBlocksTakePlainValues() throws {
        let window = ["WorkspaceReading", "WorkspaceModel", "CoralActions", "WorkspaceUI", "CoralData", "TerminalDatabase",
                      "TerminalSettings", "@EnvironmentObject", "@Bindable", "@Binding", "@ObservedObject", "@StateObject"]
        let drawing: Set = ["accessibilityReduceMotion", "colorScheme", "layoutDirection", "chatColumnWidth"]
        for file in try Self.swiftFiles(in: Self.blocks) {
            let lines = TrustLayerTests.code(try String(contentsOf: file, encoding: .utf8))
            for name in window where lines.contains(where: { $0.range(of: #"\#(name)\b"#, options: .regularExpression) != nil }) {
                XCTFail("\(file.lastPathComponent) names \(name)")
            }
            for line in lines where line.contains("@Environment(") {
                // An observable object (`@Environment(Model.self)`) is window state too.
                guard let match = line.range(of: #"@Environment\(\\\.(\w+)\)"#, options: .regularExpression) else {
                    XCTFail("\(file.lastPathComponent) reads an object from the environment")
                    continue
                }
                let key = line[match].dropFirst("@Environment(\\.".count).dropLast()
                XCTAssertTrue(drawing.contains(String(key)), "\(file.lastPathComponent) reads \(key) from the environment")
            }
        }
    }

    /// A trust surface draws itself, so no change to a block reaches it and nothing built from blocks looks like one.
    func testNoTrustSurfaceUsesABlock() throws {
        for file in try Self.swiftFiles(in: Self.ui.appendingPathComponent("Trust")) {
            let lines = TrustLayerTests.code(try String(contentsOf: file, encoding: .utf8))
            for block in CoralBlock.allCases where lines.contains(where: { $0.contains("\(block.view)(") }) {
                XCTFail("\(file.lastPathComponent) draws with \(block.view)")
            }
        }
    }

    /// The views each block was lifted from now draw with it, so the window and the catalog can't drift apart.
    func testTheViewsTheyCameFromUseThem() throws {
        let files = try Self.swiftFiles(in: Self.ui).filter { !$0.path.contains("/UI/Blocks/") }
        let texts = try files.map { try String(contentsOf: $0, encoding: .utf8) }
        for block in CoralBlock.allCases {
            for source in block.takenFrom {
                let text = try XCTUnwrap(texts.first { Self.declares(source, in: $0) }, "\(source) is in UI/")
                // The source's own declaration up to the next top-level type.
                let start = try XCTUnwrap(text.range(of: #"\bstruct \#(source)\b"#, options: .regularExpression))
                let rest = text[start.upperBound...]
                let end = rest.range(of: #"\n(@\w+ +)*((private|fileprivate|internal|public) +)?(final +)?(struct|enum|class|actor|protocol|extension) "#,
                                     options: .regularExpression)?.lowerBound ?? rest.endIndex
                // Directly, or through its source's tree: then the tree tests below show the source makes that block.
                if let made = Self.treeBlocks[source] {
                    XCTAssertTrue(rest[..<end].contains("BlockView("), "\(source) draws its tree")
                    XCTAssertTrue(made.contains(block), "\(source)'s source makes \(block.name)")
                } else {
                    XCTAssertTrue(rest[..<end].contains("\(block.view)("), "\(source) draws with \(block.view)")
                }
            }
        }
    }

    /// Every block draws in all three token sets (P0.5): Light, Dark, and each of them with Increase Contrast.
    func testEachBlockRendersInEveryTokenSet() throws {
        // Built anew for each set, so nothing is resolved before the set is in force.
        func views() -> [(CoralBlock, AnyView)] {
            [
                (.stat, AnyView(StatBlock(value: 1, label: "needs you", dot: Theme.needs))),
                (.listRow, AnyView(ListRowBlock(value: ":3000", label: "api dev server", note: "Claude 1"))),
                (.agentRow, AnyView(AgentRowBlock(kind: .claudeCode, status: .needsYou, name: "Claude 1", place: "core-api",
                                                  line: "Wants to run the tests"))),
                (.code, AnyView(CodeBlock(text: "let x = 1\nprint(x)", language: "swift", width: 400))),
                (.banner, AnyView(BannerBlock(tint: Theme.needs, title: "Claude Code didn't start", line: "Not found") {
                    CTButton("Dismiss") {}
                })),
                (.emptyState, AnyView(EmptyStateBlock(title: "Nothing here yet", line: "Send Claude 1 a message."))),
                (.header, AnyView(HeaderBlock(title: "Needs you", count: 2))),
                (.note, AnyView(NoteBlock(text: "Nothing needs you"))),
                (.markdown, AnyView(MarkdownBlock(blocks: ReplyBlock.make("# Bench\n\nRuns **nightly**."))
                    .frame(height: 120))),
                (.codeFile, AnyView(CodeFileBlock(lines: [AttributedString("select 1;"), AttributedString("select 2;")])
                    .frame(height: 80))),
                (.codeRow, AnyView(CodeRowBlock(language: "sql", line: "select 1;", place: "0042_bench.sql · 9:14",
                                                strong: true))),
                (.keyHints, AnyView(KeyHintsBlock(hints: [.init(key: "↵", label: "copy"), .init(key: "esc", label: "close")]))),
                (.menuRow, AnyView(MenuRowBlock(selected: true, action: {}) { ListRowBlock(value: ":3000", label: "api dev server") })),
                (.filterChip, AnyView(FilterChipBlock(title: "core-api only", on: true) {})),
                (.smallButton, AnyView(SmallButtonBlock(title: "Stop") {})),
                (.projectTitle, AnyView(ProjectTitleBlock(name: "core-api", color: Color(rgb: RGB(hex: 0xE5584A))))),
                (.stripTabs, AnyView(StripTabsBlock { Text("Claude 1") })),
                (.stripButton, AnyView(StripButtonBlock(kind: .home(selected: true)) {})),
                (.statusCard, AnyView(StatusCardBlock(kind: .claudeCode, status: .needsYou, name: "Claude 1", place: "main",
                                                      line: "Add the orders migration"))),
                (.headline, AnyView(HeadlineBlock(title: "Add the orders migration", kicker: "Waiting on you",
                                                  byline: "By Claude 1 · on main", status: .needsYou, lead: true))),
                (.rankedRow, AnyView(RankedRowBlock(rank: 1, name: "Codex 1", kind: .codex, line: "Fix the flaky auth test",
                                                    value: "41", status: .working))),
            ]
        }
        XCTAssertEqual(views().map(\.0), CoralBlock.allCases)
        /// Each block as a PNG in light and in dark.
        func pngs(contrast: Bool) throws -> [[Data]] {
            let was = (Theme.increaseContrast, Theme.contrastForced)
            Theme.increaseContrast = contrast
            Theme.contrastForced = true
            defer { (Theme.increaseContrast, Theme.contrastForced) = was }
            return try views().map { block, view in
                try [ColorScheme.light, .dark].map { scheme in
                    let renderer = ImageRenderer(content: view.frame(width: 480).padding(8).background(Theme.canvas)
                        .environment(\.colorScheme, scheme))
                    let image = try XCTUnwrap(renderer.cgImage, block.name)
                    XCTAssertGreaterThan(image.height, 8, block.name)
                    return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                }
            }
        }
        let plain = try pngs(contrast: false), strong = try pngs(contrast: true)
        for (index, block) in CoralBlock.allCases.enumerated() {
            XCTAssertNotEqual(plain[index][0], plain[index][1], "\(block.name) follows light and dark")
            XCTAssertNotEqual(strong[index][0], strong[index][1],
                              "\(block.name) follows light and dark with Increase Contrast")
        }
        let changed = CoralBlock.allCases.indices.filter { plain[$0] != strong[$0] }.map { CoralBlock.allCases[$0].name }
        XCTAssertFalse(changed.isEmpty, "Increase Contrast is a set of its own: some block must draw differently")
        print("Increase Contrast changes \(changed.count) of \(CoralBlock.allCases.count) blocks: \(changed)")
    }

    // MARK: Screens 3 and 11 as trees (P0.4)

    /// The panels that draw a source's tree, and every block that source makes; the tests below check each source
    /// against its line here, the catalog test above each `takenFrom` against it.
    private static let treeBlocks: [String: Set<CoralBlock>] = [
        "NeedsMenu": [.header, .agentRow, .note],
        "FilePane": [.emptyState, .markdown, .codeFile, .note],
        "AllCodePanel": [.note, .codeRow, .code, .keyHints],
    ]
    private static var made: [String: Set<CoralBlock>] = [:]

    private func record(_ panel: String, _ tree: BlockTree) {
        XCTAssertEqual(tree.nodes.count, tree.root.children.count, "\(panel): every node of the tree is one the window draws")
        for node in tree.root.children where node.isBlock {
            XCTAssertEqual(CoralBlocks.catalog.block(node.type)?.problems(withPanelNode: node), [], "\(panel) \(node.type)")
        }
        Self.made[panel, default: []].formUnion(tree.nodes.compactMap(\.value.block))
        XCTAssertTrue(Self.made[panel]!.isSubset(of: Self.treeBlocks[panel]!), "\(panel) makes only its blocks")
    }

    /// Every source makes each block its line names, across the states the tests below build.
    func testEverySourceMakesTheBlocksItNames() async throws {
        try testNeedsYouIsATreeOfBlocks()
        try testNothingNeedsYouIsANote()
        try await testAFileIsATreeOfBlocks()
        testAllCodeIsATreeOfBlocks()
        for (panel, blocks) in Self.treeBlocks { XCTAssertEqual(Self.made[panel], blocks, panel) }
    }

    /// Every catalog block but the banner can be a node; each node's value names its block.
    func testEveryValueBlockIsANode() {
        let values: [BlockValue] = [
            .header(title: "t", count: 1), .stat(value: 1, label: "l"), .listRow(value: "v", label: "l", note: nil),
            .agentRow(kind: .codex, status: .working, name: "n", place: nil, placeColor: nil, line: "l"),
            .code(CodeContent("x", info: nil)), .codeFile(text: "", language: nil),
            .codeRow(language: "sql", line: "l", place: "p", strong: false), .markdown(text: ""),
            .note(text: "n", style: .small, numeric: false), .keyHints([]),
            .emptyState(title: "t", line: nil, compact: false), .projectTitle(name: "core-api", color: nil),
            .statusCard(kind: .codex, status: .done, name: "n", place: nil, line: "l"),
            .headline(title: "t", kicker: nil, byline: nil, status: nil, lead: false),
            .rankedRow(rank: 2, name: "n", kind: nil, line: nil, value: nil, status: nil),
        ]
        // The banner and the blocks a person presses are drawn from their node, with the panel's own actions; the tab
        // strip's from its live window.
        XCTAssertEqual(Set(values.compactMap(\.block)),
                       Set(CoralBlock.allCases).subtracting([.banner]).subtracting(CoralBlock.controls).subtracting(CoralBlock.strip))
        XCTAssertNil(BlockValue.loading.block)
    }

    // MARK: P2.1: the trees are CoralParts trees

    /// The window's catalog and the shared descriptors (`CoralBlocks`, which the iPhone reads too) name the same blocks.
    func testTheSharedCatalogNamesTheSameBlocks() {
        XCTAssertEqual(Set(CoralBlocks.all.map(\.name)), Set(CoralBlock.allCases.map(\.name)))
        for block in CoralBlock.allCases {
            XCTAssertEqual(CoralBlocks.catalog.block(block.name)?.summary, block.summary, block.name)
        }
    }

    /// Every value becomes a node that names its block with the inputs the shared descriptor asks for, survives JSON,
    /// and reads back as the same value: what a panel draws after the round trip is what it drew before.
    func testEveryValueIsAPlainNodeAndBack() throws {
        let values: [BlockValue] = [
            .header(title: "Needs you", count: 2), .header(title: "Servers", count: nil), .stat(value: 3, label: "working"),
            .listRow(value: ":3000", label: "api dev server", note: "Claude 1"), .listRow(value: "v", label: "l", note: nil),
            .agentRow(kind: .codex, status: .needsYou, name: "Codex 2", place: "core-api", placeColor: RGB(hex: 0xE8593C),
                      line: "Wants to run a migration"),
            .agentRow(kind: .shell, status: .idle, name: "Terminal", place: nil, placeColor: nil, line: ""),
            .code(CodeContent("select 1;\nselect 2;", info: "sql")), .code(CodeContent("+a\n-b", info: "diff README.md")),
            .code(CodeContent("plain", info: nil)),
            .codeFile(text: "let a = 1\n", language: "swift"), .codeFile(text: "# Notes\n", language: nil),
            .codeRow(language: "sh", line: "npm test", place: "Reply", strong: true),
            .codeRow(language: "code", line: "x", place: "p", strong: false),
            .markdown(text: "# Notes\n\nOne line.\n"),
            .note(text: "2 blocks", style: .small, numeric: true), .note(text: "Nothing needs you", style: .body, numeric: false),
            .keyHints(AllCodeSource.hints), .keyHints([]),
            .emptyState(title: "File not found", line: "It was moved or deleted.", compact: true),
            .emptyState(title: "t", line: nil, compact: false), .projectTitle(name: "web-app", color: RGB(hex: 0x2F6FD6)),
            .statusCard(kind: .claudeCode, status: .needsYou, name: "Claude 1", place: "main", line: "Add the orders migration"),
            .statusCard(kind: .shell, status: .idle, name: "Terminal", place: nil, line: ""),
            .headline(title: "Add the orders migration", kicker: "Waiting on you", byline: "By Claude 1", status: .needsYou, lead: true),
            .headline(title: "t", kicker: nil, byline: nil, status: nil, lead: false),
            .rankedRow(rank: 1, name: "Codex 1", kind: .codex, line: "Fix the flaky auth test", value: "41", status: .working),
            .rankedRow(rank: 12, name: "n", kind: nil, line: nil, value: "gold", status: nil),
            .projectTitle(name: "p", color: nil), .loading,
        ]
        XCTAssertEqual(Set(values.compactMap(\.block)),
                       Set(CoralBlock.allCases).subtracting([.banner]).subtracting(CoralBlock.controls).subtracting(CoralBlock.strip))
        let tree = BlockTree(nodes: values.enumerated().map { BlockNode(id: "n\($0)", value: $1, pickable: $0 % 2 == 0) })
        let back = try PartTree.read(try PartTree.write(tree.root))
        XCTAssertEqual(back, tree.root, "the tree is plain JSON")
        XCTAssertEqual(back.children.compactMap(BlockNode.init).map(\.value), values)
        XCTAssertEqual(tree.nodes.map(\.id), values.indices.map { "n\($0)" })
        XCTAssertEqual(tree.pickable.count, (values.count + 1) / 2)
        for node in tree.root.children where node.isBlock {
            let descriptor = try XCTUnwrap(CoralBlocks.catalog.block(node.type), node.type)
            XCTAssertEqual(descriptor.problems(withPanelNode: node), [], node.type)
        }
        // A node the window can't read is left out, never drawn wrong.
        XCTAssertNil(BlockNode(PartNode("coral/header", key: "x")), "a header needs its title")
        XCTAssertNil(BlockNode(PartNode("coral/header", props: ["title": .string("t")])), "a node needs a key")
        XCTAssertNil(BlockNode(PartNode("you/pr-card", key: "x")))
        XCTAssertNil(BlockNode(PartNode("coral/agent-row", key: "x", props: [
            "agent": .string("skynet"), "status": .string("idle"), "name": .string("n"), "line": .string("l")])))
    }

    /// The file pane's blocks draw from the tree's text exactly what the reader made: the same colored lines and the
    /// same Markdown blocks, so the pane looks as it did when the tree held them.
    func testAFileDrawsTheSameFromItsText() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BlockTree-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let sql = folder.appendingPathComponent("up.sql")
        try "create table t (\n\tid int -- key\n);\n".write(to: sql, atomically: true, encoding: .utf8)
        let code = FileDoc(path: sql.path, agentName: "Claude 1")
        await code.refresh()
        guard case .codeFile(let text, let language)? = FileSource.tree(code).node("@content")?.value else { return XCTFail("code file") }
        XCTAssertEqual(language, "sql")
        XCTAssertEqual(BlockDerived.lines(text, language: language), code.lines)
        XCTAssertEqual(BlockDerived.makeLines(text, language: language), code.lines, "also when nothing was remembered")
        XCTAssertEqual(code.lines.count, 3)

        let md = folder.appendingPathComponent("NOTES.md")
        try "# Notes\n\n```sh\nnpm test\n```\n".write(to: md, atomically: true, encoding: .utf8)
        let doc = FileDoc(path: md.path, agentName: "Claude 1")
        await doc.refresh()
        guard case .markdown(let rendered)? = FileSource.tree(doc).node("@content")?.value else { return XCTFail("markdown") }
        XCTAssertEqual(BlockDerived.markdown(rendered), doc.blocks)
        XCTAssertEqual(ReplyBlock.make(rendered), doc.blocks)
        doc.mode = .source
        guard case .codeFile(let source, let none)? = FileSource.tree(doc).node("@content")?.value else { return XCTFail("source") }
        XCTAssertNil(none, "Markdown source is shown plain")
        XCTAssertEqual(BlockDerived.lines(source, language: none), doc.lines)
    }

    /// The pixels: the three blocks whose inputs became plain text (a file's code, its Markdown, a code block) draw
    /// from a tree that went through JSON exactly what they drew when the tree held the reader's own lines and blocks.
    func testTheTreeDrawsTheSamePixels() throws {
        let sql = "create table t (\n\tid int -- key\n);\nselect 'a' from t;"
        let notes = "# Bench\n\nRuns **nightly**.\n\n- one\n- two\n\n```sh\nnpm test\n```\n"
        let code = CodeContent("let x = 1\nprint(x)", info: "swift")
        // As the panels fed the blocks before P2.1.
        let before: [AnyView] = [
            AnyView(CodeFileBlock(lines: BlockDerived.makeLines(sql, language: "sql")).frame(height: 120)),
            AnyView(MarkdownBlock(blocks: ReplyBlock.make(notes)).frame(height: 220)),
            AnyView(CodeBlock(code: code, width: 400)),
        ]
        let tree = BlockTree(nodes: [
            BlockNode(id: "a", value: .codeFile(text: sql, language: "sql")), BlockNode(id: "b", value: .markdown(text: notes)),
            BlockNode(id: "c", value: .code(code)),
        ])
        let back = try PartTree.read(try PartTree.write(tree.root)).children.compactMap(BlockNode.init)
        XCTAssertEqual(back.count, 3)
        let after: [AnyView] = [
            AnyView(BlockView(back[0].value).frame(height: 120)), AnyView(BlockView(back[1].value).frame(height: 220)),
            AnyView(BlockView(back[2].value).environment(\.chatColumnWidth, 400)),
        ]
        func png(_ view: AnyView, _ scheme: ColorScheme) throws -> Data {
            let renderer = ImageRenderer(content: view.frame(width: 480).padding(8).background(Theme.canvas)
                .environment(\.colorScheme, scheme))
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertGreaterThan(image.height, 40)
            return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        }
        for (index, name) in ["coral/code-file", "coral/markdown", "coral/code"].enumerated() {
            for scheme in [ColorScheme.light, .dark] {
                XCTAssertEqual(try png(before[index], scheme), try png(after[index], scheme), "\(name) in \(scheme)")
            }
            XCTAssertNotEqual(try png(after[index], .light), try png(after[index], .dark), "\(name) draws something")
        }
    }

    func testNeedsYouIsATreeOfBlocks() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let items = model.needsYouItems()
        XCTAssertFalse(items.isEmpty)
        let tree = NeedsSource.tree(model, selection: 0)
        record("NeedsMenu", tree)
        XCTAssertEqual(tree.nodes.map { $0.value.block }, [.header] + items.map { _ in .agentRow } + [.note])
        XCTAssertEqual(tree.pickable.map(\.id), items.map(\.id), "rows open by tab id")
        XCTAssertEqual(tree.node("@header")?.value, .header(title: "Needs you", count: items.count))
        XCTAssertEqual(NeedsSource.tree(model, selection: 1).node("@hint")?.value,
                       .note(text: "↵ opens it", style: .small, numeric: false))
    }

    func testNothingNeedsYouIsANote() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        for item in model.needsYouItems() { model.answerAsk(for: item.id) }
        XCTAssertEqual(model.needsYouItems().map(\.id), [], "answering clears needs you")
        let tree = NeedsSource.tree(model, selection: 0)
        record("NeedsMenu", tree)
        XCTAssertEqual(tree.nodes.map(\.id), ["@header", "@empty"])
        XCTAssertEqual(tree.node("@header")?.value, .header(title: "Needs you", count: nil))
    }

    func testAFileIsATreeOfBlocks() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BlockTree-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let md = folder.appendingPathComponent("NOTES.md")
        try "# Notes\n\nOne line.\n".write(to: md, atomically: true, encoding: .utf8)
        let doc = FileDoc(path: md.path, agentName: "Claude 1")
        XCTAssertEqual(FileSource.tree(doc).nodes.map(\.value), [.loading])
        await doc.refresh()
        var tree = FileSource.tree(doc)
        record("FilePane", tree)
        XCTAssertEqual(tree.nodes.map { $0.value.block }, [.markdown, .note])
        XCTAssertEqual(tree.node("@count")?.value, .note(text: "3 lines", style: .small, numeric: true))
        doc.mode = .source
        tree = FileSource.tree(doc)
        record("FilePane", tree)
        XCTAssertEqual(tree.node("@content")?.value.block, .codeFile)

        let gone = FileDoc(path: folder.appendingPathComponent("gone.sql").path, agentName: "Claude 1")
        await gone.refresh()
        record("FilePane", FileSource.tree(gone))
        XCTAssertEqual(FileSource.tree(gone).nodes.map(\.value),
                       [.emptyState(title: "File not found", line: "It was moved or deleted.", compact: true)])
    }

    func testAllCodeIsATreeOfBlocks() {
        let a = AllCodeEntry(id: "r1#0", itemID: "r1", code: CodeContent("select 1;\nselect 2;", info: "sql"), at: nil)
        let b = AllCodeEntry(id: "r2#0", itemID: "r2", code: CodeContent("npm test", info: "sh"), at: nil)
        let tree = AllCodeSource.tree([a, b], picked: b, query: "", files: [:])
        record("AllCodePanel", tree)
        XCTAssertEqual(tree.nodes.map { $0.value.block }, [.note, .codeRow, .codeRow, .code, .keyHints])
        XCTAssertEqual(tree.pickable.map(\.id), ["r1#0", "r2#0"])
        XCTAssertEqual(tree.node("r2#0")?.value,
                       .codeRow(language: "sh", line: "npm test", place: "Reply", strong: true))
        XCTAssertEqual(tree.node("@preview:r2#0")?.value, .code(b.code))
        XCTAssertEqual(tree.node("@count")?.value, .note(text: "2 blocks", style: .small, numeric: true))

        let none = AllCodeSource.tree([], picked: nil, query: "zzz", files: [:])
        record("AllCodePanel", none)
        XCTAssertEqual(none.nodes.map(\.id), ["@count", "@empty", "@hints"])
        XCTAssertEqual(none.node("@empty")?.value, .note(text: "No code matches “zzz”", style: .body, numeric: false))
    }
}
