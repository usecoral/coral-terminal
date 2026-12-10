@testable import CoralTerminal
import GhosttyKit
import XCTest

/// The bundled engine.conf, loaded the way the app loads it.
final class EngineConfigTests: XCTestCase {
    func testLoadsWithoutDiagnostics() throws {
        let config = try load()
        defer { ghostty_config_free(config) }
        let messages = (0..<ghostty_config_diagnostics_count(config)).map {
            String(cString: ghostty_config_get_diagnostic(config, $0).message)
        }
        XCTAssertEqual(messages, [])
    }

    /// ⌘⇧J and its two siblings write the screen to a file nothing deletes: none may keep a key.
    func testNoKeyWritesTheScreenToAFile() throws {
        let actions = ["write_screen_file:copy", "write_screen_file:paste", "write_screen_file:open"]
        // Ghostty's defaults bind them, so the names below are still ones it knows (an unknown name looks unbound).
        _ = try XCTUnwrap(Self.initialized ? true : nil, "ghostty_init failed")
        let defaults = try XCTUnwrap(ghostty_config_new())
        ghostty_config_finalize(defaults)
        defer { ghostty_config_free(defaults) }
        for action in actions {
            let trigger = ghostty_config_trigger(defaults, action, UInt(action.utf8.count))
            XCTAssertEqual(trigger.tag, GHOSTTY_TRIGGER_UNICODE, action)
            XCTAssertEqual(trigger.key.unicode, UInt32(("j" as Unicode.Scalar).value), action)
        }
        let config = try load()
        defer { ghostty_config_free(config) }
        for action in actions {
            let trigger = ghostty_config_trigger(config, action, UInt(action.utf8.count))
            XCTAssertEqual(trigger.tag, GHOSTTY_TRIGGER_PHYSICAL, action)
            XCTAssertEqual(trigger.key.physical, GHOSTTY_KEY_UNIDENTIFIED, action)
        }
        // Still a binding table: a default the file leaves alone keeps its key.
        let kept = "open_config"
        XCTAssertEqual(ghostty_config_trigger(config, kept, UInt(kept.utf8.count)).tag, GHOSTTY_TRIGGER_UNICODE)
    }

    /// The test host never starts the engine (AppDelegate returns early under XCTest), so its globals are set up
    /// here, once per run, the way GhosttyRuntime does.
    private static let initialized = ghostty_init(1, CommandLine.unsafeArgv) == GHOSTTY_SUCCESS

    private func load() throws -> ghostty_config_t {
        _ = try XCTUnwrap(Self.initialized ? true : nil, "ghostty_init failed")
        let path = try XCTUnwrap(Bundle(for: SurfaceView.self).path(forResource: "engine", ofType: "conf"))
        let config = try XCTUnwrap(ghostty_config_new())
        ghostty_config_load_file(config, path)
        ghostty_config_finalize(config)
        return config
    }
}
