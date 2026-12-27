import Foundation

/// A closed source solid in scaled entity axes. Work near the solid, even
/// when the artist put the pivot a long way from it. Tetrahedra about the
/// pivot would subtract large nearly equal moments to find the inertia.
struct ConcaveSolid {
    let origin: D3
    let corners: [D3]
    let mass: MassProperties
    let size: D3

    init(_ surface: TriangleMesh, triangles: Int) throws(ColliderFault) {
        guard surface.count == triangles else { throw .degenerateSolid }
        // After welding UV and normal seams each directed edge must occur
        // once, with exactly one reverse. A net count of zero alone would
        // also accept two coincident shells.
        var edges = Set<UInt64>()
        edges.reserveCapacity(surface.corners.count)
        let offset = (surface.low + surface.high) * 0.5
        var points = [D3](), integrated = MassProperties()
        points.reserveCapacity(surface.corners.count)
        for t in 0..<surface.count {
            for k in 0..<3 {
                let a = surface.corners[3 * t + k], b = surface.corners[3 * t + (k + 1) % 3]
                guard edges.insert(UInt64(a) << 32 | UInt64(b)).inserted else { throw .nonManifold }
            }
            let (a, b, c) = surface.triangle(t)
            points += [a - offset, b - offset, c - offset]
            integrated.add(a - offset, b - offset, c - offset)
        }
        for edge in edges where !edges.contains((edge << 32) | (edge >> 32)) { throw .openSolid }
        // A whole mesh exported with the reverse convention is unambiguous.
        // The splitter assigns coplanar faces using outward winding.
        if integrated.volume < 0 {
            integrated = MassProperties()
            for i in stride(from: 0, to: points.count, by: 3) {
                points.swapAt(i + 1, i + 2)
                integrated.add(points[i], points[i + 1], points[i + 2])
            }
        }
        let span = surface.high - surface.low
        guard integrated.volume > span.x * span.y * span.z * 1e-10,
              integrated.volume.isFinite, integrated.principal.gyration.min() > 0 else { throw .degenerateSolid }
        origin = offset
        corners = points
        mass = integrated
        size = span
    }
}

extension ConvexHull {
    /// A face and its opposite support bound the thickness even when an
    /// oblique wall is not aligned with any principal axis. Once per build.
    var wallHalfWidth: Double {
        var width = Double.infinity
        for face in faces {
            width = min(width, face.offset - (face.normal * support(-face.normal)).sum())
        }
        return width * 0.5
    }
}

extension ConvexDecomposition.Piece {
    /// How much of a notch the hull bridges. Sample the triangles *after*
    /// clipping, including the new vertices along a cut. Volume alone can
    /// hide a small opening in a large solid. Ignore artificial box corners
    /// added by the splitter (zero-area triangles).
    fileprivate var depth: Double {
        var deepest = 0.0
        for t in stride(from: 0, to: corners.count, by: 3) {
            let a = corners[t], b = corners[t + 1], c = corners[t + 2]
            if a == b || b == c || a == c { continue }
            for p in [a, b, c, (a + b + c) / 3] {
                var distance = Double.infinity
                for face in hull.faces {
                    distance = min(distance, face.offset - (face.normal * p).sum())
                    if distance <= deepest { break }
                }
                deepest = max(deepest, distance)
            }
        }
        return deepest
    }
}

extension ConvexDecomposition {
    /// The older decomposition stops when the *next cut* is too small.
    /// For a solid keep refining until the *whole fit* meets the target.
    /// A vertex-limited hull can shed material, so check its shortfall
    /// separately instead of treating every decrease in volume as a win.
    static func fit(_ solid: ConcaveSolid, settings: ColliderSettings?, report: inout ColliderReport)
        throws(ColliderFault) -> [ConvexHull] {
        let parts = settings?.parts ?? ColliderSettings.solidParts
        let vertices = settings?.vertices ?? ColliderSettings.solidVertices
        let quality = settings?.quality ?? .balanced
        let limit = max(solid.size.min() * quality.tolerance, solid.size.norm * 2e-6)
        let errorLimit = max(limit * 0.25, solid.size.norm * 2e-6)
        guard let built = ConvexHull.build(solid.corners, budget: vertices) else { throw .degenerateSolid }
        let whole = Piece(corners: solid.corners, hull: built.hull, error: built.error)
        var pieces = [whole], depths = [whole.depth]
        // A radial strip often fits exactly, including thin through-holes
        // whose volume alone is below the chosen percentage. Try those
        // seams before the general cutter. They are not axis-aligned, so
        // never pass such a piece to the box-based splitter.
        if parts >= 4, let strips = sectors(solid, parts: parts, vertices: vertices) {
            let filled = strips.reduce(0.0) { $0 + $1.hull.volume }
            if abs(filled / solid.mass.volume - 1) <= quality.tolerance,
               strips.allSatisfy({ $0.error <= errorLimit }) {
                let samples = strips.map(\.depth)
                if samples.allSatisfy({ $0 <= limit }) {
                    pieces = strips
                    depths = samples
                }
            }
        }
        while true {
            let filled = pieces.reduce(0.0) { $0 + $1.hull.volume }
            let excess = filled / solid.mass.volume - 1
            let error = pieces.map(\.error).max() ?? 0, depth = depths.max() ?? 0
            if abs(excess) <= quality.tolerance, depth <= limit, error <= errorLimit {
                report.fit = .init(quality: quality, partBudget: parts, vertexBudget: vertices,
                                   collisionVolume: filled, excessLimit: quality.tolerance, depth: depth,
                                   depthLimit: limit, errorLimit: errorLimit)
                report.error = error
                report.excess = excess
                return pieces.map(\.hull)
            }
            // Refine the worst local fit first. Once the local bounds are
            // met, spend any remaining cuts on the largest volume errors.
            var choice = -1, worst = 0.0
            for i in pieces.indices {
                let piece = pieces[i]
                let local = max(piece.error / errorLimit, depths[i] / limit)
                let score = local > 1 ? local : local * piece.hull.volume / built.hull.volume
                if score > worst { choice = i; worst = score }
            }
            guard pieces.count < parts, choice >= 0,
                  let cut = refine(pieces[choice], solid: solid.corners, vertices: vertices, errorLimit: errorLimit) else {
                throw .poorFit(quality: quality, parts: pieces.count, vertices: vertices, excess: excess,
                               depth: depth, limit: limit, error: error, errorLimit: errorLimit)
            }
            pieces[choice] = cut.0
            pieces.insert(cut.1, at: choice + 1)
            depths[choice] = cut.0.depth
            depths.insert(cut.1.depth, at: choice + 1)
        }
    }

