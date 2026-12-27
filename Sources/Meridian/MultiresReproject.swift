import Foundation

/// Settings for `MultiresSculpt.reproject(from:options:)`.
public struct MultiresReprojectOptions: Sendable, Equatable {
    /// Maximum distance in metres from a subdivided vertex to the source surface.
    /// Nil picks 8% of the source's bounding diagonal.
    public var maxDistance: Float?
    /// Largest angle in radians between the vertex normal and the matched source normal
    /// (0.05...π, default 80°). Prevents rays and nearest-point lookups from crossing thin parts.
    public var normalAngle: Float
    /// Also snap level 0 (the base cage) to the source before projecting higher levels.
    public var includeBase: Bool
    /// Blend toward the projected point (0...1, default 1).
    public var project: Float
    /// Optional relaxation passes applied to displacement deltas of missed vertices (0...20, default 0).
    public var smooth: Int

    public init(maxDistance: Float? = nil, normalAngle: Float = 80 * .pi / 180,
                includeBase: Bool = false, project: Float = 1, smooth: Int = 0) {
        self.maxDistance = maxDistance
        self.normalAngle = normalAngle
        self.includeBase = includeBase
        self.project = project
        self.smooth = smooth
    }

    public func validate() throws {
        if let d = maxDistance, !(d.isFinite && d > 0 && d <= 1e6) {
            throw ModelingError("maxDistance must be above 0 and at most 1000000 metres, not \(d)")
        }
        guard normalAngle.isFinite && normalAngle >= 0.05 && normalAngle <= Float.pi + 1e-5 else {
            throw ModelingError("normalAngle must be 0.05...π radians")
        }
        guard project.isFinite && (0...1).contains(project) else {
            throw ModelingError("project must be 0...1, not \(project)")
        }
        guard (0...20).contains(smooth) else {
            throw ModelingError("smooth must be 0...20 passes, not \(smooth)")
        }
    }
}

/// Summary of a `MultiresSculpt.reproject` pass, measured on the finest projected level.
public struct MultiresReprojectReport: Sendable, Equatable, Encodable {
    /// Vertices that found a normal-aligned match on the source surface.
    public let projected: Int
    /// Vertices that found no match and were filled from neighbors or kept.
    public let missed: Int
    /// Vertices pulled back to prevent face inversion or isolated spikes.
    public let clamped: Int
    /// Mean distance from the finest projected level to the source surface, in metres.
    public let meanError: Float
    /// Largest distance from the finest projected level to the source surface, in metres.
    public let maxError: Float
    /// Wall time in seconds (not stored in files).
    public var seconds: Double
}

/// Prepared dense triangle surface for reprojection, backed by `SurfaceTree`.
/// When the target mesh is coarser than the multires level being projected, hits
/// evaluate the smooth Catmull-Clark bicubic limit patch on regular quads (or
/// quadratic-reproducing Phong patches on irregular faces, triangles and raw meshes)
/// instead of snapping onto flat triangulated facets.
struct MultiresReprojectTarget: Sendable {
    let tree: SurfaceTree
    let vertexNormals: [V3]
    let triangleNormals: [V3]
    let diagonal: Float
    let sculpt: Sculpt?
    let polyMesh: PolyMesh?
    /// Source face index for each triangle of `tree` (empty for raw `Mesh` targets).
    let triFace: [Int32]
    /// True when the owning source face is a quad.
    let triIsQuad: [Bool]
    /// Longest edge of the owning source face (or triangle for raw `Mesh` targets).
    let triMeanEdge: [Float]
    /// Catmull-Clark limit positions for smooth `Sculpt` / `PolyMesh` vertices (empty for `Mesh`).
    let limitPositions: [V3]
    /// True when a triangle belongs to a face touching a sharp/creased edge or split normal.
    let triSharp: [Bool]

    init(sculpt: Sculpt, smoothPatches: Bool = true) {
        let n = sculpt.vertexCount, m = sculpt.faceCount, top = sculpt.topology
        let positions = (0..<n).map { sculpt.position($0) }
        var triangles: [SIMD3<Int32>] = []
        var triFace: [Int32] = [], triIsQuad: [Bool] = [], triMeanEdge: [Float] = []
        triangles.reserveCapacity(sculpt.triangleCount)
        triFace.reserveCapacity(sculpt.triangleCount)
        triIsQuad.reserveCapacity(sculpt.triangleCount)
        triMeanEdge.reserveCapacity(sculpt.triangleCount)
        for f in 0..<m {
            let c = top.faces[f]
            let a = positions[Int(c.x)], b = positions[Int(c.y)], d = positions[Int(c.z)]
            if c.w >= 0 {
                let e = positions[Int(c.w)]
                let size = (length(b - a) + length(d - b) + length(e - d) + length(a - e)) / 4
                triangles.append(SIMD3(c.x, c.y, c.z))
                triangles.append(SIMD3(c.x, c.z, c.w))
                triFace.append(Int32(f)); triFace.append(Int32(f))
                triIsQuad.append(true); triIsQuad.append(true)
                triMeanEdge.append(size); triMeanEdge.append(size)
            } else {
                let size = (length(b - a) + length(d - b) + length(a - d)) / 3
                triangles.append(SIMD3(c.x, c.y, c.z))
                triFace.append(Int32(f))
                triIsQuad.append(false)
                triMeanEdge.append(size)
            }
        }
        let tree = SurfaceTree(positions: positions, triangles: triangles)
        let vNorms = (0..<n).map { sculpt.normal($0) }
        let limits = smoothPatches ? Self.sculptLimitPositions(sculpt, positions: positions) : []
        self.init(tree: tree, vertexNormals: vNorms, sculpt: sculpt, polyMesh: nil,
                  triFace: triFace, triIsQuad: triIsQuad, triMeanEdge: triMeanEdge,
                  limitPositions: limits, triSharp: [])
    }

