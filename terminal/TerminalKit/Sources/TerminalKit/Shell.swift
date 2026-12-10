import Foundation


public enum Shell {
    /// Single-quotes `s` for a POSIX shell: a path the app types into a shell ("Coral Terminal.app", a working
    /// directory) may hold spaces or quotes.
    public static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Variables that make a shell run code before its first command: bash reads `BASH_ENV` (and `ENV` in POSIX
    /// mode) for every non-interactive `bash -c`, and an exported function (`BASH_FUNC_name%%`) named `exec` would
    /// run instead of the builtin in the host's login command. Anything that
    /// started the app or the host could plant them, so neither passes them on.
    public static let startupVariables: Set<String> = ["BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS", "PROMPT_COMMAND"]

    public static func isStartupVariable(_ key: String) -> Bool {
        startupVariables.contains(key) || key.hasPrefix("BASH_FUNC_")
    }

    /// `environment` without its startup variables.
    public static func withoutStartupVariables(_ environment: [String: String]) -> [String: String] {
        environment.filter { key, _ in !isStartupVariable(key) }
    }

    /// Removes every startup variable from this process's environment. Call it first thing, before any thread
    /// starts: `unsetenv` isn't thread-safe.
    public static func scrubStartupVariables() {
        let environment = ProcessInfo.processInfo.environment
        for key in Set(environment.keys).subtracting(withoutStartupVariables(environment).keys) { unsetenv(key) }
    }
}
