import AppKit
import CryptoKit
import Observation
import WebKit

/// What the preview may load, and how it sizes a page (T5.21, Figma LP1 and S1). Pure, so tests read it.
enum PreviewPolicy {
    /// The width a site is laid out at when the pane fits it (S1): desktop, so a busy page keeps its real layout.
    static let desktopWidth: CGFloat = 1280
    static let tabletWidth: CGFloat = 820
    static let phoneWidth: CGFloat = 390
    /// Below this a page is too small to read; the zoom stops here and the pane scrolls sideways.
    static let smallestZoom: CGFloat = 0.3

    /// Only web pages: never `file:`, `javascript:`, `data:` or an app's own scheme in the pane.
    static func allowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return !(url.host() ?? "").isEmpty
    }

    /// "Claude" for "Claude 1": the preview's buttons and lines name the agent, not its tab number.
    static func agentWord(_ name: String) -> String {
        guard let space = name.lastIndex(of: " "), !name[name.index(after: space)...].isEmpty,
              name[name.index(after: space)...].allSatisfy(\.isNumber) else { return name }
        return String(name[..<space])
    }

    /// This Mac or the local network: what a dev server answers on.
    static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host == "0.0.0.0" { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (192, 168): return true
        case (172, let b): return (16...31).contains(b)
        case (169, 254): return true
        default: return false
        }
    }

    /// What the person typed in the address field, as a page: "3000" and ":3000" are localhost, "localhost:5173/x"
    /// gets http, "example.com" gets https. Nil for anything that isn't a web page.
    static func url(from typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        let port = text.hasPrefix(":") ? String(text.dropFirst()) : text
        if let number = Int(port) {
            return (1...65_535).contains(number) ? URL(string: "http://localhost:\(number)") : nil
        }
        if let url = URL(string: text), url.scheme != nil {
            // "localhost:3000" reads as scheme "localhost"; only a real scheme passes.
            if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" { return allowed(url) ? url : nil }
            if !text.contains("://"), text.range(of: #"^[A-Za-z0-9.-]+:\d+"#, options: .regularExpression) != nil {
                return Self.url(from: "http://" + text)
            }
            return nil
        }
        guard let guess = URL(string: "http://" + text), allowed(guess) else { return nil }
        if isLocal(guess) { return guess }
        return URL(string: "https://" + text).flatMap { allowed($0) ? $0 : nil }
    }

    /// The page zoom that lays a page out at `design` points across a pane `width` wide: at most 1 (a wide pane
    /// shows the page at its own size), never under `smallestZoom`.
    static func zoom(width: CGFloat, design: CGFloat) -> CGFloat {
        guard width > 0, design > 0 else { return 1 }
        return min(1, max(smallestZoom, width / design))
    }

    /// Each project's own cookies and storage (S1): the same project always gets the same store, and no project ever
    /// shares one with the person's browser or another project.
    static func storeID(project: String?) -> UUID {
        let digest = SHA256.hash(data: Data("coral.preview.\(project ?? "loose")".utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // a name-based UUID's version and variant bits
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// "localhost:3000/checkout" for the address field: no scheme, no trailing slash on the root.
    static func shown(_ url: URL) -> String {
        var text = url.absoluteString
        for prefix in ["http://", "https://"] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        if text.hasSuffix("/"), text.filter({ $0 == "/" }).count == 1 { text.removeLast() }
        return text
    }
}

/// A tab's preview on the right (T5.21): one page in a web view kept for as long as the pane is open, so switching
/// tabs or faces never reloads it.
@MainActor
@Observable
final class PreviewModel {
    enum Zoom: String, CaseIterable, Sendable {
        case fit, actual, tablet, iPhone16Pro, iPhoneSE, pixel9, galaxyS24

        /// The phones (LP11), for the menu's Phones section.
        static let phones: [Zoom] = [.iPhone16Pro, .iPhoneSE, .pixel9, .galaxyS24]

        var title: String {
            switch self {
            case .fit: "Fit"
            case .actual: "100%"
            case .tablet: "Tablet"
            default: device?.name ?? ""
            }
        }

        /// The width the page is laid out at; nil: the pane's own width (100%), or a phone's own.
        var design: CGFloat? {
            switch self {
            case .fit: PreviewPolicy.desktopWidth
            case .actual: nil
            case .tablet: PreviewPolicy.tabletWidth
            default: device?.screen.width
            }
        }

        var device: PreviewDevice? {
            switch self {
            case .iPhone16Pro: .iPhone16Pro
            case .iPhoneSE: .iPhoneSE
            case .pixel9: .pixel9
            case .galaxyS24: .galaxyS24
            default: nil
            }
        }
    }

    let projectID: String?
    private(set) var url: URL
    var zoom: Zoom = .fit {
        didSet { if zoom.device?.userAgent != oldValue.device?.userAgent { applyUserAgent(reload: true) } }
    }
    /// A phone on its side (LP11).
    var rotated = false
    /// The phone's body around the page; off: the bare screen at the same size.
    var showPhone = true
    private(set) var loading = false
    private(set) var progress: Double = 0
    private(set) var title = ""
    /// The last load failed (nothing listens on the port yet, a bad address): what to say.
    private(set) var problem: String?
    private(set) var canGoBack = false
    /// Bumped each time the page loads, so the view can say "reloaded".
    private(set) var loads = 0

    // MARK: Mark (phase 2, Figma LP2 to LP4)

    /// Mark is on: the page outlines what is under the pointer and the next click or drag picks.
    private(set) var marking = false
    /// Every mark on this page: drafts being described, then sent ones with their pins.
    private(set) var marks: [PreviewMark] = []
    /// The draft whose ask shows.
    var asking: UUID?
    var drafts: [PreviewMark] { marks.filter { $0.state == .draft } }
    /// Draw on a mark (phase 5, Figma LP5): the tool in hand; nil while the page takes the pointer.
    var drawTool: ScreenshotTool?

    // MARK: Network and Console (phase 3, Figma S3)

    /// What the page asked for and wrote to its console, from the page itself.
    let log = PreviewLog()
    /// The drawer under the page (`{ }`, ⌥⌘I).
    private(set) var drawerOpen = false
    var drawerTab: DrawerTab = .network
    /// The row opened into its details.
    var drawerRow: Int?

    enum DrawerTab: String, Sendable { case network, console }

    // MARK: An agent uses the preview (Figma LP12, LP13)

    /// What the tab's agent does in the page now, for the Stop pill (its last action's words).
    private(set) var agentDoing: (agent: String, words: String)?
    /// The agent has the page: from its first action to the end of its turn (or 90 s of quiet). The glow and the pill.
    private(set) var agentActive: String?
    /// Stop or Take over: the agent's actions are refused until its turn ends. The words it gets.
    private(set) var agentBlocked: String?
    /// The once-per-project question (LP13), while it is up.
    var agentAsk: AgentAsk?
    @ObservationIgnored private var agentDoingAt = Date.distantPast

    struct AgentAsk: Identifiable, Equatable {
        let id = UUID()
        let agent: String
        let project: String
        let answer: @MainActor (Bool) -> Void

        static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    }

    /// The pill says what the agent does; the page is the agent's until its turn ends, or 90 s after its last action.
    func agentActs(_ agent: String, _ words: String) {
        agentDoing = (agent, words)
        if agentActive == nil { AccessibilityNotification.Announcement("\(agent) is using the preview").post() }
        agentActive = agent
        let at = Date.now
        agentDoingAt = at
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard let self, self.agentDoingAt == at else { return }
            self.agentRested()
        }
    }

    /// The agent let go of the page: the glow, the pill and its cursor go.
    private func agentRested() {
        agentDoing = nil
        agentActive = nil
        call("window.__coralAgent && window.__coralAgent.rest()")
    }

    /// Stop on the pill (or esc): the agent's actions are refused until its turn ends.
    func blockAgent(stop: Bool = true) {
        guard let agent = agentActive else { return }
        agentBlocked = stop ? "The person stopped you using the preview. Ask them before using it again."
            : "The person took over the preview. Ask them before using it again."
        agentRested()
        if !stop, let view = host?.webView { view.window?.makeFirstResponder(view) }
        AccessibilityNotification.Announcement(stop ? "Stopped \(agent)" : "You have the preview").post()
    }

    /// One call to the agent script, its arguments in the function's own order: its answer as lines (nil when the
    /// page didn't answer).
    func agentCall(_ function: String, _ arguments: [(name: String, value: Any)]) async -> [String]? {
        guard let view = host?.webView, problem == nil else { return nil }
        let script = Self.agentScript(function, names: arguments.map(\.name))
        let values = Dictionary(arguments.map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a })
        let value: Any?
        do {
            value = try await view.callAsyncJavaScript(script, arguments: values, contentWorld: PreviewMarkScript.world)
            agentError = nil
        } catch {
            // The script's own error, for the agent: never a bare "didn't answer".
            let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
            agentError = "The page's script failed: " + PreviewMark.clip(message, 200)
            return nil
        }
        guard let value else { return nil }
        if let line = value as? String { return [PreviewMark.clip(line, 400)] }
        if let lines = value as? [Any] { return lines.compactMap { $0 as? String }.map { PreviewMark.clip($0, 400) } }
        return nil
    }

    /// The call's text: the names in the order given, which is the order the script's function takes them (never
    /// sorted: `click(ref, text, …)` got its id as text that way).
    static func agentScript(_ function: String, names: [String]) -> String {
        "return window.__coralAgent ? window.__coralAgent.\(function)(\(names.joined(separator: ", "))) : null"
    }

    /// Waits until the page is done loading, at most `seconds`.
    func settle(_ seconds: Double = 8) async {
        let until = Date.now.addingTimeInterval(seconds)
        try? await Task.sleep(for: .milliseconds(300))
        while loading, Date.now < until { try? await Task.sleep(for: .milliseconds(150)) }
    }

    /// Why the last agent call failed inside the page, when it threw.
    @ObservationIgnored private(set) var agentError: String?

    /// What the pane shows, as PNG, for preview_screenshot.
    func picture() async -> Data? {
        guard let view = host?.webView, problem == nil else { return nil }
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        guard let image = try? await view.takeSnapshot(configuration: config), let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    // MARK: Record and Instant replay (phase 5, Figma LP6)

    /// The page's pictures: the last 30 s while the pane shows, and everything since Record.
    let replay = PreviewReplay()
    /// The clip whose ask shows, after Stop or "Send the last 30 s".
    var clip: PreviewClip?
    /// A clip is being written.
    private(set) var clipping = false
    /// Why the last clip couldn't be made.
    private(set) var clipProblem: String?
    /// The pages shown, with when: a clip says how many pages it covers.
    @ObservationIgnored private var visits: [Date] = []
    /// The pane closed: a clip still being written is thrown away when it is done.
    @ObservationIgnored private var closed = false
    /// The page's scroll now, read when a draw tool is picked (the page can't scroll while a tool is in hand).
    var drawScroll: CGPoint?

    /// Reads where the page is scrolled, so shapes are drawn and kept where they are on the page now.
    func refreshDrawScroll() async {
        guard let view = host?.webView else { return }
        let scroll = try? await view.callAsyncJavaScript("return [window.scrollX, window.scrollY]",
                                                         contentWorld: PreviewMarkScript.world) as? [Double]
        drawScroll = Self.scrollPoint(scroll)
    }

    /// Numbers from a page are checked as any page value is: two, finite and in reach.
    static func scrollPoint(_ values: [Double]?) -> CGPoint? {
        guard let values, values.count == 2, values.allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }) else { return nil }
        return CGPoint(x: values[0], y: values[1])
    }

    /// The pane went from the screen: a recording stops there and becomes its clip, as Stop would.
    func paneHidden() {
        replay.pause()
        if !replay.running, recording { toggleRecording() }
    }

    var recording: Bool { replay.recordingSince != nil }

    /// Record, or Stop: Stop makes the clip and opens its ask.
    func toggleRecording() {
        if recording {
            let now = Date.now
            guard let since = replay.recordingSince else { return }
            let frames = replay.stopRecording(at: now)
            // The memory cap may have let the first pictures go: the clip starts at the first one kept.
            makeClip(frames, from: max(since, frames.first?.at ?? since), to: now, replay: false)
        } else {
            guard problem == nil, !clipping, clip == nil else { return }
            asking = nil
            replay.reachedLongest = { [weak self] in self?.toggleRecording() }
            replay.startRecording()
        }
    }

    /// Instant replay: the last 30 s as a clip, for a bug that wasn't planned.
    func clipLast() {
        guard !recording, !clipping, clip == nil else { return }
        let now = Date.now
        let frames = replay.last(at: now)
        guard replay.keepsReplay else {
            clipProblem = "Instant replay is off in Settings › General › Preview."
            return
        }
        guard let first = frames.first else {
            clipProblem = "Nothing to replay yet. The preview keeps the last 30 s while it shows."
            return
        }
        asking = nil
        makeClip(frames, from: first.at, to: now, replay: true)
    }

    private func makeClip(_ frames: [PreviewFrame], from: Date, to: Date, replay: Bool) {
        guard !frames.isEmpty else {
            clipProblem = "Nothing was recorded: the preview wasn't on screen."
            return
        }
        clipping = true
        clipProblem = nil
        let pages = 1 + visits.filter { $0 > from && $0 <= to }.count
        Task { @MainActor [weak self] in
            do {
                let file = try PreviewClipWriter.newFile()
                try await Task.detached(priority: .userInitiated) { try await PreviewClipWriter.write(frames, until: to, to: file) }.value
                guard let self, !self.closed else {
                    try? FileManager.default.removeItem(at: file)
                    return
                }
                self.clip = PreviewClip(file: file, from: from, to: to, keyFrames: PreviewClip.keyFrames(frames), pages: pages, replay: replay)
            } catch {
                self?.clipProblem = "Couldn't make the clip."
            }
            self?.clipping = false
        }
    }

    /// The clip's ask closed without sending: its file goes.
    func discardClip() {
        if let clip { try? FileManager.default.removeItem(at: clip.file) }
        clip = nil
    }

    /// The clip went to the agent: its file stays for the agent to open.
    func clipSent() { clip = nil }

    func setClipNote(_ note: String) { clip?.note = String(note.prefix(4_000)) }

    /// What the page logged while the clip ran: its console errors and failed requests.
    func logged(during clip: PreviewClip) -> (requests: [PreviewRequest], lines: [PreviewConsoleLine]) {
        let range = clip.from.addingTimeInterval(-1)...clip.to.addingTimeInterval(1)
        return (log.recentFailed.filter { range.contains($0.at) },
                log.recentErrors.filter { range.contains($0.at) })
    }

    func clearClipProblem() { clipProblem = nil }

    func toggleDrawer() {
        drawerOpen.toggle()
        guard drawerOpen else { return }
        // Something new failed or errored: the drawer opens on it, a failed request first. Else on the last tab.
        if log.unseen {
            if log.failedCount > 0 { drawerTab = .network } else if log.errorCount > 0 { drawerTab = .console }
        }
        log.seen()
    }

    @ObservationIgnored private var host: PreviewWebHost?
    @ObservationIgnored private var watchers: [NSKeyValueObservation] = []

    init(url: URL, projectID: String?) {
        self.url = url
        self.projectID = projectID
    }

    /// The page's web view, made once.
    var webView: WKWebView {
        if let view = host?.webView { return view }
        let host = PreviewWebHost(model: self)
        self.host = host
        watch(host.webView)
        if let agent = zoom.device?.userAgent { host.webView.customUserAgent = agent }
        host.webView.load(URLRequest(url: url))
        return host.webView
    }

    func load(_ next: URL) {
        guard PreviewPolicy.allowed(next) else {
            problem = "Only web pages open here."
            return
        }
        url = next
        problem = nil
        host?.webView.load(URLRequest(url: next))
    }

    /// Reload, or after a failed load try the address that failed again (WebKit's own URL is back on the last page
    /// that loaded by then).
    func reload() {
        let failed = problem != nil
        problem = nil
        guard let view = host?.webView else { return }
        if failed || view.url == nil || view.url != url { view.load(URLRequest(url: url)) } else { view.reload() }
    }

    func goBack() { host?.webView.goBack() }

    /// A phone's browser says it is one (LP11), so a site serves its phone version; a new one loads the page again.
    private func applyUserAgent(reload: Bool) {
        guard let view = host?.webView else { return }
        let agent = zoom.device?.userAgent
        guard view.customUserAgent != agent ?? "" else { return }
        view.customUserAgent = agent
        if reload, problem == nil { view.reload() }
    }

    func toggleMarking() { marking ? stopMarking() : startMarking() }

    #if DEBUG
    /// `-SamplePreviewMark SELECTOR`: picks that element as a click would, for renders.
    func samplePick(_ selector: String) {
        guard let view = host?.webView else { return }
        Task { _ = try? await view.callAsyncJavaScript("window.__coralMark && window.__coralMark.pickFor(sel)",
                                                       arguments: ["sel": selector], contentWorld: PreviewMarkScript.world) }
    }
    #endif

    /// Mark on: the page takes the keyboard, so Esc and the arrow keys reach the script.
    func startMarking() {
        guard let view = host?.webView, problem == nil else { return }
        marking = true
        view.window?.makeFirstResponder(view)
        call("window.__coralMark && window.__coralMark.start()")
    }

    func stopMarking() {
        marking = false
        if asking == nil { asking = drafts.last?.id }
        call("window.__coralMark && window.__coralMark.stop()")
    }

    func setNote(_ note: String, of id: UUID) {
        guard let index = marks.firstIndex(where: { $0.id == id }) else { return }
        marks[index].note = String(note.prefix(4_000))
    }

    #if DEBUG
    func setMarksForTesting(_ marks: [PreviewMark]) { self.marks = marks }
    #endif

    /// A shape drawn on a draft, in the page's pixels.
    func addDrawing(_ shape: ScreenshotShape, to id: UUID) {
        guard let index = marks.firstIndex(where: { $0.id == id && $0.state == .draft }),
              marks[index].drawings.count < PreviewMark.maxDrawings else { return }
        marks[index].drawings.append(shape)
    }

    /// A shape dragged to a new place (same index, so Undo still takes the last one drawn).
    func moveDrawing(_ index: Int, of id: UUID, to kind: ScreenshotShape.Kind) {
        guard let mark = marks.firstIndex(where: { $0.id == id && $0.state == .draft }),
              marks[mark].drawings.indices.contains(index) else { return }
        marks[mark].drawings[index].kind = kind
    }

    /// Undo on the draw bar: the draft's last shape goes.
    @discardableResult
    func undoDrawing(of id: UUID) -> Bool {
        guard let index = marks.firstIndex(where: { $0.id == id }), !marks[index].drawings.isEmpty else { return false }
        marks[index].drawings.removeLast()
        return true
    }

    /// The drafts as they go: each one drawn on gets a new picture taken now, big enough for its drawing, with the
    /// drawing burned in. Where the page is scrolled now places them; a mark scrolled out of view keeps its first
    /// picture.
    func withDrawings(_ drafts: [PreviewMark]) async -> [PreviewMark] {
        guard let view = host?.webView, drafts.contains(where: { !$0.drawings.isEmpty }) else { return drafts }
        let scroll = try? await view.callAsyncJavaScript("return [window.scrollX, window.scrollY]",
                                                         contentWorld: PreviewMarkScript.world) as? [Double]
        var out = drafts
        for index in out.indices where !out[index].drawings.isEmpty {
            let mark = out[index]
            let offset = Self.scrollPoint(scroll) ?? CGPoint(x: mark.page.minX - mark.rect.minX, y: mark.page.minY - mark.rect.minY)
            let toViewport = CGAffineTransform(translationX: -offset.x, y: -offset.y)
            let shapes = mark.drawings.map { $0.kind.applying(toViewport) }
            let area = shapes.reduce(mark.page.applying(toViewport)) { $0.union($1.bounds) }
            if let picture = await snapshot(area, in: view, drawings: shapes) {
                out[index].image = picture
                out[index].drawnIn = true
            }
        }
        return out
    }

    /// Edit text on the page (LP14): the picked element's words become editable in place.
    func editText() {
        guard let view = host?.webView else { return }
        view.window?.makeFirstResponder(view)
        call("window.__coralMark && window.__coralMark.edit()")
    }

    /// Undo on the ask: the edit goes and the page shows its own words again.
    func undoTextEdit(of id: UUID) {
        guard let index = marks.firstIndex(where: { $0.id == id }) else { return }
        if let edit = marks[index].editID { unedit(edit) }
        marks[index].textChange = nil
        marks[index].editID = nil
    }

    /// The script's edit messages. The edit belongs to the draft whose ask is open (the pick just made).
    private func edited(_ kind: String, _ message: [String: Any], in view: WKWebView) {
        let id = message["id"] as? Int
        let target = marks.firstIndex { $0.id == asking && $0.state == .draft }
        switch kind {
        case "editStart":
            // The overlay has the keys, not the ask's field.
            view.window?.makeFirstResponder(view)
            guard let id else { return }
            if let target {
                if let old = marks[target].editID, old != id { unedit(old) }
                marks[target].editID = id
            } else {
                // A quick double-click: the pick's mark isn't made yet. It takes this edit when it is.
                pendingEdit = id
            }
        case "textEdit":
            guard let target, marks[target].editID == id, let change = PreviewMark.textChange(old: message["old"], new: message["new"]) else {
                if let id { unedit(id) }
                return
            }
            marks[target].textChange = change
        case "editCancel":
            if let target, marks[target].editID == id {
                marks[target].textChange = nil
                marks[target].editID = nil
            }
        default:
            editProblem = "That has no text to edit."
        }
    }

    private func unedit(_ id: Int) {
        guard let view = host?.webView else { return }
        Task { _ = try? await view.callAsyncJavaScript("window.__coralMark && window.__coralMark.unedit(id)",
                                                       arguments: ["id": id], contentWorld: PreviewMarkScript.world) }
    }

    /// Edit text found nothing to edit: said in the ask.
    var editProblem: String?
    /// An edit started before its pick's mark was made.
    @ObservationIgnored private var pendingEdit: Int?

    /// × on the ask: the draft goes, and its pin with it.
    func discard(_ id: UUID) {
        if let edit = marks.first(where: { $0.id == id && $0.state == .draft })?.editID { unedit(edit) }
        marks.removeAll { $0.id == id && $0.state == .draft }
        if asking == id { asking = drafts.last?.id }
        drawPins()
    }

    /// The drafts went to the agent: their pins say it is on them.
    func sent(_ ids: [UUID]) {
        for index in marks.indices where ids.contains(marks[index].id) { marks[index].state = .working }
        asking = nil
        drawPins()
    }

    /// The agent's turn ended: what it was on is done.
    func turnEnded() {
        agentBlocked = nil
        if agentActive != nil { agentRested() }
        // Done pins say so for a moment, then fade (their marks stay, for numbering).
        let finished = marks.filter { $0.state == .working }.map(\.id)
        if !finished.isEmpty {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard let self else { return }
                self.fadedPins.formUnion(finished)
                self.drawPins()
            }
        }
        for index in marks.indices where marks[index].state == .working { marks[index].state = .done }
        drawPins()
    }

    /// A batch from the page's log script. A row left open that the caps let go closes, so the list follows again.
    fileprivate func logged(_ body: Any) {
        guard let batch = body as? [Any] else { return }
        log.add(batch.compactMap { $0 as? String }, drawerOpen: drawerOpen)
        if let row = drawerRow, !log.holds(row) { drawerRow = nil }
    }

    /// A pick from the page's script: the mark with its picture, its source line when the dev build has one, and
    /// its ask open. A cancel (Esc in the page) leaves Mark.
    fileprivate func received(_ body: Any) async {
        guard let view = host?.webView else { return }
        if (body as? [String: Any])?["kind"] as? String == "cancel" {
            marking = false
            // Esc after Mark more: back to the last draft, so nothing described is lost.
            if asking == nil { asking = drafts.last?.id }
            return
        }
        // Edit text (LP14): the page took the keyboard for the overlay; its words came back; or nothing to edit.
        if let message = body as? [String: Any], let kind = message["kind"] as? String,
           ["editStart", "textEdit", "editCancel", "editNone"].contains(kind) {
            edited(kind, message, in: view)
            return
        }
        // A draft's pin clicked: its ask opens again.
        if (body as? [String: Any])?["kind"] as? String == "pin" {
            marking = false
            if let number = (body as? [String: Any])?["n"] as? Int,
               let mark = marks.first(where: { $0.number == number && $0.state == .draft }) {
                asking = mark.id
            }
            return
        }
        marking = false
        let picked = (body as? [String: Any])?["kind"] as? String == "element"
        guard var mark = PreviewMark.parse(body, number: (marks.map(\.number).max() ?? 0) + 1) else {
            if picked { call("window.__coralMark && window.__coralMark.unflag()") }
            return
        }
        if mark.kind == .element {
            if mark.source == nil,
               let found = try? await view.callAsyncJavaScript(PreviewMarkScript.reactSource, contentWorld: .page) as? String {
                mark.source = PreviewMark.clip(found, 200)
            }
            call("window.__coralMark && window.__coralMark.unflag()")
        }
        mark.image = await snapshot(mark.rect, in: view)
        if mark.kind == .element, let pending = pendingEdit {
            mark.editID = pending
            pendingEdit = nil
        }
        marks.append(mark)
        asking = mark.id
        drawPins()
    }

    /// The mark and a 16 pt margin, as the page shows it now, without Coral's outline or pins; `drawings` (in the
    /// page's viewport pixels) drawn in at the size they show in the pane.
    private func snapshot(_ rect: CGRect, in view: WKWebView, drawings: [ScreenshotShape.Kind] = []) async -> Data? {
        let zoom = view.pageZoom
        let shown = CGRect(x: rect.minX * zoom, y: rect.minY * zoom, width: rect.width * zoom, height: rect.height * zoom)
            .insetBy(dx: -16, dy: -16).intersection(view.bounds)
        guard !shown.isEmpty else { return nil }
        _ = try? await view.callAsyncJavaScript("window.__coralMark && window.__coralMark.hide(true)", contentWorld: PreviewMarkScript.world)
        defer { call("window.__coralMark && window.__coralMark.hide(false)") }
        let config = WKSnapshotConfiguration()
        config.rect = shown
        config.afterScreenUpdates = true
        guard let image = try? await view.takeSnapshot(configuration: config),
              let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        guard !drawings.isEmpty, let base = bitmap.cgImage else { return bitmap.representation(using: .png, properties: [:]) }
        // Picture pixels per point of the pane, then the page's pixels to the picture's.
        let px = CGFloat(base.width) / shown.width
        let toPicture = CGAffineTransform(a: zoom * px, b: 0, c: 0, d: zoom * px, tx: -shown.minX * px, ty: -shown.minY * px)
        let shapes = drawings.map { ScreenshotShape(kind: $0.applying(toPicture)) }
        guard let drawn = ScreenshotRender.render(base, blurred: nil, shapes: shapes, scale: px) else { return nil }
        return ScreenshotRender.png(drawn)
    }

    /// Done pins that faded.
    @ObservationIgnored private var fadedPins: Set<UUID> = []

    /// The pins, drawn by the page's script where each mark is on the page. An element's pin follows the element
    /// (its selector) and goes when the element is gone, once the mark was sent.
    private func drawPins() {
        guard let view = host?.webView else { return }
        let list: [[String: Any]] = marks.filter { !fadedPins.contains($0.id) }.map {
            ["n": $0.number, "x": $0.page.minX, "y": $0.page.minY, "w": $0.page.width, "h": $0.page.height, "state": $0.state.rawValue,
             "sel": $0.kind == .element ? $0.selector : ""]
        }
        Task { _ = try? await view.callAsyncJavaScript("window.__coralMark && window.__coralMark.pins(list)",
                                                       arguments: ["list": list], contentWorld: PreviewMarkScript.world) }
    }

    private func call(_ script: String) {
        guard let view = host?.webView else { return }
        Task { _ = try? await view.callAsyncJavaScript(script, contentWorld: PreviewMarkScript.world) }
    }

    func openInBrowser() {
        NSWorkspace.shared.open(host?.webView.url ?? url)
    }

    /// The pane closed: the page stops and its process goes, and so do its pictures.
    func close() {
        closed = true
        if recording { _ = replay.stopRecording() }
        replay.stop()
        replay.drop()
        discardClip()
        watchers = []
        host?.webView.stopLoading()
        host?.webView.navigationDelegate = nil
        host?.webView.uiDelegate = nil
        host?.webView.configuration.userContentController.removeAllScriptMessageHandlers()
        host = nil
    }

    private func watch(_ view: WKWebView) {
        watchers = [
            view.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.loading = view.isLoading }
            },
            view.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.progress = view.estimatedProgress }
            },
            view.observe(\.title, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.title = view.title ?? "" }
            },
            view.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoBack = view.canGoBack }
            },
        ]
    }

    /// A page committed (a link, a redirect, back): the address field follows it. A failed load never commits, so
    /// `url` stays the address that failed.
    fileprivate func committed(_ next: URL?) {
        guard let next, PreviewPolicy.allowed(next) else { return }
        visits.append(.now)
        if visits.count > 200 { visits.removeFirst(visits.count - 200) }
        // A page loaded: its log starts over, as a browser's does.
        log.clear()
        drawerRow = nil
        // Another page: its marks were the last page's. A reload, or a jump on the same page, keeps them.
        if Self.page(next) != Self.page(url) {
            marks.removeAll()
            asking = nil
        }
        url = next
    }

    /// A URL without its #fragment: the page it names.
    private static func page(_ url: URL) -> String {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        return parts?.string ?? url.absoluteString
    }

    fileprivate func finished() {
        problem = nil
        loads += 1
        // A new page: Mark starts over off, and the pins come back where their marks are.
        marking = false
        drawPins()
    }

    /// The page's process ended. It loads again at most twice in 30 s; a page that keeps crashing it stops on.
    @ObservationIgnored private var crashes: [Date] = []

    fileprivate func crashed() -> Bool {
        let now = Date()
        crashes = crashes.filter { now.timeIntervalSince($0) < 30 } + [now]
        guard crashes.count <= 2 else {
            problem = "The page keeps crashing."
            return false
        }
        return true
    }

    fileprivate func failed(_ error: Error) {
        let code = (error as NSError).code
        // A newer load replaced this one: not a failure.
        if code == NSURLErrorCancelled { return }
        switch code {
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut:
            problem = "Nothing answers at \(PreviewPolicy.shown(url)) yet."
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            problem = "Can't find \(url.host() ?? "that address")."
        case NSURLErrorServerCertificateUntrusted, NSURLErrorSecureConnectionFailed:
            problem = "The page's certificate isn't trusted."
        default:
            problem = "The page didn't load."
        }
    }
}

