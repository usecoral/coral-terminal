import Foundation
import GhosttyVt
import os
import TerminalKit

/// The host's own copy of a session's screen (T4.1): libghostty-vt, from the same Ghostty pin and patches as the app's
/// surfaces, parses every byte the shell prints, so a window that attaches gets a redraw of the screen, its scrollback
/// and its modes (keyboard protocol, mouse, bracketed paste, cursor, colors in use) instead of a raw replay of the
/// ring, which starts mid-sequence and misses any mode set before its oldest byte (cmux found the same, T0.8 saw it).
///
/// The gather thread feeds it right after each read, before posting the batch (`Gather`); the main queue resizes it
/// and formats it. One lock covers all three. Nothing it parses ever reaches the shell: queries (device attributes,
/// size reports) get no answer here, since the window's own surface answers them.
final class ScreenModel: @unchecked Sendable {
    /// What a redraw may carry of the scrollback. The window's own surface keeps its own (Ghostty's default is 10 MB).
    static let scrollbackLines = 10_000
    static let scrollbackBytes = 4 << 20
    /// The longest unfinished sequence a redraw or snapshot carries over (`continuation`). A longer one (a big OSC 52
    /// cut by the redraw) is dropped, and its tail prints as text in that one window.
    static let continuationBytes = 64 * 1024

    private let lock = OSAllocatedUnfairLock()
    private let terminal: GhosttyTerminal
    /// Bytes parsed so far, to line a redraw up with the ring (`Session.redraw`).
    private var parsed: UInt64
    /// T1.9: where the shell is between its OSC 133 marks. Written by the parser's callback, under `lock`.
    private let marks = PromptMarks()

