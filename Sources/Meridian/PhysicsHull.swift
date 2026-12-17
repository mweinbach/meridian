import Foundation

/// Incremental convex hull that always takes the point farthest outside the
/// current hull. Stopping at a vertex budget therefore leaves the best inner
/// approximation that many points allow, and the distance of the point it
/// would have taken next is the error of the fit. Ties go to the lowest
/// index, so the same points give the same hull on every platform.
struct HullBuilder {
    private struct Face {
        var a, b, c: Int
        var normal: D3
        var offset: Double
        var outside: [Int32] = []
        var farthest = -1
        var reach = 0.0
        var alive = true
    }

    private let points: [D3]
    private var faces: [Face] = []
    private var used: [Int] = []
    private let tolerance: Double
    /// Diagonal of the points' bounding box.
    let span: Double
    /// Largest distance of a source point outside the finished hull.
    private(set) var error = 0.0

    /// Nil when the points span no volume: fewer than four, or all on one plane.
    init?(_ points: [D3], budget: Int) {
        self.points = points
        guard points.count >= 4 else { return nil }
        var low = points[0], high = low
        for p in points {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        let extent = (high - low).norm
        span = extent
        // Source meshes are single precision. Anything nearer the hull than
        // this is rounding, and spending the budget on it buys slivers.
        tolerance = extent * 1e-6
        guard extent > 0, let seed = Self.simplex(points, extent * 1e-5) else { return nil }
        used = seed
        let inside = (points[seed[0]] + points[seed[1]] + points[seed[2]] + points[seed[3]]) * 0.25
        for (a, b, c) in [(0, 1, 2), (0, 3, 1), (1, 3, 2), (2, 3, 0)] {
            var face = plane(seed[a], seed[b], seed[c])
            if (face.normal * inside).sum() > face.offset {
                face = plane(seed[a], seed[c], seed[b])
            }
            faces.append(face)
        }
        for i in points.indices { assign(Int32(i), among: 0..<4) }
        while used.count < budget, let (face, point) = next() { add(point, seenFrom: face) }
        for face in faces where face.alive { error = max(error, face.reach) }
    }

    private static func simplex(_ points: [D3], _ limit: Double) -> [Int]? {
        var a = 0
        for i in points.indices where points[i].x < points[a].x { a = i }
        var b = a, reach = 0.0
        for i in points.indices {
            let d = (points[i] - points[a]).norm
            if d > reach { reach = d; b = i }
        }
        guard reach > limit else { return nil }
        let axis = (points[b] - points[a]) / reach
        var c = a
        reach = 0
        for i in points.indices {
            let d = (points[i] - points[a]).crossed(with: axis).norm
            if d > reach { reach = d; c = i }
        }
        guard reach > limit else { return nil }
        var normal = axis.crossed(with: points[c] - points[a])
        normal /= normal.norm
        var d = a
        reach = 0
        for i in points.indices {
            let h = abs((points[i] - points[a]).projected(on: normal))
            if h > reach { reach = h; d = i }
        }
        return reach > limit ? [a, b, c, d] : nil
    }

    private func plane(_ a: Int, _ b: Int, _ c: Int) -> Face {
        var n = (points[b] - points[a]).crossed(with: points[c] - points[a])
        let length = n.norm
        if length > 0 { n /= length }
        return Face(a: a, b: b, c: c, normal: n, offset: (n * points[a]).sum())
    }

    /// Give a point to the face it lies farthest outside of. A point inside
    /// every face is inside the hull for good, because the hull only grows.
    private mutating func assign(_ point: Int32, among range: Range<Int>) {
        var best = -1, reach = tolerance
        let p = points[Int(point)]
        for f in range where faces[f].alive {
            let d = (faces[f].normal * p).sum() - faces[f].offset
            if d > reach { reach = d; best = f }
        }
        guard best >= 0 else { return }
        faces[best].outside.append(point)
        if reach > faces[best].reach { faces[best].reach = reach; faces[best].farthest = Int(point) }
    }

    private func next() -> (face: Int, point: Int)? {
        var best = -1, reach = 0.0
        for (f, face) in faces.enumerated() where face.alive && face.reach > reach {
            reach = face.reach
            best = f
        }
        return best < 0 ? nil : (best, faces[best].farthest)
    }

    private mutating func add(_ point: Int, seenFrom first: Int) {
        let p = points[point]
        // Flood from the face that owns the point. Testing every face alone
        // can pick up a second patch across the hull through rounding, and
        // the cone raised over two patches would cut through itself.
        var visible = [first], seen = Set([first]), edges = [UInt64: Int]()
        for (f, face) in faces.enumerated() where face.alive {
            for (u, v) in [(face.a, face.b), (face.b, face.c), (face.c, face.a)] { edges[UInt64(u) << 32 | UInt64(v)] = f }
        }
        var cursor = 0
        while cursor < visible.count {
            let face = faces[visible[cursor]]
            cursor += 1
            for (u, v) in [(face.a, face.b), (face.b, face.c), (face.c, face.a)] {
                guard let n = edges[UInt64(v) << 32 | UInt64(u)], !seen.contains(n),
                      (faces[n].normal * p).sum() - faces[n].offset > 0 else { continue }
                seen.insert(n)
                visible.append(n)
            }
        }
        var orphans = [Int32]()
        let start = faces.count
        for f in visible {
            let face = faces[f]
            for (u, v) in [(face.a, face.b), (face.b, face.c), (face.c, face.a)] {
                if let n = edges[UInt64(v) << 32 | UInt64(u)], seen.contains(n) { continue }
                faces.append(plane(u, v, point))
            }
            orphans.append(contentsOf: face.outside)
            faces[f].alive = false
            faces[f].outside = []
            faces[f].reach = 0
        }
        used.append(point)
        for orphan in orphans where Int(orphan) != point { assign(orphan, among: start..<faces.count) }
    }

    /// Triangles of the finished hull, indexing the source points.
    var triangles: [(Int, Int, Int)] { faces.filter(\.alive).map { ($0.a, $0.b, $0.c) } }
    var normals: [D3] { faces.filter(\.alive).map(\.normal) }
}

extension ConvexHull {
    /// Hull of a point set with at most `budget` vertices, and the farthest
    /// a point was left outside it. Nil when the points enclose no volume.
    static func build(_ points: [D3], budget: Int) -> (hull: ConvexHull, error: Double)? {
        guard let builder = HullBuilder(points, budget: budget) else { return nil }
        let triangles = builder.triangles, normals = builder.normals
        var twin = [UInt64: Int]()
        for (f, t) in triangles.enumerated() {
            for (u, v) in [(t.0, t.1), (t.1, t.2), (t.2, t.0)] { twin[UInt64(u) << 32 | UInt64(v)] = f }
        }
        // Merge triangles that share a plane into one polygon. The test is
        // against the seed, never chained, so a gentle curve cannot creep
        // into a single face.
        var group = [Int](repeating: -1, count: triangles.count), loops = [Int32](), faces = [ConvexHull.Face]()
        var keep = [Int: Int32](), vertices = [D3]()
        func index(_ source: Int) -> Int32 {
            if let i = keep[source] { return i }
            let i = Int32(vertices.count)
            keep[source] = i
            vertices.append(points[source])
            return i
        }
        let flat = builder.span * 1e-6
        for seed in triangles.indices where group[seed] < 0 {
            let n = normals[seed], offset = (n * points[triangles[seed].0]).sum()
            var members = [seed], cursor = 0
            group[seed] = seed
            while cursor < members.count {
                let t = triangles[members[cursor]]
                cursor += 1
                for (u, v) in [(t.0, t.1), (t.1, t.2), (t.2, t.0)] {
                    guard let f = twin[UInt64(v) << 32 | UInt64(u)], group[f] < 0, (normals[f] * n).sum() > 1 - 1e-9 else { continue }
                    let o = triangles[f]
                    guard [o.0, o.1, o.2].allSatisfy({ abs((n * points[$0]).sum() - offset) <= flat }) else { continue }
                    group[f] = seed
                    members.append(f)
                }
            }
            // Boundary edges of the group, chained into its outline.
            var following = [Int: Int](), start = Int.max
            for f in members {
                let t = triangles[f]
                for (u, v) in [(t.0, t.1), (t.1, t.2), (t.2, t.0)] {
                    if let other = twin[UInt64(v) << 32 | UInt64(u)], group[other] == seed { continue }
                    following[u] = v
                    start = min(start, u)
                }
            }
            var outline = [start]
            while let v = following[outline.last!], v != start, outline.count <= following.count { outline.append(v) }
            // A corner on a straight run is no corner of the solid.
            var corners = [Int]()
            for (i, v) in outline.enumerated() {
                let before = points[outline[(i + outline.count - 1) % outline.count]], after = points[outline[(i + 1) % outline.count]]
                let turn = (points[v] - before).crossed(with: after - points[v]).norm
                if turn > 1e-9 * (points[v] - before).norm * (after - points[v]).norm { corners.append(v) }
            }
            guard corners.count >= 3 else { continue }
            faces.append(ConvexHull.Face(normal: n, offset: offset, first: loops.count, count: corners.count))
            loops.append(contentsOf: corners.map(index))
        }
        guard faces.count >= 4 else { return nil }
        let mass = MassProperties(vertices: vertices, faces: faces, loops: loops)
        guard mass.volume > 0 else { return nil }
        return (ConvexHull(vertices: vertices, faces: faces, loops: loops, volume: mass.volume), builder.error)
    }
}

/// Volume, centroid and inertia of a closed polyhedron of uniform density,
/// summed over tetrahedra from the origin to each face triangle.
struct MassProperties {
    private(set) var volume = 0.0
    /// First moment; divide by `volume` for the centroid.
    private(set) var moment = D3.zero
    /// Second moments about the origin: ∫x², ∫y², ∫z² and ∫yz, ∫zx, ∫xy.
    private(set) var squares = D3.zero, products = D3.zero

