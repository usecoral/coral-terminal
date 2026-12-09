/// What build this is, for a version line people can read back: "Coral 0.1.0 (179 · efb6932)".
public enum BuildStamp {
    /// `info` is a bundle's infoDictionary.
    public static func label(info: [String: Any]?) -> String {
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        // "dev" is an unstamped local build; "$(" is a setting nothing expanded.
        if let commit = info?["CoralCommit"] as? String,
           !commit.isEmpty, commit != "dev", !commit.hasPrefix("$(") {
            return "Coral \(version) (\(build) · \(commit))"
        }
        return "Coral \(version) (\(build))"
    }
}
