import Foundation

/// Where the blocks of every size are once some have been cut finer. A block
/// of level `n` has cells `2ⁿ` times smaller than the grid's and is named by
/// its place among blocks of that size.
struct FormLevels: Sendable {
    /// In `slots`: a block cut into finer ones, and a block the surface misses.
    static let cut: Int32 = -1, bare: Int32 = -2
    /// Each block's place in the list of meshed blocks, or one of the two marks.
    var slots: [UInt64: Int32] = [:]

    @inline(__always) static func key(_ level: Int, _ block: SIMD3<Int32>) -> UInt64 {
        UInt64(level) << 60 | UInt64(UInt32(bitPattern: block.x) & 0xFFFFF) << 40 | UInt64(UInt32(bitPattern: block.y) & 0xFFFFF) << 20
            | UInt64(UInt32(bitPattern: block.z) & 0xFFFFF)
    }

    @inline(__always) static func offset(_ c: Int) -> SIMD3<Int32> { SIMD3(Int32(c % 3 - 1), Int32(c / 3 % 3 - 1), Int32(c / 9 - 1)) }
}

/// How fine each part of the grid has been asked to be, from the thin places found so far.
struct FormWanted: Sendable {
    let grid: FormGrid
    /// The most times a cell may be halved.
    let levels: Int
    /// For each level, the finest level asked for anywhere inside each block of that level.
    private var needs: [[UInt64: UInt8]]

    init(grid: FormGrid, levels: Int) {
        self.grid = grid
        self.levels = levels
        needs = [[UInt64: UInt8]](repeating: [:], count: levels)
    }

    /// Take note of a thin place that asks for cells halved `want` times,
    /// within `reach` of it. Returns whether it asks for more than was asked before.
    mutating func note(_ finding: FormThinFinding, want: Int, reach: Float) -> Bool {
        guard want > 0 else { return false }
        // Everything within the feature and two fine cells of it is meshed that fine.
        let pad = finding.thickness * 0.5 + 2 * grid.cell / Float(1 << want) + reach
        let unit = grid.cell * Float(FormGrid.block) / Float(1 << levels)
        let low = ((finding.position - V3(repeating: pad) - grid.origin) / unit).rounded(.down)
        let high = ((finding.position + V3(repeating: pad) - grid.origin) / unit).rounded(.down)
        guard low.x.isFinite, high.x.isFinite, low.y.isFinite, high.y.isFinite, low.z.isFinite, high.z.isFinite else { return false }
        var grew = false
        for z in Int32(max(0, low.z))...Int32(max(0, high.z)) { for y in Int32(max(0, low.y))...Int32(max(0, high.y)) { for x in Int32(max(0, low.x))...Int32(max(0, high.x)) {
            for level in 0..<levels {
                let key = FormLevels.key(level, SIMD3(x, y, z) &>> Int32(levels - level))
                if Int(needs[level][key] ?? 0) < want { needs[level][key] = UInt8(want); grew = true }
            }
        } } }
        return grew
    }

    /// Ask for a block to be cut once more than it is. Returns whether that is more than was asked before.
    mutating func note(crowded level: Int, _ block: SIMD3<Int32>) -> Bool {
        guard level < levels else { return false }
        var grew = false
        for coarser in 0...level {
            let key = FormLevels.key(coarser, block &>> Int32(level - coarser))
            if Int(needs[coarser][key] ?? 0) < level + 1 { needs[coarser][key] = UInt8(level + 1); grew = true }
        }
        return grew
    }

    /// Whether a block must be cut into eight: something inside it asks for a
    /// finer level, or something in a block beside it asks for one two levels
    /// finer, so that blocks which touch never differ by more than one level.
    func splits(_ level: Int, _ block: SIMD3<Int32>) -> Bool {
        guard level < levels else { return false }
        let here = needs[level]
        if Int(here[FormLevels.key(level, block)] ?? 0) > level { return true }
        guard level + 1 < levels else { return false }
        for c in 0..<27 where c != 13 {
            let other = block &+ FormLevels.offset(c)
            if other.x >= 0, other.y >= 0, other.z >= 0, Int(here[FormLevels.key(level, other)] ?? 0) > level + 1 { return true }
        }
        return false
    }

    var isEmpty: Bool { needs.allSatisfy(\.isEmpty) }
}
