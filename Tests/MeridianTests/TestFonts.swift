import Foundation

/// Small fonts written byte by byte, so font reading is tested on every platform without font files.
enum TestFonts {
    struct Bytes {
        var data: [UInt8] = []
        mutating func u8(_ v: Int) { data.append(UInt8(truncatingIfNeeded: v)) }
        mutating func u16(_ v: Int) { u8(v >> 8); u8(v) }
        mutating func u32(_ v: Int) { u16(v >> 16); u16(v) }
        mutating func tag(_ s: String) { data += Array(s.utf8) }
        mutating func pad(to n: Int) { while data.count < n { data.append(0) } }
    }

    /// An sfnt file from tables keyed by tag.
    static func file(_ tables: [String: [UInt8]], version: Int = 0x0001_0000) -> Data {
        var b = Bytes()
        let tags = tables.keys.sorted()
        b.u32(version)
        b.u16(tags.count); b.u16(0); b.u16(0); b.u16(0)
        var offset = 12 + 16 * tags.count
        for tag in tags {
            b.tag(tag); b.u32(0); b.u32(offset); b.u32(tables[tag]!.count)
            offset += (tables[tag]!.count + 3) / 4 * 4
        }
        for tag in tags {
            b.data += tables[tag]!
            b.pad(to: (b.data.count + 3) / 4 * 4)
        }
        return Data(b.data)
    }

    static func head(unitsPerEm: Int = 1000) -> [UInt8] {
        var b = Bytes()
        b.u32(0x0001_0000); b.u32(0); b.u32(0); b.u32(0x5F0F_3CF5); b.u16(0); b.u16(unitsPerEm)
        b.pad(to: 50); b.u16(1); b.u16(0)
        return b.data
    }

    static func hhea(glyphs: Int) -> [UInt8] {
        var b = Bytes()
        b.u32(0x0001_0000); b.u16(800); b.u16(-200); b.u16(100)
        b.pad(to: 34); b.u16(glyphs)
        return b.data
    }

    static func maxp(glyphs: Int) -> [UInt8] { var b = Bytes(); b.u32(0x5000); b.u16(glyphs); return b.data }

    static func hmtx(_ advances: [Int]) -> [UInt8] { var b = Bytes(); for a in advances { b.u16(a); b.u16(0) }; return b.data }

    static func os2(fsType: Int) -> [UInt8] { var b = Bytes(); b.u16(0); b.pad(to: 8); b.u16(fsType); b.pad(to: 78); return b.data }

    static func name(_ family: String) -> [UInt8] {
        var b = Bytes()
        let text = Array(family.utf16)
        b.u16(0); b.u16(1); b.u16(18)
        b.u16(3); b.u16(1); b.u16(0x409); b.u16(1); b.u16(text.count * 2); b.u16(0)
        for u in text { b.u16(Int(u)) }
        return b.data
    }

    /// A format 4 character map from consecutive characters starting at `first` to glyphs 1, 2, ...
    static func cmap(first: Unicode.Scalar, count: Int) -> [UInt8] {
        var b = Bytes()
        b.u16(0); b.u16(1); b.u16(3); b.u16(1); b.u32(12)
        let start = Int(first.value), end = start + count - 1
        b.u16(4); b.u16(16 + 8 * 2); b.u16(0); b.u16(4); b.u16(4); b.u16(1); b.u16(0)
        b.u16(end); b.u16(0xFFFF); b.u16(0)
        b.u16(start); b.u16(0xFFFF)
        b.u16(1 - start); b.u16(1)
        b.u16(0); b.u16(0)
        return b.data
    }

