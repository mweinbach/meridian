import Foundation

/// Builds the cage of a `SkinGraph`.
///
/// Every point of two links gets a square ring across the bisector of its
/// links, widened along the bend so the tube keeps its width round a corner.
/// A point of three or more links gets one ring on each link, as near as the
/// convex hull of all of them leaves each ring a face of its own; the hull,
/// less those faces, is the joint, its triangles paired into quads. Runs of
/// rings between joints and free ends are carried by rotation-minimizing
/// frames, with the twist needed to meet the next joint spread evenly along
/// the run. A free end closes with one quad across its last ring, and a point
/// with no links is a cube.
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

    let graph: SkinGraph
    var p: [D3]
    var r: [Double]
    var neighbours: [[Int]]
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

    /// The joint at point `j`. Its triangles do not always pair up into
    /// quads, so it tries the rings turned an eighth, then points on the
    /// joint's own sphere along the axes the mirror keeps, fewest first, which
    /// change which faces the hull has, and takes the first that pairs every triangle.
    func joint(_ j: Int) throws -> Joint {
        var best: Joint?, placed: [Double: [Ring]] = [:]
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
                if placed[roll] == nil { placed[roll] = rings(j, roll: roll) ?? [] }
                guard let rings = placed[roll], !rings.isEmpty, let made = hub(j, rings, poles: extra) else { continue }
                if made.triangles == 0 { return made }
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
        var positions: [D3] = [], faces: [[Int]] = []
        func add(_ ring: Ring) -> [Int] {
            positions += ring.corners
            return Array(positions.count - 4..<positions.count)
        }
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
                let ring = add(made.rings[k])
                ids += ring
                jointRings[j * count + n] = (made.rings[k], ring)
            }
            positions += made.extras
            ids += Array(positions.count - made.extras.count..<positions.count)
            faces += made.faces.map { $0.map { ids[$0] } }
        }
        // Runs of links from joints and free ends to the next joint or free end.
        var done = Set<EdgeKey>()
        for start in 0..<count where neighbours[start].count != 2 {
            if neighbours[start].isEmpty {
                let c = p[start], h = r[start]
                positions += [(-1, -1, -1), (1, -1, -1), (1, 1, -1), (-1, 1, -1), (-1, -1, 1), (1, -1, 1), (1, 1, 1), (-1, 1, 1)]
                    .map { c + D3($0.0, $0.1, $0.2) * h }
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
                try tube(run, jointRings: jointRings, positions: &positions, faces: &faces)
            }
        }
        if let m = mirror { Self.snap(&positions, m, size: size) }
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

    /// One run of links: a ring at each point between its ends, the joint rings or end rings at its ends, quads between them.
    private func tube(_ run: [Int], jointRings: [Int: (ring: Ring, ids: [Int])],
                      positions: inout [D3], faces: inout [[Int]]) throws {
        let count = p.count, last = run.count - 1
        var rings: [Ring] = []
        for (i, v) in run.enumerated() {
            if i == 0, let joint = jointRings[v * count + run[1]] {
                rings.append(joint.ring)
            } else if i == last, let joint = jointRings[v * count + run[i - 1]] {
                var ring = joint.ring
                ring.t = -ring.t
                rings.append(ring)
            } else if i == 0 || i == last {
                let t = Self.unit(i == 0 ? p[run[1]] - p[v] : p[v] - p[run[i - 1]])
                rings.append(Ring(center: p[v], t: t, s: preferred(t), radius: r[v]))
            } else {
                let into = Self.unit(p[v] - p[run[i - 1]]), out = Self.unit(p[run[i + 1]] - p[v])
                let t = Self.unit(into + out)
                guard t != .zero else { throw ModelingError("skin turns straight back on itself at point \(v)") }
                // Widen across the bend as a mitre does, at most twice.
                rings.append(Ring(center: p[v], t: t, s: preferred(t), radius: r[v], bend: Self.unit(out - into),
                                  widen: 1 / max(Self.dot(t, out), 0.5)))
            }
        }
        // Carry the first ring's side along the run without twisting, then spread the turn the far end needs.
        var sides = [rings[0].s], along = [0.0]
        for i in 1...last {
            let v1 = rings[i].center - rings[i - 1].center, c1 = Self.dot(v1, v1)
            let s = sides[i - 1], tPrev = rings[i - 1].t
            let sl = s - v1 * (2 / c1 * Self.dot(v1, s)), tl = tPrev - v1 * (2 / c1 * Self.dot(v1, tPrev))
            let v2 = rings[i].t - tl, c2 = Self.dot(v2, v2)
            let carried = c2 > 1e-24 ? sl - v2 * (2 / c2 * Self.dot(v2, sl)) : sl
            sides.append(Self.unit(carried - rings[i].t * Self.dot(carried, rings[i].t)))
            along.append(along[i - 1] + c1.squareRoot())
        }
        let t = rings[last].t, target = rings[last].s, carried = sides[last]
        let free = jointRings[run[last] * count + run[last - 1]] == nil
        let turn = free ? 0 : atan2(Self.dot(Self.cross(carried, target), t), Self.dot(carried, target))
        let quarters = (turn / (.pi / 2)).rounded(), twist = turn - quarters * .pi / 2
        let shift = ((Int(quarters) % 4) + 4) % 4
        var ids: [[Int]] = []
        for i in 0...last {
            if i == 0, let joint = jointRings[run[0] * count + run[1]] {
                ids.append(joint.ids)
            } else if i == last, let joint = jointRings[run[i] * count + run[i - 1]] {
                // This ring's corner c is the joint ring's corner 3 − (c − shift), its frame being reversed and turned.
                ids.append((0..<4).map { c in joint.ids[3 - ((c - shift + 4) % 4)] })
            } else {
                var ring = rings[i]
                ring.s = Self.rotate(sides[i], about: ring.t, by: twist * along[i] / max(along[last], 1e-30))
                positions += ring.corners
                ids.append(Array(positions.count - 4..<positions.count))
            }
        }
        for i in 0..<last {
            let a = ids[i], b = ids[i + 1]
            for c in 0..<4 { faces.append([a[c], a[(c + 1) % 4], b[(c + 1) % 4], b[c]]) }
        }
        if jointRings[run[0] * count + run[1]] == nil { faces.append(ids[0].reversed()) }
        if jointRings[run[last] * count + run[last - 1]] == nil { faces.append(ids[last]) }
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
