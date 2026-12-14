#if MISSIONS
import XCTest
@testable import CoralTerminal

/// MS1.5: mission files are private (0700 folders, 0600 files, whatever the umask), a plan-run mission's plan is the
/// person's own file, and Close removes only Coral's files.
final class MissionFilesTests: XCTestCase {
    private var root: URL!
    private var files: MissionFiles!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("mission-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = base.appendingPathComponent("missions")
        files = MissionFiles(root: root)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
    }

    private func mode(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testFoldersAre0700AndFiles0600WhateverTheUmask() throws {
        let old = umask(0)  // the most open a parent process could hand down
        defer { umask(old) }
        let hash = try files.writePlan("# Stripe billing\n", mission: "M-1")
        XCTAssertEqual(hash, MissionFiles.hash("# Stripe billing\n"))
        try files.writeBrief("Checkout: web/checkout only.\n", mission: "M-1", step: "S-1")
        let dir = root.appendingPathComponent("M-1")
        XCTAssertEqual(try mode(root), 0o700)
        XCTAssertEqual(try mode(dir), 0o700)
        XCTAssertEqual(try mode(dir.appendingPathComponent("briefs")), 0o700)
        XCTAssertEqual(try mode(dir.appendingPathComponent("plan.md")), 0o600)
        XCTAssertEqual(try mode(dir.appendingPathComponent("briefs/S-1.md")), 0o600)
        XCTAssertEqual(try files.readPlan("M-1"), "# Stripe billing\n")
        XCTAssertEqual(try files.readBrief(mission: "M-1", step: "S-1"), "Checkout: web/checkout only.\n")
        // A folder someone opened up is closed again on the next write.
        chmod(dir.path, 0o755)
        try files.writePlan("# v2\n", mission: "M-1")
        XCTAssertEqual(try mode(dir), 0o700)
        XCTAssertEqual(try files.readPlan("M-1"), "# v2\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), ["briefs", "plan.md"],
                       "no temp file left behind")
    }

    func testAnIdNeverBecomesAPathOutsideTheFolder() {
        for bad in ["../x", "a/b", "", ".", "..", "x y", String(repeating: "a", count: 65), "m\u{0}"] {
            XCTAssertThrowsError(try files.writePlan("x", mission: bad), bad)
            XCTAssertThrowsError(try files.writeBrief("x", mission: "M", step: bad), bad)
            XCTAssertThrowsError(try files.close(bad), bad)
        }
    }

    func testAPlanRunMissionsPlanIsThePersonsFileAndCloseLeavesIt() throws {
        let persons = root.deletingLastPathComponent().appendingPathComponent("my-plan.md")
        try "- [ ] one\n".write(to: persons, atomically: true, encoding: .utf8)
        XCTAssertEqual(try files.planURL("M-2", personsFile: persons.path), persons)
        try files.writeBrief("chunk 1\n", mission: "M-2", step: "S-1")
        let closed = try files.close("M-2")
        XCTAssertEqual(closed.removed, ["briefs/S-1.md", ""])
        XCTAssertEqual(try String(contentsOf: persons, encoding: .utf8), "- [ ] one\n")
    }

    func testCloseRemovesOnlyCoralsFiles() throws {
        try files.writePlan("# plan\n", mission: "M-3")
        try files.writeBrief("brief\n", mission: "M-3", step: "S-1")
        let dir = root.appendingPathComponent("M-3")
        // Something Coral didn't write, and a link where a brief would be, pointing at the person's file.
        try "mine\n".write(to: dir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let target = root.deletingLastPathComponent().appendingPathComponent("precious.md")
        try "precious\n".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("briefs/S-2.md"), withDestinationURL: target)

        let closed = try files.close("M-3")
        XCTAssertEqual(closed.removed, ["briefs/S-1.md", "plan.md"])
        XCTAssertEqual(closed.leftBehind, ["briefs", "briefs/S-2.md", "notes.txt"])
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "precious\n")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("notes.txt"), encoding: .utf8), "mine\n")
        XCTAssertEqual(try files.close("M-gone"), .init(removed: [], leftBehind: []), "nothing there, nothing done")
    }

    /// The MS2 review: a new version of the plan drops every old brief, never the person's files or a link's target.
    func testANewPlanVersionDropsTheOldBriefsOnly() throws {
        try files.writePlan("# plan\n", mission: "M-4")
        try files.writeBrief("old\n", mission: "M-4", step: "M-4-api")
        let dir = root.appendingPathComponent("M-4")
        let target = root.deletingLastPathComponent().appendingPathComponent("keep.md")
        try "keep\n".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("briefs/M-4-web.md"), withDestinationURL: target)
        try files.removeBriefs("M-4")
        XCTAssertNil(try files.readBrief(mission: "M-4", step: "M-4-api"))
        XCTAssertEqual(try files.readPlan("M-4"), "# plan\n")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "keep\n")
        try files.removeBriefs("M-none")
    }

    func testALinkWhereTheMissionFolderGoesIsRefusedAndUntouched() throws {
        let elsewhere = root.deletingLastPathComponent().appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try "code\n".write(to: elsewhere.appendingPathComponent("plan.md"), atomically: true, encoding: .utf8)
        try MissionFiles.ensureFolder(root)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("M-4"), withDestinationURL: elsewhere)

        XCTAssertThrowsError(try files.close("M-4")) { XCTAssertEqual($0 as? MissionFiles.Failure, .notAFolder(self.root.appendingPathComponent("M-4").path)) }
        XCTAssertThrowsError(try files.writePlan("overwrite", mission: "M-4"))
        XCTAssertEqual(try String(contentsOf: elsewhere.appendingPathComponent("plan.md"), encoding: .utf8), "code\n")
    }

    func testAFifoAHardLinkOrAHugeFileIsNeverReadAsAPlan() throws {
        try files.writePlan("# plan\n", mission: "M-6")
        let dir = root.appendingPathComponent("M-6")
        let plan = dir.appendingPathComponent("plan.md")
        // A FIFO: reading it must not hang.
        try FileManager.default.removeItem(at: plan)
        XCTAssertEqual(mkfifo(plan.path, 0o600), 0)
        XCTAssertThrowsError(try files.readPlan("M-6"))
        // A hard link to another file of the person's.
        try FileManager.default.removeItem(at: plan)
        let key = root.deletingLastPathComponent().appendingPathComponent("id_ed25519")
        try "PRIVATE KEY\n".write(to: key, atomically: true, encoding: .utf8)
        XCTAssertEqual(link(key.path, plan.path), 0)
        XCTAssertThrowsError(try files.readPlan("M-6"))
        // Bigger than Coral reads.
        try FileManager.default.removeItem(at: plan)
        try Data(count: MissionFiles.maxSize + 1).write(to: plan)
        XCTAssertThrowsError(try files.readPlan("M-6"))
        XCTAssertThrowsError(try files.writePlan(String(repeating: "x", count: MissionFiles.maxSize + 1), mission: "M-6"))
    }

    func testCloseRemovesCoralsOwnLeftoverTempFilesAndSweepClosesOrphans() throws {
        try files.writePlan("# plan\n", mission: "M-7")
        try files.writeBrief("b\n", mission: "M-7", step: "S-1")
        let dir = root.appendingPathComponent("M-7")
        try "half\n".write(to: dir.appendingPathComponent(".plan.md.\(UUID().uuidString).tmp"), atomically: false, encoding: .utf8)
        try "half\n".write(to: dir.appendingPathComponent("briefs/.S-1.md.\(UUID().uuidString).tmp"), atomically: false, encoding: .utf8)
        try "theirs\n".write(to: dir.appendingPathComponent(".notes.tmp"), atomically: false, encoding: .utf8)
        let closed = try files.close("M-7")
        XCTAssertEqual(closed.leftBehind, [".notes.tmp"], "only what Coral didn't write stays")
        XCTAssertEqual(closed.removed.count, 4)

        try files.writePlan("# a\n", mission: "M-8")
        try files.writePlan("# b\n", mission: "M-9")
        XCTAssertEqual(try files.sweep(keeping: ["M-9"]), ["M-7", "M-8"])
        XCTAssertNil(MissionFiles.kind(root.appendingPathComponent("M-8")))
        XCTAssertEqual(try files.readPlan("M-9"), "# b\n")
    }

    func testALinkPlantedAtPlanMdIsReplacedNotWrittenThrough() throws {
        try files.writePlan("# plan\n", mission: "M-5")
        let dir = root.appendingPathComponent("M-5")
        let target = root.deletingLastPathComponent().appendingPathComponent("zshrc")
        try "export PATH\n".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("plan.md"))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("plan.md"), withDestinationURL: target)

        XCTAssertThrowsError(try files.readPlan("M-5"), "a link is never read through")
        try files.writePlan("# v2\n", mission: "M-5")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "export PATH\n")
        XCTAssertEqual(MissionFiles.kind(dir.appendingPathComponent("plan.md")), S_IFREG)
        XCTAssertEqual(try files.readPlan("M-5"), "# v2\n")
    }
}
#endif
