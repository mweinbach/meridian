import Foundation

/// A cell with a block cut twice as fine across one of its faces or edges.
/// There its boundary is cut into half-length pieces, and the surface is
/// traced over those pieces so that it meets the finer cells exactly.
///
/// Points of the cell are numbered in half-cell steps, `x + 3y + 9z` with
/// each coordinate 0, 1 or 2. A piece of the boundary is named by its axis
/// and its lower end: `axis * 27 + point`. A whole edge takes the name of its
/// first half.
struct FormSeam: Sendable {
    var cell: UInt16
    /// The boundary pieces the surface crosses, and the vertex of the cell each belongs to.
    var keys: [UInt8] = []
    var sheets: [UInt8] = []
    /// Crossed half-length pieces whose quads this cell makes: key << 1 | lower end inside.
    var owned: [UInt8] = []

    @inline(__always) static func key(axis: Int, point: SIMD3<Int>) -> UInt8 {
        UInt8(axis * 27 + point.x + 3 * point.y + 9 * point.z)
    }

    func sheet(of key: UInt8) -> UInt32? {
        for i in 0..<keys.count where keys[i] == key { return UInt32(sheets[i]) }
        return nil
    }

    /// Which faces (bits 0...5) and edges (bits 6...17) of a cell have a finer
    /// block across them. `finer` has a bit for each of the 27 blocks round
    /// this one that is cut finer: `(x + 1) + 3 (y + 1) + 9 (z + 1)`.
    static func split(_ cell: SIMD3<Int>, finer: UInt32) -> Int {
        guard finer != 0 else { return 0 }
        let last = FormGrid.block - 1
        // The block a cell one step away lies in, as a bit of `finer`; nil for this block.
        func beyond(_ step: SIMD3<Int>) -> Bool {
            var bit = 0, scale = 1, outside = false
            for axis in 0..<3 {
                let at = cell[axis] + step[axis], way = at < 0 ? -1 : at > last ? 1 : 0
                if way != 0 { outside = true }
                bit += (way + 1) * scale
                scale *= 3
            }
            return outside && finer >> UInt32(bit) & 1 == 1
        }
        var bits = 0
        for f in 0..<6 {
            var step = SIMD3<Int>.zero
            step[f / 2] = f & 1 == 1 ? 1 : -1
            if beyond(step) { bits |= 1 << f }
        }
        for e in 0..<12 {
            let a = e / 4, b = (a + 1) % 3, c = (a + 2) % 3
            var u = SIMD3<Int>.zero, v = SIMD3<Int>.zero
            u[b] = e & 1 == 1 ? 1 : -1
            v[c] = e >> 1 & 1 == 1 ? 1 : -1
            if beyond(u) || beyond(v) || beyond(u &+ v) { bits |= 1 << (6 + e) }
        }
        return bits
    }
}

extension FormBlockMesher {
    /// The field at a point of the lattice cut twice as fine as this block's.
    func fine(_ field: FormField, _ at: SIMD3<Int32>) -> Float {
        FormBlockMesher(grid: grid.refined(1), scratch: scratch).value(field, at.x, at.y, at.z)
    }

    /// Corner mask of a cell of the finer lattice.
    private func fineMask(_ field: FormField, _ cell: SIMD3<Int32>) -> Int {
        var bits = 0
        for c in 0..<8 where fine(field, cell &+ SIMD3(Int32(c & 1), Int32(c >> 1 & 1), Int32(c >> 2))) < 0 { bits |= 1 << c }
        return bits
    }

