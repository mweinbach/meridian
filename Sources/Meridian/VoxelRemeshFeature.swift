import Foundation

/// Where a vertex goes when `sharpAngle` is set. Every crossing of a lattice
/// edge is the exact point where the edge meets the input, with that face's
/// normal. A quad crosses one lattice edge, so its corners all touch the face
/// that edge meets: a vertex whose crossings lie on two faces must sit on the
/// line they meet on, and one on three faces on their corner, or the quads
/// between them bend. Such a vertex may stand up to a voxel outside its own
/// cell, since a feature that runs across the lattice often crosses a cell's
/// edges without passing through the cell.
struct VoxelFeatureFit: Sendable {
    /// What a vertex was fitted to.
    enum Kind: UInt8, Sendable {
        /// One face: its crossings agree within the sharp angle.
        case face
        /// A feature line or corner, in its own cell.
        case placed
        /// A feature line, up to a voxel outside its cell.
        case reached
        /// A corner up to a voxel outside its cell, which one vertex keeps.
        case corner
        /// A feature that could not be placed, held at the nearest point of its cell.
        case held
    }

    var position: V3
    var kind: Kind
    /// The face's plane normal for a face vertex.
    var plane = V3.zero
    /// The feature line's direction for a line vertex.
    var line = V3.zero
    /// A corner inside its own cell, which other vertices near it give way to.
    var cornerInside = false
    /// For a corner outside its cell: the point and direction on an edge from
    /// the corner it takes instead when another vertex keeps the corner.
    var instead: (V3, V3)?

    /// Fit one cell from its crossings.
    static func fit(_ points: [V3], _ normals: [V3], _ count: Int, low: V3, cell h: Float, limit: Float) -> VoxelFeatureFit {
        let high = low + V3(repeating: h)
        var sum = V3.zero, normalSum = V3.zero
        var smallest: Float = 1
        for i in 0..<count {
            sum += points[i]
            normalSum += normals[i]
            for j in (i + 1)..<max(i + 1, count) { smallest = min(smallest, dot(normals[i], normals[j])) }
        }
        let mass = sum / Float(count)
        guard smallest < limit else { return VoxelFeatureFit(position: mass, kind: .face, plane: normalized(normalSum)) }
        var qef = FormQEF()
        for i in 0..<count { qef.add(points[i], normals[i]) }
        let (solution, rank, free) = qef.fit()
        let reach = h, e = 1e-3 * h
        /// The point at `t` along a line, kept within the cell, or failing that within a voxel of it.
        func place(_ anchor: V3, _ d: V3, _ t: Float) -> (V3, Bool)? {
            func interval(_ r: Float) -> (Float, Float)? {
                var t0 = -Float.infinity, t1 = Float.infinity
                for a in 0..<3 {
                    let lo = low[a] - r, hi = high[a] + r
                    if abs(d[a]) < 1e-9 {
                        if anchor[a] < lo || anchor[a] > hi { return nil }
                    } else {
                        let u = (lo - anchor[a]) / d[a], v = (hi - anchor[a]) / d[a]
                        t0 = max(t0, min(u, v))
                        t1 = min(t1, max(u, v))
                    }
                }
                return t0 <= t1 ? (t0, t1) : nil
            }
            // A tenth of a voxel in from where the line leaves the cell, so the next cell's vertex is not on top of it.
            if let (t0, t1) = interval(0) {
                let inset = min(0.1 * h, 0.5 * (t1 - t0))
                return (anchor + d * min(max(t, t0 + inset), t1 - inset), false)
            }
            if let (t0, t1) = interval(reach) { return (anchor + d * min(max(t, t0), t1), true) }
            return nil
        }
        let held = VoxelFeatureFit(position: pointwiseMin(pointwiseMax(solution, low), high), kind: .held)
        if rank == 2 {
            guard let (p, out) = place(solution, free, 0) else { return held }
            return VoxelFeatureFit(position: p, kind: out ? .reached : .placed, line: free)
        }
        guard rank == 3 else { return held }
        let lowE = low - V3(repeating: e), highE = high + V3(repeating: e)
        if all(solution .>= lowE) && all(solution .<= highE) {
            return VoxelFeatureFit(position: solution, kind: .placed, cornerInside: true)
        }
        guard all(solution .>= low - V3(repeating: reach)) && all(solution .<= high + V3(repeating: reach)) else { return held }
        // The edge from the corner that passes through or nearest the cell, should another vertex keep the corner.
        var planes: [V3] = []
        for i in 0..<count {
            if let k = planes.firstIndex(where: { dot(normalized($0), normals[i]) >= limit }) { planes[k] += normals[i] }
            else { planes.append(normals[i]) }
        }
        var best: (Float, V3, V3)?
        for i in 0..<planes.count {
            for j in (i + 1)..<planes.count {
                let c = cross(normalized(planes[i]), normalized(planes[j]))
                guard length(c) > 0.2 else { continue }
                let d = normalized(c)
                guard let (p, out) = place(solution, d, dot(mass - solution, d)) else { continue }
                let score = (out ? 1 : 0) + length(p - mass) / (4 * h)
                if best == nil || score < best!.0 { best = (score, p, d) }
            }
        }
        guard let best else { return VoxelFeatureFit(position: solution, kind: .reached) }
        return VoxelFeatureFit(position: solution, kind: .corner, instead: (best.1, best.2))
    }

