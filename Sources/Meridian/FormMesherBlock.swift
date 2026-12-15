import Foundation

/// Working memory for meshing blocks, reused from one block to the next.
/// Plain memory rather than arrays: it is written millions of times a second
/// by one thread, and needs no checking beyond what the mesher does itself.
final class FormScratch {
    static let corners = FormGrid.side * FormGrid.side * FormGrid.side

    let lattice = UnsafeMutablePointer<Float>.allocate(capacity: FormScratch.corners)
    /// Where the surface crosses each lattice edge, and its normal there.
    let points = UnsafeMutablePointer<V3>.allocate(capacity: FormScratch.corners * 3)
    let normals = UnsafeMutablePointer<V3>.allocate(capacity: FormScratch.corners * 3)
    /// The block each cached crossing was computed for.
    let stamps = UnsafeMutablePointer<UInt32>.allocate(capacity: FormScratch.corners * 3)
    var stamp: UInt32 = 0

    init() {
        stamps.initialize(repeating: 0, count: FormScratch.corners * 3)
    }

    deinit {
        lattice.deallocate()
        points.deallocate()
        normals.deallocate()
        stamps.deallocate()
    }
}

/// Normal of a field at a point, from four samples on a tetrahedron.
@inline(__always) func formGradient(_ field: FormField, _ p: V3, _ step: Float) -> V3 {
    let a = V3(1, -1, -1), b = V3(-1, -1, 1), c = V3(-1, 1, -1), d = V3(1, 1, 1)
    let g = a * field.distance(p + a * step) + b * field.distance(p + b * step)
        + c * field.distance(p + c * step) + d * field.distance(p + d * step)
    return normalized(g)
}

struct FormBlockMesher {
    let grid: FormGrid
    let scratch: FormScratch

    private static let side = FormGrid.side

    @inline(__always) func slot(_ i: Int, _ j: Int, _ k: Int) -> Int {
        i + FormBlockMesher.side * (j + FormBlockMesher.side * k)
    }

    /// The field at a lattice point. The outermost layer of the grid counts
    /// as outside, so a surface that outruns its stated bounds is cut flat
    /// there instead of being left open.
    @inline(__always) func value(_ field: FormField, _ i: Int32, _ j: Int32, _ k: Int32) -> Float {
        let d = field.distance(grid.point(i, j, k)), cells = grid.cells
        if i <= 0 || j <= 0 || k <= 0 || i >= cells.x || j >= cells.y || k >= cells.z { return max(d, grid.cell) }
        return d.isNaN ? .infinity : d
    }

    /// Sample the lattice wherever the surface could be, by halving the block
    /// and dropping every piece whose range of values excludes zero.
    private func sample(_ field: FormField, _ origin: SIMD3<Int32>, _ low: SIMD3<Int>, _ size: Int) {
        let h = grid.cell, half = Float(size) * 0.5
        let centre = grid.point(origin.x, origin.y, origin.z) + (V3(Float(low.x), Float(low.y), Float(low.z)) + V3(repeating: half)) * h
        if size < FormGrid.block {
            let range = field.range(centre, half * h * 1.7320509)
            if range.low > 0 || range.high < 0 { return }
        }
        if size > 2 {
            let step = size / 2
            for n in 0..<8 { sample(field, origin, low &+ SIMD3(n & 1, n >> 1 & 1, n >> 2) &* step, step) }
            return
        }
        for k in low.z...low.z + 2 { for j in low.y...low.y + 2 { for i in low.x...low.x + 2 {
            let at = slot(i, j, k)
            if scratch.lattice[at].isNaN {
                scratch.lattice[at] = value(field, origin.x + Int32(i), origin.y + Int32(j), origin.z + Int32(k))
            }
        } } }
    }