    /// Where the surface crosses the line between two points with values of opposite sign, and its normal there.
    private func crossing(_ field: FormField, _ a: V3, _ b: V3, _ va: Float, _ vb: Float) -> (V3, V3) {
        var lowT: Float = 0, highT: Float = 1, lowV = va, highV = vb
        var t = lowV / (lowV - highV), side = 0
        if !t.isFinite { t = 0.5 }
        for _ in 0..<12 {
            let v = field.distance(a + (b - a) * t)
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
        let p = a + (b - a) * min(1, max(0, t))
        var normal = formGradient(field, p, grid.cell * 0.02)
        if normal == .zero { normal = normalized(b - a) * (va < 0 ? 1 : -1) }
        return (p, normal)
    }

    /// Mesh a cell beside finer blocks. `split` is `FormSeam.split` for it and
    /// `bits` its corner mask. Returns the cell's vertices as it adds them.
    func seam(_ result: inout FormBlock, cell: SIMD3<Int>, split: Int, bits: Int, field: FormField, origin: SIMD3<Int32>) {
        let base = (origin &+ SIMD3<Int32>(Int32(cell.x), Int32(cell.y), Int32(cell.z))) &* 2
        func place(_ point: Int) -> SIMD3<Int32> { base &+ SIMD3(Int32(point % 3), Int32(point / 3 % 3), Int32(point / 9)) }
        // Values at the corners, and at the middles of split edges and faces.
        var values = [Float](repeating: .nan, count: 27)
        for c in 0..<8 { values[(c & 1) * 2 + (c >> 1 & 1) * 6 + (c >> 2) * 18] = scratch.lattice[slot(cell.x + (c & 1), cell.y + (c >> 1 & 1), cell.z + (c >> 2))] }
        for e in 0..<12 where split >> (6 + e) & 1 == 1 {
            let a = e / 4
            var p = SIMD3<Int>.zero
            p[a] = 1
            p[(a + 1) % 3] = 2 * (e & 1)
            p[(a + 2) % 3] = 2 * (e >> 1 & 1)
            let at = p.x + 3 * p.y + 9 * p.z
            values[at] = fine(field, place(at))
        }
        for f in 0..<6 where split >> f & 1 == 1 {
            var p = SIMD3<Int>(repeating: 1)
            p[f / 2] = 2 * (f & 1)
            let at = p.x + 3 * p.y + 9 * p.z
            values[at] = fine(field, place(at))
        }
        var parent = [Int](0..<81), cut = [Bool](repeating: false, count: 81), long = [Bool](repeating: false, count: 81)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { i = parent[i] }; return i }
        /// Join the crossed pieces round one flat patch of the boundary, given its points in order.
        func link(_ points: [Int], flip: Bool) {
            var keys: [Int] = [], after: [Bool] = []
            for i in 0..<points.count {
                let a = points[i], b = points[(i + 1) % points.count]
                guard (values[a] < 0) != (values[b] < 0) else { continue }
                let low = min(a, b), gap = max(a, b) - low
                let axis = gap == 1 || gap == 2 ? 0 : gap == 3 || gap == 6 ? 1 : 2
                let key = axis * 27 + low
                cut[key] = true
                long[key] = gap == 2 || gap == 6 || gap == 18
                keys.append(key)
                after.append(values[b] < 0)
            }
            if keys.count == 2 { parent[root(keys[0])] = root(keys[1]) }
            guard keys.count > 2 else { return }
            result.crowded = true
            // More than one line crosses the patch. Each run of outside points is cut off on its own,
            // which keeps the inside joined; `flip` cuts off the inside runs instead.
            for j in 0..<keys.count where after[j] == flip { parent[root(keys[j])] = root(keys[(j + 1) % keys.count]) }
        }
        let cells = grid.cells
        for f in 0..<6 {
            let n = f / 2, side = f & 1, b = (n + 1) % 3, c = (n + 2) % 3
            func at(_ pb: Int, _ pc: Int) -> Int {
                var p = SIMD3<Int>.zero
                p[n] = 2 * side
                p[b] = pb
                p[c] = pc
                return p.x + 3 * p.y + 9 * p.z
            }
            if split >> f & 1 == 1 {
                // Four quarters, each shared with one finer cell, which joins it by its own rule.
                for quarter in 0..<4 {
                    let sb = quarter & 1, sc = quarter >> 1
                    let points = [at(sb, sc), at(sb + 1, sc), at(sb + 1, sc + 1), at(sb, sc + 1)]
                    var flip = false
                    let inside = points.map { values[$0] < 0 }
                    if inside[0] == inside[2], inside[1] == inside[3], inside[0] != inside[1] {
                        var outer = base, inner = base
                        outer[n] += side == 1 ? 2 : -1
                        inner[n] += side == 1 ? 1 : 0
                        outer[b] += Int32(sb); outer[c] += Int32(sc)
                        inner[b] += Int32(sb); inner[c] += Int32(sc)
                        let toward = n * 2 + (side == 1 ? 0 : 1)
                        flip = FormCube.plain[fineMask(field, outer)].joined >> toward & 1 == 1
                            && FormCube.plain[fineMask(field, inner)].joined >> (toward ^ 1) & 1 == 1
                            && FormBlockMesher(grid: grid.refined(1), scratch: scratch).open(field, outer, face: toward)
                    }
                    link(points, flip: flip)
                }
                continue
            }
            let ring = [at(0, 0), at(1, 0), at(2, 0), at(2, 1), at(2, 2), at(1, 2), at(0, 2), at(0, 1)].filter { !values[$0].isNaN }
            var flip = false
            if ring.count == 4, FormCube.plain[bits].joined >> f & 1 == 1 {
                var next = cell
                next[n] += side == 1 ? 1 : -1
                let global = SIMD3<Int32>(Int32(next.x), Int32(next.y), Int32(next.z)) &+ origin
                if global.x >= 0, global.y >= 0, global.z >= 0, global.x < cells.x, global.y < cells.y, global.z < cells.z {
                    flip = FormCube.plain[mask(field, origin, next)].joined >> (f ^ 1) & 1 == 1
                        && open(field, origin &+ SIMD3<Int32>(Int32(cell.x), Int32(cell.y), Int32(cell.z)), face: f)
                }
            }
            link(ring, flip: flip)
        }
        var roots: [Int] = [], record = FormSeam(cell: UInt16(cell.x + FormGrid.block * (cell.y + FormGrid.block * cell.z)))
        for key in 0..<81 where cut[key] {
            let r = root(key)
            if !roots.contains(r) { roots.append(r) }
            record.keys.append(UInt8(key))
            record.sheets.append(UInt8(roots.firstIndex(of: r)!))
            // A half-length piece belongs to the cell its lower end lies in.
            let axis = key / 27, p = SIMD3(key % 3, key / 3 % 3, key % 27 / 9)
            if !long[key], p[(axis + 1) % 3] < 2, p[(axis + 2) % 3] < 2 {
                record.owned.append(UInt8(key << 1 | (values[key % 27] < 0 ? 1 : 0)))
            }
        }
        guard !roots.isEmpty else { return }
        if roots.count > 1 { result.crowded = true }
        let h = grid.cell, half = grid.refined(1), low = grid.point(origin.x + Int32(cell.x), origin.y + Int32(cell.y), origin.z + Int32(cell.z))
        let first = result.positions.count
        var middles: [FormQEF] = []
        for sheet in 0..<roots.count {
            var solver = FormQEF()
            for (i, key) in record.keys.enumerated() where Int(record.sheets[i]) == sheet {
                let k = Int(key), a = k % 27, b = a + (k / 27 == 0 ? 1 : k / 27 == 1 ? 3 : 9) * (long[k] ? 2 : 1)
                let pa = place(a), pb = place(b)
                let (p, normal) = crossing(field, half.point(pa.x, pa.y, pa.z), half.point(pb.x, pb.y, pb.z), values[a], values[b])
                solver.add(p, normal)
            }
            let inset = h * 0.002
            let p = settle(solver, field, low: low + V3(repeating: inset), high: low + V3(repeating: h - inset))
            var normal = formGradient(field, p, h * 0.02)
            if normal == .zero { normal = solver.meanNormal }
            result.positions.append(p)
            result.normals.append(normal)
            middles.append(solver)
        }
        // Two sheets sent to the same spot each take the middle of their own crossings, as in a plain cell.
        var touching = false
        for a in 0..<roots.count { for b in 0..<a where length(result.positions[first + a] - result.positions[first + b]) < h * 0.01 { touching = true } }
        if touching {
            for sheet in 0..<roots.count {
                let p = rest(middles[sheet], field, low: low), normal = formGradient(field, p, h * 0.02)
                result.positions[first + sheet] = p
                if normal != .zero { result.normals[first + sheet] = normal }
            }
        }
        result.cells.append(record.cell)
        result.first.append(UInt32(first))
        result.sheets.append(FormBlock.seam)
        result.seams.append(record)
    }
}
