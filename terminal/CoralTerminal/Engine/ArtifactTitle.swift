import Foundation

/// An artifact's title, from the answer its publish gave the agent, in the tail of the session's own file. Nothing is
/// asked of claude.ai.
enum ArtifactTitle {
    static let tail: UInt64 = 2 << 20
    static let limit = 120

    nonisolated static func find(_ link: URL, inSession path: String) -> String? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        guard let end = try? file.seekToEnd() else { return nil }
        try? file.seek(toOffset: end > tail ? end - tail : 0)
        guard let data = try? file.readToEnd() else { return nil }
        let id = Data(link.lastPathComponent.utf8)
        // The newest first: a later publish may have renamed it.
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() where line.range(of: id) != nil {
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any], record["type"] as? String == "user",
                  let blocks = (record["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for block in blocks where block["type"] as? String == "tool_result" {
                let parts = (block["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }
                    ?? [block["content"] as? String].compactMap(\.self)
                for part in parts {
                    guard let answer = try? JSONSerialization.jsonObject(with: Data(part.utf8)) as? [String: Any],
                          answer["url"] as? String == link.absoluteString, let title = answer["title"] as? String,
                          case let shown = clean(title), !shown.isEmpty else { continue }
                    return shown
                }
            }
        }
        return nil
    }

    /// One short line, with no control or direction characters to turn the words around.
    nonisolated static func clean(_ title: String) -> String {
        let scalars = title.unicodeScalars.prefix(limit * 4).filter { $0.properties.generalCategory != .format }
            .map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }
        return String(String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces).prefix(limit))
    }
}
