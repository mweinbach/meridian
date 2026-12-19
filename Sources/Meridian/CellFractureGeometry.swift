import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Internal Voronoi cell fracture engine. Operates in isotropically normalized double precision
/// so identical meshes scaled uniformly produce identical fragment topology.
enum CellFractureEngine {
    private static let clipEps = 1e-10
    private static let boxPad = 0.05

    // MARK: - Entry Point

    static func fracture(_ source: PolyMesh, options: CellFractureOptions) throws -> CellFractureResult {
        try options.validate()
        guard source.faceCount > 0 && source.vertexCount >= 4 else {
            throw ModelingError("Cell fracture source mesh is empty")
        }
        guard source.isClosed else {
            throw ModelingError("Cell fracture source mesh must be closed and manifold (no open boundary edges)")
        }

        // Compute double-precision bounding box.
        var low = D3(source.positions[0])
        var high = low
        for p in source.positions.dropFirst() {
            let dp = D3(p)
            low = pointwiseMin(low, dp)
            high = pointwiseMax(high, dp)
        }
        let center = (low + high) * 0.5
        let span = high - low
        let maxExtent = max(span.x, max(span.y, span.z))
        guard maxExtent.isFinite && maxExtent > 0 else {
            throw ModelingError("Cell fracture source mesh has zero extent")
        }
        let invExtent = 1.0 / maxExtent

        // Normalized vertex positions in double precision (longest axis spans [-0.5, 0.5]).
        var normPositions: [D3] = []
        normPositions.reserveCapacity(source.vertexCount)
        var normFloatPositions: [V3] = []
        normFloatPositions.reserveCapacity(source.vertexCount)
        for p in source.positions {
            let dp = (D3(p) - center) * invExtent
            normPositions.append(dp)
            normFloatPositions.append(V3(dp))
        }
        let normLow = (low - center) * invExtent
        let normHigh = (high - center) * invExtent

        // Build triangle list and BVH for volume, centroid, and point-in-mesh queries.
        var bvhTris: [BVHTriangle] = []
        bvhTris.reserveCapacity(source.triangleCount)
        var massProps = MassProperties()
        for f in 0..<source.faceCount {
            let n = source.unitFaceNormal(f)
            var triCorners: [Int] = []
            triCorners.reserveCapacity(source.face(f).count * 3)
            source.triangulate(f, normal: n, scaleInvariant: true) { h in
                triCorners.append(source.corners[h])
            }
            var t = 0
            while t + 2 < triCorners.count {
                let a = normPositions[triCorners[t]]
                let b = normPositions[triCorners[t + 1]]
                let c = normPositions[triCorners[t + 2]]
                massProps.add(a, b, c)
                bvhTris.append(BVHTriangle(a: a, b: b, c: c))
                t += 3
            }
        }
        let normVolume = massProps.volume
        guard normVolume.isFinite && normVolume > 1e-12 else {
            throw ModelingError("Cell fracture source mesh has zero or inverted volume")
        }
        let normCentroid = massProps.center
        let sourceVolume = normVolume * maxExtent * maxExtent * maxExtent
        let bvh = TriangleBVH(triangles: bvhTris)

        let interiorPartIndex = (source.parts.max() ?? -1) + 1
        guard interiorPartIndex <= 65535 else {
            throw ModelingError("Cell fracture source mesh already uses the maximum part index 65535")
        }
        let interiorPartName = options.resolvedInteriorPart
        let marginNorm = options.resolvedMargin
        let uvScale = Double(options.resolvedUVScale)
        let minVolNorm = normVolume * options.resolvedMinimumVolumeRatio

        // Generate or normalize Voronoi sites.
        var sites = try generateSites(
            options: options,
            center: center,
            invExtent: invExtent,
            normLow: normLow,
            normHigh: normHigh,
            normCentroid: normCentroid,
            bvh: bvh,
            triangles: bvhTris
        )
        guard sites.count >= 2 else {
            throw ModelingError("Cell fracture could not place at least 2 distinct Voronoi sites")
        }

        // Optional Lloyd centroid relaxation.
        let relaxIters = options.resolvedRelaxIterations
        if relaxIters > 0 {
            sites = relaxSites(
                sites,
                iterations: relaxIters,
                normLow: normLow,
                normHigh: normHigh,
                bvh: bvh
            )
        }

        // Check whether the source mesh is strictly convex (fast exact Double path).
        let isConvex = checkConvex(source, normPositions: normPositions)
        let normSourcePoly: PolyMesh
        let normSourceMesh: Mesh
        let sourceFaceOfTri: [Int]
        let sourceTriEdgeFlags: [EdgeFlags]
        do {
            normSourcePoly = try source.moving(normFloatPositions)
            normSourceMesh = try normSourcePoly.trianglesIgnoringParts(scaleInvariant: true)
            sourceFaceOfTri = normSourcePoly.triangleFaces()
            sourceTriEdgeFlags = normSourcePoly.triangleEdgeFlags(scaleInvariant: true)
        }

        let convexTemplate: ConvexPoly? = isConvex ? ConvexPoly.from(source, normPositions: normPositions) : nil
        let boxLow = normLow - D3(repeating: boxPad)
        let boxHigh = normHigh + D3(repeating: boxPad)

        // Precompute site coordinates in immutable array for parallel execution.
        let finalSites = sites
        let context = FractureContext(
            sites: finalSites,
            boxLow: boxLow,
            boxHigh: boxHigh,
            normLow: normLow,
            normHigh: normHigh,
            center: center,
            maxExtent: maxExtent,
            marginNorm: marginNorm,
            minVolNorm: minVolNorm,
            interiorPartIndex: interiorPartIndex,
            interiorPartName: interiorPartName,
            uvScale: uvScale,
            convexTemplate: convexTemplate,
            normSourcePoly: normSourcePoly,
            normSourceMesh: normSourceMesh,
            sourceFaceOfTri: sourceFaceOfTri,
            sourceTriEdgeFlags: sourceTriEdgeFlags
        )

        let slotCount = finalSites.count
        let results = UnsafeMutablePointer<CellOutcome>.allocate(capacity: slotCount)
        results.initialize(repeating: CellOutcome(), count: slotCount)
        defer {
            results.deinitialize(count: slotCount)
            results.deallocate()
        }
        nonisolated(unsafe) let outputPtr = results

        #if canImport(Dispatch)
        if slotCount >= 4 {
            DispatchQueue.concurrentPerform(iterations: slotCount) { i in
                outputPtr[i] = context.buildSite(i)
            }
        } else {
            for i in 0..<slotCount {
                outputPtr[i] = context.buildSite(i)
            }
        }
        #else
        for i in 0..<slotCount {
            outputPtr[i] = context.buildSite(i)
        }
        #endif

        // Collect in deterministic site order and propagate the first error if any.
        var rawShards: [BuiltShard] = []
        var droppedSlivers = 0
        for i in 0..<slotCount {
            let outcome = results[i]
            if let error = outcome.error { throw error }
            rawShards.append(contentsOf: outcome.shards)
            droppedSlivers += outcome.droppedSlivers
        }

        guard !rawShards.isEmpty else {
            throw ModelingError("Cell fracture produced no valid shards (try a smaller margin or minimumVolumeRatio)")
        }

        // Deterministic sort of shards by site index, then center of mass, volume, vertex count.
        rawShards.sort { a, b in
            if a.siteIndex != b.siteIndex { return a.siteIndex < b.siteIndex }
            if a.originOffset.x != b.originOffset.x { return a.originOffset.x < b.originOffset.x }
            if a.originOffset.y != b.originOffset.y { return a.originOffset.y < b.originOffset.y }
            if a.originOffset.z != b.originOffset.z { return a.originOffset.z < b.originOffset.z }
            if a.volume != b.volume { return a.volume > b.volume }
            return a.mesh.vertexCount > b.mesh.vertexCount
        }

        var shards: [CellFractureShard] = []
        shards.reserveCapacity(rawShards.count)
        var fragmentVolume = 0.0
        for (idx, built) in rawShards.enumerated() {
            fragmentVolume += built.volume
            shards.append(CellFractureShard(
                index: idx,
                siteIndex: built.siteIndex,
                mesh: built.mesh,
                interiorPartIndex: interiorPartIndex,
                interiorPart: interiorPartName,
                originOffset: built.originOffset,
                volume: built.volume,
                low: built.low,
                high: built.high,
                interiorFaceCount: built.interiorFaceCount,
                hullVertices: built.hullVertices,
                hullFaceCount: built.hullFaceCount
            ))
        }

        let bonds = computeBonds(
            rawShards: rawShards,
            sites: finalSites,
            center: center,
            maxExtent: maxExtent
        )

        return CellFractureResult(
            shards: shards,
            bonds: bonds,
            sourceVolume: sourceVolume,
            fragmentVolume: fragmentVolume,
            droppedSlivers: droppedSlivers
        )
    }

