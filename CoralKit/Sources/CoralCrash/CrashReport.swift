#if os(macOS)
import Foundation

/// One crash, ready to show and, only if the user clicks Send, to send. `text` is exactly what is sent.
/// See docs/15-crash-reports.md.
public struct CrashReport: Equatable, Sendable {
    public let id: UUID
    /// "0.1.0 (1)"
    public let appVersion: String
    /// "macOS 26.5.2 (25F84)"
    public let osVersion: String
    /// "Mac16,10"
    public let model: String
    /// One plain line for the prompt: "A memory error in IslandController.resize."
    public let summary: String
    /// The whole report, as shown under "Show what's sent" and as sent.
    public let text: String
    /// The helper that crashed (one of `CrashApp.helpers`), nil for the app itself.
    public let process: String?

    public init(id: UUID, appVersion: String, osVersion: String, model: String, summary: String, text: String,
                process: String? = nil) {
        self.id = id
        self.appVersion = appVersion
        self.osVersion = osVersion
        self.model = model
        self.summary = summary
        self.text = text
        self.process = process
    }
}

// MARK: - Building a report from an allow-list

/// Builds a report from a fixed list of allowed fields. It never copies a source and deletes from it: anything not
/// read here (paths, host and user names, serial numbers, environment, arguments, other apps) can't reach the
/// report. A last pass also scrubs the home folder, user name and host name in case one hid in an allowed field.
public enum CrashReportBuilder {
    /// The longest report sent; the server refuses more than 64 KB.
    static let maxBytes = 60_000
    static let crashedFrames = 64
    static let otherFrames = 16
    static let otherThreads = 24
    static let exceptionFrames = 40

    /// What the last pass scrubs. Production uses `.current`; tests pass their own.
    public struct Privacy: Sendable {
        public var home: String
        public var userNames: [String]
        public var hostNames: [String]

        public init(home: String, userNames: [String], hostNames: [String]) {
            self.home = home
            self.userNames = userNames
            self.hostNames = hostNames
        }

        public static var current: Privacy {
            var hosts = [ProcessInfo.processInfo.hostName]
            if let local = Host.current().localizedName { hosts.append(local) }
            return Privacy(home: NSHomeDirectory(), userNames: [NSUserName(), NSFullUserName()], hostNames: hosts)
        }
    }

    // MARK: macOS's report

