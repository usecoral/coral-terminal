import CoreGraphics
import Foundation

/// The phones the preview can be (T5.21, Figma LP11): each one's screen in CSS pixels, how its body looks, and the
/// browser it says it is, so a site serves its phone version. Coral draws a generic body; no maker's artwork.
struct PreviewDevice: Equatable, Sendable {
    enum Camera: Sendable { case island, hole, none }

    let name: String
    /// The screen, upright, in CSS pixels.
    let screen: CGSize
    /// The bar above the page (time, signal) and below it (the home bar), upright, in CSS pixels.
    let statusBar: CGFloat
    let homeBar: CGFloat
    /// An old iPhone's forehead and chin (the home button), upright; 0 for an all-screen phone.
    let chin: CGFloat
    let corner: CGFloat
    let camera: Camera
    let userAgent: String

    static let iOS = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"

    static let iPhone16Pro = PreviewDevice(name: "iPhone 16 Pro", screen: CGSize(width: 402, height: 874), statusBar: 54, homeBar: 34,
                                           chin: 0, corner: 55, camera: .island, userAgent: iOS)
    static let iPhoneSE = PreviewDevice(name: "iPhone SE", screen: CGSize(width: 375, height: 667), statusBar: 20, homeBar: 0,
                                        chin: 64, corner: 0, camera: .none, userAgent: iOS)
    static let pixel9 = PreviewDevice(name: "Pixel 9", screen: CGSize(width: 412, height: 915), statusBar: 32, homeBar: 24,
                                      chin: 0, corner: 44, camera: .hole,
                                      userAgent: "Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36")
    static let galaxyS24 = PreviewDevice(name: "Galaxy S24", screen: CGSize(width: 360, height: 780), statusBar: 30, homeBar: 22,
                                         chin: 0, corner: 38, camera: .hole,
                                         userAgent: "Mozilla/5.0 (Linux; Android 14; SM-S921B) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36")

    /// "402 × 874".
    var size: String { "\(Int(screen.width)) × \(Int(screen.height))" }
}

/// Where the page and the phone around it sit in the preview's page area, and at what zoom. Pure, so tests read it.
struct PreviewLayout: Equatable {
    /// The web view's frame in the page area, in points.
    var web: CGRect
    /// The page's zoom: CSS pixels to points.
    var zoom: CGFloat
    /// The phone's body and screen, when one is drawn.
    var body: CGRect?
    var screen: CGRect?
    /// Points per CSS pixel of the phone (the body's scale); 1 when there is no phone.
    var scale: CGFloat = 1

    static let zero = PreviewLayout(web: .zero, zoom: 1)

    /// The bezel around a phone's screen, in CSS pixels.
    static let bezel: CGFloat = 12
    /// Room kept around a phone in the pane.
    static let margin: CGFloat = 20

    static func make(_ zoom: PreviewModel.Zoom, rotated: Bool, showPhone: Bool, area: CGSize) -> PreviewLayout {
        guard area.width > 0, area.height > 0 else { return .zero }
        guard let device = zoom.device else {
            // Desktop sizes: the page's width, centered, the pane's full height.
            let design = zoom.design
            let width = zoom == .tablet ? min(area.width, design ?? area.width) : area.width
            let fitted = design.map { PreviewPolicy.zoom(width: width, design: $0) } ?? 1
            let pageZoom = zoom == .fit || width < (design ?? 0) ? fitted : 1
            return PreviewLayout(web: CGRect(x: (area.width - width) / 2, y: 0, width: width, height: area.height), zoom: pageZoom)
        }
        // A phone: its whole body fitted into the pane (never bigger than life), the page in the screen between the
        // status bar and the home bar.
        let frame = showPhone ? bezel : 0
        let upright = CGSize(width: device.screen.width + frame * 2, height: device.screen.height + frame * 2 + (showPhone ? device.chin * 2 : 0))
        let outer = rotated ? CGSize(width: upright.height, height: upright.width) : upright
        let scale = max(0.2, min(1, (area.width - margin * 2) / outer.width, (area.height - margin * 2) / outer.height))
        let bodyRect = CGRect(x: (area.width - outer.width * scale) / 2, y: (area.height - outer.height * scale) / 2,
                              width: outer.width * scale, height: outer.height * scale)
        let screenSize = rotated ? CGSize(width: device.screen.height, height: device.screen.width) : device.screen
        let inset = frame + (showPhone ? device.chin : 0)
        let screenRect = CGRect(x: bodyRect.minX + (rotated ? inset : frame) * scale, y: bodyRect.minY + (rotated ? frame : inset) * scale,
                                width: screenSize.width * scale, height: screenSize.height * scale)
        // Upright, the bars take the top and bottom; on its side, the status bar is gone (as on a phone) and the home
        // bar keeps the bottom.
        let top: CGFloat = rotated ? 0 : device.statusBar
        let bottom = device.homeBar
        let web = CGRect(x: screenRect.minX, y: screenRect.minY + top * scale,
                         width: screenRect.width, height: max(1, screenRect.height - (top + bottom) * scale))
        return PreviewLayout(web: web, zoom: scale, body: showPhone ? bodyRect : nil, screen: screenRect, scale: scale)
    }
}
