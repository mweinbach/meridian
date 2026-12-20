import Foundation

/// Triangle adjacency welded by exact position (so UV seams and hard edges stay
/// joined) and unit geometric triangle normals. Built lazily on the first
/// `paintThrough` dab and reused across strokes on the same surface.
final class PaintAdjacency: Sendable {
    let normals: [V3]
    /// Compressed-row offsets into `neighbors`, one entry per triangle plus a sentinel.
    let offsets: [Int32]
    /// Adjacent triangle indices in ascending order per row.
    let neighbors: [Int32]
    let diagonal: Float
    let maxCoord: Float

    init(_ surface: PaintSurface) {
        let positions = surface.positions
        let triangles = surface.triangles
        let triCount = triangles.count
        var low = positions.first ?? .zero, high = low
        var ids: [SIMD3<UInt32>: Int32] = [:]
        ids.reserveCapacity(positions.count)
        var welded = [Int32](repeating: 0, count: positions.count)
        var nextId: Int32 = 0
        for (i, p) in positions.enumerated() {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
            let z = p + V3.zero
            let key = SIMD3(z.x.bitPattern, z.y.bitPattern, z.z.bitPattern)
            if let id = ids[key] {
                welded[i] = id
            } else {
                ids[key] = nextId
                welded[i] = nextId
                nextId += 1
            }
        }
        diagonal = length(high - low)
        maxCoord = max(abs(low.x), abs(low.y), abs(low.z), abs(high.x), abs(high.y), abs(high.z))

        var normals = [V3](repeating: .zero, count: triCount)
        var edgeEntries: [SIMD2<UInt64>] = []
        edgeEntries.reserveCapacity(triCount * 3)
        for (t, c) in triangles.enumerated() {
            let a = D3(positions[Int(c.x)]), b = D3(positions[Int(c.y)]), d = D3(positions[Int(c.z)])
            let u = b - a, v = d - a
            let n = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            let l = (n * n).sum().squareRoot()
            normals[t] = l > 0 ? V3(n / l) : .zero
            let v0 = welded[Int(c.x)], v1 = welded[Int(c.y)], v2 = welded[Int(c.z)]
            if v0 != v1 {
                edgeEntries.append(SIMD2(UInt64(UInt32(min(v0, v1))) << 32 | UInt64(UInt32(max(v0, v1))), UInt64(t)))
            }
            if v1 != v2 {
                edgeEntries.append(SIMD2(UInt64(UInt32(min(v1, v2))) << 32 | UInt64(UInt32(max(v1, v2))), UInt64(t)))
            }
            if v2 != v0 {
                edgeEntries.append(SIMD2(UInt64(UInt32(min(v2, v0))) << 32 | UInt64(UInt32(max(v2, v0))), UInt64(t)))
            }
        }
        // Sort by undirected edge key then triangle index so adjacency never depends on hashing.
        edgeEntries.sort { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        var counts = [Int32](repeating: 0, count: triCount)
        var start = 0
        while start < edgeEntries.count {
            var end = start + 1
            while end < edgeEntries.count && edgeEntries[end].x == edgeEntries[start].x { end += 1 }
            let degree = end - start
            if degree >= 2 {
                for i in start..<end { counts[Int(edgeEntries[i].y)] += Int32(degree - 1) }
            }
            start = end
        }
        var offsets = [Int32](repeating: 0, count: triCount + 1)
        for t in 0..<triCount { offsets[t + 1] = offsets[t] + counts[t] }
        var raw = [Int32](repeating: -1, count: Int(offsets[triCount]))
        var cursor = Array(offsets.prefix(triCount))
        start = 0
        while start < edgeEntries.count {
            var end = start + 1
            while end < edgeEntries.count && edgeEntries[end].x == edgeEntries[start].x { end += 1 }
            if end - start >= 2 {
                for i in start..<end {
                    let ti = Int(edgeEntries[i].y)
                    for j in start..<end where j != i {
                        raw[Int(cursor[ti])] = Int32(edgeEntries[j].y)
                        cursor[ti] += 1
                    }
                }
            }
            start = end
        }
        // Sort and deduplicate each row into compact CSR storage.
        var neighbors: [Int32] = []
        neighbors.reserveCapacity(raw.count)
        var compactOffsets = [Int32](repeating: 0, count: triCount + 1)
        for t in 0..<triCount {
            let lo = Int(offsets[t]), hi = Int(offsets[t + 1])
            if hi - lo > 1 { raw[lo..<hi].sort() }
            var prev: Int32 = -1
            for k in lo..<hi {
                let nb = raw[k]
                if nb != prev && nb != Int32(t) {
                    neighbors.append(nb)
                    prev = nb
                }
            }
            compactOffsets[t + 1] = Int32(neighbors.count)
        }
        self.normals = normals
        self.offsets = compactOffsets
        self.neighbors = neighbors
    }

    /// Stamps every triangle reachable from the dab's front-facing hit triangle across
    /// welded edges while staying front-facing (`dot(n, normal) > facingMin`) and within
    /// `radius` of `center`. Returns true if at least one triangle was stamped.
    func stampFrontPatch(center: V3, normal: V3, radius: Float, facingMin: Float,
                         tree: SurfaceTree, surface: PaintSurface,
                         stamp: inout [UInt32], mark: UInt32, queue: inout [Int32]) -> Bool {
        let positions = surface.positions, triangles = surface.triangles
        let radius2 = radius * radius
        var seed = -1
        if let hit = tree.closest(to: center), dot(normals[hit.triangle], normal) > facingMin {
            seed = hit.triangle
        } else {
            var best = radius
            for t in tree.triangles(within: radius, of: center) where dot(normals[t], normal) > facingMin {
                let c = triangles[t]
                let d = TriangleGrid.closest(center, positions[Int(c.x)], positions[Int(c.y)],
                                             positions[Int(c.z)]).distance
                if d < best || (d == best && (seed < 0 || t < seed)) {
                    best = d
                    seed = t
                }
            }
        }
        guard seed >= 0 else { return false }
        queue.removeAll(keepingCapacity: true)
        queue.append(Int32(seed))
        stamp[seed] = mark
        let lx = center.x - radius, ly = center.y - radius, lz = center.z - radius
        let hx = center.x + radius, hy = center.y + radius, hz = center.z + radius
        var head = 0
        while head < queue.count {
            let t = Int(queue[head])
            head += 1
            let lo = Int(offsets[t]), hi = Int(offsets[t + 1])
            for k in lo..<hi {
                let nb = neighbors[k]
                let ni = Int(nb)
                if stamp[ni] == mark { continue }
                guard dot(normals[ni], normal) > facingMin else { continue }
                let c = triangles[ni]
                let a = positions[Int(c.x)], b = positions[Int(c.y)], d = positions[Int(c.z)]
                let da = a - center, db = b - center, dc = d - center
                if dot(da, da) > radius2 && dot(db, db) > radius2 && dot(dc, dc) > radius2 {
                    if max(a.x, max(b.x, d.x)) < lx || min(a.x, min(b.x, d.x)) > hx ||
                       max(a.y, max(b.y, d.y)) < ly || min(a.y, min(b.y, d.y)) > hy ||
                       max(a.z, max(b.z, d.z)) < lz || min(a.z, min(b.z, d.z)) > hz { continue }
                    guard TriangleGrid.closest(center, a, b, d).distance <= radius else { continue }
                }
                stamp[ni] = mark
                queue.append(nb)
            }
        }
        return true
    }
}

/// One candidate triangle projected into a dab's orthonormal `(u, v, along)` frame,
/// where `along = -dot(p - center, normal)` increases behind the dab plane.
struct ProjectedDabTriangle: Sendable {
    let ax, ay, az: Float
    let bx, by, bz: Float
    let cx, cy, cz: Float
    let minZ: Float
    let maxZ: Float
    let triangle: Int32
    var x0, x1, y0, y1: UInt8
    let isFront: Bool
}

/// Read-only view of a prepared `paintThrough` dab for the parallel tile loop.
/// Backed by `PaintThroughScratch` storage kept alive for the synchronous duration of the dab.
struct PaintThroughView: @unchecked Sendable {
    static let facingMin: Float = 0.01
    /// Opposing-normal fade range for back-facing exit surfaces: 0 at ~63 degrees, 1 at ~57 degrees.
    static let backFadeLow: Float = 0.46
    static let backFadeLow2: Float = backFadeLow * backFadeLow
    static let backFadeSpan: Float = 0.09

