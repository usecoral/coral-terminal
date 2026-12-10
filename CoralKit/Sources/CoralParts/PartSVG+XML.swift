import Foundation

extension PartSVG {
    /// One element of the file, as read: its name, attributes and children. Text is never kept.
    struct Element {
        var name: String
        var attributes: [String: String]
        var children: [Element] = []

        subscript(_ name: String) -> String? { attributes[name] }
    }

    /// A reader for the part of XML an SVG needs, over the bytes once. No DOCTYPE, so no entity but XML's own five and
    /// character references; no CDATA; no processing instruction but the `<?xml …?>` line. Every count it keeps is
    /// capped as it goes, so a hostile file stops being read at the first limit it passes.
    enum XML {
        static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }

        static func read(_ b: [UInt8]) throws(Refusal) -> Element {
            let n = b.count
            var i = 0
            if n >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF { i = 3 }
            var stack: [Element] = []
            var root: Element?
            var elements = 0
            let lt = UInt8(ascii: "<"), gt = UInt8(ascii: ">"), slash = UInt8(ascii: "/")

            func starts(_ s: StaticString, at pos: Int) -> Bool {
                let count = s.utf8CodeUnitCount
                guard pos + count <= n else { return false }
                return s.withUTF8Buffer { p in
                    for k in 0..<count where b[pos + k] != p[k] { return false }
                    return true
                }
            }
            /// Where `s` next starts at or after `from`. Each search starts where the reader is and the reader moves past
            /// what it found, so all of them together look at each byte a bounded number of times.
            func find(_ s: StaticString, from: Int) -> Int? {
                var k = from
                while k < n {
                    if starts(s, at: k) { return k }
                    k += 1
                }
                return nil
            }
            func name(_ i: inout Int) throws(Refusal) -> String {
                let start = i
                guard i < n, isNameStart(b[i]) else { throw Refusal("it isn't well formed XML (a name is missing)") }
                i += 1
                while i < n, isName(b[i]) { i += 1 }
                guard i - start <= Limits.nameBytes else { throw Refusal("it has a name longer than \(Limits.nameBytes) bytes") }
                return String(decoding: b[start..<i], as: UTF8.self)
            }
            @discardableResult func space(_ i: inout Int) -> Bool {
                let start = i
                while i < n, isSpace(b[i]) { i += 1 }
                return i > start
            }
            func attach(_ element: Element) {
                if stack.isEmpty { root = element } else { stack[stack.count - 1].children.append(element) }
            }
            let cut = Refusal("it is cut short")

            while i < n {
                if b[i] != lt {
                    let start = i
                    while i < n, b[i] != lt { i += 1 }
                    if stack.isEmpty {
                        guard b[start..<i].allSatisfy(isSpace) else { throw Refusal("it isn't an SVG (text outside the <svg> element)") }
                    } else {
                        _ = try decode(b[start..<i])
                    }
                    continue
                }
                if starts("<?", at: i) {
                    var at = i + 2
                    let target = (try? name(&at)) ?? ""
                    guard target == "xml", root == nil, stack.isEmpty else {
                        throw Refusal("it has a processing instruction (<?\(target)), and a picture loads nothing else")
                    }
                    guard let end = find("?>", from: at) else { throw cut }
                    i = end + 2
                    continue
                }
                if starts("<!--", at: i) {
                    guard let end = find("-->", from: i + 4) else { throw cut }
                    i = end + 3
                    continue
                }
                if starts("<![CDATA[", at: i) { throw Refusal("it has a CDATA section") }
                if starts("<!", at: i) {
                    throw Refusal("it declares a DOCTYPE; Coral reads no entities, so a picture can't grow or reach outside its file")
                }
                if starts("</", at: i) {
                    i += 2
                    let closing = try name(&i)
                    space(&i)
                    guard i < n, b[i] == gt else { throw Refusal("it isn't well formed XML (</\(closing) isn't closed)") }
                    i += 1
                    guard let top = stack.popLast(), top.name == closing else {
                        throw Refusal("it isn't well formed XML (</\(closing)> closes nothing open)")
                    }
                    attach(top)
                    continue
                }
                // A start tag.
                guard root == nil else { throw Refusal("it has more than one root element") }
                i += 1
                let tag = try name(&i)
                elements += 1
                guard elements <= Limits.elements else { throw Refusal("it has more than \(Limits.elements) elements") }
                guard stack.count < Limits.depth else { throw Refusal("its elements nest more than \(Limits.depth) deep") }
                var attributes: [String: String] = [:]
                var closed = false
                while true {
                    let spaced = space(&i)
                    guard i < n else { throw cut }
                    if b[i] == gt { i += 1; break }
                    if b[i] == slash {
                        guard i + 1 < n, b[i + 1] == gt else { throw Refusal("it isn't well formed XML (in <\(tag)>)") }
                        i += 2
                        closed = true
                        break
                    }
                    guard spaced else { throw Refusal("it isn't well formed XML (in <\(tag)>)") }
                    let key = try name(&i)
                    space(&i)
                    guard i < n, b[i] == UInt8(ascii: "=") else { throw Refusal("it isn't well formed XML (\(key) has no value)") }
                    i += 1
                    space(&i)
                    guard i < n, b[i] == UInt8(ascii: "\"") || b[i] == UInt8(ascii: "'") else {
                        throw Refusal("it isn't well formed XML (\(key)'s value has no quotes)")
                    }
                    let quote = b[i]
                    i += 1
                    let start = i
                    while i < n, b[i] != quote {
                        guard b[i] != lt else { throw Refusal("it isn't well formed XML (a < in \(key)'s value)") }
                        i += 1
                    }
                    guard i < n else { throw cut }
                    guard i - start <= Limits.valueBytes else { throw Refusal("its \(key) is longer than \(Limits.valueBytes / 1024) KB") }
                    let value = try decode(b[start..<i])
                    i += 1
                    guard attributes.count < Limits.attributes else { throw Refusal("<\(tag)> has more than \(Limits.attributes) attributes") }
                    guard attributes.updateValue(value, forKey: key) == nil else { throw Refusal("<\(tag)> has \(key) twice") }
                }
                let element = Element(name: tag, attributes: attributes)
                if closed { attach(element) } else { stack.append(element) }
            }
            guard stack.isEmpty, let root else { throw root == nil && stack.isEmpty ? Refusal("it isn't an SVG (no element)") : cut }
            return root
        }

