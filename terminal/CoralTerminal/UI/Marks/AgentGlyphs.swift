import CoralKit
import SwiftUI

/// The agents' own icons, as their makers publish them for lists of agents: the Agent Client Protocol registry
/// (github.com/agentclientprotocol/registry, 16×16, one color). The shapes are never redrawn or changed here;
/// to update one, copy its path data from the registry again. Terminal's mark is Coral's own.
enum AgentGlyphs {
    /// One icon: its path in a square viewBox of side `box`, filled, or stroked when `lineWidth` is set.
    struct Glyph {
        let path: Path
        let box: CGFloat
        var eoFill = false
        var lineWidth: CGFloat?
    }

    /// Parsed once: every mark draws its icon on each redraw.
    static let claude = Glyph(path: Path(SVGPath.parse(claudeData)), box: 1200)
    static let codex = Glyph(path: Path(SVGPath.parse(codexData)), box: 24)
    static let copilot = Glyph(path: Path(SVGPath.parse(copilotData.joined(separator: " "))), box: 16, eoFill: true)
    static let openCode = Glyph(path: Path(SVGPath.parse(openCodeData)), box: 16, eoFill: true)
    /// Terminal's mark, Coral's own (Figma "Agent marks · T2.7 · options", B): a rounded terminal window with
    /// a prompt inside it (a chevron and a short cursor line), stroked.
    static let shell: Glyph = {
        var p = Path(roundedRect: CGRect(x: 1.75, y: 2.75, width: 12.5, height: 10.5), cornerRadius: 2.5)
        p.move(to: CGPoint(x: 4.75, y: 6.5))
        p.addLine(to: CGPoint(x: 6.75, y: 8.25))
        p.addLine(to: CGPoint(x: 4.75, y: 10))
        p.move(to: CGPoint(x: 8.75, y: 10))
        p.addLine(to: CGPoint(x: 11.25, y: 10))
        return Glyph(path: p, box: 16, lineWidth: 1.5)
    }()

    /// Antigravity: its own arch (`AntigravityLogo`, shared with the notch and the phone), filled with its colors
    /// by `AntigravityFill`, since its color is the gradient itself.
    static let antigravity = Glyph(path: Path(AntigravityLogo.path), box: AntigravityLogo.box)

    /// pi: its own mark (pi.dev's favicon and press-kit badge, viewBox 560), one color with the theme like Codex's.
    static let pi = Glyph(path: Path(SVGPath.parse(piData)), box: 560)

    static func glyph(_ kind: AgentKind) -> Glyph {
        switch kind {
        case .claudeCode: claude
        case .codex: codex
        case .copilot: copilot
        case .openCode: openCode
        case .antigravity: antigravity
        case .pi: pi
        case .shell: shell
        }
    }

