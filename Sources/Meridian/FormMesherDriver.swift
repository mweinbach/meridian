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

    /// Blocks handed to one job. Part of the result's order, so it is fixed.
    private static let portion = 16

    private struct Node: @unchecked Sendable {
        var origin: SIMD3<Int32>
        var size: Int32
        var field: FormField
    }

    /// The field near a group of blocks, or nil when the surface misses them.
    /// The field is kept exact for a cell beyond the blocks, which is as far
    /// as meshing them ever looks.
    private func near(_ origin: SIMD3<Int32>, _ size: Int32, _ field: FormField) -> FormField? {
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

    func surface() -> FormSurface {
        let active = activeBlocks()
        let jobs = (active.count + FormMesher.portion - 1) / FormMesher.portion
        let meshed = formParallelMap(jobs, threads: threads) { job -> (blocks: [FormBlock], kept: [Int]) in
            let mesher = FormBlockMesher(grid: grid, scratch: FormScratch())
            var blocks: [FormBlock] = [], kept: [Int] = []
            for i in job * FormMesher.portion..<min(active.count, (job + 1) * FormMesher.portion) {
                let block = mesher.mesh(grid.index(active[i].origin), origin: active[i].origin, field: active[i].field)
                if !block.cells.isEmpty { blocks.append(block); kept.append(i) }
            }
            return (blocks, kept)
        }
        let blocks = meshed.flatMap(\.blocks)
        let builder = FormFaceBuilder(grid: grid, blocks: blocks, wantsParts: wantsParts)
        let faceJobs = (blocks.count + FormMesher.portion - 1) / FormMesher.portion
        let faces = formParallelMap(faceJobs, threads: threads) { job -> (indices: [UInt32], parts: [Int32]) in
            var indices: [UInt32] = [], parts: [Int32] = []
            for i in job * FormMesher.portion..<min(blocks.count, (job + 1) * FormMesher.portion) {
                let made = builder.faces(of: i)
                indices += made.indices
                parts += made.parts
            }
            return (indices, parts)
        }
        var surface = FormSurface()
        surface.blocks = blocks.count
        surface.cells = blocks.reduce(0) { $0 + $1.cells.count }
        surface.positions.reserveCapacity(blocks.reduce(0) { $0 + $1.positions.count })
        surface.normals.reserveCapacity(surface.positions.capacity)
        for block in blocks {
            surface.positions += block.positions
            surface.normals += block.normals
        }
        surface.indices.reserveCapacity(faces.reduce(0) { $0 + $1.indices.count })
        for made in faces {
            surface.indices += made.indices
            surface.parts += made.parts
        }
        if relaxes {
            var ranges: [Range<Int>] = [], total = 0
            for block in blocks { ranges.append(total..<total + block.positions.count); total += block.positions.count }
            FormRelax.relax(&surface, ranges: ranges, fields: meshed.flatMap(\.kept).map { active[$0].field }, cell: grid.cell,
                            portion: FormMesher.portion, threads: threads)
        }
        if tidies { FormTidy.tidy(&surface, field: root, cell: grid.cell, threads: threads) }
        return surface
    }
}
