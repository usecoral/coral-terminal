import AppKit
import CoreText
import CryptoKit
import Foundation
import OSLog

private let log = Logger(subsystem: "app.usecoral.Terminal", category: "look")

/// A font file a look brings, made safe to hand to the system (plan P4.2 L7, docs/36 §10.9).
///
/// A font is a program for the system's font reader, and the file may be a stranger's. So the system never sees the
/// file itself. Coral reads it with its own code, refuses what is not one plain TrueType or OpenType font whose
/// tables agree with each other, and makes a new font that holds only the tables a font needs to be drawn: outlines,
/// metrics, names, the layout tables and the variation tables. Everything else is left out: hinting programs (the
/// tables, and each glyph's own instructions), bitmaps, color and SVG glyphs, Apple's own layout tables, signatures,
/// and anything unknown. What the system reads is that copy, from memory.
///
/// It narrows what a crafted file can reach; it cannot close it: the outlines and the layout tables that are kept
/// are read by the system as they are. That is the decision recorded in the plan (the user, 2026-11-13).
enum LookFont {
    /// The tables a kept font may hold. A table not here is not copied.
    static let kept: Set<String> = [
        "cmap", "head", "hhea", "hmtx", "maxp", "name", "OS/2", "post",
        "glyf", "loca", "CFF ", "CFF2",
        "GDEF", "GSUB", "GPOS", "BASE", "kern",
        "vhea", "vmtx", "VORG",
        "fvar", "gvar", "avar", "HVAR", "VVAR", "MVAR", "STAT",
    ]
    /// The ones no font is drawn without.
    static let needed = ["cmap", "head", "hhea", "hmtx", "maxp", "name"]
    static let tableLimit = 64

    private static let trueType: UInt32 = 0x0001_0000
    private static let openType: UInt32 = 0x4F54_544F // "OTTO"
    private static let appleTrueType: UInt32 = 0x7472_7565 // "true"

