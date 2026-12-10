import CoralParts
import CoreGraphics
import Foundation
import ImageIO

// Fuzzes `PartSVG` as a command-line tool (V1.4), never inside the app's test host: there a trap raises a crash
// alert on the person's screen.
//
//   coral-svg-fuzz fuzz <folder of .svg seeds> [seconds] [seed] [out folder]
//     Mutates the seeds (bytes, tokens SVG and XML care about, splices, cuts) and reads and draws each one. The input
//     being read is written to <out>/current.svg first, so a crash leaves it behind. Exits 1 if any input takes over
//     a second, and keeps it as <out>/slow-N.svg.
//   coral-svg-fuzz render <file.svg> <out.png>
//     Draws a picture in Light (black ink on white) and Dark (white ink on black), side by side.

struct SplitMix {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ n: Int) -> Int { n <= 1 ? 0 : Int(next() % UInt64(n)) }
}

let tokens: [String] = [
    "<g>", "</g>", "<g/>", "<svg>", "</svg>", "<!--", "-->", "<?xml version=\"1.0\"?>", "<!DOCTYPE svg>", "<![CDATA[",
    "&", "&amp;", "&#x41;", "&#0;", "&#x110000;", "&lol;", "\"", "'", "<", ">", "/>", "=",
    "<path d=\"", "M", "m", "L", "C", "S", "Q", "T", "A", "a", "Z", "z", "H", "V", " 0 01 ", "e999", "-1e7", "1e-320", ".", "-.5",
    "NaN", "inf", " 1 ", ",", "%", "px", "mm",
    "url(#a)", "url(https://x)", "url(", " href=\"#a\"", " xlink:href=\"#b\"", " href=\"file:///etc/passwd\"",
    "<linearGradient id=\"a\" href=\"#a\">", "<radialGradient id=\"b\" href=\"#a\" r=\"0\">", "<stop offset=\"2\" stop-color=\"currentColor\"/>",
    "</linearGradient>", "<clipPath id=\"a\">", "</clipPath>", " clip-path=\"url(#a)\"", " fill=\"url(#a) red\"",
    " transform=\"rotate(45 1 1) scale(0 1e7) skewX(90)\"", " transform=\"matrix(1e7 0 0 1e7 1e7 1e7)\"",
    " opacity=\".5\"", " stroke-dasharray=\"0.0001 0\"", " stroke-width=\"1e7\"", " viewBox=\"0 0 0 0\"", " viewBox=\"-1e7 -1e7 1e-9 1e-9\"",
    " width=\"4096\"", " height=\"1e-9\"", " preserveAspectRatio=\"none\"", " style=\"fill:hsl(400deg 200% -5%)\"",
    "<rect width=\"1e7\" height=\"1e7\" rx=\"-1\"/>", "<circle r=\"1e7\"/>", "<polygon points=\"0 0 1\"/>", "<script>", "onload=\"x\"",
]

/// What goes inside a value: numbers, path commands, colors, transforms, references.
let valueTokens: [String] = [
    " 1e7", " -1e7", "-", ".5.5", "1e-300", " 0", "A1 1 0 1 1 5 5", "a0 0 0 0 0 0 0", "Q", "T1 1", "S", "C1", "Z M", "NaN",
    "url(#a)", "url(#b)", "url(#zz)", "%", "rotate(", "rotate(1e7)", "scale(0)", "scale(-1 1e-9)", "skewY(90)", "matrix(0 0 0 0 0 0)",
    ")", "#fff", "#ffff", "#zzz", "currentColor", "none", "rgb(", "rgb(1e7,-1,%)", "hsl(", "hsl(-1e7 1e7% 50%)", ", ,", "0 0", "e",
    "evenodd", "round", "inherit", ";", ":", "fill:", "stroke:url(#a)", "objectBoundingBox", "userSpaceOnUse", "xMaxYMin slice",
]
/// Whole elements, put between two others.
let elementTokens: [String] = [
    "<rect width=\"5\" height=\"5\" fill=\"url(#a)\" stroke=\"url(#b)\" stroke-width=\"3\"/>",
    "<g opacity=\".3\" clip-path=\"url(#c)\"><circle r=\"9\" fill=\"currentColor\"/></g>",
    "<clipPath id=\"c\" transform=\"scale(2)\"><rect width=\"4\" height=\"4\"/><circle r=\"3\" clip-rule=\"evenodd\"/></clipPath>",
    "<linearGradient id=\"a\" x1=\"0\" x2=\"1\" gradientTransform=\"rotate(30)\"><stop offset=\"0\" stop-color=\"red\"/><stop offset=\"1\" stop-color=\"currentColor\" stop-opacity=\".4\"/></linearGradient>",
    "<radialGradient id=\"b\" href=\"#a\" gradientUnits=\"userSpaceOnUse\" r=\"0\" fx=\"1e7\"/>",
    "<path d=\"M0 0 A 1e7 1 45 1 0 1e-7 0 Z\" stroke=\"red\" stroke-dasharray=\"1 0 1\"/>",
    "<polyline points=\"0 0 1e7 1e7 -1e7 0\" stroke=\"blue\" stroke-width=\"1e7\" stroke-linejoin=\"miter\" stroke-miterlimit=\"1e7\"/>",
    "<ellipse rx=\"5\" ry=\"0\" fill=\"#123\"/>", "<g transform=\"scale(1e-9)\" display=\"none\"><rect width=\"9\" height=\"9\"/></g>",
    "<defs><g id=\"a\"/></defs>", "<title>&amp;</title>",
]

