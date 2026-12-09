import Foundation

/// The secret pages' sample (Figma C2d to C2g): GEMINI_API_KEY and STRIPE_SECRET_KEY set in an invented
/// `~/.zshrc`, and DATABASE_URL set on more than one line. Replace, remove and put back only change what this
/// keeps in memory; no file is read or written, and no value is kept.
final class SampleShellSecrets: ShellSecretsSource, @unchecked Sendable {
    /// The names Coral can change, with their line in the sample `~/.zshrc`.
    static let lines: [String: Int] = ["GEMINI_API_KEY": 11, "STRIPE_SECRET_KEY": 41]
    /// The one the sample can't change.
    static let notEditableName = "DATABASE_URL"
    static let notEditableReason = "It's set on more than one line. Change it in ~/.zshrc yourself."

    /// The one the app's sample uses (`ShellSecretsCenter.sample`), which the sample connections read too.
    static let shared = SampleShellSecrets()

    private let lock = NSLock()
    /// Names set now (taken out by a removal, back with put back).
    private var present: Set<String> = Set(SampleShellSecrets.lines.keys)
    /// Bumped by each change, so a line found before a change no longer matches (as a file's hash wouldn't).
    private var version = 0
    private var records: [RemovedSecret] = []

    private static let file = URL(fileURLWithPath: "/sample/home/.zshrc")

    func locate(_ name: String) -> ShellSecretState {
        if name == Self.notEditableName { return .notEditable(reason: Self.notEditableReason) }
        return lock.withLock {
            guard present.contains(name), let index = Self.lines[name] else { return .missing }
            return .editable(line(name, index: index))
        }
    }

    func replace(_ line: ShellSecretLine, with value: String) throws {
        guard ShellSecrets.isValidValue(value) else { throw ShellSecretsError.invalidValue }
        try lock.withLock {
            try check(line)
            version += 1
        }
    }

    func remove(_ line: ShellSecretLine) throws -> RemovedSecret {
        try lock.withLock {
            try check(line)
            present.remove(line.name)
            version += 1
            let secret = RemovedSecret(id: UUID().uuidString, name: line.name, display: line.display,
                                       realPath: line.realFile.path, lineIndex: line.index, removedAt: Date())
            records.insert(secret, at: 0)
            return secret
        }
    }

    func removed() -> [RemovedSecret] {
        lock.withLock { records }
    }

    func putBack(_ removed: RemovedSecret) throws {
        try lock.withLock {
            guard records.contains(where: { $0.id == removed.id }) else { throw ShellSecretsError.changedSinceRead }
            guard !present.contains(removed.name) else { throw ShellSecretsError.alreadyBack(removed.display) }
            present.insert(removed.name)
            version += 1
            records.removeAll { $0.id == removed.id }
        }
    }

    func forget(_ removed: RemovedSecret) {
        lock.withLock { records.removeAll { $0.id == removed.id } }
    }

    // MARK: Lines

    /// Called with the lock held.
    private func line(_ name: String, index: Int) -> ShellSecretLine {
        ShellSecretLine(name: name, file: Self.file, realFile: Self.file, display: "~/.zshrc", index: index,
                        syntax: .sh, fileHash: "sample-\(version)")
    }

    /// The line is still set and nothing changed since it was found. Called with the lock held.
    private func check(_ line: ShellSecretLine) throws {
        guard present.contains(line.name), let index = Self.lines[line.name],
              self.line(line.name, index: index) == line else { throw ShellSecretsError.changedSinceRead }
    }
}
