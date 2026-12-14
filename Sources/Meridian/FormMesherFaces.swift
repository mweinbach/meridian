import Foundation

/// The surface of a form before shading: welded points, the field's own
/// normal at each, and triangles wound outward.
struct FormSurface: Sendable {
    var positions: [V3] = []
    var normals: [V3] = []
    var indices: [UInt32] = []
    /// The part each triangle belongs to, or empty when parts were not asked for.
    var parts: [Int32] = []
    /// Blocks and cells the surface passes through, for reports.
    var blocks = 0, cells = 0
}

/// Joins the vertices of meshed blocks into triangles. Every lattice edge
/// that crosses the surface gets one quad, made of the vertex in each of the
/// four cells round it; the block holding the edge's lower end emits it, so
/// each quad is made exactly once however the blocks are shared out.
struct FormFaceBuilder: Sendable {
    let grid: FormGrid
    let blocks: [FormBlock]
    /// Block index to its place in `blocks`.
    let slots: [Int32: Int32]
    /// First vertex of each block in the whole surface.
    let bases: [UInt32]
    let wantsParts: Bool

    init(grid: FormGrid, blocks: [FormBlock], wantsParts: Bool) {
        self.grid = grid
        self.blocks = blocks
        self.wantsParts = wantsParts
        var slots: [Int32: Int32] = [:], bases: [UInt32] = [], total: UInt32 = 0
        slots.reserveCapacity(blocks.count)
        bases.reserveCapacity(blocks.count)
        for (i, block) in blocks.enumerated() {
            slots[block.index] = Int32(i)
            bases.append(total)
            total += UInt32(block.positions.count)
        }
        self.slots = slots
        self.bases = bases
    }

    /// The vertex a cell contributes to the quad round one of its edges.
    private func vertex(_ home: Int, _ cell: SIMD3<Int>, edge: Int) -> (index: UInt32, position: V3)? {
        var at = home, local = cell
        if cell.x < 0 || cell.y < 0 || cell.z < 0 {
            var coordinate = blocks[home].origin / Int32(FormGrid.block)
            for axis in 0..<3 where cell[axis] < 0 {
                coordinate[axis] -= 1
                local[axis] = FormGrid.block - 1
            }
            guard grid.contains(coordinate), let slot = slots[grid.index(coordinate)] else { return nil }
            at = Int(slot)
        }
        let block = blocks[at], n = FormGrid.block
        guard let entry = block.slot(of: UInt16(local.x + n * (local.y + n * local.z))) else { return nil }
        let sheet = block.sheets[entry] >> UInt32(2 * edge) & 3
        let index = block.first[entry] + sheet
        return (bases[at] + index, block.positions[Int(index)])
    }

    /// Triangles for the edges one block owns, and their parts.
    func faces(of home: Int) -> (indices: [UInt32], parts: [Int32]) {
        let block = blocks[home], field = block.field
        var indices: [UInt32] = [], parts: [Int32] = []
        indices.reserveCapacity(block.edges.count * 6)
        // Counter-clockwise seen from the far end of the edge.
        let round = [(1, 1), (0, 1), (0, 0), (1, 0)]
        for code in block.edges {
            let axis = Int(code >> 1 & 3), packed = Int(code >> 3), b = (axis + 1) % 3, c = (axis + 2) % 3
            let corner = SIMD3(packed & 15, packed >> 4 & 15, packed >> 8 & 15)
            var quad = [UInt32](repeating: 0, count: 4), at = [V3](repeating: .zero, count: 4), complete = true
            for (n, (u, v)) in round.enumerated() {
                var cell = corner
                cell[b] -= u
                cell[c] -= v
                guard let found = vertex(home, cell, edge: axis * 4 + u + 2 * v) else { complete = false; break }
                (quad[n], at[n]) = found
            }
            guard complete else { continue }
            if code & 1 == 0 { quad.swapAt(1, 3); at.swapAt(1, 3) }
            // Split along the diagonal that lies closer to the surface, which
            // is the one that follows a crease instead of cutting its corner.
            let first = Swift.abs(field.distance((at[0] + at[2]) * 0.5))
            let second = Swift.abs(field.distance((at[1] + at[3]) * 0.5))
            let order = first <= second ? [0, 1, 2, 0, 2, 3] : [0, 1, 3, 1, 2, 3]
            for t in 0..<2 {
                let i = order[t * 3], j = order[t * 3 + 1], k = order[t * 3 + 2]
                indices.append(quad[i])
                indices.append(quad[j])
                indices.append(quad[k])
                if wantsParts { parts.append(field.part(at: (at[i] + at[j] + at[k]) / 3, inherited: -1)) }
            }
        }
        return (indices, parts)
    }
}