    init(polyMesh: PolyMesh) {
        let tree = SurfaceTree(polyMesh)
        let vNorms = (0..<polyMesh.vertexCount).map { polyMesh.vertexNormal($0) }
        var vertexHard = [Bool](repeating: false, count: polyMesh.vertexCount)
        for e in 0..<polyMesh.edgeCount where polyMesh.sharp[e] || polyMesh.creases[e] > 0 {
            let (a, b) = polyMesh.edgeVertices(e)
            vertexHard[a] = true
            vertexHard[b] = true
        }
        let faceCount = polyMesh.faceCount
        var faceEdge = [Float](repeating: 0, count: faceCount)
        var faceQuad = [Bool](repeating: false, count: faceCount)
        var faceHard = [Bool](repeating: false, count: faceCount)
        for f in 0..<faceCount {
            let r = polyMesh.face(f)
            faceQuad[f] = r.count == 4
            var total: Float = 0, hard = false
            for h in r {
                let v = polyMesh.corners[h], w = polyMesh.target(h)
                total += length(polyMesh.positions[w] - polyMesh.positions[v])
                if vertexHard[v] { hard = true }
            }
            faceEdge[f] = total / Float(max(1, r.count))
            faceHard[f] = hard
        }
        let triFace = tree.faces
        let triIsQuad = triFace.map { faceQuad[Int($0)] }
        let triMeanEdge = triFace.map { faceEdge[Int($0)] }
        let triSharp = triFace.map { faceHard[Int($0)] }
        let limits = Self.polyLimitPositions(polyMesh, vertexHard: vertexHard)
        self.init(tree: tree, vertexNormals: vNorms, sculpt: nil, polyMesh: polyMesh,
                  triFace: triFace, triIsQuad: triIsQuad, triMeanEdge: triMeanEdge,
                  limitPositions: limits, triSharp: triSharp)
    }

    init(mesh: Mesh) {
        let welded = mesh.welded(), index = mesh.indices
        var triangles: [SIMD3<Int32>] = [], triMeanEdge: [Float] = []
        triangles.reserveCapacity(index.count / 3)
        triMeanEdge.reserveCapacity(index.count / 3)
        let nVerts = welded.positions.count
        var sums = [V3](repeating: .zero, count: nVerts)
        var firstNormal = [V3?](repeating: nil, count: nVerts)
        var vertexHard = [Bool](repeating: false, count: nVerts)
        for i in mesh.vertices.indices {
            let w = Int(welded.vertices[i]), vn = mesh.vertices[i].normal
            if let existing = firstNormal[w] {
                if dot(existing, vn) < 0.9995 { vertexHard[w] = true }
            } else {
                firstNormal[w] = vn
            }
        }
        for t in stride(from: 0, to: index.count, by: 3) {
            let a = welded.vertices[Int(index[t])], b = welded.vertices[Int(index[t + 1])], c = welded.vertices[Int(index[t + 2])]
            guard a != b, b != c, c != a else { continue }
            triangles.append(SIMD3(a, b, c))
            let pa = welded.positions[Int(a)], pb = welded.positions[Int(b)], pc = welded.positions[Int(c)]
            triMeanEdge.append((length(pb - pa) + length(pc - pb) + length(pa - pc)) / 3)
            let n = cross(pb - pa, pc - pa)
            sums[Int(a)] += n
            sums[Int(b)] += n
            sums[Int(c)] += n
        }
        let triSharp = triangles.map { vertexHard[Int($0.x)] || vertexHard[Int($0.y)] || vertexHard[Int($0.z)] }
        let tree = SurfaceTree(positions: welded.positions, triangles: triangles)
        self.init(tree: tree, vertexNormals: sums.map(normalized), sculpt: nil, polyMesh: nil,
                  triFace: [], triIsQuad: [], triMeanEdge: triMeanEdge, limitPositions: [], triSharp: triSharp)
    }

    private init(tree: SurfaceTree, vertexNormals: [V3], sculpt: Sculpt?, polyMesh: PolyMesh?,
                 triFace: [Int32], triIsQuad: [Bool], triMeanEdge: [Float],
                 limitPositions: [V3], triSharp: [Bool]) {
        self.tree = tree
        self.vertexNormals = vertexNormals
        self.sculpt = sculpt
        self.polyMesh = polyMesh
        self.triFace = triFace
        self.triIsQuad = triIsQuad
        self.triMeanEdge = triMeanEdge
        self.limitPositions = limitPositions
        self.triSharp = triSharp
        self.triangleNormals = tree.triangles.indices.map { t in
            let (a, b, c) = tree.corners(t)
            return normalized(cross(b - a, c - a))
        }
        if let (lo, hi) = tree.bounds {
            diagonal = length(hi - lo)
        } else {
            diagonal = 0
        }
    }

