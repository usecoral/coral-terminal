import AppKit
import SwiftUI
import XCTest
@testable import CoralTerminal

/// Plan F.5 (docs/36 §9.3): views draw with tokens only, and the tokens come in three sets: Light, Dark and
/// Increase Contrast.
@MainActor
final class ThemeTokensTests: XCTestCase {
    private static let ui = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("CoralTerminal/UI")

    private static let named = "white|black|red|green|blue|orange|yellow|gray|grey|purple|pink|cyan|mint|teal|indigo|brown"
    /// A color written in place: a named, system or semantic color, a hex or number literal, in SwiftUI, AppKit or
    /// Core Graphics, and a shadow left to its default black. `.clear` is no color, `weight: .black` is a font
    /// weight, and `?? .blue` is a group tint.
    private static let raw = [
        #"\b(Color|NSColor)\.("# + named + #"|primary|secondary|accentColor)\b"#,
        #"(?<!weight)([(\[:,={]|(?<!\?)\?|\breturn)\s*\.("# + named + #")\b"#,
        #"Color\((red|white|hue|\.sRGB|\.displayP3|hex|cgColor)\b|Color\((nsColor: *)?(\.|NSColor\.)"#,
        #"\bRGB\(hex:"#,
        #"NSColor\.(system\w+|\w+Color|lightGray|darkGray)\b"#,
        #"\.shadow\(radius:"#,
        #"NSColor\((srgbRed|red|white|calibratedRed|calibratedWhite|deviceRed|deviceWhite|displayP3Red|hue)\s*:\s*[0-9.]"#,
        #"CGColor\((srgbRed|red|gray)\s*:"#,
    ].joined(separator: "|")

    /// Every match names a color word, `Color`/`color`, `RGB(` or `shadow(radius`: lines without one skip the slow
    /// pattern (the whole scan ran past CI's 5-minute quiet limit).
    private static let words = named.split(separator: "|").map(String.init) + ["color", "rgb(", "shadow(radius"]

    static func rawColors(in text: String) -> [String] {
        TrustLayerTests.code(text).filter { line in
            let lower = line.lowercased()
            return words.contains { lower.contains($0) } && line.range(of: raw, options: .regularExpression) != nil
        }
    }

    func testNoRawColorsOutsideTheTheme() throws {
        let files = try XCTUnwrap(FileManager.default.enumerator(at: Self.ui, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 100)
        var found: [String] = []
        for file in files where !file.path.contains("/UI/Theme/") {
            let text = try String(contentsOf: file, encoding: .utf8)
            found += Self.rawColors(in: text).map { "\(file.lastPathComponent): \($0)" }
        }
        XCTAssertEqual(found, [], "colors come from Theme, AskStyle or Palette (UI/Theme)")
    }

    func testTheLintCatchesEachKind() {
        let caught = [
            ".fill(.white)", ".foregroundStyle(Color.black.opacity(0.8))", "LinearGradient(colors: [.clear, .black],",
            "onCoral ? .white : Theme.textPrimary", ".shadow(color: .black.opacity(0.2), radius: 1)",
            "Color(red: 1, green: 0, blue: 0)", "Color(rgb: RGB(hex: 0xFF8F84))", "Color(nsColor: .systemRed)",
            "NSColor.systemRed.withAlphaComponent(0.18)", "NSColor(srgbRed: 1, green: 0.4, blue: 0.4, alpha: 1)",
            "NSColor.white.withAlphaComponent(0.9).cgColor", "CGColor(red: 0, green: 0, blue: 0, alpha: 1)",
            ".foregroundStyle(Color.secondary)", "var tint: Color = .red", "var c: Color { .white }", "return .black",
            "Color(.systemRed)", "NSColor.separatorColor.setStroke()", "NSColor.controlBackgroundColor",
            ".shadow(radius: 4)",
        ]
        for line in caught { XCTAssertEqual(Self.rawColors(in: line).count, 1, line) }
        let passed = [
            ".fill(Theme.knob)", ".foregroundStyle(Theme.onCoral.opacity(0.85))", "Color.clear", ".fill(.clear)",
            ".font(.system(size: 9.5, weight: .black))", "Color(rgb: project.color)",
            "NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1).setFill()", "case .green: \"Green\"", "?? .blue",
            "/// a white (.white) knob", "Text(\".white\")",
        ]
        for line in passed { XCTAssertEqual(Self.rawColors(in: line), [], line) }
    }

    // MARK: Increase Contrast

    /// `color` as drawn in `appearance`, in sRGB.
    private func resolved(_ color: NSColor, _ appearance: NSAppearance.Name) -> NSColor {
        var out = color
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            out = color.usingColorSpace(.sRGB) ?? color
        }
        return out
    }