    /// The registry's path data. Internal so the tests can check each parses inside its viewBox.
    /// Claude (`claude-acp.svg`, viewBox 1200).
    static let claudeData = "M 233.959793 800.214905 L 468.644287 668.536987 L 472.590637 657.100647 L 468.644287 650.738403 L 457.208069 650.738403 L 417.986633 648.322144 L 283.892639 644.69812 L 167.597321 639.865845 L 54.926208 633.825623 L 26.577238 627.785339 L 3.3e-05 592.751709 L 2.73832 575.27533 L 26.577238 559.248352 L 60.724873 562.228149 L 136.187973 567.382629 L 249.422867 575.194763 L 331.570496 580.026978 L 453.261841 592.671082 L 472.590637 592.671082 L 475.328857 584.859009 L 468.724915 580.026978 L 463.570557 575.194763 L 346.389313 495.785217 L 219.543671 411.865906 L 153.100723 363.543762 L 117.181267 339.060425 L 99.060455 316.107361 L 91.248367 266.01355 L 123.865784 230.093994 L 167.677887 233.073853 L 178.872513 236.053772 L 223.248367 270.201477 L 318.040283 343.570496 L 441.825592 434.738342 L 459.946411 449.798706 L 467.194672 444.64447 L 468.080597 441.020203 L 459.946411 427.409485 L 392.617493 305.718323 L 320.778564 181.932983 L 288.80542 130.630859 L 280.348999 99.865845 C 277.369171 87.221436 275.194641 76.590698 275.194641 63.624268 L 312.322174 13.20813 L 332.8591 6.604126 L 382.389313 13.20813 L 403.248352 31.328979 L 434.013519 101.71814 L 483.865753 212.537048 L 561.181274 363.221497 L 583.812134 407.919434 L 595.892639 449.315491 L 600.40271 461.959839 L 608.214783 461.959839 L 608.214783 454.711609 L 614.577271 369.825623 L 626.335632 265.61084 L 637.771851 131.516846 L 641.718201 93.745117 L 660.402832 48.483276 L 697.530334 24.000122 L 726.52356 37.852417 L 750.362549 72 L 747.060486 94.067139 L 732.886047 186.201416 L 705.100708 330.52356 L 686.979919 427.167847 L 697.530334 427.167847 L 709.61084 415.087341 L 758.496704 350.174561 L 840.644348 247.490051 L 876.885925 206.738342 L 919.167847 161.71814 L 946.308838 140.29541 L 997.61084 140.29541 L 1035.38269 196.429626 L 1018.469849 254.416199 L 965.637634 321.422852 L 921.825562 378.201538 L 859.006714 462.765259 L 819.785278 530.41626 L 823.409424 535.812073 L 832.75177 534.92627 L 974.657776 504.724915 L 1051.328979 490.872559 L 1142.818848 475.167786 L 1184.214844 494.496582 L 1188.724854 514.147644 L 1172.456421 554.335693 L 1074.604126 578.496765 L 959.838989 601.449829 L 788.939636 641.879272 L 786.845764 643.409485 L 789.261841 646.389343 L 866.255127 653.637634 L 899.194702 655.409424 L 979.812134 655.409424 L 1129.932861 666.604187 L 1169.154419 692.537109 L 1192.671265 724.268677 L 1188.724854 748.429688 L 1128.322144 779.194641 L 1046.818848 759.865845 L 856.590759 714.604126 L 791.355774 698.335754 L 782.335693 698.335754 L 782.335693 703.731567 L 836.69812 756.885986 L 936.322205 846.845581 L 1061.073975 962.81897 L 1067.436279 991.490112 L 1051.409424 1014.120911 L 1034.496704 1011.704712 L 924.885986 929.234924 L 882.604126 892.107544 L 786.845764 811.48999 L 780.483276 811.48999 L 780.483276 819.946289 L 802.550415 852.241699 L 919.087341 1027.409424 L 925.127625 1081.127686 L 916.671204 1098.604126 L 886.469849 1109.154419 L 853.288696 1103.114136 L 785.073914 1007.355835 L 714.684631 899.516785 L 657.906067 802.872498 L 650.979858 806.81897 L 617.476624 1167.704834 L 601.771851 1186.147705 L 565.530212 1200 L 535.328857 1177.046997 L 519.302124 1139.919556 L 535.328857 1066.550537 L 554.657776 970.792053 L 570.362488 894.68457 L 584.536926 800.134277 L 592.993347 768.724976 L 592.429626 766.630859 L 585.503479 767.516968 L 514.22821 865.369263 L 405.825531 1011.865906 L 320.053711 1103.677979 L 299.516815 1111.812256 L 263.919525 1093.369263 L 267.221497 1060.429688 L 287.114136 1031.114136 L 405.825531 880.107361 L 477.422913 786.52356 L 523.651062 732.483276 L 523.328918 724.671265 L 520.590698 724.671265 L 205.288605 929.395935 L 149.154434 936.644409 L 124.993355 914.01355 L 127.973183 876.885986 L 139.409409 864.80542 L 234.201385 799.570435 L 233.879227 799.8927 Z"

    /// Codex (`codex-acp.svg`, viewBox 24).
    static let codexData = "M22.282 9.821a5.985 5.985 0 0 0-.516-4.91 6.046 6.046 0 0 0-6.51-2.9A6.065 6.065 0 0 0 4.981 4.18a5.985 5.985 0 0 0-3.998 2.9 6.046 6.046 0 0 0 .743 7.097 5.98 5.98 0 0 0 .51 4.911 6.051 6.051 0 0 0 6.515 2.9A5.985 5.985 0 0 0 13.26 24a6.056 6.056 0 0 0 5.772-4.206 5.99 5.99 0 0 0 3.997-2.9 6.056 6.056 0 0 0-.747-7.073zM13.26 22.43a4.476 4.476 0 0 1-2.876-1.04l.141-.081 4.779-2.758a.795.795 0 0 0 .392-.681v-6.737l2.02 1.168a.071.071 0 0 1 .038.052v5.583a4.504 4.504 0 0 1-4.494 4.494zM3.6 18.304a4.47 4.47 0 0 1-.535-3.014l.142.085 4.783 2.759a.771.771 0 0 0 .78 0l5.843-3.369v2.332a.08.08 0 0 1-.033.062L9.74 19.95a4.5 4.5 0 0 1-6.14-1.646zM2.34 7.896a4.485 4.485 0 0 1 2.366-1.973V11.6a.766.766 0 0 0 .388.676l5.815 3.355-2.02 1.168a.076.076 0 0 1-.071 0l-4.83-2.786A4.504 4.504 0 0 1 2.34 7.872zm16.597 3.855l-5.833-3.387L15.119 7.2a.076.076 0 0 1 .071 0l4.83 2.791a4.494 4.494 0 0 1-.676 8.105v-5.678a.79.79 0 0 0-.407-.667zm2.01-3.023l-.141-.085-4.774-2.782a.776.776 0 0 0-.785 0L9.409 9.23V6.897a.066.066 0 0 1 .028-.061l4.83-2.787a4.5 4.5 0 0 1 6.68 4.66zm-12.64 4.135l-2.02-1.164a.08.08 0 0 1-.038-.057V6.075a4.5 4.5 0 0 1 7.375-3.453l-.142.08L8.704 5.46a.795.795 0 0 0-.393.681zm1.097-2.365l2.602-1.5 2.607 1.5v2.999l-2.597 1.5-2.607-1.5z"