    @inline(__always) func smoothNormal(of hit: SurfaceTree.Hit) -> V3 {
        let t = tree.triangles[hit.triangle]
        let n = vertexNormals[Int(t.x)] * hit.weights.x + vertexNormals[Int(t.y)] * hit.weights.y + vertexNormals[Int(t.z)] * hit.weights.z
        return dot(n, n) > 1e-12 ? normalized(n) : hit.normal
    }

    @inline(__always) func aligned(_ hit: SurfaceTree.Hit, with facing: V3, minDot: Float) -> Bool {
        let sn = smoothNormal(of: hit)
        return dot(sn, facing) >= minDot && dot(hit.normal, facing) >= minDot - 0.25
    }

    /// Project a single point `(p, n)` onto the source without tunneling through opposing walls.
    @inline(__always) func match(point p: V3, normal n: V3, reach: Float, minDot: Float) -> SurfaceTree.Hit? {
        // First-hit bidirectional rays: never step through an opposing wall, so a ray from
        // one side of a thin ear or finger cannot punch through to the far side of a neighbor.
        var rayHit: SurfaceTree.Hit?
        if let out = tree.raycast(from: p, direction: n, within: reach, frontOnly: false),
           aligned(out, with: n, minDot: minDot) {
            rayHit = out
        }
        if let back = tree.raycast(from: p, direction: -n, within: rayHit?.distance ?? reach, frontOnly: false),
           aligned(back, with: n, minDot: minDot) {
            rayHit = back
        }

        // Normal-gated closest point (catches grazing silhouettes and ear rims without flipping).
        let tNorms = triangleNormals, vNorms = vertexNormals, tris = tree.triangles
        let triMin = minDot - 0.35
        let nearLimit = rayHit.map { min(reach, $0.distance * 1.15) } ?? reach
        let nearHit = tree.closest(to: p, within: nearLimit) { t in
            guard dot(tNorms[t], n) >= triMin else { return false }
            let c = tris[t]
            return dot(vNorms[Int(c.x)] + vNorms[Int(c.y)] + vNorms[Int(c.z)], n) >= 0
        }.flatMap { aligned($0, with: n, minDot: minDot) ? $0 : nil }

        switch (rayHit, nearHit) {
        case (let r?, let c?):
            // Prefer the normal raycast to avoid tangential sliding, unless it is much farther (grazing hit).
            return r.distance <= c.distance * 1.5 ? r : c
        case (let r?, nil): return r
        case (nil, let c?): return c
        case (nil, nil): return nil
        }
    }

    /// Smooth target point for `hit` when the projected mesh is finer than the hit source face.
    /// Avoids baking flat triangle facets (especially across stretched non-planar quads) into a
    /// denser multires level, while keeping coarse/same-density hits and sharp edges unchanged.
    /// Both sides compare mean edge lengths; the blend starts below 0.85 so the spread of edge
    /// lengths within one density never smooths a same-density level.
    func surfacePoint(for hit: SurfaceTree.Hit, targetEdgeLength: Float) -> V3 {
        let ti = hit.triangle
        guard triSharp.isEmpty || !triSharp[ti] else { return hit.position }
        let srcEdge = triMeanEdge[ti]
        guard srcEdge > 0, targetEdgeLength > 0 else { return hit.position }
        let ratio = targetEdgeLength / srcEdge
        guard ratio < 0.85 else { return hit.position }
        let weight = min(1.0, max(0.0, (0.85 - ratio) / 0.3))
        let pos = tree.positions, t = tree.triangles[ti]
        let smooth: V3
        if !triFace.isEmpty, triIsQuad[ti] {
            let f = Int(triFace[ti])
            let quad: SIMD4<Int32>
            let grid: SIMD16<Int32>?
            if let sculpt {
                quad = sculpt.topology.faces[f]
                grid = Self.sculptCCGrid(sculpt.topology, face: f)
            } else if let polyMesh {
                let r = polyMesh.face(f)
                quad = SIMD4(Int32(polyMesh.corners[r.lowerBound]), Int32(polyMesh.corners[r.lowerBound + 1]),
                             Int32(polyMesh.corners[r.lowerBound + 2]), Int32(polyMesh.corners[r.lowerBound + 3]))
                grid = Self.polyCCGrid(polyMesh, face: f)
            } else {
                quad = .zero; grid = nil
            }
            let (u, v) = Self.quadUV(quad, hitTriangle: t, weights: hit.weights, point: hit.position, positions: pos)
            if let grid {
                let bu = Self.bspline(Double(u)), bv = Self.bspline(Double(v))
                var out = D3.zero
                for j in 0..<4 {
                    for i in 0..<4 { out += D3(pos[Int(grid[j * 4 + i])]) * (bu[i] * bv[j]) }
                }
                smooth = V3(out)
            } else {
                // Irregular or boundary quad: evaluate Phong patch over Catmull-Clark limit corners
                // so corners meet adjacent bicubic limit patches without a step.
                smooth = Self.quadPhong(quad, u, v, positions: limitPositions, normals: vertexNormals)
            }
        } else {
            let pts = limitPositions.isEmpty ? pos : limitPositions
            smooth = Self.trianglePhong(t, hit.weights, positions: pts, normals: vertexNormals)
        }
        return hit.position + (smooth - hit.position) * weight
    }

