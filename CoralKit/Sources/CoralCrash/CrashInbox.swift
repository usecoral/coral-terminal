#if os(macOS)
import Foundation
import MachO

/// Where an app keeps its crash-report state: whether it asks at all, and the time up to which crashes were asked
/// about already. Coral Island keeps both in UserDefaults; Coral Terminal in its settings database and a file.
public protocol CrashInboxState: Sendable {
    /// "Ask each time" (true) or "Never send" (false).
    var asking: Bool { get }
    /// Crashes before this were asked about already, or happened while asking was off.
    var lastSeen: Date? { get nonmutating set }
}

// MARK: - Finding the last crash

/// The crash waiting to be asked about, if any. Not tied to the main actor so tests can drive it directly; it reads
/// files, so an app calls it off the main thread.
public struct CrashInbox: Sendable {
    public let app: CrashApp
    public let state: CrashInboxState
    /// The notes the handler writes (CrashHandler.c), one per process that installs it.
    public let noteURLs: [URL]
    public var diagnosticReports: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
    /// What the last pass scrubs; nil looks it up (`.current`, which can wait on the network) when a report is built.
    public var privacy: CrashReportBuilder.Privacy?
    /// The running app's version and build, for a helper's macOS report, which leaves them empty, when no note
    /// from the same crash has them.
    public var appVersion: (version: String, build: String)?

    public init(app: CrashApp, state: CrashInboxState, noteURLs: [URL]) {
        self.app = app
        self.state = state
        self.noteURLs = noteURLs
    }

    /// The first launch with crash reports starts the clock: older macOS reports are never asked about.
    public func beginIfNeeded(now: Date) {
        if state.lastSeen == nil { state.lastSeen = now }
    }

    /// Deletes the notes and starts the clock again (for "Never send").
    public func forget(now: Date = Date()) {
        for url in noteURLs { try? FileManager.default.removeItem(at: url) }
        state.lastSeen = now
    }

    struct Note {
        let url: URL
        let text: String
        let parsed: CrashNote
    }

    /// Each note that is there and parses, newest first.
    var notes: [Note] {
        noteURLs.compactMap { url -> Note? in
            guard let text = try? String(contentsOf: url, encoding: .utf8), let parsed = CrashNote(text) else { return nil }
            return Note(url: url, text: text, parsed: parsed)
        }
        .sorted { ($0.parsed.time ?? .distantPast) > ($1.parsed.time ?? .distantPast) }
    }

    /// The app's and its helpers' macOS reports from after `lastSeen`, newest first.
    func systemReports() -> [(text: String, report: SystemReport)] {
        guard let since = state.lastSeen,
              let names = try? FileManager.default.contentsOfDirectory(atPath: diagnosticReports.path) else { return [] }
        let prefixes = app.reportFilePrefixes
        var found: [(text: String, report: SystemReport, time: Date)] = []
        for name in names where name.hasSuffix(".ips") && prefixes.contains(where: { name.hasPrefix($0) }) {
            let url = diagnosticReports.appendingPathComponent(name)
            // The file can't be newer than its crash; skip old ones without reading them.
            if let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               modified < since { continue }
            guard let text = try? String(contentsOf: url, encoding: .utf8), let report = SystemReport(text),
                  report.process(of: app) != nil, let time = report.captureTime, time > since else { continue }
            found.append((text, report, time))
        }
        return found.sorted { $0.time > $1.time }.map { ($0.text, $0.report) }
    }

    /// Something to ask about may be there: a note, or one of the app's macOS reports newer than the clock.
    public var hasNews: Bool {
        !notes.isEmpty || !systemReports().isEmpty
    }

    /// A note says a process crashed, but macOS's report for that crash isn't there (yet).
    public var isWaitingForSystemReport: Bool {
        let notes = self.notes
        guard !notes.isEmpty else { return false }
        let pids = Set(systemReports().compactMap(\.report.pid))
        return notes.contains { note in note.parsed.pid.map { !pids.contains($0) } ?? false }
    }

    /// Which crash to ask about: the newest one, a note or a macOS report (a tie goes to the note; a note's time is
    /// whole seconds, macOS's has fractions, so within a second is a tie). A note is asked
    /// about through macOS's report for the same pid when it is there (it has every thread). `.system(i)` or
    /// `.note(i)` index the given lists.
    enum Choice: Equatable { case system(Int), note(Int) }

    static func choose(notes: [CrashNote], systemReports: [SystemReport]) -> Choice? {
        let noteIndex = notes.indices.max { (notes[$0].time ?? .distantPast) < (notes[$1].time ?? .distantPast) }
        let notePIDs = Set(notes.compactMap(\.pid))
        let lone = systemReports.indices.filter { systemReports[$0].pid.map { !notePIDs.contains($0) } ?? true }
        let loneIndex = lone.max {
            (systemReports[$0].captureTime ?? .distantPast) < (systemReports[$1].captureTime ?? .distantPast)
        }
        if let noteIndex {
            let noteTime = notes[noteIndex].time ?? .distantPast
            if let loneIndex, let time = systemReports[loneIndex].captureTime, time > noteTime.addingTimeInterval(1) {
                return .system(loneIndex)
            }
            let pid = notes[noteIndex].pid
            if let match = systemReports.firstIndex(where: { $0.pid != nil && $0.pid == pid }) { return .system(match) }
            return .note(noteIndex)
        }
        return loneIndex.map { .system($0) }
    }

