import Foundation

/// Standard ligatures from GSUB: the ligature substitutions (lookup type 4, also
/// through extension lookups) of the `liga` feature, such as fi, fl, ff, ffi and ffl.
struct FontLigatures: Sendable {
    /// For a first component glyph: the other components and the ligature glyph, in the font's order.
    var table: [Int: [(rest: [Int], glyph: Int)]] = [:]

    init(gsub: FontBytes?) {
        guard let gsub, let table = try? FontLigatures.read(gsub) else { return }
        self.table = table
    }

    /// The ligature that starts at `glyphs[start]`: how many glyphs it replaces and its glyph.
    func match(_ glyphs: [Int], at start: Int) -> (count: Int, glyph: Int)? {
        guard let candidates = table[glyphs[start]] else { return nil }
        for (rest, glyph) in candidates where start + rest.count < glyphs.count {
            if rest.indices.allSatisfy({ glyphs[start + 1 + $0] == rest[$0] }) { return (rest.count + 1, glyph) }
        }
        return nil
    }

    static func read(_ t: FontBytes) throws -> [Int: [(rest: [Int], glyph: Int)]] {
        let features = try t.u16(6), lookupList = try t.u16(8)
        var indices = Set<Int>()
        for k in 0..<(try t.u16(features)) {
            let record = features + 2 + 6 * k
            guard try t.tag(record) == "liga" else { continue }
            let feature = features + (try t.u16(record + 4))
            for i in 0..<(try t.u16(feature + 2)) { indices.insert(try t.u16(feature + 4 + 2 * i)) }
        }
        let lookups = try t.u16(lookupList)
        /// The subtables of a lookup with their kinds, extension lookups unwrapped.
        func subtables(_ index: Int) throws -> [(kind: Int, at: Int)] {
            let lookup = lookupList + (try t.u16(lookupList + 2 + 2 * index)), type = try t.u16(lookup)
            return try (0..<(try t.u16(lookup + 4))).map { s in
                let at = lookup + (try t.u16(lookup + 6 + 2 * s))
                return type == 7 ? (try t.u16(at + 2), at + (try t.u32(at + 4))) : (type, at)
            }
        }
        var result: [Int: [(rest: [Int], glyph: Int)]] = [:], total = 0
        for index in indices.sorted() where index < lookups {
            for (kind, at) in try subtables(index) {
                guard kind == 4, try t.u16(at) == 1 else { continue }
                let covered = try FontKerning.coverage(t, at + (try t.u16(at + 2)))
                for (k, first) in covered.enumerated() where k < (try t.u16(at + 4)) && first >= 0 {
                    let set = at + (try t.u16(at + 6 + 2 * k))
                    for l in 0..<(try t.u16(set)) {
                        let ligature = set + (try t.u16(set + 2 + 2 * l))
                        let glyph = try t.u16(ligature), count = try t.u16(ligature + 2)
                        guard (2...8).contains(count) else { continue }
                        let rest = try (0..<(count - 1)).map { try t.u16(ligature + 4 + 2 * $0) }
                        result[first, default: []].append((rest, glyph))
                        total += 1
                        guard total <= 65536 else { return result }
                    }
                }
            }
        }
        // Longest first, so ffi wins over ff when lookups list them apart.
        return result.mapValues { list in
            let order = list.indices.sorted { a, b in
                let la = list[a].rest.count, lb = list[b].rest.count
                return la != lb ? la > lb : a < b
            }
            return order.map { list[$0] }
        }
    }
}