    // MARK: - Canonical Plane Basis & Planar UV

    static func planeBasis(_ normal: D3) -> (u: D3, v: D3) {
        let len = normal.norm
        let n = len > 0 ? normal / len : D3(0, 1, 0)
        let helper = abs(n.y) < 0.99 ? D3(0, 1, 0) : D3(1, 0, 0)
        let uRaw = helper.crossed(with: n)
        let uLen = uRaw.norm
        let u = uLen > 0 ? uRaw / uLen : D3(1, 0, 0)
        let vRaw = n.crossed(with: u)
        let vLen = vRaw.norm
        let v = vLen > 0 ? vRaw / vLen : D3(0, 0, 1)
        return (u, v)
    }

    static func planarUV(_ pointLocal: D3, u: D3, v: D3, uvScale: Double) -> V2 {
        let pu = pointLocal.projected(on: u) * uvScale
        let pv = pointLocal.projected(on: v) * uvScale
        let clampedU = min(1e5, max(-1e5, pu.isFinite ? pu : 0))
        let clampedV = min(1e5, max(-1e5, pv.isFinite ? pv : 0))
        return V2(Float(clampedU), Float(clampedV))
    }

    // MARK: - Deterministic RNG (SplitMix64)

    private struct SplitMix64 {
        private var state: UInt64

        init(seed: UInt32) {
            var s = UInt64(seed) &+ 0x9E37_79B9_7F4A_7C15
            s = (s ^ (s >> 30)) &* 0xBF58_476D_1CE4_E5B9
            s = (s ^ (s >> 27)) &* 0x94D0_49BB_1331_11EB
            self.state = s ^ (s >> 31)
        }

        mutating func nextUInt64() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        /// Uniform in [0, 1).
        mutating func nextDouble() -> Double {
            Double(nextUInt64() >> 11) * (1.0 / 9_007_199_254_740_992.0)
        }

        /// Uniform in [low, high).
        mutating func nextDouble(in low: Double, _ high: Double) -> Double {
            low + (high - low) * nextDouble()
        }

        mutating func nextUnitDirection() -> D3 {
            let z = nextDouble() * 2.0 - 1.0
            let phi = nextDouble() * (2.0 * Double.pi)
            let r = max(0.0, 1.0 - z * z).squareRoot()
            return D3(r * cos(phi), z, r * sin(phi))
        }
    }

    // MARK: - Site Generation & Lloyd Relaxation

    private static func isDistinct(_ p: D3, from existing: [D3], minDistSq: Double = 1e-8) -> Bool {
        for q in existing {
            let d = p - q
            if d.projected(on: d) <= minDistSq { return false }
        }
        return true
    }

    private static func generateSites(
        options: CellFractureOptions,
        center: D3,
        invExtent: Double,
        normLow: D3,
        normHigh: D3,
        normCentroid: D3,
        bvh: TriangleBVH,
        triangles: [BVHTriangle]
    ) throws -> [D3] {
        if let explicit = options.sites {
            var sites: [D3] = []
            sites.reserveCapacity(explicit.count)
            for (i, raw) in explicit.enumerated() {
                let p = (raw - center) * invExtent
                guard isDistinct(p, from: sites, minDistSq: 1e-12) else {
                    throw ModelingError("Cell fracture site[\(i)] duplicates another site")
                }
                sites.append(p)
            }
            return sites
        }

        let target = options.count
        var rng = SplitMix64(seed: options.seed)
        var sites: [D3] = []
        sites.reserveCapacity(target)

        func tryAddInside(_ p: D3, minDistSq: Double = 1e-8) -> Bool {
            guard isDistinct(p, from: sites, minDistSq: minDistSq) else { return false }
            guard bvh.contains(p) else { return false }
            sites.append(p)
            return true
        }

        func fillUniform(upTo count: Int) {
            let maxAttempts = max(count * 500, 12_000)
            var attempts = 0
            while sites.count < count && attempts < maxAttempts {
                attempts += 1
                let x = rng.nextDouble(in: normLow.x, normHigh.x)
                let y = rng.nextDouble(in: normLow.y, normHigh.y)
                let z = rng.nextDouble(in: normLow.z, normHigh.z)
                _ = tryAddInside(D3(x, y, z))
            }
            // Fallback for very thin shells: step slightly inward from sampled triangles.
            if sites.count < count && !triangles.isEmpty {
                let triAttempts = max(count * 200, 4_000)
                for _ in 0..<triAttempts where sites.count < count {
                    let idx = Int(rng.nextUInt64() % UInt64(triangles.count))
                    let tri = triangles[idx]
                    let u = rng.nextDouble()
                    let v = rng.nextDouble()
                    let su = u.squareRoot()
                    let w0 = 1.0 - su
                    let w1 = su * (1.0 - v)
                    let w2 = su * v
                    let onTri = tri.a * w0 + tri.b * w1 + tri.c * w2
                    let e1 = tri.b - tri.a
                    let e2 = tri.c - tri.a
                    let crossN = e1.crossed(with: e2)
                    let nLen = crossN.norm
                    guard nLen > 1e-12 else { continue }
                    let n = crossN / nLen
                    for offset in [1e-3, 5e-3, 2e-2, 1e-4] {
                        if tryAddInside(onTri - n * offset, minDistSq: 1e-10) { break }
                    }
                }
            }
            // Final fallback: interior of bounding box so fracture never stalls.
            var fallbackAttempts = 0
            while sites.count < count && fallbackAttempts < count * 50 {
                fallbackAttempts += 1
                let x = rng.nextDouble(in: normLow.x, normHigh.x)
                let y = rng.nextDouble(in: normLow.y, normHigh.y)
                let z = rng.nextDouble(in: normLow.z, normHigh.z)
                let p = D3(x, y, z)
                if isDistinct(p, from: sites, minDistSq: 1e-10) { sites.append(p) }
            }
        }

        switch options.distribution {
        case .uniform:
            fillUniform(upTo: target)

        case .clustered:
            let origin = options.impact.map { ($0 - center) * invExtent } ?? normCentroid
            let radius = options.clusterRadius.map { $0 * invExtent } ?? 0.25
            let ratio = options.resolvedClusterRatio
            let clusteredCount = min(target, max(0, Int((Double(target) * ratio).rounded())))
            var currentRadius = max(1e-3, radius)
            let maxAttempts = max(clusteredCount * 400, 6_000)
            var attempts = 0
            while sites.count < clusteredCount && attempts < maxAttempts {
                attempts += 1
                if attempts.isMultiple(of: 1_500) { currentRadius = min(1.0, currentRadius * 1.35) }
                let dir = rng.nextUnitDirection()
                let dist = currentRadius * pow(rng.nextDouble(), 2.0 / 3.0)
                let p = origin + dir * dist
                _ = tryAddInside(p, minDistSq: 1e-9)
            }
            fillUniform(upTo: target)

        case .radial:
            let span = normHigh - normLow
            let axis: D3
            if let custom = options.axis {
                let len = custom.norm
                axis = custom / len
            } else if span.x <= span.y && span.x <= span.z {
                axis = D3(1, 0, 0)
            } else if span.y <= span.z {
                axis = D3(0, 1, 0)
            } else {
                axis = D3(0, 0, 1)
            }
            let (t1, t2) = planeBasis(axis)
            let origin = options.impact.map { ($0 - center) * invExtent } ?? normCentroid

            // Measure radial reach and axial thickness of the normalized AABB relative to origin.
            let corners: [D3] = [
                D3(normLow.x, normLow.y, normLow.z), D3(normHigh.x, normLow.y, normLow.z),
                D3(normLow.x, normHigh.y, normLow.z), D3(normHigh.x, normHigh.y, normLow.z),
                D3(normLow.x, normLow.y, normHigh.z), D3(normHigh.x, normLow.y, normHigh.z),
                D3(normLow.x, normHigh.y, normHigh.z), D3(normHigh.x, normHigh.y, normHigh.z)
            ]
            var maxRadial = 0.0
            var minAxial = Double.infinity
            var maxAxial = -Double.infinity
            for c in corners {
                let d = c - origin
                let ax = d.projected(on: axis)
                minAxial = min(minAxial, ax)
                maxAxial = max(maxAxial, ax)
                let r1 = d.projected(on: t1)
                let r2 = d.projected(on: t2)
                maxRadial = max(maxRadial, hypot(r1, r2))
            }
            maxRadial = max(1e-3, maxRadial)
            let axialHalf = max(0.0, (maxAxial - minAxial) * 0.25)

            // Place optional center seed near impact.
            if bvh.contains(origin) {
                sites.append(origin)
            }
            let remaining = target - sites.count
            if remaining > 0 {
                let ringCount = max(1, min(remaining, Int((Double(remaining) / 3.0).squareRoot().rounded())))
                var perRing = [Int](repeating: 0, count: ringCount)
                var weightSum = 0.0
                for r in 0..<ringCount { weightSum += Double(r + 1) }
                var assigned = 0
                for r in 0..<ringCount {
                    let share = max(1, Int((Double(remaining) * Double(r + 1) / weightSum).rounded()))
                    perRing[r] = share
                    assigned += share
                }
                while assigned > remaining {
                    for r in stride(from: ringCount - 1, through: 0, by: -1) where assigned > remaining && perRing[r] > 1 {
                        perRing[r] -= 1
                        assigned -= 1
                    }
                    if assigned > remaining {
                        perRing[ringCount - 1] -= 1
                        assigned -= 1
                    }
                }
                while assigned < remaining {
                    perRing[ringCount - 1] += 1
                    assigned += 1
                }

                let baseAngleOffset = rng.nextDouble() * (2.0 * Double.pi)
                for r in 0..<ringCount {
                    let spokes = perRing[r]
                    guard spokes > 0 else { continue }
                    let baseR = maxRadial * (Double(r) + 0.65) / (Double(ringCount) + 0.35)
                    let ringStep = maxRadial / Double(ringCount)
                    let angleStep = (2.0 * Double.pi) / Double(spokes)
                    let ringPhase = baseAngleOffset + Double(r) * (0.5 * angleStep)
                    for s in 0..<spokes where sites.count < target {
                        let jitterA = (rng.nextDouble() - 0.5) * 0.28 * angleStep
                        let jitterR = (rng.nextDouble() - 0.5) * 0.28 * ringStep
                        let angle = ringPhase + Double(s) * angleStep + jitterA
                        let radius = max(1e-3, min(maxRadial * 0.98, baseR + jitterR))
                        let axJitter = (rng.nextDouble() - 0.5) * axialHalf
                        let p = origin + t1 * (radius * cos(angle)) + t2 * (radius * sin(angle)) + axis * axJitter
                        if !tryAddInside(p, minDistSq: 1e-9) {
                            // Keep the site inside the bounding box for radial Voronoi symmetry even across small holes.
                            let clamped = D3(
                                min(normHigh.x, max(normLow.x, p.x)),
                                min(normHigh.y, max(normLow.y, p.y)),
                                min(normHigh.z, max(normLow.z, p.z))
                            )
                            if isDistinct(clamped, from: sites, minDistSq: 1e-9) && bvh.contains(clamped) {
                                sites.append(clamped)
                            } else if isDistinct(p, from: sites, minDistSq: 1e-9) {
                                // Try stepping toward origin to stay inside thin/holed slabs.
                                var placed = false
                                for frac in [0.75, 0.5, 0.25] {
                                    let q = origin + (p - origin) * frac
                                    if tryAddInside(q, minDistSq: 1e-9) { placed = true; break }
                                }
                                if !placed && isDistinct(clamped, from: sites, minDistSq: 1e-9) {
                                    sites.append(clamped)
                                }
                            }
                        }
                    }
                }
            }
            fillUniform(upTo: target)
        }

        return sites
    }