        static func isNameStart(_ c: UInt8) -> Bool {
            (c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A) || c == UInt8(ascii: "_") || c == UInt8(ascii: ":") || c >= 0x80
        }

        static func isName(_ c: UInt8) -> Bool {
            isNameStart(c) || (c >= 0x30 && c <= 0x39) || c == UInt8(ascii: "-") || c == UInt8(ascii: ".")
        }

        /// Text with XML's own entities and character references read; any other entity is refused.
        static func decode(_ bytes: ArraySlice<UInt8>) throws(Refusal) -> String {
            guard bytes.contains(UInt8(ascii: "&")) else { return String(decoding: bytes, as: UTF8.self) }
            var out: [UInt8] = []
            out.reserveCapacity(bytes.count)
            var i = bytes.startIndex
            while i < bytes.endIndex {
                let c = bytes[i]
                guard c == UInt8(ascii: "&") else { out.append(c); i += 1; continue }
                var end = i + 1
                while end < bytes.endIndex, end - i <= 12, bytes[end] != UInt8(ascii: ";") { end += 1 }
                guard end < bytes.endIndex, bytes[end] == UInt8(ascii: ";") else { throw Refusal("it has an & that starts no entity") }
                let body = String(decoding: bytes[(i + 1)..<end], as: UTF8.self)
                switch body {
                case "lt": out.append(UInt8(ascii: "<"))
                case "gt": out.append(UInt8(ascii: ">"))
                case "amp": out.append(UInt8(ascii: "&"))
                case "quot": out.append(UInt8(ascii: "\""))
                case "apos": out.append(UInt8(ascii: "'"))
                default:
                    var number: UInt32?
                    if body.hasPrefix("#x") || body.hasPrefix("#X") {
                        number = UInt32(body.dropFirst(2), radix: 16)
                    } else if body.hasPrefix("#") {
                        number = UInt32(body.dropFirst(), radix: 10)
                    }
                    guard let number, number != 0, let scalar = Unicode.Scalar(number) else {
                        throw Refusal("it uses the entity &\(body.prefix(12));, and Coral reads only XML's own")
                    }
                    out.append(contentsOf: Array(String(Character(scalar)).utf8))
                }
                i = end + 1
            }
            return String(decoding: out, as: UTF8.self)
        }
    }
}
