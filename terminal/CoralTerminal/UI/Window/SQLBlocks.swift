import AppKit
import SwiftUI

/// What a block of SQL can do in its tab (Figma SB1 to SB4), the same in the Terminal and Chat faces.
@MainActor
struct SQLBlockActions {
    /// The editor's model for this SQL, made or found; nothing shows or runs.
    let model: (String) -> SQLModel?
    /// Opens the editor, nothing run.
    let open: (String) -> Void
    /// The person picked a database in Run on…: the editor opens with it and runs, past its own checks.
    let run: (SQLModel, SQLTarget) -> Void
    /// Make, in the menu: the editor opens with its question.
    let makeBranch: (SQLModel) -> Void
    /// Types a command into a new Terminal, not run.
    let terminal: (String) -> Void
}

/// Run on…: the databases in a menu. Picking one there is the Run click.
struct SQLRunButton: View {
    let sql: String
    let actions: SQLBlockActions
    var height: CGFloat = 18
    /// Shows the menu somewhere that outlives the button (the terminal); nil: here.
    var present: ((SQLModel) -> Void)?

    @State private var model: SQLModel?
    @State private var shown = false
    @State private var hovering = false

    var body: some View {
        Button {
            model = actions.model(sql)
            if let present {
                if let model { present(model) }
            } else {
                shown = model != nil
            }
        } label: {
            HStack(spacing: 4) {
                Text("Run on…").font(.system(size: 11.5, weight: .semibold)).lineLimit(1).fixedSize()
                Icon(.arrowDown, .caption, .bold).accessibilityHidden(true)
            }
            .foregroundStyle(Theme.onPrimary)
            .padding(.horizontal, 8)
            .frame(height: height)
            .background(Theme.primary.opacity(hovering ? 0.88 : 1), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityLabel("Run this SQL on a database")
        .onChange(of: sql) { shown = false }
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            if let model {
                SQLBlockMenuView(model: model, actions: actions) { shown = false }
            }
        }
    }
}

/// Run on…'s menu over a terminal, kept apart from the block it came from: output may scroll that away.
@MainActor
struct SQLBlockMenu {
    let model: SQLModel
    let anchor: CGRect
    let actions: SQLBlockActions
}

struct SQLBlockMenuView: View {
    let model: SQLModel
    let actions: SQLBlockActions
    let done: () -> Void

    var body: some View {
        SQLTargetMenu(model: model, terminal: actions.terminal, done: done,
                      choose: { actions.run(model, $0) }, makeBranch: { actions.makeBranch(model) },
                      openOnly: { actions.open(model.original) })
    }
}

/// Copy beside it, in the same size.
struct SQLCopyButton: View {
    let action: () -> Void
    var height: CGFloat = 18
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text("Copy")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 8)
                .frame(height: height)
                .background(Theme.overlay(hovering ? 0.12 : 0.07), in: .rect(cornerRadius: 6))
                .background(Theme.terminal, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityLabel("Copy this SQL")
    }
}

/// A block of SQL on a terminal's screen, all of it (SB1).
struct SQLBlockSpot: Equatable {
    let sql: String
    /// Each line's text, top-left origin, in order.
    let rows: [CGRect]
    let firstRow: Int
    let cell: CGSize
    /// The row above it holds nothing: the head sits there.
    let blankAbove: Bool
    /// It ends on screen and every character is one cell wide.
    var buttonsFit = true
    /// Which of the same SQL on screen, from the top.
    var ordinal = 0

    struct Place: Equatable {
        let border: CGRect
        /// Copy and Run on…, 6 pt from the border's top and right.
        let buttons: CGRect
        /// The line that says what it is, when there is a blank row for it.
        let label: CGRect?
    }

    /// The same block as its rows move: a button never becomes another SQL's.
    var key: String { "\(ordinal)|\(sql)" }

    static let gap: CGFloat = 6
    static let buttons = CGSize(width: 146, height: 18)
    static let minWidth: CGFloat = 480

    /// Where its border and buttons go in a terminal this wide. Nil when the buttons would cover any of its text: the
    /// underline and the hover card stay then.
    func place(width: CGFloat) -> Place? {
        guard buttonsFit, let first = rows.first, let last = rows.last, let left = rows.map(\.minX).min(),
              let right = rows.map(\.maxX).max() else { return nil }
        let x = max(2, left - 8)
        // A little under the row's top, so the border keeps off the text above.
        let top = blankAbove ? first.minY - cell.height + 3 : first.minY - 2
        let buttonsTop = top + Self.gap
        let beside = rows.filter { $0.minY < buttonsTop + Self.buttons.height && $0.maxY > buttonsTop }
        let textEnd = beside.map(\.maxX).max() ?? x
        let needed = max(right + 8, textEnd + 8 + Self.buttons.width + Self.gap)
        let limit = width - 8
        guard needed <= limit else { return nil }
        let end = min(limit, max(needed, x + Self.minWidth))
        let border = CGRect(x: x, y: top, width: end - x, height: last.maxY + 3 - top)
        // A block so short the buttons would hang out of its border.
        guard border.height >= Self.buttons.height + Self.gap * 2 else { return nil }
        let place = CGRect(x: end - Self.gap - Self.buttons.width, y: buttonsTop,
                           width: Self.buttons.width, height: Self.buttons.height)
        let label = blankAbove ? CGRect(x: x + 8, y: top, width: max(0, place.minX - x - 16), height: cell.height - 3) : nil
        return Place(border: border, buttons: place, label: label)
    }
}

/// The border, the label and the buttons over a block on the terminal's screen. Only the buttons take the mouse.
struct SQLBlockOverlay: View {
    let spot: SQLBlockSpot
    let place: SQLBlockSpot.Place
    let surface: SurfaceView
    let actions: SQLBlockActions

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.overlay(0.025))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.overlay(0.14), lineWidth: 1))
                .frame(width: place.border.width, height: place.border.height)
                .offset(x: place.border.minX, y: place.border.minY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if let label = place.label {
                Text(Self.words(spot.sql))
                    .font(.system(size: min(11, label.height - 3)))
                    .foregroundStyle(Theme.onTerminal)
                    .lineLimit(1)
                    .frame(width: label.width, height: label.height, alignment: .leading)
                    .offset(x: label.minX, y: label.minY)
                    .allowsHitTesting(false)
            }
            HStack(spacing: 6) {
                SQLCopyButton {
                    guard surface.shows(spot) else { return }
                    Clipboard.copy(spot.sql)
                    TerminalLinkActions.toast("SQL copied", from: surface)
                }
                SQLRunButton(sql: spot.sql, actions: stillThere) { model in
                    surface.links.sqlMenu = SQLBlockMenu(model: model, anchor: place.buttons, actions: actions)
                }
            }
            .frame(width: place.buttons.width, height: place.buttons.height, alignment: .trailing)
            .offset(x: place.buttons.minX, y: place.buttons.minY)
        }
    }

    /// The menu opens only while the screen still shows this SQL here: a scroll moves the text before the watch looks.
    private var stillThere: SQLBlockActions {
        SQLBlockActions(model: { surface.shows(spot) ? actions.model($0) : nil }, open: actions.open, run: actions.run,
                        makeBranch: actions.makeBranch, terminal: actions.terminal)
    }

    static func words(_ sql: String) -> String {
        let n = sql.components(separatedBy: "\n").count
        return "SQL · " + (n == 1 ? "1 line" : "\(n) lines") + " · Supabase"
    }
}
