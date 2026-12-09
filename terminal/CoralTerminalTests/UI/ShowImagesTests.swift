import AppKit
import XCTest
@testable import CoralTerminal

/// Show Images (⇧⌘I, T5.7) is a window command like the others: a named action, a key on the Shortcuts page, a
/// menu item and a ⌘K row, listed only while the open tab has pasted images.
@MainActor
final class ShowImagesTests: XCTestCase {
    private func model() -> WorkspaceModel { WorkspaceModel(source: SampleWorkspace()) }

    func testItIsANamedActionWithNoArguments() throws {
        XCTAssertEqual(try CoralAction(name: "images.show"), .imagesShow)
        XCTAssertEqual(CoralAction.imagesShow.name, .imagesShow)
        XCTAssertEqual(CoralAction.Name.imagesShow.rawValue, "images.show")
        XCTAssertEqual(CoralAction.Name.imagesShow.arguments, [])
        XCTAssertTrue(CoralAction.Name.imagesShow.byName)
        XCTAssertTrue(CoralAction.Name.allCases.contains(.imagesShow))
        XCTAssertThrowsError(try CoralAction(name: "images.show", arguments: ["extra"]))
    }

    func testItsKeyIsShiftCommandIOnTheShortcutsPage() {
        XCTAssertTrue(ShortcutCommand.allCases.contains(.showImages), "in every build, with or without Parts")
        XCTAssertEqual(ShortcutCommand.showImages.action, .imagesShow)
        XCTAssertEqual(CoralAction.Name.imagesShow.shortcuts, [.showImages])
        XCTAssertEqual(ShortcutCommand.showImages.defaultCombo, .cmd("i", shift: true))
        XCTAssertEqual(ShortcutCommand.showImages.defaultCombo.shown, "⇧⌘I")
        XCTAssertEqual(ShortcutCommand.showImages.title, "Show images")
        XCTAssertEqual(ShortcutCommand.showImages.section, "Window")
        XCTAssertEqual(ShortcutMap.clash(.cmd("i", shift: true), except: .showImages, overrides: [:]), .none)
        XCTAssertEqual(ShortcutMap.clash(.cmd("i", shift: true), except: .newTab, overrides: [:]), .command(.showImages))
        XCTAssertNil(ShortcutMap.reserved[.cmd("i", shift: true)])
        XCTAssertEqual(ShortcutKeys.keyCode("i"), 34, "the window reads the key")
        XCTAssertEqual(SettingsIndex.row("shortcuts.showImages")?.label, "Show images", "Settings' search finds it")
        // Moved to other keys, a press of those reads as ⇧⌘I, which the window handles.
        XCTAssertEqual(ShortcutKeys.resolve(.cmd("j", shift: true), overrides: ["showImages": .cmd("j", shift: true)]),
                       .command(.showImages))
    }

    func testTheWindowRunsItThroughTheDispatcher() {
        final class Window: CoralActionWindow {
            var ran: [CoralAction] = []
            var answer = true
            func run(_ action: CoralAction) -> Bool { ran.append(action); return answer }
        }
        let actions = CoralActions(model: model())
        XCTAssertFalse(actions.perform(.imagesShow), "no window, nothing to show them in")
        let window = Window()
        actions.window = window
        var performed: [CoralAction] = []
        actions.performed = { performed.append($0) }
        XCTAssertTrue(actions.perform(.imagesShow))
        XCTAssertEqual(window.ran, [.imagesShow])
        // The window refuses it while the open tab has no images: the key then goes on, and nothing is reported.
        window.answer = false
        XCTAssertFalse(actions.perform(.imagesShow))
        XCTAssertEqual(performed, [.imagesShow])
    }

    func testCommandKListsItOnlyWhileTheOpenTabHasImages() throws {
        let model = model()
        let item = try XCTUnwrap(CommandList.entry(for: .imagesShow))
        XCTAssertEqual(item.title, "Show images")
        XCTAssertEqual(item.section, "Window")
        XCTAssertNil(item.pick, "it runs at once")
        XCTAssertTrue(CommandList.all.contains(item))
        XCTAssertFalse(CommandList.available(item, in: model), "no images, no row")
        XCTAssertTrue(CommandList.available(item, in: model, hasImages: true))
        XCTAssertFalse(CommandList.available(item, in: model, tabShown: false, hasImages: true),
                       "Overview covers the tab")
        XCTAssertEqual(CommandList.action(item, in: model), .imagesShow)
        XCTAssertTrue(CommandList.takesFocus(.imagesShow), "the first thumbnail takes the keyboard")
        XCTAssertFalse(CommandList.matches("images", in: model).items.contains(item))
        XCTAssertTrue(CommandList.matches("images", in: model, hasImages: true).items.contains(item))
        XCTAssertTrue(CommandList.matches("show im", in: model, hasImages: true).lead)
    }

    func testTheViewMenuHasIt() throws {
        let view = try XCTUnwrap(AppDelegate.makeMainMenu().item(withTitle: "View")?.submenu)
        let item = try XCTUnwrap(view.items.first { $0.title == "Show Images" })
        XCTAssertEqual(item.action, #selector(WorkspaceWindowController.performCoralAction(_:)))
        XCTAssertEqual(item.representedObject as? String, "images.show")
    }

    func testAWindowsUIKnowsWhetherATabHasImages() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ShowImagesTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = PastedImageStore(folder: root.appending(path: "Images"))
        let suite = "ShowImagesTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), images: store)
        XCTAssertFalse(ui.hasImages("t"))
        XCTAssertFalse(ui.canShowImages("t"))
        let image = try store.save(TestImages.data(), tab: "t")
        XCTAssertFalse(ui.canShowImages("t"), "pasted but not sent yet: nothing for the inspector to show")
        store.markSent([image])
        XCTAssertTrue(ui.hasImages("t"))
        XCTAssertTrue(ui.canShowImages("t"), "Coral's own layout has the inspector")
        XCTAssertFalse(ui.canShowImages("other"))
        XCTAssertFalse(ui.canShowImages(nil), "no tab open")
        store.remove(image)
        XCTAssertFalse(ui.canShowImages("t"), "the last image gone, the command dims again")
    }
}
