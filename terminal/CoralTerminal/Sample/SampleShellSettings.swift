import Foundation

/// The terminal settings page's sample (Figma T1 to T3): an invented `~/.zshrc` held in memory, for screenshots
/// and demos. Every operation works as on the real file (masking, Edit, Add, Remove, Text, put back) through the
/// same `ShellSettingsText`, but nothing is read from or written to this Mac. The syntax check only looks for an
/// open quote. The keys are made up.
actor SampleShellSettings: ShellSettingsSource {
    static let home = "/Users/you"
    static let file = URL(fileURLWithPath: "/Users/you/.zshrc")
    static let display = "~/.zshrc"

    static let text = """
        # Homebrew
        export PATH="$HOME/.local/bin:$PATH"
        export PATH="/opt/homebrew/bin:$PATH"
        zstyle ':completion:*' menu select

        # Keys
        export GEMINI_API_KEY='AIzaSy-sample-0000-not-a-real-key'
        export STRIPE_SECRET_KEY='sk_test_sample_0000_not_a_real_key'

        # Shortcuts
        alias gs='git status'
        alias dev='npm run dev'
        alias ll='ls -la'

        # Settings
        export EDITOR=code
        export NODE_ENV=development

        # History
        HISTFILE=~/.zsh_history
        HISTSIZE=10000
        SAVEHIST=10000
        setopt SHARE_HISTORY
        setopt HIST_IGNORE_DUPS
        setopt AUTO_CD

        # Completion and prompt
        autoload -Uz compinit
        compinit
        bindkey -e
        export GPG_TTY=$(tty)
        export NVM_DIR="$HOME/.nvm"
        [ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
        eval "$(starship init zsh)"

        """

    private var bytes: [UInt8]
    /// Copies kept before each change, newest last.
    private var versions: [(backup: SettingsBackup, bytes: [UInt8])] = []
    /// Names read as secrets whatever they are called: the ones given here and the ones added as secrets.
    private(set) var markedSecrets: Set<String>

    init(text: String = SampleShellSettings.text, markedSecrets: Set<String> = []) {
        bytes = Array(text.utf8)
        self.markedSecrets = markedSecrets
    }

    func read() async throws -> ShellSettingsSnapshot {
        current.snapshot(file: Self.file, realFile: Self.file, display: Self.display, hash: hash, exists: true)
    }

    func setValue(_ entry: ShellSettingEntry, to value: String, in snapshot: ShellSettingsSnapshot) async throws {
        try check(snapshot)
        save(try current.settingValue(entry, to: value))
    }

    @discardableResult
    func add(_ kind: ShellSettingEntry.Kind, name: String, value: String,
             in snapshot: ShellSettingsSnapshot) async throws -> String {
        try check(snapshot)
        let (bytes, line) = try current.adding(kind, name: name, value: value)
        if kind == .secret { markedSecrets.insert(name) }
        save(bytes)
        return line
    }

    func remove(_ entry: ShellSettingEntry, in snapshot: ShellSettingsSnapshot) async throws {
        try check(snapshot)
        save(try current.removing(entry))
    }

    func saveText(_ edited: String, basedOn snapshot: ShellSettingsSnapshot) async throws {
        try check(snapshot)
        let restored = try current.restored(edited: edited)
        let text = ShellSettingsText(Data(restored), kind: .zsh, home: Self.home, markedSecrets: markedSecrets)
        if let line = text.openLine { throw ShellSettingsError.syntax(line: line) }
        save(restored)
    }

    func lastVersion() async -> SettingsBackup? {
        versions.last?.backup
    }

    /// Like the real file: the copy put back goes, and the copy of what was there before puts that back.
    func putBackLastVersion() async throws {
        guard let last = versions.popLast() else { throw ShellSettingsError.changedSinceRead }
        save(last.bytes)
    }

    // MARK: State

    private var current: ShellSettingsText {
        ShellSettingsText(Data(bytes), kind: .zsh, home: Self.home, markedSecrets: markedSecrets)
    }
    private var hash: String { DotfileWriter.sha256(Data(bytes)) }

    private func check(_ snapshot: ShellSettingsSnapshot) throws {
        guard snapshot.fileHash == hash else { throw ShellSettingsError.changedSinceRead }
    }

    private func save(_ new: [UInt8]) {
        guard new != bytes else { return }
        let backup = SettingsBackup(id: UUID().uuidString, kind: DotfileWriter.Backups.settingsSave,
                                    display: Self.display, realPath: Self.file.path, at: Date(), hash: hash)
        versions.append((backup, bytes))
        bytes = new
    }
}
