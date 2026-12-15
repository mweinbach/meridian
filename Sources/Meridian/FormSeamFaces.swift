import Foundation

extension FormFaceBuilder {
    private enum Found {
        case vertex(UInt32, V3, Int)
        /// The place is cut finer than the edge asking, so the edge is not one of the finest there.
        case finer
        case missing
    }

    /// The vertex that the cell at offsets `u`, `v` from a crossed edge gives
    /// to the polygon round it. The edge runs along `axis` from `start` in the
    /// lattice of `level`; the cell may belong to a block one level coarser.
    private func corner(_ all: UnsafeBufferPointer<FormBlock>, _ levels: FormLevels, level: Int, start: SIMD3<Int32>,
                        axis: Int, u: Int, v: Int) -> Found {
        let b = (axis + 1) % 3, c = (axis + 2) % 3, n = Int32(FormGrid.block)
        var cell = start
        cell[b] -= Int32(u)
        cell[c] -= Int32(v)
        guard cell.x >= 0, cell.y >= 0, cell.z >= 0 else { return .missing }
        let block = cell &>> 4
        if let slot = levels.slots[FormLevels.key(level, block)] {
            if slot == FormLevels.cut { return .finer }
            guard slot >= 0 else { return .missing }
            let at = Int(slot), local = cell &- block &* n, id = UInt16(local.x + n * (local.y + n * local.z))
            guard let entry = all[at].slot(of: id) else { return .missing }
            var sheet = all[at].sheets[entry]
            if sheet == FormBlock.seam {
                var p = SIMD3<Int>.zero
                p[b] = 2 * u
                p[c] = 2 * v
                guard let found = all[at].seam(of: id)?.sheet(of: FormSeam.key(axis: axis, point: p)) else { return .missing }
                sheet = found
            } else {
                sheet = sheet >> UInt32(2 * (axis * 4 + u + 2 * v)) & 3
            }
            let index = all[at].first[entry] + sheet
            return .vertex(bases[at] + index, all[at].positions[Int(index)], at)
        }
        // No block of this level here: a cell of the next coarser level, which has this edge as a piece of its boundary.
        guard level > 0 else { return .missing }
        let coarse = cell &>> 1, wide = coarse &>> 4
        guard let slot = levels.slots[FormLevels.key(level - 1, wide)], slot >= 0 else { return .missing }
        let at = Int(slot), local = coarse &- wide &* n, id = UInt16(local.x + n * (local.y + n * local.z))
        let p = start &- coarse &* 2
        guard let entry = all[at].slot(of: id),
              let sheet = all[at].seam(of: id)?.sheet(of: FormSeam.key(axis: axis, point: SIMD3(Int(p.x), Int(p.y), Int(p.z)))) else { return .missing }
        let index = all[at].first[entry] + sheet
        return .vertex(bases[at] + index, all[at].positions[Int(index)], at)
    }

    /// Triangles for the edges one block owns when blocks come in several
    /// sizes. Each crossed edge that no finer block cuts gets the polygon of
    /// the cells round it: four, or three where two of the places belong to
    /// one coarser cell.
    func faces(of home: Int, levels: FormLevels) -> (indices: [UInt32], parts: [Int32]) {
        var indices: [UInt32] = [], parts: [Int32] = []
        blocks.withUnsafeBufferPointer { all in
            let block = all[home]
            func polygon(level: Int, start: SIMD3<Int32>, axis: Int, inside: Bool) {
                var ring: [(index: UInt32, position: V3, coarse: Bool)] = [], coarsest = home
                for n in 0..<4 {
                    let u = n == 0 || n == 3 ? 1 : 0, v = n < 2 ? 1 : 0
                    guard case .vertex(let index, let position, let at) = corner(all, levels, level: level, start: start, axis: axis, u: u, v: v) else { return }
                    if all[at].level < all[coarsest].level { coarsest = at }
                    if ring.last?.index != index { ring.append((index, position, all[at].level < level)) }
                }
                if ring.count > 1, ring.first!.index == ring.last!.index { ring.removeLast() }
                guard ring.count >= 3 else { return }
                if !inside { ring.reverse() }
                // Two coarser cells across the edge from each other also face each other across the other
                // half of their own edge. A diagonal between them could be drawn twice, so the other is drawn.
                if ring.count == 4, ring[0].coarse && ring[2].coarse || ring[1].coarse && ring[3].coarse {
                    let first = ring[1].coarse && ring[3].coarse
                    func put(_ a: Int, _ b: Int, _ c: Int) {
                        indices.append(ring[a].index); indices.append(ring[b].index); indices.append(ring[c].index)
                        if wantsParts { parts.append(all[coarsest].field.part(at: (ring[a].position + ring[b].position + ring[c].position) / 3, inherited: -1)) }
                    }
                    if first { put(0, 1, 2); put(0, 2, 3) } else { put(0, 1, 3); put(1, 2, 3) }
                    return
                }
                // The field of the coarsest block is exact furthest out, and every vertex here lies within its reach.
                let field = all[coarsest].field
                func add(_ a: Int, _ b: Int, _ c: Int) {
                    indices.append(ring[a].index); indices.append(ring[b].index); indices.append(ring[c].index)
                    if wantsParts { parts.append(field.part(at: (ring[a].position + ring[b].position + ring[c].position) / 3, inherited: -1)) }
                }
                guard ring.count == 4 else { add(0, 1, 2); return }
                let at = ring.map(\.position)
                // As for blocks of one size: the diagonal nearer the surface, or the better-shaped pair.
                let cell = grid.cell / Float(1 << level)
                let first = Swift.abs(field.distance((at[0] + at[2]) * 0.5)), second = Swift.abs(field.distance((at[1] + at[3]) * 0.5))
                var useFirst = first <= second
                if Swift.abs(first - second) <= cell * 0.01 {
                    useFirst = min(FormFaceBuilder.shape(at[0], at[1], at[2]), FormFaceBuilder.shape(at[0], at[2], at[3]))
                        >= min(FormFaceBuilder.shape(at[0], at[1], at[3]), FormFaceBuilder.shape(at[1], at[2], at[3]))
                }
                if useFirst { add(0, 1, 2); add(0, 2, 3) } else { add(0, 1, 3); add(1, 2, 3) }
            }
            indices.reserveCapacity(block.edges.count * 6)
            for code in block.edges {
                let packed = Int(code >> 3)
                let corner = SIMD3<Int32>(Int32(packed & 15), Int32(packed >> 4 & 15), Int32(packed >> 8 & 15))
                polygon(level: block.level, start: block.origin &+ corner, axis: Int(code >> 1 & 3), inside: code & 1 == 1)
            }
            let n = FormGrid.block
            for seam in block.seams {
                let id = Int(seam.cell), cell = SIMD3<Int32>(Int32(id % n), Int32(id / n % n), Int32(id / (n * n)))
                for code in seam.owned {
                    let key = Int(code >> 1), point = key % 27
                    let start = (block.origin &+ cell) &* 2 &+ SIMD3(Int32(point % 3), Int32(point / 3 % 3), Int32(point / 9))
                    polygon(level: block.level + 1, start: start, axis: key / 27, inside: code & 1 == 1)
                }
            }
        }
        return (indices, parts)
    }
}
