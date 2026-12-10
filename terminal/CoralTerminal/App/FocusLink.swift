import Foundation

/// `coral-terminal://focus?tab=<session id>`: Coral's "Show terminal" asks for the tab whose host session is `tab`
/// (T7.2), read from the agent's `CORAL_TERMINAL_TAB`. Any app or page can open a link, so one only selects a tab and
/// brings its window forward; anything else is ignored.
enum FocusLink {
    static func session(in url: URL) -> UUID? {
        guard url.scheme?.lowercased() == "coral-terminal", url.host?.lowercased() == "focus",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let value = items.first(where: { $0.name == "tab" })?.value
        else { return nil }
        return UUID(uuidString: value)
    }
}