    /// The point where the surface crosses a lattice edge, and its normal.
    private func crossing(_ field: FormField, _ origin: SIMD3<Int32>, _ corner: SIMD3<Int>, _ axis: Int) -> (V3, V3) {
        let at = slot(corner.x, corner.y, corner.z), key = at * 3 + axis
        if scratch.stamps[key] == scratch.stamp { return (scratch.points[key], scratch.normals[key]) }
        var step = SIMD3<Int>.zero
        step[axis] = 1
        let a = grid.point(origin.x + Int32(corner.x), origin.y + Int32(corner.y), origin.z + Int32(corner.z))
        var lowT: Float = 0, highT: Float = 1
        var lowV = scratch.lattice[at], highV = scratch.lattice[at + (axis == 0 ? 1 : axis == 1 ? FormBlockMesher.side : FormBlockMesher.side * FormBlockMesher.side)]
        // False position with the Illinois correction. A straight crossing
        // settles in one or two samples; one that bends on the way, as beside
        // a crease, takes more, and the crease is only as sharp as this is exact.
        var t = lowV / (lowV - highV), side = 0
        if !t.isFinite { t = 0.5 }
        for _ in 0..<12 {
            var p = a
            p[axis] += t * grid.cell
            let v = field.distance(p)
            if Swift.abs(v) < grid.cell * 2e-5 { break }
            if (v < 0) == (lowV < 0) {
                (lowT, lowV) = (t, v)
                if side == -1 { highV *= 0.5 }
                side = -1
            } else {
                (highT, highV) = (t, v)
                if side == 1 { lowV *= 0.5 }
                side = 1
            }
            t = lowT + (highT - lowT) * lowV / (lowV - highV)
            if !t.isFinite { t = (lowT + highT) * 0.5 }
        }
        var p = a
        p[axis] += min(1, max(0, t)) * grid.cell
        var normal = formGradient(field, p, grid.cell * 0.02)
        if normal == .zero { normal[axis] = scratch.lattice[at] < 0 ? 1 : -1 }
        (scratch.points[key], scratch.normals[key], scratch.stamps[key]) = (p, normal, scratch.stamp)
        return (p, normal)
    }

    /// Corner mask of the cell at local coordinates that may lie one cell
    /// outside the block, where the block's field still has the right sign.
    func mask(_ field: FormField, _ origin: SIMD3<Int32>, _ cell: SIMD3<Int>) -> Int {
        var bits = 0
        for c in 0..<8 {
            let i = cell.x + (c & 1), j = cell.y + (c >> 1 & 1), k = cell.z + (c >> 2)
            let inBlock = i >= 0 && j >= 0 && k >= 0 && i <= FormGrid.block && j <= FormGrid.block && k <= FormGrid.block
            var v = inBlock ? scratch.lattice[slot(i, j, k)] : Float.nan
            if v.isNaN { v = value(field, origin.x + Int32(i), origin.y + Int32(j), origin.z + Int32(k)) }
            if v < 0 { bits |= 1 << c }
        }
        return bits
    }

    /// Whether the middle of a cell's face lies outside the solid.
    func open(_ field: FormField, _ cell: SIMD3<Int32>, face f: Int) -> Bool {
        var at = cell &* 2 &+ 1
        at[f / 2] += f & 1 == 1 ? 1 : -1
        return fine(field, at) >= 0
    }

