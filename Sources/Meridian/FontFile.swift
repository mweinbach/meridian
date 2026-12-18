import Foundation

/// Big-endian reads that fail with a plain message instead of trapping.
struct FontBytes {
    let bytes: [UInt8]
    let name: String

    func check(_ at: Int, _ count: Int) throws {
        guard at >= 0, count >= 0, at <= bytes.count - count else { throw ModelingError("The \(name) data is damaged or cut short") }
    }

    func u8(_ at: Int) throws -> Int { try check(at, 1); return Int(bytes[at]) }
    func u16(_ at: Int) throws -> Int { try check(at, 2); return Int(bytes[at]) << 8 | Int(bytes[at + 1]) }
    func i16(_ at: Int) throws -> Int { Int(Int16(truncatingIfNeeded: try u16(at))) }
    func u24(_ at: Int) throws -> Int { try check(at, 3); return Int(bytes[at]) << 16 | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) }
    func u32(_ at: Int) throws -> Int { try check(at, 4); return Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]) }
    func i32(_ at: Int) throws -> Int { Int(Int32(truncatingIfNeeded: try u32(at))) }
    func tag(_ at: Int) throws -> String { try check(at, 4); return String(decoding: bytes[at..<(at + 4)], as: UTF8.self) }
    func slice(_ at: Int, _ count: Int) throws -> [UInt8] { try check(at, count); return Array(bytes[at..<(at + count)]) }
}

/// A TrueType or OpenType font read in portable Swift: outlines from `glyf`
/// (with composites) or from `CFF` and `CFF2` (the default instance),
/// characters from `cmap` formats 4 and 12, advances from `hmtx`, and pair
/// kerning from `kern` and `GPOS`. The same bytes give the same outlines on
/// every platform.
public struct FontFile: Sendable {
    public let family: String
    public let postScriptName: String
    public let unitsPerEm: Int
    public let ascender, descender, lineGap: Int
    /// OS/2 fsType: the embedding permission bits.
    public let embedding: Int
    public let glyphCount: Int
    let characters: [UInt32: Int]
    let advances: [Int]
    let glyf: FontBytes?
    let loca: [Int]
    let cff: FontCFF?
    let kerning: FontKerning
    let ligatures: FontLigatures
    let variations: FontVariations?
    /// Normalized design coordinates, one per axis (empty or all 0 at the default instance).
    public private(set) var coordinates: [Double] = []

    /// Read a font file. A collection (.ttc) gives its font at `index`.
    public init(data: Data, index: Int = 0) throws {
        let file = FontBytes(bytes: [UInt8](data), name: "font")
        var start = 0
        if try file.tag(0) == "ttcf" {
            let count = try file.u32(8)
            guard (0..<count).contains(index) else { throw ModelingError("The font collection has \(count) fonts; there is no font \(index)") }
            start = try file.u32(12 + 4 * index)
        }
        let version = try file.u32(start)
        guard version == 0x0001_0000 || version == 0x4F54_544F || version == 0x7472_7565 else {
            throw ModelingError("This is not a TrueType or OpenType font")
        }
        var tables: [String: [UInt8]] = [:]
        for k in 0..<(try file.u16(start + 4)) {
            let record = start + 12 + 16 * k
            let tag = try file.tag(record), offset = try file.u32(record + 8), length = try file.u32(record + 12)
            tables[tag] = try file.slice(offset, length)
        }
        try self.init(tables: tables)
    }

