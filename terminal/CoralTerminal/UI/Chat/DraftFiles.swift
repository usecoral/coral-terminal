import Foundation
import Observation

/// The files waiting in a tab's message box: dropped, or copied in Finder and pasted, shown as chips beside the
/// images (`DraftImages`) and handed to the agent as their paths under the message (`StartFiles.task`), as the New
/// agent card does. Someone's own files: only where they are is kept, for as long as the window is open.
@MainActor
@Observable
final class DraftFiles {
    private var waiting: [String: [StartFile]] = [:]

    func files(for tab: String) -> [StartFile] { waiting[tab] ?? [] }

    /// Adds each file once, up to `StartFiles.limit`. `refused`: some were over the limit, or have a name that can't
    /// go in a message (a line break in it).
    @discardableResult
    func add(_ urls: [URL], tab: String) -> (added: Int, refused: Refusal?) {
        var files = waiting[tab] ?? []
        let before = files.count
        var refused: Refusal?
        for url in urls where url.isFileURL {
            let file = StartFile(file: url, pasted: nil)
            if files.contains(where: { $0.id == file.id }) { continue }
            guard StartFiles.isClean(url.path) else { refused = .name; continue }
            guard files.count < StartFiles.limit else { refused = .limit; break }
            files.append(file)
        }
        if files.count > before { waiting[tab] = files }
        return (files.count - before, refused)
    }

    enum Refusal: Equatable { case limit, name }

    func remove(_ file: StartFile, tab: String) {
        waiting[tab]?.removeAll { $0.id == file.id }
    }

    /// Backspace in an empty box: the last file goes. nil with none there.
    func removeLast(tab: String) -> StartFile? { waiting[tab]?.popLast() }

    /// The message went out.
    func clear(_ tab: String) { waiting[tab] = nil }

    /// The files a message starting with `text` takes along. None with `!`: the agent runs every line of that in a
    /// shell, and a path there would be a command. None with the agent's own command (`/clear`), which would take the
    /// paths as its arguments; a skill or a command of the person's own does get them. They stay in the box then.
    func riding(with text: String, tab: String) -> [StartFile] {
        let start = text.drop(while: \.isWhitespace)
        if start.hasPrefix("!") { return [] }
        if start.hasPrefix("/") {
            let word = start.dropFirst().prefix { !$0.isWhitespace }
            let own = AgentCommands.claudeBuiltIns + AgentCommands.codexBuiltIns
            if own.contains(where: { $0.word == word }) { return [] }
        }
        return files(for: tab)
    }

    /// Words of a message that came back: its files' paths come out of them and are chips again. Returns what is left.
    func takeBack(_ text: String, tab: String) -> String {
        let (words, paths) = StartFiles.split(text)
        guard !paths.isEmpty else { return text }
        // Chips that can't all come back (the box is full) stay as text, so no file is lost.
        let have = files(for: tab)
        let new = Set(paths).subtracting(have.map(\.file.path))
        guard have.count + new.count <= StartFiles.limit else { return text }
        add(paths.map { URL(fileURLWithPath: $0) }, tab: tab)
        return words
    }
}
