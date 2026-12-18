import Foundation

/// Builds the cage of a `SkinGraph`.
///
/// Every point of two links gets a square ring across the bisector of its
/// links, widened along the bend so the tube keeps its width round a corner;
/// a bend of more than about 8 degrees also gets a square ring a radius
/// before and after the point, so the corner is rounded by three rings
/// instead of one. A point of three or more links gets one ring on each link,
/// as near as the convex hull of all of them leaves each ring a face of its
/// own, and the corners of a box of its radius (with the six points where the
/// box's faces cross its axes, when the hull pairs with them), drawn in below
/// those rings; the hull, less the ring faces, is the joint, its triangles
/// paired into quads. Runs of rings between joints and free ends are carried
/// by rotation-minimizing frames, with the twist needed to meet the next joint
/// spread evenly along the run. A free end gets one more ring, half as wide,
/// 0.85 of a radius past its point, and closes with one quad across it,
/// unless it is listed as flat, and a point with no links is a cube.
///
/// Last, the cage is fitted: every vertex has a target a known distance from
/// a point of the graph, and the vertices move until the Catmull-Clark limit
/// surface passes through their targets. A ring's corners only slide out or
/// in from its centre, to the radius, so a ring keeps its place; a joint's
/// ring only widens, toward the width its link has there but at most by
/// 1.3, so the rings of thin branches do not crowd each other; round a bend the
/// target is where the tubes of both links and the ball of the point end; a
/// tip's last ring aims 1.02 radii from the point, so the end reaches one
/// radius past it; a joint's own points aim a tenth past its radius. A face
/// sags between its corners, so each joint is then measured on the surface
/// subdivided twice, and where its nearest wall is short of its radius, the
/// targets of its vertices facing that spot are scaled up, at most to 1.6
/// times, in at most four more fits. The cage is then larger than the radii,
/// and the subdivided surface lies on them.
///
/// A graph that is its own mirror image across a plane through its middle,
/// along x, z or y, is snapped to exact symmetry first. Every choice above is
/// made from geometry alone, a joint that is its own mirror image pairs its
/// triangles in mirrored pairs, and a mirrored joint is copied from its twin,
/// so the cage comes out symmetric too.
struct SkinMesher {
    struct Mirror {
        let axis: Int
        let center: Double
        let map: [Int]
    }

    struct Ring {
        var center: D3
        var t: D3
        var s: D3
        var radius: Double
        var bend: D3 = .zero
        var widen = 1.0

        /// Corners counter-clockwise about `t`: (+s+u), (−s+u), (−s−u), (+s−u) with u = t × s.
        var corners: [D3] {
            let u = SkinMesher.cross(t, s)
            return [(1.0, 1.0), (-1.0, 1.0), (-1.0, -1.0), (1.0, -1.0)].map { a, b in
                var o = (s * a + u * b) * radius
                o += bend * ((o * bend).sum() * (widen - 1))
                return center + o
            }
        }
    }

    /// Where a cage vertex should end up on the subdivided surface: `distance`
    /// from `anchor` along the line from the anchor through the vertex, or,
    /// when `shapes` is not empty, where that line first leaves them.
    struct Aim {
        var anchor: D3
        var distance: Double
        var shapes: [SkinShape] = []
        /// Move the vertex only along its ray: a ring's corner, so the ring keeps its place and only widens or narrows.
        var slide = false
        /// Only push the vertex out to its distance, never pull it in: a joint's ring, held by its hull.
        var atLeast = false
        /// The joint whose wall this vertex holds, calibrated after a first fit; -1 for none.
        var joint = -1
    }


    let graph: SkinGraph
    var p: [D3]
    var r: [Double]
    var neighbours: [[Int]]
    /// Free ends closed flat at their point instead of wrapped.
    let flat: Set<Int>
    let mirror: Mirror?
    let reference: D3, fallback: D3
    let size: Double

    init(_ graph: SkinGraph) {
        self.graph = graph
        p = graph.points.map(D3.init)
        r = graph.radii.map(Double.init)
        neighbours = [[Int]](repeating: [], count: graph.points.count)
        for link in graph.links {
            neighbours[link[0]].append(link[1])
            neighbours[link[1]].append(link[0])
        }
        for i in neighbours.indices { neighbours[i].sort() }
        flat = Set(graph.flatEnds ?? [])
        mirror = Self.mirror(of: graph)
        if let m = mirror {
            for i in p.indices where m.map[i] >= i {
                if m.map[i] == i {
                    p[i][m.axis] = m.center
                } else {
                    p[m.map[i]] = Self.reflect(p[i], m)
                    r[m.map[i]] = r[i]
                }
            }
        }
        // A ring's side follows an axis the mirror keeps or reverses, so mirrored rings stay mirrored.
        reference = mirror?.axis == 1 ? D3(1, 0, 0) : D3(0, 1, 0)
        fallback = D3(0, 0, 1)
        var low = p[0], high = p[0]
        for q in p { low = pointwiseMin(low, q); high = pointwiseMax(high, q) }
        size = max((high - low).max() + 2 * r.max()!, 1e-3)
    }

    static func reflect(_ q: D3, _ m: Mirror) -> D3 {
        var q = q
        q[m.axis] = 2 * m.center - q[m.axis]
        return q
    }

    /// The plane across which the graph is its own mirror image, if any: x, then z, then y, through the middle of its points.
    static func mirror(of graph: SkinGraph) -> Mirror? {
        let p = graph.points.map(D3.init), radii = graph.radii.map(Double.init)
        var low = p[0], high = p[0]
        for q in p { low = pointwiseMin(low, q); high = pointwiseMax(high, q) }
        let tolerance = 1e-5 * max((high - low).max() + 2 * radii.max()!, 1e-3)
        let links = Set(graph.links.map { EdgeKey($0[0], $0[1]) })
        for axis in [0, 2, 1] {
            let center = (low[axis] + high[axis]) / 2
            var map = [Int](repeating: -1, count: p.count)
            for i in p.indices {
                var q = p[i]
                q[axis] = 2 * center - q[axis]
                var best = -1, nearest = tolerance
                for j in p.indices where abs(radii[j] - radii[i]) <= tolerance {
                    let d = q - p[j], distance = (d * d).sum().squareRoot()
                    if distance <= nearest { (best, nearest) = (j, distance) }
                }
                guard best >= 0 else { break }
                map[i] = best
            }
            guard map.allSatisfy({ $0 >= 0 }), map.indices.allSatisfy({ map[map[$0]] == $0 }),
                  graph.links.allSatisfy({ links.contains(EdgeKey(map[$0[0]], map[$0[1]])) }) else { continue }
            return Mirror(axis: axis, center: center, map: map)
        }
        return nil
    }