    private static func relaxSites(
        _ initial: [D3],
        iterations: Int,
        normLow: D3,
        normHigh: D3,
        bvh: TriangleBVH
    ) -> [D3] {
        var sites = initial
        let n = sites.count
        for _ in 0..<iterations {
            var next = sites
            for i in 0..<n {
                guard let cell = buildVoronoiCell(
                    siteIndex: i,
                    sites: sites,
                    boxLow: normLow,
                    boxHigh: normHigh,
                    marginNorm: 0
                ) else { continue }
                let (vol, centroid) = cell.volumeAndCentroid()
                guard vol > 1e-12 && centroid.x.isFinite && centroid.y.isFinite && centroid.z.isFinite else { continue }
                if bvh.contains(centroid) {
                    next[i] = centroid
                } else {
                    // Binary search back toward previous site so relaxed sites remain inside non-convex meshes.
                    var lo = sites[i]
                    var hi = centroid
                    for _ in 0..<6 {
                        let mid = (lo + hi) * 0.5
                        if bvh.contains(mid) { lo = mid } else { hi = mid }
                    }
                    next[i] = lo
                }
            }
            // Only accept moves that preserve distinctness.
            var accepted = sites
            for i in 0..<n {
                let candidate = next[i]
                var distinct = true
                for j in 0..<n where j != i {
                    let other = j < i ? accepted[j] : sites[j]
                    let d = candidate - other
                    if d.projected(on: d) <= 1e-10 { distinct = false; break }
                }
                if distinct { accepted[i] = candidate }
            }
            sites = accepted
        }
        return sites
    }

    // MARK: - Convexity Check

    private static func checkConvex(_ source: PolyMesh, normPositions: [D3]) -> Bool {
        guard source.eulerCharacteristic == 2 else { return false }
        let shells = source.shells()
        if shells.contains(where: { $0 != 0 }) { return false }

        var faceNormals: [D3] = []
        var faceOrigins: [D3] = []
        faceNormals.reserveCapacity(source.faceCount)
        faceOrigins.reserveCapacity(source.faceCount)
        for f in 0..<source.faceCount {
            let range = source.face(f)
            let p0 = normPositions[source.corners[range.lowerBound]]
            var area = D3.zero
            for h in range {
                let a = normPositions[source.corners[h]] - p0
                let b = normPositions[source.corners[source.target(h)]] - p0
                area += a.crossed(with: b)
            }
            let len = area.norm
            guard len > 1e-14 else { return false }
            let n = area / len
            // Check planarity and convexity for n-gon faces.
            if range.count > 3 {
                for h in range {
                    let p = normPositions[source.corners[h]]
                    if abs((p - p0).projected(on: n)) > 1e-5 { return false }
                    let prevP = normPositions[source.corners[source.prev(h)]]
                    let nextP = normPositions[source.corners[source.next(h)]]
                    let turn = (p - prevP).crossed(with: nextP - p)
                    if turn.projected(on: n) < -1e-6 { return false }
                }
            }
            faceNormals.append(n)
            faceOrigins.append(p0)
        }

        // Check every shared edge is locally convex.
        for e in 0..<source.edgeCount {
            let h = source.edgeCorners[e]
            let t = source.twins[h]
            guard t >= 0 else { return false }
            let f = source.cornerFaces[h]
            let g = source.cornerFaces[t]
            let nf = faceNormals[f]
            let pf = faceOrigins[f]
            for hc in source.face(g) {
                let v = normPositions[source.corners[hc]]
                if (v - pf).projected(on: nf) > 1e-5 { return false }
            }
        }
        return true
    }

    // MARK: - Per-Site Build Context

    private struct BuiltShard {
        let siteIndex: Int
        let mesh: PolyMesh
        let originOffset: D3
        let volume: Double
        let low: V3
        let high: V3
        let interiorFaceCount: Int
        let hullVertices: [D3]
        let hullFaceCount: Int
        /// Interior cut triangles in normalized space, grouped by neighboring Voronoi site index.
        let cutTriangles: [Int: [(D3, D3, D3)]]
    }

    private struct CellOutcome {
        var shards: [BuiltShard] = []
        var droppedSlivers: Int = 0
        var error: Error?
    }

    private struct FractureContext: Sendable {
        let sites: [D3]
        let boxLow: D3
        let boxHigh: D3
        let normLow: D3
        let normHigh: D3
        let center: D3
        let maxExtent: Double
        let marginNorm: Double
        let minVolNorm: Double
        let interiorPartIndex: Int
        let interiorPartName: String
        let uvScale: Double
        let convexTemplate: ConvexPoly?
        let normSourcePoly: PolyMesh
        let normSourceMesh: Mesh
        let sourceFaceOfTri: [Int]
        let sourceTriEdgeFlags: [EdgeFlags]