    /// GitHub Copilot (`github-copilot-cli.svg`, viewBox 16): the head (even-odd), then the two eyes.
    static let copilotData = [
        "M7.99816 14.2779C12.0678 14.2779 14.9997 11.6274 14.9997 10.9574V9.3189C14.939 8.77306 14.4165 7.82349 13.6074 7.48636C13.5959 7.42498 13.5859 7.36153 13.5756 7.29542C13.5506 7.13548 13.5231 6.95977 13.4649 6.75954C13.6409 6.31508 13.6873 5.81187 13.6873 5.31135C13.6873 4.54947 13.5757 3.76321 13.0811 3.13712C12.5745 2.4959 11.7737 2.15372 10.6972 2.03411C9.64215 1.91688 8.71828 2.06409 8.12157 2.70342C8.07827 2.74981 8.0345 2.79812 7.99655 2.84746C7.95861 2.79812 7.91805 2.74981 7.87475 2.70342C7.27804 2.06409 6.35416 1.91688 5.29908 2.03411C4.22263 2.15372 3.42181 2.4959 2.91521 3.13712C2.42057 3.76321 2.30905 4.54947 2.30905 5.31135C2.30905 5.81187 2.35539 6.31508 2.53142 6.75954C2.47323 6.95977 2.44574 7.13542 2.42072 7.29536C2.41037 7.3615 2.40044 7.42496 2.38893 7.48636C1.57983 7.82349 1.05728 8.77306 0.996582 9.3189V10.9574C0.996582 11.6274 3.92849 14.2779 7.99816 14.2779ZM10.5523 3.33859C9.63863 3.23707 9.25001 3.41798 9.0811 3.59896C8.90273 3.79007 8.76738 4.19254 8.86971 5.0112C8.94909 5.64627 9.13423 6.08757 9.41018 6.36929C9.67188 6.63645 10.0966 6.8426 10.8435 6.8426C11.6506 6.8426 11.9631 6.66867 12.1051 6.51046C12.2619 6.33577 12.3748 6.00462 12.3748 5.31135C12.3748 4.64141 12.2675 4.22455 12.0513 3.95077C11.8469 3.69214 11.4446 3.43773 10.5523 3.33859ZM6.91639 3.59896C6.74748 3.41798 6.35886 3.23707 5.44518 3.33859C4.55289 3.43773 4.15058 3.69214 3.94624 3.95077C3.72994 4.22455 3.62271 4.64141 3.62271 5.31135C3.62271 6.00462 3.73563 6.33577 3.89239 6.51046C4.03436 6.66867 4.34693 6.8426 5.15396 6.8426C5.90092 6.8426 6.32561 6.63645 6.58731 6.36929C6.86326 6.08757 7.0484 5.64627 7.12778 5.0112C7.23011 4.19254 7.09476 3.79007 6.91639 3.59896ZM7.99818 12.9788C9.99307 12.9788 12.0088 12.0076 12.3748 11.7248V8.00133L12.3546 7.90026C11.9257 8.08369 11.4142 8.1551 10.8435 8.1551C9.84049 8.1551 9.04148 7.86851 8.47257 7.28773C8.28092 7.09208 8.12536 6.87308 7.99978 6.6378C7.8742 6.87308 7.71544 7.09208 7.52378 7.28773C6.95488 7.86851 6.15587 8.1551 5.15283 8.1551C4.58212 8.1551 4.07068 8.08369 3.6418 7.90026L3.62158 8.00133V11.7248C3.98755 12.0076 6.00329 12.9788 7.99818 12.9788Z",
        "M6.46854 9.0301C6.83097 9.0301 7.12479 9.32391 7.12479 9.68635V10.9988C7.12479 11.3613 6.83097 11.6551 6.46854 11.6551C6.1061 11.6551 5.81229 11.3613 5.81229 10.9988V9.68635C5.81229 9.32391 6.1061 9.0301 6.46854 9.0301Z",
        "M10.1873 9.68635C10.1873 9.32391 9.89347 9.0301 9.53104 9.0301C9.1686 9.0301 8.87479 9.32391 8.87479 9.68635V10.9988C8.87479 11.3613 9.1686 11.6551 9.53104 11.6551C9.89347 11.6551 10.1873 11.3613 10.1873 10.9988V9.68635Z",
    ]