    /// The report to ask about, once. It deletes the notes it read and moves the clock to the newest crash it looked
    /// at (never to `now`), so a macOS report written a few seconds after a crash it didn't see is still found.
    public func take(now: Date, id: UUID = UUID()) -> CrashReport? {
        guard state.asking else {
            forget(now: now)
            return nil
        }
        let notes = self.notes
        let reports = systemReports()
        let times = notes.compactMap(\.parsed.time) + reports.compactMap(\.report.captureTime)
        guard let newest = times.max() ?? (notes.isEmpty ? nil : now) else { return nil }
        defer {
            for note in notes { try? FileManager.default.removeItem(at: note.url) }
            if newest > (state.lastSeen ?? .distantPast) { state.lastSeen = min(newest, now) }
        }
        let privacy = self.privacy ?? .current
        func fromNote(_ note: Note) -> CrashReport? {
            CrashReportBuilder.fromNote(note.text, app: app, id: id, privacy: privacy, symbolicate: CrashSymbols.name)
        }
        switch Self.choose(notes: notes.map(\.parsed), systemReports: reports.map(\.report)) {
        case .system(let index):
            let report = reports[index].report
            let note = notes.first { $0.parsed.pid != nil && $0.parsed.pid == report.pid }
            let version = note.flatMap { n in n.parsed.value("version").map { ($0, n.parsed.value("build") ?? "?") } }
                ?? appVersion
            // A report macOS wrote but that doesn't build falls back to the note for the same crash.
            return CrashReportBuilder.fromSystemReport(reports[index].text, app: app, id: id, privacy: privacy,
                                                       fallbackVersion: version) ?? note.flatMap(fromNote)
        case .note(let index):
            return fromNote(notes[index])
        case nil:
            return nil
        }
    }

    #if DEBUG
    /// `-simulateCrashReport`: a note as the handler would write it, from this launch's own stack.
    public func writeSimulatedNote(machine: CrashMachine = .current, to url: URL) {
        var lines = ["coral-crash 1", machine.noteHeader.trimmingCharacters(in: .newlines),
                     "pid \(getpid() - 1)", "time \(Int(Date().timeIntervalSince1970) - 60)",
                     "signal \(SIGSEGV)", "code 1", "address 0x10"]
        var images: [String: (UInt64, UInt64)] = [:]
        for address in Thread.callStackReturnAddresses.map({ $0.uint64Value }) {
            lines.append("frame 0x\(String(address, radix: 16))")
            var info = Dl_info()
            if dladdr(UnsafeRawPointer(bitPattern: UInt(address)), &info) != 0, let name = info.dli_fname {
                images[String(cString: name)] = (UInt64(UInt(bitPattern: info.dli_fbase)), 64 << 20)
            }
        }
        for (path, image) in images {
            lines.append("image 0x\(String(image.0, radix: 16)) 0x\(String(image.1, radix: 16)) \(path)")
        }
        lines.append("end")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    #endif
}

// MARK: - This Mac

/// The allowed facts about this Mac, written into the note while launching (the handler can't look them up).
public struct CrashMachine: Sendable, Equatable {
    public let version: String
    public let build: String
    public let os: String
    public let model: String
    public let arch: String
    /// A helper's name, written into its note; nil for the app.
    public var process: String?

    public init(version: String, build: String, os: String, model: String, arch: String, process: String? = nil) {
        self.version = version
        self.build = build
        self.os = os
        self.model = model
        self.arch = arch
        self.process = process
    }

    /// The running app's facts.
    public static var current: CrashMachine { current(bundle: .main) }

    /// `bundle`'s version (a helper passes its app's bundle) and this Mac's facts.
    public static func current(bundle: Bundle, process: String? = nil) -> CrashMachine {
        let info = bundle.infoDictionary
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var os = "macOS \(v.majorVersion).\(v.minorVersion)"
        if v.patchVersion > 0 { os += ".\(v.patchVersion)" }
        if let build = sysctlString("kern.osversion") { os += " (\(build))" }
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        return CrashMachine(version: info?["CFBundleShortVersionString"] as? String ?? "unknown",
                            build: info?["CFBundleVersion"] as? String ?? "?", os: os,
                            model: sysctlString("hw.model") ?? "Mac", arch: arch, process: process)
    }

    public var noteHeader: String {
        var header = "version \(version)\nbuild \(build)\nos \(os)\nmodel \(model)\narch \(arch)\n"
        if let process { header += "process \(process)\n" }
        return header
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}

/// Names an address in an image this process has loaded too: the same file, so the same offset.
public enum CrashSymbols {
    public static func name(imagePath: String, offset: UInt64) -> (String, Int)? {
        for index in 0..<_dyld_image_count() {
            guard let name = _dyld_get_image_name(index), String(cString: name) == imagePath,
                  let header = _dyld_get_image_header(index) else { continue }
            let address = UnsafeRawPointer(header).advanced(by: Int(offset))
            var info = Dl_info()
            guard dladdr(address, &info) != 0, info.dli_fbase == UnsafeMutableRawPointer(mutating: UnsafeRawPointer(header)),
                  let symbol = info.dli_sname, let start = info.dli_saddr else { return nil }
            return (demangle(String(cString: symbol)), address - UnsafeRawPointer(start))
        }
        return nil
    }

    private typealias Demangler = @convention(c) (UnsafePointer<CChar>?, Int, UnsafeMutablePointer<CChar>?,
                                                  UnsafeMutablePointer<Int>?, UInt32) -> UnsafeMutablePointer<CChar>?

    /// "$s5Coral12CrashReportsC5startyyF" → "Coral.CrashReports.start() -> ()", through the Swift runtime.
    public static func demangle(_ symbol: String) -> String {
        guard symbol.hasPrefix("$s") || symbol.hasPrefix("_$s"),
              let function = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "swift_demangle") else { return symbol }
        let demangler = unsafeBitCast(function, to: Demangler.self)
        return symbol.withCString { pointer in
            guard let out = demangler(pointer, strlen(pointer), nil, nil, 0) else { return symbol }
            defer { free(out) }
            return String(cString: out)
        }
    }
}
#endif