        func buildSite(_ i: Int) -> CellOutcome {
            var outcome = CellOutcome()
            do {
                guard let cell = buildVoronoiCell(
                    siteIndex: i,
                    sites: sites,
                    boxLow: boxLow,
                    boxHigh: boxHigh,
                    marginNorm: marginNorm
                ) else { return outcome }

                // Fast AABB reject against source mesh.
                let (cLow, cHigh) = cell.bounds()
                if cHigh.x < normLow.x - 1e-9 || cLow.x > normHigh.x + 1e-9 ||
                    cHigh.y < normLow.y - 1e-9 || cLow.y > normHigh.y + 1e-9 ||
                    cHigh.z < normLow.z - 1e-9 || cLow.z > normHigh.z + 1e-9 {
                    return outcome
                }

                // Fast exact double-precision path for convex source meshes.
                if var clipped = convexTemplate {
                    let si = sites[i]
                    var empty = false
                    for face in cell.faces where face.neighbor >= 0 {
                        let j = face.neighbor
                        let diff = sites[j] - si
                        let dist = diff.norm
                        guard dist > 1e-12 else { continue }
                        let n = diff / dist
                        let mid = (si + sites[j]) * 0.5
                        let offset = n.projected(on: mid) - marginNorm * 0.5
                        if !clipped.clip(normal: n, offset: offset, neighbor: j, interiorPart: interiorPartIndex) {
                            empty = true
                            break
                        }
                    }
                    if empty { return outcome }
                    if let shard = try? finalizeConvexShard(clipped, siteIndex: i, outcome: &outcome) {
                        outcome.shards.append(shard)
                        return outcome
                    }
                    // If finalizeConvexShard dropped a sliver cleanly, don't fall back.
                    if outcome.droppedSlivers > 0 { return outcome }
                }

                // General exact boolean intersection path (non-convex meshes and fallback).
                try buildBooleanShards(cell: cell, siteIndex: i, outcome: &outcome)
            } catch {
                outcome.error = error
            }
            return outcome
        }

        private func finalizeConvexShard(_ poly: ConvexPoly, siteIndex: Int, outcome: inout CellOutcome) throws -> BuiltShard? {
            let (volNorm, comNorm) = poly.volumeAndCentroid()
            guard volNorm.isFinite && volNorm > 1e-12 && volNorm >= minVolNorm else {
                outcome.droppedSlivers += 1
                return nil
            }

            // Build recentered PolyMesh and validate hull.
            var positions: [V3] = []
            var hullInput: [D3] = []
            positions.reserveCapacity(poly.vertices.count)
            hullInput.reserveCapacity(poly.vertices.count)
            for pNorm in poly.vertices {
                let rel = (pNorm - comNorm) * maxExtent
                hullInput.append(rel)
                positions.append(V3(rel))
            }
            guard let builtHull = ConvexHull.build(hullInput, budget: ColliderSettings.defaultVertices) else {
                outcome.droppedSlivers += 1
                return nil
            }

            var builder = PolyBuilder(positions: positions)
            var interiorFaceMask: [Bool] = []
            interiorFaceMask.reserveCapacity(poly.faces.count)
            var interiorFaceCount = 0
            var cutTriangles: [Int: [(D3, D3, D3)]] = [:]

            for face in poly.faces {
                guard face.corners.count >= 3 else { continue }
                let isInterior = face.part == interiorPartIndex
                var faceUVs: [V2] = []
                faceUVs.reserveCapacity(face.corners.count)
                if isInterior {
                    let n = face.neighbor >= 0 ? normalizeSafe(sites[face.neighbor] - sites[siteIndex]) : poly.faceNormal(face)
                    let (bu, bv) = planeBasis(n)
                    for v in face.corners {
                        let pLocal = center + poly.vertices[v] * maxExtent
                        faceUVs.append(planarUV(pLocal, u: bu, v: bv, uvScale: uvScale))
                    }
                    interiorFaceCount += 1
                    if face.neighbor >= 0 {
                        let a = poly.vertices[face.corners[0]]
                        for k in 1..<(face.corners.count - 1) {
                            let b = poly.vertices[face.corners[k]]
                            let c = poly.vertices[face.corners[k + 1]]
                            cutTriangles[face.neighbor, default: []].append((a, b, c))
                        }
                    }
                } else {
                    for uv in face.uvs {
                        faceUVs.append(V2(Float(uv.x), Float(uv.y)))
                    }
                }
                builder.face(face.corners, faceUVs, part: face.part)
                interiorFaceMask.append(isInterior)
            }

            // Copy preserved edge flags and mark interior/cut-rim edges sharp.
            for fIdx in poly.faces.indices {
                let face = poly.faces[fIdx]
                let m = face.corners.count
                for k in 0..<m {
                    let a = face.corners[k]
                    let b = face.corners[(k + 1) % m]
                    if let existing = poly.edgeFlags[EdgeKey(a, b)] {
                        builder.mergeFlag(a, b, existing)
                    }
                    if face.part == interiorPartIndex {
                        builder.mergeFlag(a, b, EdgeFlags(sharp: true))
                    }
                }
            }

            var mesh = try builder.build(splittingFans: true)
            guard mesh.isClosed else {
                throw ModelingError("Convex clip produced open shard")
            }
            if interiorFaceCount > 0 && interiorFaceMask.count == mesh.faceCount {
                mesh = try mesh.storing(PolySelection(.face, interiorFaceMask), as: interiorPartName)
            }

            let originOffset = center + comNorm * maxExtent
            let volume = volNorm * maxExtent * maxExtent * maxExtent
            let (low, high) = mesh.bounds
            return BuiltShard(
                siteIndex: siteIndex,
                mesh: mesh,
                originOffset: originOffset,
                volume: volume,
                low: low,
                high: high,
                interiorFaceCount: interiorFaceCount,
                hullVertices: builtHull.hull.vertices,
                hullFaceCount: builtHull.hull.faces.count,
                cutTriangles: cutTriangles
            )
        }