/// A mutation that keeps the XML well formed, so the builder and the drawing are reached.
func gentle(_ input: [UInt8], random: inout SplitMix) -> [UInt8] {
    var bytes = input
    for _ in 0..<(1 + random.below(4)) {
        if random.below(3) == 0 {
            let ends = bytes.indices.filter { bytes[$0] == UInt8(ascii: ">") && $0 > 0 && bytes[$0 - 1] != UInt8(ascii: "?") }
            guard let end = ends.dropLast().randomElement(using: &random) else { continue }
            bytes.insert(contentsOf: Array(elementTokens[random.below(elementTokens.count)].utf8), at: end + 1)
        } else {
            let starts = bytes.indices.filter { $0 > 1 && bytes[$0 - 1] == UInt8(ascii: "\"") && bytes[$0 - 2] == UInt8(ascii: "=") }
            guard let start = starts.randomElement(using: &random) else { continue }
            var end = start
            while end < bytes.count, bytes[end] != UInt8(ascii: "\"") { end += 1 }
            let at = start + random.below(end - start + 1)
            var piece = Array(valueTokens[random.below(valueTokens.count)].utf8)
            if random.below(16) == 0 { piece = Array(Array(repeating: piece, count: 1 + random.below(5_000)).joined()) }
            if random.below(3) == 0, end > at { bytes.removeSubrange(at..<min(end, at + 1 + random.below(16))) }
            bytes.insert(contentsOf: piece, at: at)
        }
    }
    return bytes
}

extension SplitMix: RandomNumberGenerator {}

func mutate(_ input: [UInt8], seeds: [[UInt8]], random: inout SplitMix) -> [UInt8] {
    if random.below(2) == 0 { return gentle(input, random: &random) }
    var bytes = input
    for _ in 0..<(1 + random.below(8)) {
        switch random.below(8) {
        case 0 where !bytes.isEmpty:
            bytes[random.below(bytes.count)] ^= UInt8(1 << random.below(8))
        case 1:
            bytes.insert(UInt8(random.below(256)), at: random.below(bytes.count + 1))
        case 2 where !bytes.isEmpty:
            let start = random.below(bytes.count)
            bytes.removeSubrange(start..<min(bytes.count, start + 1 + random.below(64)))
        case 3, 4:
            let token = Array(tokens[random.below(tokens.count)].utf8)
            bytes.insert(contentsOf: token, at: random.below(bytes.count + 1))
        case 5 where !bytes.isEmpty:
            // Repeat a piece many times: nesting, lists, floods.
            let start = random.below(bytes.count)
            let piece = bytes[start..<min(bytes.count, start + 1 + random.below(32))]
            let times = 1 + random.below(random.below(4) == 0 ? 20_000 : 16)
            bytes.insert(contentsOf: Array(repeating: Array(piece), count: times).joined(), at: random.below(bytes.count + 1))
        case 6:
            // A piece of another seed.
            let other = seeds[random.below(seeds.count)]
            guard !other.isEmpty else { continue }
            let start = random.below(other.count)
            bytes.insert(contentsOf: other[start..<min(other.count, start + 1 + random.below(256))], at: random.below(bytes.count + 1))
        default:
            if !bytes.isEmpty, random.below(4) == 0 { bytes.removeSubrange(random.below(bytes.count)...) }
        }
        if bytes.count > PartSVG.Limits.bytes + 4_096 { bytes.removeSubrange((PartSVG.Limits.bytes + 4_096)...) }
    }
    return bytes
}