    /// pi (pi.dev's `favicon.svg`, viewBox 560): the blocky π, three filled shapes.
    static let piData = "M420 280H280V140H0V0H420V280Z M560 560H420V280H560V560Z M140 560H0V140H140V280H280V420H140V560Z"

    /// OpenCode (`opencode.svg`, viewBox 16, even-odd).
    static let openCodeData = "M13 14H3V2H13V14ZM10.5 4.4H5.5V11.6H10.5V4.4Z"
}

/// The Antigravity glyph filled with its colors, scaled into the view's frame.
struct AntigravityFill: View {
    private typealias L = AntigravityLogo
    private static func color(_ rgb: UInt32) -> Color { Palette.Logo.antigravity(rgb) }
    private static let wheel = Gradient(stops: L.hues.map { .init(color: color($0.rgb), location: $0.degrees / 360) })
    private static let fade = Gradient(stops: L.fade.map { .init(color: Theme.mask.opacity($0.opacity), location: $0.location) })
    private static let path = Path(L.path)

    var body: some View {
        Canvas { ctx, size in
            guard size.width > 0 else { return }
            let k = size.width / L.box
            ctx.scaleBy(x: k, y: k)
            ctx.clip(to: Self.path)
            let all = Path(CGRect(x: 0, y: 0, width: L.box, height: L.box))
            ctx.fill(all, with: .color(Self.color(L.blue)))
            ctx.drawLayer { layer in
                layer.clipToLayer { mask in
                    mask.fill(all, with: .radialGradient(Self.fade, center: L.center, startRadius: 0, endRadius: L.radius))
                }
                layer.fill(all, with: .conicGradient(Self.wheel, center: L.center))
            }
        }
        .accessibilityHidden(true)
    }
}

// Ported from app/Coral/Island/AgentIcon.swift.
/// Draws `path` (authored in a `box`×`box` viewBox) scaled into the view's frame. The line width scales too.
struct ViewBoxStroke: View {
    let path: Path
    var box: CGFloat = 24
    let lineWidth: CGFloat
    var cap: CGLineCap = .round
    var join: CGLineJoin = .round
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            guard box > 0, size.width > 0 else { return }
            let k = size.width / box
            let scaled = path.applying(CGAffineTransform(scaleX: k, y: k))
            ctx.stroke(scaled, with: .color(color),
                       style: StrokeStyle(lineWidth: lineWidth * k, lineCap: cap, lineJoin: join))
        }
    }
}

// Ported from app/Coral/Island/AgentIcon.swift.
/// Fills a path drawn in a square viewBox (`origin`, `box`) into the view's frame.
struct ViewBoxFill: View {
    let path: Path
    var origin: CGPoint = .zero
    let box: CGFloat
    var eoFill = false
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            guard box > 0, size.width > 0 else { return }
            let k = size.width / box
            let t = CGAffineTransform(translationX: -origin.x, y: -origin.y)
                .concatenating(CGAffineTransform(scaleX: k, y: k))
            ctx.fill(path.applying(t), with: .color(color), style: FillStyle(eoFill: eoFill))
        }
    }
}

/// The agent's icon without any status decoration (Figma "Agent marks · T2.7 · options", B): the maker's own
/// icon in the maker's own color. Claude's is orange; Antigravity's is its gradient; Codex, Copilot, OpenCode and pi
/// are black or white with the theme, the only colors their makers allow. No disc sits behind it.
struct AgentGlyph: View {
    let kind: AgentKind
    let size: CGFloat

    var body: some View {
        let size = max(0, size)
        let glyph = AgentGlyphs.glyph(kind)
        let color = kind == .claudeCode ? Palette.Logo.claude : Theme.textPrimary
        Group {
            if kind == .antigravity {
                AntigravityFill()
            } else if let lineWidth = glyph.lineWidth {
                ViewBoxStroke(path: glyph.path, box: glyph.box, lineWidth: lineWidth, color: color)
            } else {
                ViewBoxFill(path: glyph.path, box: glyph.box, eoFill: glyph.eoFill, color: color)
            }
        }
        .frame(width: size, height: size)
    }
}