        private func buildBooleanShards(cell: ConvexPoly, siteIndex: Int, outcome: inout CellOutcome) throws {
            let (cellMesh, cellTriNeighbor) = cell.toTriangleMesh()
            guard !cellMesh.indices.isEmpty else { return }

            let boolResult = try normSourceMesh.boolean(.intersection, with: cellMesh)
            let triCount = boolResult.operand.count
            guard triCount > 0 else { return }

            var triPart = [Int](repeating: 0, count: triCount)
            var triNeighbor = [Int](repeating: -1, count: triCount)
            for t in 0..<triCount {
                let src = Int(boolResult.sourceTriangle[t])
                if boolResult.operand[t] == 0 {
                    triPart[t] = normSourcePoly.parts[sourceFaceOfTri[src]]
                    triNeighbor[t] = -1
                } else {
                    triPart[t] = interiorPartIndex
                    triNeighbor[t] = cellTriNeighbor[src]
                }
            }

            let welded = try PolyMesh.welding(boolResult.mesh, parts: triPart, sharpFromNormals: false)
            let w = welded.mesh
            guard w.faceCount > 0 else { return }

            // Reconstruct edge flags (sharp along cut rims and between distinct Voronoi planes).
            var edgeSharp = [Bool](repeating: false, count: w.edgeCount)
            var edgeCrease = [Float](repeating: 0, count: w.edgeCount)
            var edgeSeam = [Bool](repeating: false, count: w.edgeCount)
            for f in 0..<w.faceCount {
                let t = welded.triangle[f]
                let op = boolResult.operand[t]
                let nb = triNeighbor[t]
                let srcBase = Int(boolResult.sourceTriangle[t]) * 3
                let range = w.face(f)
                for j in 0..<range.count {
                    let h = range.lowerBound + j
                    let e = w.edges[h]
                    if j < 3 && op == 0 {
                        let se = Int(boolResult.sourceEdge[3 * t + j])
                        if se < 3 {
                            let flag = sourceTriEdgeFlags[srcBase + se]
                            if flag.sharp { edgeSharp[e] = true }
                            if flag.crease > edgeCrease[e] { edgeCrease[e] = flag.crease }
                            if flag.seam { edgeSeam[e] = true }
                        }
                    }
                    let twin = w.twins[h]
                    if twin >= 0 {
                        let ot = welded.triangle[w.cornerFaces[twin]]
                        if op != boolResult.operand[ot] || (op == 1 && nb != triNeighbor[ot]) {
                            edgeSharp[e] = true
                        }
                    }
                }
            }

            // Split into connected shells and associate any negative-volume cavity shells with enclosing outer shells.
            let shellOfFace = w.shells()
            let shellCount = (shellOfFace.max() ?? -1) + 1
            guard shellCount > 0 else { return }

            var shellFaces = [[Int]](repeating: [], count: shellCount)
            for f in 0..<w.faceCount {
                shellFaces[shellOfFace[f]].append(f)
            }

            var shellVol = [Double](repeating: 0, count: shellCount)
            var shellLow = [D3](repeating: D3(repeating: .infinity), count: shellCount)
            var shellHigh = [D3](repeating: D3(repeating: -.infinity), count: shellCount)
            var shellTris = [[BVHTriangle]](repeating: [], count: shellCount)
            for s in 0..<shellCount {
                var mp = MassProperties()
                var tris: [BVHTriangle] = []
                tris.reserveCapacity(shellFaces[s].count)
                for f in shellFaces[s] {
                    let r = w.face(f)
                    let a = D3(w.positions[w.corners[r.lowerBound]])
                    shellLow[s] = pointwiseMin(shellLow[s], a)
                    shellHigh[s] = pointwiseMax(shellHigh[s], a)
                    for k in 1..<(r.count - 1) {
                        let b = D3(w.positions[w.corners[r.lowerBound + k]])
                        let c = D3(w.positions[w.corners[r.lowerBound + k + 1]])
                        shellLow[s] = pointwiseMin(shellLow[s], pointwiseMin(b, c))
                        shellHigh[s] = pointwiseMax(shellHigh[s], pointwiseMax(b, c))
                        mp.add(a, b, c)
                        tris.append(BVHTriangle(a: a, b: b, c: c))
                    }
                }
                shellVol[s] = mp.volume
                shellTris[s] = tris
            }

            var outerShells: [Int] = []
            var cavityShells: [Int] = []
            for s in 0..<shellCount {
                if shellVol[s] > 1e-13 { outerShells.append(s) }
                else if shellVol[s] < -1e-13 { cavityShells.append(s) }
                else { outcome.droppedSlivers += 1 }
            }
            guard !outerShells.isEmpty else { return }

            var groups = [[Int]](repeating: [], count: outerShells.count)
            for (gIdx, s) in outerShells.enumerated() {
                groups[gIdx].append(s)
            }
            // Attach each cavity shell to the smallest enclosing outer shell.
            for cav in cavityShells {
                guard let sampleFace = shellFaces[cav].first else { continue }
                let samplePoint = D3(w.positions[w.corners[w.faceStart[sampleFace]]])
                var bestGroup = -1
                var bestVol = Double.infinity
                for (gIdx, outer) in outerShells.enumerated() {
                    if shellVol[outer] >= bestVol { continue }
                    let lo = shellLow[outer]
                    let hi = shellHigh[outer]
                    if samplePoint.x < lo.x - 1e-6 || samplePoint.x > hi.x + 1e-6 ||
                        samplePoint.y < lo.y - 1e-6 || samplePoint.y > hi.y + 1e-6 ||
                        samplePoint.z < lo.z - 1e-6 || samplePoint.z > hi.z + 1e-6 {
                        continue
                    }
                    let outerBVH = TriangleBVH(triangles: shellTris[outer])
                    if outerBVH.contains(samplePoint) {
                        bestVol = shellVol[outer]
                        bestGroup = gIdx
                    }
                }
                if bestGroup >= 0 { groups[bestGroup].append(cav) }
            }

            // Emit one BuiltShard per connected outer shell group.
            for group in groups {
                let faces = group.flatMap { shellFaces[$0] }
                var mp = MassProperties()
                for f in faces {
                    let r = w.face(f)
                    let a = D3(w.positions[w.corners[r.lowerBound]])
                    for k in 1..<(r.count - 1) {
                        let b = D3(w.positions[w.corners[r.lowerBound + k]])
                        let c = D3(w.positions[w.corners[r.lowerBound + k + 1]])
                        mp.add(a, b, c)
                    }
                }
                let volNorm = mp.volume
                guard volNorm.isFinite && volNorm > 1e-12 && volNorm >= minVolNorm else {
                    outcome.droppedSlivers += 1
                    continue
                }
                let comNorm = mp.center

                var remap = [Int](repeating: -1, count: w.vertexCount)
                var compPositions: [V3] = []
                var compNormPositions: [D3] = []
                var hullInput: [D3] = []
                for f in faces {
                    for h in w.face(f) {
                        let v = w.corners[h]
                        if remap[v] < 0 {
                            remap[v] = compPositions.count
                            let pNorm = D3(w.positions[v])
                            let rel = (pNorm - comNorm) * maxExtent
                            compNormPositions.append(pNorm)
                            hullInput.append(rel)
                            compPositions.append(V3(rel))
                        }
                    }
                }

                guard let builtHull = ConvexHull.build(hullInput, budget: ColliderSettings.defaultVertices) else {
                    outcome.droppedSlivers += 1
                    continue
                }

                var builder = PolyBuilder(positions: compPositions)
                var interiorMask: [Bool] = []
                interiorMask.reserveCapacity(faces.count)
                var interiorCount = 0
                var cutTriangles: [Int: [(D3, D3, D3)]] = [:]

                for f in faces {
                    let t = welded.triangle[f]
                    let isInterior = boolResult.operand[t] == 1
                    let nb = triNeighbor[t]
                    let range = w.face(f)
                    var vs: [Int] = []
                    var uvs: [V2] = []
                    vs.reserveCapacity(range.count)
                    uvs.reserveCapacity(range.count)
                    if isInterior {
                        let n = nb >= 0 ? normalizeSafe(sites[nb] - sites[siteIndex]) : D3(w.unitFaceNormal(f))
                        let (bu, bv) = planeBasis(n)
                        for h in range {
                            let mv = remap[w.corners[h]]
                            vs.append(mv)
                            let pLocal = center + compNormPositions[mv] * maxExtent
                            uvs.append(planarUV(pLocal, u: bu, v: bv, uvScale: uvScale))
                        }
                        interiorCount += 1
                        if nb >= 0 {
                            let a = compNormPositions[vs[0]]
                            for k in 1..<(vs.count - 1) {
                                cutTriangles[nb, default: []].append((a, compNormPositions[vs[k]], compNormPositions[vs[k + 1]]))
                            }
                        }
                    } else {
                        for h in range {
                            vs.append(remap[w.corners[h]])
                            uvs.append(w.uvs[h])
                        }
                    }
                    builder.face(vs, uvs, part: w.parts[f])
                    interiorMask.append(isInterior)

                    for h in range {
                        let e = w.edges[h]
                        let flag = EdgeFlags(crease: edgeCrease[e], sharp: edgeSharp[e], seam: edgeSeam[e])
                        if !flag.isPlain {
                            builder.mergeFlag(remap[w.corners[h]], remap[w.target(h)], flag)
                        }
                    }
                }

                var mesh = try builder.build(splittingFans: true)
                guard mesh.isClosed else {
                    outcome.droppedSlivers += 1
                    continue
                }
                if interiorCount > 0 && interiorMask.count == mesh.faceCount {
                    mesh = try mesh.storing(PolySelection(.face, interiorMask), as: interiorPartName)
                }

                let originOffset = center + comNorm * maxExtent
                let volume = volNorm * maxExtent * maxExtent * maxExtent
                let (low, high) = mesh.bounds
                outcome.shards.append(BuiltShard(
                    siteIndex: siteIndex,
                    mesh: mesh,
                    originOffset: originOffset,
                    volume: volume,
                    low: low,
                    high: high,
                    interiorFaceCount: interiorCount,
                    hullVertices: builtHull.hull.vertices,
                    hullFaceCount: builtHull.hull.faces.count,
                    cutTriangles: cutTriangles
                ))
            }
        }
    }

    // MARK: - Voronoi Cell Construction (Early-Exit Half-Space Clipping)

    private static func buildVoronoiCell(
        siteIndex i: Int,
        sites: [D3],
        boxLow: D3,
        boxHigh: D3,
        marginNorm: Double
    ) -> ConvexPoly? {
        var cell = ConvexPoly.box(low: boxLow, high: boxHigh)
        let si = sites[i]

        var order: [(index: Int, distSq: Double)] = []
        order.reserveCapacity(sites.count - 1)
        for j in sites.indices where j != i {
            let d = sites[j] - si
            order.append((j, d.projected(on: d)))
        }
        order.sort { a, b in
            if a.distSq != b.distSq { return a.distSq < b.distSq }
            return a.index < b.index
        }

        var maxRadiusSq = cell.maxDistanceSquared(from: si)
        for entry in order {
            // Early exit: if half the distance to site j exceeds the farthest vertex of cell_i,
            // no remaining site can intersect cell_i.
            if entry.distSq * 0.25 > maxRadiusSq + 1e-12 { break }
            let j = entry.index
            let dist = entry.distSq.squareRoot()
            guard dist > 1e-12 else { continue }
            let n = (sites[j] - si) / dist
            let mid = (si + sites[j]) * 0.5
            let offset = n.projected(on: mid) - marginNorm * 0.5
            if !cell.clip(normal: n, offset: offset, neighbor: j, interiorPart: 0) {
                return nil
            }
            maxRadiusSq = cell.maxDistanceSquared(from: si)
        }
        return cell
    }

