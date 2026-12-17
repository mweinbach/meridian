import Foundation

/// Outlines from a `CFF` or `CFF2` table: Type 2 charstrings with local and
/// global subroutines, hint masks and flex, CID-keyed fonts through FDSelect,
/// and for CFF2 the default instance of a variable font (blend deltas dropped).
struct FontCFF: Sendable {
    let table: FontBytes
    let version: Int
    let charStrings: [Range<Int>]
    let globalSubrs: [Range<Int>]
    /// Local subroutines per font dict.
    let localSubrs: [[Range<Int>]]
    let fdSelect: [Int]
    /// Region counts per variation data index (CFF2).
    let regionCounts: [Int]
    let scale: Double

    init(_ table: FontBytes, unitsPerEm: Int) throws {
        self.table = table
        version = try table.u8(0)
        guard version == 1 || version == 2 else { throw ModelingError("The CFF table has version \(version); versions 1 and 2 are read") }
        let topDict: [Int: [Double]]
        let globalStart: Int
        if version == 1 {
            let names = try FontCFF.index(table, at: try table.u8(2), cff2: false)
            let tops = try FontCFF.index(table, at: names.end, cff2: false)
            let strings = try FontCFF.index(table, at: tops.end, cff2: false)
            guard let first = tops.items.first else { throw ModelingError("The CFF table has no font") }
            topDict = try FontCFF.dict(table, first, regions: [])
            globalStart = strings.end
        } else {
            let start = try table.u8(2), length = try table.u16(3)
            topDict = try FontCFF.dict(table, start..<(start + length), regions: [])
            globalStart = start + length
        }
        globalSubrs = try FontCFF.index(table, at: globalStart, cff2: version == 2).items
        guard let charStringsAt = topDict[17]?.first else { throw ModelingError("The CFF table has no CharStrings") }
        charStrings = try FontCFF.index(table, at: Int(charStringsAt), cff2: version == 2).items

        var regionCounts: [Int] = []
        if let store = topDict[24]?.first {
            let base = Int(store) + 2
            let count = try table.u16(base + 6)
            for k in 0..<count {
                let data = base + (try table.u32(base + 8 + 4 * k))
                regionCounts.append(try table.u16(data + 4))
            }
        }
        self.regionCounts = regionCounts

        // Private dicts: one per FDArray entry, or the top dict's own.
        var privates: [[Int: [Double]]] = []
        if let fdArray = topDict[1236]?.first {
            for item in try FontCFF.index(table, at: Int(fdArray), cff2: version == 2).items {
                let fd = try FontCFF.dict(table, item, regions: regionCounts)
                privates.append(try FontCFF.privateDict(table, fd, regions: regionCounts))
            }
        } else {
            privates.append(try FontCFF.privateDict(table, topDict, regions: regionCounts))
        }
        var locals: [[Range<Int>]] = []
        for item in privates {
            if let subrs = item[19]?.first, let base = item[-1]?.first {
                locals.append(try FontCFF.index(table, at: Int(base) + Int(subrs), cff2: version == 2).items)
            } else {
                locals.append([])
            }
        }
        localSubrs = locals

        var select = [Int](repeating: 0, count: charStrings.count)
        if let at = topDict[1237]?.first {
            let o = Int(at), format = try table.u8(o)
            switch format {
            case 0:
                for g in select.indices { select[g] = try table.u8(o + 1 + g) }
            case 3, 4:
                let wide = format == 4
                let ranges = wide ? try table.u32(o + 1) : try table.u16(o + 1)
                var at = o + (wide ? 5 : 3)
                for _ in 0..<ranges {
                    let first = wide ? try table.u32(at) : try table.u16(at)
                    let fd = wide ? try table.u16(at + 4) : try table.u8(at + 2)
                    at += wide ? 6 : 3
                    let next = wide ? try table.u32(at) : try table.u16(at)
                    for g in first..<max(first, min(next, select.count)) { select[g] = fd }
                }
            default:
                throw ModelingError("The CFF FDSelect has format \(format); formats 0, 3 and 4 are read")
            }
            guard select.allSatisfy({ $0 < max(1, privates.count) }) else { throw ModelingError("The CFF FDSelect names a font dict it does not have") }
        }
        fdSelect = select
        if let matrix = topDict[1207], matrix.count == 6, matrix[0] != 0 {
            scale = matrix[0] * Double(unitsPerEm)
        } else {
            scale = 1
        }
    }

