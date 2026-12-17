#if CORAL_MEMORY
import AppKit
import Darwin
import Foundation
import Observation

/// Vendor and sharing copy for each agent offered in Coral Memory (`MEM4.1`).
enum MemoryVendorInfo {
    static func vendorName(for kind: AgentKind) -> String {
        switch kind {
        case .claudeCode: "Anthropic"
        case .codex: "OpenAI"
        case .copilot: "GitHub"
        case .openCode: "OpenCode's configured model provider"
        case .antigravity: "Google"
        case .pi: "pi's configured model provider"
        case .shell: "none"
        }
    }

    static func sharingLine(for kind: AgentKind) -> String {
        switch kind {
        case .claudeCode: "Shares injected notes and search answers with Anthropic"
        case .codex: "Shares injected notes and search answers with OpenAI"
        case .copilot: "Shares injected notes and search answers with GitHub"
        case .openCode: "Shares injected notes and search answers with OpenCode's model provider"
        case .antigravity: "Shares injected notes and search answers with Google"
        case .pi: "Shares injected notes and search answers with pi's model provider"
        case .shell: ""
        }
    }

    /// Formats `url` with `~/` when inside `home`.
    static func shownPath(for url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let p = url.standardizedFileURL.path
        let h = home.standardizedFileURL.path
        if p == h { return "~" }
        if p.hasPrefix(h + "/") { return "~" + p.dropFirst(h.count) }
        return p
    }
}

/// View model for `Settings -> Memory` (`MEM4.1`), communicating strictly through `MemoryExtension.runControl`
/// (`coral-memory ctl`). Keeps zero files on disk while Memory is off and unconsented.
@MainActor
@Observable
final class MemoryPageModel {
    static let shared = MemoryPageModel()

    struct FirstRunProgress: Equatable, Sendable {
        var status: String
        var runs: Int
        var sessions: Int
        var learned: Int
    }

    struct FirstRunEstimateInfo: Equatable, Sendable {
        var sessions: Int
        var projects: Int
        var runs: Int
        var dollars: Double
        var minutes: Int
        var capDollars: Double
    }

    struct FileEntry: Identifiable, Equatable, Sendable {
        var path: String
        var folder: String
        var projectRoot: String?
        var revision: String?
        var byteCount: Int
        var activeFactCount: Int
        var exists: Bool

        var id: String { path }

        var title: String {
            if path == "USER.md" { return "USER.md" }
            if !folder.isEmpty, path.hasPrefix(folder + "/") {
                return String(path.dropFirst(folder.count + 1))
            }
            return path
        }

        var groupTitle: String {
            if path == "USER.md" { return "Every project" }
            if let projectRoot, !projectRoot.isEmpty {
                return URL(fileURLWithPath: projectRoot).lastPathComponent
            }
            if folder.hasPrefix("projects/") {
                return String(folder.dropFirst("projects/".count))
            }
            return "Project"
        }

        var subtitle: String {
            if path == "USER.md" {
                return exists ? "\(activeFactCount) \(activeFactCount == 1 ? "directive" : "directives")" : "Global preferences across projects"
            }
            if path.hasSuffix("/archive.md") {
                return "Archived notes"
            }
            if path.contains("/missions/") {
                return "Mission workstream summary"
            }
            if path.hasSuffix("/decisions.md") {
                return "\(activeFactCount) \(activeFactCount == 1 ? "decision" : "decisions")"
            }
            return "\(activeFactCount) \(activeFactCount == 1 ? "note" : "notes")"
        }
    }

    enum FileDisplayRow: Identifiable, Equatable, Sendable {
        case heading(index: Int, level: Int, text: String)
        case prose(index: Int, text: String)
        case bullet(ForgettableLine)

        var id: String {
            switch self {
            case .heading(let idx, _, let text): "h:\(idx):\(text)"
            case .prose(let idx, let text): "p:\(idx):\(text)"
            case .bullet(let line): "b:\(line.id)"
            }
        }
    }

    struct LoadedFile: Equatable, Sendable {
        var path: String
        var exists: Bool
        var rawText: String
        var displayText: String
        var revision: String?
        var projectRoot: String?
        var displayRows: [FileDisplayRow]
        var forgettableLines: [ForgettableLine]
    }

    struct ForgettableLine: Identifiable, Equatable, Sendable {
        var id: String { "\(index):\(rawLine)" }
        var index: Int
        var rawLine: String
        var shownLine: String
        var isSuperseded: Bool = false
    }

    struct NoteSearchHit: Identifiable, Equatable, Sendable {
        var id: String { "\(index):\(path):\(line)" }
        var index: Int
        var path: String
        var folder: String
        var line: String
        var cleanLine: String
    }

    struct SessionSearchHit: Identifiable, Equatable, Sendable {
        var id: String
        var agent: String
        var folder: String
        var lastActiveAt: Date
        var title: String?
        var goal: String?
        var now: String?
    }

