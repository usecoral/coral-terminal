import CoralKit
import CoralParts
import SwiftUI

/// What a `sheet` node asks (P2.3, docs/36 §9.1, Figma T1 and T2): a title, one line, a few fields and the buttons
/// that close it. The Part shows it by having the node in its tree and takes it away by leaving it out.
///
///     sheet({ title: "Review #409",
///             fields: [{ name: "comment", label: "Comment" },
///                      { name: "verdict", label: "Verdict", options: ["Approve", "Request changes", "Comment"] }],
///             actions: [{ label: "Cancel", onPress: "close" }, { label: "Send", onPress: "send", primary: true }] })
///
/// A button's handler gets `{ values: { comment, verdict }, payload }`.
struct PartSheetModel: Equatable {
    struct Field: Equatable, Identifiable {
        struct Option: Equatable, Identifiable {
            let id: String
            let label: String
        }

        let name: String
        let label: String
        let placeholder: String
        let value: String
        /// Empty for a text field.
        let options: [Option]

        var id: String { name }
    }

    struct Action: Equatable, Identifiable {
        let id: Int
        let label: String
        let handler: String?
        let action: PartAction?
        let payload: JSONValue?
        let destructive: Bool
    }

    let title: String
    let line: String
    let fields: [Field]
    let actions: [Action]
    /// Return's button, drawn in purple; and Esc's.
    let primary: Int?
    let cancel: Int?

    /// Past these a sheet is the wrong tool and the Part should use its own area.
    static let fieldLimit = 4, actionLimit = 3, optionLimit = 12

    init?(_ node: PartNode) {
        guard node.type == PartPrimitive.sheet.rawValue else { return nil }
        title = node.label("title")
        line = node.label("line")
        var names: Set<String> = []
        fields = (node["fields"]?.array ?? []).compactMap { field -> Field? in
            guard let name = field["name"]?.string, !name.isEmpty, name.count <= 64, names.insert(name).inserted else { return nil }
            var seen: Set<String> = []
            let options = (field["options"]?.array ?? []).prefix(Self.optionLimit).compactMap { option -> Field.Option? in
                guard let value = option.string ?? option["value"]?.string, !value.isEmpty, value.utf8.count <= PartLimits.other,
                      seen.insert(value).inserted else { return nil }
                return Field.Option(id: value, label: String((option["label"]?.string ?? value).prefix(PartLimits.label)))
            }
            let value = String((field["value"]?.string ?? "").prefix(PartLimits.other))
            return Field(name: name, label: String((field["label"]?.string ?? name).prefix(PartLimits.label)),
                         placeholder: String((field["placeholder"]?.string ?? "").prefix(PartLimits.label)),
                         // A picker always has one picked: the Part's, else the first.
                         value: options.isEmpty || options.contains { $0.id == value } ? value : options[0].id, options: options)
        }.prefix(Self.fieldLimit).map { $0 }
        var marked: (primary: Int?, cancel: Int?) = (nil, nil)
        actions = (node["actions"]?.array ?? []).prefix(Self.actionLimit).enumerated().compactMap { index, item -> Action? in
            guard let label = item["label"]?.string, !label.isEmpty else { return nil }
            let handler = item["onPress"]?.string.flatMap { !$0.isEmpty && $0.count <= 64 ? $0 : nil }
            if item["primary"]?.bool == true, marked.primary == nil { marked.primary = index }
            if item["cancel"]?.bool == true, marked.cancel == nil { marked.cancel = index }
            return Action(id: index, label: String(label.prefix(PartLimits.label)), handler: handler,
                          action: handler == nil ? PartAction(item["action"]) ?? PartAction(item) : nil, payload: item["payload"], destructive: item["destructive"]?.bool == true)
        }
        // Unmarked: the last button confirms, and with two or more the first one cancels.
        let ids = actions.map(\.id)
        let confirms = marked.primary.flatMap { ids.contains($0) ? $0 : nil } ?? ids.last
        primary = confirms
        cancel = marked.cancel.flatMap { ids.contains($0) && $0 != confirms ? $0 : nil } ?? (ids.count >= 2 ? ids.first { $0 != confirms } : nil)
    }

