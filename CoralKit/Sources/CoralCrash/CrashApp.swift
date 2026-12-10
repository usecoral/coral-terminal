#if os(macOS)
import Foundation

/// Which app a crash report is for: Coral Island (`Coral.app`) or Coral Terminal with its helpers. Everything the
/// shared crash code used to hard-code about Coral is here, so both apps build, find and send reports the same way
/// (docs/15-crash-reports.md).
public struct CrashApp: Sendable, Equatable {
    /// "Coral" or "Coral Terminal": the report's first line is "<name> crash report".
    public let name: String
    /// The app bundle's folder name, e.g. "Coral.app" or "Coral Terminal.app". Frames in images inside
    /// `<bundleName>/Contents/` are the app's own.
    public let bundleName: String
    /// The main executable's name (`Contents/MacOS/<executable>`).
    public let executable: String
    /// The main app's bundle id, as macOS writes it in an `.ips` header.
    public let bundleID: String
    /// Helper executables in `Contents/Helpers/` whose crashes are the app's too. Only these names are ever put
    /// in a report.
    public let helpers: [String]
    /// Swift module names stripped from the front of a symbol in the one-line summary ("CoralTerminal.X.f" → "X.f").
    public let modules: [String]
    public init(name: String, bundleName: String, executable: String, bundleID: String, helpers: [String] = [],
                modules: [String]) {
        self.name = name
        self.bundleName = bundleName
        self.executable = executable
        self.bundleID = bundleID
        self.helpers = helpers
        self.modules = modules
    }

    /// Coral Island.
    public static let island = CrashApp(name: "Coral", bundleName: "Coral.app", executable: "Coral",
                                        bundleID: "app.usecoral.Coral", modules: ["Coral"])

    /// The first line of every report for this app; the server checks it.
    public var reportTitle: String { "\(name) crash report" }

    /// The file names macOS gives this app's and its helpers' reports start with "<process name>-".
    var reportFilePrefixes: [String] { ([executable] + helpers).map { $0 + "-" } }

    /// The process an `.ips` is from: nil for another app's, "" for the main app, or the helper's name.
    func process(procPath: String?, bundleID reportBundleID: String?) -> String? {
        guard let procPath else { return nil }
        let contents = "/\(bundleName)/Contents/"
        if procPath.hasSuffix(contents + "MacOS/" + executable) {
            return reportBundleID == bundleID ? "" : nil
        }
        for helper in helpers where procPath.hasSuffix(contents + "Helpers/" + helper) {
            return helper
        }
        return nil
    }

    /// True for a path inside this app's bundle.
    func owns(imagePath path: String) -> Bool {
        path.range(of: "/\(bundleName)/Contents/", options: .literal) != nil
    }
}
#endif