    /// WCAG contrast of `text` composited over `background`.
    private func ratio(_ text: Color, on background: NSColor, _ appearance: NSAppearance.Name) -> Double {
        let bg = resolved(background, appearance)
        let fg = resolved(NSColor(text), appearance)
        func channel(_ f: CGFloat, _ b: CGFloat) -> Double {
            let c = Double(f * fg.alphaComponent + b * (1 - fg.alphaComponent))
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
        let l1 = luminance(channel(fg.redComponent, bg.redComponent), channel(fg.greenComponent, bg.greenComponent),
                           channel(fg.blueComponent, bg.blueComponent))
        let l2 = luminance(channel(bg.redComponent, bg.redComponent), channel(bg.greenComponent, bg.greenComponent),
                           channel(bg.blueComponent, bg.blueComponent))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    /// `top` laid over `bottom`, as a dynamic color that resolves both in the appearance it is drawn in.
    private func over(_ top: NSColor, on bottom: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            var out = bottom
            appearance.performAsCurrentDrawingAppearance {
                guard let t = top.usingColorSpace(.sRGB), let b = bottom.usingColorSpace(.sRGB) else { return }
                let a = t.alphaComponent
                out = NSColor(srgbRed: t.redComponent * a + b.redComponent * (1 - a),
                              green: t.greenComponent * a + b.greenComponent * (1 - a),
                              blue: t.blueComponent * a + b.blueComponent * (1 - a), alpha: 1)
            }
            return out
        }
    }

    private func withContrast(_ on: Bool, _ body: () -> Void) {
        let was = (Theme.increaseContrast, Theme.contrastForced)
        Theme.increaseContrast = on
        Theme.contrastForced = true
        defer { (Theme.increaseContrast, Theme.contrastForced) = was }
        body()
    }

    func testTokensFollowTheAppearance() {
        let light = resolved(NSColor(Theme.textSecondary), .aqua)
        let dark = resolved(NSColor(Theme.textSecondary), .darkAqua)
        XCTAssertNotEqual(light, dark, "tokens resolve per appearance, so the checks below measure each set")
    }

    /// With Increase Contrast, text reads at 7:1 (WCAG AAA) and faint and status text at 4.5:1, in light and dark.
    func testIncreaseContrastMeetsItsRatios() {
        let canvas = NSColor(Theme.canvas)
        let checks: [(String, Color, NSColor, Double)] = [
            ("textPrimary", Theme.textPrimary, canvas, 7), ("textStrong", Theme.textStrong, canvas, 7),
            ("textSecondary", Theme.textSecondary, canvas, 7), ("reply", Theme.reply, canvas, 7),
            ("textTertiary", Theme.textTertiary, canvas, 4.5),
            ("textTertiary on chrome", Theme.textTertiary, Theme.chromeNS, 4.5),
            ("textTertiaryOnGlass", Theme.textTertiaryOnGlass, Theme.chromeNS, 4.5),
            ("coralText", Theme.coralText, canvas, 4.5), ("needsText", Theme.needsText, canvas, 4.5),
            ("workingText", Theme.workingText, canvas, 4.5), ("diffAdded", Theme.diffAdded, canvas, 4.5),
            ("failure", Theme.failure, canvas, 4.5),
            ("ask primary", AskStyle.primary, NSColor(AskStyle.canvas), 7),
            ("ask secondary", AskStyle.secondary, NSColor(AskStyle.canvas), 7),
            ("ask tertiary", AskStyle.tertiary, NSColor(AskStyle.canvas), 4.5),
        ]
        // Where text actually sits: cards, the ask card's amber wash over the canvas, the selected row.
        let card = NSColor(Theme.card)
        let askCard = over(NSColor(AskStyle.cardTop), on: NSColor(AskStyle.canvas))
        let selected = over(NSColor(Theme.selectedTop), on: Theme.chromeNS)
        let surfaces: [(String, Color, NSColor, Double)] = [
            ("textSecondary on card", Theme.textSecondary, card, 7), ("textTertiary on card", Theme.textTertiary, card, 4.5),
            ("needsText on card", Theme.needsText, card, 4.5),
            ("ask primary on its card", AskStyle.primary, askCard, 7),
            ("ask secondary on its card", AskStyle.secondary, askCard, 7),
            ("ask tertiary on its card", AskStyle.tertiary, askCard, 4.5),
            ("textTertiary on a selected row", Theme.textTertiary, selected, 4.5),
        ]
        withContrast(true) {
            for (name, text, background, minimum) in checks + surfaces {
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    let measured = ratio(text, on: background, appearance)
                    XCTAssertGreaterThanOrEqual(measured, minimum, "\(name) in \(appearance.rawValue): \(measured)")
                }
            }
        }
    }

    /// The set is a real step up: faint text that is decorative in the standard sets becomes readable.
    func testIncreaseContrastChangesTheSet() {
        let canvas = NSColor(Theme.canvas)
        var standard = 0.0
        var contrast = 0.0
        withContrast(false) { standard = ratio(Theme.textTertiary, on: canvas, .aqua) }
        withContrast(true) { contrast = ratio(Theme.textTertiary, on: canvas, .aqua) }
        XCTAssertLessThan(standard, 4.5)
        XCTAssertGreaterThan(contrast, standard * 2)
        withContrast(true) {
            XCTAssertEqual(resolved(NSColor(Theme.canvasHairline), .aqua).alphaComponent, 0.30, accuracy: 0.001)
            // A hairline that steps up on hover still steps.
            XCTAssertLessThan(resolved(NSColor(Theme.hairline(0.08)), .aqua).alphaComponent,
                              resolved(NSColor(Theme.hairline(0.16)), .aqua).alphaComponent)
            XCTAssertEqual(resolved(NSColor(Palette.Logo.claude), .aqua),
                           resolved(NSColor(Palette.Logo.claude), .darkAqua), "logos keep their colors")
        }
    }
}
