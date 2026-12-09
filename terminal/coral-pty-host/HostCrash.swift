import CoralCrash
import CoralCrashHandler
import Foundation
import TerminalKit

/// T8.3: if the host crashes, its handler writes a note (`pty-host-crash.txt` in the app's Crash folder) that the app
/// asks about, through the same allow-list as its own (docs/15-crash-reports.md). Nothing is written while the app's
/// "Never send" marker (`off`) is there, and nothing here touches the network.
enum HostCrash {
    static let noteName = "pty-host-crash.txt"
    static let offName = "off"

    static func install(bundlePath: String) {
        guard let home = getpwuid(getuid())?.pointee.pw_dir.map({ String(cString: $0) }),
              let bundle = Bundle(path: bundlePath) else { return }
        #if DEBUG
        let tag = DevBuild.tag(bundlePath: bundlePath)
        #else
        let tag: String? = nil
        #endif
        let folder = DevBuild.crashFolder(home: home, tag: tag)
        // Owner only, like the rest of the data folder; the note is written 0600.
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let header = CrashMachine.current(bundle: bundle, process: "coral-pty-host").noteHeader
        guard coral_crash_set_off_path(folder + "/" + offName),
              coral_crash_install(folder + "/" + noteName, header) else {
            log.error("crash handler not installed: path too long")
            return
        }
        NSSetUncaughtExceptionHandler { exception in
            coral_crash_note_exception(exception.name.rawValue)
        }
    }
}
