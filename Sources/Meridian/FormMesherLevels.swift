import Foundation

extension FormSurface {
    /// Whether every edge has exactly one triangle on each side: the surface is closed, and nowhere do
    /// three sheets meet along an edge. Checked after stitching blocks of different sizes.
    var isClosedAndManifold: Bool {
        var edges = [UInt64](repeating: 0, count: indices.count)
        for t in stride(from: 0, to: indices.count, by: 3) {
            for k in 0..<3 { edges[t + k] = UInt64(indices[t + k]) << 32 | UInt64(indices[t + (k + 1) % 3]) }
        }
        edges.sort()
        // Each directed edge once, and its opposite once.
        for i in 1..<max(1, edges.count) where edges[i] == edges[i - 1] { return false }
        for edge in edges {
            let opposite = edge << 32 | edge >> 32
            var low = 0, high = edges.count
            while low < high {
                let mid = (low + high) / 2
                if edges[mid] < opposite { low = mid + 1 } else { high = mid }
            }
            guard low < edges.count, edges[low] == opposite else { return false }
        }
        return true
    }
}

extension FormMesher {
    /// The blocks to mesh once every block that `wanted` asks to be finer has
    /// been cut into eight, in the order of `active` with each cut block's
    /// pieces in its place; and the blocks that were cut.
    private func tree(_ active: [(origin: SIMD3<Int32>, field: FormField)], _ wanted: FormWanted) -> (leaves: [Leaf], cut: Set<UInt64>) {
        guard !wanted.isEmpty else { return (active.map { Leaf(level: 0, place: $0.origin, field: $0.field) }, []) }
        let grown = formParallelMap(active.count, threads: threads) { i -> (leaves: [Leaf], cut: [UInt64]) in
            var leaves: [Leaf] = [], cut: [UInt64] = []
            func grow(_ level: Int, _ place: SIMD3<Int32>, _ field: FormField) {
                guard wanted.splits(level, place) else { leaves.append(Leaf(level: level, place: place, field: field)); return }
                cut.append(FormLevels.key(level, place))
                let finer = grid.refined(level + 1)
                for n in 0..<8 {
                    let child = place &* 2 &+ SIMD3<Int32>(Int32(n & 1), Int32(n >> 1 & 1), Int32(n >> 2))
                    if let near = near(child, 1, field, in: finer) { grow(level + 1, child, near) }
                }
            }
            grow(0, active[i].origin, active[i].field)
            return (leaves, cut)
        }
        var leaves = grown.flatMap(\.leaves)
        let cut = Set(grown.flatMap(\.cut))
        guard !cut.isEmpty else { return (leaves, cut) }
        for i in leaves.indices {
            var bits: UInt32 = 0
            for c in 0..<27 where c != 13 {
                let other = leaves[i].place &+ FormLevels.offset(c)
                if other.x >= 0, other.y >= 0, other.z >= 0, cut.contains(FormLevels.key(leaves[i].level, other)) { bits |= 1 << UInt32(c) }
            }
            leaves[i].finer = bits
        }
        return (leaves, cut)
    }

    /// Mesh with the cells halved wherever a feature is too thin for them.
    /// Each round meshes the blocks that are new, notes the thin places they
    /// find, and cuts the blocks holding those finer; it ends when a round
    /// finds nothing that asks for more.
    func layered(_ active: [(origin: SIMD3<Int32>, field: FormField)]) -> FormSurface {
        // A round feature may be cut once more than a flat one.
        var wanted = FormWanted(grid: grid, levels: levels > 0 ? levels + 1 : 0)
        let reach = min(relief, grid.cell)
        var cache: [UInt64: (finer: UInt32, block: FormBlock)] = [:]
        var leaves: [Leaf] = [], cut: Set<UInt64> = [], thinnest = Float.infinity, slanted = Float.infinity
        for _ in 0..<levels + 12 {
            (leaves, cut) = tree(active, wanted)
            let todo = leaves.filter { leaf in cache[leaf.key].map { $0.finer != leaf.finer } ?? true }
            var grew = false
            for (leaf, block) in zip(todo, mesh(todo)) {
                cache[leaf.key] = (leaf.finer, block)
                for finding in block.findings {
                    // A blade's edge thins to nothing, so sheets and wires measured squarely count toward the
                    // thinnest first, and what was only measured on a slant when there were none of those.
                    if finding.tapered { slanted = min(slanted, finding.thickness) } else { thinnest = min(thinnest, finding.thickness) }
                    guard levels > 0 else { continue }
                    let need = FormThin.need(finding, cell: grid.cell, levels: levels)
                    if wanted.note(finding, want: need.want, reach: reach) { grew = true }
                }
                // The rim of a thin feature cannot be measured across, having nothing to face, so the cells
                // beside a finer block can still be too large for it. Two sheets in one of them show it.
                if levels > 0, block.crowded, wanted.note(crowded: leaf.level, leaf.place) { grew = true }
            }
            if !grew { break }
            if asks {
                var surface = FormSurface()
                surface.halves = true
                return surface
            }
        }
        let all = leaves.map { cache[$0.key]!.block }
        var map: FormLevels?
        if leaves.contains(where: { $0.level > 0 }) {
            var slots: [UInt64: Int32] = [:]
            for key in cut { slots[key] = FormLevels.cut }
            var next: Int32 = 0
            for (leaf, block) in zip(leaves, all) {
                slots[leaf.key] = block.cells.isEmpty ? FormLevels.bare : next
                if !block.cells.isEmpty { next += 1 }
            }
            map = FormLevels(slots: slots)
        }
        var surface = assemble(all.filter { !$0.cells.isEmpty }, levels: map)
        if surface.broken {
            // Blocks of different sizes failed to meet cleanly somewhere. Keep the grid whole instead, and say what was lost.
            var plain = self
            plain.levels = 0
            var whole = plain.layered(active)
            whole.unstitched = true
            return whole
        }
        let fine = surface.thin.refinedTriangles
        surface.thin = report(all)
        surface.thin.refinedTriangles = fine
        // The final blocks no longer see as thin what they now hold, so this is kept from every round.
        surface.thin.thinnest = thinnest.isFinite ? thinnest : slanted.isFinite ? slanted : 0
        return surface
    }

    /// What the thin places found in the final blocks came to.
    private func report(_ blocks: [FormBlock]) -> FormThinReport {
        var report = FormThinReport()
        report.limit = FormThin.span * grid.cell / Float(1 << levels)
        var lost: [(place: SIMD3<Int32>, finding: FormThinFinding)] = []
        for block in blocks {
            if !block.cells.isEmpty { report.levels = max(report.levels, block.level) }
            for finding in block.findings {
                let need = FormThin.need(finding, cell: grid.cell, levels: levels)
                guard need.lost else { continue }
                let at = ((finding.position - grid.origin) / grid.cell).rounded(.down)
                lost.append((SIMD3(Int32(at.x), Int32(at.y), Int32(at.z)), finding))
            }
        }
        lost.sort { a, b in
            if a.finding.thickness != b.finding.thickness { return a.finding.thickness < b.finding.thickness }
            return (a.place.z, a.place.y, a.place.x) < (b.place.z, b.place.y, b.place.x)
        }
        var seen = Set<SIMD3<Int32>>()
        for item in lost where seen.insert(item.place).inserted {
            if report.lost.count < 8 {
                report.lost.append(.init(at: item.finding.position, thickness: item.finding.thickness, kind: item.finding.gap ? "gap" : "solid"))
            }
        }
        report.lostPlaces = seen.count
        return report
    }
}