    /// Mesh one block: find the cells the surface crosses and place one
    /// vertex in each for every sheet of surface passing through it.
    /// `level` says how many times finer than the first grid this mesher's
    /// grid is, `finer` which of the 27 blocks round this one are cut finer
    /// still, `probe` the field to search for features too thin for the cells,
    /// and `shared` whether that field has the values of `field` at the lattice.
    func mesh(_ blockIndex: Int32, origin block: SIMD3<Int32>, field: FormField, level: Int = 0, finer: UInt32 = 0, probe: FormField? = nil, shared: Bool = true) -> FormBlock {
        let origin = block &* Int32(FormGrid.block), n = FormGrid.block, h = grid.cell
        var result = FormBlock(index: blockIndex, origin: origin, field: field)
        result.level = level
        result.place = block
        scratch.lattice.initialize(repeating: .nan, count: FormScratch.corners)
        scratch.stamp &+= 1
        sample(field, origin, .zero, n)
        let offsets = (0..<8).map { slot($0 & 1, $0 >> 1 & 1, $0 >> 2) }
        for k in 0..<n { for j in 0..<n { for i in 0..<n {
            let base = slot(i, j, k)
            var bits = 0, known = true
            for c in 0..<8 {
                let v = scratch.lattice[base + offsets[c]]
                if v.isNaN { known = false; break }
                if v < 0 { bits |= 1 << c }
            }
            // Edges starting at this corner belong to this block even when the cell is not crossed.
            let here = scratch.lattice[base]
            if !here.isNaN {
                for axis in 0..<3 {
                    let there = scratch.lattice[base + offsets[1 << axis]]
                    if !there.isNaN, (here < 0) != (there < 0) {
                        result.edges.append(UInt16((i | j << 4 | k << 8) << 3 | axis << 1 | (here < 0 ? 1 : 0)))
                    }
                }
            }
            if finer != 0, known {
                let split = FormSeam.split(SIMD3(i, j, k), finer: finer)
                if split != 0 {
                    seam(&result, cell: SIMD3(i, j, k), split: split, bits: bits, field: field, origin: origin)
                    continue
                }
            }
            guard known, bits != 0, bits != 255 else { continue }
            var sheets = FormCube.plain[bits]
            if finer != 0, sheets.count > 1 || sheets.joined != 0 { result.crowded = true }
            if sheets.joined != 0 {
                // Two cells that each run one sheet through both halves of a shared
                // ambiguous face would pinch the mesh along an edge. Where the middle of
                // the face is air, both join that face the other way, which splits the
                // sheet. Where it is solid the two are rightly joined, and `FormPinch`
                // parts the two strips of surface afterwards.
                var flips = 0
                for f in 0..<6 where sheets.joined >> f & 1 == 1 {
                    var next = SIMD3(i, j, k)
                    next[f / 2] += f & 1 == 1 ? 1 : -1
                    let global = SIMD3<Int32>(Int32(next.x), Int32(next.y), Int32(next.z)) &+ origin
                    let cells = grid.cells
                    guard global.x >= 0, global.y >= 0, global.z >= 0, global.x < cells.x, global.y < cells.y, global.z < cells.z else { continue }
                    guard FormCube.plain[mask(field, origin, next)].joined >> (f ^ 1) & 1 == 1 else { continue }
                    if open(field, SIMD3<Int32>(Int32(i), Int32(j), Int32(k)) &+ origin, face: f) { flips |= 1 << f } else { result.pinched = true }
                }
                if flips.nonzeroBitCount > 1 { result.pinched = true }
                if flips != 0 { sheets = FormCube.sheets(mask: bits, flips: flips) }
            }
            let low = grid.point(origin.x + Int32(i), origin.y + Int32(j), origin.z + Int32(k))
            let crossings = FormCube.crossings[bits]
            result.cells.append(UInt16(i + n * (j + n * k)))
            result.first.append(UInt32(result.positions.count))
            result.sheets.append(sheets.packed)
            for sheet in 0..<sheets.count {
                var solver = FormQEF()
                for e in 0..<12 where crossings >> UInt16(e) & 1 == 1 && Int(sheets.packed >> UInt32(2 * e) & 3) == sheet {
                    let axis = e / 4, b = (axis + 1) % 3, c = (axis + 2) % 3
                    var corner = SIMD3(i, j, k)
                    corner[b] += e & 1
                    corner[c] += e >> 1 & 1
                    let (p, normal) = crossing(field, origin, corner, axis)
                    solver.add(p, normal)
                }
                // Kept just inside the cell, so no two cells can put a vertex on the same spot.
                let inset = h * 0.002
                let p = settle(solver, field, low: low + V3(repeating: inset), high: low + V3(repeating: h - inset))
                var normal = formGradient(field, p, h * 0.02)
                if normal == .zero { normal = solver.meanNormal }
                result.positions.append(p)
                result.normals.append(normal)
            }
            if sheets.count > 1 { separate(&result, sheets.packed, sheets.count, crossings, SIMD3(i, j, k), field, origin) }
        } } }
        if let probe {
            if !shared {
                // The search reads another field: the form before noise roughened it.
                scratch.lattice.initialize(repeating: .nan, count: FormScratch.corners)
                sample(probe, origin, .zero, n)
            }
            thin(&result, probe, origin)
        }
        return result
    }

    /// Two sheets closer together than a cell can both be sent to the same
    /// corner of it, which would weld them into one pinched surface. Each then
    /// takes the middle of its own crossings instead, which are never shared,
    /// or the surface nearest to it.
    private func separate(_ result: inout FormBlock, _ packed: UInt32, _ sheets: Int, _ crossings: UInt16,
                          _ cell: SIMD3<Int>, _ field: FormField, _ origin: SIMD3<Int32>) {
        let first = result.positions.count - sheets, near = grid.cell * 0.01
        var touching = false
        for a in 0..<sheets { for b in 0..<a {
            let d = result.positions[first + a] - result.positions[first + b]
            if dot(d, d) < near * near { touching = true }
        } }
        guard touching else { return }
        for sheet in 0..<sheets {
            var solver = FormQEF()
            for e in 0..<12 where crossings >> UInt16(e) & 1 == 1 && Int(packed >> UInt32(2 * e) & 3) == sheet {
                let axis = e / 4
                var corner = cell
                corner[(axis + 1) % 3] += e & 1
                corner[(axis + 2) % 3] += e >> 1 & 1
                let (p, normal) = crossing(field, origin, corner, axis)
                solver.add(p, normal)
            }
            let low = grid.point(origin.x + Int32(cell.x), origin.y + Int32(cell.y), origin.z + Int32(cell.z))
            let p = rest(solver, field, low: low), normal = formGradient(field, p, grid.cell * 0.02)
            result.positions[first + sheet] = p
            if normal != .zero { result.normals[first + sheet] = normal }
        }
    }
}
