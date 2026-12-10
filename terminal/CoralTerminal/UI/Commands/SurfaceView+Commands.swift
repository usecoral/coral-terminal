import AppKit

extension SurfaceView {
    /// The screen row's text under the pointer of the event being handled (a right-click), for Save command….
    func rowTextUnderPointer() -> String? {
        guard let event = NSApp.currentEvent, event.window === window, let grid else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        let fromTop = bounds.height - point.y
        let row = Int(((fromTop - Self.gridInset.height) / grid.cell.height).rounded(.down))
        return rowText(row)
    }
}