    static func cross(_ a: D3, _ b: D3) -> D3 { D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
    static func dot(_ a: D3, _ b: D3) -> Double { (a * b).sum() }
    static func unit(_ v: D3) -> D3 { let l = (v * v).sum().squareRoot(); return l > 0 ? v / l : .zero }
    static func rotate(_ v: D3, about axis: D3, by angle: Double) -> D3 {
        v * cos(angle) + cross(axis, v) * sin(angle) + axis * (dot(axis, v) * (1 - cos(angle)))
    }

    /// The side a ring takes when nothing else decides it: the reference axis
    /// made square to the tube, or the fallback axis when the tube runs nearly along it.
    func preferred(_ t: D3) -> D3 {
        let a = abs(Self.dot(t, reference)) < 0.95 ? reference : fallback
        return Self.unit(a - t * Self.dot(t, a))
    }

    // MARK: Joints

    struct Joint {
        var rings: [Ring]
        /// Points the hull adds on the joint's own sphere, after the ring corners.
        var extras: [D3] = []
        /// Faces over hub points: `4 * ring + corner`, then the extra points.
        var faces: [[Int]]
        var triangles: Int
    }

    func length(_ a: Int, _ b: Int) -> Double { let d = p[b] - p[a]; return (d * d).sum().squareRoot() }

    func jointRing(_ j: Int, _ n: Int, distance: Double, roll: Double) -> Ring {
        let t = Self.unit(p[n] - p[j]), len = length(j, n)
        return Ring(center: p[j] + t * distance, t: t, s: Self.rotate(preferred(t), about: t, by: roll),
                    radius: min(r[j] + (r[n] - r[j]) * distance / len, r[n]))
    }

    /// The joint at point `j`: its rings and a box of its radius, with the
    /// box's six face points, then without them, square or turned an eighth,
    /// with the rings turned an eighth too. Its triangles do not always pair up
    /// into quads, so when no box pairs every triangle it tries points on the
    /// joint's own sphere along the axes the mirror keeps, fewest first, which
    /// change which faces the hull has, and takes the first that pairs every
    /// triangle, or else the one that leaves fewest.
    func joint(_ j: Int) throws -> Joint {
        var best: Joint?, placed: [Double: [Ring]] = [:]
        for roll in [0, Double.pi / 4] { placed[roll] = rings(j, roll: roll) ?? [] }
        // A box of the joint's radius first, square to the axes or turned an eighth about the one the mirror keeps.
        for (turn, poles) in [(0, true), (Double.pi / 4, true), (0, false), (Double.pi / 4, false)] {
            for roll in [0, Double.pi / 4] {
                guard let rings = placed[roll], !rings.isEmpty, let made = box(j, rings, turn: turn, poles: poles) else { continue }
                if made.triangles == 0 {
                    return made
                }
                if best.map({ made.triangles < $0.triangles }) != false { best = made }
            }
        }
        let keep = mirror.map { m in m.map[j] == j ? [1, 2, 0].filter { $0 != m.axis } : [1, 2, 0] } ?? [1, 2, 0]
        var directions: [D3] = []
        for axis in keep {
            var e = D3.zero
            e[axis] = 1
            directions += [e, -e]
        }
        // Every set of those points, fewest first.
        let poles = (0..<(1 << directions.count)).sorted { ($0.nonzeroBitCount, $0) < ($1.nonzeroBitCount, $1) }
            .map { mask in directions.indices.filter { mask & (1 << $0) != 0 }.map { directions[$0] } }
        for extra in poles {
            for roll in [0, Double.pi / 4] {
                guard let rings = placed[roll], !rings.isEmpty, let made = hub(j, rings, poles: extra) else { continue }
                if made.triangles == 0 {
                    return made
                }
                if best.map({ made.triangles < $0.triangles }) != false { best = made }
            }
        }
        guard let best else {
            throw ModelingError("skin point \(j): its links leave too close together for their radii; "
                + "spread them, make their radii smaller or the links longer")
        }
        return best
    }

    /// A ring is a face of the joint's hull exactly when every other ring's
    /// corners lie below its plane. Rings that are not slide out along their
    /// links, never past where the rings they clash with can follow; one that
    /// can slide no further narrows the rings that rise above it instead, down
    /// to a quarter of their width. Rings of links on the mirror plane keep
    /// their roll, so the runs along the plane stay symmetric.
    func rings(_ j: Int, roll: Double) -> [Ring]? {
        let limbs = neighbours[j]
        // A ring may slide out to nearly halfway when another joint waits at the far end, otherwise most of the way.
        var caps = limbs.map { n in length(j, n) * (neighbours[n].count >= 3 ? 0.45 : 0.9) }
        var distance = caps.map { min(r[j], $0) }, narrow = [Double](repeating: 1, count: limbs.count)
        let rolls = limbs.map { n in mirror.map { $0.map[j] == j && $0.map[n] == n } == true ? 0 : roll }
        for _ in 0..<200 {
            let rings = limbs.indices.map { k -> Ring in
                var ring = jointRing(j, limbs[k], distance: distance[k], roll: rolls[k])
                ring.radius *= narrow[k]
                return ring
            }
            let corners = rings.map(\.corners)
            var changed = false, clear = true
            for k in rings.indices {
                let above = rings.indices.filter { i in
                    i != k && corners[i].contains { Self.dot($0 - rings[k].center, rings[k].t) > -1e-6 * size }
                }
                guard !above.isEmpty else { continue }
                clear = false
                for i in above where caps[i] > caps[k] {
                    caps[i] = caps[k]
                    distance[i] = min(distance[i], caps[i])
                    changed = true
                }
                if distance[k] < caps[k] {
                    distance[k] = min(distance[k] * 1.08 + 0.01 * r[j], caps[k])
                    changed = true
                } else {
                    for i in above where narrow[i] > 0.25 {
                        narrow[i] = max(narrow[i] * 0.95, 0.25)
                        changed = true
                    }
                }
            }
            if clear { return rings }
            if !changed { return nil }
        }
        return nil
    }

    /// How far from joint `j` a point may go along unit `direction` and stay
    /// below the plane of every ring, at most the joint's radius.
    func room(_ j: Int, _ rings: [Ring], along direction: D3, out: Double = 1) -> Double {
        var room = r[j] * out
        for ring in rings {
            let rise = Self.dot(direction, ring.t)
            if rise > 1e-9 { room = min(room, 0.92 * Self.dot(ring.center - p[j], ring.t) / rise) }
        }
        return room
    }

    /// The hull of the rings and of the corners of a box of the joint's
    /// radius, and with `poles` the points where its faces cross its axes,
    /// turned by `turn` about the axis the mirror keeps (y when there is
    /// none), each drawn in below every ring's plane. A point that would come
    /// in past a quarter of the radius, sits on a ring corner or is not a
    /// corner of the hull is left out; nil when none is left.
    func box(_ j: Int, _ rings: [Ring], turn: Double, poles: Bool) -> Joint? {
        var axis = D3(0, 1, 0)
        if let m = mirror, m.map[j] == j { axis = .zero; axis[m.axis] = 1 }
        let ringCorners = rings.flatMap(\.corners)
        var extras: [D3] = []
        var directions: [D3] = []
        for x in [-1.0, 1.0] { for y in [-1.0, 1.0] { for z in [-1.0, 1.0] { directions.append(D3(x, y, z)) } } }
        if poles { for k in 0..<3 { for sign in [-1.0, 1.0] { var e = D3.zero; e[k] = sign; directions.append(e) } } }
        for raw in directions {
            let direction = Self.rotate(Self.unit(raw), about: axis, by: turn)
            let corner = raw.x != 0 && raw.y != 0 && raw.z != 0
            let reach = room(j, rings, along: direction, out: corner ? 3.0.squareRoot() : 1)
            guard reach >= 0.25 * r[j] else { continue }
            let point = p[j] + direction * reach
            guard ringCorners.allSatisfy({ let d = $0 - point; return (d * d).sum().squareRoot() > 0.1 * r[j] }) else { continue }
            extras.append(point)
        }
        let corners = 4 * rings.count
        let hull = SkinHull((ringCorners + extras).map { $0 - p[j] })
        guard hull.closed else { return nil }
        extras = extras.indices.filter { hull.corner[corners + $0] }.map { extras[$0] }
        guard !extras.isEmpty else { return nil }
        return hub(j, rings, extras: extras)
    }

    /// The hull of the rings and of points `poles` (unit directions) on the
    /// joint's sphere, drawn in below every ring's plane; nil when a pole
    /// cannot be placed or adds nothing to the hull.
    func hub(_ j: Int, _ rings: [Ring], poles: [D3]) -> Joint? {
        var extras: [D3] = []
        for direction in poles {
            var reach = r[j]
            while reach >= 0.25 * r[j], rings.contains(where: { Self.dot(p[j] + direction * reach - $0.center, $0.t) > -1e-6 * size }) {
                reach *= 0.85
            }
            guard reach >= 0.25 * r[j] else { return nil }
            extras.append(p[j] + direction * reach)
        }
        return hub(j, rings, extras: extras)
    }

    /// The hull of the rings and of `extras`, points near the joint, its
    /// triangles paired into quads; nil when an extra point is not a corner of it.
    func hub(_ j: Int, _ rings: [Ring], extras: [D3]) -> Joint? {
        let local = rings.flatMap { $0.corners.map { $0 - p[j] } } + extras.map { $0 - p[j] }
        let hull = SkinHull(local), corners = 4 * rings.count
        guard hull.closed, (corners..<local.count).allSatisfy({ hull.corner[$0] }) else { return nil }
        var quads: [[Int]] = [], triangles: [[Int]] = []
        for facet in hull.facets where !(facet.count == 4 && facet.allSatisfy({ $0 < corners && $0 / 4 == facet[0] / 4 })) {
            if facet.count == 4 { quads.append(facet) }
            else if facet.count == 3 { triangles.append(facet) }
            else { for i in 1..<(facet.count - 1) { triangles.append([facet[0], facet[i], facet[i + 1]]) } }
        }
        let twin = mirror.map { $0.map[j] == j } == true ? Self.pointMirror(local, axis: mirror!.axis) : nil
        let (paired, rest) = Self.paired(triangles, local, mirror: twin)
        let (mended, left) = Self.mended(quads + paired, rest, local, rings: rings.count, mirror: twin)
        return Joint(rings: rings, extras: extras, faces: mended + left, triangles: left.count)
    }

    /// The point each hub point mirrors to, across the plane through the joint's centre.
    static func pointMirror(_ q: [D3], axis: Int) -> [Int]? {
        let scale = q.map { ($0 * $0).sum().squareRoot() }.max() ?? 1, tolerance = 1e-6 * max(scale, 1e-9)
        var map: [Int] = []
        for a in q {
            var m = a
            m[axis] = -m[axis]
            guard let b = q.indices.first(where: { let d = q[$0] - m; return (d * d).sum().squareRoot() <= tolerance }) else { return nil }
            map.append(b)
        }
        return map.indices.allSatisfy({ map[map[$0]] == $0 }) ? map : nil
    }

    /// Pair triangles across shared sides into quads: every triangle if it can
    /// be done, searching the most constrained triangle first and its best
    /// shaped quads first, in mirrored pairs when `mirror` maps points to their
    /// mirror images. Triangles left over stay triangles.
    static func paired(_ triangles: [[Int]], _ q: [D3], mirror: [Int]?) -> (quads: [[Int]], rest: [[Int]]) {
        let n = triangles.count, points = q.count
        guard n > 0 else { return ([], []) }
        var owner: [Int: Int] = [:]
        for (t, tri) in triangles.enumerated() { for e in 0..<3 { owner[tri[e] * points + tri[(e + 1) % 3]] = t } }
        func quad(_ t: Int, _ u: Int) -> [Int]? {
            let a = triangles[t]
            for e in 0..<3 where owner[a[(e + 1) % 3] * points + a[e]] == u {
                let x = a[e], y = a[(e + 1) % 3], c = a[(e + 2) % 3]
                guard let d = triangles[u].first(where: { $0 != x && $0 != y }) else { return nil }
                return [x, d, y, c]
            }
            return nil
        }
        func score(_ face: [Int]) -> Double { sharpest(face, q) }
        var options = [[(Int, Double)]](repeating: [], count: n)
        for t in 0..<n {
            for e in 0..<3 {
                let a = triangles[t][e], b = triangles[t][(e + 1) % 3]
                if let u = owner[b * points + a], let face = quad(t, u) { options[t].append((u, score(face))) }
            }
            options[t].sort { $0.1 > $1.1 || ($0.1 == $1.1 && $0.0 < $1.0) }
        }
        var twin: [Int]?
        if let mirror {
            var index: [[Int]: Int] = [:]
            for (t, tri) in triangles.enumerated() { index[tri.sorted()] = t }
            let map = triangles.map { tri in index[tri.map { mirror[$0] }.sorted()] ?? -1 }
            if map.allSatisfy({ $0 >= 0 }) { twin = map }
        }
        var partner = [Int](repeating: -1, count: n), budget = 100_000
        // The pairs choosing (t, u) commits to: its mirror image too, if that is a different, free pair.
        func pairs(_ t: Int, _ u: Int) -> [(Int, Int)]? {
            guard let twin else { return [(t, u)] }
            let (a, b) = (twin[t], twin[u])
            if (a == t && b == u) || (a == u && b == t) { return [(t, u)] }
            guard a != b, ![t, u].contains(a), ![t, u].contains(b), partner[a] < 0, partner[b] < 0 else { return nil }
            return [(t, u), (a, b)]
        }
        func solve() -> Bool {
            var pick = -1, fewest = Int.max
            for t in 0..<n where partner[t] < 0 {
                let free = options[t].reduce(0) { $0 + (partner[$1.0] < 0 ? 1 : 0) }
                if free < fewest { (pick, fewest) = (t, free) }
                if free == 0 { break }
            }
            guard pick >= 0 else { return true }
            guard fewest > 0, budget > 0 else { return false }
            budget -= 1
            for (u, _) in options[pick] where partner[u] < 0 {
                guard let chosen = pairs(pick, u) else { continue }
                for (x, y) in chosen { partner[x] = y; partner[y] = x }
                if solve() { return true }
                for (x, y) in chosen { partner[x] = -1; partner[y] = -1 }
                if budget <= 0 { return false }
            }
            return false
        }
        if !solve() {
            // No perfect pairing within the search: take the best pairs greedily instead.
            partner = [Int](repeating: -1, count: n)
            for t in 0..<n where partner[t] < 0 {
                for (u, _) in options[t] where partner[u] < 0 {
                    guard let chosen = pairs(t, u) else { continue }
                    for (x, y) in chosen { partner[x] = y; partner[y] = x }
                    break
                }
            }
        }
        var quads: [[Int]] = [], rest: [[Int]] = []
        for t in 0..<n {
            if partner[t] < 0 { rest.append(triangles[t]) } else if t < partner[t], let face = quad(t, partner[t]) { quads.append(face) }
        }
        return (quads, rest)
    }

    /// The smallest corner angle of a face, so near-squares win over slivers and darts.
    static func sharpest(_ face: [Int], _ q: [D3]) -> Double {
        face.indices.map { k -> Double in
            let o = q[face[k]], a = unit(q[face[(k + 1) % face.count]] - o), b = unit(q[face[(k + face.count - 1) % face.count]] - o)
            return acos(max(-1, min(1, dot(a, b))))
        }.min()!
    }

    /// Triangles left without a neighbour to pair with pair with another one
    /// across a strip of quads instead: both triangles and the strip between
    /// them become one polygon, cut into quads along rungs. With `mirror`, a
    /// strip that is its own mirror image is cut symmetrically, and any other
    /// strip is taken together with its mirror image. The first `4 * rings`
    /// points are ring corners, whose ring sides no rung may repeat.
    static func mended(_ quads: [[Int]], _ rest: [[Int]], _ q: [D3], rings: Int,
                       mirror: [Int]?) -> (quads: [[Int]], rest: [[Int]]) {
        var faces = quads + rest
        let points = q.count
        func key(_ face: [Int]) -> [Int] { face.sorted() }
        func image(_ face: [Int]) -> [Int]? { mirror.map { m in face.reversed().map { m[$0] } } }
        // One polygon from faces that each share a side with the polygon so far.
        func merged(_ chain: [Int]) -> [Int]? {
            var poly = faces[chain[0]]
            for f in chain.dropFirst() {
                let g = faces[f]
                guard let e = poly.indices.first(where: { e in
                    let x = poly[e], y = poly[(e + 1) % poly.count]
                    return g.indices.contains { g[$0] == y && g[($0 + 1) % g.count] == x }
                }) else { return nil }
                let x = poly[e], y = poly[(e + 1) % poly.count], k = g.firstIndex(of: x)!
                let a = (0..<poly.count).map { poly[(e + 1 + $0) % poly.count] }
                let b = (0..<g.count).map { g[(k + $0) % g.count] }
                poly = a + b.dropFirst().dropLast()
                guard poly.first == y, Set(poly).count == poly.count else { return nil }
            }
            return poly
        }
        var owner: [Int: Int] = [:]
        func used(_ u: Int, _ v: Int) -> Bool {
            if u < 4 * rings, v < 4 * rings, u / 4 == v / 4, (u - v + 4) % 4 != 2 { return true }
            return owner[u * points + v] != nil || owner[v * points + u] != nil
        }
        // The cuts of an even polygon into quads along parallel rungs, best shaped first.
        func ladders(_ a: [Int]) -> [[[Int]]] {
            let n = a.count, m = n / 2
            return (0..<m).map { s in
                (0..<(m - 1)).map { i in
                    [a[(s - i + n) % n], a[(s + 1 + i) % n], a[(s + 2 + i) % n], a[(s - i - 1 + 2 * n) % n]]
                }
            }.filter { quads in
                quads.allSatisfy { sharpest($0, q) > 0.15 } && quads.dropFirst().allSatisfy { !used($0[0], $0[1]) }
            }
            .sorted { $0.map { sharpest($0, q) }.min()! > $1.map { sharpest($0, q) }.min()! }
        }
        var progress = true
        while progress, faces.contains(where: { $0.count == 3 }) {
            progress = false
            var index: [[Int]: Int] = [:]
            owner = [:]
            for (f, face) in faces.enumerated() {
                index[key(face)] = f
                for e in face.indices { owner[face[e] * points + face[(e + 1) % face.count]] = f }
            }
            search: for t in faces.indices where faces[t].count == 3 {
                // Breadth first through quads to the other triangles.
                var parent = [Int: Int](), queue = [t], found: [Int] = []
                parent[t] = t
                var head = 0
                while head < queue.count {
                    let f = queue[head]
                    head += 1
                    if f != t && faces[f].count == 3 { found.append(f); continue }
                    for e in faces[f].indices {
                        guard let g = owner[faces[f][(e + 1) % faces[f].count] * points + faces[f][e]], parent[g] == nil else { continue }
                        parent[g] = f
                        queue.append(g)
                    }
                }
                for u in found {
                    var chain = [u]
                    while chain.last! != t { chain.append(parent[chain.last!]!) }
                    guard let poly = merged(chain.reversed()) else { continue }
                    var cut: [[Int]]?, removed = Set(chain)
                    if mirror != nil {
                        let mirrored = chain.compactMap { image(faces[$0]).flatMap { index[key($0)] } }
                        guard mirrored.count == chain.count else { continue }
                        if Set(mirrored) == Set(chain) {
                            cut = ladders(poly).first { quads in
                                Set(quads.map(key)) == Set(quads.compactMap { image($0).map(key) })
                            }
                        } else if Set(mirrored).isDisjoint(with: chain) {
                            if let best = ladders(poly).first {
                                cut = best + best.compactMap(image)
                                removed.formUnion(mirrored)
                            }
                        }
                    } else {
                        cut = ladders(poly).first
                    }
                    guard let cut else { continue }
                    faces = faces.indices.filter { !removed.contains($0) }.map { faces[$0] } + cut
                    progress = true
                    break search
                }
            }
        }
        return (faces.filter { $0.count != 3 }, faces.filter { $0.count == 3 })
    }

    // MARK: Cage

    func build() throws -> PolyMesh {
        let count = p.count
        var positions: [D3] = [], faces: [[Int]] = [], aims: [Aim] = []
        // Rings at joints, keyed by joint and neighbour.
        var jointRings: [Int: (ring: Ring, ids: [Int])] = [:]
        var built: [Int: Joint] = [:]
        for j in 0..<count where neighbours[j].count >= 3 {
            var made: Joint
            if let m = mirror, m.map[j] < j, let twin = built[m.map[j]] {
                // Copy the mirror twin: the ring on the link to n mirrors its ring on the link to n's twin.
                let limbs = neighbours[j], twinLimbs = neighbours[m.map[j]]
                let order = limbs.map { n in twinLimbs.firstIndex(of: m.map[n])! }
                let rings = order.map { k -> Ring in
                    let ring = twin.rings[k]
                    return Ring(center: Self.reflect(ring.center, m), t: Self.mirrored(ring.t, m), s: Self.mirrored(ring.s, m),
                                radius: ring.radius)
                }
                // Corner c of a mirrored ring sits where corner 3 − c of its twin mirrors to.
                let back = order.enumerated().reduce(into: [Int](repeating: 0, count: order.count)) { $0[$1.element] = $1.offset }
                let corners = 4 * rings.count
                let faces = twin.faces.map { face in face.reversed().map { $0 >= corners ? $0 : 4 * back[$0 / 4] + 3 - $0 % 4 } }
                made = Joint(rings: rings, extras: twin.extras.map { Self.reflect($0, m) }, faces: faces, triangles: twin.triangles)
            } else {
                made = try joint(j)
            }
            built[j] = made
            var ids: [Int] = []
            for (k, n) in neighbours[j].enumerated() {
                let ring = made.rings[k]
                positions += ring.corners
                let span = length(j, n), along = Self.dot(ring.center - p[j], ring.t)
                let wide = max(ring.radius, min(r[j] + (r[n] - r[j]) * along / span, 1.3 * ring.radius))
                aims += Array(repeating: Aim(anchor: ring.center, distance: wide, slide: true, atLeast: true, joint: j), count: 4)
                ids += Array(positions.count - 4..<positions.count)
                jointRings[j * count + n] = (ring, Array(positions.count - 4..<positions.count))
            }
            for extra in made.extras {
                positions.append(extra)
                aims.append(Aim(anchor: p[j], distance: 1.1 * room(j, made.rings, along: Self.unit(extra - p[j])), joint: j))
                ids.append(positions.count - 1)
            }
            faces += made.faces.map { $0.map { ids[$0] } }
        }
        // Runs of links from joints and free ends to the next joint or free end.
        var done = Set<EdgeKey>()
        for start in 0..<count where neighbours[start].count != 2 {
            if neighbours[start].isEmpty {
                let c = p[start], h = r[start]
                positions += [(-1, -1, -1), (1, -1, -1), (1, 1, -1), (-1, 1, -1), (-1, -1, 1), (1, -1, 1), (1, 1, 1), (-1, 1, 1)]
                    .map { c + D3($0.0, $0.1, $0.2) * h }
                aims += Array(repeating: Aim(anchor: c, distance: h), count: 8)
                let b = positions.count - 8
                faces += [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]].map { $0.map { b + $0 } }
                continue
            }
            for next in neighbours[start] where !done.contains(EdgeKey(start, next)) {
                var run = [start, next]
                while neighbours[run.last!].count == 2 {
                    let v = run.last!, w = neighbours[v][0] == run[run.count - 2] ? neighbours[v][1] : neighbours[v][0]
                    run.append(w)
                }
                for k in 1..<run.count { done.insert(EdgeKey(run[k - 1], run[k])) }
                // Frames start from a joint when the run has one, so a free end never pulls on its twist.
                if neighbours[run[0]].count < 3 && neighbours[run.last!].count >= 3 { run.reverse() }
                try tube(run, jointRings: jointRings, positions: &positions, faces: &faces, aims: &aims)
            }
        }
        // Fit, then measure each joint's nearest wall on the surface subdivided twice. Where it is
        // short of the radius, scale up the targets of that joint's vertices that face the short
        // spot, most for those facing it squarely, and fit again; at most four times, never past 1.6.
        var scale = [Double](repeating: 1, count: aims.count), fit = positions
        for round in 0...4 {
            let scaled = aims.indices.map { k -> Aim in
                var aim = aims[k]
                aim.distance *= scale[k]
                return aim
            }
            fit = Self.fitted(positions, faces: faces, rays: rays(positions, scaled), size: size)
            if round == 4 { break }
            let tree = SurfaceTree(try Self.mesh(fit, faces, size: size).subdivided(levels: 2))
            var settled = true
            for j in 0..<count where neighbours[j].count >= 3 && (mirror.map { $0.map[j] >= j } ?? true) {
                guard let hit = tree.closest(to: V3(p[j])), hit.distance > 0 else { continue }
                let ratio = Double(hit.distance) / r[j]
                guard ratio < 0.98 else { continue }
                settled = false
                let u = Self.unit(D3(hit.position) - p[j])
                // The twin joint gets the mirrored push; a joint on the mirror plane faces both halves at once.
                var pushes = [(j, [u])]
                if let m = mirror {
                    if m.map[j] != j { pushes.append((m.map[j], [Self.mirrored(u, m)])) } else { pushes = [(j, [u, Self.mirrored(u, m)])] }
                }
                for (joint, towards) in pushes {
                    for k in aims.indices where aims[k].joint == joint {
                        let d = Self.unit(positions[k] - p[joint])
                        let facing = pow(towards.map { max(0, Self.dot(d, $0)) }.max()!, 4)
                        scale[k] = min(scale[k] * (1 + (1 / ratio - 1) * facing * 1.5), 1.6)
                    }
                }
            }
            if settled { break }
        }
        positions = fit
        if let m = mirror { Self.snap(&positions, m, size: size) }
        return try Self.mesh(positions, faces, size: size)
    }