    struct NeverSaveItem: Identifiable, Equatable, Sendable {
        var id: String
        var text: String
        var folder: String
        var added: String
    }

    struct ProjectItem: Identifiable, Equatable, Sendable {
        var id: String { root.isEmpty ? (folder ?? name) : root }
        var name: String
        var root: String
        var folder: String?
        var excluded: Bool
        var hasStoredNotes: Bool
    }

    struct UndoBanner: Equatable, Sendable {
        var id = UUID()
        var receiptJSON: Data
        var shownLine: String
        var neverSaved: Bool
    }

    let root: URL
    let binaryOverride: URL?

    // Loaded state
    private(set) var loaded = false
    private(set) var binaryAvailable = false
    private(set) var existsOnDisk = false
    private(set) var claudeAvailable = false
    private(set) var workerRunning = false
    private(set) var state: MemoryExtension.State = .off
    private(set) var firstRun: FirstRunProgress?
    private(set) var firstRunEstimate: FirstRunEstimateInfo?
    private(set) var estimatingFirstRun = false
    private(set) var startingFirstRun = false

    // Consent card (`0.8 s` arming, never Return/Space/repeats)
    private(set) var askingConsent = false
    private(set) var consentError: String?
    var consentAgents: Set<AgentKind> = [.claudeCode, .codex]
    let consentArm = CardArm()

    // Browser & inline editor
    private(set) var files: [FileEntry] = []
    private(set) var selectedPath: String = "USER.md"
    private(set) var currentFile: LoadedFile?
    private(set) var isEditingFile = false
    private(set) var editingPath: String?
    private(set) var editingBaseRevision: String?
    var editDraft = ""
    private(set) var savingEdit = false

    // Search
    var searchQuery = ""
    private(set) var searching = false
    private(set) var noteHits: [NoteSearchHit] = []
    private(set) var sessionHits: [SessionSearchHit] = []

    // Forget + 10 s Undo
    private(set) var undoBanner: UndoBanner?
    @ObservationIgnored private var undoTask: Task<Void, Never>?

    // Never-save & projects
    private(set) var neverSaveItems: [NeverSaveItem] = []
    var newNeverSaveText = ""
    private(set) var projects: [ProjectItem] = []
    @ObservationIgnored var workspaceProjectFolders: @MainActor () -> [(name: String, folder: String)] = {
        WorkspaceWindowController.all
            .flatMap { $0.model.projects }
            .compactMap { p in
                guard let folder = p.folder, !folder.isEmpty else { return nil }
                return (p.name, folder)
            }
    }

    private(set) var lastError: String?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var lastDiskFingerprint: DiskFingerprint?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var workerBootingUntil: Date?
    @ObservationIgnored private var reloadGeneration: UInt64 = 0
    @ObservationIgnored private var fileReadGeneration: UInt64 = 0
    @ObservationIgnored private var searchGeneration: UInt64 = 0
    @ObservationIgnored private var activeMutations = 0

    var isPerformingMutation: Bool { activeMutations > 0 }

    var isFirstRunActive: Bool {
        guard firstRun?.status == "running" else { return false }
        if workerRunning { return true }
        if let until = workerBootingUntil, Date() < until { return true }
        return false
    }

    init(root: URL = MemoryExtension.defaultRootURL(), binary: URL? = nil) {
        self.root = root
        self.binaryOverride = binary
        consentArm.delay = 0.8
        consentArm.inKeyWindow = false
    }

    var shownRootPath: String {
        MemoryVendorInfo.shownPath(for: root)
    }

    private var resolvedBinary: URL? {
        binaryOverride ?? MemoryExtension.locateBinary()
    }

    // MARK: - Reload

    func reload() async {
        reloadGeneration &+= 1
        let gen = reloadGeneration
        binaryAvailable = resolvedBinary != nil
        guard binaryAvailable else {
            state = .off
            loaded = true
            return
        }

        let statusResult = await control(["status"])
        guard gen == reloadGeneration else { return }
        switch statusResult {
        case .failure(let err):
            lastError = err.localizedDescription
            loaded = true
            return
        case .success(let data):
            parseStatus(data)
        }

        let listResult = await control(["list"])
        guard gen == reloadGeneration else { return }
        switch listResult {
        case .failure(let err):
            lastError = err.localizedDescription
        case .success(let data):
            parseList(data)
        }

        if isEditingFile, let ep = editingPath, !files.contains(where: { $0.path == ep }) {
            cancelEditing()
        }

        if files.contains(where: { $0.path == selectedPath }) {
            await loadSelectedFile(selectedPath)
        } else if let first = files.first {
            if isEditingFile { cancelEditing() }
            selectedPath = first.path
            await loadSelectedFile(first.path)
        }
        guard gen == reloadGeneration else { return }
        loaded = true
        lastDiskFingerprint = Self.readDiskFingerprint(at: root)
        updateFirstRunPolling()
    }