    let center: V3
    let normal: V3
    let uAxis: V3
    let vAxis: V3
    let radius: Float
    let radius2: Float
    let pad: Float
    let limit: Float
    let epsilon: Float
    let gridSide: Int
    let invCell: Float
    /// Generation base (multiple of 4): +1 front (may be occluded), +2 front (unoccluded), +3 back candidate.
    let gen: UInt32
    let triState: UnsafePointer<UInt32>
    let triangles: UnsafePointer<ProjectedDabTriangle>
    let cellOffsets: UnsafePointer<Int32>
    let cellItems: UnsafePointer<Int32>

    /// Returns 0 when triangle `tri` cannot be hit by this dab, 1 for front-possibly-occluded,
    /// 2 for provably unoccluded front, and 3 for candidate back-facing exit.
    @inline(__always) func kind(of tri: Int) -> UInt32 {
        let s = triState[tri]
        return s > gen ? s - gen : 0
    }

    /// Watertight 2D point-in-triangle depth along `+along`, or nil when outside or edge-on.
    @inline(__always)
    private static func intersectZ(_ pt: ProjectedDabTriangle, _ px: Float, _ py: Float) -> Float? {
        let ax = pt.ax - px, ay = pt.ay - py
        let bx = pt.bx - px, by = pt.by - py
        let cx = pt.cx - px, cy = pt.cy - py
        var u = bx * cy - by * cx
        var v = cx * ay - cy * ax
        var w = ax * by - ay * bx
        if u == 0 || v == 0 || w == 0 {
            u = Float(Double(bx) * Double(cy) - Double(by) * Double(cx))
            v = Float(Double(cx) * Double(ay) - Double(cy) * Double(ax))
            w = Float(Double(ax) * Double(by) - Double(ay) * Double(bx))
        }
        if (u < 0 || v < 0 || w < 0) && (u > 0 || v > 0 || w > 0) { return nil }
        let sum = u + v + w
        guard sum != 0 else { return nil }
        let z = (u * pt.az + v * pt.bz + w * pt.cz) / sum
        return z.isFinite ? z : nil
    }

