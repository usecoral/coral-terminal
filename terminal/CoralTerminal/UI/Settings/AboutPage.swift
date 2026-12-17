import AppKit
import SwiftUI

/// One open source part Coral Terminal ships, from `Resources/Acknowledgements/acknowledgements.json` (T1.7). Its
/// full license text is the `<id>.txt` next to it. `terminal/scripts/acknowledgements-check.py` checks the same file
/// against a built app, so the list matches what ships.
struct Acknowledgement: Identifiable, Hashable, Sendable, Decodable {
    /// Stable, for the search index and the text file's name ("ghostty").
    let id: String
    let name: String
    let group: Group
    /// Whose copyright the notice names.
    let holder: String
    let license: String
    /// What it does in Coral Terminal.
    let role: String
    let source: URL

    enum Group: String, Decodable, CaseIterable, Sendable {
        case engine, fonts, app, mods

        var title: String {
            switch self {
            case .engine: "Terminal engine \u{00B7} Ghostty and what\u{2019}s inside it"
            case .fonts: "Fonts"
            case .app: "App"
            case .mods: "Mods"
            }
        }
    }

    private struct Manifest: Decodable {
        let version: Int
        let parts: [Acknowledgement]
    }

    /// The folder in the app that holds the manifest and the texts.
    static func folder(in bundle: Bundle) -> URL? {
        bundle.resourceURL?.appending(path: "Acknowledgements", directoryHint: .isDirectory)
    }

    /// Every part, in the manifest's order. Empty when the app carries no manifest (it always should: the check
    /// script fails a build without one).
    static let all: [Acknowledgement] = load(folder: folder(in: .main))

    static func load(folder: URL?) -> [Acknowledgement] {
        guard let url = folder?.appending(path: "acknowledgements.json", directoryHint: .notDirectory),
              let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data), manifest.version == 1 else { return [] }
        return manifest.parts
    }

    /// The full license text the app carries, read when a row opens.
    func text(folder: URL? = Acknowledgement.folder(in: .main)) -> String? {
        guard let url = folder?.appending(path: id + ".txt", directoryHint: .notDirectory) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

/// About's short "Built with" list (Figma "Acknowledgements · T1.7", A1): the parts people know, each opening the
/// Acknowledgements page at its own row.
struct AboutHeadline: Identifiable, Hashable {
    let id: String
    let name: String
    let role: String
    let license: String
    /// The part the Acknowledgements page opens at.
    let opens: String

    static func make(_ parts: [Acknowledgement] = Acknowledgement.all) -> [AboutHeadline] {
        var rows: [AboutHeadline] = []
        if let ghostty = parts.first(where: { $0.id == "ghostty" }) {
            let inside = parts.filter { $0.group == .engine && $0.id != ghostty.id }.count
            rows.append(.init(id: ghostty.id, name: ghostty.name,
                              role: "The terminal engine, with \(inside) open source parts inside",
                              license: ghostty.license, opens: ghostty.id))
        }
        let fonts = parts.filter { $0.group == .fonts }
        if let first = fonts.first {
            var licenses: [String] = []
            // A font under two licenses says both ("MIT, Bitstream Vera"): each is listed once.
            for font in fonts {
                for license in font.license.components(separatedBy: ", ") where !licenses.contains(license) { licenses.append(license) }
            }
            let names = fonts.map(\.name)
            let joined = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1] : first.name
            rows.append(.init(id: "fonts", name: joined,
                              role: "The terminal\u{2019}s fonts", license: licenses.joined(separator: ", "),
                              opens: first.id))
        }
        for app in parts where app.group == .app {
            rows.append(.init(id: app.id, name: app.name, role: app.role, license: app.license, opens: app.id))
        }
        // What runs and reads mods, as one row the way the fonts are.
        let mods = parts.filter { $0.group == .mods }
        if let first = mods.first {
            let names = mods.map { $0.name.components(separatedBy: " (").first ?? $0.name }
            let joined = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1] : names[0]
            let licenses = mods.map(\.license).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            rows.append(.init(id: "mods", name: joined, role: "Run and read mods",
                              license: licenses.joined(separator: ", "), opens: first.id))
        }
        return rows
    }
}

