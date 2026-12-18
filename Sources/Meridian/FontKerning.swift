import Foundation

/// Pair kerning from GPOS pair positioning (lookups of the `kern` feature,
/// formats 1 and 2, through extension lookups) or, when the font has none,
/// from a `kern` table format 0 in the Microsoft or Apple layout.
struct FontKerning: Sendable {
    enum Subtable: Sendable {
        case pairs([Int: [Int: Int]])
        case classes(coverage: Set<Int>, first: [Int: Int], second: [Int: Int], values: [[Int]])
    }

    /// GPOS lookups in order, each a list of subtables.
    var lookups: [[Subtable]] = []
    var table: [Int: [Int: Int]] = [:]

    init(kern: FontBytes?, gpos: FontBytes?) {
        if let gpos, let lookups = try? FontKerning.readGPOS(gpos), !lookups.isEmpty {
            self.lookups = lookups
        } else if let kern, let table = try? FontKerning.readKern(kern) {
            self.table = table
        }
    }

    func value(_ left: Int, _ right: Int) -> Int {
        if lookups.isEmpty { return table[left]?[right] ?? 0 }
        var total = 0
        for lookup in lookups {
            subtables: for subtable in lookup {
                switch subtable {
                case .pairs(let pairs):
                    if let v = pairs[left]?[right] { total += v; break subtables }
                case .classes(let coverage, let first, let second, let values):
                    guard coverage.contains(left) else { continue subtables }
                    let a = first[left] ?? 0, b = second[right] ?? 0
                    if values.indices.contains(a), values[a].indices.contains(b) { total += values[a][b] }
                    break subtables
                }
            }
        }
        return total
    }

    // MARK: kern

    static func readKern(_ t: FontBytes) throws -> [Int: [Int: Int]] {
        var result: [Int: [Int: Int]] = [:]
        let apple = try t.u16(0) == 1
        let count = apple ? try t.u32(4) : try t.u16(2)
        var at = apple ? 8 : 4
        for _ in 0..<min(count, 64) {
            let length: Int, format: Int, usable: Bool, body: Int
            if apple {
                length = try t.u32(at)
                let coverage = try t.u16(at + 4)
                format = coverage & 0xFF
                usable = coverage & 0xE000 == 0
                body = at + 8
            } else {
                length = try t.u16(at + 2)
                let coverage = try t.u16(at + 4)
                format = coverage >> 8
                usable = coverage & 1 == 1 && coverage & 4 == 0
                body = at + 6
            }
            if usable && format == 0 {
                let pairs = try t.u16(body)
                for k in 0..<pairs {
                    let r = body + 8 + 6 * k
                    let left = try t.u16(r), right = try t.u16(r + 2), value = try t.i16(r + 4)
                    if result[left]?[right] == nil { result[left, default: [:]][right] = value }
                }
            }
            guard length > 0 else { break }
            at += length
        }
        return result
    }

    // MARK: GPOS

    static func readGPOS(_ t: FontBytes) throws -> [[Subtable]] {
        let features = try t.u16(6), lookupList = try t.u16(8)
        var indices = Set<Int>()
        for k in 0..<(try t.u16(features)) {
            let record = features + 2 + 6 * k
            guard try t.tag(record) == "kern" else { continue }
            let feature = features + (try t.u16(record + 4))
            for i in 0..<(try t.u16(feature + 2)) { indices.insert(try t.u16(feature + 4 + 2 * i)) }
        }
        var result: [[Subtable]] = []
        for index in indices.sorted() {
            guard index < (try t.u16(lookupList)) else { continue }
            let lookup = lookupList + (try t.u16(lookupList + 2 + 2 * index))
            let type = try t.u16(lookup)
            var subtables: [Subtable] = []
            for s in 0..<(try t.u16(lookup + 4)) {
                var at = lookup + (try t.u16(lookup + 6 + 2 * s)), kind = type
                if type == 9 {
                    kind = try t.u16(at + 2)
                    at += try t.u32(at + 4)
                }
                guard kind == 2, let subtable = try pairPositioning(t, at) else { continue }
                subtables.append(subtable)
            }
            if !subtables.isEmpty { result.append(subtables) }
        }
        return result
    }

