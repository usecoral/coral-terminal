import AppKit
import QuartzCore

/// T1.9: what a surface draws over its cursor for a suggestion (Figma AC2): the rest of the command in grey, from the
/// cursor's cell on, and the accept key's chip after it, which is a button (`SurfaceView` takes its click, AC2b).
/// Layers on the surface's own layer, like the secure-input badge: the surface is layer-hosting, so no subviews.
/// Nothing is drawn into the terminal itself.
@MainActor
final class SuggestionOverlay {
    /// The grey text fades in this fast; it leaves at once, so it never trails what is typed.
    static let fadeIn: CFTimeInterval = 0.1
    static let chipGap: CGFloat = 6

    let layer = CALayer()
    private let text = CATextLayer()
    private let chip = CALayer()
    private let chipText = CATextLayer()
    private(set) var shown: ShownSuggestion?
    /// Where the chip is, in the view's top-left coordinates, for clicks and its tooltip; nil while hidden.
    private(set) var chipRect: CGRect?

    init() {
        layer.zPosition = 9
        layer.isHidden = true
        text.alignmentMode = .left
        text.truncationMode = .none
        text.isWrapped = false
        chip.cornerRadius = 4
        chip.borderWidth = 1
        chipText.alignmentMode = .center
        layer.addSublayer(text)
        layer.addSublayer(chip)
        chip.addSublayer(chipText)
    }

    struct Place {
        /// The cursor cell, in the view's layer coordinates (origin bottom-left).
        var cell: CGRect
        /// The room to its right, up to the view's edge.
        var maxX: CGFloat
        var scale: CGFloat
        var font: NSFont
        var appearance: NSAppearance
    }

    /// Shows `suggestion` at `place`, fading in unless the same text only moved. `chipLabel`: the accept key.
    func show(_ suggestion: ShownSuggestion, at place: Place, chipLabel: String, viewHeight: CGFloat, reduceMotion: Bool) {
        let before: String? = shown.map { $0.typed + $0.rest }
        let whole: String = suggestion.typed + suggestion.rest
        let fresh = layer.isHidden || before != whole
        shown = suggestion
        var grey = CGColor.black, chipBorder = CGColor.black, chipFill = CGColor.black, chipInk = CGColor.black
        place.appearance.performAsCurrentDrawingAppearance {
            grey = Theme.textTertiaryNS.cgColor
            chipBorder = Theme.textTertiaryNS.withAlphaComponent(0.5).cgColor
            chipFill = Theme.textTertiaryNS.withAlphaComponent(0.12).cgColor
            chipInk = Theme.textSecondaryNS.cgColor
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Each character in its own cell: the kern makes the font's advance the cell's width.
        let advance = ("M" as NSString).size(withAttributes: [.font: place.font]).width
        let kern = place.cell.width - advance
        let attributed = NSAttributedString(string: suggestion.rest, attributes: [
            .font: place.font, .foregroundColor: grey, .kern: kern,
        ])
        let width = min(CGFloat(suggestion.rest.count) * place.cell.width, max(place.maxX - place.cell.minX, 0))
        let lineHeight = ceil(place.font.ascender - place.font.descender + place.font.leading)
        text.string = attributed
        text.contentsScale = place.scale
        text.frame = CGRect(x: place.cell.minX, y: place.cell.minY + (place.cell.height - lineHeight) / 2,
                            width: width, height: lineHeight)
        // The chip, when it fits after the text.
        let chipFont = NSFont.systemFont(ofSize: max(place.font.pointSize - 3, 9), weight: .medium)
        let label = NSAttributedString(string: chipLabel, attributes: [.font: chipFont, .foregroundColor: chipInk])
        let labelSize = label.size()
        let chipSize = CGSize(width: ceil(labelSize.width) + 10, height: min(place.cell.height - 2, ceil(labelSize.height) + 4))
        let chipX = place.cell.minX + width + Self.chipGap
        if chipX + chipSize.width <= place.maxX {
            chip.isHidden = false
            chip.frame = CGRect(x: chipX, y: place.cell.midY - chipSize.height / 2, width: chipSize.width, height: chipSize.height)
            chip.backgroundColor = chipFill
            chip.borderColor = chipBorder
            chip.borderWidth = 1 / place.scale
            chipText.string = label
            chipText.contentsScale = place.scale
            chipText.frame = CGRect(x: 0, y: (chipSize.height - labelSize.height) / 2, width: chipSize.width, height: labelSize.height)
            chipRect = CGRect(x: chip.frame.minX, y: viewHeight - chip.frame.maxY, width: chip.frame.width, height: chip.frame.height)
        } else {
            chip.isHidden = true
            chipRect = nil
        }
        layer.isHidden = false
        CATransaction.commit()
        if fresh {
            layer.removeAnimation(forKey: "in")
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = Self.fadeIn
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: "in")
            if !reduceMotion {
                // A 2 pt drift toward its place, under the fade.
                let drift = CABasicAnimation(keyPath: "transform.translation.x")
                drift.fromValue = -2
                drift.toValue = 0
                drift.duration = Self.fadeIn
                drift.timingFunction = CAMediaTimingFunction(name: .easeOut)
                text.add(drift, forKey: "in")
            }
        }
    }

    /// Hides it at once: typing on must never see a stale ending.
    func hide() {
        guard !layer.isHidden || shown != nil else { return }
        shown = nil
        chipRect = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.isHidden = true
        layer.removeAllAnimations()
        CATransaction.commit()
    }

    /// The chip pressed while its menu is open.
    func setPressed(_ pressed: Bool, appearance: NSAppearance) {
        appearance.performAsCurrentDrawingAppearance {
            chip.backgroundColor = Theme.textTertiaryNS.withAlphaComponent(pressed ? 0.3 : 0.12).cgColor
        }
    }
}