    // MARK: Structures

    struct Index { var items: [Range<Int>]; var end: Int }

    static func index(_ t: FontBytes, at: Int, cff2: Bool) throws -> Index {
        let count = cff2 ? try t.u32(at) : try t.u16(at)
        let head = cff2 ? 4 : 2
        if count == 0 { return Index(items: [], end: at + head) }
        guard count <= 1_000_000 else { throw ModelingError("The CFF table is damaged") }
        let size = try t.u8(at + head)
        guard (1...4).contains(size) else { throw ModelingError("The CFF table is damaged") }
        func offset(_ k: Int) throws -> Int {
            var v = 0
            for b in 0..<size { v = v << 8 | (try t.u8(at + head + 1 + k * size + b)) }
            return v
        }
        let data = at + head + 1 + (count + 1) * size - 1
        var items: [Range<Int>] = []
        items.reserveCapacity(count)
        var previous = try offset(0)
        for k in 1...count {
            let next = try offset(k)
            guard next >= previous else { throw ModelingError("The CFF table is damaged") }
            items.append((data + previous)..<(data + next))
            previous = next
        }
        try t.check(data, previous)
        return Index(items: items, end: data + previous)
    }

    /// A DICT as operator to operands. Escaped operators are 1200 + the second byte.
    static func dict(_ t: FontBytes, _ range: Range<Int>, regions: [Int]) throws -> [Int: [Double]] {
        var result: [Int: [Double]] = [:], stack: [Double] = [], at = range.lowerBound, vsindex = 0
        while at < range.upperBound {
            let b = try t.u8(at)
            if b <= 24 {
                var op = b
                at += 1
                if b == 12 { op = 1200 + (try t.u8(at)); at += 1 }
                if op == 22 { vsindex = Int(stack.last ?? 0) }
                if op == 23 {
                    // blend: keep the default values only.
                    let n = Int(stack.popLast() ?? 0), k = regions.indices.contains(vsindex) ? regions[vsindex] : 0
                    guard n >= 0, stack.count >= n * (k + 1) else { throw ModelingError("The CFF2 table has a damaged blend") }
                    let base = stack.count - n * (k + 1)
                    stack = Array(stack[0..<(base + n)])
                    continue
                }
                result[op] = stack
                stack = []
            } else if b == 28 {
                stack.append(Double(try t.i16(at + 1))); at += 3
            } else if b == 29 {
                stack.append(Double(try t.i32(at + 1))); at += 5
            } else if b == 30 {
                at += 1
                var text = "", done = false
                while !done {
                    let byte = try t.u8(at)
                    at += 1
                    for nibble in [byte >> 4, byte & 15] {
                        switch nibble {
                        case 0...9: text += String(nibble)
                        case 10: text += "."
                        case 11: text += "E"
                        case 12: text += "E-"
                        case 14: text += "-"
                        case 15: done = true
                        default: break
                        }
                        if done { break }
                    }
                }
                stack.append(Double(text) ?? 0)
            } else if b >= 32 && b <= 246 {
                stack.append(Double(b - 139)); at += 1
            } else if b >= 247 && b <= 250 {
                stack.append(Double((b - 247) * 256 + (try t.u8(at + 1)) + 108)); at += 2
            } else if b >= 251 && b <= 254 {
                stack.append(Double(-(b - 251) * 256 - (try t.u8(at + 1)) - 108)); at += 2
            } else {
                throw ModelingError("The CFF table has a damaged DICT")
            }
        }
        return result
    }