    static func mesh(_ positions: [D3], _ faces: [[Int]], size: Double) throws -> PolyMesh {
        var builder = PolyBuilder(positions: positions.map { V3($0) })
        for face in faces {
            builder.face(face, Self.projected(face.map { positions[$0] }, size: size), part: 0)
        }
        return try builder.build()
    }

    static func mirrored(_ v: D3, _ m: Mirror) -> D3 {
        var v = v
        v[m.axis] = -v[m.axis]
        return v
    }

    /// One run of links: a ring at each point between its ends (three round a
    /// sharp bend), the joint rings or end rings at its ends, quads between
    /// them. A free end that is not flat gets one more ring, half as wide,
    /// 0.85 of a radius past its point, so the end wraps round the point
    /// instead of stopping at it.
    private func tube(_ run: [Int], jointRings: [Int: (ring: Ring, ids: [Int])],
                      positions: inout [D3], faces: inout [[Int]], aims: inout [Aim]) throws {
        let count = p.count, last = run.count - 1
        let first = jointRings[run[0] * count + run[1]], final = jointRings[run[last] * count + run[last - 1]]
        var rings: [Ring] = [], ringAims: [Aim?] = []
        for (i, v) in run.enumerated() {
            if i == 0, let joint = first {
                rings.append(joint.ring)
                ringAims.append(nil)
            } else if i == last, let joint = final {
                var ring = joint.ring
                ring.t = -ring.t
                rings.append(ring)
                ringAims.append(nil)
            } else if i == 0 || i == last {
                let t = Self.unit(i == 0 ? p[run[1]] - p[v] : p[v] - p[run[i - 1]])
                let ring = Ring(center: p[v], t: t, s: preferred(t), radius: r[v]), aim = Aim(anchor: p[v], distance: r[v], slide: true)
                var tip = ring
                tip.center = p[v] + t * (i == 0 ? -r[v] : r[v]) * 0.85
                tip.radius = r[v] / 2
                let cap = Aim(anchor: p[v], distance: r[v] * 1.02)
                if flat.contains(v) {
                    rings.append(ring)
                    ringAims.append(aim)
                } else {
                    rings += i == 0 ? [tip, ring] : [ring, tip]
                    ringAims += i == 0 ? [cap, aim] : [aim, cap]
                }
            } else {
                let before = run[i - 1], after = run[i + 1]
                let into = Self.unit(p[v] - p[before]), out = Self.unit(p[after] - p[v])
                let t = Self.unit(into + out)
                guard t != .zero else { throw ModelingError("skin turns straight back on itself at point \(v)") }
                // A bend of more than about 8 degrees gets a square ring a radius before and after it, as
                // far as half the room to the rings beside it allows; a ring of less than a quarter radius is left out.
                let sharp = Self.dot(into, out) < 0.99, lenA = length(before, v), lenB = length(v, after)
                let roomA = Self.dot(p[v] - rings.last!.center, into)
                let roomB = i + 1 == last && final != nil ? Self.dot(final!.ring.center - p[v], out) : 0.8 * lenB
                let dA = min(r[v], 0.4 * lenA, 0.5 * roomA), dB = min(r[v], 0.4 * lenB, 0.5 * roomB)
                if sharp && dA >= 0.25 * r[v] {
                    let c = p[v] - into * dA, radius = r[v] + (r[before] - r[v]) * dA / lenA
                    rings.append(Ring(center: c, t: into, s: preferred(into), radius: radius))
                    ringAims.append(Aim(anchor: c, distance: radius, slide: true))
                }
                // Widen across the bend as a mitre does, at most twice.
                rings.append(Ring(center: p[v], t: t, s: preferred(t), radius: r[v], bend: Self.unit(out - into),
                                  widen: 1 / max(Self.dot(t, out), 0.5)))
                // The wall round a bend: where the tubes of both links and the ball of the point end.
                ringAims.append(Aim(anchor: p[v], distance: r[v], shapes: [
                    SkinShape(p[v], r[v], p[v], r[v]), SkinShape(p[before], r[before], p[v], r[v]), SkinShape(p[v], r[v], p[after], r[after])],
                    slide: true))
                if sharp && dB >= 0.25 * r[v] {
                    let c = p[v] + out * dB, radius = r[v] + (r[after] - r[v]) * dB / lenB
                    rings.append(Ring(center: c, t: out, s: preferred(out), radius: radius))
                    ringAims.append(Aim(anchor: c, distance: radius, slide: true))
                }
            }
        }
        let end = rings.count - 1
        // Carry the first ring's side along the run without twisting, then spread the turn the far end needs.
        var sides = [rings[0].s], along = [0.0]
        for i in 1...end {
            let v1 = rings[i].center - rings[i - 1].center, c1 = Self.dot(v1, v1)
            let s = sides[i - 1], tPrev = rings[i - 1].t
            let sl = s - v1 * (2 / c1 * Self.dot(v1, s)), tl = tPrev - v1 * (2 / c1 * Self.dot(v1, tPrev))
            let v2 = rings[i].t - tl, c2 = Self.dot(v2, v2)
            let carried = c2 > 1e-24 ? sl - v2 * (2 / c2 * Self.dot(v2, sl)) : sl
            sides.append(Self.unit(carried - rings[i].t * Self.dot(carried, rings[i].t)))
            along.append(along[i - 1] + c1.squareRoot())
        }
        let t = rings[end].t, target = rings[end].s, carried = sides[end]
        let turn = final == nil ? 0 : atan2(Self.dot(Self.cross(carried, target), t), Self.dot(carried, target))
        let quarters = (turn / (.pi / 2)).rounded(), twist = turn - quarters * .pi / 2
        let shift = ((Int(quarters) % 4) + 4) % 4
        var ids: [[Int]] = []
        for i in 0...end {
            if i == 0, let joint = first {
                ids.append(joint.ids)
            } else if i == end, let joint = final {
                // This ring's corner c is the joint ring's corner 3 − (c − shift), its frame being reversed and turned.
                ids.append((0..<4).map { c in joint.ids[3 - ((c - shift + 4) % 4)] })
            } else {
                var ring = rings[i]
                ring.s = Self.rotate(sides[i], about: ring.t, by: twist * along[i] / max(along[end], 1e-30))
                positions += ring.corners
                aims += Array(repeating: ringAims[i]!, count: 4)
                ids.append(Array(positions.count - 4..<positions.count))
            }
        }
        for i in 0..<end {
            let a = ids[i], b = ids[i + 1]
            for c in 0..<4 { faces.append([a[c], a[(c + 1) % 4], b[(c + 1) % 4], b[c]]) }
        }
        if first == nil { faces.append(ids[0].reversed()) }
        if final == nil { faces.append(ids[end]) }
    }

