import Foundation

/// Points inserted along edges, ordered by parameter from the edge's first vertex.
struct EdgeInsertions {
    var points: [[(t: Float, vertex: Int)]]

    init(edges: Int) { points = [[(t: Float, vertex: Int)]](repeating: [], count: edges) }

    /// Add evenly spaced or explicit points to an edge, creating their vertices.
    mutating func insert(_ ts: [Float], on e: Int, of mesh: PolyMesh, into builder: inout PolyBuilder) {
        let (a, b) = mesh.edgeVertices(e)
        var chain = [a]
        for t in ts {
            let v = builder.vertex(mix(mesh.positions[a], mesh.positions[b], t))
            points[e].append((t, v))
        }
        points[e].sort { $0.t < $1.t }
        chain += points[e].map(\.vertex)
        chain.append(b)
        for i in 0..<(chain.count - 1) { builder.inherit(a, b, to: chain[i], chain[i + 1]) }
    }
}

extension PolyMesh {
    /// A face with the inserted points spliced into its edges. `corner[i]`
    /// is where original corner `i` landed in the expanded polygon.
    func expanded(_ f: Int, _ inserted: EdgeInsertions) -> (vertices: [Int], uvs: [V2], corner: [Int]) {
        var vertices: [Int] = [], uvs: [V2] = [], corner: [Int] = []
        for h in face(f) {
            corner.append(vertices.count)
            vertices.append(corners[h])
            uvs.append(self.uvs[h])
            let e = edges[h], forward = corners[h] == edgeVertices(e).0
            let points = forward ? inserted.points[e] : inserted.points[e].reversed()
            for (t, v) in points {
                vertices.append(v)
                uvs.append(V2.lerp(self.uvs[h], self.uvs[next(h)], forward ? t : 1 - t))
            }
        }
        return (vertices, uvs, corner)
    }

    /// Texture coordinate of a point on face `f`, by a least-squares affine fit
    /// of the face's corner UVs in its own plane. Exact for affine charts.
    func uv(in f: Int, at p: V3) -> V2 {
        let range = face(f), n = faceNormal(f)
        let helper = abs(n.x) < 0.6 ? V3(1, 0, 0) : V3(0, 1, 0)
        let u = normalized(cross(helper, n)), w = cross(n, u), o = positions[corners[range.lowerBound]]
        var m = [Double](repeating: 0, count: 6), ru = D3.zero, rv = D3.zero
        for h in range {
            let d = positions[corners[h]] - o
            let x = Double(dot(d, u)), y = Double(dot(d, w)), t = uvs[h]
            m[0] += x * x; m[1] += x * y; m[2] += x; m[3] += y * y; m[4] += y; m[5] += 1
            ru += D3(x, y, 1) * Double(t.x)
            rv += D3(x, y, 1) * Double(t.y)
        }
        let d = p - o, q = D3(Double(dot(d, u)), Double(dot(d, w)), 1)
        let rows = [D3(m[0], m[1], m[2]), D3(m[1], m[3], m[4]), D3(m[2], m[4], m[5])]
        guard let cu = solve3(rows, ru), let cv = solve3(rows, rv) else {
            let nearest = range.min { length(positions[corners[$0]] - p) < length(positions[corners[$1]] - p) }!
            return uvs[nearest]
        }
        return V2(Float((cu * q).sum()), Float((cv * q).sum()))
    }

    /// Open boundary loops as half-edge chains in their own direction.
    func boundaryLoops() -> [[Int]] {
        var seen = [Bool](repeating: false, count: cornerCount), loops: [[Int]] = []
        for start in corners.indices where twins[start] < 0 && !seen[start] {
            var loop: [Int] = [], h = start
            repeat {
                seen[h] = true
                loop.append(h)
                var g = next(h)
                while twins[g] >= 0 { g = next(twins[g]) }
                h = g
            } while h != start && !seen[h]
            loops.append(loop)
        }
        return loops
    }

    /// Texture coordinates in meters on the loop's best-fit plane.
    func planarUVs(_ points: [V3]) -> [V2] {
        var n = V3.zero
        for i in points.indices { n += cross(points[i], points[(i + 1) % points.count]) }
        n = normalized(n)
        if n == .zero { n = V3(0, 1, 0) }
        let helper = abs(n.x) < 0.6 ? V3(1, 0, 0) : V3(0, 1, 0)
        let u = normalized(cross(helper, n)), w = cross(n, u)
        return points.map { V2(dot($0, u), dot($0, w)) }
    }

    /// Mean of the selected vertices, or the origin when none are.
    func centroid(_ vertices: [Bool]) -> V3 {
        var sum = D3.zero, count = 0.0
        for v in vertices.indices where vertices[v] {
            sum += D3(positions[v])
            count += 1
        }
        return count > 0 ? V3(sum / count) : .zero
    }
}

extension V2 {
    static func lerp(_ a: V2, _ b: V2, _ t: Float) -> V2 { a + (b - a) * t }
}

/// Euler rotation about X, then Y, then Z.
func rotate(_ p: V3, by angles: V3) -> V3 {
    let (cx, sx, cy, sy, cz, sz) = (cosf(angles.x), sinf(angles.x), cosf(angles.y), sinf(angles.y), cosf(angles.z), sinf(angles.z))
    let x = V3(p.x, cx * p.y - sx * p.z, sx * p.y + cx * p.z)
    let y = V3(cy * x.x + sy * x.z, x.y, -sy * x.x + cy * x.z)
    return V3(cz * y.x - sz * y.y, sz * y.x + cz * y.y, y.z)
}

/// Cramer's rule for a symmetric 3x3 system; nil when nearly singular.
func solve3(_ rows: [D3], _ b: D3) -> D3? {
    func det(_ a: D3, _ b: D3, _ c: D3) -> Double {
        a.x * (b.y * c.z - b.z * c.y) - a.y * (b.x * c.z - b.z * c.x) + a.z * (b.x * c.y - b.y * c.x)
    }
    let d = det(rows[0], rows[1], rows[2])
    let scale = rows.map { ($0 * $0).sum() }.max() ?? 0
    guard abs(d) > 1e-12 * max(1e-30, scale * scale.squareRoot()) else { return nil }
    func column(_ i: Int) -> [D3] { rows.enumerated().map { j, r in var r = r; r[i] = b[j]; return r } }
    return D3(det(column(0)[0], column(0)[1], column(0)[2]), det(column(1)[0], column(1)[1], column(1)[2]),
              det(column(2)[0], column(2)[1], column(2)[2])) / d
}