    /// Read a font from its tables, keyed by four-letter tag.
    public init(tables: [String: [UInt8]]) throws {
        func table(_ tag: String) throws -> FontBytes {
            guard let bytes = tables[tag] else { throw ModelingError("The font has no \(tag.trimmingCharacters(in: .whitespaces)) table") }
            return FontBytes(bytes: bytes, name: "\(tag.trimmingCharacters(in: .whitespaces)) table")
        }
        let head = try table("head"), hhea = try table("hhea"), maxp = try table("maxp"), hmtx = try table("hmtx")
        unitsPerEm = try head.u16(18)
        guard (16...16384).contains(unitsPerEm) else { throw ModelingError("The font's units per em, \(unitsPerEm), is outside 16...16384") }
        glyphCount = try maxp.u16(4)
        ascender = try hhea.i16(4)
        descender = try hhea.i16(6)
        lineGap = try hhea.i16(8)
        let metrics = try hhea.u16(34)
        guard metrics >= 1 else { throw ModelingError("The font has no horizontal metrics") }
        var advances: [Int] = []
        advances.reserveCapacity(glyphCount)
        for g in 0..<glyphCount { advances.append(try hmtx.u16(4 * min(g, metrics - 1))) }
        self.advances = advances
        embedding = (try? table("OS/2")).flatMap { try? $0.u16(8) } ?? 0
        let names = (try? table("name")).map(FontFile.names) ?? [:]
        family = names[16] ?? names[1] ?? "Unnamed"
        postScriptName = names[6] ?? family
        characters = try FontFile.characterMap(try table("cmap"))
        if let bytes = tables["glyf"] {
            glyf = FontBytes(bytes: bytes, name: "glyf table")
            let index = try table("loca"), long = try head.i16(50) == 1
            loca = try (0...glyphCount).map { long ? try index.u32(4 * $0) : 2 * (try index.u16(2 * $0)) }
            cff = nil
        } else if let bytes = tables["CFF2"] ?? tables["CFF "] {
            glyf = nil
            loca = []
            cff = try FontCFF(FontBytes(bytes: bytes, name: tables["CFF2"] != nil ? "CFF2 table" : "CFF table"), unitsPerEm: unitsPerEm)
        } else {
            throw ModelingError("The font has no glyf, CFF or CFF2 outlines")
        }
        kerning = FontKerning(kern: tables["kern"].map { FontBytes(bytes: $0, name: "kern table") },
                              gpos: tables["GPOS"].map { FontBytes(bytes: $0, name: "GPOS table") })
        ligatures = FontLigatures(gsub: tables["GSUB"].map { FontBytes(bytes: $0, name: "GSUB table") })
        variations = try FontVariations(tables: tables, names: names)
    }

    /// Whether the font's licence bits let its outlines be copied into a saved scene.
    /// Restricted fonts (fsType 0x0002 with no looser bit) and bitmap-only fonts (0x0200) may not be.
    public var allowsCopyingOutlines: Bool {
        let restricted = embedding & 0x0002 != 0 && embedding & 0x000C == 0
        return !restricted && embedding & 0x0200 == 0
    }

    /// Why copying is refused, or nil when it is allowed.
    public var copyRefusal: String? {
        if embedding & 0x0200 != 0 {
            return "The font \(family) allows only bitmap embedding (OS/2 fsType 0x\(String(embedding, radix: 16))), so its outlines cannot be copied into the scene"
        }
        if !allowsCopyingOutlines {
            return "The font \(family) has restricted license embedding (OS/2 fsType 0x\(String(embedding, radix: 16))): its maker does not allow copying its outlines into other files. Add a font file you may use to the project as an asset instead"
        }
        return nil
    }

    public func glyph(for scalar: Unicode.Scalar) -> Int? { characters[scalar.value] }

    public func advance(_ glyph: Int) -> Int {
        guard advances.indices.contains(glyph) else { return 0 }
        guard let variations, coordinates.contains(where: { $0 != 0 }), let count = try? pointCount(glyph),
              let d = try? variations.deltas(glyph, count: count, ends: nil, original: [], coordinates: coordinates) else {
            return advances[glyph]
        }
        return max(0, advances[glyph] + Int((d[count + 1].x - d[count].x).rounded()))
    }

    // MARK: Variations

    /// The design axes of a variable font; empty for others.
    public var axes: [FontAxis] { variations?.axes ?? [] }

    /// The named instances of a variable font.
    public var instances: [FontInstance] { variations?.instances ?? [] }