    /// Find a through-axis with a full circuit of paired profile rows.
    /// Every source triangle must join two consecutive rays. This allows
    /// imported rings and tubes as well as recipes, without using the
    /// asset name or tag. Hulls in separate sectors cannot span the bore.
    private static func sectors(_ solid: ConcaveSolid, parts: Int, vertices: Int) -> [Piece]? {
        let points = solid.corners
        for axis in 0..<3 {
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            // Monotone angular order without trigonometry. Normalise the
            // scaled extents so a stretched ring has the same seams.
            var angles = [Double]()
            angles.reserveCapacity(points.count)
            for point in points {
                let x = point[u] / solid.size[u], y = point[v] / solid.size[v]
                let r = abs(x) + abs(y)
                if r < 1e-6 { break }
                let angle = y >= 0 ? 1 - x / r : 3 + x / r
                angles.append(angle > 4 - 1e-6 ? 0 : angle)
            }
            guard angles.count == points.count else { continue }
            var spoke = [Int](repeating: 0, count: points.count)
            var last = -1.0, count = 0
            for i in angles.indices.sorted(by: { angles[$0] < angles[$1] }) {
                if angles[i] - last > 1e-6 { count += 1; last = angles[i] }
                spoke[i] = count - 1
            }
            guard count >= 4 else { continue }
            let budget = min(count, parts)
            var groups = [[D3]](repeating: [], count: budget)
            for i in stride(from: 0, to: points.count, by: 3) {
                let a = spoke[i], b = spoke[i + 1], c = spoke[i + 2]
                let lo = min(a, b, c), hi = max(a, b, c)
                guard a == b || b == c || a == c,
                      hi == lo + 1 || (lo == 0 && hi == count - 1) else { break }
                let sector = hi == lo + 1 ? lo : hi
                groups[sector * budget / count] += [points[i], points[i + 1], points[i + 2]]
            }
            guard groups.reduce(0, { $0 + $1.count }) == points.count else { continue }
            var strips = [Piece]()
            for group in groups {
                guard let fit = ConvexHull.build(group, budget: vertices) else { break }
                strips.append(Piece(corners: group, hull: fit.hull, error: fit.error))
            }
            if strips.count == budget { return strips }
        }
        return nil
    }

    private static func refine(_ piece: Piece, solid: [D3], vertices: Int, errorLimit: Double) -> (Piece, Piece)? {
        let low = piece.hull.low, size = piece.hull.high - low
        var best: (Piece, Piece)?, bestLoss = Double.infinity
        for axis in 0..<3 where size[axis] > 0 {
            let middle = low[axis] + size[axis] / 2
            // A curve with more corners than the hull can hold needs smaller
            // patches first. Trying every notch on such a surface would
            // favour the very cuts that leave the most material outside.
            let levels = piece.error > errorLimit ? [middle] :
                planes(piece.corners, axis: axis, low: low[axis], size: size[axis])
            for level in levels {
                guard let (a, b) = halves(piece, axis: axis, at: level, solid: solid, vertices: vertices) else { continue }
                let miss = max(a.error, b.error)
                // The two hulls lie on opposite sides of the plane. Among
                // cuts within budget take the least filled volume. Ties go
                // to balanced halves, so a neutral cut opens a ring on the
                // next pass instead of shaving slivers off its rim.
                let loss = miss > errorLimit ? 2 + miss / errorLimit :
                    (a.hull.volume + b.hull.volume) / piece.hull.volume
                let balance = abs(a.hull.volume - b.hull.volume) / piece.hull.volume
                let score = loss + (loss >= 1 - 1e-9 ? balance * 1e-8 : 0)
                if score < bestLoss - 1e-10 { best = (a, b); bestLoss = score }
            }
        }
        return best
    }
}
