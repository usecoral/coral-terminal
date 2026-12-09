import XCTest
@testable import CoralTerminal

/// Which tabs keep their pasted images (T5.7): the open ones and those in Recently closed, and only the app's own
/// database may say so. In memory and in a temp folder.
@MainActor
final class ImageCleanupTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "ImageCleanupTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testOnlyTheAppsOwnDatabaseSaysWhatStays() throws {
        let db = try TerminalDatabase.inMemory()
        let t = Date(timeIntervalSince1970: 1_790_000_000)
        try db.save(ProjectRecord(id: "P", folder: "/work/P", name: "P", color: 0, pinned: false, position: 0, created: t))
        for (i, id) in ["open", "closed"].enumerated() {
            try db.save(TabRecord(id: id, projectID: "P", groupID: nil, position: i, title: id, kind: .shell,
                                  agentKind: nil, sessionID: nil, transcriptPath: nil, cwd: "/work/P", branch: nil,
                                  worktree: nil, pinned: false, created: t, lastSeen: t))
        }
        try db.closeTab(id: "closed", at: Date())
        XCTAssertEqual(try db.knownTabIDs(), ["open", "closed"], "a tab in Recently closed keeps its images")
        try db.clearRecentlyClosed()
        XCTAssertEqual(try db.knownTabIDs(), ["open"])
        // In memory, as in every test and when the settings file didn't open: never a reason to delete.
        XCTAssertFalse(PastedImageStore.isAppDatabase(db))
        XCTAssertNil(PastedImageStore.keptTabs(in: db))
        let file = try TerminalDatabase(fileURL: root.appending(path: "other.sqlite"))
        XCTAssertFalse(PastedImageStore.isAppDatabase(file), "nor is another file")
    }

    func testTheSaverTellsWhenAProjectWentAndNotWhenATabClosed() throws {
        let db = try TerminalDatabase.inMemory()
        let api = Project(id: "folder:/work/api", name: "api", path: "/work/api", color: RGB(hex: 0xAF52DE),
                          folder: "/work/api")
        let tabs = ["a", "b"].map { id in
            TabItem(id: id, projectID: api.id, groupID: nil, title: id, kind: .shell, agentName: "Terminal", model: nil,
                    branch: "main", status: .idle, detail: "", last: "", next: nil, lastSeen: "now")
        }
        let snapshot = WorkspaceSnapshot(projects: [api], groups: [], tabs: tabs, asks: [:], inspectors: [:])
        let model = WorkspaceModel(source: WorkspaceStore.Snapshot(snapshot))
        let surfaces = SurfaceStore()
        var told = 0
        let saver = WorkspaceSaver(database: db, model: model, surfaces: surfaces, saved: WorkspaceRows(), sessions: [:])
        saver.projectsDeleted = { told += 1 }
        saver.start()
        model.closeTab("b")
        saver.saveNow()
        XCTAssertEqual(try db.knownTabIDs(), ["a", "b"], "closed, so in Recently closed")
        XCTAssertEqual(told, 0, "a closed tab keeps its images")

        // The same rows saved for a window that no longer has the project.
        let empty = WorkspaceModel(source: WorkspaceStore.Snapshot(
            WorkspaceSnapshot(projects: [], groups: [], tabs: [], asks: [:], inspectors: [:])))
        let after = WorkspaceSaver(database: db, model: empty, surfaces: surfaces, saved: try db.workspaceRows(),
                                   sessions: [:])
        after.projectsDeleted = { told += 1 }
        after.start()
        XCTAssertEqual(try db.knownTabIDs(), [], "its tabs and its Recently closed went with it")
        XCTAssertEqual(told, 1)
        withExtendedLifetime((saver, after, surfaces)) {}
    }
}