    @inline(__always) private static func bspline(_ t: Double) -> SIMD4<Double> {
        let s = 1 - t
        return SIMD4(s * s * s, 3 * t * t * t - 6 * t * t + 4, -3 * t * t * t + 3 * t * t + 3 * t + 1, t * t * t) / 6.0
    }

    /// Quadratic-reproducing Phong patch (`alpha = 0.5`): reproduces every quadratic surface
    /// exactly and cancels O(h^2) cubic normal jumps across shared edges.
    @inline(__always) private static func trianglePhong(_ t: SIMD3<Int32>, _ w: V3, positions: [V3], normals: [V3]) -> V3 {
        let p0 = positions[Int(t.x)], p1 = positions[Int(t.y)], p2 = positions[Int(t.z)]
        let n0 = normals[Int(t.x)], n1 = normals[Int(t.y)], n2 = normals[Int(t.z)]
        let q = p0 * w.x + p1 * w.y + p2 * w.z
        let o = n0 * dot(q - p0, n0) * w.x + n1 * dot(q - p1, n1) * w.y + n2 * dot(q - p2, n2) * w.z
        return q - o * 0.5
    }

    @inline(__always) private static func quadPhong(_ c: SIMD4<Int32>, _ u: Float, _ v: Float, positions: [V3], normals: [V3]) -> V3 {
        let p0 = positions[Int(c.x)], p1 = positions[Int(c.y)], p2 = positions[Int(c.z)], p3 = positions[Int(c.w)]
        let n0 = normals[Int(c.x)], n1 = normals[Int(c.y)], n2 = normals[Int(c.z)], n3 = normals[Int(c.w)]
        let w0 = (1 - u) * (1 - v), w1 = u * (1 - v), w2 = u * v, w3 = (1 - u) * v
        let q = p0 * w0 + p1 * w1 + p2 * w2 + p3 * w3
        let o = n0 * dot(q - p0, n0) * w0 + n1 * dot(q - p1, n1) * w1
              + n2 * dot(q - p2, n2) * w2 + n3 * dot(q - p3, n3) * w3
        return q - o * 0.5
    }

    /// Bilinear `(u, v)` coordinates of `point` on quad `c`, seeded from the hit triangle's barycentrics.
    private static func quadUV(_ c: SIMD4<Int32>, hitTriangle t: SIMD3<Int32>, weights w: V3,
                               point q: V3, positions: [V3]) -> (Float, Float) {
        @inline(__always) func cornerUV(_ id: Int32) -> (Float, Float) {
            if id == c.x { return (0, 0) }
            if id == c.y { return (1, 0) }
            if id == c.z { return (1, 1) }
            return (0, 1)
        }
        let a = cornerUV(t.x), b = cornerUV(t.y), d = cornerUV(t.z)
        var u = a.0 * w.x + b.0 * w.y + d.0 * w.z
        var v = a.1 * w.x + b.1 * w.y + d.1 * w.z
        let p0 = positions[Int(c.x)], p1 = positions[Int(c.y)], p2 = positions[Int(c.z)], p3 = positions[Int(c.w)]
        for _ in 0..<4 {
            let s = p0 * ((1 - u) * (1 - v)) + p1 * (u * (1 - v)) + p2 * (u * v) + p3 * ((1 - u) * v)
            let du = (p1 - p0) * (1 - v) + (p2 - p3) * v
            let dv = (p3 - p0) * (1 - u) + (p2 - p1) * u
            let r = q - s
            let g00 = dot(du, du), g01 = dot(du, dv), g11 = dot(dv, dv), det = g00 * g11 - g01 * g01
            guard det > 1e-12 * g00 * g11, det.isFinite else { break }
            let ru = dot(r, du), rv = dot(r, dv)
            u = min(1, max(0, u + (g11 * ru - g01 * rv) / det))
            v = min(1, max(0, v + (g00 * rv - g01 * ru) / det))
        }
        return (u, v)
    }

