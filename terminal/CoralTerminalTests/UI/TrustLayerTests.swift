import SwiftUI
import XCTest
@testable import CoralTerminal

/// Plan F.4 (docs/36 §11): only the trust layer (`UI/Trust`) dims the window or a page and presents window-level
/// modals. A lookalike card drawn anywhere else never comes with the dim.
@MainActor
final class TrustLayerTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("CoralTerminal")

    /// What presents a modal: SwiftUI's sheets, alerts, dialogs and file pickers, and AppKit's sheets, modal runs
    /// and panels. `Self.alert(kind:)` is `AgentAlerts`' own function.
    private static let presenting = #"(?<!Self)\.(sheet|alert|confirmationDialog|fullScreenCover|fileImporter|"#
        + #"fileExporter|fileMover)\(|^(sheet|alert|confirmationDialog|fullScreenCover)\(|"#
        + #"beginSheet|beginCriticalSheet|beginModalSession|\.runModal\b|\.begin\s*\{|\.begin\(completionHandler"#
    /// What dims: black at a lower opacity, in each way SwiftUI and AppKit can spell it, also across two lines.
    /// Opaque black (a mask) is not a dim.
    private static let dimming = #"black\.(opacity|withAlphaComponent)\(|\.fill\((Color)?\.black\)\.opacity\(\s*0?\.\d|"#
        + #"\bColor\.black\s*$|(NS)?Color\(white: *0(\.0+)?\s*,"#
    /// A shadow's color is not a dim.
    private static let shadowColor = #"\.shadow\(color: *(Color)?\.black\.opacity\([^)]*\)"#
    /// Black tokens that aren't dims, line by line: shadows, text on amber, masks, the Secure Input badge, the menu bar
    /// icon, and the trust layer's own scrim, which only `UI/Trust` may use (`callers`).
    private static let notDims: Set<String> = [
        "Theme.swift: static let toastShadow = Color.black.opacity(0.22)",
        "Theme.swift: static let paneShadow = Color.black.opacity(0.28)",
        "Theme.swift: static let knobShadow = Color.black.opacity(0.2)",
        "Theme.swift: static let onNeeds = Color.black.opacity(0.8)",
        "Theme.swift: static let scrim = Color.black",
        "Theme.swift: static let mask = Color.black",
        "Theme.swift: static let secureBadgeNS = NSColor.black.withAlphaComponent(0.45)",
        // The preview's phone (T5.21 LP11): its shadow, the status bar's words and the camera, all opaque or a shadow.
        "PreviewPalette.swift: static let phoneShadow = Color.black.opacity(0.45)",
        "PreviewPalette.swift: static let phoneInk = Color.black",
        "PreviewPalette.swift: static let phoneCamera = Color.black",
        // Screenshot's dim over the screens: the color only; ScreenshotOverlay (UI/Trust) draws it.
        "PreviewPalette.swift: static let overlayDim = NSColor.black.withAlphaComponent(0.35)",
        // The menu bar icon's dimmed cursor dot (AppIcon.icon's cursor-dim at 45%), inside a template image.
        "MenuBarItem.swift: NSColor(white: 0, alpha: alpha).setFill()",
    ]

    /// The trust layer's entry points and the only files outside it that may use each. A new caller is a change
    /// made here, in review, never a quiet one.
    private static let callers: [String: Set<String>] = [
        "TrustScrim": [],
        "Theme.scrim": [],
        // Black tokens that could pass for a dim: each stays with what it is for.
        "Theme.mask": ["Sidebar.swift", "ReplyBlocks.swift", "TabStrip.swift", "AgentGlyphs.swift"],
        "Theme.onNeeds": ["AgentRail.swift"],
        "Theme.knobShadow": ["FormCard.swift", "PermissionsPage.swift", "PartNodeView.swift"],
        "Theme.toastShadow": ["ToastView.swift", "ChangesSplit.swift", "PreviewPane.swift", "PreviewDraw.swift"],
        "Theme.paneShadow": ["MissionPlanPane.swift"],
        "Theme.secureBadgeNS": [],
        "TrustWindowLayer": ["WorkspaceView.swift"],
        "TrustPageSheet": ["PermissionsPage.swift", "TerminalSettingsPage.swift", "MemoryPage.swift"],
        // TG2, TG4: More themes and a theme link's Add sheet, over Settings › Appearance.
        "trustSheet": ["Composer.swift", "SavedPromptsPage.swift", "AppearancePage.swift", "ThemeCards.swift"],
        "TrustSheets": ["MissionPlanPane.swift", "ModFiles.swift", "PrivacyActions.swift", "SettingsEffects.swift", "TerminalSettingsSheets.swift",
                        "SampleMenu.swift", "WorkspaceWindowController.swift",
                        // K3+: Remove from Coral… asks on the window's sheet, as closing a group does.
                        "WorkspaceWindowController+K3Plus.swift",
                        // First run: Open another folder… picks a folder on the window's sheet.
                        "OnboardingWindow.swift",
                        // T2.11: All's Choose a Folder… for where Home's Terminals start.
                        "TabContextMenu.swift",
                        // The New agent card's paperclip picks files on the window's sheet.
                        "StartCard.swift",
                        // AS7 (docs/41 §4): stopping a lead whose started tabs still work asks on the window's sheet.
                        "StopTreeSheet.swift",
                        // T5.21: a preview page's alert, confirm and file picker go up on the window's sheet.
                        "PreviewModel.swift",
                        "ScreenshotFlow.swift"],
        // MS: the plan pane dims the window behind it, as the quick composer does.
        "SlotDim": ["MainPane.swift", "QuickComposer.swift", "MissionPlanPane.swift", "PreviewPane.swift"],
        "PasteConfirmation": ["GhosttyRuntime.swift"],
        // T0.13: the card that ends or keeps the agents when Login Items turns the host off.
        "LoginItemsOffCard": ["MainPane.swift"],
        // P2.5: the consent card for a mod's powers, drawn only by the trust layer's window layer.
        "ModConsentCard": [],
        // MEM4.1: the consent card for Coral Memory, drawn only over Settings › Memory via TrustPageSheet.
        "MemoryConsentCard": ["MemoryPage.swift"],
        // AS4 (docs/41 §2.5): the card an agent's first start in a project waits on, drawn only by the trust layer.
        "AgentStartCard": [],
        // docs/39 section 3.3: the card a view's action waits on, drawn only by the trust layer; asked for only by the
        // window actions, and armed and answered by the window's own keys and clicks.
        "ModActionConfirm": [],
        "ModActionAsks": ["ModWindowActions.swift", "WorkspaceWindowController.swift", "WorkspaceView.swift", "PartsManager.swift",
                          "CommandList.swift", "ModKeyCommands.swift",
                          // P8.4: the install card only asks whether one is up, so it never opens under it.
                          "WorkspaceUI+Gallery.swift",
                          // K10+: a mod's own text for an agent asks on the same card, with the text shown whole.
                          "ModAgentSends.swift",
                          // P4.6 c: an edited copy of Running servers' Stop, Start and Open ask on it (docs/39, the server rule).
                          "ServersPiece.swift"],
    ]

    /// Each text's code, kept: several tests read the same few hundred files.
    private static var scanned: [String: [String]] = [:]

    /// `text`'s code, line by line: block and line comments go, and string literals keep only their quotes.
    static func code(_ text: String) -> [String] {
        if let kept = scanned[text] { return kept }
        let open = text.contains("/*")
            ? text.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression) : text
        let lines = open.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            // Most lines hold no string and no comment, or are all comment: the walk below is slow in a Debug build.
            let bare = line.trimmingCharacters(in: .whitespaces)
            if bare.hasPrefix("//") { return "" }
            if !bare.contains("\""), !bare.contains("//") { return bare }
            var kept = ""
            var inString = false
            var previous: Character = " "
            for c in line {
                if c == "\"", previous != "\\" {
                    inString.toggle()
                    kept.append(c)
                } else if !inString, c == "/", previous == "/" {
                    kept.removeLast()
                    break
                } else if !inString {
                    kept.append(c)
                }
                previous = c
            }
            return kept.trimmingCharacters(in: .whitespaces)
        }
        scanned[text] = lines
        return lines
    }

    /// Every match of `presenting` or `dimming` holds one of these: lines without one skip the slow patterns. A new
    /// alternative in either pattern needs its word here (`testTheCheckCatchesEachKind` has a line for each kind).
    private static let words = ["sheet(", "alert(", "confirmationDialog(", "fullScreenCover(", "fileImporter(", "fileExporter(",
                                "fileMover(", "beginSheet", "beginCriticalSheet", "beginModalSession", ".runModal", ".begin",
                                "black", "Color(white:"]

    /// The lines of `text` that present a modal or draw a dim, comments left out.
    static func offenses(in text: String) -> [String] {
        code(text).filter { line in
            guard words.contains(where: { line.contains($0) }) else { return false }
            let bare = line.replacingOccurrences(of: shadowColor, with: "", options: .regularExpression)
            return line.range(of: presenting, options: .regularExpression) != nil
                || bare.range(of: dimming, options: .regularExpression) != nil
        }
    }

    private func appFiles() throws -> [URL] {
        let files = try XCTUnwrap(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 100)
        return files
    }

    func testOnlyTheTrustLayerPresentsOrDims() throws {
        var offenders: [String] = []
        for file in try appFiles() where !file.path.contains("/UI/Trust/") {
            let text = try String(contentsOf: file, encoding: .utf8)
            offenders += Self.offenses(in: text).map { "\(file.lastPathComponent): \($0)" }
        }
        XCTAssertEqual(offenders.filter { !Self.notDims.contains($0) }, [],
                       "sheets, alerts, panels and dims go through UI/Trust")
    }

    func testOnlyListedFilesUseTheTrustLayer() throws {
        var strays: [String] = []
        for file in try appFiles() where !file.path.contains("/UI/Trust/") {
            let lines = Self.code(try String(contentsOf: file, encoding: .utf8))
            let whole = lines.joined(separator: "\n")
            for (name, allowed) in Self.callers where !allowed.contains(file.lastPathComponent) && whole.contains(name) {
                if lines.contains(where: { $0.range(of: #"\b\#(name)\b"#, options: .regularExpression) != nil }) {
                    strays.append("\(file.lastPathComponent) uses \(name)")
                }
            }
        }
        XCTAssertEqual(strays.sorted(), [], "a new caller of the trust layer is added to TrustLayerTests.callers")
    }

    /// The trust layer itself does present and dim, so the checks above have something to find.
    func testTheTrustLayerIsWhereItHappens() throws {
        let trust = Self.sources.appendingPathComponent("UI/Trust")
        let files = try FileManager.default.contentsOfDirectory(at: trust, includingPropertiesForKeys: nil)
        let found = try files.flatMap { Self.offenses(in: try String(contentsOf: $0, encoding: .utf8)) }
        XCTAssertTrue(found.contains { $0.contains("beginSheetModal") })
        XCTAssertTrue(found.contains { $0.contains("sheet(item:") })
        let names = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        XCTAssertTrue(names.contains("Theme.scrim.opacity"))
        for name in Self.callers.keys where !name.hasPrefix("Theme.") { XCTAssertTrue(names.contains(name), name) }
    }

    func testTheCheckCatchesEachKind() {
        let caught = [
            ".sheet(item: $draft) { draft in",
            "content.sheet(isPresented: $shown) {",
            "$0.alert(\"Delete?\", isPresented: $asking) {",
            ".confirmationDialog(\"Remove?\", isPresented: $asking) {",
            ".fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { _ in }",
            "alert.beginSheetModal(for: window) { response in",
            "window.beginCriticalSheet(other) { _ in }",
            "let quit = alert.runModal() == .alertFirstButtonReturn",
            "NSApp.runModal(for: window)",
            "panel.begin(completionHandler: handle)",
            "NSOpenPanel().begin { response in",
            "Color.black.opacity(0.35)",
            ".fill(Color.black.opacity(0.18))",
            "Rectangle().fill(.black).opacity(0.3)",
            "Color.black",
            "Color(white: 0, opacity: 0.35)",
            "NSColor(white: 0, alpha: 0.4)",
            ".background(Color.black.opacity(0.35)).shadow(radius: 4)",
            "static let scrimShadow = Color.black.opacity(0.5)",
            "layer.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor",
        ]
        for line in caught { XCTAssertEqual(Self.offenses(in: line).count, 1, line) }
        let passed = [
            ".shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)",
            "/// The sheet over the page: .sheet(item:) and Color.black.opacity(0.28)",
            "/* uses .sheet(item:) and\n Color.black.opacity(0.28) */",
            "foo() // was .alert(",
            ".trustSheet(item: $draft) { draft in",
            "TrustScrim(opacity: 0.35)",
            "guard Self.alert(kind: kind,",
            "let quit = TrustSheets.runAlone(alert) == .alertFirstButtonReturn",
            "CATransaction.begin()",
            "self.begin(tab, start: start, actions: actions, ui: ui)",
            "Rectangle().fill(.black).opacity(fadeTop ? 0 : 1)",
            "Rectangle().fill(.black)",
            "Text(\"// .sheet( in a string\")",
        ]
        for line in passed { XCTAssertEqual(Self.offenses(in: line), [], line) }
    }

    func testPageSheetDimsLikeBefore() {
        XCTAssertEqual(TrustPageSheet<Int, EmptyView>.dim, 0.28)
        XCTAssertEqual(TrustWindowLayer.dim, 0.35)
    }
}