    // MARK: - Double-Precision Convex Polyhedron

    private struct ConvexPoly: Sendable {
        struct Face: Sendable {
            var corners: [Int]
            var uvs: [SIMD2<Double>]
            var part: Int
            var neighbor: Int
        }

        var vertices: [D3]
        var faces: [Face]
        var edgeFlags: [EdgeKey: EdgeFlags]

        static func box(low: D3, high: D3) -> ConvexPoly {
            let verts: [D3] = [
                D3(low.x, low.y, low.z),   // 0
                D3(high.x, low.y, low.z),  // 1
                D3(high.x, high.y, low.z), // 2
                D3(low.x, high.y, low.z),  // 3
                D3(low.x, low.y, high.z),  // 4
                D3(high.x, low.y, high.z), // 5
                D3(high.x, high.y, high.z),// 6
                D3(low.x, high.y, high.z)  // 7
            ]
            let z = [SIMD2<Double>](repeating: .zero, count: 4)
            let faces: [Face] = [
                Face(corners: [0, 3, 2, 1], uvs: z, part: 0, neighbor: -1), // -Z
                Face(corners: [4, 5, 6, 7], uvs: z, part: 0, neighbor: -1), // +Z
                Face(corners: [0, 4, 7, 3], uvs: z, part: 0, neighbor: -1), // -X
                Face(corners: [1, 2, 6, 5], uvs: z, part: 0, neighbor: -1), // +X
                Face(corners: [0, 1, 5, 4], uvs: z, part: 0, neighbor: -1), // -Y
                Face(corners: [3, 7, 6, 2], uvs: z, part: 0, neighbor: -1)  // +Y
            ]
            return ConvexPoly(vertices: verts, faces: faces, edgeFlags: [:])
        }

        static func from(_ source: PolyMesh, normPositions: [D3]) -> ConvexPoly {
            var faces: [Face] = []
            faces.reserveCapacity(source.faceCount)
            for f in 0..<source.faceCount {
                let r = source.face(f)
                var cs: [Int] = []
                var uvs: [SIMD2<Double>] = []
                cs.reserveCapacity(r.count)
                uvs.reserveCapacity(r.count)
                for h in r {
                    cs.append(source.corners[h])
                    let uv = source.uvs[h]
                    uvs.append(SIMD2<Double>(Double(uv.x), Double(uv.y)))
                }
                faces.append(Face(corners: cs, uvs: uvs, part: source.parts[f], neighbor: -1))
            }
            var flags: [EdgeKey: EdgeFlags] = [:]
            for e in 0..<source.edgeCount where source.creases[e] != 0 || source.sharp[e] || source.seams[e] {
                let (a, b) = source.edgeVertices(e)
                flags[EdgeKey(a, b)] = EdgeFlags(crease: source.creases[e], sharp: source.sharp[e], seam: source.seams[e])
            }
            return ConvexPoly(vertices: normPositions, faces: faces, edgeFlags: flags)
        }

        func bounds() -> (low: D3, high: D3) {
            guard let first = vertices.first else { return (.zero, .zero) }
            var lo = first
            var hi = first
            for p in vertices.dropFirst() {
                lo = pointwiseMin(lo, p)
                hi = pointwiseMax(hi, p)
            }
            return (lo, hi)
        }

        func maxDistanceSquared(from origin: D3) -> Double {
            var best = 0.0
            for p in vertices {
                let d = p - origin
                let ds = d.projected(on: d)
                if ds > best { best = ds }
            }
            return best
        }

        func faceNormal(_ face: Face) -> D3 {
            guard face.corners.count >= 3 else { return D3(0, 1, 0) }
            let p0 = vertices[face.corners[0]]
            var sum = D3.zero
            for k in 1..<(face.corners.count - 1) {
                let a = vertices[face.corners[k]] - p0
                let b = vertices[face.corners[k + 1]] - p0
                sum += a.crossed(with: b)
            }
            let len = sum.norm
            return len > 0 ? sum / len : D3(0, 1, 0)
        }

        func volumeAndCentroid() -> (volume: Double, centroid: D3) {
            var mp = MassProperties()
            for face in faces where face.corners.count >= 3 {
                let a = vertices[face.corners[0]]
                for k in 1..<(face.corners.count - 1) {
                    mp.add(a, vertices[face.corners[k]], vertices[face.corners[k + 1]])
                }
            }
            return (mp.volume, mp.center)
        }

        /// Clip this convex polyhedron to keep the half-space `dot(normal, p) <= offset`.
        /// Returns `false` if the remaining volume is empty.
        mutating func clip(normal: D3, offset: Double, neighbor: Int, interiorPart: Int) -> Bool {
            let eps = CellFractureEngine.clipEps
            var dist: [Double] = []
            dist.reserveCapacity(vertices.count)
            var hasOutside = false
            var hasInside = false
            for p in vertices {
                let d = normal.projected(on: p) - offset
                dist.append(d)
                if d > eps { hasOutside = true }
                else if d < -eps { hasInside = true }
            }
            if !hasOutside { return true }
            if !hasInside { return false }

            var splitCache: [UInt64: Int] = [:]
            var newFaces: [Face] = []
            newFaces.reserveCapacity(faces.count + 1)

            func splitEdge(_ a: Int, _ b: Int, da: Double, db: Double) -> (index: Int, t: Double) {
                let denom = da - db
                let t = denom != 0 ? min(1.0, max(0.0, da / denom)) : 0.5
                let lo = min(a, b)
                let hi = max(a, b)
                let key = (UInt64(lo) << 32) | UInt64(hi)
                if let cached = splitCache[key] { return (cached, t) }
                let pa = vertices[a]
                let pb = vertices[b]
                var p = pa + (pb - pa) * t
                // Project onto the clip plane to prevent floating-point drift across sequential clips.
                let err = normal.projected(on: p) - offset
                p -= normal * err
                let idx = vertices.count
                vertices.append(p)
                dist.append(0.0)
                splitCache[key] = idx
                if let flag = edgeFlags[EdgeKey(a, b)] {
                    edgeFlags[EdgeKey(a, idx)] = flag
                    edgeFlags[EdgeKey(idx, b)] = flag
                }
                return (idx, t)
            }

            for face in faces {
                let m = face.corners.count
                guard m >= 3 else { continue }
                var outC: [Int] = []
                var outUV: [SIMD2<Double>] = []
                outC.reserveCapacity(m + 1)
                outUV.reserveCapacity(m + 1)
                var allOnPlane = true

                for k in 0..<m {
                    let nextK = (k + 1) % m
                    let a = face.corners[k]
                    let b = face.corners[nextK]
                    let da = dist[a]
                    let db = dist[b]
                    let uva = face.uvs[k]
                    let uvb = face.uvs[nextK]

                    if da <= eps {
                        if outC.last != a {
                            outC.append(a)
                            outUV.append(uva)
                            if da < -eps { allOnPlane = false }
                        }
                    }
                    let crosses = (da < -eps && db > eps) || (da > eps && db < -eps)
                    if crosses {
                        let (sv, t) = splitEdge(a, b, da: da, db: db)
                        if outC.last != sv {
                            outC.append(sv)
                            outUV.append(uva + (uvb - uva) * t)
                        }
                    }
                }
                if outC.count > 1 && outC.first == outC.last {
                    outC.removeLast()
                    outUV.removeLast()
                }
                guard outC.count >= 3 && !allOnPlane else { continue }
                newFaces.append(Face(corners: outC, uvs: outUV, part: face.part, neighbor: face.neighbor))
            }

            guard newFaces.count >= 3 else { return false }

            // Collect all unmatched directed edges of surviving faces; their reverses form the cap loop.
            var directed = Set<UInt64>()
            for face in newFaces {
                let m = face.corners.count
                for k in 0..<m {
                    let u = face.corners[k]
                    let v = face.corners[(k + 1) % m]
                    directed.insert((UInt64(u) << 32) | UInt64(v))
                }
            }
            var unmatchedCount = 0
            var nextMap: [Int: Int] = [:]
            var uniqueSet = Set<Int>()
            var simpleCycle = true
            for face in newFaces {
                let m = face.corners.count
                for k in 0..<m {
                    let u = face.corners[k]
                    let v = face.corners[(k + 1) % m]
                    let rev = (UInt64(v) << 32) | UInt64(u)
                    if !directed.contains(rev) {
                        unmatchedCount += 1
                        uniqueSet.insert(u)
                        uniqueSet.insert(v)
                        if nextMap.updateValue(u, forKey: v) != nil {
                            simpleCycle = false
                        }
                    }
                }
            }

            var capLoop: [Int] = []
            if simpleCycle && unmatchedCount >= 3, let start = nextMap.keys.min() {
                var cur = start
                for _ in 0..<unmatchedCount {
                    capLoop.append(cur)
                    guard let nxt = nextMap[cur] else { break }
                    cur = nxt
                    if cur == start { break }
                }
                if cur != start || capLoop.count != unmatchedCount {
                    capLoop.removeAll()
                }
            }

            if capLoop.isEmpty && uniqueSet.count >= 3 {
                // Fallback: sort unique boundary vertices CCW around centroid in the clip plane basis.
                var verts = Array(uniqueSet)
                var centroid = D3.zero
                for v in verts { centroid += vertices[v] }
                centroid /= Double(verts.count)
                let (bu, bv) = CellFractureEngine.planeBasis(normal)
                verts.sort { a, b in
                    let da = vertices[a] - centroid
                    let db = vertices[b] - centroid
                    let aa = atan2(da.projected(on: bv), da.projected(on: bu))
                    let ab = atan2(db.projected(on: bv), db.projected(on: bu))
                    if aa != ab { return aa < ab }
                    return a < b
                }
                capLoop = verts
            }

            guard capLoop.count >= 3 else { return false }
            let capUVs = [SIMD2<Double>](repeating: .zero, count: capLoop.count)
            newFaces.append(Face(corners: capLoop, uvs: capUVs, part: interiorPart, neighbor: neighbor))
            faces = newFaces

            compact()
            return faces.count >= 4
        }