    private static func sculptLimitPositions(_ sculpt: Sculpt, positions: [V3]) -> [V3] {
        let top = sculpt.topology, n = sculpt.vertexCount
        var out = positions
        for v in 0..<n {
            let r = top.neighbors(v)
            guard r.count >= 2 else { continue }
            let open = top.spokes[r.upperBound - 1] < 0
            let p = D3(positions[v])
            if open {
                if r.count >= 3 {
                    let a = D3(positions[Int(top.ring[r.lowerBound])]), b = D3(positions[Int(top.ring[r.upperBound - 1])])
                    out[v] = V3((a + 4 * p + b) / 6.0)
                }
                continue
            }
            var eSum = D3.zero, fSum = D3.zero
            for i in r {
                eSum += D3(positions[Int(top.ring[i])])
                let fc = top.faces[Int(top.spokes[i])]
                var mid = D3(positions[Int(fc.x)]) + D3(positions[Int(fc.y)]) + D3(positions[Int(fc.z)])
                mid = fc.w >= 0 ? (mid + D3(positions[Int(fc.w)])) * 0.25 : mid / 3.0
                fSum += mid
            }
            let k = Double(r.count)
            out[v] = V3((k * (k - 1) * p + 2 * eSum + 4 * fSum) / (k * (k + 5)))
        }
        return out
    }

    private static func polyLimitPositions(_ mesh: PolyMesh, vertexHard: [Bool]) -> [V3] {
        let n = mesh.vertexCount
        var out = mesh.positions
        for v in 0..<n where !vertexHard[v] && mesh.vertexCorners[v] >= 0 {
            let fan = mesh.outgoing(v)
            guard !fan.isEmpty else { continue }
            let p = D3(mesh.positions[v])
            if mesh.isBoundary(vertex: v) {
                if fan.count >= 2 {
                    let a = D3(mesh.positions[mesh.target(fan[0])])
                    let b = D3(mesh.positions[mesh.corners[mesh.prev(fan[fan.count - 1])]])
                    out[v] = V3((a + 4 * p + b) / 6.0)
                }
                continue
            }
            var eSum = D3.zero, fSum = D3.zero
            for h in fan {
                eSum += D3(mesh.positions[mesh.target(h)])
                let r = mesh.face(mesh.cornerFaces[h])
                var mid = D3.zero
                for ch in r { mid += D3(mesh.positions[mesh.corners[ch]]) }
                fSum += mid / Double(r.count)
            }
            let k = Double(fan.count)
            out[v] = V3((k * (k - 1) * p + 2 * eSum + 4 * fSum) / (k * (k + 5)))
        }
        return out
    }

    /// 4x4 Catmull-Clark control grid around a regular interior quad of `SculptTopology`, or nil.
    private static func sculptCCGrid(_ top: SculptTopology, face f: Int) -> SIMD16<Int32>? {
        let c = top.faces[f]
        guard c.w >= 0 else { return nil }
        for k in 0..<4 {
            let r = top.neighbors(Int(c[k]))
            if r.count != 4 || top.spokes[r.upperBound - 1] < 0 { return nil }
        }
        func across(_ a: Int32, _ b: Int32, not f0: Int) -> Int? {
            for i in top.neighbors(Int(a)) {
                let fi = Int(top.spokes[i])
                if fi >= 0 && fi != f0 {
                    let fc = top.faces[fi]
                    if fc.x == b || fc.y == b || fc.z == b || fc.w == b { return fi }
                }
            }
            return nil
        }
        func opposite(_ fi: Int, _ a: Int32, _ b: Int32) -> (Int32, Int32)? {
            let fc = top.faces[fi]
            guard fc.w >= 0 else { return nil }
            let ia = fc.x == a ? 0 : fc.y == a ? 1 : fc.z == a ? 2 : fc.w == a ? 3 : -1
            let ib = fc.x == b ? 0 : fc.y == b ? 1 : fc.z == b ? 2 : fc.w == b ? 3 : -1
            guard ia >= 0 && ib >= 0 else { return nil }
            if (ia + 1) & 3 == ib { return (fc[(ia + 3) & 3], fc[(ia + 2) & 3]) }
            if (ib + 1) & 3 == ia { return (fc[(ia + 1) & 3], fc[(ia + 2) & 3]) }
            return nil
        }
        let (v0, v1, v2, v3) = (c.x, c.y, c.z, c.w)
        guard let fBot = across(v0, v1, not: f), let (b0, b1) = opposite(fBot, v0, v1),
              let fTop = across(v3, v2, not: f), let (t0, t1) = opposite(fTop, v3, v2),
              let fLeft = across(v0, v3, not: f), let (l0, l1) = opposite(fLeft, v0, v3),
              let fRight = across(v1, v2, not: f), let (r0, r1) = opposite(fRight, v1, v2),
              let fBL = across(v0, b0, not: fBot), let (_, bl) = opposite(fBL, v0, b0),
              let fBR = across(v1, b1, not: fBot), let (_, br) = opposite(fBR, v1, b1),
              let fTL = across(v3, t0, not: fTop), let (_, tl) = opposite(fTL, v3, t0),
              let fTR = across(v2, t1, not: fTop), let (_, tr) = opposite(fTR, v2, t1)
        else { return nil }
        return SIMD16(bl, b0, b1, br, l0, v0, v1, r0, l1, v3, v2, r1, tl, t0, t1, tr)
    }

