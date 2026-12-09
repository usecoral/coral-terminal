// Draws the DMG window's background (Figma "Coral Terminal · First run" › 1 · Install window, New · Dark):
// a dark terminal screen with a faint dot grid, the app in a coral glow, three dot chevrons going dim → bright → coral
// toward Applications, and "drag to Applications" typed at the top left with the icon's two coral dots as its cursor.
//
//   swift terminal/tools/dmg/make-background.swift terminal/tools/dmg
//
// Writes background.png (660 × 400) and background@2x.png. The icon spots match release.sh: the app at {165, 200},
// Applications at {495, 200}, icons 128, names 13 pt. Finder draws the names in black in Light Mode and white in
// Dark, so each name sits on a plate of the grey that gives both the same contrast (about 4.5:1).
import AppKit

let size = CGSize(width: 660, height: 400)
let appCenter = CGPoint(x: 165, y: 200)
let applicationsCenter = CGPoint(x: 495, y: 200)
/// Where Finder draws a name under a 128 icon at 13 pt, measured on the shipped window.
let nameCenterY: CGFloat = 277

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let coral: UInt32 = 0xFF6F61

func draw(scale: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    let ns = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ns
    let c = ns.cgContext
    // Top-left origin, like the Figma frame and Finder's positions.
    c.translateBy(x: 0, y: size.height)
    c.scaleBy(x: 1, y: -1)

    // The screen: near black, a touch lighter at the top.
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let screen = CGGradient(colorsSpace: space, colors: [rgb(0x141416), rgb(0x0C0C0E)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(screen, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])

    // The faint dot grid, strongest along the path between the two icons.
    for y in stride(from: CGFloat(10), to: size.height, by: 12) {
        for x in stride(from: CGFloat(10), to: size.width, by: 12) {
            let dy = abs(y - appCenter.y) / 170
            let band = max(0, 1 - dy * dy)
            let alpha = 0.035 + 0.05 * band
            c.setFillColor(rgb(0xFFFFFF, alpha))
            c.fillEllipse(in: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5))
        }
    }

    // The coral glow the app sits in.
    let glow = CGGradient(colorsSpace: space, colors: [rgb(coral, 0.34), rgb(coral, 0.10), rgb(coral, 0)] as CFArray,
                          locations: [0, 0.45, 1])!
    c.drawRadialGradient(glow, startCenter: appCenter, startRadius: 0, endCenter: appCenter, endRadius: 200, options: [])

    // Three chevrons of the icon's prompt dots, dim → bright → coral, toward Applications.
    let unit: CGFloat = 11
    let prompt: [CGPoint] = [CGPoint(x: 0, y: -2), CGPoint(x: 1, y: -1), CGPoint(x: 2, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 2)]
    let dot: CGFloat = 7
    let chevrons: [(x: CGFloat, color: UInt32, alpha: CGFloat, glow: Bool)] = [
        (276, 0xFFFFFF, 0.22, false), (318, 0xFFFFFF, 0.5, false), (360, coral, 1, true),
    ]
    for chevron in chevrons {
        for p in prompt {
            let center = CGPoint(x: chevron.x + p.x * unit, y: appCenter.y + p.y * unit)
            if chevron.glow {
                let halo = CGGradient(colorsSpace: space, colors: [rgb(coral, 0.45), rgb(coral, 0)] as CFArray, locations: [0, 1])!
                c.drawRadialGradient(halo, startCenter: center, startRadius: 0, endCenter: center, endRadius: 11, options: [])
            }
            c.setFillColor(rgb(chevron.color, chevron.alpha))
            c.fillEllipse(in: CGRect(x: center.x - dot / 2, y: center.y - dot / 2, width: dot, height: dot))
        }
    }

    // "drag to Applications", typed at the top left: a small prompt chevron before it, the coral cursor after.
    let small: CGFloat = 3.2
    for p in prompt {
        c.setFillColor(rgb(0xFFFFFF, 0.75))
        c.fillEllipse(in: CGRect(x: 30 + p.x * 3.2 - small / 2, y: 46 + p.y * 3.2 - small / 2, width: small, height: small))
    }
    let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    let words = NSAttributedString(string: "drag to Applications",
                                   attributes: [.font: font, .foregroundColor: NSColor(cgColor: rgb(0xFFFFFF, 0.78))!])
    let line = CTLineCreateWithAttributedString(words)
    let wordsWidth = CTLineGetTypographicBounds(line, nil, nil, nil)
    c.saveGState()
    c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    c.textPosition = CGPoint(x: 44, y: 50.5)
    CTLineDraw(line, c)
    c.restoreGState()
    let cursorX = 44 + CGFloat(wordsWidth) + 9
    c.setFillColor(rgb(coral))
    c.fillEllipse(in: CGRect(x: cursorX - 3.5, y: 46 - 3.5, width: 7, height: 7))
    c.setFillColor(rgb(coral, 0.45))
    c.fillEllipse(in: CGRect(x: cursorX + 9 - 3.5, y: 46 - 3.5, width: 7, height: 7))

    // A plate under each name: #757579 gives black and white text the same contrast (4.6:1 each).
    for (center, width) in [(appCenter, CGFloat(120)), (applicationsCenter, CGFloat(104))] {
        let plate = CGRect(x: center.x - width / 2, y: nameCenterY - 10, width: width, height: 20)
        c.addPath(CGPath(roundedRect: plate, cornerWidth: 10, cornerHeight: 10, transform: nil))
        c.setFillColor(rgb(0x757579, 0.92))
        c.fillPath()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
for (scale, name) in [(CGFloat(1), "background.png"), (CGFloat(2), "background@2x.png")] {
    let png = draw(scale: scale).representation(using: .png, properties: [:])!
    try! png.write(to: folder.appending(path: name))
    print(folder.appending(path: name).path)
}
