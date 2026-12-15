import Foundation

/// The surface of a form before shading: welded points, the field's own
/// normal at each, and triangles wound outward.
struct FormSurface: Sendable {
    var positions: [V3] = []
    var normals: [V3] = []
    var indices: [UInt32] = []
    /// The part each triangle belongs to, or empty when parts were not asked for.
    var parts: [Int32] = []
    /// The size of the cells each point was meshed with, or empty when all are the grid's own.
    var sizes: [Float] = []
    /// What was done about thin features, when they were looked for.
    var thin = FormThinReport()
    /// Blocks of different sizes did not meet in a closed surface. The surface is not to be used.
    var broken = false
    /// The surface was meshed again at one cell size because a mesh of several did not close.
    var unstitched = false
    /// Cells would be halved and the mesher was asked to stop first. Nothing was meshed finer.
    var halves = false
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
    @inline(__always)
    private func vertex(_ all: UnsafeBufferPointer<FormBlock>, _ home: Int, _ cell: SIMD3<Int>, edge: Int) -> (index: UInt32, position: V3)? {
        var at = home, local = cell
        if cell.x < 0 || cell.y < 0 || cell.z < 0 {
            var coordinate = all[home].origin / Int32(FormGrid.block)
            for axis in 0..<3 where cell[axis] < 0 {
                coordinate[axis] -= 1
                local[axis] = FormGrid.block - 1
            }
            guard grid.contains(coordinate), let slot = slots[grid.index(coordinate)] else { return nil }
            at = Int(slot)
        }
        let n = FormGrid.block
        guard let entry = all[at].slot(of: UInt16(local.x + n * (local.y + n * local.z))) else { return nil }
        let index = all[at].first[entry] + (all[at].sheets[entry] >> UInt32(2 * edge) & 3)
        return (bases[at] + index, all[at].positions[Int(index)])
    }

    /// How far a triangle is from a needle: its area over the square of its longest side.
    @inline(__always) static func shape(_ a: V3, _ b: V3, _ c: V3) -> Float {
        let u = b - a, v = c - b, w = a - c
        return length(cross(u, -w)) / max(dot(u, u), dot(v, v), dot(w, w), .leastNormalMagnitude)
    }

    /// Triangles for the edges one block owns, and their parts.
    func faces(of home: Int) -> (indices: [UInt32], parts: [Int32]) {
        var indices: [UInt32] = [], parts: [Int32] = []
        blocks.withUnsafeBufferPointer { all in
            let field = all[home].field
            indices.reserveCapacity(all[home].edges.count * 6)
            for code in all[home].edges {
                let axis = Int(code >> 1 & 3), packed = Int(code >> 3), b = (axis + 1) % 3, c = (axis + 2) % 3
                let corner = SIMD3(packed & 15, packed >> 4 & 15, packed >> 8 & 15)
                // Round the edge counter-clockwise seen from its far end: the
                // cells at offsets (1,1), (0,1), (0,0), (1,0) on the other two axes.
                var quad = SIMD4<UInt32>.zero, at = (V3.zero, V3.zero, V3.zero, V3.zero), complete = true
                for n in 0..<4 {
                    let u = n == 0 || n == 3 ? 1 : 0, v = n < 2 ? 1 : 0
                    var cell = corner
                    cell[b] -= u
                    cell[c] -= v
                    guard let found = vertex(all, home, cell, edge: axis * 4 + u + 2 * v) else { complete = false; break }
                    quad[n] = found.index
                    switch n {
                    case 0: at.0 = found.position
                    case 1: at.1 = found.position
                    case 2: at.2 = found.position
                    default: at.3 = found.position
                    }
                }
                guard complete else { continue }
                if code & 1 == 0 {
                    (quad[1], quad[3]) = (quad[3], quad[1])
                    (at.1, at.3) = (at.3, at.1)
                }
                // Split along the diagonal that lies closer to the surface, which
                // is the one that follows a crease instead of cutting its corner.
                // Where both lie on it, take the split with the better-shaped
                // triangles: three vertices in a row along a crease must not
                // become a triangle of no area.
                let first = Swift.abs(field.distance((at.0 + at.2) * 0.5))
                let second = Swift.abs(field.distance((at.1 + at.3) * 0.5))
                var useFirst = first <= second
                if Swift.abs(first - second) <= grid.cell * 0.01 {
                    useFirst = min(FormFaceBuilder.shape(at.0, at.1, at.2), FormFaceBuilder.shape(at.0, at.2, at.3))
                        >= min(FormFaceBuilder.shape(at.0, at.1, at.3), FormFaceBuilder.shape(at.1, at.2, at.3))
                }
                if useFirst {
                    indices.append(quad[0]); indices.append(quad[1]); indices.append(quad[2])
                    indices.append(quad[0]); indices.append(quad[2]); indices.append(quad[3])
                    if wantsParts {
                        parts.append(field.part(at: (at.0 + at.1 + at.2) / 3, inherited: -1))
                        parts.append(field.part(at: (at.0 + at.2 + at.3) / 3, inherited: -1))
                    }
                } else {
                    indices.append(quad[0]); indices.append(quad[1]); indices.append(quad[3])
                    indices.append(quad[1]); indices.append(quad[2]); indices.append(quad[3])
                    if wantsParts {
                        parts.append(field.part(at: (at.0 + at.1 + at.3) / 3, inherited: -1))
                        parts.append(field.part(at: (at.1 + at.2 + at.3) / 3, inherited: -1))
                    }
                }
            }
        }
        return (indices, parts)
    }
}