    /// The private dict named by a font dict, with its own start stored under key -1.
    static func privateDict(_ t: FontBytes, _ fd: [Int: [Double]], regions: [Int]) throws -> [Int: [Double]] {
        guard let entry = fd[18], entry.count == 2 else { return [:] }
        let size = Int(entry[0]), offset = Int(entry[1])
        var result = try dict(t, offset..<(offset + size), regions: regions)
        result[-1] = [Double(offset)]
        return result
    }

    static func bias(_ count: Int) -> Int { count < 1240 ? 107 : count < 33900 ? 1131 : 32768 }

    // MARK: Charstrings

    func outline(_ glyph: Int) throws -> [OutlineStep] {
        guard charStrings.indices.contains(glyph) else { throw ModelingError("The font has no glyph \(glyph)") }
        var run = Run(cff: self, locals: localSubrs.isEmpty ? [] : localSubrs[min(fdSelect[glyph], localSubrs.count - 1)])
        try run.execute(charStrings[glyph], depth: 0)
        run.closeContour()
        if scale != 1 {
            return run.steps.map {
                switch $0 {
                case .move(let p): .move(p * scale)
                case .line(let p): .line(p * scale)
                case .quad(let a, let b): .quad(a * scale, b * scale)
                case .cubic(let a, let b, let c): .cubic(a * scale, b * scale, c * scale)
                case .close: .close
                }
            }
        }
        return run.steps
    }

    /// One charstring interpreter run.
    struct Run {
        let cff: FontCFF
        let locals: [Range<Int>]
        var stack: [Double] = []
        var steps: [OutlineStep] = []
        var point = D2(0, 0)
        var open = false
        var stems = 0
        var widthSeen = false
        var vsindex = 0
        var transient = [Double](repeating: 0, count: 32)
        var ended = false

        init(cff: FontCFF, locals: [Range<Int>]) {
            self.cff = cff
            self.locals = locals
            widthSeen = cff.version == 2
        }

        mutating func closeContour() {
            if open { steps.append(.close) }
            open = false
        }

        mutating func move(_ d: D2) {
            closeContour()
            point += d
            steps.append(.move(point))
            open = true
        }

        mutating func line(_ d: D2) {
            point += d
            steps.append(.line(point))
        }

        mutating func curve(_ a: D2, _ b: D2, _ c: D2) {
            let p1 = point + a, p2 = p1 + b, p3 = p2 + c
            steps.append(.cubic(p1, p2, p3))
            point = p3
        }

        /// Drop the leading width argument the first stack-clearing operator may carry.
        mutating func width(_ expectedEven: Bool, _ expected: Int? = nil) {
            guard !widthSeen else { return }
            widthSeen = true
            if let expected {
                if stack.count > expected { stack.removeFirst() }
            } else if expectedEven && stack.count % 2 == 1 {
                stack.removeFirst()
            }
        }