    /// One vertex keeps each corner: one inside its own cell, else the one
    /// least far outside its cell, then the lowest index. The others move to
    /// their edge from the corner.
    static func settle(_ fits: inout [VoxelFeatureFit], centres: [V3], origin: V3, cell h: Float) {
        let candidates = fits.indices.filter { fits[$0].kind == .corner || fits[$0].cornerInside }
        guard candidates.contains(where: { fits[$0].kind == .corner }) else { return }
        func key(_ p: V3) -> SIMD3<Int32> {
            let l = (p - origin) / h
            return SIMD3(Int32(l.x.rounded(.down)), Int32(l.y.rounded(.down)), Int32(l.z.rounded(.down)))
        }
        func packed(_ c: SIMD3<Int32>) -> UInt64 {
            UInt64(UInt32(bitPattern: c.x &+ (1 << 20)) & 0x1F_FFFF) << 42 | UInt64(UInt32(bitPattern: c.y &+ (1 << 20)) & 0x1F_FFFF) << 21
                | UInt64(UInt32(bitPattern: c.z &+ (1 << 20)) & 0x1F_FFFF)
        }
        var keyed = candidates.map { (packed(key(fits[$0].position)), UInt32($0)) }
        radixSort(&keyed)
        func outside(_ v: Int) -> Float {
            let d = pointwiseMax(abs(fits[v].position - centres[v]) - V3(repeating: 0.5 * h), .zero)
            return max(d.x, d.y, d.z)
        }
        let before = fits
        for v in candidates where before[v].kind == .corner {
            let p = before[v].position, at = key(p)
            var loses = false
            for dz in Int32(-1)...1 { for dy in Int32(-1)...1 { for dx in Int32(-1)...1 where !loses {
                let k = packed(at &+ SIMD3(dx, dy, dz))
                var lo = 0, hi = keyed.count
                while lo < hi { let m = (lo + hi) / 2; if keyed[m].0 < k { lo = m + 1 } else { hi = m } }
                var i = lo
                while i < keyed.count && keyed[i].0 == k && !loses {
                    let u = Int(keyed[i].1)
                    i += 1
                    guard u != v, length(before[u].position - p) < 0.1 * h else { continue }
                    if before[u].cornerInside { loses = true }
                    else if before[u].kind == .corner {
                        let a = outside(u), b = outside(v)
                        loses = a < b || (a == b && u < v)
                    }
                }
            } } }
            if loses, let (q, d) = before[v].instead {
                fits[v].position = q
                fits[v].line = d
                fits[v].kind = .reached
            }
        }
    }
}