    /// A simple TrueType glyph: contours of (x, y, onCurve) points.
    static func simpleGlyph(_ contours: [[(Int, Int, Bool)]]) -> [UInt8] {
        var b = Bytes()
        let points = contours.flatMap { $0 }
        b.u16(contours.count)
        b.u16(points.map(\.0).min() ?? 0); b.u16(points.map(\.1).min() ?? 0)
        b.u16(points.map(\.0).max() ?? 0); b.u16(points.map(\.1).max() ?? 0)
        var end = -1
        for c in contours { end += c.count; b.u16(end) }
        b.u16(0)
        for p in points { b.u8(p.2 ? 1 : 0) }
        var x = 0, y = 0
        for p in points { b.u16(p.0 - x); x = p.0 }
        for p in points { b.u16(p.1 - y); y = p.1 }
        return b.data
    }

    /// Glyph 1 at (dx, 0), then glyph 1 at half size at the origin.
    static func compositeGlyph(dx: Int) -> [UInt8] {
        var b = Bytes()
        b.u16(-1); b.u16(0); b.u16(0); b.u16(0); b.u16(0)
        b.u16(0x1 | 0x2 | 0x20); b.u16(1); b.u16(dx); b.u16(0)
        b.u16(0x1 | 0x2 | 0x8); b.u16(1); b.u16(0); b.u16(0); b.u16(0x2000)
        return b.data
    }

    static func kern(_ pairs: [(Int, Int, Int)]) -> [UInt8] {
        var b = Bytes()
        b.u16(0); b.u16(1)
        b.u16(0); b.u16(14 + 6 * pairs.count); b.u16(0x0001)
        b.u16(pairs.count); b.u16(0); b.u16(0); b.u16(0)
        for p in pairs { b.u16(p.0); b.u16(p.1); b.u16(p.2) }
        return b.data
    }

    /// A TrueType font mapping A, B, C, D: a 100-unit square, a diamond of quadratic curves
    /// with implied points, a composite of two squares, and a square with a square hole.
    static func trueType(fsType: Int = 0, family: String = "Test Sans") -> Data {
        let glyphs: [[UInt8]] = [
            [],
            simpleGlyph([[(0, 0, true), (100, 0, true), (100, 100, true), (0, 100, true)]]),
            simpleGlyph([[(50, 0, false), (100, 50, false), (50, 100, false), (0, 50, false)]]),
            compositeGlyph(dx: 200),
            simpleGlyph([[(0, 0, true), (300, 0, true), (300, 300, true), (0, 300, true)],
                         [(100, 100, true), (100, 200, true), (200, 200, true), (200, 100, true)]]),
        ]
        var glyf: [UInt8] = [], loca = Bytes()
        for g in glyphs {
            loca.u32(glyf.count)
            glyf += g
            while glyf.count % 4 != 0 { glyf.append(0) }
        }
        loca.u32(glyf.count)
        return file(["head": head(), "hhea": hhea(glyphs: 5), "maxp": maxp(glyphs: 5), "hmtx": hmtx([500, 120, 110, 350, 320]),
                     "cmap": cmap(first: "A", count: 4), "glyf": glyf, "loca": loca.data, "OS/2": os2(fsType: fsType),
                     "name": name(family), "kern": kern([(1, 2, -30)])])
    }

    // MARK: CFF