    /// 4x4 Catmull-Clark control grid around a regular interior quad of `PolyMesh`, or nil.
    private static func polyCCGrid(_ mesh: PolyMesh, face f: Int) -> SIMD16<Int32>? {
        let r = mesh.face(f)
        guard r.count == 4 else { return nil }
        let h0 = r.lowerBound, h1 = h0 + 1, h2 = h0 + 2, h3 = h0 + 3
        let v0 = mesh.corners[h0], v1 = mesh.corners[h1], v2 = mesh.corners[h2], v3 = mesh.corners[h3]
        for v in [v0, v1, v2, v3] where mesh.isBoundary(vertex: v) || mesh.outgoing(v).count != 4 { return nil }
        func quadTwin(_ h: Int) -> Int? {
            let t = mesh.twins[h]
            guard t >= 0, mesh.face(mesh.cornerFaces[t]).count == 4 else { return nil }
            return t
        }
        guard let t0 = quadTwin(h0), let t1 = quadTwin(h1), let t2 = quadTwin(h2), let t3 = quadTwin(h3),
              let tBL = quadTwin(mesh.next(t0)), let tBR = quadTwin(mesh.next(t1)),
              let tTR = quadTwin(mesh.next(t2)), let tTL = quadTwin(mesh.next(t3))
        else { return nil }
        let b0 = mesh.corners[mesh.next(mesh.next(t0))], b1 = mesh.corners[mesh.prev(t0)]
        let r0 = mesh.corners[mesh.next(mesh.next(t1))], r1 = mesh.corners[mesh.prev(t1)]
        let top1 = mesh.corners[mesh.next(mesh.next(t2))], top0 = mesh.corners[mesh.prev(t2)]
        let l1 = mesh.corners[mesh.next(mesh.next(t3))], l0 = mesh.corners[mesh.prev(t3)]
        let bl = mesh.corners[mesh.prev(tBL)], br = mesh.corners[mesh.prev(tBR)]
        let tr = mesh.corners[mesh.prev(tTR)], tl = mesh.corners[mesh.prev(tTL)]
        return SIMD16(Int32(bl), Int32(b0), Int32(b1), Int32(br), Int32(l0), Int32(v0), Int32(v1), Int32(r0),
                      Int32(l1), Int32(v3), Int32(v2), Int32(r1), Int32(tl), Int32(top0), Int32(top1), Int32(tr))
    }
}

extension MultiresSculpt {
    /// Create a multiresolution sculpt from a cage subdivided `levels` times and reprojected from `source`.
    public init(cage: PolyMesh, levels: Int, reprojecting source: Sculpt,
                options: MultiresReprojectOptions = .init()) throws {
        try self.init(cage: cage, levels: levels)
        _ = try reproject(from: source, options: options)
    }

    /// Fill every subdivision level progressively (coarse to fine) from a dense `Sculpt`.
    /// Uses normal-gated bidirectional raycasts, normal-gated nearest-point fallback, and
    /// fold/spike clamping so thin parts (ears, fingers) do not cross or invert.
    @discardableResult
    public mutating func reproject(from source: Sculpt,
                                   options: MultiresReprojectOptions = .init()) throws -> MultiresReprojectReport {
        try options.validate()
        return try reproject(target: MultiresReprojectTarget(sculpt: source), options: options)
    }

    /// Fill every subdivision level progressively (coarse to fine) from a dense `PolyMesh`.
    @discardableResult
    public mutating func reproject(from source: PolyMesh,
                                   options: MultiresReprojectOptions = .init()) throws -> MultiresReprojectReport {
        try options.validate()
        guard source.faceCount > 0 else { throw ModelingError("The reprojection source has no faces") }
        return try reproject(target: MultiresReprojectTarget(polyMesh: source), options: options)
    }

    /// Fill every subdivision level progressively (coarse to fine) from a dense render `Mesh`.
    @discardableResult
    public mutating func reproject(from source: Mesh,
                                   options: MultiresReprojectOptions = .init()) throws -> MultiresReprojectReport {
        try options.validate()
        guard !source.indices.isEmpty else { throw ModelingError("The reprojection source has no faces") }
        return try reproject(target: MultiresReprojectTarget(mesh: source), options: options)
    }