    /// This font at a named instance and axis values by tag (in axis units, which override the instance's).
    /// Values beyond an axis's range are held to it.
    public func varied(instance: String? = nil, axes values: [String: Double] = [:]) throws -> FontFile {
        guard let variations else { throw ModelingError("The font \(family) is not a variable font: it has no fvar table") }
        guard cff == nil else {
            throw ModelingError("The font \(family) varies CFF2 outlines, which are read at their default only; "
                                + "use a TrueType (glyf) variable font")
        }
        var settings: [String: Double] = [:]
        if let instance {
            guard let found = variations.instances.first(where: { $0.name.caseInsensitiveCompare(instance) == .orderedSame }) else {
                let names = variations.instances.map(\.name).joined(separator: ", ")
                throw ModelingError("The font \(family) has no instance named \(instance); it has \(names)")
            }
            for (axis, value) in zip(variations.axes, found.coordinates) { settings[axis.tag] = value }
        }
        for (tag, value) in values { settings[tag] = value }
        var copy = self
        copy.coordinates = try variations.normalized(settings)
        return copy
    }

    /// The points of a glyph's own outline, or its component count for a composite.
    private func pointCount(_ glyph: Int) throws -> Int {
        guard let glyf, glyph + 1 < loca.count, loca[glyph + 1] > loca[glyph] else { return 0 }
        let start = loca[glyph], contours = try glyf.i16(start)
        if contours >= 0 { return contours == 0 ? 0 : try glyf.u16(start + 10 + 2 * (contours - 1)) + 1 }
        var count = 0, at = start + 10, more = true
        while more {
            let flags = try glyf.u16(at)
            at += 4 + (flags & 1 != 0 ? 4 : 2) + (flags & 0x08 != 0 ? 2 : flags & 0x40 != 0 ? 4 : flags & 0x80 != 0 ? 8 : 0)
            count += 1
            more = flags & 0x20 != 0 && count < 4096
        }
        return count
    }

    /// The standard (`liga`) ligature starting at `glyphs[start]`: how many glyphs it replaces and its glyph.
    public func ligature(_ glyphs: [Int], at start: Int) -> (count: Int, glyph: Int)? { ligatures.match(glyphs, at: start) }

    /// Kerning between two glyphs in font units, from GPOS pair positioning or the kern table.
    public func kerning(_ left: Int, _ right: Int) -> Int { kerning.value(left, right) }

    /// The outline of a glyph, contours closed.
    public func outline(_ glyph: Int) throws -> [OutlineStep] {
        guard (0..<glyphCount).contains(glyph) else { throw ModelingError("The font has no glyph \(glyph)") }
        if let cff { return try cff.outline(glyph) }
        let points = try trueTypePoints(glyph, depth: 0)
        return FontFile.steps(points)
    }

    // MARK: Tables

    private static func names(_ table: FontBytes) -> [Int: String] {
        var result: [Int: String] = [:]
        guard let count = try? table.u16(2), let storage = try? table.u16(4) else { return result }
        for k in 0..<count {
            let r = 6 + 12 * k
            guard let platform = try? table.u16(r), let encoding = try? table.u16(r + 2), let language = try? table.u16(r + 4),
                  let id = try? table.u16(r + 6), let length = try? table.u16(r + 8), let offset = try? table.u16(r + 10),
                  let bytes = try? table.slice(storage + offset, length) else { continue }
            if platform == 3 && (encoding == 1 || encoding == 10) && (language == 0x409 || result[id] == nil) {
                var units: [UInt16] = []
                for i in stride(from: 0, to: bytes.count - 1, by: 2) { units.append(UInt16(bytes[i]) << 8 | UInt16(bytes[i + 1])) }
                result[id] = String(decoding: units, as: UTF16.self)
            } else if platform == 1 && encoding == 0 && result[id] == nil {
                result[id] = String(decoding: bytes.map { $0 < 128 ? $0 : 63 }, as: UTF8.self)
            }
        }
        return result
    }