func seconds(since start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 }

func fuzz(_ arguments: [String]) -> Int32 {
    guard let folder = arguments.first else { print("usage: coral-svg-fuzz fuzz <folder> [seconds] [seed] [out]"); return 2 }
    let budget = arguments.count > 1 ? Double(arguments[1]) ?? 60 : 60
    var random = SplitMix(state: arguments.count > 2 ? UInt64(arguments[2]) ?? 1 : 1)
    let out = URL(fileURLWithPath: arguments.count > 3 ? arguments[3] : FileManager.default.temporaryDirectory.appendingPathComponent("coral-svg-fuzz").path)
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    var seeds: [[UInt8]] = []
    if let walker = FileManager.default.enumerator(atPath: folder) {
        for case let path as String in walker where path.hasSuffix(".svg") {
            if let data = FileManager.default.contents(atPath: (folder as NSString).appendingPathComponent(path)) { seeds.append(Array(data)) }
        }
    }
    seeds.append(Array("<svg viewBox=\"0 0 10 10\"><path d=\"M0 0L10 10\" stroke=\"currentColor\"/></svg>".utf8))
    print("seeds: \(seeds.count), seconds: \(budget)")
    let light = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), dark = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    let current = out.appendingPathComponent("current.svg")
    let start = DispatchTime.now().uptimeNanoseconds
    var runs = 0, drawn = 0, slow = 0, slowest = 0.0, largest = 0
    var reasons: [String: Int] = [:]
    while seconds(since: start) < budget {
        let input = mutate(seeds[random.below(seeds.count)], seeds: seeds, random: &random)
        let data = Data(input)
        try? data.write(to: current)
        let began = DispatchTime.now().uptimeNanoseconds
        switch PartSVG.result(data) {
        case .success(let picture):
            drawn += 1
            _ = picture.image(width: 64, height: 64, currentColor: random.below(2) == 0 ? light : dark)
        case .failure(let refusal):
            // Reasons by their shape, without the bits each file fills in.
            let key = String(refusal.reason.prefix { $0 != "(" && $0 != "<" && !$0.isNumber }.prefix(48))
            reasons[key, default: 0] += 1
        }
        let took = seconds(since: began)
        if took > slowest { slowest = took; largest = input.count }
        if took > 1 {
            slow += 1
            try? data.write(to: out.appendingPathComponent("slow-\(slow).svg"))
        }
        runs += 1
        // Some seeds become mutants worth mutating again.
        if seeds.count < 512, random.below(64) == 0, input.count < 64 * 1024 { seeds.append(input) }
    }
    try? FileManager.default.removeItem(at: current)
    print("runs: \(runs), drawn: \(drawn), refused: \(runs - drawn), slowest: \(String(format: "%.3f", slowest)) s at \(largest) bytes, over 1 s: \(slow)")
    for (reason, count) in reasons.sorted(by: { $0.value > $1.value }).prefix(16) { print("  \(count)\t\(reason)") }
    return slow > 0 ? 1 : 0
}

func render(_ arguments: [String]) -> Int32 {
    guard arguments.count == 2, let data = FileManager.default.contents(atPath: arguments[0]) else {
        print("usage: coral-svg-fuzz render <file.svg> <out.png>")
        return 2
    }
    let picture: PartSVG
    do { picture = try PartSVG.read(data) } catch {
        print("refused: \(error)")
        return 1
    }
    let side = 256
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: side * 2, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 1 }
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: side, height: side))
    context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
    context.fill(CGRect(x: side, y: 0, width: side, height: side))
    context.translateBy(x: 0, y: CGFloat(side))
    context.scaleBy(x: 1, y: -1)
    picture.draw(in: context, rect: CGRect(x: 16, y: 16, width: side - 32, height: side - 32), currentColor: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
    picture.draw(in: context, rect: CGRect(x: side + 16, y: 16, width: side - 32, height: side - 32), currentColor: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, "public.png" as CFString, 1, nil) else { return 1 }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? 0 : 1
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "fuzz": exit(fuzz(Array(arguments.dropFirst())))
case "render": exit(render(Array(arguments.dropFirst())))
default:
    print("usage: coral-svg-fuzz fuzz <folder> [seconds] [seed] [out] | render <file.svg> <out.png>")
    exit(2)
}