    /// Falloff distance for a texel on a provably unoccluded front-patch triangle.
    @inline(__always)
    func evaluateFrontClear(at p: V3) -> Float? {
        let q = p - center
        let d2 = dot(q, q)
        guard d2 < radius2, -dot(q, normal) <= limit else { return nil }
        return d2.squareRoot()
    }

    /// Falloff distance for a texel on a front-patch triangle that may be occluded.
    func evaluateFront(at p: V3, triangle tri: Int) -> Float? {
        let q = p - center
        let d2 = dot(q, q)
        guard d2 < radius2 else { return nil }
        let along = -dot(q, normal)
        guard along <= limit else { return nil }
        let cutoff = along - epsilon
        if cutoff >= -pad {
            let px = dot(q, uAxis), py = dot(q, vAxis)
            let cx = min(gridSide - 1, max(0, Int((px + radius) * invCell)))
            let cy = min(gridSide - 1, max(0, Int((py + radius) * invCell)))
            let cell = cy * gridSide + cx
            let lo = Int(cellOffsets[cell]), hi = Int(cellOffsets[cell + 1])
            let tri32 = Int32(tri)
            // Cell items are sorted by (minZ, triangle) ascending, so we stop at the first item >= cutoff.
            for k in lo..<hi {
                let pt = triangles[Int(cellItems[k])]
                if pt.minZ >= cutoff { break }
                if pt.triangle == tri32 { continue }
                if let z = Self.intersectZ(pt, px, py), z >= -pad, z < cutoff { return nil }
            }
        }
        return d2.squareRoot()
    }