        private mutating func compact() {
            var remap = [Int](repeating: -1, count: vertices.count)
            var kept: [D3] = []
            kept.reserveCapacity(vertices.count)
            for face in faces {
                for v in face.corners where remap[v] < 0 {
                    remap[v] = kept.count
                    kept.append(vertices[v])
                }
            }
            guard kept.count < vertices.count else { return }
            vertices = kept
            for i in faces.indices {
                for k in faces[i].corners.indices {
                    faces[i].corners[k] = remap[faces[i].corners[k]]
                }
            }
            if !edgeFlags.isEmpty {
                var moved: [EdgeKey: EdgeFlags] = [:]
                for (key, value) in edgeFlags {
                    let na = remap[key.a]
                    let nb = remap[key.b]
                    if na >= 0 && nb >= 0 { moved[EdgeKey(na, nb)] = value }
                }
                edgeFlags = moved
            }
        }

        func toTriangleMesh() -> (mesh: Mesh, triNeighbor: [Int]) {
            var outVerts: [Vertex] = []
            var outIndices: [UInt32] = []
            var triNeighbor: [Int] = []
            outVerts.reserveCapacity(faces.count * 4)
            for face in faces where face.corners.count >= 3 {
                let n = V3(faceNormal(face))
                let base = UInt32(outVerts.count)
                for v in face.corners {
                    outVerts.append(Vertex(position: V3(vertices[v]), normal: n, uv: .zero))
                }
                for k in 1..<(face.corners.count - 1) {
                    outIndices.append(base)
                    outIndices.append(base + UInt32(k))
                    outIndices.append(base + UInt32(k + 1))
                    triNeighbor.append(face.neighbor)
                }
            }
            return (Mesh(vertices: outVerts, indices: outIndices), triNeighbor)
        }
    }

    // MARK: - Bond Adjacency

    private static func computeBonds(
        rawShards: [BuiltShard],
        sites: [D3],
        center: D3,
        maxExtent: Double
    ) -> [CellFractureBond] {
        // Group shard indices by site index.
        var bySite: [[Int]] = Array(repeating: [], count: sites.count)
        for (idx, shard) in rawShards.enumerated() {
            bySite[shard.siteIndex].append(idx)
        }

        var bonds: [CellFractureBond] = []
        let areaScale = maxExtent * maxExtent

        for i in 0..<sites.count {
            let groupI = bySite[i]
            if groupI.isEmpty { continue }

            // Gather distinct neighbor sites j > i referenced by shards of site i.
            var neighborSet = Set<Int>()
            for a in groupI {
                for j in rawShards[a].cutTriangles.keys where j > i && !bySite[j].isEmpty {
                    neighborSet.insert(j)
                }
            }
            for j in neighborSet.sorted() {
                let groupJ = bySite[j]
                let touchA = groupI.filter { rawShards[$0].cutTriangles[j] != nil }
                let touchB = groupJ.filter { rawShards[$0].cutTriangles[i] != nil }
                guard !touchA.isEmpty && !touchB.isEmpty else { continue }

                let nIJ = normalizeSafe(sites[j] - sites[i])
                if touchA.count == 1 && touchB.count == 1 {
                    let a = touchA[0]
                    let b = touchB[0]
                    let (areaA, centA) = triangleSetAreaCentroid(rawShards[a].cutTriangles[j]!)
                    let (areaB, centB) = triangleSetAreaCentroid(rawShards[b].cutTriangles[i]!)
                    let areaNorm = 0.5 * (areaA + areaB)
                    guard areaNorm > 1e-10 else { continue }
                    let centNorm = 0.5 * (centA + centB)
                    let lo = min(a, b)
                    let hi = max(a, b)
                    bonds.append(CellFractureBond(
                        a: lo,
                        b: hi,
                        area: areaNorm * areaScale,
                        center: center + centNorm * maxExtent,
                        normal: a < b ? nIJ : -nIJ
                    ))
                } else {
                    // Exact 2D projected triangle overlap for multi-component non-convex shards.
                    let (bu, bv) = planeBasis(nIJ)
                    let projA = touchA.map { projectTriangles(rawShards[$0].cutTriangles[j]!, u: bu, v: bv, n: nIJ) }
                    let projB = touchB.map { projectTriangles(rawShards[$0].cutTriangles[i]!, u: bu, v: bv, n: nIJ) }
                    for (ia, a) in touchA.enumerated() {
                        let pa = projA[ia]
                        for (ib, b) in touchB.enumerated() {
                            let pb = projB[ib]
                            if pa.maxU < pb.minU || pb.maxU < pa.minU || pa.maxV < pb.minV || pb.maxV < pa.minV {
                                continue
                            }
                            let (areaNorm, cent2D) = overlap2D(pa.tris, pb.tris)
                            guard areaNorm > 1e-10 else { continue }
                            let planeD = 0.5 * (pa.meanD + pb.meanD)
                            let centNorm = bu * cent2D.x + bv * cent2D.y + nIJ * planeD
                            let lo = min(a, b)
                            let hi = max(a, b)
                            bonds.append(CellFractureBond(
                                a: lo,
                                b: hi,
                                area: areaNorm * areaScale,
                                center: center + centNorm * maxExtent,
                                normal: a < b ? nIJ : -nIJ
                            ))
                        }
                    }
                }
            }
        }

        bonds.sort { lhs, rhs in
            if lhs.a != rhs.a { return lhs.a < rhs.a }
            return lhs.b < rhs.b
        }
        return bonds
    }

    private static func triangleSetAreaCentroid(_ tris: [(D3, D3, D3)]) -> (Double, D3) {
        var totalArea = 0.0
        var weighted = D3.zero
        for (a, b, c) in tris {
            let area = 0.5 * (b - a).crossed(with: c - a).norm
            totalArea += area
            weighted += (a + b + c) * (area / 3.0)
        }
        return (totalArea, totalArea > 0 ? weighted / totalArea : .zero)
    }

    private struct Tri2D {
        let a, b, c: SIMD2<Double>
        let minU, maxU, minV, maxV: Double
    }

    private struct ProjectedSet {
        let tris: [Tri2D]
        let minU, maxU, minV, maxV: Double
        let meanD: Double
    }

