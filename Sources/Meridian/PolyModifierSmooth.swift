import Foundation

extension PolyMesh {
    /// Laplacian smoothing of the selected vertices, `count` rounds of moving
    /// each one `amount` of the way to the weighted mean of its neighbours.
    /// `uniform` weighs every neighbour alike; `cotangent` weighs an edge by
    /// the cotangents of the angles facing it in the faces' triangles, so the
    /// surface relaxes toward its own shape rather than toward even edges.
    /// `preserve` follows each step with Taubin's inflating step, which keeps
    /// the volume instead of shrinking it. Open boundaries move `along`
    /// themselves (default), stay `fixed`, or move `free`ly like any vertex.
    /// Every round reads the positions of the round before, so the order of
    /// vertices does not matter.
    func smoothed(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let rounds = edit.count ?? 1, lambda = Double(edit.amount ?? 0.5), border = edit.modifier.border ?? "along"
        guard chosen.contains(true), lambda > 0 else { return self }
        // Taubin's pass band of 0.1 sets the inflating factor from the shrinking one.
        let mu = edit.modifier.preserve == true ? 1 / (0.1 - 1 / lambda) : 0
        let boundary = (0..<vertexCount).map { isBoundary(vertex: $0) }
        let cotangent = edit.mode == "cotangent"
        // Neighbours of each vertex with their weights, fixed for every round when uniform.
        var rings = [[(Int, Double)]](repeating: [], count: vertexCount)
        func weights(_ p: [D3]) {
            var edgeWeight = [Double](repeating: 0, count: edgeCount)
            if cotangent {
                for f in 0..<faceCount {
                    var tri: [Int] = []
                    triangulate(f, normal: faceNormal(f)) { h in
                        tri.append(h)
                        guard tri.count == 3 else { return }
                        for k in 0..<3 {
                            // The angle at corner k faces the edge between the other two corners.
                            let a = corners[tri[(k + 1) % 3]], b = corners[tri[(k + 2) % 3]], o = p[corners[tri[k]]]
                            let u = p[a] - o, w = p[b] - o
                            let c = D3(u.y * w.z - u.z * w.y, u.z * w.x - u.x * w.z, u.x * w.y - u.y * w.x)
                            let sine = (c * c).sum().squareRoot()
                            guard sine > 1e-30, let e = edge(between: a, b) else { continue }
                            edgeWeight[e] += (u * w).sum() / sine / 2
                        }
                        tri.removeAll(keepingCapacity: true)
                    }
                }
            }
            for v in 0..<vertexCount where chosen[v] {
                var ring: [(Int, Double)] = []
                for e in vertexEdges(v) {
                    if border == "along" && boundary[v] && !isBoundary(edge: e) { continue }
                    let (a, b) = edgeVertices(e)
                    // Obtuse triangles give negative cotangents; a small floor keeps every neighbour pulling.
                    ring.append((a == v ? b : a, cotangent ? max(edgeWeight[e], 1e-4) : 1))
                }
                rings[v] = ring
            }
        }
        var p = positions.map(D3.init)
        weights(p)
        func step(_ factor: Double) {
            var next = p
            for v in 0..<vertexCount where chosen[v] && !(border == "fixed" && boundary[v]) {
                let ring = rings[v]
                guard !ring.isEmpty else { continue }
                var sum = D3.zero, total = 0.0
                for (w, weight) in ring { sum += p[w] * weight; total += weight }
                guard total > 0 else { continue }
                next[v] = p[v] + (sum / total - p[v]) * factor
            }
            p = next
        }
        for round in 0..<rounds {
            if cotangent && round > 0 { weights(p) }
            step(lambda)
            if mu != 0 { step(mu) }
        }
        return try moving(p.map { V3($0) })
    }

    /// The edge joining two vertices, if any.
    func edge(between a: Int, _ b: Int) -> Int? {
        for h in outgoing(a) {
            if target(h) == b { return edges[h] }
            let back = prev(h)
            if corners[back] == b { return edges[back] }
        }
        return nil
    }
}
