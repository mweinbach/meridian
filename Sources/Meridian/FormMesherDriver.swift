import Foundation

/// Meshes a field on a grid: finds the blocks the surface passes through,
/// meshes each on its own, then stitches them. Work is shared out in fixed
/// portions and gathered in order, so the answer never depends on how many
/// threads ran it.
struct FormMesher: Sendable {
    let root: FormField
    let grid: FormGrid
    var threads = 1
    var wantsParts = false
    /// Even out thin triangles after meshing. Counting passes leave it off.
    var relaxes = false
    /// Mend needle-thin triangles after relaxing. Counting passes leave it off.
    var tidies = false
    /// Look for features too thin for the cells, and report them.
    var probes = false
    /// The most times a cell may be halved where a feature is too thin for it. Needs `probes`.
    var levels = 0
    /// Stop once the first grid shows that cells will be halved, and say so, so the caller can move the grid first.
    var asks = false
    /// The form before relief roughened it, to look for thin features in. Nil when the root has no relief.
    var plain: FormField?
    /// The most relief moves the surface from the plain form.
    var relief: Float = 0

    /// Blocks handed to one job. Part of the result's order, so it is fixed.
    static let portion = 16

    private struct Node: @unchecked Sendable {
        var origin: SIMD3<Int32>
        var size: Int32
        var field: FormField
    }

    /// The field near a group of blocks, or nil when the surface misses them.
    /// The field is kept exact for a cell beyond the blocks, which is as far
    /// as meshing them ever looks.
    func near(_ origin: SIMD3<Int32>, _ size: Int32, _ field: FormField, in grid: FormGrid? = nil) -> FormField? {
        let grid = grid ?? self.grid
        let box = grid.box(origin, size: size, margin: grid.cell * 1.25)
        let range = field.range(box.center, length(box.size) * 0.5)
        if range.low > 0 || range.high < 0 { return nil }
        return field.pruned(to: box, window: grid.cell)
    }

    /// Every block the surface may pass through, with the field cut down to
    /// what matters there. An octree walk, so empty space costs almost nothing.
    func activeBlocks() -> [(origin: SIMD3<Int32>, field: FormField)] {
        var size: Int32 = 1
        while size < max(grid.blocks.x, grid.blocks.y, grid.blocks.z) { size *= 2 }
        guard let start = near(.zero, size, root) else { return [] }
        var level = [Node(origin: .zero, size: size, field: start)]
        while size > 1 {
            size /= 2
            let half = size, parents = level
            let next = formParallelMap(parents.count, threads: parents.count < 64 ? 1 : threads) { i -> [Node] in
                let parent = parents[i]
                var children: [Node] = []
                for n in 0..<8 {
                    let origin = parent.origin &+ SIMD3<Int32>(Int32(n & 1), Int32(n >> 1 & 1), Int32(n >> 2)) &* half
                    guard grid.contains(origin), let field = near(origin, half, parent.field) else { continue }
                    children.append(Node(origin: origin, size: half, field: field))
                }
                return children
            }
            level = next.flatMap { $0 }
        }
        return level.map { ($0.origin, $0.field) }
    }

    /// A block to mesh: its level, its place among blocks of that level, the
    /// field near it, and which of the 27 blocks round it are cut finer.
    struct Leaf: @unchecked Sendable {
        var level: Int
        var place: SIMD3<Int32>
        var field: FormField
        var finer: UInt32 = 0
        var key: UInt64 { FormLevels.key(level, place) }
    }

    /// The field to search for thin features near a block: the plain form,
    /// kept exact as far out as measuring across a feature reaches.
    func search(_ leaf: Leaf, in fine: FormGrid) -> FormField? {
        let box = fine.box(leaf.place, size: 1, margin: fine.cell * 4.25)
        let field = plain ?? root
        let range = field.range(box.center, length(box.size) * 0.5)
        if range.low > 0 || range.high < 0 { return nil }
        return field.pruned(to: box, window: fine.cell)
    }