    /// Builds from an `.ips` file's text (a JSON header line, then the JSON body). Nil if it isn't `app`'s or one of
    /// its helpers'.
    /// `fallbackVersion` is used when the report's own is missing (a helper's report leaves it empty); it goes through
    /// the same patterns.
    public static func fromSystemReport(_ ips: String, app: CrashApp, id: UUID = UUID(), privacy: Privacy = .current,
                                        fallbackVersion: (version: String, build: String)? = nil) -> CrashReport? {
        guard let parsed = SystemReport(ips), let process = parsed.process(of: app) else { return nil }
        let header = parsed.header, body = parsed.body

        let version = clean(header["app_version"] as? String, pattern: #"^[0-9A-Za-z.\-]{1,20}$"#)
            ?? clean(fallbackVersion?.version, pattern: #"^[0-9A-Za-z.\-]{1,20}$"#) ?? "unknown"
        let build = clean(header["build_version"] as? String, pattern: #"^[0-9A-Za-z.]{1,20}$"#)
            ?? clean(fallbackVersion?.build, pattern: #"^[0-9A-Za-z.]{1,20}$"#) ?? "?"
        let os = osVersion(header["os_version"] as? String)
        let model = self.model(body["modelCode"] as? String)
        let arch: String = switch body["cpuType"] as? String {
        case "ARM-64": "arm64"
        case "X86-64": "x86_64"
        default: "unknown"
        }
        let time = (body["captureTime"] as? String).flatMap(parseCaptureTime)

        let exception = body["exception"] as? [String: Any] ?? [:]
        let type = clean(exception["type"] as? String, pattern: #"^[A-Z_]{3,40}$"#)
        let signal = clean(exception["signal"] as? String, pattern: #"^SIG[A-Z]{2,8}$"#)
        let subtype = clean(exception["subtype"] as? String, pattern: #"^[A-Z_]{3,40}( at 0x[0-9a-f]{1,16})?$"#)
        let codes = clean(exception["codes"] as? String, pattern: #"^0x[0-9a-f]{1,16}(, 0x[0-9a-f]{1,16}){0,3}$"#)

        let images: [ImageRef] = (body["usedImages"] as? [[String: Any]] ?? []).map {
            ImageRef(path: $0["path"] as? String, app: app)
        }
        let threads = body["threads"] as? [[String: Any]] ?? []
        let faulting = body["faultingThread"] as? Int ?? 0

        func frames(_ list: [[String: Any]], limit: Int) -> [String] {
            list.prefix(limit).enumerated().map { index, frame in
                let image = (frame["imageIndex"] as? Int).flatMap { images.indices.contains($0) ? images[$0] : nil }
                return frameLine(index, image: image, offset: (frame["imageOffset"] as? Int).map(UInt64.init),
                                 symbol: frame["symbol"] as? String, symbolOffset: frame["symbolLocation"] as? Int)
            }
        }

        var lines = headerLines(app: app, process: process, id: id, version: version, build: build, os: os,
                                model: model, arch: arch, time: time)
        var crash = [type, signal.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        if crash.isEmpty { crash = "unknown" }
        if let subtype { crash += ", \(subtype)" }
        lines.append("Crash: \(crash)")
        if let codes { lines.append("Codes: \(codes)") }
        lines.append("From: macOS crash report")

        if let backtrace = body["lastExceptionBacktrace"] as? [[String: Any]], !backtrace.isEmpty {
            lines.append("")
            lines.append("Last exception backtrace:")
            lines += frames(backtrace, limit: exceptionFrames)
        }

        var crashedFrames: [String] = []
        var others: [[String]] = []
        for (index, thread) in threads.enumerated() {
            let isMain = thread["queue"] as? String == "com.apple.main-thread"
            let list = thread["frames"] as? [[String: Any]] ?? []
            if index == faulting {
                crashedFrames = ["Crashed thread \(index)\(isMain ? " (main)" : ""):"] + frames(list, limit: Self.crashedFrames)
            } else if others.count < otherThreads {
                others.append(["Thread \(index)\(isMain ? " (main)" : ""):"] + frames(list, limit: otherFrames))
            }
        }
        lines.append("")
        lines += crashedFrames

        let summarySymbol = threads.indices.contains(faulting)
            ? summaryPlace(threads[faulting]["frames"] as? [[String: Any]] ?? [], images: images, app: app) : nil
        let summary = summaryLine(what: whatHappened(type: type, signal: signal, exceptionName: nil), place: summarySymbol)
        return finish(id: id, version: "\(version) (\(build))", os: os, model: model, summary: summary,
                      lines: lines, others: others, privacy: privacy, process: process)
    }

    // MARK: Coral's own note

    /// Builds from the note CrashHandler.c wrote. `symbolicate` names an address in an image that is loaded in this
    /// process too (same path), by offset; production uses `CrashSymbols.name`.
    public static func fromNote(_ note: String, app: CrashApp, id: UUID = UUID(), privacy: Privacy = .current,
                         symbolicate: (_ imagePath: String, _ offset: UInt64) -> (String, Int)? = { _, _ in nil })
        -> CrashReport? {
        guard let parsed = CrashNote(note) else { return nil }
        let version = clean(parsed.value("version"), pattern: #"^[0-9A-Za-z.\-]{1,20}$"#) ?? "unknown"
        let build = clean(parsed.value("build"), pattern: #"^[0-9A-Za-z.]{1,20}$"#) ?? "?"
        let os = osVersion(parsed.value("os"))
        let model = self.model(parsed.value("model"))
        let arch = clean(parsed.value("arch"), pattern: #"^(arm64|x86_64)$"#) ?? "unknown"
        let time = parsed.value("time").flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) }
        let signalNumber = parsed.value("signal").flatMap(Int32.init) ?? 0
        let signal = signalName(signalNumber)
        let code = parsed.value("code").flatMap(Int.init)
        let address = clean(parsed.value("address"), pattern: #"^0x[0-9a-f]{1,16}$"#)
        let exceptionName = clean(parsed.value("exception"), pattern: #"^[A-Za-z][A-Za-z0-9_]{0,79}$"#)
        // Only a helper the app names; anything else is the app itself.
        let process = parsed.value("process").flatMap { app.helpers.contains($0) ? $0 : nil } ?? ""

        var lines = headerLines(app: app, process: process, id: id, version: version, build: build, os: os,
                                model: model, arch: arch, time: time)
        var crash = signal ?? "signal \(signalNumber)"
        if let code { crash += " (code \(code))" }
        if let address, ["SIGSEGV", "SIGBUS"].contains(signal) { crash += " at \(address)" }
        lines.append("Crash: \(crash)")
        if let exceptionName { lines.append("Exception: \(exceptionName)") }
        lines.append("From: \(app.name)'s own note (no macOS report was found)")
        lines.append("")
        lines.append("Crashed thread:")

        var place: String?
        for (index, pc) in parsed.frames.prefix(crashedFrames).enumerated() {
            guard let image = parsed.images.first(where: { pc >= $0.base && pc < $0.base &+ $0.size }) else {
                lines.append(frameLine(index, image: nil, offset: nil, symbol: nil, symbolOffset: nil))
                continue
            }
            let ref = ImageRef(path: image.path, app: app)
            let offset = pc - image.base
            let symbol = ref.kind == .other ? nil : symbolicate(image.path, offset)
            if place == nil, ref.kind == .own, let name = symbol?.0 { place = shortSymbol(name, modules: app.modules) }
            lines.append(frameLine(index, image: ref, offset: offset, symbol: symbol?.0, symbolOffset: symbol?.1))
        }
        let summary = summaryLine(what: whatHappened(type: nil, signal: signal, exceptionName: exceptionName), place: place)
        return finish(id: id, version: "\(version) (\(build))", os: os, model: model, summary: summary,
                      lines: lines, others: [], privacy: privacy, process: process)
    }

    // MARK: Parts

    private static func headerLines(app: CrashApp, process: String, id: UUID, version: String, build: String,
                                    os: String, model: String, arch: String, time: Date?) -> [String] {
        var lines = [
            app.reportTitle,
            "Report ID: \(id.uuidString.lowercased())",
            "\(app.name): \(version) (\(build))",
        ]
        if !process.isEmpty { lines.append("Part: \(process)") }
        return lines + [
            "macOS: \(os.replacingOccurrences(of: "macOS ", with: ""))",
            "Mac: \(model) (\(arch))",
            "Time: \(time.map(minuteUTC) ?? "unknown")",
        ]
    }

    private static func finish(id: UUID, version: String, os: String, model: String, summary: String,
                               lines: [String], others: [[String]], privacy: Privacy, process: String) -> CrashReport {
        var text = scrub(lines.joined(separator: "\n"), privacy)
        // Other threads go in while they fit.
        for thread in others {
            let section = "\n\n" + scrub(thread.joined(separator: "\n"), privacy)
            if text.utf8.count + section.utf8.count > maxBytes - 64 { break }
            text += section
        }
        if text.utf8.count > maxBytes {
            text = String(decoding: Data(text.utf8.prefix(maxBytes - 64)), as: UTF8.self)
        }
        return CrashReport(id: id, appVersion: version, osVersion: os, model: model,
                           summary: scrub(summary, privacy), text: text + "\n", process: process.isEmpty ? nil : process)
    }

    static func frameLine(_ index: Int, image: ImageRef?, offset: UInt64?, symbol: String?, symbolOffset: Int?) -> String {
        let number = String(index).padding(toLength: 3, withPad: " ", startingAt: 0)
        guard let image, image.kind != .other else { return "\(number) (other)" }
        var line = "\(number) \(image.name.padding(toLength: max(image.name.count, 22), withPad: " ", startingAt: 0))"
        if let offset { line += " +0x\(String(offset, radix: 16))" }
        if let symbol = cleanSymbol(symbol) {
            line += "  \(symbol)"
            if let symbolOffset, symbolOffset > 0 { line += " + \(symbolOffset)" }
        }
        return line
    }

    /// A symbol from Coral's own or Apple's code. Capped, one line, no control characters.
    static func cleanSymbol(_ symbol: String?) -> String? {
        guard var s = symbol?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        s = String(s.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }.map(Character.init))
        if s.count > 160 { s = String(s.prefix(160)) + "…" }
        return s
    }

    private static func summaryPlace(_ frames: [[String: Any]], images: [ImageRef], app: CrashApp) -> String? {
        for frame in frames {
            guard let index = frame["imageIndex"] as? Int, images.indices.contains(index),
                  images[index].kind == .own, let symbol = cleanSymbol(frame["symbol"] as? String) else { continue }
            return shortSymbol(symbol, modules: app.modules)
        }
        return nil
    }

    /// "closure #1 in IslandController.resize(to:)" → "IslandController.resize"
    static func shortSymbol(_ symbol: String, modules: [String]) -> String {
        var s = symbol
        // "closure #1 @Sendable () -> () in Coral.X.f() -> ()": the closure's own signature ends at " in ".
        while s.hasPrefix("closure #") || s.hasPrefix("implicit closure #"), let range = s.range(of: " in ") {
            s = String(s[range.upperBound...])
        }
        for prefix in ["@objc ", "thunk for ", "partial apply for ", "specialized "] where s.hasPrefix(prefix) {
            s.removeFirst(prefix.count)
        }
        if let paren = s.firstIndex(of: "(") { s = String(s[..<paren]) }
        for module in modules where s.hasPrefix(module + ".") {
            s.removeFirst(module.count + 1)
            break
        }
        if s.count > 60 { s = String(s.prefix(60)) + "…" }
        return s
    }

    static func whatHappened(type: String?, signal: String?, exceptionName: String?) -> String {
        if let exceptionName { return "An uncaught \(exceptionName)" }
        switch (type, signal) {
        case ("EXC_BAD_ACCESS", _), (nil, "SIGSEGV"), (nil, "SIGBUS"): return "A memory error"
        case ("EXC_BREAKPOINT", _), (_, "SIGTRAP"): return "A failed check"
        case ("EXC_BAD_INSTRUCTION", _), (_, "SIGILL"): return "An invalid instruction"
        case ("EXC_ARITHMETIC", _), (_, "SIGFPE"): return "A math error"
        case (_, "SIGABRT"): return "An abort"
        default: return "A crash"
        }
    }

    private static func summaryLine(what: String, place: String?) -> String {
        place.map { "\(what) in \($0)." } ?? "\(what)."
    }

    static func signalName(_ number: Int32) -> String? {
        switch number {
        case SIGSEGV: "SIGSEGV"
        case SIGBUS: "SIGBUS"
        case SIGILL: "SIGILL"
        case SIGFPE: "SIGFPE"
        case SIGTRAP: "SIGTRAP"
        case SIGABRT: "SIGABRT"
        case SIGSYS: "SIGSYS"
        default: nil
        }
    }

    static func osVersion(_ value: String?) -> String {
        // .ips: "macOS 26.5.2 (25F84)"; Coral's note: the same, written while launching.
        clean(value, pattern: #"^macOS [0-9]{2}(\.[0-9]{1,3}){0,2} \([0-9A-Za-z]{3,12}\)$"#) ?? "macOS unknown"
    }

    static func model(_ value: String?) -> String {
        clean(value, pattern: #"^[A-Za-z]{2,20}[0-9]{1,3},[0-9]{1,3}$"#) ?? "Mac"
    }

    private static func clean(_ value: String?, pattern: String) -> String? {
        guard let value, value.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return value
    }

    static func minuteUTC(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm 'UTC'"
        return formatter.string(from: date)
    }

    /// "2026-10-10 20:11:19.2562 +0300"
    static func parseCaptureTime(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss.SSSS Z", "yyyy-MM-dd HH:mm:ss.SS Z", "yyyy-MM-dd HH:mm:ss Z"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    /// The last pass: the home folder becomes `~`, any other `/Users/<name>` too, and the user and host names are
    /// replaced. The report is built from allowed fields only; this catches one that carried something anyway.
    static func scrub(_ text: String, _ privacy: Privacy) -> String {
        var s = text
        if privacy.home.count > 1 { s = s.replacingOccurrences(of: privacy.home, with: "~") }
        s = s.replacingOccurrences(of: #"/Users/[^/\s]+"#, with: "~", options: .regularExpression)
        for name in privacy.hostNames where name.count >= 6 && name != "localhost" {
            s = s.replacingOccurrences(of: name, with: "<host>", options: .caseInsensitive)
            // "Lior's Mac mini" is also "Liors-Mac-mini" in host names.
            let dashed = name.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: " ", with: "-")
            if dashed != name { s = s.replacingOccurrences(of: dashed, with: "<host>", options: .caseInsensitive) }
        }
        for name in privacy.userNames where name.count >= 4 {
            s = s.replacingOccurrences(of: name, with: "<user>", options: .caseInsensitive)
        }
        return s
    }
}

// MARK: - Images

/// An image a frame is in, reduced to what may be sent: its file name, and only for the app's own and Apple's.
struct ImageRef: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case own, apple, other }
    let kind: Kind
    /// The file name, e.g. "Coral", "Sparkle", "AppKit". Empty for other images.
    let name: String

    init(path: String?, app: CrashApp) {
        guard let path, path.hasPrefix("/") else {
            kind = .other
            name = ""
            return
        }
        if app.owns(imagePath: path) {
            kind = .own
        } else if ["/System/", "/usr/lib/", "/usr/libexec/"].contains(where: { path.hasPrefix($0) })
                    || path.hasPrefix("/Library/Apple/System/") {
            kind = .apple
        } else {
            kind = .other
        }
        name = kind == .other ? "" : (path as NSString).lastPathComponent
    }
}

// MARK: - Parsing

/// An `.ips` file: one JSON header line, then the JSON body.
struct SystemReport {
    let header: [String: Any]
    let body: [String: Any]

    init?(_ text: String) {
        guard let newline = text.firstIndex(of: "\n"),
              let header = try? JSONSerialization.jsonObject(with: Data(text[..<newline].utf8)) as? [String: Any],
              let body = try? JSONSerialization.jsonObject(with: Data(text[text.index(after: newline)...].utf8))
                as? [String: Any]
        else { return nil }
        self.header = header
        self.body = body
    }

    var pid: Int? { body["pid"] as? Int }
    var captureTime: Date? { (body["captureTime"] as? String).flatMap(CrashReportBuilder.parseCaptureTime) }

    /// "" for the app itself, a helper's name, or nil: another app, or a test run hosted in the app (Xcode injects
    /// its test bundle).
    func process(of app: CrashApp) -> String? {
        guard let process = app.process(procPath: body["procPath"] as? String,
                                        bundleID: header["bundleID"] as? String) else { return nil }
        let images = body["usedImages"] as? [[String: Any]] ?? []
        return images.contains { ($0["name"] as? String)?.hasPrefix("libXCTest") == true } ? nil : process
    }
}

/// The note CrashHandler.c writes: `key value` lines, `frame 0x…` lines, `image 0xbase 0xsize /path` lines.
public struct CrashNote: Equatable, Sendable {
    struct Image: Equatable, Sendable {
        let base: UInt64
        let size: UInt64
        let path: String
    }

    private(set) var values: [String: String] = [:]
    private(set) var frames: [UInt64] = []
    private(set) var images: [Image] = []

    public init?(_ text: String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.first == "coral-crash 1" else { return nil }
        for line in lines.dropFirst() {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "frame":
                if let pc = Self.hex(parts[1]) { frames.append(pc) }
            case "image":
                let fields = parts[1].split(separator: " ", maxSplits: 2).map(String.init)
                if fields.count == 3, let base = Self.hex(fields[0]), let size = Self.hex(fields[1]) {
                    images.append(Image(base: base, size: size, path: fields[2]))
                }
            default:
                if values[parts[0]] == nil { values[parts[0]] = parts[1] }
            }
        }
    }

    func value(_ key: String) -> String? { values[key] }
    var pid: Int? { value("pid").flatMap(Int.init) }
    var time: Date? { value("time").flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) } }

    private static func hex(_ s: String) -> UInt64? {
        guard s.hasPrefix("0x") else { return nil }
        return UInt64(s.dropFirst(2), radix: 16)
    }
}
#endif