    mutating func reproject(target: MultiresReprojectTarget,
                            options: MultiresReprojectOptions,
                            recovery: MultiresRecoveryOptions? = nil,
                            inspectMatches: ((SculptArray<UInt8>) -> Void)? = nil) throws -> MultiresReprojectReport {
        let clock = ContinuousClock(), started = clock.now
        guard target.diagonal > 0, !target.tree.triangles.isEmpty else {
            throw ModelingError("The reprojection source has no visible extent")
        }
        let startLevel = options.includeBase ? 0 : 1
        let endLevel = maxLevel
        guard startLevel <= endLevel else {
            throw ModelingError("Subdivide at least one level before reprojecting (or pass includeBase: true)")
        }

        let globalReach = options.maxDistance ?? max(1e-6, target.diagonal * 0.08)
        let minDot = cosf(min(Float.pi, options.normalAngle))
        let blend = options.project

        var workingCage = cage
        var workingDisplacements = displacements
        let nextCache = cache.keeping(below: startLevel)
        var prevPos: SculptPages<V4>
        if startLevel == 0 {
            prevPos = level0Positions()
        } else {
            prevPos = try evaluatePositions(at: startLevel - 1)
            nextCache.setDisplaced(startLevel - 1, prevPos)
        }

        var lastProjected = 0, lastMissed = 0, lastClamped = 0

        for k in startLevel...endLevel {
            let top = try hierarchy.topology(at: k)
            let n = top.vertexCount, m = top.faceCount
            let smooth: SculptPages<V4>
            if k == 0 {
                smooth = prevPos
            } else {
                let lvl = try hierarchy.level(k)
                let s = SculptPages<V4>(count: n, repeating: .zero)
                if k == 1 {
                    multiresSubdivideCage(workingCage, cageToSculpt: hierarchy.cageToSculpt, masks: nil, into: s, level1: lvl)
                } else {
                    multiresSubdivideLevel(prevPos, prevTopology: try hierarchy.topology(at: k - 1), into: s, level: lvl)
                }
                smooth = s
            }

            // Compute smooth unit normals and mean edge length per vertex.
            let normals = SculptArray<V3>(count: n, .zero)
            let edgeLens = SculptArray<Float>(count: n, 0)
            sculptParallel((n + 1023) / 1024, grain: 8) { block in
                for v in (block * 1024)..<min(n, (block + 1) * 1024) {
                    let frame = multiresTangentFrame(at: v, in: smooth, topology: top)
                    normals.base[v] = V3(frame.normal)
                    let p = smooth[v].xyz, r = top.neighbors(v)
                    var sum: Float = 0
                    for i in r { sum += length(smooth[Int(top.ring[i])].xyz - p) }
                    edgeLens.base[v] = r.isEmpty ? 0 : sum / Float(r.count)
                }
            }

            let pinned = try recovery.map { try recoveryPins(at: k, options: $0) }
            // Project each vertex independently in parallel.
            let deltas = SculptArray<V3>(count: n, .zero)
            let matched = SculptArray<UInt8>(count: n, 0)
            let isCoarse = k <= 1 || recovery?.maxDistance != nil
            sculptParallel((n + 511) / 512, grain: 4) { block in
                for v in (block * 512)..<min(n, (block + 1) * 512) {
                    let nv = normals[v]
                    guard dot(nv, nv) > 0.5 else { continue }
                    let p = smooth[v].xyz
                    let e = edgeLens[v]
                    let reach = isCoarse ? globalReach : min(globalReach, max(e * 4.0, globalReach * 0.15))
                    guard let hit = target.match(point: p, normal: nv, reach: reach, minDot: minDot) else { continue }
                    // The checkpoint is the artist's actual displaced surface. Sampling
                    // its limit patch again would round off isolated high-frequency edits.
                    let goal = recovery == nil ? target.surfacePoint(for: hit, targetEdgeLength: e) : hit.position
                    if pinned?[v] != 1 { deltas.base[v] = (goal - p) * blend }
                    matched.base[v] = 1
                }
            }

            // Fill missed vertices from their matched 1-ring neighbors, up to 3 passes.
            // New cuts and unmatched shells must not inherit a neighboring surface's detail.
            for pass in 0..<(recovery == nil ? 3 : 0) {
                let snap = SculptArray<V3>(count: n, .zero)
                snap.base.update(from: deltas.base, count: n)
                let snapHit = SculptArray<UInt8>(count: n, 0)
                snapHit.base.update(from: matched.base, count: n)
                let allowFilled = pass > 0
                var anyMissed = false
                for v in 0..<n where snapHit[v] == 0 { anyMissed = true; break }
                if !anyMissed { break }
                sculptParallel((n + 1023) / 1024, grain: 8) { block in
                    for v in (block * 1024)..<min(n, (block + 1) * 1024) {
                        guard snapHit[v] == 0 else { continue }
                        var sum = D3.zero, count = 0.0
                        for i in top.neighbors(v) {
                            let u = Int(top.ring[i])
                            if allowFilled ? (snapHit[u] != 0) : (snapHit[u] == 1) {
                                sum += D3(snap[u])
                                count += 1
                            }
                        }
                        if count > 0 {
                            deltas.base[v] = V3(sum / count)
                            matched.base[v] = 2
                        }
                    }
                }
            }
            // Optional Laplacian smoothing passes on projected displacements across all vertices.
            for _ in 0..<options.smooth {
                let snap = SculptArray<V3>(count: n, .zero)
                snap.base.update(from: deltas.base, count: n)
                sculptParallel((n + 1023) / 1024, grain: 8) { block in
                    for v in (block * 1024)..<min(n, (block + 1) * 1024) {
                        let ring = top.neighbors(v)
                        guard !ring.isEmpty else { continue }
                        var sum = D3.zero
                        for i in ring { sum += D3(snap[Int(top.ring[i])]) }
                        deltas.base[v] = V3((D3(snap[v]) + sum / Double(ring.count)) * 0.5)
                    }
                }
            }

            // Reject isolated spikes (more than 3x neighbor median and 2.5x local edge length).
            let spikeSnap = SculptArray<V3>(count: n, .zero)
            spikeSnap.base.update(from: deltas.base, count: n)
            let clampedFlag = SculptArray<UInt8>(count: n, 0)
            sculptParallel((n + 1023) / 1024, grain: 8) { block in
                var ringLens: [Float] = []
                ringLens.reserveCapacity(12)
                for v in (block * 1024)..<min(n, (block + 1) * 1024) {
                    let len = length(spikeSnap[v]), e = edgeLens[v]
                    guard e > 0, len > 2.5 * e else { continue }
                    ringLens.removeAll(keepingCapacity: true)
                    for i in top.neighbors(v) { ringLens.append(length(spikeSnap[Int(top.ring[i])])) }
                    guard !ringLens.isEmpty else { continue }
                    ringLens.sort()
                    let med = ringLens[ringLens.count / 2]
                    let cap = max(3.0 * med, 2.5 * e)
                    if len > cap {
                        deltas.base[v] = spikeSnap[v] * (cap / len)
                        clampedFlag.base[v] = 1
                    }
                }
            }

            // Prevent face inversion / folding by halving deltas on corners of any flipped face.
            let flippedFace = SculptArray<UInt8>(count: m, 0)
            var flipped = [Bool](repeating: false, count: n)
            for iter in 0..<6 {
                flippedFace.base.initialize(repeating: 0, count: m)
                sculptParallel((m + 1023) / 1024, grain: 8) { block in
                    for f in (block * 1024)..<min(m, (block + 1) * 1024) {
                        let c = top.faces[f]
                        let a = Int(c.x), b = Int(c.y), d = Int(c.z), e = Int(c.w)
                        @inline(__always) func triFlipped(_ i: Int, _ j: Int, _ l: Int) -> Bool {
                            let p0 = D3(smooth[i].xyz), p1 = D3(smooth[j].xyz), p2 = D3(smooth[l].xyz)
                            let on = multiresCross(p1 - p0, p2 - p0)
                            let oSq = multiresDot(on, on)
                            guard oSq > 1e-28 else { return false }
                            let q0 = p0 + D3(deltas[i]), q1 = p1 + D3(deltas[j]), q2 = p2 + D3(deltas[l])
                            let nn = multiresCross(q1 - q0, q2 - q0)
                            let nSq = multiresDot(nn, nn)
                            guard nSq > 0 else { return true }
                            return multiresDot(on, nn) < 0.05 * (oSq * nSq).squareRoot()
                        }
                        if triFlipped(a, b, d) || (e >= 0 && triFlipped(a, d, e)) {
                            flippedFace.base[f] = 1
                        }
                    }
                }
                var any = false
                for f in 0..<m where flippedFace[f] != 0 {
                    let c = top.faces[f]
                    flipped[Int(c.x)] = true; flipped[Int(c.y)] = true; flipped[Int(c.z)] = true
                    if c.w >= 0 { flipped[Int(c.w)] = true }
                    any = true
                }
                if !any { break }
                let factor: Float = iter == 5 ? 0 : 0.5
                for v in 0..<n where flipped[v] {
                    deltas.base[v] *= factor
                    clampedFlag.base[v] = 1
                    flipped[v] = false
                }
            }

            // Build displaced positions for level k and record tangent-space displacement.
            let projected = multiresProjectedPositions(smooth, deltas: deltas)
            if k == 0 {
                var pos = workingCage.positions
                let map = hierarchy.sculptToCage
                for v in 0..<n { pos[Int(map[v])] = projected[v].xyz }
                workingCage = try workingCage.moving(pos)
                nextCache.setDisplaced(0, projected)
            } else {
                workingDisplacements[k - 1] = multiresExtractDisplacements(from: smooth, to: projected, topology: top)
                nextCache.setSmooth(k, smooth)
                nextCache.setDisplaced(k, projected)
            }
            prevPos = projected

            if k == endLevel {
                inspectMatches?(matched)
                var hitCount = 0, missCount = 0, clampCount = 0
                for v in 0..<n {
                    if matched[v] == 1 { hitCount += 1 } else { missCount += 1 }
                    if clampedFlag[v] != 0 { clampCount += 1 }
                }
                (lastProjected, lastMissed, lastClamped) = (hitCount, missCount, clampCount)
            }
        }

        // Measure surface error on the finest projected level.
        let nEnd = hierarchy.counts[endLevel].vertices
        let finalPos = prevPos
        let errs = SculptArray<Float>(count: nEnd, 0)
        sculptParallel((nEnd + 1023) / 1024, grain: 8) { block in
            for v in (block * 1024)..<min(nEnd, (block + 1) * 1024) {
                errs.base[v] = target.tree.closest(to: finalPos[v].xyz)?.distance ?? 0
            }
        }
        var sumErr = 0.0, maxErr: Float = 0
        for v in 0..<nEnd {
            let e = errs[v]
            sumErr += Double(e)
            if e > maxErr { maxErr = e }
        }

        cage = workingCage
        displacements = workingDisplacements
        cache = nextCache
        digests = MultiresDigests()
        let elapsed = clock.now - started
        let secs = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
        return MultiresReprojectReport(projected: lastProjected, missed: lastMissed, clamped: lastClamped,
                                       meanError: nEnd > 0 ? Float(sumErr / Double(nEnd)) : 0,
                                       maxError: maxErr, seconds: secs)
    }
}