    /// Why Coral won't draw it, or nil. A sheet locks the area under it, so it must have a button that does
    /// something; and it is the closest a Part gets to one of Coral's own asks, so the words of those (Allow, Deny,
    /// wants to run, Turn on) are refused here outright, not only flagged by the check (docs/36 §11.2).
    var refusal: String? {
        guard actions.contains(where: { $0.handler != nil || $0.action != nil }) else { return "a sheet needs a button that does something" }
        let said = [title, line] + actions.map(\.label) + fields.flatMap { [$0.label, $0.placeholder] + $0.options.map(\.label) }
        if let word = said.lazy.compactMap({ PartCheck.trustWord(in: $0) }).first {
            return "a sheet can't use the words of Coral's own asks (\"\(word)\")"
        }
        return nil
    }

    /// What tells one sheet from the next, so what was typed into one never shows in another.
    var identity: String { ([title] + fields.map(\.name)).joined(separator: "\u{0}") }

    /// The first sheet in a tree, in tree order: a Part shows one at a time.
    static func first(in tree: PartNode?) -> PartSheetModel? {
        guard let tree else { return nil }
        if let sheet = PartSheetModel(tree), sheet.refusal == nil { return sheet }
        for child in tree.children {
            if let sheet = first(in: child) { return sheet }
        }
        return nil
    }

    /// What pressing a button tells the host, with what the fields hold.
    func signal(for action: Action, values: [String: String]) -> PartSignal? {
        if let handler = action.handler {
            // Only this sheet's own fields.
            let own = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, JSONValue.string(values[$0.name] ?? $0.value)) })
            var payload: [String: JSONValue] = ["values": .object(own)]
            if let own = action.payload { payload["payload"] = own }
            return .event(handler, payload: .object(payload))
        }
        return action.action.map(PartSignal.action)
    }

    func start() -> [String: String] { Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value) }) }
}

/// The sheet as Coral draws it, inside the Part's own area and nowhere else (Figma T1, T2): it drops from the top of
/// the area, wears the name of whose it is on a purple pill, and its confirming button is purple, never coral, so it
/// can't pass for one of Coral's own asks. Esc cancels, Return confirms, Tab stays inside.
struct PartSheet: View {
    let model: PartSheetModel
    /// Whose sheet it is.
    let name: String
    let host: PartHost?