    func surface() -> FormSurface {
        let active = activeBlocks()
        guard probes else {
            return assemble(mesh(active.map { Leaf(level: 0, place: $0.origin, field: $0.field) }).filter { !$0.cells.isEmpty }, levels: nil)
        }
        return layered(active)
    }

    /// Mesh each leaf on its own, in order.
    func mesh(_ leaves: [Leaf]) -> [FormBlock] {
        let jobs = (leaves.count + FormMesher.portion - 1) / FormMesher.portion
        return formParallelMap(jobs, threads: threads) { job -> [FormBlock] in
            let scratch = FormScratch()
            var blocks: [FormBlock] = []
            for i in job * FormMesher.portion..<min(leaves.count, (job + 1) * FormMesher.portion) {
                let leaf = leaves[i], fine = leaf.level == 0 ? grid : grid.refined(leaf.level)
                blocks.append(FormBlockMesher(grid: fine, scratch: scratch)
                    .mesh(leaf.level == 0 ? grid.index(leaf.place) : 0, origin: leaf.place, field: leaf.field, level: leaf.level,
                          finer: leaf.finer, probe: probes ? search(leaf, in: fine) : nil, shared: plain == nil))
            }
            return blocks
        }.flatMap { $0 }
    }

    /// Stitch meshed blocks into one surface, then relax and tidy it as asked.
    /// `levels` says where blocks of each size are when they are not all one size.
    func assemble(_ blocks: [FormBlock], levels: FormLevels?) -> FormSurface {
        let builder = FormFaceBuilder(grid: grid, blocks: blocks, wantsParts: wantsParts)
        let faceJobs = (blocks.count + FormMesher.portion - 1) / FormMesher.portion
        let faces = formParallelMap(faceJobs, threads: threads) { job -> (indices: [UInt32], parts: [Int32], fine: Int) in
            var indices: [UInt32] = [], parts: [Int32] = [], fine = 0
            for i in job * FormMesher.portion..<min(blocks.count, (job + 1) * FormMesher.portion) {
                let made = levels.map { builder.faces(of: i, levels: $0) } ?? builder.faces(of: i)
                indices += made.indices
                parts += made.parts
                if blocks[i].level > 0 { fine += made.indices.count / 3 }
            }
            return (indices, parts, fine)
        }
        var surface = FormSurface()
        surface.blocks = blocks.count
        surface.cells = blocks.reduce(0) { $0 + $1.cells.count }
        surface.positions.reserveCapacity(blocks.reduce(0) { $0 + $1.positions.count })
        surface.normals.reserveCapacity(surface.positions.capacity)
        for block in blocks {
            surface.positions += block.positions
            surface.normals += block.normals
            if levels != nil { surface.sizes += [Float](repeating: grid.cell / Float(1 << block.level), count: block.positions.count) }
        }
        surface.indices.reserveCapacity(faces.reduce(0) { $0 + $1.indices.count })
        for made in faces {
            surface.indices += made.indices
            surface.parts += made.parts
            surface.thin.refinedTriangles += made.fine
        }
        var added = 0
        if blocks.contains(where: \.pinched) || levels != nil && !surface.isClosedAndManifold {
            added = FormPinch.mend(&surface, field: root, cell: grid.cell) ?? 0
            if levels != nil, !surface.isClosedAndManifold {
                surface.broken = true
                return surface
            }
        }
        if relaxes {
            var ranges: [Range<Int>] = [], total = 0
            for block in blocks { ranges.append(total..<total + block.positions.count); total += block.positions.count }
            var fields = blocks.map(\.field), sizes = blocks.map { grid.cell / Float(1 << $0.level) }
            if added > 0 {
                ranges.append(total..<total + added)
                fields.append(root)
                sizes.append(sizes.min()!)
            }
            FormRelax.relax(&surface, ranges: ranges, fields: fields, cell: grid.cell, cells: levels == nil ? nil : sizes,
                            portion: FormMesher.portion, threads: threads)
        }
        if tidies { FormTidy.tidy(&surface, field: root, cell: grid.cell, threads: threads) }
        return surface
    }
}
