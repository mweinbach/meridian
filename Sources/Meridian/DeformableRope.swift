import Foundation

/// How a rope starts out and how it is drawn.
extension DeformableRig {
    /// Let a rope that is longer than the straight line between its
    /// particles hang: every particle drops along a parabola whose depth
    /// makes the rope's length come out right. The ends stay where they are.
    static func hang(_ points: inout [D3], length: Double) {
        let n = points.count - 1
        guard n > 1 else { return }
        let straight = points
        func placed(_ depth: Double) -> [D3] {
            straight.enumerated().map { i, p in
                let t = Double(i) / Double(n)
                return p - D3(0, depth * 4 * t * (1 - t), 0)
            }
        }
        func measure(_ line: [D3]) -> Double { zip(line, line.dropFirst()).reduce(0) { $0 + ($1.1 - $1.0).norm } }
        guard measure(straight) < length else { return }
        // Bisect the depth: length grows with it. A fixed count, so the same bits.
        var low = 0.0, high = length
        for _ in 0..<48 {
            let middle = (low + high) / 2
            if measure(placed(middle)) < length { low = middle } else { high = middle }
        }
        // The drop bunches the particles near the middle. Put them back at
        // even steps along the curve, so no link starts out stretched.
        let curve = placed(low), step = measure(curve) / Double(n)
        var from = 0, behind = 0.0
        for i in 1..<n {
            let want = step * Double(i)
            var span = (curve[from + 1] - curve[from]).norm
            while from < n - 1, behind + span < want {
                behind += span
                from += 1
                span = (curve[from + 1] - curve[from]).norm
            }
            points[i] = curve[from] + (curve[from + 1] - curve[from]) * (span > 0 ? (want - behind) / span : 0)
        }
    }

    /// Where the triangles of a rope's tube go: a ring of `sides + 1`
    /// vertices at every particle, the last on top of the first so the
    /// texture can close, and a fan over each end.
    static func tubeIndices(particles: Int, sides: Int) -> [UInt32] {
        let ring = UInt32(sides + 1)
        var indices = [UInt32]()
        indices.reserveCapacity(6 * sides * particles)
        for i in 0..<UInt32(particles - 1) {
            for k in 0..<UInt32(sides) {
                let a = i * ring + k, b = a + ring
                indices += [a, a + 1, b + 1, a, b + 1, b]
            }
        }
        let caps = UInt32(particles) * ring
        for (cap, flip) in [(caps, false), (caps + ring + 1, true)] {
            for k in 0..<UInt32(sides) {
                indices += flip ? [cap, cap + 1 + k, cap + 2 + k] : [cap, cap + 2 + k, cap + 1 + k]
            }
        }
        return indices
    }

    /// The tube's vertices around a line of particles, relative to `anchor`.
    /// Each ring's frame is the last one turned as little as the rope turns,
    /// so the tube does not twist where the rope swings.
    static func tubeVertices(_ points: [D3], anchor: D3, radius: Double, sides: Int) -> [Vertex] {
        let n = points.count
        var vertices = [Vertex]()
        vertices.reserveCapacity((n + 2) * (sides + 1) + 2)
        func tangent(_ i: Int) -> D3 {
            let d = points[min(n - 1, i + 1)] - points[max(0, i - 1)], length = d.norm
            return length > 1e-12 ? d / length : D3(0, 1, 0)
        }
        var along = tangent(0)
        var side = along.crossed(with: abs(along.y) < 0.9 ? D3(0, 1, 0) : D3(1, 0, 0))
        side /= side.norm
        var travelled = 0.0
        let around = 2 * Double.pi * radius
        var ends = [(center: D3, along: D3, side: D3)]()
        for i in 0..<n {
            along = tangent(i)
            let kept = side - along * (side * along).sum(), size = kept.norm
            if size > 1e-9 { side = kept / size }
            let across = along.crossed(with: side)
            if i > 0 { travelled += (points[i] - points[i - 1]).norm }
            for k in 0...sides {
                let angle = 2 * Double.pi * Double(k) / Double(sides)
                let out = side * cos(angle) + across * sin(angle)
                vertices.append(Vertex(position: V3(points[i] + out * radius - anchor), normal: V3(out),
                                       uv: V2(Float(k) / Float(sides), Float(travelled / around))))
            }
            if i == 0 || i == n - 1 { ends.append((points[i], along, side)) }
        }
        // The first end faces back along the rope, the last one forward.
        for (end, facing) in zip(ends, [-1.0, 1.0]) {
            let across = end.along.crossed(with: end.side), normal = V3(end.along * facing)
            vertices.append(Vertex(position: V3(end.center - anchor), normal: normal, uv: V2(0.5, 0.5)))
            for k in 0...sides {
                let angle = 2 * Double.pi * Double(k) / Double(sides)
                let out = end.side * cos(angle) + across * sin(angle)
                vertices.append(Vertex(position: V3(end.center + out * radius - anchor), normal: normal,
                                       uv: V2(Float(0.5 + 0.5 * cos(angle)), Float(0.5 + 0.5 * sin(angle)))))
            }
        }
        return vertices
    }

    /// Separate capped tubes for each contiguous unbroken span of a torn rope.
    static func tornTubeMesh(_ points: [D3], tornLinks: [Int], anchor: D3, radius: Double, sides: Int) -> Mesh? {
        let count = points.count
        guard count >= 2 else { return nil }
        let broken = Set(tornLinks)
        var vertices = [Vertex]()
        var indices = [UInt32]()
        var runStart = 0
        while runStart < count {
            var runEnd = runStart
            while runEnd + 1 < count && !broken.contains(runEnd) { runEnd += 1 }
            if runEnd > runStart {
                let span = Array(points[runStart...runEnd])
                let base = UInt32(vertices.count)
                vertices += tubeVertices(span, anchor: anchor, radius: radius, sides: sides)
                for idx in tubeIndices(particles: span.count, sides: sides) {
                    indices.append(base + idx)
                }
            }
            runStart = runEnd + 1
        }
        return indices.isEmpty ? nil : Mesh(vertices: vertices, indices: indices)
    }
}