/// ST9 About: the app's hero, what it is built with, and Acknowledgements, which pushes the full list in place.
struct AboutPage: View {
    /// The Acknowledgements page while it shows, with the part it opened at ("" for none). Debug:
    /// `-CoralTerminalAcknowledgements <part id>` opens it there.
    @State private var acknowledgements: String? = {
        #if DEBUG
        return LaunchArgument.string("CoralTerminalAcknowledgements")
        #else
        return nil
        #endif
    }()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.settingsPulse) private var pulse

    init() {}

    var body: some View {
        ZStack {
            if let opened = acknowledgements {
                AcknowledgementsPage(opened: opened) { go(nil) }
                    .transition(push(front: true))
                    .zIndex(1)
            } else {
                about
                    .transition(push(front: false))
            }
        }
        .clipped()
        // Esc goes back to About first; the window closes only from About.
        .onAppear { SettingsWindowController.shared.state.setGoBack(for: .about, backIfOpen) }
        .onDisappear { SettingsWindowController.shared.state.clearGoBack(for: .about) }
        // A search result on About while the list shows: back to About, where its row pulses.
        .onChange(of: pulse.generation) {
            if pulse.ids.contains(where: { $0.hasPrefix("about.") }) { go(nil) }
        }
    }

    private func backIfOpen() -> Bool {
        guard acknowledgements != nil else { return false }
        go(nil)
        return true
    }

    private var about: some View {
        SettingsPageView(page: .about, header: false) {
            hero
            SettingsSection("Built with") {
                let rows = AboutHeadline.make()
                ForEach(rows) { item in
                    row(id: "about.\(item.id)", name: item.name, detail: item.role, trailing: item.license,
                        hint: "Opens its license") { go(item.opens) }
                    if item != rows.last { SettingsDivider() }
                }
            }
            if CoralAction.showsSourceCode {
                SettingsBox {
                    row(id: "about.source", name: "Source code", detail: "Open source under GPL-3.0",
                        trailing: "GitHub", external: true, hint: "Opens github.com") { open(CoralAction.sourceCode) }
                }
            }
            SettingsBox {
                row(id: "about.acknowledgements", name: "Acknowledgements",
                    detail: "Every license, in full, inside the app", trailing: "\(Acknowledgement.all.count)",
                    hint: "Opens every license") { go("") }
            }
            SettingsBox {
                row(id: "about.welcome", name: "Welcome", detail: "Your agent, projects and how agents talk to you, again",
                    trailing: "Show", hint: "Shows the welcome over the window") { showWelcome() }
            }
        }
    }

    /// The first run again (`OnboardingFlow`), over the front window, without the intro: nothing starts ticked.
    private func showWelcome() {
        let controller = WorkspaceWindowController.current ?? WorkspaceWindowController.open()
        controller.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if controller.ui.onboarding == nil { controller.showOnboarding(intro: false) }
    }

    private func go(_ opened: String?) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard) { acknowledgements = opened }
    }

    /// Like Terminal settings pushing from Connections: the page in front comes and goes on the right.
    private func push(front: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(x: front ? 40 : -40))
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Coral Terminal")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text("Version \(GeneralPage.versionLine) · Free")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 12)
            CTButton("What's new ↗") { open(CoralAction.whatsNewPage) }
                .accessibilityLabel("What's new, opens usecoral.app")
            CTButton("Website ↗") { open("https://usecoral.app") }
                .accessibilityLabel("Website, opens usecoral.app")
            CTButton("Follow on X ↗") { open(CoralAction.xPage) }
                .accessibilityLabel("Follow Coral on X, opens x.com")
        }
        .padding(.bottom, 4)
    }

    /// `external`: it leaves the app, so ↗ in place of ›.
    private func row(id: String, name: String, detail: String, trailing: String, external: Bool = false,
                     hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SettingsRow(id: id, label: name, detail: detail) {
                HStack(spacing: 6) {
                    Text(trailing)
                    Text(external ? "↗" : "›")
                }
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(detail), \(trailing)")
        .accessibilityHint(hint)
        .accessibilityAddTraits(.isButton)
    }

    private func open(_ link: String) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }
}

/// The Acknowledgements page (Figma A2): every shipped part by group, each opening in place to its full license text,
/// with its source and Copy. Esc (`SettingsWindowState.goBack`) or "‹ About" goes back.
struct AcknowledgementsPage: View {
    /// The part to open and show first; "" for none.
    let opened: String
    let back: () -> Void
    @State private var open: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let line = "Everything Coral Terminal is built with. Each license ships inside the app."

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    ForEach(Acknowledgement.Group.allCases, id: \.self) { group in
                        let parts = Acknowledgement.all.filter { $0.group == group }
                        if !parts.isEmpty {
                            SettingsSection(group.title) {
                                ForEach(parts) { part in
                                    AcknowledgementRow(part: part, isOpen: open.contains(part.id)) { toggle(part.id) }
                                        .id(part.id)
                                    if part != parts.last { SettingsDivider() }
                                }
                            }
                        }
                    }
                }
                .padding(.top, 26)
                .padding(.horizontal, 28)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear {
                guard !opened.isEmpty else { return }
                open = [opened]
                // The next turn, once the opened row has its height.
                DispatchQueue.main.async { reader.scrollTo(opened, anchor: .top) }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: back) {
                Text("\u{2039} About")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to About")
            Text("Acknowledgements")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(Self.line)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func toggle(_ id: String) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.standard) {
            if open.contains(id) { open.remove(id) } else { open.insert(id) }
        }
    }
}

/// One part: its name, whose copyright, the license and a chevron; open, its full text (selectable, scrolling past
/// a cap so the page stays usable), its source and Copy.
private struct AcknowledgementRow: View {
    let part: Acknowledgement
    let isOpen: Bool
    let toggle: () -> Void
    @State private var text: String?

    /// The open text's most height before it scrolls inside.
    static let textCap: CGFloat = 260

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                SettingsRow(id: "acknowledgements.\(part.id)", label: part.name, detail: part.holder) {
                    HStack(spacing: 6) {
                        Text(part.license)
                        Icon(.arrowDown, size: 11)
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                    }
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(part.name), \(part.holder), \(part.license) license")
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            .accessibilityHint(isOpen ? "Hides the license" : "Shows the license")
            .accessibilityAddTraits(.isButton)
            if isOpen {
                licenseText
                    .transition(.opacity)
            }
        }
        .onAppear(perform: load)
        .onChange(of: isOpen) { load() }
    }

    private func load() {
        if isOpen && text == nil { text = part.text() }
    }

    private var licenseText: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.vertical) {
                Text(text ?? "This copy of the app is missing this license\u{2019}s text. It is at the source link.")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: Self.textCap)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                link("Source code \u{2197}") { NSWorkspace.shared.open(part.source) }
                    .accessibilityLabel("\(part.name) source code, opens in your browser")
                if let text {
                    link("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                    .accessibilityLabel("Copy the \(part.name) license")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.overlay(0.03))
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