    /// Unicode scalar to glyph from the best Unicode subtable: format 12 first, then format 4.
    private static func characterMap(_ cmap: FontBytes) throws -> [UInt32: Int] {
        var candidates: [(rank: Int, offset: Int)] = []
        for k in 0..<(try cmap.u16(2)) {
            let platform = try cmap.u16(4 + 8 * k), encoding = try cmap.u16(6 + 8 * k), offset = try cmap.u32(8 + 8 * k)
            guard platform == 0 || (platform == 3 && (encoding == 1 || encoding == 10)) else { continue }
            let format = try cmap.u16(offset)
            if format == 12 { candidates.append((0, offset)) } else if format == 4 { candidates.append((1, offset)) }
        }
        guard let best = candidates.min(by: { $0.rank < $1.rank || ($0.rank == $1.rank && $0.offset < $1.offset) }) else {
            throw ModelingError("The font has no Unicode character map in format 4 or 12")
        }
        var map: [UInt32: Int] = [:]
        let o = best.offset
        if best.rank == 0 {
            let groups = try cmap.u32(o + 12)
            guard groups <= 1_000_000 else { throw ModelingError("The font's character map is damaged") }
            for g in 0..<groups {
                let first = try cmap.u32(o + 16 + 12 * g), last = try cmap.u32(o + 20 + 12 * g), glyph = try cmap.u32(o + 24 + 12 * g)
                guard last >= first, last - first < 0x110000 else { continue }
                for c in first...last { map[UInt32(c)] = glyph + (c - first) }
            }
        } else {
            let segments = try cmap.u16(o + 6) / 2
            let ends = o + 14, starts = ends + 2 * segments + 2, deltas = starts + 2 * segments, ranges = deltas + 2 * segments
            for s in 0..<segments {
                let end = try cmap.u16(ends + 2 * s), start = try cmap.u16(starts + 2 * s)
                let delta = try cmap.i16(deltas + 2 * s), range = try cmap.u16(ranges + 2 * s)
                guard start <= end, start != 0xFFFF else { continue }
                for c in start...end {
                    var glyph: Int
                    if range == 0 { glyph = (c + delta) & 0xFFFF }
                    else {
                        glyph = try cmap.u16(ranges + 2 * s + range + 2 * (c - start))
                        if glyph != 0 { glyph = (glyph + delta) & 0xFFFF }
                    }
                    if glyph != 0 { map[UInt32(c)] = glyph }
                }
            }
        }
        return map
    }

    // MARK: glyf

    struct Point { var x, y: Double; var on: Bool }