extension VoxelFinish {
    /// `folded`, except that a corner on a feature whose two sides run on
    /// along the line, a straight corner, is not a turn the wrong way. Three
    /// vertices in a row on a crease make such quads, and they are flat.
    static func foldedOnFeature(_ p: [V3], _ q: SIMD4<Int32>, axis: UInt8, feature: [Bool]) -> Bool {
        let v0 = p[Int(q.x)], v1 = p[Int(q.y)], v2 = p[Int(q.z)], v3 = p[Int(q.w)]
        let n = cross(v2 - v0, v3 - v1)
        guard (axis < 3 ? n[Int(axis % 3)] : -n[Int(axis % 3)]) > 0 else { return true }
        let vs = [v0, v1, v2, v3]
        var cs = [V3](repeating: .zero, count: 4), straight = [false, false, false, false]
        for i in 0..<4 {
            let a = vs[(i + 1) % 4] - vs[i], b = vs[(i + 3) % 4] - vs[i]
            cs[i] = cross(a, b)
            // Sides within about 10° of opposite.
            straight[i] = feature[Int(q[i])] && dot(a, b) < 0 && length(cs[i]) <= 0.17 * length(a) * length(b)
            if !(dot(cs[i], n) > 0) && !straight[i] { return true }
        }
        // A straight corner leaves one triangle of a split without area: compare the halves that have it.
        if !straight[1] && !straight[3] && !(dot(cs[1], cs[3]) > 0) { return true }
        if !straight[0] && !straight[2] && !(dot(cs[0], cs[2]) > 0) { return true }
        return false
    }

    /// The fold guard for a skin fitted to features. A folded quad's vertices
    /// step back toward where they were fitted, then along the surface toward
    /// the middle of their cells (a face vertex within its plane, a line vertex
    /// along its line), then to the middle of their cells, where the quads are
    /// the lattice's own squares, so this always ends. In a folded quad the
    /// vertices off features step first as far as the surface goes, then
    /// those on features as far as their lines go, then those off features
    /// up to a quarter voxel off the surface toward their cells' middles,
    /// and only then any. Returns which vertices moved.
    func unfoldFeatures(_ skin: inout VoxelSkin) -> [Bool] {
        let target = skin.positions, steps = 8
        let pinned = skin.feature.indices.map { skin.feature[$0] && skin.planes[$0] == .zero }
        var along = skin.fitted
        for v in along.indices {
            let c = skin.centres[v], f = skin.fitted[v]
            if skin.planes[v] != .zero {
                let n = skin.planes[v], half = V3(repeating: 0.5 * cell)
                along[v] = pointwiseMin(pointwiseMax(c - n * dot(c - f, n), c - half), c + half)
            } else if skin.lines[v] != .zero {
                let d = skin.lines[v]
                along[v] = f + d * dot(c - f, d)
            }
        }
        // How far toward the middle of its cell a vertex off features goes before those on features give way:
        // no more than a quarter voxel off the surface.
        let near = along.indices.map { v -> UInt8 in
            let off = length(skin.centres[v] - along[v])
            return UInt8(2 * steps) + UInt8(Float(steps) * min(1, off > 0 ? 0.25 * cell / off : 1))
        }
        var level = [UInt8](repeating: 0, count: target.count)
        var check = Array(skin.quads.indices)
        var around = [Int](repeating: 0, count: target.count + 1)
        for q in skin.quads { for i in 0..<4 { around[Int(q[i]) + 1] += 1 } }
        for v in 0..<target.count { around[v + 1] += around[v] }
        var fill = around, faces = [Int32](repeating: 0, count: around[target.count])
        for (f, q) in skin.quads.enumerated() { for i in 0..<4 { faces[fill[Int(q[i])]] = Int32(f); fill[Int(q[i])] += 1 } }
        let top = UInt8(3 * steps)
        while !check.isEmpty {
            let positions = skin.positions, quads = skin.quads, axes = skin.axes, list = check, feature = skin.feature
            let bad = formParallelMap((list.count + 4095) / 4096, threads: threads) { j -> [Int] in
                list[j * 4096..<min(list.count, (j + 1) * 4096)].filter {
                    Self.foldedOnFeature(positions, quads[$0], axis: axes[$0], feature: feature)
                }
            }.flatMap { $0 }
            guard !bad.isEmpty else { break }
            // A vertex steps once for each folded quad it is in: first those off features while they stay on the
            // surface, then those on features while they do, then those off features up to a quarter voxel off it,
            // then any.
            var listed = [Bool](repeating: false, count: target.count), moved: [Int32] = []
            let surface = UInt8(2 * steps)
            for f in bad {
                let q = quads[f]
                let off = (0..<4).filter { let v = Int(q[$0]); return skin.lines[v] == .zero && !pinned[v] }
                var pick = off.filter { level[Int(q[$0])] < surface }
                if pick.isEmpty { pick = (0..<4).filter { level[Int(q[$0])] < surface } }
                if pick.isEmpty { pick = off.filter { level[Int(q[$0])] < near[Int(q[$0])] } }
                if pick.isEmpty { pick = Array(0..<4) }
                for i in pick {
                    let v = Int(q[i])
                    guard level[v] < top else { continue }
                    level[v] += 1
                    if !listed[v] { listed[v] = true; moved.append(Int32(v)) }
                }
            }
            if axis != nil {
                for v in moved {
                    let m = Int(skin.mirror[Int(v)])
                    let most = max(level[Int(v)], level[m])
                    level[Int(v)] = most
                    level[m] = most
                    moved.append(Int32(m))
                }
            }
            guard !moved.isEmpty else { break }
            let s = Float(steps)
            for v in moved {
                let l = Float(level[Int(v)]), i = Int(v)
                skin.positions[i] = l <= s ? mix(target[i], skin.fitted[i], l / s)
                    : l <= 2 * s ? mix(skin.fitted[i], along[i], (l - s) / s) : mix(along[i], skin.centres[i], (l - 2 * s) / s)
            }
            symmetrize(&skin.positions, skin)
            var next: [Int] = []
            for v in moved { for k in around[Int(v)]..<around[Int(v) + 1] { next.append(Int(faces[k])) } }
            next.sort()
            check = []
            for f in next where check.last != f { check.append(f) }
        }
        return level.map { $0 > 0 }
    }