    static func valueSize(_ format: Int) -> Int { 2 * (format & 0xFF).nonzeroBitCount }

    /// The x advance in a value record, or 0 when the format has none.
    static func xAdvance(_ t: FontBytes, _ at: Int, _ format: Int) throws -> Int {
        guard format & 4 != 0 else { return 0 }
        return try t.i16(at + 2 * (format & 3).nonzeroBitCount)
    }

    static func pairPositioning(_ t: FontBytes, _ at: Int) throws -> Subtable? {
        let format = try t.u16(at)
        let covered = try coverage(t, at + (try t.u16(at + 2)))
        let format1 = try t.u16(at + 4), format2 = try t.u16(at + 6)
        let size1 = valueSize(format1), size2 = valueSize(format2)
        if format == 1 {
            var pairs: [Int: [Int: Int]] = [:]
            for (k, first) in covered.enumerated() where k < (try t.u16(at + 8)) {
                let set = at + (try t.u16(at + 10 + 2 * k))
                var row: [Int: Int] = [:]
                for r in 0..<(try t.u16(set)) {
                    let record = set + 2 + r * (2 + size1 + size2)
                    let second = try t.u16(record)
                    if row[second] == nil { row[second] = try xAdvance(t, record + 2, format1) }
                }
                pairs[first] = row
            }
            return .pairs(pairs)
        }
        if format == 2 {
            let first = try classes(t, at + (try t.u16(at + 8))), second = try classes(t, at + (try t.u16(at + 10)))
            let count1 = try t.u16(at + 12), count2 = try t.u16(at + 14)
            guard count1 * count2 <= 1_000_000 else { return nil }
            var values: [[Int]] = []
            for a in 0..<count1 {
                var row: [Int] = []
                for b in 0..<count2 {
                    row.append(try xAdvance(t, at + 16 + (a * count2 + b) * (size1 + size2), format1))
                }
                values.append(row)
            }
            return .classes(coverage: Set(covered), first: first, second: second, values: values)
        }
        return nil
    }

    /// Glyphs of a coverage table, in coverage index order.
    static func coverage(_ t: FontBytes, _ at: Int) throws -> [Int] {
        let format = try t.u16(at), count = try t.u16(at + 2)
        var glyphs: [Int] = []
        if format == 1 {
            for k in 0..<count { glyphs.append(try t.u16(at + 4 + 2 * k)) }
        } else if format == 2 {
            var ranges: [(start: Int, end: Int, index: Int)] = []
            for k in 0..<count {
                let r = at + 4 + 6 * k
                ranges.append((try t.u16(r), try t.u16(r + 2), try t.u16(r + 4)))
            }
            let total = ranges.map { $0.index + max(0, $0.end - $0.start + 1) }.max() ?? 0
            glyphs = [Int](repeating: -1, count: total)
            for range in ranges where range.end >= range.start {
                for g in range.start...range.end { glyphs[range.index + g - range.start] = g }
            }
        }
        return glyphs
    }

    static func classes(_ t: FontBytes, _ at: Int) throws -> [Int: Int] {
        var result: [Int: Int] = [:]
        let format = try t.u16(at)
        if format == 1 {
            let start = try t.u16(at + 2)
            for k in 0..<(try t.u16(at + 4)) { result[start + k] = try t.u16(at + 6 + 2 * k) }
        } else if format == 2 {
            for k in 0..<(try t.u16(at + 2)) {
                let r = at + 4 + 6 * k, start = try t.u16(r), end = try t.u16(r + 2), value = try t.u16(r + 4)
                if end >= start { for g in start...end { result[g] = value } }
            }
        }
        return result
    }
}