    // MARK: Fitting

    /// Each vertex's ray, from its anchor through it, and how far along it the surface should be:
    /// the aim's distance, or where the ray leaves the aim's shapes.
    func rays(_ positions: [D3], _ aims: [Aim]) -> [Ray] {
        zip(positions, aims).map { position, aim in
            let direction = Self.unit(position - aim.anchor)
            guard direction != .zero else { return Ray(anchor: position, direction: .zero, distance: 0, start: position) }
            var reach = aim.distance
            if !aim.shapes.isEmpty, let leaves = SkinShape.exit(aim.shapes, from: aim.anchor, along: direction) { reach = leaves }
            return Ray(anchor: aim.anchor, direction: direction, distance: reach, slide: aim.slide, atLeast: aim.atLeast,
                       start: aim.atLeast ? position : aim.anchor + direction * reach)
        }
    }

    struct Ray {
        var anchor: D3, direction: D3, distance: Double
        var slide = false, atLeast = false
        var start: D3
    }

    /// Positions whose Catmull-Clark limit points lie their ray's distance out
    /// along it: start at that distance and move each vertex by what its limit
    /// point misses, until every miss is under a millionth of the size. A
    /// vertex that slides moves only along its ray, so a ring keeps its place
    /// and only widens or narrows; one held at least that far never moves in.
    static func fitted(_ positions: [D3], faces: [[Int]], rays: [Ray], size: Double) -> [D3] {
        let n = positions.count
        var around = [[Int]](repeating: [], count: n), linked = [[Int]](repeating: [], count: n)
        for (f, face) in faces.enumerated() {
            for (k, v) in face.enumerated() {
                around[v].append(f)
                linked[v] += [face[(k + 1) % face.count], face[(k + face.count - 1) % face.count]]
            }
        }
        // The limit point of a vertex of valence m, with face centroids c and edge neighbours e:
        // ((m² − m) v + 2 Σe + 4 Σc) / (m (m + 5)), exact for quads.
        var stencils: [[(Int, Double)]] = []
        stencils.reserveCapacity(n)
        for v in 0..<n {
            let edges = Array(Set(linked[v])).sorted(), m = Double(edges.count)
            guard edges.count >= 3 else { stencils.append([(v, 1)]); continue }
            var weight: [Int: Double] = [v: (m * m - m) / (m * (m + 5))]
            for e in edges { weight[e, default: 0] += 2 / (m * (m + 5)) }
            for f in around[v] {
                let share = 4 / (m * (m + 5)) / Double(faces[f].count)
                for c in faces[f] { weight[c, default: 0] += share }
            }
            stencils.append(weight.keys.sorted().map { ($0, weight[$0]!) })
        }
        var x = rays.map(\.start)
        for _ in 0..<400 {
            var worst = 0.0, next = x
            for v in 0..<n where rays[v].direction != .zero {
                let ray = rays[v]
                var limit = D3.zero
                for (w, weight) in stencils[v] { limit += x[w] * weight }
                var miss = ray.anchor + ray.direction * ray.distance - limit
                if ray.slide { miss = ray.direction * Self.dot(miss, ray.direction) }
                if ray.atLeast && Self.dot(miss, ray.direction) <= 0 { continue }
                worst = max(worst, (miss * miss).sum().squareRoot())
                next[v] = x[v] + miss
            }
            // A cage the limit map cannot settle keeps its unfitted positions.
            guard worst.isFinite, worst < 10 * size else { return positions }
            x = next
            if worst < 1e-6 * size { break }
        }
        return x
    }

