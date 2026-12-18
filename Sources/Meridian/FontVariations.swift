import Foundation

/// One design axis of a variable font, from `fvar`, in the axis's own units.
public struct FontAxis: Sendable, Equatable {
    public let tag: String
    public let minimum, defaultValue, maximum: Double
}

/// A named instance of a variable font, such as Bold or Condensed Light, from `fvar`.
public struct FontInstance: Sendable, Equatable {
    public let name: String
    /// One value per axis, in axis order and units.
    public let coordinates: [Double]
}

/// A variable TrueType font's axes (`fvar`), axis remapping (`avar`) and glyph
/// point deltas (`gvar`). Advances vary through the deltas of the phantom points;
/// `HVAR` is not read.
struct FontVariations: Sendable {
    let axes: [FontAxis]
    let instances: [FontInstance]
    /// Per axis: normalized coordinate pairs (from, to) of the `avar` segment map.
    let maps: [[(Double, Double)]]
    let gvar: FontBytes?
    let sharedTuples: [[Double]]
    let dataStart: Int
    let offsets: [Int]

    init?(tables: [String: [UInt8]], names: [Int: String]) throws {
        guard let fvarBytes = tables["fvar"] else { return nil }
        let fvar = FontBytes(bytes: fvarBytes, name: "fvar table")
        let start = try fvar.u16(4), count = try fvar.u16(8), size = try fvar.u16(10)
        let instanceCount = try fvar.u16(12), instanceSize = try fvar.u16(14)
        guard count >= 1, count <= 64, size >= 20 else { return nil }
        func fixed(_ at: Int) throws -> Double { Double(try fvar.i32(at)) / 65536 }
        var axes: [FontAxis] = []
        for k in 0..<count {
            let r = start + k * size
            axes.append(FontAxis(tag: try fvar.tag(r), minimum: try fixed(r + 4), defaultValue: try fixed(r + 8), maximum: try fixed(r + 12)))
        }
        var instances: [FontInstance] = []
        let first = start + count * size
        if instanceSize >= 4 + 4 * count {
            for k in 0..<min(instanceCount, 1024) {
                let r = first + k * instanceSize
                guard let name = names[try fvar.u16(r)] else { continue }
                instances.append(FontInstance(name: name, coordinates: try (0..<count).map { try fixed(r + 4 + 4 * $0) }))
            }
        }
        self.axes = axes
        self.instances = instances
        var maps = [[(Double, Double)]](repeating: [], count: count)
        if let bytes = tables["avar"] {
            let avar = FontBytes(bytes: bytes, name: "avar table")
            var at = 8
            for k in 0..<min(count, try avar.u16(6)) {
                let pairs = try avar.u16(at)
                maps[k] = try (0..<pairs).map { (Double(try avar.i16(at + 2 + 4 * $0)) / 16384, Double(try avar.i16(at + 4 + 4 * $0)) / 16384) }
                at += 2 + 4 * pairs
            }
        }
        self.maps = maps
        if let bytes = tables["gvar"] {
            let gvar = FontBytes(bytes: bytes, name: "gvar table")
            guard try gvar.u16(4) == count else { throw ModelingError("The font's gvar and fvar tables disagree on the axis count") }
            let shared = try gvar.u16(6), sharedAt = try gvar.u32(8), glyphs = try gvar.u16(12)
            let long = try gvar.u16(14) & 1 != 0
            sharedTuples = try (0..<shared).map { s in try (0..<count).map { Double(try gvar.i16(sharedAt + 2 * (s * count + $0))) / 16384 } }
            dataStart = try gvar.u32(16)
            offsets = try (0...glyphs).map { long ? try gvar.u32(20 + 4 * $0) : 2 * (try gvar.u16(20 + 2 * $0)) }
            self.gvar = gvar
        } else {
            gvar = nil
            sharedTuples = []
            dataStart = 0
            offsets = []
        }
    }