    /// The font rebuilt from its own kept tables, or nil when `data` is not one plain font this takes: a collection,
    /// a web font, a file whose table of contents points outside it, names a table twice, has two tables share
    /// bytes, lacks one of `needed`, or whose tables disagree (glyphs counted one way and listed another, outlines
    /// of one kind in a font of the other).
    static func sanitized(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count <= PartFiles.fontBytes, bytes.count >= 12 else { return nil }
        func u16(_ at: Int) -> Int { Int(bytes[at]) << 8 | Int(bytes[at + 1]) }
        func u32(_ at: Int) -> UInt32 { UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16 | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3]) }
        let version = u32(0)
        guard [trueType, openType, appleTrueType].contains(version) else { return nil }
        let count = u16(4)
        guard (1...tableLimit).contains(count), 12 + 16 * count <= bytes.count else { return nil }
        var ranges: [String: Range<Int>] = [:]
        var seen: Set<String> = []
        for index in 0..<count {
            let record = 12 + 16 * index
            let tagBytes = bytes[record..<record + 4]
            // A tag is four printable ASCII characters.
            guard tagBytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
            let tag = String(decoding: tagBytes, as: UTF8.self)
            let offset = Int(u32(record + 8)), length = Int(u32(record + 12))
            guard offset >= 12 + 16 * count, length <= bytes.count, offset <= bytes.count - length, seen.insert(tag).inserted else { return nil }
            // A kept table with nothing in it is left out as an unknown one is: it holds no bytes to share or to read.
            if kept.contains(tag), length > 0 { ranges[tag] = offset..<offset + length }
        }
        // No two kept tables share a byte: a small file whose every table points at one range would be written out
        // many times its size.
        var end = 0
        for range in ranges.values.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard range.lowerBound >= end else { return nil }
            end = range.upperBound
        }
        guard needed.allSatisfy({ ranges[$0] != nil }), let head = ranges["head"], head.count == 54, u32(head.lowerBound + 12) == 0x5F0F_3CF5,
              let hhea = ranges["hhea"], hhea.count == 36, let maxp = ranges["maxp"], let hmtx = ranges["hmtx"] else { return nil }
        // The outlines are of the kind the font says it is, and of one kind only.
        let curves = [ranges["CFF "], ranges["CFF2"]].compactMap { $0 }.count
        let quadratic = version != openType
        guard quadratic ? (curves == 0 && ranges["glyf"] != nil && ranges["loca"] != nil) : (curves == 1 && ranges["glyf"] == nil && ranges["loca"] == nil),
              maxp.count == (quadratic ? 32 : 6) else { return nil }
        // The tables that count glyphs agree with the ones that list them.
        let glyphs = u16(maxp.lowerBound + 4), advances = u16(hhea.lowerBound + 34)
        guard glyphs >= 1, (1...glyphs).contains(advances), hmtx.count >= 4 * advances + 2 * (glyphs - advances) else { return nil }

        var bodies: [String: [UInt8]] = [:]
        for (tag, range) in ranges { bodies[tag] = Array(bytes[range]) }
        if quadratic {
            guard let glyf = bodies["glyf"], let loca = bodies["loca"],
                  let plain = withoutInstructions(glyf: glyf, loca: loca, glyphs: glyphs, long: u16(head.lowerBound + 50)),
                  // A font with no outline in it draws nothing: it is none to load.
                  !plain.glyf.isEmpty else { return nil }
            bodies["glyf"] = plain.glyf
            bodies["loca"] = plain.loca
        }
        // `kern` in OpenType's own form only: Apple's form of it is one of the older layout tables.
        if let kern = bodies["kern"], kern.count < 4 || kern[0] != 0 || kern[1] != 0 { bodies["kern"] = nil }

        // Written again from nothing: a new table of contents in the order of the tags, each table on a 4-byte edge
        // with its own checksum, and the whole file's in `head`.
        let tags = bodies.keys.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
        var out: [UInt8] = []
        func put32(_ value: UInt32) { out += [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
        func put16(_ value: Int) { out += [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
        func sum(_ table: ArraySlice<UInt8>) -> UInt32 {
            var total: UInt32 = 0
            var word: UInt32 = 0
            for (index, byte) in table.enumerated() {
                word = word << 8 | UInt32(byte)
                if index % 4 == 3 {
                    total &+= word
                    word = 0
                }
            }
            let left = table.count % 4
            if left != 0 { total &+= word << UInt32(8 * (4 - left)) }
            return total
        }
        var entry = 1
        while entry * 2 <= tags.count { entry *= 2 }
        put32(version == appleTrueType ? trueType : version)
        put16(tags.count)
        put16(entry * 16)
        put16(entry.trailingZeroBitCount)
        put16(tags.count * 16 - entry * 16)
        var offset = 12 + 16 * tags.count
        var headAt = 0
        var padded: [[UInt8]] = []
        for tag in tags {
            var body = bodies[tag] ?? []
            if tag == "head" {
                // Its place for the whole file's checksum is counted as zero.
                for index in 8..<12 { body[index] = 0 }
                headAt = offset
            }
            out += Array(tag.utf8)
            put32(sum(body[...]))
            put32(UInt32(offset))
            put32(UInt32(body.count))
            while body.count % 4 != 0 { body.append(0) }
            offset += body.count
            padded.append(body)
        }
        for body in padded { out += body }
        let adjustment = 0xB1B0_AFBA &- sum(out[...])
        for (index, byte) in [UInt8(adjustment >> 24), UInt8(adjustment >> 16 & 0xFF), UInt8(adjustment >> 8 & 0xFF), UInt8(adjustment & 0xFF)].enumerated() {
            out[headAt + 8 + index] = byte
        }
        return Data(out)
    }

    /// The outlines with every glyph's own instructions taken out, and the list of where each glyph is, made again
    /// to match. A hinting program is code for the font reader; the Mac draws text without it. Nil when the list
    /// and the outlines disagree: an entry out of order or past the end, a glyph cut short.
    static func withoutInstructions(glyf: [UInt8], loca: [UInt8], glyphs: Int, long format: Int) -> (glyf: [UInt8], loca: [UInt8])? {
        guard format == 0 || format == 1, loca.count == (glyphs + 1) * (format == 1 ? 4 : 2) else { return nil }
        func place(_ index: Int) -> Int {
            format == 1
                ? Int(loca[4 * index]) << 24 | Int(loca[4 * index + 1]) << 16 | Int(loca[4 * index + 2]) << 8 | Int(loca[4 * index + 3])
                : 2 * (Int(loca[2 * index]) << 8 | Int(loca[2 * index + 1]))
        }
        var out: [UInt8] = []
        out.reserveCapacity(glyf.count)
        var places = [0]
        places.reserveCapacity(glyphs + 1)
        for index in 0..<glyphs {
            let start = place(index), end = place(index + 1)
            guard start <= end, end <= glyf.count else { return nil }
            if end > start {
                guard end - start >= 10 else { return nil }
                var glyph = Array(glyf[start..<end])
                func word(_ at: Int) -> Int { Int(glyph[at]) << 8 | Int(glyph[at + 1]) }
                let contours = Int(Int16(bitPattern: UInt16(word(0))))
                if contours >= 0 {
                    // The contours' ends, then the instructions with their length before them, then the points.
                    let at = 10 + 2 * contours
                    guard at + 2 <= glyph.count else { return nil }
                    let length = word(at)
                    guard at + 2 + length <= glyph.count else { return nil }
                    glyph[at] = 0
                    glyph[at + 1] = 0
                    glyph.removeSubrange(at + 2..<at + 2 + length)
                } else {
                    // A glyph made of others: each part says how much of it follows; instructions may come last.
                    var at = 10
                    while true {
                        guard at + 4 <= glyph.count else { return nil }
                        let flags = word(at)
                        // No instructions follow, whatever it said (the flag is bit 8: the high byte's lowest).
                        glyph[at] &= 0xFE
                        at += 4 + (flags & 0x0001 != 0 ? 4 : 2)
                        if flags & 0x0008 != 0 { at += 2 } else if flags & 0x0040 != 0 { at += 4 } else if flags & 0x0080 != 0 { at += 8 }
                        guard at <= glyph.count else { return nil }
                        if flags & 0x0020 == 0 { break }
                    }
                    glyph.removeSubrange(at...)
                }
                out += glyph
                while out.count % 4 != 0 { out.append(0) }
            }
            places.append(out.count)
        }
        var list: [UInt8] = []
        list.reserveCapacity(loca.count)
        for place in places {
            if format == 1 {
                list += [UInt8(place >> 24 & 0xFF), UInt8(place >> 16 & 0xFF), UInt8(place >> 8 & 0xFF), UInt8(place & 0xFF)]
            } else {
                // The short list counts in twos: every glyph here starts on a 4-byte edge.
                let half = place / 2
                guard half <= 0xFFFF else { return nil }
                list += [UInt8(half >> 8), UInt8(half & 0xFF)]
            }
        }
        return (out, list)
    }

    /// The family names a font's own `name` table says, read with Coral's own code, so a file that is not of a
    /// family the layout names is never handed to the system at all.
    static func families(in font: Data) -> Set<String> {
        let bytes = [UInt8](font)
        func u16(_ at: Int) -> Int { Int(bytes[at]) << 8 | Int(bytes[at + 1]) }
        func u32(_ at: Int) -> Int { u16(at) << 16 | u16(at + 2) }
        var families: Set<String> = []
        guard bytes.count >= 12 else { return families }
        let count = u16(4)
        guard 12 + 16 * count <= bytes.count else { return families }
        for index in 0..<count where bytes[12 + 16 * index..<16 + 16 * index].elementsEqual(Array("name".utf8)) {
            let start = u32(12 + 16 * index + 8), length = u32(12 + 16 * index + 12)
            guard length >= 6, start <= bytes.count - length else { continue }
            let names = min(u16(start + 2), 1024), strings = start + u16(start + 4)
            for name in 0..<names {
                let at = start + 6 + 12 * name
                guard at + 12 <= start + length else { break }
                let platform = u16(at), id = u16(at + 6), size = u16(at + 8), from = strings + u16(at + 10)
                // The family, and the family as a font with more than four styles says it.
                guard id == 1 || id == 16, size <= 400, from >= start, from + size <= start + length else { continue }
                let raw = Array(bytes[from..<from + size])
                // Windows and Unicode names are 16-bit; the old Mac ones are one byte a letter.
                if platform == 1 {
                    families.insert(String(decoding: raw.map { $0 < 0x80 ? $0 : UInt8(ascii: "?") }, as: UTF8.self))
                } else {
                    families.insert(String(decoding: stride(from: 0, to: raw.count - 1, by: 2).map { UInt16(raw[$0]) << 8 | UInt16(raw[$0 + 1]) }, as: UTF16.self))
                }
            }
        }
        return families
    }

    /// Whether a font family is there to draw with: installed on the Mac, or one a look brought.
    static func isAvailable(_ family: String) -> Bool {
        let wanted = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        guard let found = CTFontDescriptorCreateMatchingFontDescriptor(wanted, Set([kCTFontFamilyNameAttribute as String]) as CFSet),
              let name = CTFontDescriptorCopyAttribute(found, kCTFontFamilyNameAttribute) as? String else { return false }
        return name.caseInsensitiveCompare(family) == .orderedSame
    }

    /// Whether a font of that PostScript name is there already.
    static func isAvailable(postScript name: String) -> Bool {
        let wanted = CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: name] as CFDictionary)
        guard let found = CTFontDescriptorCreateMatchingFontDescriptor(wanted, Set([kCTFontNameAttribute as String]) as CFSet),
              let said = CTFontDescriptorCopyAttribute(found, kCTFontNameAttribute) as? String else { return false }
        return said.caseInsensitiveCompare(name) == .orderedSame
    }

    /// The names a layout writes for the system's own font: nothing to look for.
    static func isSystem(_ family: String) -> Bool { family.hasPrefix(".") }

    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

/// The fonts the looks on screen brought, loaded for Coral alone and let go when no window's layout names them.
/// A font is never installed on the Mac and never written anywhere: the copy Coral made (`LookFont`) is registered
/// for this process from memory.
///
/// What is loaded is held four ways. Only the files that were there, byte for byte, when the person kept the layout
/// (`Ask.kept`: a file that arrives or changes later waits until they keep it again). Only a file of a family the
/// layout names. Never one that takes the name of a font already on the Mac, which would put a stranger's letters
/// wherever that font is drawn, the terminal of a window on Coral's own layout included. And only the rebuilt copy.
@MainActor
@Observable
final class LookFonts {
    static let shared = LookFonts()

    /// Counts the times the fonts that are loaded changed: a look that named a family reads it again.
    private(set) var changes = 0
    /// Counts the times a file changed again while it was being read: whoever asked asks once more (`Wanted`).
    private(set) var retries = 0
    @ObservationIgnored private var held: [ObjectIdentifier: Set<PartFiles.FontFile>] = [:]
    /// What became of each file, with the file as it was then; the font and its family, when it was registered.
    @ObservationIgnored private var loaded: [PartFiles.FontFile: (stamp: PartFiles.LayoutListing.Stamp, font: (CGFont, String)?)] = [:]
    @ObservationIgnored private var reading: Set<PartFiles.FontFile> = []
    /// The families that are there because a look brought them, each with how many of its files are loaded: the
    /// faces of one family come as several files.
    @ObservationIgnored private var brought: [String: Int] = [:]

    /// What a window's layout brings: the views whose `fonts/` it may read besides the folder's own, the families
    /// it names, and the files the person kept it with, each by a hash of its bytes (`PartFiles.FontFile.key`).
    struct Ask: Equatable {
        var views: [String]
        var families: [String]
        var kept: [String: String]
    }

    /// What a window asks for, with the counts of what it has seen: a change of any asks again.
    struct Wanted: Equatable {
        var ask: Ask?
        var looks: Int
        var retries: Int
    }

    /// A window says which fonts its layout brings, or none (`ask` nil: it names no font, was never kept, or only
    /// shows behind the list). The new and the changed files are read, checked and loaded; what no window names any
    /// more is let go.
    func hold(_ ask: Ask?, for window: ObjectIdentifier, in folder: ConfigFolder) async {
        let listed = ask.map { PartFiles.fontFiles(views: $0.views, in: folder) } ?? [:]
        let files = listed.filter { ask?.kept[$0.key.key] != nil }
        held[window] = files.isEmpty ? nil : Set(files.keys)
        letGo()
        guard let ask else { return }
        var changed = false
        for (file, stamp) in files.sorted(by: { $0.key.key < $1.key.key }) {
            guard !Task.isCancelled else { break }
            guard loaded[file]?.stamp != stamp, reading.insert(file).inserted else { continue }
            let kept = ask.kept[file.key], families = ask.families
            let safe = await Task.detached(priority: .userInitiated) { Self.copy(file, in: folder, kept: kept, families: families) }.value
            reading.remove(file)
            guard held.values.contains(where: { $0.contains(file) }) else { continue }
            // The one that was loaded from this file goes first: the new one may be the same font, whose name must
            // be free. A file that is no font this takes is remembered as such, and not read again until it changes.
            if let old = loaded[file]?.font { unregister(old) }
            loaded[file] = (stamp, safe.flatMap { register($0, families: families) })
            changed = true
            // Saved again while it was being read (a newer ask stepped over it, since it was already under way):
            // what was read is the older file, and whoever asked asks once more.
            if PartFiles.fontFiles(views: ask.views, in: folder)[file] != stamp { retries += 1 }
        }
        if changed { changes += 1 }
    }

    /// A window that is gone names none.
    func release(_ window: ObjectIdentifier) {
        held[window] = nil
        letGo()
    }

    private func letGo() {
        let wanted = held.values.reduce(into: Set<PartFiles.FontFile>()) { $0.formUnion($1) }
        var changed = false
        for (file, font) in loaded where !wanted.contains(file) {
            if let font = font.font {
                unregister(font)
                changed = true
            }
            loaded[file] = nil
        }
        if changed { changes += 1 }
    }

    /// Reads a font file and makes its safe copy, in memory. Nil when the file is not the one the person kept the
    /// layout with, is no font this takes, or says by its own names that it is of no family the layout names.
    private nonisolated static func copy(_ file: PartFiles.FontFile, in folder: ConfigFolder, kept: String?, families: [String]) -> Data? {
        guard let data = PartFiles.font(file, in: folder), let kept, LookFont.hash(data) == kept else { return nil }
        guard let safe = LookFont.sanitized(data) else {
            log.notice("A look's font file was not loaded: it is not a plain TrueType or OpenType font")
            return nil
        }
        let said = LookFont.families(in: safe)
        guard said.contains(where: { name in families.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }) else { return nil }
        return safe
    }

    /// Registers a rebuilt font for this process, from memory, when it is what the layout named and takes no name
    /// that is taken: by what the system itself reads in the copy, not only by what Coral read.
    private func register(_ safe: Data, families: [String]) -> (CGFont, String)? {
        guard let provider = CGDataProvider(data: safe as CFData), let font = CGFont(provider) else { return nil }
        let face = CTFontCreateWithGraphicsFont(font, 12, nil, nil)
        let family = CTFontCopyFamilyName(face) as String, name = CTFontCopyPostScriptName(face) as String
        let key = family.lowercased()
        // A family that is on the Mac keeps its name: only a family a look brought may gain a face (its styles come
        // as several files), and no font takes a PostScript name that is there.
        guard !LookFont.isSystem(family), families.contains(where: { $0.caseInsensitiveCompare(family) == .orderedSame }),
              brought[key] != nil || !LookFont.isAvailable(family), !LookFont.isAvailable(postScript: name) else {
            log.notice("A look's font was not loaded: its name is not one the layout names, or is taken")
            return nil
        }
        var error: Unmanaged<CFError>?
        guard CTFontManagerRegisterGraphicsFont(font, &error) else {
            if let error { log.notice("A look's font was not registered: \(CFErrorGetCode(error.takeRetainedValue()))") }
            return nil
        }
        brought[key, default: 0] += 1
        return (font, key)
    }

    private func unregister(_ font: (CGFont, String)) {
        CTFontManagerUnregisterGraphicsFont(font.0, nil)
        if let count = brought[font.1] { brought[font.1] = count > 1 ? count - 1 : nil }
    }
}
