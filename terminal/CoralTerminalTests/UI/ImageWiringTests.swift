import XCTest
@testable import CoralTerminal

/// Which image "[Image #N]" names in a tab (T5.7), as the window's views ask it: only the tab's own Claude Code
/// session, and the sample images in every tab while they are on. Over a temp folder.
@MainActor
final class ImageWiringTests: XCTestCase {
    private var root: URL!
    private var store: PastedImageStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "ImageWiringTests-\(UUID().uuidString)")
        store = PastedImageStore(folder: root.appending(path: "Images"))
        SampleImages.State.shared.tabs = []
    }

    override func tearDownWithError() throws {
        SampleImages.State.shared.tabs = []
        try? FileManager.default.removeItem(at: root)
    }

    private func makeUI() -> WorkspaceUI {
        WorkspaceUI(defaults: UserDefaults(suiteName: "ImageWiringTests-\(UUID().uuidString)")!, images: store)
    }

    func testEveryTabFindsTheSampleImagesWhileTheyAreOn() throws {
        let ui = makeUI()
        XCTAssertNil(ui.pastedImage(number: 2, in: "bench"))
        SampleImages.fill(store, tab: "claude-1")
        let second = try XCTUnwrap(store.image(tab: "claude-1", number: 2))
        XCTAssertEqual(ui.pastedImage(number: 2, in: "claude-1"), second)
        XCTAssertEqual(ui.pastedImage(number: 2, in: "bench"), second, "a Terminal tab too")
        XCTAssertNil(ui.pastedImage(number: 9, in: "bench"))
        SampleImages.clear(store, tab: "claude-1")
        XCTAssertNil(ui.pastedImage(number: 2, in: "bench"))
    }

    func testOnlyTheTabsOwnClaudeSessionNamesAnImage() throws {
        let ui = makeUI()
        let now = "0e1673a1-c404-46fe-9252-e135a5c76bbb", before = "509fafdb-8514-456b-99e3-897f78f0b562"
        let old = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.1), number: 1, tab: "t", session: before))
        XCTAssertNil(ui.pastedImage(number: 1, in: "t"), "no Claude Code there, as far as the window says")
        ui.claudeSession = { $0 == "t" ? now : nil }
        XCTAssertNil(ui.pastedImage(number: 1, in: "t"), "an earlier session's image 1 is not this one's")
        let new = try XCTUnwrap(store.adopt(data: TestImages.data(gray: 0.9), number: 1, tab: "t", session: now))
        XCTAssertEqual(ui.pastedImage(number: 1, in: "t"), new)
        XCTAssertNotEqual(old.id, new.id)
        XCTAssertNil(ui.pastedImage(number: 1, in: "u"))
    }

    func testAWindowWithoutItsOwnStoreNeverSharesTheApps() {
        let ui = WorkspaceUI(defaults: UserDefaults(suiteName: "ImageWiringTests-\(UUID().uuidString)")!)
        XCTAssertFalse(ui.images === PastedImageStore.app)
        XCTAssertNotEqual(ui.images.folder.path, PastedImageStore.app.folder.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ui.images.folder.path), "and nothing is made until a paste")
    }
}
