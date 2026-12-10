import XCTest
@testable import CoralTerminal

/// The app's power store is the SQLite database, not the memory one the other tests use: what it keeps must read back
/// exactly, NUL and all (consent keys and SW2's marks hold a NUL between their parts).
@MainActor
final class PowerStoreDatabaseTests: XCTestCase {
    func testKeysWithANulReadBackWhole() throws {
        let store = try TerminalDatabase.inMemory()
        store.addConsent(mod: "dad-jokes", keys: ["agents\u{0}spinner", "spinner\u{0}abc", "plain%00"])
        XCTAssertEqual(store.consented(mod: "dad-jokes"), ["agents\u{0}spinner", "spinner\u{0}abc", "plain%00"])
        store.setRevoked(true, mod: "*when-added", project: "dad-jokes\u{0}hash1")
        XCTAssertTrue(store.isRevoked(mod: "*when-added", project: "dad-jokes\u{0}hash1"))
        XCTAssertFalse(store.isRevoked(mod: "*when-added", project: "dad-jokes\u{0}hash2"))
        XCTAssertFalse(store.isRevoked(mod: "*when-added", project: "dad-jokes"))
        XCTAssertEqual(store.revokedProjects(mod: "*when-added"), ["dad-jokes\u{0}hash1"])
        store.setRevoked(false, mod: "*when-added", project: "dad-jokes\u{0}hash1")
        XCTAssertEqual(store.revokedProjects(mod: "*when-added"), [])
    }
}