    /// Normalized coordinates (-1...1, after `avar`, to 1/16384) for axis values given by tag; others stay at their default.
    func normalized(_ values: [String: Double]) throws -> [Double] {
        for tag in values.keys.sorted() where !axes.contains(where: { $0.tag == tag }) {
            throw ModelingError("The font has no \(tag) axis; its axes are \(axes.map(\.tag).joined(separator: ", "))")
        }
        return axes.enumerated().map { k, axis in
            let value = min(max(values[axis.tag] ?? axis.defaultValue, axis.minimum), axis.maximum)
            var n = 0.0
            if value < axis.defaultValue, axis.defaultValue > axis.minimum {
                n = (value - axis.defaultValue) / (axis.defaultValue - axis.minimum)
            }
            if value > axis.defaultValue, axis.maximum > axis.defaultValue {
                n = (value - axis.defaultValue) / (axis.maximum - axis.defaultValue)
            }
            let map = maps[k]
            if map.count >= 2, let upper = map.firstIndex(where: { $0.0 >= n }) {
                if upper == 0 { n = map[0].1 } else {
                    let (x0, y0) = map[upper - 1], (x1, y1) = map[upper]
                    n = x1 == x0 ? y1 : y0 + (n - x0) * (y1 - y0) / (x1 - x0)
                }
            }
            return (n * 16384).rounded() / 16384
        }
    }

    /// Deltas for glyph `glyph` at normalized `coordinates`: one per point (`count` of them, the outline's
    /// points or a composite's components) and then the four phantom points. `ends` gives contour ends for
    /// inferring the deltas of points a variation leaves out; `original` their positions. Nil when nothing varies.
    func deltas(_ glyph: Int, count: Int, ends: [Int]?, original: [D2], coordinates: [Double]) throws -> [D2]? {
        guard let gvar, glyph + 1 < offsets.count, offsets[glyph + 1] > offsets[glyph], coordinates.contains(where: { $0 != 0 }) else {
            return nil
        }
        let axisCount = axes.count, total = count + 4
        let base = dataStart + offsets[glyph]
        let header = try gvar.u16(base), tuples = header & 0x0FFF
        var serial = base + (try gvar.u16(base + 2))
        var shared: [Int]?
        if header & 0x8000 != 0 { shared = try Self.points(gvar, &serial, total: total) }
        var result = [D2](repeating: D2(0, 0), count: total), at = base + 4
        for _ in 0..<tuples {
            let size = try gvar.u16(at), index = try gvar.u16(at + 2)
            at += 4
            var peak: [Double]
            if index & 0x8000 != 0 {
                peak = try (0..<axisCount).map { Double(try gvar.i16(at + 2 * $0)) / 16384 }
                at += 2 * axisCount
            } else {
                guard (index & 0x0FFF) < sharedTuples.count else { throw ModelingError("The font's gvar table is damaged") }
                peak = sharedTuples[index & 0x0FFF]
            }
            var startTuple: [Double]?, endTuple: [Double]?
            if index & 0x4000 != 0 {
                startTuple = try (0..<axisCount).map { Double(try gvar.i16(at + 2 * $0)) / 16384 }
                endTuple = try (0..<axisCount).map { Double(try gvar.i16(at + 2 * (axisCount + $0))) / 16384 }
                at += 4 * axisCount
            }
            let here = serial
            serial += size
            let scale = Self.scalar(peak, startTuple, endTuple, coordinates)
            guard scale != 0 else { continue }
            var cursor = here
            let numbers = index & 0x2000 != 0 ? try Self.points(gvar, &cursor, total: total) : shared
            let listed = numbers ?? Array(0..<total)
            let xs = try Self.values(gvar, &cursor, count: listed.count), ys = try Self.values(gvar, &cursor, count: listed.count)
            var tuple = [D2](repeating: D2(0, 0), count: total), touched = [Bool](repeating: false, count: total)
            for (k, p) in listed.enumerated() where p < total {
                tuple[p] = D2(Double(xs[k]), Double(ys[k]))
                touched[p] = true
            }
            if numbers != nil, let ends { Self.infer(&tuple, touched: touched, ends: ends, original: original) }
            for p in 0..<total { result[p] += tuple[p] * scale }
        }
        return result
    }