    private static func projectTriangles(_ tris: [(D3, D3, D3)], u: D3, v: D3, n: D3) -> ProjectedSet {
        var out: [Tri2D] = []
        out.reserveCapacity(tris.count)
        var minU = Double.infinity, maxU = -Double.infinity
        var minV = Double.infinity, maxV = -Double.infinity
        var sumD = 0.0
        var count = 0.0
        for (p0, p1, p2) in tris {
            var q0 = SIMD2<Double>(p0.projected(on: u), p0.projected(on: v))
            var q1 = SIMD2<Double>(p1.projected(on: u), p1.projected(on: v))
            var q2 = SIMD2<Double>(p2.projected(on: u), p2.projected(on: v))
            // Ensure CCW in 2D for clipping.
            let cross2 = (q1.x - q0.x) * (q2.y - q0.y) - (q1.y - q0.y) * (q2.x - q0.x)
            if abs(cross2) <= 1e-16 { continue }
            if cross2 < 0 { swap(&q1, &q2) }
            let loU = min(q0.x, min(q1.x, q2.x))
            let hiU = max(q0.x, max(q1.x, q2.x))
            let loV = min(q0.y, min(q1.y, q2.y))
            let hiV = max(q0.y, max(q1.y, q2.y))
            minU = min(minU, loU); maxU = max(maxU, hiU)
            minV = min(minV, loV); maxV = max(maxV, hiV)
            sumD += p0.projected(on: n) + p1.projected(on: n) + p2.projected(on: n)
            count += 3.0
            out.append(Tri2D(a: q0, b: q1, c: q2, minU: loU, maxU: hiU, minV: loV, maxV: hiV))
        }
        return ProjectedSet(tris: out, minU: minU, maxU: maxU, minV: minV, maxV: maxV, meanD: count > 0 ? sumD / count : 0)
    }

    private static func overlap2D(_ listA: [Tri2D], _ listB: [Tri2D]) -> (Double, SIMD2<Double>) {
        var totalArea = 0.0
        var weighted = SIMD2<Double>.zero
        var poly: [SIMD2<Double>] = []
        var scratch: [SIMD2<Double>] = []
        for ta in listA {
            for tb in listB {
                if ta.maxU < tb.minU || tb.maxU < ta.minU || ta.maxV < tb.minV || tb.maxV < ta.minV { continue }
                poly.removeAll(keepingCapacity: true)
                poly.append(ta.a); poly.append(ta.b); poly.append(ta.c)
                let edges = [(tb.a, tb.b), (tb.b, tb.c), (tb.c, tb.a)]
                for (e0, e1) in edges {
                    scratch.removeAll(keepingCapacity: true)
                    let m = poly.count
                    if m < 3 { break }
                    let ex = e1.x - e0.x
                    let ey = e1.y - e0.y
                    for k in 0..<m {
                        let p = poly[k]
                        let q = poly[(k + 1) % m]
                        let dp = ex * (p.y - e0.y) - ey * (p.x - e0.x)
                        let dq = ex * (q.y - e0.y) - ey * (q.x - e0.x)
                        if dp >= 0 { scratch.append(p) }
                        if (dp < 0 && dq > 0) || (dp > 0 && dq < 0) {
                            let t = dp / (dp - dq)
                            scratch.append(SIMD2<Double>(p.x + (q.x - p.x) * t, p.y + (q.y - p.y) * t))
                        }
                    }
                    swap(&poly, &scratch)
                }
                guard poly.count >= 3 else { continue }
                let o = poly[0]
                for k in 1..<(poly.count - 1) {
                    let p = poly[k]
                    let q = poly[k + 1]
                    let area = 0.5 * abs((p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x))
                    totalArea += area
                    weighted += (o + p + q) * (area / 3.0)
                }
            }
        }
        return (totalArea, totalArea > 0 ? weighted / totalArea : .zero)
    }

    private static func normalizeSafe(_ v: D3) -> D3 {
        let len = v.norm
        return len > 0 ? v / len : D3(0, 1, 0)
    }

    // MARK: - Deterministic Triangle BVH (Point-in-Mesh)

    private struct BVHTriangle: Sendable {
        let a, b, c: D3
        let low, high, centroid: D3

        init(a: D3, b: D3, c: D3) {
            self.a = a
            self.b = b
            self.c = c
            self.low = pointwiseMin(a, pointwiseMin(b, c))
            self.high = pointwiseMax(a, pointwiseMax(b, c))
            self.centroid = (a + b + c) * (1.0 / 3.0)
        }
    }

    private struct TriangleBVH: Sendable {
        private struct Node: Sendable {
            let low, high: D3
            let left: Int
            let right: Int
            let start: Int
            let count: Int
        }

        private let triangles: [BVHTriangle]
        private var order: [Int] = []
        private var nodes: [Node] = []

        private static let rays: [D3] = [
            D3(1.0, 0.3713, 0.618),
            D3(-0.5412, 1.0, 0.2887),
            D3(0.4472, -0.6325, 1.0)
        ]

        init(triangles: [BVHTriangle]) {
            self.triangles = triangles
            self.order = Array(0..<triangles.count)
            if !triangles.isEmpty {
                nodes.reserveCapacity(triangles.count * 2)
                _ = build(start: 0, count: triangles.count)
            }
        }

        private mutating func build(start: Int, count: Int) -> Int {
            var low = triangles[order[start]].low
            var high = triangles[order[start]].high
            var cLow = triangles[order[start]].centroid
            var cHigh = cLow
            for k in (start + 1)..<(start + count) {
                let tri = triangles[order[k]]
                low = pointwiseMin(low, tri.low)
                high = pointwiseMax(high, tri.high)
                cLow = pointwiseMin(cLow, tri.centroid)
                cHigh = pointwiseMax(cHigh, tri.centroid)
            }
            let nodeIdx = nodes.count
            if count <= 8 {
                nodes.append(Node(low: low, high: high, left: -1, right: -1, start: start, count: count))
                return nodeIdx
            }
            let extent = cHigh - cLow
            let axis = extent.x >= extent.y && extent.x >= extent.z ? 0 : (extent.y >= extent.z ? 1 : 2)
            let mid = start + count / 2
            var slice = Array(order[start..<(start + count)])
            slice.sort { a, b in
                let ca = triangles[a].centroid[axis]
                let cb = triangles[b].centroid[axis]
                if ca != cb { return ca < cb }
                return a < b
            }
            for k in 0..<count { order[start + k] = slice[k] }
            nodes.append(Node(low: low, high: high, left: -1, right: -1, start: 0, count: 0))
            let left = build(start: start, count: mid - start)
            let right = build(start: mid, count: start + count - mid)
            nodes[nodeIdx] = Node(low: low, high: high, left: left, right: right, start: 0, count: 0)
            return nodeIdx
        }

        func contains(_ point: D3) -> Bool {
            guard !nodes.isEmpty else { return false }
            let root = nodes[0]
            if point.x < root.low.x || point.x > root.high.x ||
                point.y < root.low.y || point.y > root.high.y ||
                point.z < root.low.z || point.z > root.high.z {
                return false
            }
            var votes = 0
            for ray in Self.rays {
                let crossings = countCrossings(origin: point, dir: ray)
                votes += crossings & 1
            }
            return votes >= 2
        }

        private func countCrossings(origin: D3, dir: D3) -> Int {
            let inv = D3(
                dir.x != 0 ? 1.0 / dir.x : 1e30,
                dir.y != 0 ? 1.0 / dir.y : 1e30,
                dir.z != 0 ? 1.0 / dir.z : 1e30
            )
            var stack: [Int] = [0]
            var crossings = 0
            while let idx = stack.popLast() {
                let node = nodes[idx]
                if !rayHitsBox(origin: origin, invDir: inv, low: node.low, high: node.high) { continue }
                if node.count > 0 {
                    for k in node.start..<(node.start + node.count) {
                        let tri = triangles[order[k]]
                        let e1 = tri.b - tri.a
                        let e2 = tri.c - tri.a
                        let p = dir.crossed(with: e2)
                        let det = e1.projected(on: p)
                        if abs(det) <= 1e-18 { continue }
                        let invDet = 1.0 / det
                        let s = origin - tri.a
                        let u = s.projected(on: p) * invDet
                        if u < 0.0 || u > 1.0 { continue }
                        let q = s.crossed(with: e1)
                        let v = dir.projected(on: q) * invDet
                        if v < 0.0 || u + v > 1.0 { continue }
                        let t = e2.projected(on: q) * invDet
                        if t > 0.0 { crossings += 1 }
                    }
                } else {
                    stack.append(node.left)
                    stack.append(node.right)
                }
            }
            return crossings
        }

        private func rayHitsBox(origin: D3, invDir: D3, low: D3, high: D3) -> Bool {
            let tx1 = (low.x - origin.x) * invDir.x
            let tx2 = (high.x - origin.x) * invDir.x
            var tmin = min(tx1, tx2)
            var tmax = max(tx1, tx2)

            let ty1 = (low.y - origin.y) * invDir.y
            let ty2 = (high.y - origin.y) * invDir.y
            tmin = max(tmin, min(ty1, ty2))
            tmax = min(tmax, max(ty1, ty2))

            let tz1 = (low.z - origin.z) * invDir.z
            let tz2 = (high.z - origin.z) * invDir.z
            tmin = max(tmin, min(tz1, tz2))
            tmax = min(tmax, max(tz1, tz2))

            return tmax >= max(0.0, tmin)
        }
    }
}
