import Foundation

/// Tagged dev builds (T0.11): `scripts/dev-build.sh --tag X` gives a Debug build its own bundle id
/// (`app.usecoral.Terminal.debug.X`), name, LaunchAgent label and Mach names (`app.usecoral.Terminal.pty-host.debug.X`)
/// and data folder (`~/Library/Application Support/Coral Terminal Dev/X`), so agents building at the same time never
/// share an agent, a database or the person's own settings. The tag rides in the bundle's Info.plist (`CoralDevTag`),
/// which the signature seals; Release builds refuse one at build time. The host socket was already per copy
/// (`HostSocket.buildPath`), and `run` stays shared because coral-hook looks there for every host.
public enum DevBuild {
    /// The Info.plist key, empty in an untagged build.
    public static let infoKey = "CoralDevTag"
    /// Keeps the label's Mach names and the folder path short.
    public static let maxTagLength = 24

    /// Lowercase letters, digits and dashes, starting with a letter or digit: safe in a bundle id, a launchd label,
    /// a folder name and a shell word.
    public static func isValidTag(_ tag: String) -> Bool {
        guard let first = tag.unicodeScalars.first, tag.unicodeScalars.count <= maxTagLength else { return false }
        func allowed(_ c: Unicode.Scalar) -> Bool { ("a"..."z").contains(c) || ("0"..."9").contains(c) }
        return allowed(first) && tag.unicodeScalars.allSatisfy { allowed($0) || $0 == "-" }
    }

    /// The tag in `bundlePath`'s Info.plist, or nil when there is none or it isn't valid.
    public static func tag(bundlePath: String) -> String? {
        tag(info: NSDictionary(contentsOfFile: bundlePath + "/Contents/Info.plist") as? [String: Any])
    }

    public static func tag(info: [String: Any]?) -> String? {
        guard let tag = info?[infoKey] as? String, isValidTag(tag) else { return nil }
        return tag
    }

    /// The app's bundle id and signing identifier for `tag`.
    public static func appID(tag: String?) -> String {
        tag.map { HostIdentity.appID + ".debug." + $0 } ?? HostIdentity.appID
    }

    /// The data folder's path under Application Support.
    public static func supportFolderName(tag: String?) -> String {
        tag.map { "Coral Terminal Dev/" + $0 } ?? "Coral Terminal"
    }

    /// The guard's folder, `<data folder>/guard`, where the agent hooks' files live too (T3.5). The app writes it; the
    /// host gives every shell its path as `CORAL_TERMINAL_HOOKS`, where the agent launchers read it.
    public static func guardFolder(home: String, tag: String?) -> String {
        home + "/Library/Application Support/" + supportFolderName(tag: tag) + "/guard"
    }

    /// The config folder (docs/36 §19), `<data folder>/Config`, under `support` (the user's Application Support). The
    /// app reads and writes it (`ConfigFolder`); `coral-terminal mods --skill` tells an agent where it is.
    public static func configFolder(support: String, tag: String?) -> String {
        support + "/" + supportFolderName(tag: tag) + "/Config"
    }

    /// Crash reports' folder (T8.3), `<data folder>/Crash`: the app's and the pty host's crash notes, the "Never send"
    /// marker the host's handler checks, and the app's clock and sender identity.
    public static func crashFolder(home: String, tag: String?) -> String {
        home + "/Library/Application Support/" + supportFolderName(tag: tag) + "/Crash"
    }

    /// Why an untagged Debug build may not run, or nil when it may: under the tests, or started by Xcode's Run (a
    /// person at Xcode). Anything else, an agent's `open` above all, would read and write the person's real data.
    public static func launchRefusal(tag: String?, environment: [String: String]) -> String? {
        if tag != nil || environment["XCTestConfigurationFilePath"] != nil
            || environment["__XCODE_BUILT_PRODUCTS_DIR_PATHS"] != nil { return nil }
        return "This untagged Debug build uses your real Coral Terminal data, so it only runs from Xcode or the tests. "
            + "Build a tagged copy instead: terminal/scripts/dev-build.sh --tag NAME --derived-data DIR"
    }
}