    /// Make mirrored vertices exact mirror images, when every vertex has a twin.
    static func snap(_ positions: inout [D3], _ m: Mirror, size: Double) {
        let tolerance = 1e-5 * size, cell = 4 * tolerance
        func key(_ q: D3) -> SIMD3<Int> { SIMD3<Int>(Int((q.x / cell).rounded(.down)), Int((q.y / cell).rounded(.down)), Int((q.z / cell).rounded(.down))) }
        var grid: [SIMD3<Int>: [Int]] = [:]
        for (v, q) in positions.enumerated() { grid[key(q), default: []].append(v) }
        var twin = [Int](repeating: -1, count: positions.count)
        for (v, q) in positions.enumerated() {
            let image = reflect(q, m), k = key(image)
            var best = -1, nearest = tolerance
            for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                for w in grid[k &+ SIMD3(dx, dy, dz)] ?? [] {
                    let d = positions[w] - image, distance = (d * d).sum().squareRoot()
                    if distance < nearest || (distance == nearest && w < best) { (best, nearest) = (w, distance) }
                }
            } } }
            guard best >= 0 else { return }
            twin[v] = best
        }
        guard twin.indices.allSatisfy({ twin[twin[$0]] == $0 }) else { return }
        for v in positions.indices where twin[v] >= v {
            if twin[v] == v { positions[v][m.axis] = m.center } else { positions[twin[v]] = reflect(positions[v], m) }
        }
    }

    /// Texture coordinates by projecting each face along its main axis, a meter to `1 / size` of the map.
    static func projected(_ corners: [D3], size: Double) -> [V2] {
        var normal = D3.zero
        for k in corners.indices { normal += cross(corners[k], corners[(k + 1) % corners.count]) }
        let a = D3(abs(normal.x), abs(normal.y), abs(normal.z))
        let (u, v) = a.x >= a.y && a.x >= a.z ? (2, 1) : a.y >= a.z ? (0, 2) : (0, 1)
        return corners.map { V2(Float($0[u] / size + 0.5), Float($0[v] / size + 0.5)) }
    }
}