        mutating func execute(_ range: Range<Int>, depth: Int) throws {
            guard depth <= 10 else { throw ModelingError("The CFF glyph nests subroutines too deeply") }
            let t = cff.table
            var at = range.lowerBound
            while at < range.upperBound && !ended {
                let b = try t.u8(at)
                at += 1
                if b >= 32 || b == 28 || b == 255 {
                    if b == 28 { stack.append(Double(try t.i16(at))); at += 2 }
                    else if b <= 246 { stack.append(Double(b - 139)) }
                    else if b <= 250 { stack.append(Double((b - 247) * 256 + (try t.u8(at)) + 108)); at += 1 }
                    else if b <= 254 { stack.append(Double(-(b - 251) * 256 - (try t.u8(at)) - 108)); at += 1 }
                    else { stack.append(Double(try t.i32(at)) / 65536); at += 4 }
                    guard stack.count <= 513 else { throw ModelingError("The CFF glyph overflows its argument stack") }
                    continue
                }
                switch b {
                case 1, 3, 18, 23:
                    width(true)
                    stems += stack.count / 2
                    stack = []
                case 19, 20:
                    width(true)
                    stems += stack.count / 2
                    stack = []
                    at += (stems + 7) / 8
                case 21:
                    width(false, 2)
                    try need(2)
                    move(D2(stack[0], stack[1]))
                    stack = []
                case 22:
                    width(false, 1)
                    try need(1)
                    move(D2(stack[0], 0))
                    stack = []
                case 4:
                    width(false, 1)
                    try need(1)
                    move(D2(0, stack[0]))
                    stack = []
                case 5:
                    var k = 0
                    while k + 1 < stack.count { line(D2(stack[k], stack[k + 1])); k += 2 }
                    stack = []
                case 6, 7:
                    var horizontal = b == 6
                    for v in stack {
                        line(horizontal ? D2(v, 0) : D2(0, v))
                        horizontal.toggle()
                    }
                    stack = []
                case 8:
                    var k = 0
                    while k + 5 < stack.count {
                        curve(D2(stack[k], stack[k + 1]), D2(stack[k + 2], stack[k + 3]), D2(stack[k + 4], stack[k + 5]))
                        k += 6
                    }
                    stack = []
                case 24:
                    var k = 0
                    while k + 5 < stack.count - 2 {
                        curve(D2(stack[k], stack[k + 1]), D2(stack[k + 2], stack[k + 3]), D2(stack[k + 4], stack[k + 5]))
                        k += 6
                    }
                    if k + 1 < stack.count { line(D2(stack[k], stack[k + 1])) }
                    stack = []
                case 25:
                    var k = 0
                    while k + 1 < stack.count - 6 { line(D2(stack[k], stack[k + 1])); k += 2 }
                    if k + 5 < stack.count {
                        curve(D2(stack[k], stack[k + 1]), D2(stack[k + 2], stack[k + 3]), D2(stack[k + 4], stack[k + 5]))
                    }
                    stack = []
                case 26, 27:
                    // vvcurveto, hhcurveto
                    var k = 0, first = 0.0
                    if stack.count % 4 == 1 { first = stack[0]; k = 1 }
                    while k + 3 < stack.count {
                        if b == 26 {
                            curve(D2(first, stack[k]), D2(stack[k + 1], stack[k + 2]), D2(0, stack[k + 3]))
                        } else {
                            curve(D2(stack[k], first), D2(stack[k + 1], stack[k + 2]), D2(stack[k + 3], 0))
                        }
                        first = 0
                        k += 4
                    }
                    stack = []
                case 30, 31:
                    // vhcurveto, hvcurveto
                    var horizontal = b == 31, k = 0
                    while k + 3 < stack.count {
                        let last = k + 4 == stack.count - 1 ? stack[k + 4] : 0
                        if horizontal {
                            curve(D2(stack[k], 0), D2(stack[k + 1], stack[k + 2]), D2(last, stack[k + 3]))
                        } else {
                            curve(D2(0, stack[k]), D2(stack[k + 1], stack[k + 2]), D2(stack[k + 3], last))
                        }
                        horizontal.toggle()
                        k += 4
                    }
                    stack = []
                case 10, 29:
                    let subrs = b == 10 ? locals : cff.globalSubrs
                    guard let n = stack.popLast() else { throw ModelingError("The CFF glyph calls a subroutine with no index") }
                    let k = Int(n) + FontCFF.bias(subrs.count)
                    guard subrs.indices.contains(k) else { throw ModelingError("The CFF glyph calls a subroutine it does not have") }
                    try execute(subrs[k], depth: depth + 1)
                case 11:
                    return
                case 14:
                    // endchar; a width may lead, and the 4-argument accent form draws only its base.
                    width(false, stack.count >= 4 ? 4 : 0)
                    closeContour()
                    stack = []
                    ended = true
                case 15:
                    vsindex = Int(stack.popLast() ?? 0)
                case 16:
                    let n = Int(stack.popLast() ?? 0)
                    let k = cff.regionCounts.indices.contains(vsindex) ? cff.regionCounts[vsindex] : 0
                    guard n >= 0, stack.count >= n * (k + 1) else { throw ModelingError("The CFF2 glyph has a damaged blend") }
                    let base = stack.count - n * (k + 1)
                    stack = Array(stack[0..<(base + n)])
                case 12:
                    let e = try t.u8(at)
                    at += 1
                    try escape(e)
                default:
                    throw ModelingError("The CFF glyph uses reserved operator \(b)")
                }
            }
        }