/// The web view and its delegates. Its own cookies per project (`PreviewPolicy.storeID`), web pages only, a new
/// window opens in the browser, no downloads, and no camera or microphone.
@MainActor
private final class PreviewWebHost: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let webView: WKWebView
    weak var model: PreviewModel?

    init(model: PreviewModel) {
        self.model = model
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: PreviewPolicy.storeID(project: model.projectID))
        config.preferences.isElementFullscreenEnabled = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        // Mark's script, in Coral's own world: the page can't call its handler or see its functions.
        let script = WKUserScript(source: PreviewMarkScript.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true,
                                  in: PreviewMarkScript.world)
        config.userContentController.addUserScript(script)
        // The agent's hands (LP12), in Coral's world too.
        config.userContentController.addUserScript(WKUserScript(source: PreviewAgentScript.source, injectionTime: .atDocumentEnd,
                                                                forMainFrameOnly: true, in: PreviewMarkScript.world))
        // The Network and Console log (phase 3): Coral's relay first, so it hears the page's capture from the start.
        let event = "coral-log-" + UUID().uuidString.lowercased()
        config.userContentController.addUserScript(WKUserScript(source: PreviewLogScript.relay(event: event), injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true, in: PreviewMarkScript.world))
        config.userContentController.addUserScript(WKUserScript(source: PreviewLogScript.capture(event: event), injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true, in: .page))
        webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        // Pinch zoom would move the page under Mark's pictures; the zoom menu sizes the page instead.
        webView.allowsMagnification = false
        webView.isInspectable = true
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.configuration.userContentController.add(WeakMessageHandler(self), contentWorld: PreviewMarkScript.world,
                                                        name: PreviewMarkScript.handler)
        webView.configuration.userContentController.add(WeakMessageHandler(self), contentWorld: PreviewMarkScript.world,
                                                        name: PreviewLogScript.handler)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only Coral's own script, in the page's top frame.
        guard message.world == PreviewMarkScript.world, message.frameInfo.isMainFrame else { return }
        let body = message.body
        if message.name == PreviewLogScript.handler {
            model?.logged(body)
            return
        }
        Task { await model?.received(body) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if action.shouldPerformDownload { return .cancel }
        if PreviewPolicy.allowed(url) || url.scheme == "about" || url.scheme == "blob" { return .allow }
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMIMEType ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        model?.committed(webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        model?.finished()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        model?.failed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        model?.failed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if model?.crashed() == true { webView.reload() }
    }

    /// `target="_blank"` and `window.open`: the browser, never a second view here.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, PreviewPolicy.allowed(url) { NSWorkspace.shared.open(url) }
        return nil
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        .deny
    }

    /// When the page's last dialogs showed: a page that keeps asking (a loop of `alert()`) gets no more than 3 in 10 s,
    /// so it can never hold the window in a dialog.
    private var dialogs: [Date] = []

    private func mayShowDialog() -> Bool {
        let now = Date()
        dialogs = dialogs.filter { now.timeIntervalSince($0) < 10 }
        guard dialogs.count < 3 else { return false }
        dialogs.append(now)
        return true
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        guard mayShowDialog() else { return }
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host
        alert.informativeText = message
        _ = await TrustSheets.present(alert, on: webView.window)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard mayShowDialog() else { return false }
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return await TrustSheets.present(alert, on: webView.window, escapeButton: 1) == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return await TrustSheets.run(panel, on: webView.window) == .OK ? panel.urls : nil
    }
}

/// Whether the keyboard is in a preview's page (T5.21): the window's single-key shortcuts and an ask card's keys stay
/// out of it, as they do for any text field.
enum PreviewFocus {
    @MainActor static func holds(_ responder: NSResponder?) -> Bool {
        var view = responder as? NSView
        while let current = view {
            if current is WKWebView { return true }
            view = current.superview
        }
        return false
    }
}

/// The content controller keeps its handlers: this one holds the host weakly, so the page and the host can go.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