/// The convex hull of a few points as polygons: every plane through three
/// points that leaves no point outside, with all the points within a hair of
/// it, makes one face. Points that are not true corners of their face, such as
/// one inside it or on an edge, are not marked as corners.
struct SkinHull {
    var facets: [[Int]] = []
    var normals: [D3] = []
    var corner: [Bool]
    var closed = true

    init(_ q: [D3]) {
        let n = q.count, scale = max(q.map { ($0 * $0).sum().squareRoot() }.max() ?? 1, 1e-12)
        let eps = 1e-9 * scale
        corner = [Bool](repeating: false, count: n)
        var seen = Set<[Int]>(), strict = [Bool](repeating: true, count: n)
        for i in 0..<n { for j in (i + 1)..<n { for k in (j + 1)..<n {
            let raw = SkinMesher.cross(q[j] - q[i], q[k] - q[i]), size = (raw * raw).sum().squareRoot()
            guard size > 1e-10 * scale * scale else { continue }
            let normal = raw / size
            var above = false, below = false
            for m in 0..<n {
                let d = SkinMesher.dot(normal, q[m] - q[i])
                if d > eps { above = true } else if d < -eps { below = true }
                if above && below { break }
            }
            guard above != below else { continue }
            let outward = above ? -normal : normal
            let members = (0..<n).filter { abs(SkinMesher.dot(normal, q[$0] - q[i])) <= eps }
            guard seen.insert(members).inserted else { continue }
            // Order the face counter-clockwise seen from outside.
            let centre = members.reduce(D3.zero) { $0 + q[$1] } / Double(members.count)
            let e1 = SkinMesher.unit(q[members[0]] - centre), e2 = SkinMesher.cross(outward, e1)
            var angles: [(Int, Double)] = []
            for m in members {
                let d = q[m] - centre
                let y: Double = SkinMesher.dot(d, e2), x: Double = SkinMesher.dot(d, e1)
                angles.append((m, atan2(y, x)))
            }
            angles.sort { $0.1 < $1.1 || ($0.1 == $1.1 && $0.0 < $1.0) }
            let ordered = angles.map(\.0)
            var convex = true
            for c in ordered.indices {
                let a = q[ordered[c]], b = q[ordered[(c + 1) % ordered.count]], d = q[ordered[(c + 2) % ordered.count]]
                if SkinMesher.dot(SkinMesher.cross(b - a, d - b), outward) <= 1e-12 * scale * scale { convex = false }
            }
            if !convex { for m in members { strict[m] = false } }
            facets.append(ordered)
            normals.append(outward)
        } } }
        for facet in facets { for m in facet { corner[m] = strict[m] } }
        // Every side must be met once each way, or the hair-thin tolerance split a face inconsistently.
        var sides: [Int: Int] = [:]
        for facet in facets { for c in facet.indices { sides[facet[c] * n + facet[(c + 1) % facet.count], default: 0] += 1 } }
        for facet in facets {
            for c in facet.indices {
                let a = facet[c], b = facet[(c + 1) % facet.count]
                if sides[a * n + b] != 1 || sides[b * n + a] != 1 { closed = false }
            }
        }
    }
}