        func need(_ n: Int) throws {
            guard stack.count >= n else { throw ModelingError("The CFF glyph has too few arguments") }
        }

        mutating func escape(_ e: Int) throws {
            func pop() throws -> Double {
                guard let v = stack.popLast() else { throw ModelingError("The CFF glyph has too few arguments") }
                return v
            }
            switch e {
            case 34:
                try need(7)
                let s = stack
                curve(D2(s[0], 0), D2(s[1], s[2]), D2(s[3], 0))
                curve(D2(s[4], 0), D2(s[5], -s[2]), D2(s[6], 0))
            case 35:
                try need(12)
                let s = stack
                curve(D2(s[0], s[1]), D2(s[2], s[3]), D2(s[4], s[5]))
                curve(D2(s[6], s[7]), D2(s[8], s[9]), D2(s[10], s[11]))
            case 36:
                try need(9)
                let s = stack
                curve(D2(s[0], s[1]), D2(s[2], s[3]), D2(s[4], 0))
                curve(D2(s[5], 0), D2(s[6], s[7]), D2(s[8], -(s[1] + s[3] + s[7])))
            case 37:
                try need(11)
                let s = stack
                let dx = s[0] + s[2] + s[4] + s[6] + s[8], dy = s[1] + s[3] + s[5] + s[7] + s[9]
                curve(D2(s[0], s[1]), D2(s[2], s[3]), D2(s[4], s[5]))
                if abs(dx) > abs(dy) { curve(D2(s[6], s[7]), D2(s[8], s[9]), D2(s[10], -dy)) }
                else { curve(D2(s[6], s[7]), D2(s[8], s[9]), D2(-dx, s[10])) }
            case 3: let b = try pop(), a = try pop(); stack.append(a != 0 && b != 0 ? 1 : 0); return
            case 4: let b = try pop(), a = try pop(); stack.append(a != 0 || b != 0 ? 1 : 0); return
            case 5: stack.append(try pop() == 0 ? 1 : 0); return
            case 9: stack.append(abs(try pop())); return
            case 10: let b = try pop(), a = try pop(); stack.append(a + b); return
            case 11: let b = try pop(), a = try pop(); stack.append(a - b); return
            case 12: let b = try pop(), a = try pop(); stack.append(b == 0 ? 0 : a / b); return
            case 14: stack.append(-(try pop())); return
            case 15: let b = try pop(), a = try pop(); stack.append(a == b ? 1 : 0); return
            case 18: _ = try pop(); return
            case 20:
                let i = Int(try pop()), v = try pop()
                if transient.indices.contains(i) { transient[i] = v }
                return
            case 21:
                let i = Int(try pop())
                stack.append(transient.indices.contains(i) ? transient[i] : 0)
                return
            case 22:
                let v2 = try pop(), v1 = try pop(), s2 = try pop(), s1 = try pop()
                stack.append(v1 <= v2 ? s1 : s2)
                return
            case 24: let b = try pop(), a = try pop(); stack.append(a * b); return
            case 26: stack.append((max(0, try pop())).squareRoot()); return
            case 27: let a = try pop(); stack += [a, a]; return
            case 28: let b = try pop(), a = try pop(); stack += [b, a]; return
            case 29:
                let i = Int(try pop())
                let k = stack.count - 1 - max(0, i)
                guard stack.indices.contains(k) else { throw ModelingError("The CFF glyph indexes past its stack") }
                stack.append(stack[k])
                return
            case 30:
                let j = Int(try pop()), n = Int(try pop())
                guard n > 0, n <= stack.count else { throw ModelingError("The CFF glyph rolls past its stack") }
                var part = Array(stack.suffix(n))
                let shift = ((j % n) + n) % n
                part = Array(part[(n - shift)...] + part[..<(n - shift)])
                stack.replaceSubrange((stack.count - n)..., with: part)
                return
            default:
                throw ModelingError("The CFF glyph uses operator 12 \(e), which Type 2 charstrings do not define")
            }
            stack = []
        }
    }
}
