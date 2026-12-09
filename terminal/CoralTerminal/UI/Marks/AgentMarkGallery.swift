import SwiftUI

/// The U.2 debug control: every agent mark at every size in one shared state, a way to step or auto-cycle that
/// state (so the transitions can be watched), and every state side by side.
struct AgentMarkGallery: View {
    @State private var status: AgentStatus = .working
    @State private var auto = false

    private static let sizes: [(size: CGFloat, label: String)] = [(22, "22 · ask card"), (24, "24 · tab"), (34, "34 · header")]
    /// Each cell is wide enough for the header mark's outside ring and its pulse.
    private static let cell: CGFloat = 56

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            controls
            grid
            Rectangle().fill(Theme.hairline(0.08)).frame(height: 1)
            everyState
        }
        .padding(20)
        .background(Theme.canvas)
        .task(id: auto) {
            guard auto else { return }
            while true {
                try? await Task.sleep(for: .seconds(1.5))
                if Task.isCancelled { return }
                withAnimation(Motion.status) { status = status.next }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("State", selection: $status.animation(Motion.status)) {
                ForEach(AgentStatus.allCases, id: \.self) { Text($0.sectionTitle).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button("Next state") { withAnimation(Motion.status) { status = status.next } }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            Toggle("Auto", isOn: $auto)
                .toggleStyle(.checkbox)
        }
        .foregroundStyle(Theme.textPrimary)
    }

    private var grid: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
            GridRow {
                Color.clear.frame(width: 1, height: 1)
                ForEach(Self.sizes, id: \.size) { column in
                    label(column.label).frame(width: Self.cell * 1.6)
                }
            }
            ForEach(AgentKind.allCases, id: \.self) { kind in
                GridRow {
                    label(Self.name(kind)).frame(width: 96, alignment: .leading)
                    ForEach(Self.sizes, id: \.size) { column in
                        AgentMark(kind: kind, status: status, size: column.size)
                            .frame(width: Self.cell * 1.6, height: Self.cell)
                    }
                }
            }
        }
    }

    private var everyState: some View {
        HStack(alignment: .top, spacing: 28) {
            ForEach(AgentStatus.allCases, id: \.self) { state in
                VStack(alignment: .leading, spacing: 10) {
                    label(state.sectionTitle)
                    HStack(spacing: 10) {
                        ForEach(AgentKind.allCases, id: \.self) { kind in
                            AgentMark(kind: kind, status: state, size: 24)
                        }
                    }
                }
            }
        }
        .padding(.bottom, 4)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
    }

    /// The gallery names the kind, not the shell binary ("Terminal", not "zsh").
    private static func name(_ kind: AgentKind) -> String {
        kind.displayName
    }
}