    /// Quick axial/radial check before reading and normalizing a back-facing texel's normal.
    @inline(__always)
    func backCoords(at p: V3) -> (px: Float, py: Float, r2xy: Float, along: Float)? {
        let q = p - center
        let along = -dot(q, normal)
        guard along <= limit, along - epsilon >= -pad else { return nil }
        let px = dot(q, uAxis), py = dot(q, vAxis)
        let r2xy = px * px + py * py
        guard r2xy < radius2 else { return nil }
        if along < 0, r2xy + along * along >= radius2 { return nil }
        return (px, py, r2xy, along)
    }

    /// Falloff distance and directional fade for a candidate back-facing exit texel.
    func evaluateBack(px: Float, py: Float, r2xy: Float, along: Float,
                      rawNormal n: V3, triangle tri: Int) -> (distance: Float, scale: Float)? {
        let dn = dot(n, normal)
        let nl2 = dot(n, n)
        let negCos: Float
        if nl2 > 1e-24 {
            guard dn < 0, dn * dn > Self.backFadeLow2 * nl2 else { return nil }
            negCos = -dn / nl2.squareRoot()
        } else {
            negCos = -normal.y
            guard negCos > Self.backFadeLow else { return nil }
        }
        let backFade = saturate((negCos - Self.backFadeLow) / Self.backFadeSpan)
        guard backFade > 0 else { return nil }

        let cutoff = along - epsilon
        let tri32 = Int32(tri)
        let cx = min(gridSide - 1, max(0, Int((px + radius) * invCell)))
        let cy = min(gridSide - 1, max(0, Int((py + radius) * invCell)))
        let cell = cy * gridSide + cx
        let lo = Int(cellOffsets[cell]), hi = Int(cellOffsets[cell + 1])

        // Track the earliest and latest intersection strictly before `p`.
        // `p` is the first exit of the entered part iff the earliest hit is in `front`
        // within the brush sphere and no later hit lies strictly past `entryZ + epsilon`.
        // Cell items are sorted by (minZ, triangle) ascending, enabling early exits.
        var hasEntry = false, entryZ: Float = .infinity, entryTri: Int32 = -1, entryIsFront = false
        var farZ: Float = -.infinity
        for k in lo..<hi {
            let pt = triangles[Int(cellItems[k])]
            if pt.minZ >= cutoff { break }
            if hasEntry && !entryIsFront && pt.minZ > entryZ + epsilon { return nil }
            if pt.triangle == tri32 { continue }
            guard let z = Self.intersectZ(pt, px, py), z >= -pad, z < cutoff else { continue }
            if z > farZ { farZ = z }
            if !hasEntry || z < entryZ - epsilon {
                hasEntry = true
                entryZ = z
                entryTri = pt.triangle
                entryIsFront = pt.isFront
            } else if z <= entryZ + epsilon {
                if z < entryZ || (z == entryZ && pt.triangle < entryTri) {
                    entryZ = z
                    entryTri = pt.triangle
                }
                entryIsFront = entryIsFront || pt.isFront
            }
            if farZ > entryZ + epsilon { return nil }
        }
        guard hasEntry, entryIsFront, along - entryZ <= limit else { return nil }
        let entryDist2 = r2xy + entryZ * entryZ
        guard entryDist2 < radius2 else { return nil }
        return (entryDist2.squareRoot(), backFade)
    }