    init() {}

    init(vertices: [D3], faces: [ConvexHull.Face], loops: [Int32]) {
        for face in faces {
            let a = vertices[Int(loops[face.first])]
            for k in 1..<(face.count - 1) {
                add(a, vertices[Int(loops[face.first + k])], vertices[Int(loops[face.first + k + 1])])
            }
        }
    }

    mutating func add(_ a: D3, _ b: D3, _ c: D3) {
        let v = (a * b.crossed(with: c)).sum() / 6
        volume += v
        moment += (a + b + c) * (v / 4)
        let s = a + b + c
        var square = a * a
        square += b * b
        square += c * c
        square += s * s
        squares += square * (v / 20)
        let yz = a.y * a.z + b.y * b.z + c.y * c.z + s.y * s.z
        let zx = a.z * a.x + b.z * b.x + c.z * c.x + s.z * s.x
        let xy = a.x * a.y + b.x * b.y + c.x * c.y + s.x * s.y
        products += D3(yz, zx, xy) * (v / 20)
    }

    mutating func add(_ other: MassProperties) {
        volume += other.volume
        moment += other.moment
        squares += other.squares
        products += other.products
    }

    var center: D3 { volume > 0 ? moment / volume : .zero }

    /// Principal frame at the centroid: the turn from it to the source axes
    /// and the squared radii of gyration about each of its axes. A tensor
    /// that is already diagonal keeps the source axes and returns no turn.
    var principal: (tilt: Quaternion?, gyration: D3) {
        let c = center
        // Covariance about the centroid, per unit volume.
        let xx = squares.x / volume - c.x * c.x, yy = squares.y / volume - c.y * c.y, zz = squares.z / volume - c.z * c.z
        let yz = products.x / volume - c.y * c.z, zx = products.y / volume - c.z * c.x, xy = products.z / volume - c.x * c.y
        var m = [[yy + zz, -xy, -zx], [-xy, zz + xx, -yz], [-zx, -yz, xx + yy]]
        let scale = m[0][0] + m[1][1] + m[2][2]
        if max(abs(xy), abs(yz), abs(zx)) <= 1e-9 * scale { return (nil, D3(m[0][0], m[1][1], m[2][2])) }
        // Cyclic Jacobi rotations. Only arithmetic and square roots, so the
        // frame is the same to the last bit wherever it is computed.
        var v: [[Double]] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        for _ in 0..<32 {
            if max(abs(m[0][1]), abs(m[0][2]), abs(m[1][2])) <= 1e-15 * scale { break }
            for (p, q) in [(0, 1), (0, 2), (1, 2)] where m[p][q] != 0 {
                let theta = (m[q][q] - m[p][p]) / (2 * m[p][q])
                let t = (theta < 0 ? -1 : 1) / (abs(theta) + (theta * theta + 1).squareRoot())
                let cosine = 1 / (t * t + 1).squareRoot(), sine = t * cosine
                for k in 0..<3 {
                    let a = m[k][p], b = m[k][q]
                    m[k][p] = cosine * a - sine * b
                    m[k][q] = sine * a + cosine * b
                }
                for k in 0..<3 {
                    let a = m[p][k], b = m[q][k]
                    m[p][k] = cosine * a - sine * b
                    m[q][k] = sine * a + cosine * b
                }
                for k in 0..<3 {
                    let a = v[k][p], b = v[k][q]
                    v[k][p] = cosine * a - sine * b
                    v[k][q] = sine * a + cosine * b
                }
            }
        }
        let x = D3(v[0][0], v[1][0], v[2][0]), y = D3(v[0][1], v[1][1], v[2][1])
        // Rebuild the third axis so the frame is right-handed and exactly orthogonal.
        let z = x.crossed(with: y)
        return (Quaternion(x: x, y: y, z: z), D3(m[0][0], m[1][1], m[2][2]))
    }
}