    static func number(_ v: Int) -> [UInt8] {
        if (-107...107).contains(v) { return [UInt8(v + 139)] }
        return [28, UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    static func int32(_ v: Int) -> [UInt8] { [29, UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }

    static func index(_ items: [[UInt8]], cff2: Bool = false) -> [UInt8] {
        var b = Bytes()
        if cff2 { b.u32(items.count) } else { b.u16(items.count) }
        guard !items.isEmpty else { return b.data }
        b.u8(2)
        var offset = 1
        b.u16(offset)
        for item in items { offset += item.count; b.u16(offset) }
        for item in items { b.data += item }
        return b.data
    }

    /// A CFF font: glyph 1 is a 100-unit square drawn through a global and a local subroutine
    /// with a leading width; glyph 2 a curved drop with a hint mask.
    static func cff() -> [UInt8] {
        let square: [UInt8] = number(300) + number(10) + number(20) + [21]
            + number(100) + [6] + number(-107) + [29] + [14]
        let drop: [UInt8] = number(0) + number(10) + number(20) + number(10) + [18]
            + [19, 0x80] + number(0) + number(0) + [21]
            + number(50) + number(0) + number(50) + number(50) + number(0) + number(50) + [8]
            + number(-50) + number(0) + number(-50) + number(-50) + number(0) + number(-50) + [8] + [14]
        let localSubr: [UInt8] = number(-100) + [6, 11]
        let globalSubr: [UInt8] = number(100) + [7] + number(-107) + [10, 11]
        let names = index([Array("Test".utf8)]), strings = index([])
        let globals = index([globalSubr])
        let charStrings = index([[14], square, drop])
        let privateDict: [UInt8] = int32(6 + 0) + [19]
        let privateBody = privateDict
        let locals = index([localSubr])
        // Top dict with fixed-width offsets filled after layout.
        func top(_ charStringsAt: Int, _ privateAt: Int) -> [UInt8] {
            int32(charStringsAt) + [17] + int32(privateBody.count) + int32(privateAt) + [18]
        }
        let topIndexSize = index([top(0, 0)]).count
        let start = 4 + names.count + topIndexSize + strings.count + globals.count
        let privateAt = start + charStrings.count
        var b = Bytes()
        b.data = [1, 0, 4, 2] + names + index([top(start, privateAt)]) + strings + globals + charStrings + privateBody + locals
        return b.data
    }

    /// A CFF2 font whose glyph 1 uses blend: its default instance is the same square as the CFF one.
    static func cff2() -> [UInt8] {
        let square: [UInt8] = number(10) + number(5) + number(20) + number(0) + number(2) + [16] + [21]
            + number(100) + [6] + number(100) + [7] + number(-100) + [6]
        // Variation store with one region.
        var store = Bytes()
        store.u16(0)
        store.u16(1); store.u32(16); store.u16(1); store.u32(28)
        store.pad(to: 2 + 16)
        store.u16(1); store.u16(1); store.u16(0); store.u16(0x4000); store.u16(0x4000)
        store.pad(to: 2 + 28)
        store.u16(0); store.u16(0); store.u16(1); store.u16(0)
        store.data[0] = UInt8((store.data.count - 2) >> 8); store.data[1] = UInt8((store.data.count - 2) & 0xFF)
        let charStrings = index([[], square], cff2: true)
        let globals = index([], cff2: true)
        let privateDict: [UInt8] = []
        func fontDict(_ privateAt: Int) -> [UInt8] { int32(privateDict.count) + int32(privateAt) + [18] }
        func top(_ cs: Int, _ fd: Int, _ vs: Int) -> [UInt8] { int32(cs) + [17] + int32(fd) + [12, 36] + int32(vs) + [24] }
        let topSize = top(0, 0, 0).count
        let header = 5
        let globalsAt = header + topSize
        let storeAt = globalsAt + globals.count
        let charStringsAt = storeAt + store.data.count
        let fdArrayAt = charStringsAt + charStrings.count
        let fdArraySize = index([fontDict(0)], cff2: true).count
        let privateAt = fdArrayAt + fdArraySize
        var b = Bytes()
        b.data = [2, 0, 5]
        b.u16(topSize)
        b.data += top(charStringsAt, fdArrayAt, storeAt) + globals + store.data + charStrings + index([fontDict(privateAt)], cff2: true)
        b.data += privateDict
        return b.data
    }

    static func openType(_ table: [UInt8], tag: String) -> Data {
        file(["head": head(), "hhea": hhea(glyphs: 3), "maxp": maxp(glyphs: 3), "hmtx": hmtx([500, 400, 300]),
              "cmap": cmap(first: "a", count: 2), tag: table, "OS/2": os2(fsType: 8), "name": name("Test Serif")], version: 0x4F54_544F)
    }
}
