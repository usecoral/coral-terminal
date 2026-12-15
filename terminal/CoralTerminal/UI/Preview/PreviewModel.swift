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
        case fit, actual, tablet, phone

        var title: String {
            switch self {
            case .fit: "Fit"
            case .actual: "100%"
            case .tablet: "Tablet"
            case .phone: "Phone"
            }
        }

        /// The width the page is laid out at; nil: the pane's own width (100%).
        var design: CGFloat? {
            switch self {
            case .fit: PreviewPolicy.desktopWidth
            case .actual: nil
            case .tablet: PreviewPolicy.tabletWidth
            case .phone: PreviewPolicy.phoneWidth
            }
        }
    }

    let projectID: String?
    private(set) var url: URL
    var zoom: Zoom = .fit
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

    // MARK: Network and Console (phase 3, Figma S3)

    /// What the page asked for and wrote to its console, from the page itself.
    let log = PreviewLog()
    /// The drawer under the page (`{ }`, ⌥⌘I).
    private(set) var drawerOpen = false
    var drawerTab: DrawerTab = .network
    /// The row opened into its details.
    var drawerRow: Int?

    enum DrawerTab: String, Sendable { case network, console }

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
        call("window.__coralMark && window.__coralMark.stop()")
    }

    func setNote(_ note: String, of id: UUID) {
        guard let index = marks.firstIndex(where: { $0.id == id }) else { return }
        marks[index].note = String(note.prefix(4_000))
    }

    /// × on the ask: the draft goes, and its pin with it.
    func discard(_ id: UUID) {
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
        marks.append(mark)
        asking = mark.id
        drawPins()
    }

    /// The mark and a 16 pt margin, as the page shows it now, without Coral's outline or pins.
    private func snapshot(_ rect: CGRect, in view: WKWebView) async -> Data? {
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
        return bitmap.representation(using: .png, properties: [:])
    }

    /// The pins, drawn by the page's script where each mark is on the page.
    private func drawPins() {
        guard let view = host?.webView else { return }
        let list: [[String: Any]] = marks.map {
            ["n": $0.number, "x": $0.page.minX, "y": $0.page.minY, "w": $0.page.width, "h": $0.page.height, "state": $0.state.rawValue]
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

    /// The pane closed: the page stops and its process goes.
    func close() {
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
