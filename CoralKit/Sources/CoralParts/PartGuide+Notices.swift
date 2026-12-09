import Foundation

/// The names a mod's notices and sounds use (K9, docs/39 section 11): one list for the app's rules, the guide and
/// `coral.d.ts`, held together by a test.
public enum NoticeNames {
    /// herdr's levels.
    public static let levels = ["info", "success", "warning", "error"]
    /// Coral's sounds a mod may play. Never the needs-you sound, which is Coral's own.
    public static let sounds = ["done", "success", "error", "warning", "info", "pop", "tick"]

    static func union(_ names: [String]) -> String { names.map { "\"\($0)\"" }.joined(separator: " | ") }
}

extension PartGuide {
    /// K9 · notices, sound and a badge (docs/39 section 11): herdr's `notify`, `playSound`, `setBadge`, and
    /// `setWindowTitle`, which Coral refuses.
    static var noticesSection: Section {
        Section(markdown: { _ in noticesMarkdown }, types: noticesTypes)
    }

    static let noticesMarkdown = """
    ## Notices and sounds

    In `onEvent` (a `tick`, an `onResult`, a press: any event), from `coral/host`:
    - `notify({ title, body?, level?, timeout?, onClick?, action? })` shows a notice in the window, drawn by Coral with the mod's name on it. One line each, 80 and 240 characters at most, no emoji. `level` is \(NoticeNames.levels.map { "`\($0)`" }.joined(separator: ", ")); `timeout` is milliseconds, 3 to 10 s. Its pill "Show <mod>" brings the view forward and sends `onEvent(onClick, { id })`; in that event nothing opens, moves, copies or uses a power. `action: { name, args }` may name only one of Coral's actions that opens and moves nothing. 3 a minute, repeats included. Never Coral's words: a notice holding "need", "wait", "block", "allow", "approv", "permission", "sign in" and the like, one starting with "Coral" or with an agent's, a tab's or a project's name is refused. Coral already tells the person when an agent needs them.
    - `"notify": true` under powers (the card asks once) also sends it to macOS while Coral isn't in front, once a minute at most. Notification Center keeps the words, so never put a secret in one.
    - `playSound(name)`: one of \(soundList). Not "blocked": the needs-you sound is Coral's. No files.
    - `setBadge(text)`: up to 4 letters, digits or "+" ("3", "99+") on this copy's own chip in its project; `null` clears. Not the Dock.
    - `setWindowTitle` does nothing: the window's title is Coral's.
    The person mutes a mod's notices or sounds in its right-click menu.
    """

    static let soundList = NoticeNames.sounds.map { "`\($0)`" }.joined(separator: ", ")

    static let noticesTypes = """
    declare module "coral/host" {
      /** A notice in the window, drawn by Coral and named for the mod. Returns its id, handed back on a click. */
      export function notify(n: { title: string; body?: string; level?: \(NoticeNames.union(NoticeNames.levels)); timeout?: number;
                                  onClick?: string; action?: { name: string; args?: Record<string, unknown> } }): string;
      /** One of Coral's sounds. */
      export function playSound(sound: \(NoticeNames.union(NoticeNames.sounds))): null;
      /** A few characters on the mod's own chip; null clears. */
      export function setBadge(text: string | null): null;
      /** Refused: the window's title is Coral's. */
      export function setWindowTitle(title: string | null): null;
    }
    """
}