    func startLiveWatch() {
        guard watchTask == nil else { return }
        watchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, let self else { return }
                await self.checkDiskChangesIfIdle()
            }
        }
    }

    func checkDiskChangesIfIdle() async {
        guard !isPerformingMutation, !isEditingFile, !askingConsent else { return }
        let fp = Self.readDiskFingerprint(at: root)
        if fp != lastDiskFingerprint || workerRunning || isFirstRunActive {
            lastDiskFingerprint = fp
            await reload()
        }
    }

    func stopTasks() {
        pollTask?.cancel()
        pollTask = nil
        watchTask?.cancel()
        watchTask = nil
        searchTask?.cancel()
        searchTask = nil
        undoTask?.cancel()
        undoTask = nil
        // Never retain forgotten plaintext in RAM once the user leaves Settings -> Memory.
        undoBanner = nil
    }

    private func withMutation<T>(_ body: () async -> T) async -> T {
        activeMutations += 1
        defer { activeMutations -= 1 }
        return await body()
    }

    private func control(_ args: [String], stdin: Data? = nil, timeout: Double = 30) async -> Result<Data, MemoryExtension.ControlError> {
        await MemoryExtension.runControl(args, stdin: stdin, root: root, binary: resolvedBinary, timeout: timeout)
    }

    private func parseStatus(_ data: Data) {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        existsOnDisk = (obj["existsOnDisk"] as? Bool) ?? false
        claudeAvailable = (obj["claudeAvailable"] as? Bool) ?? false
        workerRunning = (obj["workerRunning"] as? Bool) ?? false
        if workerRunning { workerBootingUntil = nil }
        if let cfgObj = obj["config"] as? [String: Any] {
            state = MemoryExtension.parseState(cfgObj)
            if let fr = cfgObj["firstRun"] as? [String: Any], let status = fr["status"] as? String {
                firstRun = FirstRunProgress(
                    status: status,
                    runs: (fr["runs"] as? Int) ?? Int((fr["runs"] as? Double) ?? 0),
                    sessions: (fr["sessions"] as? Int) ?? Int((fr["sessions"] as? Double) ?? 0),
                    learned: (fr["learned"] as? Int) ?? Int((fr["learned"] as? Double) ?? 0)
                )
                if status != "running" { workerBootingUntil = nil }
            } else {
                firstRun = nil
                workerBootingUntil = nil
            }
        }
    }

    private func parseList(_ data: Data) {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }

        var parsedFiles: [FileEntry] = []
        var sawUser = false
        for raw in (obj["files"] as? [[String: Any]]) ?? [] {
            guard let path = raw["path"] as? String else { continue }
            if path == "USER.md" { sawUser = true }
            parsedFiles.append(FileEntry(
                path: path,
                folder: (raw["folder"] as? String) ?? "",
                projectRoot: raw["projectRoot"] as? String,
                revision: raw["revision"] as? String,
                byteCount: (raw["byteCount"] as? Int) ?? Int((raw["byteCount"] as? Double) ?? 0),
                activeFactCount: (raw["activeFactCount"] as? Int) ?? Int((raw["activeFactCount"] as? Double) ?? 0),
                exists: true
            ))
        }
        if !sawUser {
            parsedFiles.insert(FileEntry(
                path: "USER.md",
                folder: "",
                projectRoot: nil,
                revision: nil,
                byteCount: 0,
                activeFactCount: 0,
                exists: false
            ), at: 0)
        } else {
            parsedFiles.sort { a, b in
                if a.path == "USER.md" { return true }
                if b.path == "USER.md" { return false }
                return a.path < b.path
            }
        }
        files = parsedFiles

        var parsedNever: [NeverSaveItem] = []
        for raw in (obj["neverSave"] as? [[String: Any]]) ?? [] {
            guard let id = raw["id"] as? String, let text = raw["text"] as? String else { continue }
            parsedNever.append(NeverSaveItem(
                id: id,
                text: text,
                folder: (raw["folder"] as? String) ?? "",
                added: (raw["added"] as? String) ?? ""
            ))
        }
        neverSaveItems = parsedNever

        let canonicalExcluded = Set(state.excludedProjects.map(MemoryExtension.canonicalProjectPath).filter { !$0.isEmpty })

        var byRoot: [String: ProjectItem] = [:]
        for raw in (obj["projects"] as? [[String: Any]]) ?? [] {
            let folder = (raw["folder"] as? String) ?? ""
            let rootPath = (raw["root"] as? String) ?? ""
            let excluded = (raw["excluded"] as? Bool) ?? false
            let canonicalRoot = rootPath.isEmpty ? "" : MemoryExtension.canonicalProjectPath(rootPath)
            let key = canonicalRoot.isEmpty ? folder : canonicalRoot
            guard !key.isEmpty else { continue }
            let name = canonicalRoot.isEmpty
                ? String(folder.dropFirst("projects/".count))
                : URL(fileURLWithPath: canonicalRoot).lastPathComponent
            byRoot[key] = ProjectItem(
                name: name,
                root: canonicalRoot,
                folder: folder,
                excluded: excluded,
                hasStoredNotes: true
            )
        }
        for canonExcl in canonicalExcluded {
            if var existing = byRoot[canonExcl] {
                existing.excluded = true
                byRoot[canonExcl] = existing
            } else {
                byRoot[canonExcl] = ProjectItem(
                    name: URL(fileURLWithPath: canonExcl).lastPathComponent,
                    root: canonExcl,
                    folder: nil,
                    excluded: true,
                    hasStoredNotes: false
                )
            }
        }
        for openProj in workspaceProjectFolders() {
            let key = MemoryExtension.canonicalProjectPath(openProj.folder)
            guard !key.isEmpty else { continue }
            let isExcl = canonicalExcluded.contains { canon in
                key == canon || key.hasPrefix(canon + "/")
            }
            if var existing = byRoot[key] {
                if existing.name.isEmpty { existing.name = openProj.name }
                if isExcl { existing.excluded = true }
                byRoot[key] = existing
            } else {
                byRoot[key] = ProjectItem(
                    name: openProj.name,
                    root: key,
                    folder: nil,
                    excluded: isExcl,
                    hasStoredNotes: false
                )
            }
        }
        projects = byRoot.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - Enable / Consent (`0.8 s` arming, never Return/Space/repeats)

    func requestSetEnabled(_ on: Bool) async {
        lastError = nil
        consentError = nil
        if on && !state.consentAnswered {
            consentAgents = state.pickedAgents.isEmpty ? [.claudeCode, .codex] : state.pickedAgents
            consentArm.shown = false
            consentArm.inKeyWindow = false
            consentArm.lastMouseDown = nil
            askingConsent = true
            return
        }
        if !on {
            await applyConfig(["--enabled", "false"])
        } else {
            var args = ["--enabled", "true"]
            if !state.wantsLearn && !state.wantsInject {
                args += ["--learn", "true", "--inject", "true"]
            }
            if state.pickedAgents.isEmpty {
                args += ["--agents", "claudeCode,codex"]
            }
            await applyConfig(args)
        }
    }

    func recordMouseDown(at time: Date = Date()) {
        guard askingConsent else { return }
        consentArm.lastMouseDown = time
    }

    func toggleConsentAgent(_ kind: AgentKind) {
        consentError = nil
        if consentAgents.contains(kind) {
            consentAgents.remove(kind)
        } else {
            consentAgents.insert(kind)
        }
        if askingConsent {
            consentArm.rearm()
        }
    }

    func cancelConsent() {
        consentArm.shown = false
        consentArm.inKeyWindow = false
        consentArm.lastMouseDown = nil
        consentError = nil
        askingConsent = false
    }

    /// Confirms consent only once the `0.8 s` arming delay has elapsed in the key window with no intervening keys,
    /// and (for pointer clicks) only when `leftMouseDown` happened after arming.
    @discardableResult
    func confirmConsent(by source: CardArm.Source = .key) async -> Bool {
        guard askingConsent else { return false }
        guard !consentAgents.isEmpty else {
            consentError = "Pick at least one agent to turn on Memory."
            return false
        }
        guard consentArm.canPress(by: source) else {
            if source == .key {
                consentArm.rearm()
            }
            return false
        }
        let ordered = MemoryExtension.offeredAgents.filter { consentAgents.contains($0) }.map(\.rawValue).joined(separator: ",")
        cancelConsent()
        await applyConfig([
            "--enabled", "true",
            "--consent", "true",
            "--learn", "true",
            "--inject", "true",
            "--agents", ordered,
        ])
        return true
    }

    /// Synchronous `NSEvent` handler for `SettingsWindowController`: swallows Return/Space (even with Caps Lock,
    /// Shift, Option, or Control) and held `Cmd+Return` repeats, rearms synchronously on any intervening key,
    /// allows `Tab`/`Shift+Tab` inside the card (while rearming), and allows `Cmd+Q`.
    func handleConsentKeyEvent(_ event: NSEvent) -> Bool {
        guard askingConsent else { return false }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function, .capsLock])

        if mods == .command, event.shortcutKey == "q" {
            return false
        }
        if mods == .command, event.shortcutKey == "w" {
            cancelConsent()
            return false
        }
        if mods.isEmpty, event.keyCode == 53, !event.isARepeat {
            cancelConsent()
            return true
        }
        // Tab / Shift+Tab moves keyboard focus within the consent card while restarting the 0.8 s wait.
        if event.keyCode == 48, mods.subtracting([.shift]).isEmpty {
            consentArm.rearm()
            return false
        }
        if mods == .command, (event.keyCode == 36 || event.keyCode == 76), !event.isARepeat {
            if consentAgents.isEmpty {
                consentError = "Pick at least one agent to turn on Memory."
                consentArm.rearm()
                return true
            }
            if consentArm.canPress(by: .key) {
                Task { @MainActor [weak self] in
                    _ = await self?.confirmConsent(by: .key)
                }
            } else {
                consentArm.rearm()
            }
            return true
        }
        consentArm.rearm()
        return true
    }

    /// Async helper for deterministic key-code unit tests (`MEM4.1`).
    func handleConsentKey(keyCode: UInt16, command: Bool, isRepeat: Bool = false) async -> Bool {
        guard askingConsent else { return false }
        if !command && keyCode == 53 && !isRepeat {
            cancelConsent()
            return true
        }
        if command && (keyCode == 36 || keyCode == 76) && !isRepeat {
            _ = await confirmConsent(by: .key)
            return true
        }
        consentArm.rearm()
        return true
    }

    // MARK: - Config switches

    func setLearn(_ on: Bool) async {
        await applyConfig(["--learn", on ? "true" : "false"])
    }

    func setInject(_ on: Bool) async {
        await applyConfig(["--inject", on ? "true" : "false"])
    }

    func setRetentionDays(_ days: Int) async {
        await applyConfig(["--retention-days", "\(days)"])
    }

    func setAgentPicked(_ kind: AgentKind, on: Bool) async {
        var next = state.pickedAgents
        if on { next.insert(kind) } else { next.remove(kind) }
        let ordered = MemoryExtension.offeredAgents.filter { next.contains($0) }.map(\.rawValue).joined(separator: ",")
        await applyConfig(["--agents", ordered])
    }

    func setAntigravityGlobal(_ on: Bool) async {
        await applyConfig(["--antigravity-global", on ? "true" : "false"])
    }

    private func applyConfig(_ flags: [String]) async {
        await withMutation {
            lastError = nil
            switch await control(["set-config"] + flags) {
            case .failure(let err):
                lastError = err.localizedDescription
            case .success:
                await reload()
            }
        }
    }

    // MARK: - Browser, Inline Edit, Forget + 10 s Undo

    func selectFile(_ path: String) async {
        if isEditingFile {
            cancelEditing()
        }
        selectedPath = path
        await loadSelectedFile(path)
        if let loadedFile = currentFile,
           loadedFile.path == path,
           let listed = files.first(where: { $0.path == path }),
           (listed.exists != loadedFile.exists || listed.revision != loadedFile.revision) {
            if case .success(let listData) = await control(["list"]),
               selectedPath == path {
                parseList(listData)
                lastDiskFingerprint = Self.readDiskFingerprint(at: root)
            }
        }
    }

    func prepareQuickSearchFile(_ path: String) {
        searchTask?.cancel()
        searchGeneration &+= 1
        searching = false
        searchQuery = ""
        noteHits = []
        sessionHits = []
        if isEditingFile {
            cancelEditing()
        }
        selectedPath = path
    }

    func openFileFromQuickSearch(_ path: String) async {
        prepareQuickSearchFile(path)
        await reload()
    }

    func prepareQuickSearchQuery(_ query: String) {
        searchTask?.cancel()
        searchQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func openQueryFromQuickSearch(_ query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        prepareQuickSearchQuery(trimmed)
        await reload()
        if !trimmed.isEmpty {
            await performSearchNow()
        }
    }

    private func loadSelectedFile(_ path: String) async {
        fileReadGeneration &+= 1
        let gen = fileReadGeneration
        let result = await control(["read", "--path", path])
        guard gen == fileReadGeneration, selectedPath == path else { return }
        switch result {
        case .failure(let err):
            lastError = err.localizedDescription
        case .success(let data):
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            let exists = (obj["exists"] as? Bool) ?? false
            let rawText = (obj["text"] as? String) ?? ""
            let displayText = (obj["displayText"] as? String) ?? ""
            let revision = obj["revision"] as? String
            let projectRoot = obj["projectRoot"] as? String
            let parsed = Self.parseDisplayRows(path: path, rawText: rawText)
            currentFile = LoadedFile(
                path: path,
                exists: exists,
                rawText: rawText,
                displayText: displayText,
                revision: revision,
                projectRoot: projectRoot,
                displayRows: parsed.rows,
                forgettableLines: parsed.forgettable
            )
        }
    }

    static func extractForgettableLines(path: String, rawText: String) -> [ForgettableLine] {
        parseDisplayRows(path: path, rawText: rawText).forgettable
    }

    static func parseDisplayRows(path: String, rawText: String) -> (rows: [FileDisplayRow], forgettable: [ForgettableLine]) {
        guard !rawText.isEmpty else { return ([], []) }
        var rows: [FileDisplayRow] = []
        var forgettable: [ForgettableLine] = []
        var nextDirectiveSuperseded = false

        for (idx, line) in rawText.components(separatedBy: "\n").enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                continue
            }
            if trimmed.hasPrefix("<!--") && trimmed.hasSuffix("-->") {
                if trimmed.contains("status: superseded") {
                    nextDirectiveSuperseded = true
                } else if trimmed.contains("status: active") {
                    nextDirectiveSuperseded = false
                }
                continue
            }
            if trimmed.hasPrefix("- (removed") {
                nextDirectiveSuperseded = false
                continue
            }
            if trimmed.hasPrefix("#") {
                nextDirectiveSuperseded = false
                let hashes = trimmed.prefix { $0 == "#" }.count
                let headingText = trimmed.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
                if !headingText.isEmpty {
                    rows.append(.heading(index: idx, level: min(max(hashes, 1), 4), text: headingText))
                }
                continue
            }

            let isSupersededComment = nextDirectiveSuperseded
            nextDirectiveSuperseded = false

            if path == "USER.md" {
                var body = trimmed.hasPrefix("- ") ? String(trimmed.dropFirst(2)) : trimmed
                var struck = isSupersededComment
                if body.hasPrefix("~~") && body.hasSuffix("~~") && body.count > 4 {
                    struck = true
                    body = String(body.dropFirst(2).dropLast(2))
                } else if let closeTilde = body.range(of: "~~ "), body.hasPrefix("~~") {
                    struck = true
                    body.removeSubrange(closeTilde.lowerBound..<body.index(closeTilde.lowerBound, offsetBy: 2))
                    body = String(body.dropFirst(2))
                }
                let clean = stripMetadataForDisplay(body)
                guard !clean.isEmpty else { continue }
                let item = ForgettableLine(index: idx, rawLine: line, shownLine: clean, isSuperseded: struck)
                rows.append(.bullet(item))
                forgettable.append(item)
            } else if trimmed.hasPrefix("- ") {
                var withoutBullet = String(trimmed.dropFirst(2))
                var struck = isSupersededComment
                if withoutBullet.hasPrefix("~~") {
                    struck = true
                    withoutBullet = withoutBullet.replacingOccurrences(of: "~~", with: "")
                }
                let clean = stripMetadataForDisplay(withoutBullet)
                guard !clean.isEmpty else { continue }
                let item = ForgettableLine(index: idx, rawLine: line, shownLine: clean, isSuperseded: struck)
                rows.append(.bullet(item))
                forgettable.append(item)
            } else {
                let clean = stripMetadataForDisplay(trimmed)
                if !clean.isEmpty {
                    rows.append(.prose(index: idx, text: clean))
                }
            }
        }
        return (rows, forgettable)
    }

    static func stripMetadataForDisplay(_ text: String) -> String {
        var copy = text
        while let start = copy.range(of: "<!--"),
              let end = copy.range(of: "-->", range: start.upperBound..<copy.endIndex) {
            copy.removeSubrange(start.lowerBound..<end.upperBound)
        }
        // Strip `; keys: ...` inside `[source: ...; added: ...; keys: k1, k2]` blocks.
        if let regex = try? NSRegularExpression(pattern: #"(\[source:[^\]\n]*?)\s*;\s*keys:[^\]\n]*(?=\])"#) {
            let range = NSRange(copy.startIndex..<copy.endIndex, in: copy)
            copy = regex.stringByReplacingMatches(in: copy, range: range, withTemplate: "$1")
        }
        return copy.trimmingCharacters(in: .whitespaces)
    }

    func beginEditing() {
        guard let file = currentFile else { return }
        editingPath = file.path
        editingBaseRevision = file.exists ? (file.revision ?? "none") : "none"
        editDraft = file.rawText
        isEditingFile = true
        lastError = nil
    }

    func cancelEditing() {
        isEditingFile = false
        editingPath = nil
        editingBaseRevision = nil
        editDraft = ""
        lastError = nil
    }

    func saveEdit() async {
        guard isEditingFile, let targetPath = editingPath ?? currentFile?.path else { return }
        let expected = editingBaseRevision ?? (currentFile?.exists == true ? (currentFile?.revision ?? "none") : "none")
        savingEdit = true
        lastError = nil
        defer { savingEdit = false }

        let res = await withMutation {
            await control(
                ["edit", "--path", targetPath, "--expected-revision", expected, "--redact", "--stdin"],
                stdin: Data(editDraft.utf8)
            )
        }
        switch res {
        case .failure(let err):
            if err.localizedDescription == "conflict" {
                lastError = "Another agent updated \(targetPath) while you were editing. Reload the file and apply your change again."
            } else {
                lastError = err.localizedDescription
            }
        case .success:
            cancelEditing()
            await reload()
        }
    }

    func forget(line: String, shownLine: String? = nil, in path: String, neverSave: Bool) async {
        await withMutation {
            lastError = nil
            var args = ["forget", "--path", path, "--stdin"]
            if neverSave { args.append("--never-save") }
            switch await control(args, stdin: Data(line.utf8)) {
            case .failure(let err):
                lastError = err.localizedDescription
            case .success(let data):
                if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let receiptObj = obj["receipt"],
                   let receiptData = try? JSONSerialization.data(withJSONObject: receiptObj) {
                    let banner = UndoBanner(
                        receiptJSON: receiptData,
                        shownLine: shownLine ?? Self.stripMetadataForDisplay(line),
                        neverSaved: neverSave
                    )
                    undoBanner = banner
                    scheduleUndoExpiry(for: banner.id)
                }
                await reload()
                if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await performSearchNow()
                }
            }
        }
    }

    private func scheduleUndoExpiry(for id: UUID) {
        undoTask?.cancel()
        undoTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, self.undoBanner?.id == id else { return }
            self.undoBanner = nil
        }
    }

    func undoForget() async {
        guard let banner = undoBanner else { return }
        undoTask?.cancel()
        undoBanner = nil
        await withMutation {
            lastError = nil
            switch await control(["undo-forget", "--stdin"], stdin: banner.receiptJSON) {
            case .failure(let err):
                if err.localizedDescription == "conflict" {
                    lastError = "Another agent updated that file before Undo ran."
                } else {
                    lastError = err.localizedDescription
                }
            case .success:
                await reload()
                if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await performSearchNow()
                }
            }
        }
    }

    // MARK: - Search

    func updateSearchQuery(_ text: String) {
        searchQuery = text
        searchTask?.cancel()
        searchGeneration &+= 1
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searching = false
            noteHits = []
            sessionHits = []
            return
        }
        searching = true
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            await self.performSearchNow()
        }
    }

    func performSearchNow() async {
        searchGeneration &+= 1
        let gen = searchGeneration
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searching = false
            noteHits = []
            sessionHits = []
            return
        }
        searching = true
        lastError = nil
        let result = await control(["search", "--query", trimmed, "--scope", "all", "--limit", "25"])
        guard gen == searchGeneration else { return }
        searching = false
        switch result {
        case .failure(let err):
            lastError = err.localizedDescription
        case .success(let data):
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            let rawNotes = (obj["notes"] as? [[String: Any]]) ?? []
            var parsedNotes: [NoteSearchHit] = []
            for (idx, item) in rawNotes.enumerated() {
                guard let path = item["path"] as? String,
                      let line = item["line"] as? String else { continue }
                let rawClean = (item["cleanLine"] as? String) ?? line
                parsedNotes.append(NoteSearchHit(
                    index: idx,
                    path: path,
                    folder: (item["folder"] as? String) ?? "",
                    line: line,
                    cleanLine: Self.stripMetadataForDisplay(rawClean)
                ))
            }
            noteHits = parsedNotes
            sessionHits = ((obj["sessions"] as? [[String: Any]]) ?? []).compactMap { item in
                guard let id = item["id"] as? String else { return nil }
                let ts = (item["lastActiveAt"] as? Double) ?? 0
                return SessionSearchHit(
                    id: id,
                    agent: (item["agent"] as? String) ?? "",
                    folder: (item["folder"] as? String) ?? "",
                    lastActiveAt: Date(timeIntervalSince1970: ts),
                    title: item["title"] as? String,
                    goal: item["goal"] as? String,
                    now: item["now"] as? String
                )
            }
        }
    }

    // MARK: - Never-save list

    func addNeverSave(_ rawText: String? = nil) async {
        let text = (rawText ?? newNeverSaveText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        await withMutation {
            lastError = nil
            switch await control(["never-save", "--stdin"], stdin: Data(text.utf8)) {
            case .failure(let err):
                lastError = err.localizedDescription
            case .success:
                if rawText == nil { newNeverSaveText = "" }
                await reload()
            }
        }
    }

    func removeNeverSave(_ id: String) async {
        await withMutation {
            lastError = nil
            switch await control(["remove-never-save", "--id", id]) {
            case .failure(let err):
                lastError = err.localizedDescription
            case .success:
                await reload()
            }
        }
    }

    // MARK: - Projects (opt-out & Forget this project)

    func setProjectIncluded(_ project: ProjectItem, included: Bool) async {
        guard !project.root.isEmpty else { return }
        if included {
            await applyConfig(["--include-project", project.root])
        } else {
            await applyConfig(["--exclude-project", project.root])
        }
    }

    func forgetProject(_ project: ProjectItem, excludeFuture: Bool) async {
        let target = project.root.isEmpty ? (project.folder ?? "") : project.root
        guard !target.isEmpty else { return }
        await withMutation {
            lastError = nil
            if isEditingFile, let ep = editingPath, let folder = project.folder,
               (ep == folder || ep.hasPrefix(folder + "/")) {
                cancelEditing()
            }
            var args = ["forget-project", "--project", target]
            if excludeFuture { args.append("--exclude-future") }
            switch await control(args) {
            case .failure(let err):
                lastError = err.localizedDescription
            case .success:
                await reload()
            }
        }
    }

    // MARK: - Past sessions (First-run learning)

    func estimateFirstRun() async {
        estimatingFirstRun = true
        lastError = nil
        defer { estimatingFirstRun = false }
        switch await control(["first-run-plan", "--window-days", "\(state.retentionDays)"], timeout: 60) {
        case .failure(let err):
            lastError = err.localizedDescription
        case .success(let data):
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let est = obj["estimate"] as? [String: Any] else { return }
            firstRunEstimate = FirstRunEstimateInfo(
                sessions: (est["sessions"] as? Int) ?? Int((est["sessions"] as? Double) ?? 0),
                projects: (est["projects"] as? Int) ?? Int((est["projects"] as? Double) ?? 0),
                runs: (est["runs"] as? Int) ?? Int((est["runs"] as? Double) ?? 0),
                dollars: (obj["estimatedDollars"] as? Double) ?? 0,
                minutes: (obj["estimatedMinutes"] as? Int) ?? Int((obj["estimatedMinutes"] as? Double) ?? 1),
                capDollars: (obj["capDollars"] as? Double) ?? 2.0
            )
        }
    }

    func startFirstRun() async {
        startingFirstRun = true
        lastError = nil
        firstRunEstimate = nil
        workerBootingUntil = Date().addingTimeInterval(5.0)
        defer { startingFirstRun = false }
        await withMutation {
            switch await control(["first-run-start", "--window-days", "\(state.retentionDays)"]) {
            case .failure(let err):
                workerBootingUntil = nil
                lastError = err.localizedDescription
            case .success:
                await reload()
            }
        }
    }

    func stopFirstRun() async {
        workerBootingUntil = nil
        await withMutation {
            lastError = nil
            switch await control(["first-run-stop"]) {
            case .failure(let err):
                lastError = err.localizedDescription
            case .success:
                await reload()
            }
        }
    }

    private struct FileStamp: Equatable {
        var exists: Bool
        var sec: Int
        var nsec: Int
        var size: Int64
    }

    private struct DiskFingerprint: Equatable {
        var entries: [FileStamp]
    }

    private static func readDiskFingerprint(at root: URL) -> DiskFingerprint {
        let probes = [
            root.path,
            root.appendingPathComponent("config.json").path,
            root.appendingPathComponent("USER.md").path,
            root.appendingPathComponent("projects").path,
            root.appendingPathComponent(".git/logs/HEAD").path,
            root.appendingPathComponent(".git/HEAD").path,
            root.appendingPathComponent(".worker.lock").path,
        ]
        let stamps = probes.map { path -> FileStamp in
            var st = stat()
            guard lstat(path, &st) == 0 else {
                return FileStamp(exists: false, sec: 0, nsec: 0, size: 0)
            }
            return FileStamp(
                exists: true,
                sec: st.st_mtimespec.tv_sec,
                nsec: st.st_mtimespec.tv_nsec,
                size: st.st_size
            )
        }
        return DiskFingerprint(entries: stamps)
    }

    private func updateFirstRunPolling() {
        guard isFirstRunActive || workerRunning else {
            pollTask?.cancel()
            pollTask = nil
            return
        }
        guard pollTask == nil else { return }
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, let self else { return }
                if !self.isPerformingMutation, !self.isEditingFile, !self.askingConsent {
                    await self.reload()
                }
                if !self.isFirstRunActive && !self.workerRunning {
                    self.pollTask = nil
                    return
                }
            }
        }
    }

    // MARK: - Delete everything & Finder

    func showInFinder() {
        if FileManager.default.fileExists(atPath: root.path) {
            NSWorkspace.shared.activateFileViewerSelecting([root])
        } else {
            NSWorkspace.shared.open(root.deletingLastPathComponent())
        }
    }

    func deleteEverything() async {
        await withMutation {
            lastError = nil
            stopTasks()
            workerBootingUntil = nil
            reloadGeneration &+= 1
            fileReadGeneration &+= 1
            searchGeneration &+= 1
            firstRunEstimate = nil
            cancelEditing()
            let failed = await EraseAll.eraseMemory(root: root, binary: resolvedBinary)
            if !failed.isEmpty {
                lastError = "Could not completely delete \(shownRootPath)."
            }
            selectedPath = "USER.md"
            currentFile = nil
            noteHits = []
            sessionHits = []
            searchQuery = ""
            searching = false
            await reload()
        }
    }
}
#endif
