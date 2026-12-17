#if CORAL_MEMORY
import AppKit
import SwiftUI
import XCTest
@testable import CoralTerminal

/// MEM4.1: verifies `Settings -> Memory` (`MemoryPage`, `MemoryPageModel`, `MemoryConsentCard`, and `EraseAll.eraseMemory`),
/// including `0.8 s` arming trust-layer consent (never Return/Space/repeats/early-mouseDown/unfocused), full browser
/// (`USER.md`, `INDEX.md`, `decisions.md`, `archive.md`, `missions/*.md`), FTS5 search, inline edit + background-reload-safe
/// conflict detection, two-choice Forget + Undo, Never-save, per-project opt-out + Forget project, first-run estimate,
/// Delete everything, and Light/Dark rendering.
@MainActor
final class MemoryPageTests: XCTestCase {
    private var root: URL!
    private var memRoot: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryPageTests-\(UUID().uuidString).noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        memRoot = root.appendingPathComponent("Memory", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testConsentArmsAfterDelayNeverConfirmsOnReturnSpaceRepeatsCapsLockOrEarlyClick() async throws {
        guard let binary = MemoryExtension.locateBinary() else {
            throw XCTSkip("Bundled coral-memory binary not present")
        }
        let model = MemoryPageModel(root: memRoot, binary: binary)
        model.workspaceProjectFolders = { [] }
        await model.reload()
        XCTAssertTrue(model.loaded)
        XCTAssertFalse(model.existsOnDisk)
        XCTAssertEqual(model.state, .off)
        XCTAssertEqual(model.files.map(\.path), ["USER.md"], "USER.md is always browsable even before creation")

        // Flipping Memory on before consent opens the trust-layer card UNARMED (until MemoryConsentCard appears in key window)
        // and writes 0 bytes.
        await model.requestSetEnabled(true)
        XCTAssertTrue(model.askingConsent)
        XCTAssertFalse(model.consentArm.inKeyWindow)
        XCTAssertFalse(model.consentArm.canPress)
        XCTAssertFalse(FileManager.default.fileExists(atPath: memRoot.path))

        // Early click before 0.8 s arming fails.
        let earlyClick = await model.confirmConsent(by: .click)
        XCTAssertFalse(earlyClick)
        XCTAssertTrue(model.askingConsent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: memRoot.path))

        // Arm the card, then record a mouseDown that happened BEFORE arming: pointer click must be rejected!
        model.consentArm.armNow()
        model.recordMouseDown(at: Date().addingTimeInterval(-5))
        let preArmMouseDownClick = await model.confirmConsent(by: .click)
        XCTAssertFalse(preArmMouseDownClick, "A mouse press started before 0.8 s arming must not confirm on mouseUp")
        XCTAssertTrue(model.askingConsent)

        // Toggling an agent changes vendor disclosure and MUST rearm!
        model.consentArm.armNow()
        XCTAssertTrue(model.consentArm.canPress)
        model.toggleConsentAgent(.openCode)
        XCTAssertFalse(model.consentArm.canPress, "Changing picked agents must restart the 0.8 s arming wait")
        model.toggleConsentAgent(.openCode)

        // Arm the card now, then test Return (36, 76), Space (49), CapsLock+Space, and held Cmd+Return repeat:
        // MUST NEVER confirm, and MUST rearm!
        model.consentArm.armNow()
        _ = await model.handleConsentKey(keyCode: 36, command: false)
        XCTAssertTrue(model.askingConsent, "Return must never confirm consent")
        XCTAssertFalse(model.consentArm.canPress, "Return must restart the 0.8 s arming wait")

        model.consentArm.armNow()
        _ = await model.handleConsentKey(keyCode: 49, command: false)
        XCTAssertTrue(model.askingConsent, "Space must never confirm consent")
        XCTAssertFalse(model.consentArm.canPress, "Space must restart the 0.8 s arming wait")

        model.consentArm.armNow()
        if let capsSpace = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.capsLock, .shift],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: " ",
            charactersIgnoringModifiers: " ",
            isARepeat: false,
            keyCode: 49
        ) {
            XCTAssertTrue(model.handleConsentKeyEvent(capsSpace))
            XCTAssertTrue(model.askingConsent, "CapsLock/Shift+Space must be swallowed")
            XCTAssertFalse(model.consentArm.canPress, "CapsLock/Shift+Space must rearm")
        }

        model.consentArm.armNow()
        _ = await model.handleConsentKey(keyCode: 36, command: true, isRepeat: true)
        XCTAssertTrue(model.askingConsent, "Held Cmd+Return repeat must never confirm consent")
        XCTAssertFalse(model.consentArm.canPress, "Held Cmd+Return repeat must rearm")

        // Esc cancels and leaves 0 bytes on disk.
        _ = await model.handleConsentKey(keyCode: 53, command: false)
        XCTAssertFalse(model.askingConsent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: memRoot.path))

        // Open again, pick Claude + Codex + pi, arm, and confirm with non-repeat Cmd+Return!
        await model.requestSetEnabled(true)
        model.toggleConsentAgent(.pi)
        model.consentArm.armNow()
        _ = await model.handleConsentKey(keyCode: 36, command: true, isRepeat: false)
        XCTAssertFalse(model.askingConsent)
        XCTAssertTrue(model.state.enabled)
        XCTAssertTrue(model.state.consentAnswered)
        XCTAssertEqual(model.state.pickedAgents, [.claudeCode, .codex, .pi])

        // Turning off disables Memory immediately without asking consent again on re-enable.
        await model.requestSetEnabled(false)
        XCTAssertFalse(model.state.enabled)
        await model.requestSetEnabled(true)
        XCTAssertFalse(model.askingConsent)
        XCTAssertTrue(model.state.enabled)
    }

    func testBrowserSearchInlineEditTwoChoiceForgetUndoNeverSaveProjectsAndDeleteEverything() async throws {
        guard let binary = MemoryExtension.locateBinary() else {
            throw XCTSkip("Bundled coral-memory binary not present")
        }
        let projectA = root.appendingPathComponent("alpha-repo", isDirectory: true)
        let projectB = root.appendingPathComponent("beta-repo", isDirectory: true)
        for dir in [projectA, projectB] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        }
        // Symlink alias to projectA to verify canonical project deduplication!
        let symlinkAliasA = root.appendingPathComponent("alpha-link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkAliasA, withDestinationURL: projectA)

        let model = MemoryPageModel(root: memRoot, binary: binary)
        model.workspaceProjectFolders = { [("alpha-repo", symlinkAliasA.path), ("beta-repo", projectB.path)] }
        await model.reload()
        await model.requestSetEnabled(true)
        model.consentArm.armNow()
        let confirmed = await model.confirmConsent(by: .accessibility)
        XCTAssertTrue(confirmed)

        // Seed USER.md with active, comment, tombstone, and superseded lines to verify structured parsing.
        await model.selectFile("USER.md")
        model.beginEditing()
        model.editDraft = """
            ## Preferences
            <!-- observed: 2026-12-16 | status: active | source: s1 -->
            - Always run swift test in parallel.
            - (removed 2026-12-15)
            <!-- observed: 2026-12-10 | status: superseded | source: s0 -->
            - ~~Use serial builds~~
            """
        await model.saveEdit()
        XCTAssertFalse(model.isEditingFile)
        XCTAssertEqual(model.currentFile?.forgettableLines.count, 2, "Tombstones and HTML comments must be filtered while active and superseded lines remain forgettable")
        XCTAssertEqual(model.currentFile?.forgettableLines.last?.isSuperseded, true)

        // Seed project INDEX.md (with real Consolidator `[source: ...; keys: ...]` syntax), decisions.md, archive.md, and missions/M1.md.
        for (file, body) in [
            ("INDEX.md", "## Notes\n- Alpha builds use XcodeGen (`project.yml`) [source: s1; added: 2026-12-16; keys: build, project, xcodegen]\n"),
            ("decisions.md", "## Decisions\n- Keep SQLite in WAL mode for concurrent readers. <!-- keys: database, wal, sqlite -->\n"),
            ("archive.md", "## Archive\n- Legacy alpha note archived after 60 days.\n"),
            ("missions/M1.md", "# Mission M1\nSummary prose line.\n- Landed auth token refresh.\n"),
        ] {
            _ = try await MemoryExtension.runControl(
                ["edit", "--project-root", projectA.path, "--file", file, "--stdin"],
                stdin: Data(body.utf8),
                root: memRoot,
                binary: binary
            ).get()
        }

        await model.reload()
        XCTAssertEqual(model.projects.filter { $0.name == "alpha-repo" }.count, 1, "Symlinked workspace path and canonical repo path must merge into one project row")
        let listedPaths = model.files.map(\.path)
        XCTAssertEqual(listedPaths.first, "USER.md")
        XCTAssertTrue(listedPaths.contains(where: { $0.hasSuffix("/INDEX.md") }))
        XCTAssertTrue(listedPaths.contains(where: { $0.hasSuffix("/decisions.md") }))
        XCTAssertTrue(listedPaths.contains(where: { $0.hasSuffix("/archive.md") }), "browser must include archive.md")
        XCTAssertTrue(listedPaths.contains(where: { $0.hasSuffix("/missions/M1.md") }), "browser must include mission summaries")

        // Verify `[source: ...; keys: ...]` strips `; keys: ...` for display AND background reload does NOT defeat conflict check!
        let indexEntry = try XCTUnwrap(model.files.first(where: { $0.path.hasSuffix("/INDEX.md") }))
        await model.selectFile(indexEntry.path)
        let shownNote = try XCTUnwrap(model.currentFile?.forgettableLines.first?.shownLine)
        XCTAssertFalse(shownNote.contains("keys:"), "Hidden search keys inside [source: ...; keys: ...] must be stripped")
        XCTAssertTrue(shownNote.contains("[source: s1; added: 2026-12-16]"))

        model.beginEditing()
        model.editDraft = "## Notes\n- Conflicting local draft.\n"
        _ = try await MemoryExtension.runControl(
            ["edit", "--path", indexEntry.path, "--stdin"],
            stdin: Data("## Notes\n- External worker update.\n".utf8),
            root: memRoot,
            binary: binary
        ).get()
        // Trigger a background reload BEFORE saving to prove base revision remains pinned!
        await model.reload()
        await model.saveEdit()
        XCTAssertNotNil(model.lastError)
        XCTAssertTrue(model.lastError?.contains("Another agent updated") == true)
        model.cancelEditing()

        // FTS5 search + `--root=...` query injection safety check (`M1`).
        model.searchQuery = "--root=/nonexistent"
        await model.performSearchNow()
        XCTAssertNil(model.lastError)

        model.searchQuery = "WAL mode"
        await model.performSearchNow()
        XCTAssertEqual(model.noteHits.count, 1)
        XCTAssertTrue(model.noteHits[0].cleanLine.contains("Keep SQLite in WAL mode"))

        // Two-choice Forget ("Forget & never save") + Undo!
        let decisionsPath = try XCTUnwrap(listedPaths.first(where: { $0.hasSuffix("/decisions.md") }))
        await model.selectFile(decisionsPath)
        let lineToForget = try XCTUnwrap(model.currentFile?.forgettableLines.first)
        await model.forget(
            line: lineToForget.rawLine,
            shownLine: lineToForget.shownLine,
            in: decisionsPath,
            neverSave: true
        )
        XCTAssertNotNil(model.undoBanner)
        XCTAssertEqual(model.undoBanner?.neverSaved, true)
        XCTAssertEqual(model.currentFile?.forgettableLines.count, 0)
        XCTAssertEqual(model.neverSaveItems.count, 1)

        // Undo restores both the forgotten note AND removes the never-save rule!
        await model.undoForget()
        XCTAssertNil(model.undoBanner)
        XCTAssertEqual(model.currentFile?.forgettableLines.count, 1)
        XCTAssertEqual(model.neverSaveItems.count, 0)

        // Never-save manual add and remove.
        model.newNeverSaveText = "Never save sprint velocity numbers"
        await model.addNeverSave()
        XCTAssertEqual(model.neverSaveItems.count, 1)
        let ruleID = model.neverSaveItems[0].id
        await model.removeNeverSave(ruleID)
        XCTAssertEqual(model.neverSaveItems.count, 0)

        // Per-project opt-out and Forget this project.
        let alphaProj = try XCTUnwrap(model.projects.first(where: { $0.name == "alpha-repo" }))
        XCTAssertFalse(alphaProj.excluded)
        await model.setProjectIncluded(alphaProj, included: false)
        let alphaAfterOptOut = try XCTUnwrap(model.projects.first(where: { $0.name == "alpha-repo" }))
        XCTAssertTrue(alphaAfterOptOut.excluded)

        await model.forgetProject(alphaAfterOptOut, excludeFuture: true)
        XCTAssertFalse(model.files.contains(where: { $0.path.contains("alpha-repo") }))

        // First-run dry-run estimate runs cleanly and respects $2.00 cap.
        await model.estimateFirstRun()
        XCTAssertNotNil(model.firstRunEstimate)
        XCTAssertEqual(model.firstRunEstimate?.capDollars, 2.0)

        // Delete everything returns Memory to 0 bytes on disk and turns state off.
        await model.deleteEverything()
        XCTAssertEqual(model.state, .off)
        XCTAssertFalse(model.existsOnDisk)
        XCTAssertFalse(FileManager.default.fileExists(atPath: memRoot.path))
    }

    func testEraseMemoryExclusionsAndSymlinkSafety() async throws {
        guard let binary = MemoryExtension.locateBinary() else {
            throw XCTSkip("Bundled coral-memory binary not present")
        }
        // 1. In tagged dev builds, `Memory` sits inside `appSupportFolder`: `EraseAll.erase(..., excluding:)`
        // must preserve `Memory` when the user picks "Erase Terminal Only".
        let fakeAppSupport = root.appendingPathComponent("TaggedSupport", isDirectory: true)
        let nestedMem = fakeAppSupport.appendingPathComponent("Memory", isDirectory: true)
        let terminalItem = fakeAppSupport.appendingPathComponent("terminal.sqlite", isDirectory: false)
        try FileManager.default.createDirectory(at: nestedMem, withIntermediateDirectories: true)
        try Data("db".utf8).write(to: terminalItem)
        let memNote = nestedMem.appendingPathComponent("USER.md", isDirectory: false)
        try Data("note".utf8).write(to: memNote)

        let domain = "app.usecoral.MemoryPageTests.\(UUID().uuidString)"
        let eraseFailed = EraseAll.erase(
            folder: fakeAppSupport,
            defaults: .standard,
            domain: domain,
            excluding: [nestedMem.standardizedFileURL.path, nestedMem.resolvingSymlinksInPath().standardizedFileURL.path]
        )
        XCTAssertEqual(eraseFailed, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: terminalItem.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: memNote.path), "Erase Terminal Only must preserve Memory/")

        // 2. Real Memory root deletion via `EraseAll.eraseMemory`.
        _ = try await MemoryExtension.runControl(
            ["set-config", "--enabled", "true", "--consent", "true", "--learn", "true", "--inject", "true"],
            root: memRoot,
            binary: binary
        ).get()
        XCTAssertTrue(FileManager.default.fileExists(atPath: memRoot.path))

        let failed = await EraseAll.eraseMemory(root: memRoot, binary: binary)
        XCTAssertEqual(failed, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: memRoot.path))

        // 3. Symlinked Memory root must be unlinked without deleting the target directory.
        let outside = root.appendingPathComponent("precious-outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let keepFile = outside.appendingPathComponent("keep.md", isDirectory: false)
        try Data("keep".utf8).write(to: keepFile)
        try FileManager.default.createSymbolicLink(at: memRoot, withDestinationURL: outside)

        let symlinkFailed = await EraseAll.eraseMemory(root: memRoot, binary: binary)
        XCTAssertEqual(symlinkFailed, [])
        var st = stat()
        XCTAssertNotEqual(lstat(memRoot.path, &st), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: keepFile.path), "symlink target must remain intact")

        // 4. Symlinked parent directory (`Coral -> outsideParent`) must be refused without deleting `outsideParent/Memory`!
        let outsideParent = root.appendingPathComponent("outside-parent", isDirectory: true)
        let outsideMem = outsideParent.appendingPathComponent("Memory", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideMem, withIntermediateDirectories: true)
        let parentKeep = outsideMem.appendingPathComponent("keep2.md", isDirectory: false)
        try Data("keep2".utf8).write(to: parentKeep)
        let symlinkParent = root.appendingPathComponent("SymlinkCoral", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkParent, withDestinationURL: outsideParent)

        let parentSymlinkFailed = await EraseAll.eraseMemory(
            root: symlinkParent.appendingPathComponent("Memory", isDirectory: true),
            binary: binary
        )
        XCTAssertEqual(parentSymlinkFailed.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: parentKeep.path), "symlinked parent target must remain intact")
    }

    func testMemoryPageAndConsentCardRenderWithinSettingsWindowBoundsInLightAndDark() async {
        let model = MemoryPageModel(root: memRoot, binary: nil)
        model.workspaceProjectFolders = { [] }
        await model.reload()

        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            let pageHost = NSHostingView(rootView: MemoryPage(model: model))
            pageHost.appearance = NSAppearance(named: appearanceName)
            pageHost.frame = NSRect(x: 0, y: 0, width: 656, height: 720)
            pageHost.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(pageHost.fittingSize.height, 200)

            let cardHost = NSHostingView(rootView: MemoryConsentCard(model: model))
            cardHost.appearance = NSAppearance(named: appearanceName)
            cardHost.frame = NSRect(x: 0, y: 0, width: 560, height: 600)
            cardHost.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(cardHost.fittingSize.height, 200)
            XCTAssertLessThanOrEqual(
                cardHost.fittingSize.height + 18,
                SettingsWindowController.size.height,
                "MemoryConsentCard plus top inset must fit inside the 640 pt Settings window"
            )
        }
    }

    func testBackgroundWorkerWritesRefreshOnDiskCountAndProjectFilesWhilePageRemainsOpen() async throws {
        guard let binary = MemoryExtension.locateBinary() else {
            throw XCTSkip("Bundled coral-memory binary not present")
        }
        let repoDir = root.appendingPathComponent("live-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir.appendingPathComponent(".git"), withIntermediateDirectories: true)

        _ = try await MemoryExtension.runControl(
            ["set-config", "--enabled", "true", "--consent", "true", "--learn", "true", "--inject", "true"],
            root: memRoot,
            binary: binary
        ).get()

        let model = MemoryPageModel(root: memRoot, binary: binary)
        model.workspaceProjectFolders = { [("live-repo", repoDir.path)] }
        await model.reload()
        XCTAssertEqual(model.files.filter(\.exists).count, 0)

        // Simulate `coral-memory worker` writing `USER.md` and `projects/<slug>/decisions.md` in a separate process
        // while `Settings -> Memory` is already open.
        _ = try await MemoryExtension.runControl(
            ["edit", "--path", "USER.md", "--stdin"],
            stdin: Data("# How the user works\n\n<!-- observed: 2026-12-17 | status: active -->\nAlways prefer bun over npm.\n".utf8),
            root: memRoot,
            binary: binary
        ).get()
        _ = try await MemoryExtension.runControl(
            ["edit", "--project-root", repoDir.path, "--file", "decisions.md", "--stdin"],
            stdin: Data("# Decisions\n\n- Store prices as integer cents.\n".utf8),
            root: memRoot,
            binary: binary
        ).get()

        await model.checkDiskChangesIfIdle()
        XCTAssertEqual(model.files.filter(\.exists).count, 2, "Live disk watch must refresh on-disk count and project files")
        XCTAssertTrue(model.files.contains(where: { $0.path.hasSuffix("/decisions.md") && $0.exists }))
    }
}
#endif
