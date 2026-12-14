import Foundation

/// Gives a meshed surface its render normals. A vertex on smooth surface
/// keeps the field's own normal, which is exact however coarse the mesh. A
/// vertex on a crease or corner is split, one copy for each group of faces
/// that lean alike, so the crease shades hard instead of rounding over.
enum FormShading {
    /// Vertices handed to one job. Fixed, so results do not depend on thread count.
    private static let portion = 32768
    private static let groups = 8

    private struct Piece: Sendable {
        var normals: [V3] = []
        /// Extra copies each vertex needs, their normals, and the group of every corner.
        var copies: [UInt8] = []
        var extra: [V3] = []
        var group: [UInt8] = []
    }

    static func shade(_ surface: FormSurface, sharpAngle: Float, threads: Int) -> (vertices: [Vertex], indices: [UInt32]) {
        let positions = surface.positions, indices = surface.indices, count = positions.count
        // The corners at each vertex, in triangle order.
        var start = [UInt32](repeating: 0, count: count + 1)
        for i in indices { start[Int(i) + 1] += 1 }
        for v in 0..<count { start[v + 1] += start[v] }
        var next = start, corners = [UInt32](repeating: 0, count: indices.count)
        for (corner, v) in indices.enumerated() {
            corners[Int(next[Int(v)])] = UInt32(corner)
            next[Int(v)] += 1
        }
        let rows = start, slots = corners, cosine = Float(cos(Double(sharpAngle) * .pi / 180)), split = sharpAngle < 180
        let jobs = (count + portion - 1) / portion
        let pieces = formParallelMap(jobs, threads: threads) { job -> Piece in
            let range = job * portion..<min(count, (job + 1) * portion)
            var piece = Piece()
            piece.normals.reserveCapacity(range.count)
            piece.copies.reserveCapacity(range.count)
            piece.group = [UInt8](repeating: 0, count: Int(rows[range.upperBound] - rows[range.lowerBound]))
            withUnsafeTemporaryAllocation(of: V3.self, capacity: groups * 2) { memory in
                for v in range {
                    let own = surface.normals[v], first = Int(rows[v]), last = Int(rows[v + 1])
                    func face(_ entry: Int) -> V3 {
                        let t = Int(slots[entry]) / 3 * 3
                        let a = positions[Int(indices[t])], b = positions[Int(indices[t + 1])], c = positions[Int(indices[t + 2])]
                        return cross(b - a, c - a)
                    }
                    var smooth = true
                    if split {
                        for entry in first..<last {
                            let n = normalized(face(entry))
                            if n != .zero, dot(n, own) < cosine { smooth = false; break }
                        }
                    }
                    if smooth {
                        piece.normals.append(own)
                        piece.copies.append(0)
                        continue
                    }
                    // Group the faces round the vertex by which way they lean.
                    var used = 0
                    for entry in first..<last {
                        let area = face(entry), n = normalized(area)
                        if n == .zero { continue }
                        var best = -1, score = -Float.infinity
                        for g in 0..<used where dot(memory[g], n) > score { (best, score) = (g, dot(memory[g], n)) }
                        if best < 0 || (score < cosine && used < groups) {
                            best = used
                            used += 1
                            memory[best] = n
                            memory[groups + best] = .zero
                        }
                        memory[groups + best] += area
                        piece.group[entry - Int(rows[range.lowerBound])] = UInt8(best)
                    }
                    piece.normals.append(used > 0 ? normalized(memory[groups]) : own)
                    piece.copies.append(UInt8(max(0, used - 1)))
                    for g in 1..<max(1, used) { piece.extra.append(normalized(memory[groups + g])) }
                }
            }
            return piece
        }
        var vertices: [Vertex] = [], result = indices
        vertices.reserveCapacity(count + pieces.reduce(0) { $0 + $1.extra.count })
        for piece in pieces { for n in piece.normals { vertices.append(Vertex(position: positions[vertices.count], normal: n, uv: .zero)) } }
        for (job, piece) in pieces.enumerated() where !piece.extra.isEmpty {
            let low = job * portion
            var taken = 0
            for (offset, copies) in piece.copies.enumerated() where copies > 0 {
                let v = low + offset, base = vertices.count
                for g in 0..<Int(copies) { vertices.append(Vertex(position: positions[v], normal: piece.extra[taken + g], uv: .zero)) }
                taken += Int(copies)
                for entry in Int(rows[v])..<Int(rows[v + 1]) {
                    let group = Int(piece.group[entry - Int(rows[low])])
                    if group > 0 { result[Int(corners[entry])] = UInt32(base + group - 1) }
                }
            }
        }
        return (vertices, result)
    }
}