    /// `skipped`: output printed before this model's first byte (a model that starts from what a ring still holds).
    init?(cols: UInt16, rows: UInt16, skipped: UInt64 = 0) {
        var made: GhosttyTerminal?
        guard ghostty_terminal_new(nil, &made, max(cols, 1), max(rows, 1)) == GHOSTTY_SUCCESS, let made else {
            return nil
        }
        terminal = made
        parsed = skipped
        Self.configure(terminal)
        // The parser calls back during `ghostty_terminal_vt_write`, under `lock`; `marks` lives as long as `terminal`.
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(marks).toOpaque())
        let mark: GhosttyTerminalSemanticPromptFn = { _, userdata, event in
            guard let userdata, let event else { return }
            Unmanaged<PromptMarks>.fromOpaque(userdata).takeUnretainedValue().note(event.pointee)
        }
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT, unsafeBitCast(mark, to: UnsafeRawPointer.self))
    }

    /// A model that starts as `screen` (a `redraw`) and stands for `parsed` bytes of output: the exec hand-off (L6)
    /// carries each session's model into the new binary this way. The redraw goes through the same parser as any
    /// shell output, so a state the new image can't trust (`ExecHandOff`) reaches nothing a shell couldn't.
    convenience init?(cols: UInt16, rows: UInt16, screen: [UInt8], parsed: UInt64) {
        self.init(cols: cols, rows: rows)
        screen.withUnsafeBytes { feed($0) }
        lock.withLockUnchecked { self.parsed = parsed }
    }

    /// The scrollback limits, and tracking of an unfinished sequence, which a redraw and a snapshot carry over. Set
    /// before any output: tracking turned on mid-sequence can't see the start.
    private static func configure(_ terminal: GhosttyTerminal) {
        var lines = scrollbackLines
        var bytes = scrollbackBytes
        var continuation = continuationBytes
        // The window's surface keeps its own images; here they would only grow the one process that owns every session.
        var images: UInt64 = 0
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &lines)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &bytes)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, &continuation)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, &images)
    }

    deinit { ghostty_terminal_free(terminal) }

    /// Parses output, in the order the shell printed it.
    func feed(_ bytes: UnsafeRawBufferPointer) {
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
        lock.withLockUnchecked {
            ghostty_terminal_vt_write(terminal, base.assumingMemoryBound(to: UInt8.self), bytes.count)
            parsed += UInt64(bytes.count)
        }
    }

    /// Whether the program has bracketed paste on (mode 2004) now; nil when the terminal can't say.
    func bracketedPaste() -> Bool? {
        lock.withLockUnchecked {
            var config = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2004, false), value: false)
            guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &config) == GHOSTTY_SUCCESS else { return nil }
            return config.value
        }
    }

    /// Follows the window, as its surface does: the primary screen reflows, the alternate one doesn't.
    func resize(_ size: WindowSize) {
        guard size.cols > 0, size.rows > 0 else { return }
        let cellWidth = UInt32(size.widthPx / size.cols), cellHeight = UInt32(size.heightPx / size.rows)
        lock.withLockUnchecked { _ = ghostty_terminal_resize(terminal, size.cols, size.rows, cellWidth, cellHeight) }
    }

    /// VT bytes that draw this screen into a fresh surface of the same size: the scrollback and screen, then the
    /// modes, scrolling region, tab stops, keyboard modes, cursor and its style, and last the start of any sequence
    /// the shell hasn't finished (a batch can end inside one), so the next output byte lands as it would have. Left
    /// out: the palette (the window's theme owns colors, and Ghostty would send the default one) and the folder (the
    /// host reports it on its own, and the formatter's OSC 7 carries a stray NUL). Nil if formatting failed. Returns
    /// with `parsed` at the same moment.
    func redraw() -> (bytes: [UInt8], parsed: UInt64)? {
        lock.withLockUnchecked {
            var screen = GhosttyFormatterScreenExtra()
            screen.size = MemoryLayout<GhosttyFormatterScreenExtra>.size
            screen.cursor = true
            screen.style = true
            screen.hyperlink = true
            screen.protection = true
            screen.kitty_keyboard = true
            screen.charsets = true
            var extra = GhosttyFormatterTerminalExtra()
            extra.size = MemoryLayout<GhosttyFormatterTerminalExtra>.size
            extra.palette = false
            extra.modes = true
            extra.scrolling_region = true
            extra.tabstops = true
            extra.pwd = false
            extra.keyboard = true
            extra.screen = screen
            var options = GhosttyFormatterTerminalOptions()
            options.size = MemoryLayout<GhosttyFormatterTerminalOptions>.size
            options.emit = GHOSTTY_FORMATTER_FORMAT_VT
            options.unwrap = false
            options.trim = false
            options.extra = extra
            options.selection = nil
            var formatter: GhosttyFormatter?
            guard ghostty_formatter_terminal_new(nil, &formatter, terminal, options) == GHOSTTY_SUCCESS, let formatter
            else { return nil }
            defer { ghostty_formatter_free(formatter) }
            let sink = Sink()
            guard sink.write({ ghostty_formatter_format(formatter, $0) }) else { return nil }
            if !sink.write({ ghostty_terminal_continuation_write(terminal, $0) }) {
                log.notice("A redraw left out an unfinished sequence over \(Self.continuationBytes) bytes")
            }
            return (sink.bytes, parsed)
        }
    }

    /// T1.9: the line typed at the shell's prompt, read from the cells the terminal tagged as input on the cursor's
    /// row. nil when the shell isn't at a prompt: no input mark since the last command started, or the alternate
    /// screen is up (a full-screen app).
    func typedLine() -> ShellLine? {
        lock.withLockUnchecked {
            guard marks.typing else { return nil }
            var screen = GHOSTTY_TERMINAL_SCREEN_PRIMARY
            var cols: UInt16 = 0, x: UInt16 = 0, y: UInt16 = 0
            guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen) == GHOSTTY_SUCCESS,
                  screen == GHOSTTY_TERMINAL_SCREEN_PRIMARY,
                  ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLS, &cols) == GHOSTTY_SUCCESS,
                  ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_X, &x) == GHOSTTY_SUCCESS,
                  ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y) == GHOSTTY_SUCCESS
            else { return nil }
            var cells: [TypedCell] = []
            cells.reserveCapacity(Int(cols))
            var wraps = false, continues = false
            var buffer = [UInt32](repeating: 0, count: 16)
            for column in 0..<cols {
                var point = GhosttyPoint()
                point.tag = GHOSTTY_POINT_TAG_ACTIVE
                point.value.coordinate = GhosttyPointCoordinate(x: column, y: UInt32(y))
                var ref = GhosttyGridRef()
                ref.size = MemoryLayout<GhosttyGridRef>.size
                guard ghostty_terminal_grid_ref(terminal, point, &ref) == GHOSTTY_SUCCESS else { return nil }
                if column == 0 {
                    var row = GhosttyRow()
                    if ghostty_grid_ref_row(&ref, &row) == GHOSTTY_SUCCESS {
                        var flag = false
                        if ghostty_row_get(row, GHOSTTY_ROW_DATA_WRAP, &flag) == GHOSTTY_SUCCESS { wraps = flag }
                        flag = false
                        if ghostty_row_get(row, GHOSTTY_ROW_DATA_WRAP_CONTINUATION, &flag) == GHOSTTY_SUCCESS { continues = flag }
                    }
                }
                var cell = GhosttyCell()
                guard ghostty_grid_ref_cell(&ref, &cell) == GHOSTTY_SUCCESS else { return nil }
                var semantic = GHOSTTY_CELL_SEMANTIC_OUTPUT
                var wide = GHOSTTY_CELL_WIDE_NARROW
                _ = ghostty_cell_get(cell, GHOSTTY_CELL_DATA_SEMANTIC_CONTENT, &semantic)
                _ = ghostty_cell_get(cell, GHOSTTY_CELL_DATA_WIDE, &wide)
                var count = 0
                if ghostty_grid_ref_graphemes(&ref, &buffer, buffer.count, &count) != GHOSTTY_SUCCESS { count = 0 }
                let text = String(String.UnicodeScalarView(buffer.prefix(count).compactMap(Unicode.Scalar.init)))
                cells.append(TypedCell(input: semantic == GHOSTTY_CELL_SEMANTIC_INPUT,
                                       spacer: wide == GHOSTTY_CELL_WIDE_SPACER_TAIL || wide == GHOSTTY_CELL_WIDE_SPACER_HEAD,
                                       text: text))
            }
            var line = TypedCell.line(cells, cursor: Int(x), prompt: marks.prompt, oneRow: !wraps && !continues)
            line.column = x
            line.row = y
            return line
        }
    }

    /// Collects what libghostty-vt writes.
    private final class Sink {
        var bytes: [UInt8] = []

        /// Runs `body` with a writer into `bytes`; true when it succeeded.
        func write(_ body: (GhosttyWriter) -> GhosttyResult) -> Bool {
            let writer = GhosttyWriter(
                write: { userdata, data, count in
                    guard let userdata else { return false }
                    guard let data, count > 0 else { return true }
                    Unmanaged<Sink>.fromOpaque(userdata).takeUnretainedValue().bytes
                        .append(contentsOf: UnsafeBufferPointer(start: data, count: count))
                    return true
                },
                userdata: Unmanaged.passUnretained(self).toOpaque())
            return withExtendedLifetime(self) { body(writer) } == GHOSTTY_SUCCESS
        }
    }
}

/// T1.9: the shell's place between its OSC 133 marks, as the parser reports them.
private final class PromptMarks {
    /// Counts primary prompts.
    var prompt: UInt32 = 0
    /// After the input mark (133;B) and before the command starts (133;C).
    var typing = false

    func note(_ event: GhosttyTerminalSemanticPrompt) {
        switch event.kind {
        case GHOSTTY_SEMANTIC_PROMPT_PROMPT_START:
            // A right prompt (zsh's RPROMPT, marked by our script) sits inside the input; it starts no new prompt.
            guard event.prompt_kind != GHOSTTY_SEMANTIC_PROMPT_PROMPT_RIGHT else { return }
            prompt &+= 1
            typing = false
        case GHOSTTY_SEMANTIC_PROMPT_INPUT_START:
            typing = true
        case GHOSTTY_SEMANTIC_PROMPT_OUTPUT_START, GHOSTTY_SEMANTIC_PROMPT_COMMAND_END:
            typing = false
        default:
            break
        }
    }
}