    /// Even the quads along feature lines. Dual contouring leaves one vertex
    /// where a line crosses each cell, so vertices bunch where the line clips
    /// a cell's corner. In four rounds each vertex on a line slides along the
    /// line halfway toward the middle of its two neighbours on it, staying
    /// within a voxel of its cell, and each face vertex beside one line slides
    /// within its face, parallel to the line, halfway toward the middle of its
    /// two neighbours beside the same line, staying in its cell and on the
    /// input. A vertex next to a corner, or beside two lines, stays.
    /// Corners and vertices the fold guard moved stay. A move under a
    /// thousandth of a voxel is dropped, so a box on the lattice's axes, whose
    /// vertices are already even, does not change; any quad that would fold
    /// gets its vertices back. Returns how many vertices moved.
    func evenFeatures(_ skin: inout VoxelSkin, held: [Bool], sharpAngle: Float) -> Int {
        let count = skin.positions.count, h = cell, limit = cosf(sharpAngle)
        let neighbours = VoxelNeighbours(skin)
        let corner = (0..<count).map { skin.feature[$0] && skin.lines[$0] == .zero }
        let start = skin.positions
        // Line vertices: the two neighbours on the same line, one to each side.
        var rails = [SIMD2<Int32>](repeating: SIMD2(-1, -1), count: count)
        // Face vertices beside a line: that line's direction within the face.
        var beside = [V3](repeating: .zero, count: count)
        for v in 0..<count where !held[v] {
            let p = start[v]
            if skin.lines[v] != .zero {
                let d = skin.lines[v]
                var before: (Float, Int32)?, after: (Float, Int32)?
                for n in neighbours.of(v) {
                    let u = Int(n), q = start[u]
                    guard skin.lines[u] != .zero && abs(dot(skin.lines[u], d)) > 0.99 || corner[u] else { continue }
                    let t = dot(q - p, d)
                    guard length(q - p - d * t) < 0.05 * h else { continue }
                    if t < 0, before == nil || t > before!.0 { before = (t, n) }
                    if t > 0, after == nil || t < after!.0 { after = (t, n) }
                }
                // The vertex next to a corner stays: the corner stands where the feature ends, not a cell along.
                if let before, let after, !corner[Int(before.1)], !corner[Int(after.1)] { rails[v] = SIMD2(before.1, after.1) }
            } else if skin.planes[v] != .zero {
                // Beside one line only: a vertex near a corner, beside two, stays.
                let lined = neighbours.of(v).filter { skin.lines[Int($0)] != .zero && !held[Int($0)] }
                guard let n = lined.first, lined.allSatisfy({ abs(dot(skin.lines[Int($0)], skin.lines[Int(n)])) > 0.99 }) else { continue }
                let plane = skin.planes[v], d = skin.lines[Int(n)]
                let flat = d - plane * dot(d, plane)
                if length(flat) > 0.5 { beside[v] = normalized(flat) }
            }
        }
        let rail = rails, side = beside
        // Face vertices beside a line: their two neighbours beside it, one to each side.
        let rows = (0..<count).map { v -> [Int32] in
            guard side[v] != .zero else { return [] }
            let d = side[v]
            let row = neighbours.of(v).filter { side[Int($0)] != .zero && abs(dot(side[Int($0)], d)) > 0.9 }
            let before = row.filter { dot(start[Int($0)] - start[v], d) < 0 }, after = row.filter { dot(start[Int($0)] - start[v], d) > 0 }
            return before.count == 1 && after.count == 1 ? before + after : []
        }
        let half = V3(repeating: 0.5 * h), lines = skin.lines, planes = skin.planes, centres = skin.centres
        for _ in 0..<4 {
            let positions = skin.positions
            skin.positions = perVertex(count) { v in
                let p = positions[v]
                if rail[v].x >= 0 {
                    let d = lines[v]
                    let t = 0.25 * (dot(positions[Int(rail[v].x)] - p, d) + dot(positions[Int(rail[v].y)] - p, d))
                    guard abs(t) >= 1e-3 * h else { return p }
                    // Within a voxel of the cell, on the line.
                    let c = centres[v], lo = c - half - V3(repeating: h), hi = c + half + V3(repeating: h)
                    var t0 = -Float.infinity, t1 = Float.infinity
                    for a in 0..<3 where abs(d[a]) >= 1e-9 {
                        let u = (lo[a] - p[a]) / d[a], w = (hi[a] - p[a]) / d[a]
                        t0 = max(t0, min(u, w))
                        t1 = min(t1, max(u, w))
                    }
                    return t0 <= t1 ? p + d * min(max(t, t0), t1) : p
                }
                guard !rows[v].isEmpty else { return p }
                let d = side[v]
                var t: Float = 0
                for n in rows[v] { t += dot(positions[Int(n)] - p, d) }
                t *= 0.5 / Float(rows[v].count)
                guard abs(t) >= 1e-3 * h else { return p }
                let c = centres[v]
                var q = pointwiseMin(pointwiseMax(p + d * t, c - half), c + half)
                if let hit = tree.closest(to: q, within: h), abs(dot(hit.normal, planes[v])) >= limit { q = hit.position }
                return length(q - p) >= 1e-3 * h ? q : p
            }
            symmetrize(&skin.positions, skin)
        }
        // Undo moves that fold a quad, until none does.
        while true {
            let positions = skin.positions, quads = skin.quads, axes = skin.axes, feature = skin.feature
            let bad = formParallelMap((quads.count + 4095) / 4096, threads: threads) { j -> [Int] in
                (j * 4096..<min(quads.count, (j + 1) * 4096)).filter { f in
                    let q = quads[f]
                    guard (0..<4).contains(where: { positions[Int(q[$0])] != start[Int(q[$0])] }) else { return false }
                    return Self.foldedOnFeature(positions, q, axis: axes[f], feature: feature)
                }
            }.flatMap { $0 }
            guard !bad.isEmpty else { break }
            for f in bad {
                for i in 0..<4 {
                    let v = Int(quads[f][i])
                    skin.positions[v] = start[v]
                    if axis != nil { skin.positions[Int(skin.mirror[v])] = start[Int(skin.mirror[v])] }
                }
            }
        }
        return (0..<count).reduce(0) { $0 + (skin.positions[$1] != start[$1] ? 1 : 0) }
    }
}
