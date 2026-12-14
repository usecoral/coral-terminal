import SwiftUI

/// Which rows the search box last matched; a new `generation` makes those rows pulse once.
struct SettingsPulse: Equatable {
    var ids: Set<String> = []
    var generation = 0
}

extension EnvironmentValues {
    @Entry var settingsPulse = SettingsPulse()
}

/// The page scaffold: the title, its one line, then the sections 18 apart, scrolling when taller than the window.
struct SettingsPageView<Content: View>: View {
    let page: SettingsPage
    /// False for a page whose own hero replaces the title (About).
    var header = true
    @ViewBuilder let content: Content

    init(page: SettingsPage, header: Bool = true, @ViewBuilder content: () -> Content) {
        self.page = page
        self.header = header
        self.content = content()
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                if header { titleBlock }
                content
            }
            .padding(.top, 26)
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(page.title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if !page.subtitle.isEmpty {
                Text(page.subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A section: its 12 semibold title, then one box of rows.
struct SettingsSection<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityAddTraits(.isHeader)
            }
            SettingsBox { content }
        }
    }
}

/// The rounded box: a faint fill and a hairline inside. Pages put a `SettingsDivider` between rows.
struct SettingsBox<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
            .clipShape(.rect(cornerRadius: 10))
    }
}

/// The 1 px hairline between two rows of a box.
struct SettingsDivider: View {
    var body: some View {
        Rectangle().fill(Theme.hairline(0.06)).frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// One row: a label, an optional second line, the control trailing. Its id is the `SettingsIndex` row id, so a
/// search match pulses it.
struct SettingsRow<Leading: View, Trailing: View>: View {
    let id: String
    let label: String
    let detail: String?
    /// The second line's color when it says something went wrong; the words always say it too.
    var detailColor: Color?
    /// Other search rows that land on this one (a control inside it with no row of its own).
    var otherIDs: Set<String> = []
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    @Environment(\.settingsPulse) private var pulse
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = false
    @State private var pulseTask: Task<Void, Never>?

    init(id: String, label: String, detail: String?, @ViewBuilder leading: () -> Leading,
         @ViewBuilder trailing: () -> Trailing) {
        self.id = id
        self.label = label
        self.detail = detail
        self.detailColor = nil
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 12) {
            leading
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(detailColor ?? Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .frame(minHeight: 36)
        .background(Theme.coralWashTop.opacity(lit ? 1 : 0))
        .onChange(of: pulse.generation) { _, _ in runPulse() }
        .onAppear { runPulse() }
        .onDisappear { pulseTask?.cancel() }
    }

    /// A soft coral wash in and out once, 0.6 s, when the search matched this row.
    private func runPulse() {
        guard pulse.ids.contains(id) || !pulse.ids.isDisjoint(with: otherIDs) else { return }
        pulseTask?.cancel()
        pulseTask = Task { @MainActor in
            withAnimation(.easeIn(duration: 0.15)) { lit = true }
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation(.easeOut(duration: 0.45)) { lit = false }
        }
    }
}

extension SettingsRow where Leading == EmptyView {
    init(id: String, label: String, detail: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.init(id: id, label: label, detail: detail, leading: { EmptyView() }, trailing: trailing)
    }

    /// The label and second line from `SettingsIndex`.
    init(_ id: String, @ViewBuilder trailing: () -> Trailing) {
        let info = SettingsIndex.row(id)
        self.init(id: id, label: info?.label ?? id, detail: info?.detail, leading: { EmptyView() },
                  trailing: trailing)
    }
}

extension SettingsRow {
    /// The same row, lit also when search matched the row `other`.
    func alsoPulses(_ other: String) -> SettingsRow {
        var row = self
        row.otherIDs.insert(other)
        return row
    }

    /// The same row with its second line in `color` (`Theme.failure` for an error).
    func detailColor(_ color: Color?) -> SettingsRow {
        var row = self
        row.detailColor = color
        return row
    }
}

/// A row with one switch, labeled and hinted for VoiceOver.
struct SettingsToggleRow: View {
    let id: String
    @Binding var isOn: Bool

    var body: some View {
        let info = SettingsIndex.row(id)
        SettingsRow(id) {
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .tint(Theme.coral)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel(info?.label ?? id)
                .accessibilityHint(info?.detail ?? "")
        }
    }
}

/// A row with a segmented picker.
struct SettingsSegmentRow<Value: Hashable>: View {
    let id: String
    let choices: [(Value, String)]
    @Binding var selection: Value
    /// A second line for the current choice, in place of the index's.
    var detail: String? = nil

    var body: some View {
        let info = SettingsIndex.row(id)
        SettingsRow(id: id, label: info?.label ?? id, detail: detail ?? info?.detail) {
            Picker("", selection: $selection) {
                ForEach(choices, id: \.0) { choice in
                    Text(choice.1).tag(choice.0)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel(info?.label ?? id)
            .accessibilityHint(info?.detail ?? "")
        }
    }
}

/// A row with a compact pop-up menu.
struct SettingsMenuRow<Value: Hashable, Choices: View>: View {
    let id: String
    @Binding var selection: Value
    /// A second line, in place of the index's.
    var detail: String? = nil
    @ViewBuilder let choices: Choices

    var body: some View {
        let info = SettingsIndex.row(id)
        SettingsRow(id: id, label: info?.label ?? id, detail: detail ?? info?.detail) {
            Picker("", selection: $selection) { choices }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel(info?.label ?? id)
                .accessibilityHint(info?.detail ?? "")
        }
    }
}

/// Value changes animate 0.2 s, unless Reduce Motion is on.
@MainActor
func settingsAnimated<T>(_ binding: Binding<T>, reduceMotion: Bool) -> Binding<T> {
    Binding(get: { binding.wrappedValue }, set: { value in
        if reduceMotion {
            binding.wrappedValue = value
        } else {
            withAnimation(.easeInOut(duration: 0.2)) { binding.wrappedValue = value }
        }
    })
}

/// A green, amber or grey dot with its word: the dot is never the only signal.
struct StatusWord: View {
    let word: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(word)
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(word)
    }
}

/// A row's quiet trailing text ("Always kept", "With Coral Island").
struct TrailingWord: View {
    let word: String

    init(_ word: String) { self.word = word }

    var body: some View {
        Text(word)
            .font(TypeScale.caption)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize()
    }
}

/// Why a config file (`keys.json`, `layout.json`) isn't in use, at the top of the page it belongs to (F.7).
struct ConfigProblemLine: View {
    let text: String?

    /// Nothing at all when there is no problem, so the page's spacing is as before. It fades (the page animates it).
    var body: some View {
        if let text {
            Text(text)
                .font(TypeScale.rowSubtitle)
                .foregroundStyle(Theme.needsText)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity)
        }
    }
}