/// A ball, or the solid between two balls on a link whose width across the
/// link changes evenly from one radius to the other, cut square at both ends:
/// what a skin's surface should wrap at a point and along a link.
struct SkinShape {
    let a: D3, ra: Double, b: D3, rb: Double

    init(_ a: D3, _ ra: Double, _ b: D3, _ rb: Double) {
        (self.a, self.ra, self.b, self.rb) = (a, ra, b, rb)
    }

    /// Where the ray from `origin` along unit `direction` first leaves the
    /// union of `shapes`, if the origin is inside one of them.
    static func exit(_ shapes: [SkinShape], from origin: D3, along direction: D3) -> Double? {
        let spans = shapes.compactMap { $0.span(from: origin, along: direction) }.sorted { $0.0 < $1.0 || ($0.0 == $1.0 && $0.1 < $1.1) }
        var end = 0.0
        for (enter, leave) in spans {
            guard enter <= end + 1e-12 else { break }
            end = max(end, leave)
        }
        return end > 0 ? end : nil
    }

    /// The part of the ray, t ≥ 0, inside this shape. It is convex, so the
    /// part is one interval: found by searching for the deepest point and
    /// then bisecting toward each side.
    func span(from o: D3, along d: D3) -> (Double, Double)? {
        let axis = b - a, length = (axis * axis).sum().squareRoot()
        if length < 1e-12 {
            let w = o - a, half = SkinMesher.dot(w, d), c = SkinMesher.dot(w, w) - ra * ra, disc = half * half - c
            guard disc >= 0 else { return nil }
            let root = disc.squareRoot(), leave = -half + root
            guard leave > 0 else { return nil }
            return (max(-half - root, 0), leave)
        }
        let u = axis / length, slope = (rb - ra) / length
        let w = o - a, s0 = SkinMesher.dot(w, u), ds = SkinMesher.dot(d, u)
        let reach = (w * w).sum().squareRoot() + length + 2 * max(ra, rb)
        var low = 0.0, high = reach
        if abs(ds) < 1e-12 {
            guard s0 >= 0, s0 <= length else { return nil }
        } else {
            let t0 = -s0 / ds, t1 = (length - s0) / ds
            low = max(low, min(t0, t1))
            high = min(high, max(t0, t1))
        }
        guard low <= high else { return nil }
        // How far outside the cone round the axis a point of the ray is; negative inside.
        func outside(_ t: Double) -> Double {
            let q = w + d * t, along = SkinMesher.dot(q, u), across = q - u * along
            return (across * across).sum().squareRoot() - (ra + slope * along)
        }
        var (x0, x1) = (low, high)
        let golden = (5.0.squareRoot() - 1) / 2
        for _ in 0..<100 {
            let m0 = x1 - golden * (x1 - x0), m1 = x0 + golden * (x1 - x0)
            if outside(m0) <= outside(m1) { x1 = m1 } else { x0 = m0 }
        }
        let deepest = (x0 + x1) / 2
        guard outside(deepest) <= 0 else { return nil }
        func edge(_ inside: Double, _ beyond: Double) -> Double {
            if outside(beyond) <= 0 { return beyond }
            var (i, o) = (inside, beyond)
            for _ in 0..<64 { let m = (i + o) / 2; if outside(m) <= 0 { i = m } else { o = m } }
            return i
        }
        return (edge(deepest, low), edge(deepest, high))
    }
}