    /// How much a variation with this peak (and optional intermediate region) applies at `coordinates`.
    static func scalar(_ peak: [Double], _ start: [Double]?, _ end: [Double]?, _ coordinates: [Double]) -> Double {
        var s = 1.0
        for (k, p) in peak.enumerated() where p != 0 {
            let v = coordinates[k]
            if v == p { continue }
            if let start, let end {
                if v < start[k] || v > end[k] { return 0 }
                s *= v < p ? (p == start[k] ? 1 : (v - start[k]) / (p - start[k])) : (p == end[k] ? 1 : (end[k] - v) / (end[k] - p))
            } else {
                if v == 0 || v < min(0, p) || v > max(0, p) { return 0 }
                s *= v / p
            }
        }
        return s
    }

    /// Packed point numbers; nil means every point.
    static func points(_ t: FontBytes, _ at: inout Int, total: Int) throws -> [Int]? {
        var count = try t.u8(at)
        at += 1
        if count == 0 { return nil }
        if count & 0x80 != 0 { count = (count & 0x7F) << 8 | (try t.u8(at)); at += 1 }
        var result: [Int] = [], last = 0
        while result.count < count {
            let control = try t.u8(at)
            at += 1
            let run = (control & 0x7F) + 1, words = control & 0x80 != 0
            for _ in 0..<run where result.count < count {
                last += words ? try t.u16(at) : try t.u8(at)
                at += words ? 2 : 1
                result.append(last)
            }
        }
        return result
    }

    /// Packed deltas.
    static func values(_ t: FontBytes, _ at: inout Int, count: Int) throws -> [Int] {
        var result: [Int] = []
        result.reserveCapacity(count)
        while result.count < count {
            let control = try t.u8(at)
            at += 1
            let run = (control & 0x3F) + 1
            for _ in 0..<run where result.count < count {
                if control & 0x80 != 0 { result.append(0) }
                else if control & 0x40 != 0 { result.append(try t.i16(at)); at += 2 }
                else { result.append(Int(Int8(truncatingIfNeeded: try t.u8(at)))); at += 1 }
            }
        }
        return result
    }

    /// Deltas of the outline points a variation leaves out, interpolated from the touched points of each contour
    /// around them (each axis on its own), as TrueType's IUP instruction does.
    static func infer(_ deltas: inout [D2], touched: [Bool], ends: [Int], original: [D2]) {
        var first = 0
        for end in ends where end < original.count {
            let range = Array(first...end)
            first = end + 1
            let marked = range.filter { touched[$0] }
            guard !marked.isEmpty else { continue }
            if marked.count == 1 {
                for p in range where !touched[p] { deltas[p] = deltas[marked[0]] }
                continue
            }
            for (k, a) in marked.enumerated() {
                let b = marked[(k + 1) % marked.count]
                var p = a == range.last! ? range[0] : a + 1
                while p != b {
                    for axis in 0..<2 {
                        var (x1, d1, x2, d2) = (original[a][axis], deltas[a][axis], original[b][axis], deltas[b][axis])
                        if x1 > x2 { swap(&x1, &x2); swap(&d1, &d2) }
                        let x = original[p][axis]
                        if x <= x1 { deltas[p][axis] = d1 }
                        else if x >= x2 { deltas[p][axis] = d2 }
                        else { deltas[p][axis] = d1 + (x - x1) * (d2 - d1) / (x2 - x1) }
                    }
                    p = p == range.last! ? range[0] : p + 1
                }
            }
        }
    }
}
