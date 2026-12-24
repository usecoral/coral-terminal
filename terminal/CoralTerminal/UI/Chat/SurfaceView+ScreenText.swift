import AppKit
import GhosttyKit

extension SurfaceView {
    /// The text on screen now, top line to bottom (T5.1: Chat checks that Claude Code's prompt box is drawn before
    /// it sends). nil with no surface or when the read fails.
    func viewportText() -> String? { text(GHOSTTY_POINT_VIEWPORT) }

    /// What the terminal's program shows now, top line to bottom: its active screen, wherever the person scrolled to
    /// (a mod's screen read, docs/39 section 7.3; `ScreenReader` keeps the last lines of it). nil with no surface or
    /// when the read fails.
    ///
    /// Only the screen, no history above it. **Fact** (Ghostty at the pin, `src/apprt/embedded.zig`, `Point.pin`): an
    /// exact point's row is clamped to the screen's own rows (`@min(self.y, screen.pages.rows -| 1)`) for every tag,
    /// so `GHOSTTY_POINT_SCREEN` with a row offset reaches only the first rows of the scrollback, never the N rows
    /// above the screen; reading the whole scrollback (`GHOSTTY_POINT_SCREEN` corner to corner) would copy up to its
    /// 10 MB under the renderer's lock on every read. History needs an API Ghostty doesn't have yet.
    func activeText() -> String? { text(GHOSTTY_POINT_ACTIVE) }

    /// The cell the program's cursor is in, from the top left of its screen (`activeText`'s line and column while no
    /// line above it wraps). nil with no surface or grid.
    var cursorCell: (row: Int, column: Int)? {
        guard let surface else { return nil }
        let size = ghostty_surface_size(surface)
        // The middle of the cell across and its bottom edge down, in points; `height` is one cell's.
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        guard size.cell_width_px > 0, size.cell_height_px > 0, height > 0 else { return nil }
        // The scale the engine used, not a window's: with Chat showing, the terminal is in none.
        let cellWidth = Double(size.cell_width_px) * height / Double(size.cell_height_px)
        return (Int(((y - Self.gridInset.height) / height).rounded()) - 1,
                Int(((x - Self.gridInset.width) / cellWidth).rounded(.down)))
    }

    private func text(_ tag: ghostty_point_tag_e) -> String? {
        guard let surface else { return nil }
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
            rectangle: false)
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let bytes = text.text else { return "" }
        let buffer = UnsafeRawBufferPointer(start: bytes, count: Int(text.text_len))
        return String(decoding: buffer, as: UTF8.self)
    }
}