    @State private var values: [String: String] = [:]
    /// A button was pressed and the Part hasn't answered yet: a second Return is not a second press.
    @State private var answered = false
    /// When it came: Return confirms nothing in its first `settle` (a key typed for something else as it came).
    @State private var appeared = Date.distantFuture
    static let settle: TimeInterval = 0.5
    @FocusState private var focus: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The focus name of the sheet itself, held while no field has the keyboard.
    private static let own = "\u{0}sheet"
    static let width: CGFloat = 400

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.yoursText)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Theme.yoursPill, in: .capsule)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.title.isEmpty ? name : model.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if !model.line.isEmpty {
                    Text(model.line)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(model.fields) { field in
                if field.options.isEmpty { input(field) } else { picker(field) }
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                ForEach(model.actions) { action in button(action) }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: Self.width, alignment: .leading)
        .background(Theme.sheetCard, in: shape)
        .overlay(shape.strokeBorder(Theme.cardHairline, lineWidth: 1))
        .shadow(color: Theme.popoverShadow, radius: 16, y: 8)
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: Self.own)
        .onKeyPress(.escape) {
            guard let cancel = model.actions.first(where: { $0.id == model.cancel }) else { return .ignored }
            press(cancel, byKey: true)
            return .handled
        }
        .onKeyPress(.return) {
            confirm()
            return .handled
        }
        .onAppear {
            values = model.start()
            appeared = Date()
            // A view may put a sheet up by itself (a tick, its data): it takes the keyboard only from its own area,
            // never from a terminal being typed in. Into the sheet: the first text field, else the sheet itself.
            if Self.takesFocus(holds: host?.holdsFocus() ?? false) {
                focus = model.fields.first { $0.options.isEmpty }?.name ?? Self.own
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name), \(model.title)")
        .accessibilityAddTraits(.isModal)
    }

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12)
    }

    /// Whether a sheet coming up takes the keyboard: only when its copy's area already holds it.
    static func takesFocus(holds: Bool) -> Bool { holds }

    /// Whether Return may confirm `since` seconds after the sheet came.
    static func confirms(after since: TimeInterval) -> Bool { since >= settle }

    private func confirm() {
        guard Self.confirms(after: Date().timeIntervalSince(appeared)) else { return }
        if let primary = model.actions.first(where: { $0.id == model.primary }) { press(primary, byKey: true) }
    }

    /// `byKey`: Return or Esc. A view may put a sheet up by itself, and the sheet takes the keyboard as it comes: a
    /// key meant for something else must never run a named action of Coral's, so a key runs a handler only.
    private func press(_ action: PartSheetModel.Action, byKey: Bool = false) {
        guard !answered, let signal = model.signal(for: action, values: values) else { return }
        if byKey, case .action = signal { return }
        answered = true
        // A sheet's answer is never a person's activation (docs/39 section 1.2): a mod can put one up by itself, under
        // the pointer or in front of the keys, so what it runs can't open or move anything.
        host?.send(signal)
        // A Part may keep the sheet up (the comment was empty): then it can be answered again.
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            answered = false
        }
    }

    /// A real label above the field, not a placeholder standing in for one.
    private func input(_ field: PartSheetModel.Field) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(field.label).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
            TextField(field.placeholder, text: Binding(get: { values[field.name] ?? "" },
                                                       set: { values[field.name] = String($0.prefix(PartLimits.other)) }))
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.textPrimary)
                .focused($focus, equals: field.name)
                .onSubmit { confirm() }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.sheetField, in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focus == field.name ? Theme.coralHairline : Theme.hairline(0.08), lineWidth: 1))
                .animation(Motion.hover, value: focus == field.name)
                .accessibilityLabel(field.label)
        }
    }

    /// A few choices side by side, the picked one on a pill that slides; arrows move it.
    private func picker(_ field: PartSheetModel.Field) -> some View {
        let picked = values[field.name] ?? field.value
        return HStack(spacing: 2) {
            ForEach(field.options) { option in
                Button {
                    withAnimation(reduceMotion ? nil : Motion.standard) { values[field.name] = option.id }
                } label: {
                    Text(option.label)
                        .font(.system(size: 12, weight: option.id == picked ? .medium : .regular))
                        .foregroundStyle(option.id == picked ? Theme.textPrimary : Theme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity)
                        .background { if option.id == picked { RoundedRectangle(cornerRadius: 5).fill(Theme.segmentPicked) } }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(option.id == picked ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.segmentTrack, in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(focus == field.name ? Theme.coralHairline : Theme.hairline(0.08), lineWidth: 1))
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: field.name)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard let index = field.options.firstIndex(where: { $0.id == picked }) else { return .ignored }
            let next = index + (press.key == .leftArrow ? -1 : 1)
            if field.options.indices.contains(next) {
                withAnimation(reduceMotion ? nil : Motion.standard) { values[field.name] = field.options[next].id }
            }
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(field.label)
    }

    @ViewBuilder private func button(_ action: PartSheetModel.Action) -> some View {
        if action.id == model.primary {
            Button { press(action) } label: {
                HStack(spacing: 6) {
                    Text(action.label).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.onYoursButton)
                    Keycap("↵", onCoral: true)
                }
                .padding(.leading, 11)
                .padding(.trailing, 8)
                .padding(.vertical, 6)
                .background(Theme.yoursButton, in: .rect(cornerRadius: 9))
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(action.label)
        } else {
            CTButton(action.label, key: action.id == model.cancel ? "esc" : nil, style: action.destructive ? .destructive : .standard) { press(action) }
        }
    }
}

/// The Part's area with a sheet over it: the dim covers that area alone, and what is under it can't be used or
/// read until the sheet is gone.
struct PartSheetLayer: ViewModifier {
    let sheet: PartSheetModel?
    let name: String
    let host: PartHost?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        ZStack(alignment: .top) {
            // One view either way, so a sheet coming and going leaves what is under it as it was (a canvas's view,
            // a field's text). Under a sheet it can't be used, and its group is hidden from VoiceOver whole.
            content
                .disabled(sheet != nil)
                .accessibilityElement(children: .contain)
                .accessibilityHidden(sheet != nil)
            if let sheet {
                Rectangle().fill(Theme.areaDim)
                    .contentShape(.rect)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                PartSheet(model: sheet, name: name, host: host)
                    .id(sheet.identity)
                    .padding(.horizontal, 12)
                    .transition(reduceMotion ? .opacity : .offset(y: -8).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.15), value: sheet != nil)
    }
}
