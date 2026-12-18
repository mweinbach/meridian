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
struct MultiresReprojectTarget: Sendable {
    let tree: SurfaceTree
    let vertexNormals: [V3]
    let triangleNormals: [V3]
    let diagonal: Float

    init(sculpt: Sculpt) {
        let n = sculpt.vertexCount, m = sculpt.faceCount, top = sculpt.topology
        let positions = sculpt.positions
        var triangles: [SIMD3<Int32>] = []
        triangles.reserveCapacity(sculpt.triangleCount)
        for f in 0..<m {
            let c = top.faces[f]
            triangles.append(SIMD3(c.x, c.y, c.z))
            if c.w >= 0 { triangles.append(SIMD3(c.x, c.z, c.w)) }
        }
        let tree = SurfaceTree(positions: positions, triangles: triangles)
        let vNorms = (0..<n).map { sculpt.normal($0) }
        self.init(tree: tree, vertexNormals: vNorms)
    }

    init(polyMesh: PolyMesh) {
        let tree = SurfaceTree(polyMesh)
        let vNorms = (0..<polyMesh.vertexCount).map { polyMesh.vertexNormal($0) }
        self.init(tree: tree, vertexNormals: vNorms)
    }

    init(mesh: Mesh) {
        let welded = mesh.welded(), index = mesh.indices
        var triangles: [SIMD3<Int32>] = []
        triangles.reserveCapacity(index.count / 3)
        var sums = [V3](repeating: .zero, count: welded.positions.count)
        for t in stride(from: 0, to: index.count, by: 3) {
            let a = welded.vertices[Int(index[t])], b = welded.vertices[Int(index[t + 1])], c = welded.vertices[Int(index[t + 2])]
            guard a != b, b != c, c != a else { continue }
            triangles.append(SIMD3(a, b, c))
            let n = cross(welded.positions[Int(b)] - welded.positions[Int(a)],
                          welded.positions[Int(c)] - welded.positions[Int(a)])
            sums[Int(a)] += n
            sums[Int(b)] += n
            sums[Int(c)] += n
        }
        let tree = SurfaceTree(positions: welded.positions, triangles: triangles)
        self.init(tree: tree, vertexNormals: sums.map(normalized))
    }

    private init(tree: SurfaceTree, vertexNormals: [V3]) {
        self.tree = tree
        self.vertexNormals = vertexNormals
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

    private mutating func reproject(target: MultiresReprojectTarget,
                                    options: MultiresReprojectOptions) throws -> MultiresReprojectReport {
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

            // Project each vertex independently in parallel.
            let deltas = SculptArray<V3>(count: n, .zero)
            let matched = SculptArray<UInt8>(count: n, 0)
            let isCoarse = k <= 1
            sculptParallel((n + 511) / 512, grain: 4) { block in
                for v in (block * 512)..<min(n, (block + 1) * 512) {
                    let nv = normals[v]
                    guard dot(nv, nv) > 0.5 else { continue }
                    let p = smooth[v].xyz
                    let e = edgeLens[v]
                    let reach = isCoarse ? globalReach : min(globalReach, max(e * 4.0, globalReach * 0.15))
                    guard let hit = target.match(point: p, normal: nv, reach: reach, minDot: minDot) else { continue }
                    deltas.base[v] = (hit.position - p) * blend
                    matched.base[v] = 1
                }
            }

            // Fill missed vertices from their matched 1-ring neighbors, up to 3 passes.
            for pass in 0..<3 {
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
            let projected = SculptPages<V4>(count: n, padding: .zero) { v in
                V4(smooth[v].xyz + deltas[v], 0)
            }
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