    /// Combined evaluation used by secondary tools (`blur`, `smudge`, `clone`).
    @inline(__always)
    func evaluate(at p: V3, normal n: V3, triangle tri: Int) -> (distance: Float, scale: Float)? {
        switch kind(of: tri) {
        case 2: return evaluateFrontClear(at: p).map { ($0, 1) }
        case 1: return evaluateFront(at: p, triangle: tri).map { ($0, 1) }
        case 3:
            guard let c = backCoords(at: p) else { return nil }
            return evaluateBack(px: c.px, py: c.py, r2xy: c.r2xy, along: c.along, rawNormal: n, triangle: tri)
        default: return nil
        }
    }
}

/// Reusable scratch storage for preparing `PaintThroughView` instances across dabs
/// of a stroke without per-dab heap allocations or `Set` hashing.
final class PaintThroughScratch {
    private var triState: [UInt32] = []
    private var generation: UInt32 = 0
    private var queue: [Int32] = []
    private var candidateIds: [Int32] = []
    private var projected: [ProjectedDabTriangle] = []
    private var counts: [Int32] = []
    private var cellOffsets: [Int32] = []
    private var cellItems: [Int32] = []
    private var cellHasFront: [Bool] = []
    private var cursor: [Int32] = []

    /// Prepared dab metadata read by `withView`.
    private var center: V3 = .zero
    private var normal: V3 = .zero
    private var uAxis: V3 = .zero
    private var vAxis: V3 = .zero
    private var radius: Float = 0
    private var pad: Float = 0
    private var limit: Float = 0
    private var epsilon: Float = 0
    private var gridSide: Int = 0
    private var invCell: Float = 0

    /// Tight conservative bounding sphere covering all active projected triangles.
    private(set) var reachCenter: V3 = .zero
    private(set) var reachRadius: Float = 0