    /// Points and contour ends of a TrueType glyph, composites expanded.
    private func trueTypePoints(_ glyph: Int, depth: Int) throws -> (points: [Point], ends: [Int]) {
        guard depth < 8 else { throw ModelingError("Composite glyph \(glyph) nests too deeply") }
        guard let glyf, glyph + 1 < loca.count else { return ([], []) }
        let start = loca[glyph], end = loca[glyph + 1]
        guard end > start else { return ([], []) }
        let contours = try glyf.i16(start)
        if contours >= 0 {
            var ends: [Int] = []
            for k in 0..<contours { ends.append(try glyf.u16(start + 10 + 2 * k)) }
            let count = (ends.last ?? -1) + 1
            var at = start + 10 + 2 * contours
            at += 2 + (try glyf.u16(at))
            var flags: [Int] = []
            while flags.count < count {
                let flag = try glyf.u8(at)
                at += 1
                flags.append(flag)
                if flag & 8 != 0 {
                    let repeats = try glyf.u8(at)
                    at += 1
                    flags += [Int](repeating: flag, count: repeats)
                }
            }
            var xs: [Double] = [], ys: [Double] = [], value = 0
            for (shortBit, sameBit) in [(2, 16), (4, 32)] {
                value = 0
                for k in 0..<count {
                    let flag = flags[k]
                    if flag & shortBit != 0 {
                        let d = try glyf.u8(at)
                        at += 1
                        value += flag & sameBit != 0 ? d : -d
                    } else if flag & sameBit == 0 {
                        value += try glyf.i16(at)
                        at += 2
                    }
                    if shortBit == 2 { xs.append(Double(value)) } else { ys.append(Double(value)) }
                }
            }
            var points = (0..<count).map { Point(x: xs[$0], y: ys[$0], on: flags[$0] & 1 != 0) }
            if let variations, let d = try variations.deltas(glyph, count: count, ends: ends, original: points.map { D2($0.x, $0.y) },
                                                              coordinates: coordinates) {
                for k in points.indices { points[k].x += d[k].x; points[k].y += d[k].y }
            }
            return (points, ends)
        }
        let shifts = try variations?.deltas(glyph, count: try pointCount(glyph), ends: nil, original: [], coordinates: coordinates)
        var index = 0
        var points: [Point] = [], ends: [Int] = [], at = start + 10, more = true
        while more {
            let flags = try glyf.u16(at), component = try glyf.u16(at + 2)
            at += 4
            var arg1: Int, arg2: Int
            if flags & 1 != 0 {
                arg1 = flags & 2 != 0 ? try glyf.i16(at) : try glyf.u16(at)
                arg2 = flags & 2 != 0 ? try glyf.i16(at + 2) : try glyf.u16(at + 2)
                at += 4
            } else {
                arg1 = flags & 2 != 0 ? Int(Int8(truncatingIfNeeded: try glyf.u8(at))) : try glyf.u8(at)
                arg2 = flags & 2 != 0 ? Int(Int8(truncatingIfNeeded: try glyf.u8(at + 1))) : try glyf.u8(at + 1)
                at += 2
            }
            func f2dot14(_ v: Int) -> Double { Double(Int16(truncatingIfNeeded: v)) / 16384 }
            var a = 1.0, b = 0.0, c = 0.0, d = 1.0
            if flags & 0x08 != 0 { a = f2dot14(try glyf.u16(at)); d = a; at += 2 }
            else if flags & 0x40 != 0 { a = f2dot14(try glyf.u16(at)); d = f2dot14(try glyf.u16(at + 2)); at += 4 }
            else if flags & 0x80 != 0 {
                a = f2dot14(try glyf.u16(at)); b = f2dot14(try glyf.u16(at + 2))
                c = f2dot14(try glyf.u16(at + 4)); d = f2dot14(try glyf.u16(at + 6)); at += 8
            }
            let part = try trueTypePoints(component, depth: depth + 1)
            var moved = part.points.map { Point(x: a * $0.x + c * $0.y, y: b * $0.x + d * $0.y, on: $0.on) }
            var dx = 0.0, dy = 0.0
            if flags & 2 != 0 {
                dx = Double(arg1)
                dy = Double(arg2)
                if flags & 0x800 != 0 {
                    // Scaled component offset.
                    (dx, dy) = (a * dx + c * dy, b * dx + d * dy)
                }
            } else {
                // Point matching: the component's point arg2 lands on the parent's point arg1.
                guard points.indices.contains(arg1), moved.indices.contains(arg2) else {
                    throw ModelingError("Composite glyph \(glyph) matches a point it does not have")
                }
                dx = points[arg1].x - moved[arg2].x
                dy = points[arg1].y - moved[arg2].y
            }
            if flags & 2 != 0, let shifts, index < shifts.count - 4 { dx += shifts[index].x; dy += shifts[index].y }
            index += 1
            for k in moved.indices { moved[k].x += dx; moved[k].y += dy }
            let base = points.count
            points += moved
            ends += part.ends.map { $0 + base }
            more = flags & 0x20 != 0
        }
        return (points, ends)
    }

    /// Quadratic contours from on- and off-curve points, with implied on-curve midpoints.
    private static func steps(_ glyph: (points: [Point], ends: [Int])) -> [OutlineStep] {
        var result: [OutlineStep] = [], start = 0
        for end in glyph.ends {
            let contour = Array(glyph.points[start...end])
            start = end + 1
            guard contour.count >= 2 else { continue }
            let n = contour.count
            func p(_ k: Int) -> D2 { D2(contour[k % n].x, contour[k % n].y) }
            // Start on an on-curve point, or the midpoint of two off-curve ones.
            let first = contour.firstIndex { $0.on }
            let origin: D2, offset: Int
            if let first { origin = p(first); offset = first } else { origin = (p(0) + p(1)) / 2; offset = 0 }
            result.append(.move(origin))
            var control: D2?
            for step in 1...n {
                let k = (offset + step) % n, q = p(k)
                if contour[k].on {
                    if let c = control { result.append(.quad(c, q)) } else { result.append(.line(q)) }
                    control = nil
                } else if let c = control {
                    let mid = (c + q) / 2
                    result.append(.quad(c, mid))
                    control = q
                } else { control = q }
                if first == nil && step == n, let c = control { result.append(.quad(c, origin)) }
            }
            if first != nil, let c = control { result.append(.quad(c, origin)) }
            result.append(.close)
        }
        return result
    }
}
