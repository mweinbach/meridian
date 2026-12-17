import Foundation

/// Evens out a meshed surface. Meshing leaves a few needle-thin triangles
/// where the surface clips the corner of a cell, and those fold over as soon
/// as anything displaces or simplifies the mesh. Here each vertex on smooth
/// surface slides toward the middle of its neighbours and is put back on the
/// surface. A vertex on a straight crease slides along the crease only, and
/// vertices on corners and curved creases stay exactly where they are.
enum FormRelax {
    static let rounds = 3
    /// Faces leaning further than this from a vertex's own normal mark it as a crease: about 25 degrees.
    private static let crease: Float = 0.906

    /// `ranges` are the vertices of each block, in order, `fields` the field
    /// near each block, and `cells` each block's cell size when they differ. Work is shared out by block, so the result does
    /// not depend on the number of threads.
    static func relax(_ surface: inout FormSurface, ranges: [Range<Int>], fields: [FormField], cell: Float, cells: [Float]? = nil, portion: Int, threads: Int) {
        let count = surface.positions.count, indices = surface.indices
        guard count > 0 else { return }
        // The two other corners of every triangle round each vertex, in triangle order.
        var start = [UInt32](repeating: 0, count: count + 1)
        for i in indices { start[Int(i) + 1] += 2 }
        for v in 0..<count { start[v + 1] += start[v] }
        var next = start, around = [UInt32](repeating: 0, count: indices.count * 2)
        for t in stride(from: 0, to: indices.count, by: 3) {
            for k in 0..<3 {
                let v = Int(indices[t + k])
                around[Int(next[v])] = indices[t + (k + 1) % 3]
                around[Int(next[v]) + 1] = indices[t + (k + 2) % 3]
                next[v] += 2
            }
        }
        let rows = start, ring = around, jobs = (ranges.count + portion - 1) / portion

        let original = surface.positions, normals = surface.normals
        let free = formParallelMap(jobs, threads: threads) { job -> [Bool] in
            var free: [Bool] = []
            for block in job * portion..<min(ranges.count, (job + 1) * portion) {
                let cell = cells?[block] ?? cell
                for v in ranges[block] {
                    var smooth = rows[v + 1] > rows[v]
                    for entry in stride(from: Int(rows[v]), to: Int(rows[v + 1]), by: 2) where smooth {
                        let a = original[Int(ring[entry])] - original[v], b = original[Int(ring[entry + 1])] - original[v]
                        let face = cross(a, b), size = length(face)
                        // A needle has no direction worth trusting, and is the very thing to be fixed.
                        if size < 0.05 * cell * max(length(a), length(b), length(a - b)) { continue }
                        smooth = dot(face, normals[v]) >= crease * size
                    }
                    free.append(smooth)
                }
            }
            return free
        }.flatMap { $0 }

        for _ in 0..<rounds {
            let old = surface.positions, before = surface.normals
            let moved = formParallelMap(jobs, threads: threads) { job -> [(V3, V3)] in
                var result: [(V3, V3)] = []
                for block in job * portion..<min(ranges.count, (job + 1) * portion) {
                    let field = fields[block], cell = cells?[block] ?? cell
                    for v in ranges[block] {
                        let p = old[v], n = before[v], first = Int(rows[v]), last = Int(rows[v + 1])
                        var q = p, facing = n
                        if free[v] {
                            var middle = V3.zero
                            for entry in first..<last { middle += old[Int(ring[entry])] }
                            var slide = (middle / Float(last - first) - p) * 0.6
                            slide -= n * dot(slide, n)
                            let reach = length(slide)
                            if reach > cell * 0.4 { slide *= cell * 0.4 / reach }
                            q = p + slide
                            for _ in 0..<2 { q -= formGradient(field, q, cell * 0.05) * field.distance(q) }
                            guard abs(field.distance(q)) <= cell * 0.01, length(q - p) <= cell * 0.5 else { result.append((p, n)); continue }
                            facing = formGradient(field, q, cell * 0.05)
                        } else {
                            // On a crease: slide along it, toward the middle of the crease vertices either side.
                            var along = V3.zero, ahead = V3.zero, behind = V3.zero, straight = true
                            for entry in first..<last where !free[Int(ring[entry])] {
                                let d = old[Int(ring[entry])] - p, far = length(d)
                                if far == 0 { continue }
                                if along == .zero { along = d / far }
                                let lean = dot(d, along) / far
                                if abs(lean) < 0.94 { straight = false; break }
                                if lean > 0 { if ahead == .zero || far < length(ahead) { ahead = d } }
                                else if behind == .zero || far < length(behind) { behind = d }
                            }
                            guard straight, ahead != .zero, behind != .zero else { result.append((p, n)); continue }
                            // Only where the crease runs straight, so the vertex cannot leave it.
                            let chord = normalized(ahead - behind)
                            guard length(ahead - chord * dot(ahead, chord)) <= cell * 0.02 else { result.append((p, n)); continue }
                            q = p + chord * dot((ahead + behind) * 0.3, chord)
                            // A rim that curves gently looks straight from here; stay where the surface is.
                            guard abs(field.distance(q)) <= max(abs(field.distance(p)), cell * 0.01) else { result.append((p, n)); continue }
                        }
                        // Keep the move only if it turned no face over.
                        var sound = true
                        for entry in stride(from: first, to: last, by: 2) where sound {
                            let a = old[Int(ring[entry])], b = old[Int(ring[entry + 1])]
                            sound = dot(cross(a - q, b - q), cross(a - p, b - p)) >= 0
                        }
                        result.append(sound ? (q, facing) : (p, n))
                    }
                }
                return result
            }
            var v = 0
            for job in moved { for (p, n) in job { surface.positions[v] = p; surface.normals[v] = n; v += 1 } }
        }
    }
}