    /// Prepares the 2D dab grid for one `paintThrough` dab. Returns false when no
    /// front-facing patch lies under the dab.
    func prepare(center: V3, normal: V3, radius: Float, limit: Float, span: Float,
                 adjacency: PaintAdjacency, tree: SurfaceTree, surface: PaintSurface) -> Bool {
        let triCount = surface.triangles.count
        guard triCount > 0 else { return false }
        if triState.count != triCount {
            triState = [UInt32](repeating: 0, count: triCount)
            generation = 4
        } else if generation >= UInt32.max - 8 {
            triState.withUnsafeMutableBytes { _ = $0.initializeMemory(as: UInt32.self, repeating: 0) }
            generation = 4
        } else {
            generation += 4
        }
        let gen = generation
        let genFront = gen + 1
        let genFrontClear = gen + 2
        let genBack = gen + 3

        let ref = abs(normal.y) < 0.9 ? V3(0, 1, 0) : V3(0, 0, -1)
        let uAxis = normalized(cross(ref, normal))
        let vAxis = cross(normal, uAxis)
        let epsilon = max(1e-5 * adjacency.diagonal, 1e-6 * adjacency.maxCoord, 1e-12)
        let pad = max(radius * 1.01, radius + epsilon * 4)

        guard adjacency.stampFrontPatch(center: center, normal: normal, radius: radius,
                                        facingMin: PaintThroughView.facingMin, tree: tree, surface: surface,
                                        stamp: &triState, mark: genFront, queue: &queue) else {
            return false
        }

        let halfAxial = Double(span + pad) * 0.5
        let cylCenter = center - normal * Float(Double(span - pad) * 0.5)
        let cylRadius = Float((Double(radius) * Double(radius) + halfAxial * halfAxial).squareRoot())
        let queryRadius = cylRadius * 1.001
        var reachLimit2 = queryRadius * queryRadius
        candidateIds.removeAll(keepingCapacity: true)
        tree.tree.visit(near: cylCenter, limit: &reachLimit2) { t, _ in
            self.candidateIds.append(Int32(t))
        }

        projected.removeAll(keepingCapacity: true)
        if projected.capacity < candidateIds.count { projected.reserveCapacity(candidateIds.count) }
        let positions = surface.positions, vNormals = surface.normals
        let tris = surface.triangles, fNormals = adjacency.normals
        for t32 in candidateIds {
            let t = Int(t32), c = tris[t]
            let wa = positions[Int(c.x)], wb = positions[Int(c.y)], wc = positions[Int(c.z)]
            let pa = wa - center, pb = wb - center, pc = wc - center
            let az = -dot(pa, normal), bz = -dot(pb, normal), cz = -dot(pc, normal)
            let minZ = min(az, min(bz, cz)), maxZ = max(az, max(bz, cz))
            if maxZ < -pad || minZ > limit { continue }
            let ax = dot(pa, uAxis), bx = dot(pb, uAxis), cx = dot(pc, uAxis)
            if max(ax, max(bx, cx)) < -radius || min(ax, min(bx, cx)) > radius { continue }
            let ay = dot(pa, vAxis), by = dot(pb, vAxis), cy = dot(pc, vAxis)
            if max(ay, max(by, cy)) < -radius || min(ay, min(by, cy)) > radius { continue }
            let isFront = triState[t] == genFront
            if !isFront && dot(fNormals[t], normal) < -PaintThroughView.facingMin {
                // Skip marking back triangles whose smooth normals can never exceed `backFadeLow`.
                let n0 = vNormals[Int(c.x)], n1 = vNormals[Int(c.y)], n2 = vNormals[Int(c.z)]
                let maxNeg = max(-dot(n0, normal), max(-dot(n1, normal), -dot(n2, normal)))
                let minLen2 = min(dot(n0, n0), min(dot(n1, n1), min(dot(n2, n2),
                                  min(dot(n0, n1), min(dot(n0, n2), dot(n1, n2))))))
                if minLen2 <= 1e-24 || (maxNeg > 0 && maxNeg * maxNeg > PaintThroughView.backFadeLow2 * minLen2) {
                    triState[t] = genBack
                }
            }
            projected.append(ProjectedDabTriangle(
                ax: ax, ay: ay, az: az, bx: bx, by: by, bz: bz, cx: cx, cy: cy, cz: cz,
                minZ: minZ, maxZ: maxZ, triangle: t32, x0: 0, x1: 0, y0: 0, y1: 0, isFront: isFront
            ))
        }
        guard !projected.isEmpty else { return false }
        // Sort by (minZ, triangle) ascending so every cell is front-to-back and deterministic.
        projected.sort { $0.minZ != $1.minZ ? $0.minZ < $1.minZ : $0.triangle < $1.triangle }

        let side = projected.count > 128 ? 32 : (projected.count > 32 ? 16 : 8)
        let cellCount = side * side
        let invCell = Float(side) / (2 * radius)
        let margin = 1e-4 * radius
        let maxIdx = Float(side - 1)
        counts.removeAll(keepingCapacity: true)
        counts.append(contentsOf: repeatElement(Int32(0), count: cellCount))
        cellHasFront.removeAll(keepingCapacity: true)
        cellHasFront.append(contentsOf: repeatElement(false, count: cellCount))
        for i in 0..<projected.count {
            let pt = projected[i]
            let x0 = Int(min(maxIdx, max(0, (min(pt.ax, min(pt.bx, pt.cx)) - margin + radius) * invCell)))
            let x1 = max(x0, Int(min(maxIdx, max(0, (max(pt.ax, max(pt.bx, pt.cx)) + margin + radius) * invCell))))
            let y0 = Int(min(maxIdx, max(0, (min(pt.ay, min(pt.by, pt.cy)) - margin + radius) * invCell)))
            let y1 = max(y0, Int(min(maxIdx, max(0, (max(pt.ay, max(pt.by, pt.cy)) + margin + radius) * invCell))))
            projected[i].x0 = UInt8(x0)
            projected[i].x1 = UInt8(x1)
            projected[i].y0 = UInt8(y0)
            projected[i].y1 = UInt8(y1)
            let isFront = pt.isFront
            for y in y0...y1 {
                let row = y * side
                for x in x0...x1 {
                    let c = row + x
                    counts[c] += 1
                    if isFront { cellHasFront[c] = true }
                }
            }
        }
        cellOffsets.removeAll(keepingCapacity: true)
        if cellOffsets.capacity < cellCount + 1 { cellOffsets.reserveCapacity(cellCount + 1) }
        cellOffsets.append(0)
        var running: Int32 = 0
        for i in 0..<cellCount {
            running += counts[i]
            cellOffsets.append(running)
        }
        let totalItems = Int(running)
        cellItems.removeAll(keepingCapacity: true)
        cellItems.append(contentsOf: repeatElement(Int32(0), count: totalItems))
        cursor.removeAll(keepingCapacity: true)
        cursor.append(contentsOf: cellOffsets.prefix(cellCount))
        for i in 0..<projected.count {
            let pt = projected[i]
            let id = Int32(i)
            for y in Int(pt.y0)...Int(pt.y1) {
                let row = y * side
                for x in Int(pt.x0)...Int(pt.x1) {
                    let c = row + x
                    cellItems[Int(cursor[c])] = id
                    cursor[c] += 1
                }
            }
        }

        // Upgrade front-patch triangles that lie weakly in front of every overlapping triangle,
        // and drop back-facing triangles that share no cell with a closer front-patch triangle.
        var pLowX = Float.infinity, pLowY = Float.infinity, pLowZ = Float.infinity
        var pHighX = -Float.infinity, pHighY = -Float.infinity, pHighZ = -Float.infinity
        for pt in projected {
            let t = Int(pt.triangle)
            if pt.isFront {
                let nPt = fNormals[t]
                let cPt = tris[t]
                let aPt = positions[Int(cPt.x)]
                let planeThresh = 0.25 * epsilon * dot(nPt, normal)
                let ptMinX = min(pt.ax, min(pt.bx, pt.cx)), ptMaxX = max(pt.ax, max(pt.bx, pt.cx))
                let ptMinY = min(pt.ay, min(pt.by, pt.cy)), ptMaxY = max(pt.ay, max(pt.by, pt.cy))
                var occluded = false
                outerFront: for y in Int(pt.y0)...Int(pt.y1) {
                    let row = y * side
                    for x in Int(pt.x0)...Int(pt.x1) {
                        let lo = Int(cellOffsets[row + x]), hi = Int(cellOffsets[row + x + 1])
                        if hi - lo <= 1 { continue }
                        for k in lo..<hi {
                            let other = projected[Int(cellItems[k])]
                            if other.minZ >= pt.maxZ { break }
                            if other.triangle == pt.triangle { continue }
                            if max(other.ax, max(other.bx, other.cx)) < ptMinX ||
                               min(other.ax, min(other.bx, other.cx)) > ptMaxX ||
                               max(other.ay, max(other.by, other.cy)) < ptMinY ||
                               min(other.ay, min(other.by, other.cy)) > ptMaxY { continue }
                            let co = tris[Int(other.triangle)]
                            if dot(positions[Int(co.x)] - aPt, nPt) > planeThresh ||
                               dot(positions[Int(co.y)] - aPt, nPt) > planeThresh ||
                               dot(positions[Int(co.z)] - aPt, nPt) > planeThresh {
                                occluded = true
                                break outerFront
                            }
                        }
                    }
                }
                if !occluded { triState[t] = genFrontClear }
            } else if triState[t] == genBack {
                let ptMinX = min(pt.ax, min(pt.bx, pt.cx)), ptMaxX = max(pt.ax, max(pt.bx, pt.cx))
                let ptMinY = min(pt.ay, min(pt.by, pt.cy)), ptMaxY = max(pt.ay, max(pt.by, pt.cy))
                var hasCloserFront = false
                outerBack: for y in Int(pt.y0)...Int(pt.y1) {
                    let row = y * side
                    for x in Int(pt.x0)...Int(pt.x1) {
                        let c = row + x
                        if !cellHasFront[c] { continue }
                        let lo = Int(cellOffsets[c]), hi = Int(cellOffsets[c + 1])
                        for k in lo..<hi {
                            let other = projected[Int(cellItems[k])]
                            if other.minZ >= pt.maxZ { break }
                            if !other.isFront { continue }
                            if max(other.ax, max(other.bx, other.cx)) < ptMinX ||
                               min(other.ax, min(other.bx, other.cx)) > ptMaxX ||
                               max(other.ay, max(other.by, other.cy)) < ptMinY ||
                               min(other.ay, min(other.by, other.cy)) > ptMaxY { continue }
                            hasCloserFront = true
                            break outerBack
                        }
                    }
                }
                if !hasCloserFront { triState[t] = 0; continue }
            } else {
                continue
            }
            let c = tris[t]
            let wa = positions[Int(c.x)], wb = positions[Int(c.y)], wc = positions[Int(c.z)]
            pLowX = min(pLowX, min(wa.x, min(wb.x, wc.x)))
            pLowY = min(pLowY, min(wa.y, min(wb.y, wc.y)))
            pLowZ = min(pLowZ, min(wa.z, min(wb.z, wc.z)))
            pHighX = max(pHighX, max(wa.x, max(wb.x, wc.x)))
            pHighY = max(pHighY, max(wa.y, max(wb.y, wc.y)))
            pHighZ = max(pHighZ, max(wa.z, max(wb.z, wc.z)))
        }
        guard pLowX.isFinite else { return false }

        let halfSpan = Double(span + radius) * 0.5
        let baseCenter = center - normal * Float(Double(span - radius) * 0.5)
        let baseRadius = Float((Double(radius) * Double(radius) + halfSpan * halfSpan).squareRoot())
        let pLow = V3(pLowX, pLowY, pLowZ), pHigh = V3(pHighX, pHighY, pHighZ)
        let boxCenter = (pLow + pHigh) * 0.5
        let boxRadius = length(pHigh - pLow) * 0.5 * 1.001
        if boxRadius < baseRadius {
            reachCenter = boxCenter
            reachRadius = boxRadius
        } else {
            reachCenter = baseCenter
            reachRadius = baseRadius
        }

        self.center = center
        self.normal = normal
        self.uAxis = uAxis
        self.vAxis = vAxis
        self.radius = radius
        self.pad = pad
        self.limit = limit
        self.epsilon = epsilon
        self.gridSide = side
        self.invCell = invCell
        return true
    }

    /// Invokes `body` with a read-only view backed by this scratch object's buffers.
    func withView<R>(_ body: (PaintThroughView) -> R) -> R {
        triState.withUnsafeBufferPointer { stateBuf in
            projected.withUnsafeBufferPointer { triBuf in
                cellOffsets.withUnsafeBufferPointer { offBuf in
                    cellItems.withUnsafeBufferPointer { itemBuf in
                        let view = PaintThroughView(
                            center: center, normal: normal, uAxis: uAxis, vAxis: vAxis,
                            radius: radius, radius2: radius * radius, pad: pad, limit: limit,
                            epsilon: epsilon, gridSide: gridSide, invCell: invCell, gen: generation,
                            triState: stateBuf.baseAddress!, triangles: triBuf.baseAddress!,
                            cellOffsets: offBuf.baseAddress!, cellItems: itemBuf.baseAddress!
                        )
                        return body(view)
                    }
                }
            }
        }
    }
}
