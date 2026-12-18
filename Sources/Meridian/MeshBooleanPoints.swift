import Foundation

/// A double with an absolute error bound. Predicates evaluate with these
/// first and fall back to integers only when the bound straddles zero.
struct MeshBooleanBound {
    var v, e: Double

    @inline(__always) init(_ v: Double, _ e: Double = 0) {
        self.v = v
        self.e = e
    }

    /// Twice the unit roundoff, which also covers rounding in the bounds themselves.
    static let unit = 0x1p-52

    @inline(__always) static func + (a: Self, b: Self) -> Self {
        let v = a.v + b.v
        return Self(v, a.e + b.e + abs(v) * unit)
    }

    @inline(__always) static func - (a: Self, b: Self) -> Self {
        let v = a.v - b.v
        return Self(v, a.e + b.e + abs(v) * unit)
    }

    @inline(__always) static func * (a: Self, b: Self) -> Self {
        let v = a.v * b.v
        return Self(v, abs(a.v) * b.e + abs(b.v) * a.e + a.e * b.e + abs(v) * unit)
    }

    /// Nil when uncertain. The floor keeps underflowed products uncertain.
    @inline(__always) var sign: Int? {
        let limit = e * 1.000001 + 1e-290
        return v > limit ? 1 : v < -limit ? -1 : nil
    }
}

/// Homogeneous rational point (x, y, z) / w with w > 0, in input units
/// scaled by a shared power of two that makes every input coordinate an integer.
struct MeshBooleanPoint {
    var x, y, z, w: MeshBooleanInteger

    @inline(__always) subscript(axis: Int) -> MeshBooleanInteger { axis == 0 ? x : axis == 1 ? y : z }
}

/// Every point of an arrangement: input vertices, then exact intersections.
/// Each geometric point has one id, so equality of ids is equality of points.
final class MeshBooleanPoints {
    typealias Z = MeshBooleanInteger

    let explicitCount: Int
    private(set) var approximate: [SIMD3<Double>]
    /// Absolute error of each approximation. Zero for input vertices.
    private(set) var bound: [Double]
    private var exactExplicit: [Int32: MeshBooleanPoint] = [:]
    private var exactImplicit: [MeshBooleanPoint] = []
    private let shift: Int
    private var alias: [Int32]
    private var registered: [Bool]
    private var cells: [SIMD3<Int64>: Int32] = [:]
    private var chain: [Int32]
    private let cell: Double
    private var largestBound = 0.0
    private(set) var exactEvaluations = 0

    init(_ positions: [V3]) {
        explicitCount = positions.count
        approximate = positions.map { SIMD3<Double>($0) }
        bound = [Double](repeating: 0, count: positions.count)
        alias = Array(0..<Int32(positions.count))
        registered = [Bool](repeating: false, count: positions.count)
        chain = [Int32](repeating: -1, count: positions.count)
        var lowestBit = 0, extent: Float = 0
        for p in positions {
            for axis in 0..<3 where p[axis] != 0 {
                let value = p[axis]
                let fraction = value.significandBitPattern | (value.isNormal ? 1 << 23 : 0)
                lowestBit = min(lowestBit, (value.isNormal ? Int(value.exponent) : -126) - 23 + fraction.trailingZeroBitCount)
                extent = max(extent, abs(value))
            }
        }
        shift = -lowestBit
        // Buckets far wider than any approximation error and far narrower than the model.
        cell = extent > 0 ? Double(extent) * 0x1p-30 : 1
    }

    var count: Int { approximate.count }

    func exact(_ id: Int32) -> MeshBooleanPoint {
        if Int(id) >= explicitCount { return exactImplicit[Int(id) - explicitCount] }
        if let known = exactExplicit[id] { return known }
        let p = approximate[Int(id)]
        let point = MeshBooleanPoint(x: Z(p.x, shiftedLeft: shift), y: Z(p.y, shiftedLeft: shift),
                                     z: Z(p.z, shiftedLeft: shift), w: Z(1))
        exactExplicit[id] = point
        return point
    }

    @inline(__always) private func isExplicit(_ id: Int32) -> Bool { Int(id) < explicitCount }

    // MARK: Predicates

    /// Sign of the turn a → b → c after dropping `axis`, seen with the next
    /// two axes as (u, v). Positive is counterclockwise.
    func orient2d(_ a: Int32, _ b: Int32, _ c: Int32, dropping axis: Int) -> Int {
        if a == b || b == c || a == c { return 0 }
        let u = (axis + 1) % 3, v = (axis + 2) % 3
        typealias B = MeshBooleanBound
        let p = approximate[Int(a)], q = approximate[Int(b)], r = approximate[Int(c)]
        let ep = bound[Int(a)], eq = bound[Int(b)], er = bound[Int(c)]
        let estimate = (B(q[u], eq) - B(p[u], ep)) * (B(r[v], er) - B(p[v], ep))
            - (B(q[v], eq) - B(p[v], ep)) * (B(r[u], er) - B(p[u], ep))
        if let sign = estimate.sign { return sign }
        exactEvaluations += 1
        if isExplicit(a) && isExplicit(b) && isExplicit(c) { return orient2dValue(a, b, c, dropping: axis).signum }
        let x = exact(a), y = exact(b), z = exact(c)
        let determinant = x[u] * (y[v] * z.w - z[v] * y.w) - x[v] * (y[u] * z.w - z[u] * y.w)
            + x.w * (y[u] * z[v] - z[u] * y[v])
        return determinant.signum
    }

    /// Exact doubled area of three input vertices in the projection.
    func orient2dValue(_ a: Int32, _ b: Int32, _ c: Int32, dropping axis: Int) -> Z {
        let u = (axis + 1) % 3, v = (axis + 2) % 3
        let x = exact(a), y = exact(b), z = exact(c)
        return (y[u] - x[u]) * (z[v] - x[v]) - (y[v] - x[v]) * (z[u] - x[u])
    }

    /// Positive when d lies on the side of plane abc that its
    /// counterclockwise normal points to.
    func orient3d(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32) -> Int {
        if d == a || d == b || d == c || a == b || b == c || a == c { return 0 }
        typealias B = MeshBooleanBound
        let p = approximate[Int(a)], ep = bound[Int(a)]
        func edge(_ id: Int32) -> (B, B, B) {
            let q = approximate[Int(id)], e = bound[Int(id)]
            return (B(q.x, e) - B(p.x, ep), B(q.y, e) - B(p.y, ep), B(q.z, e) - B(p.z, ep))
        }
        let (ux, uy, uz) = edge(b), (vx, vy, vz) = edge(c), (wx, wy, wz) = edge(d)
        let estimate = (uy * vz - uz * vy) * wx + (uz * vx - ux * vz) * wy + (ux * vy - uy * vx) * wz
        if let sign = estimate.sign { return sign }
        exactEvaluations += 1
        if isExplicit(a) && isExplicit(b) && isExplicit(c) && isExplicit(d) { return orient3dValue(a, b, c, d).signum }
        func triple(_ p: MeshBooleanPoint, _ q: MeshBooleanPoint, _ r: MeshBooleanPoint) -> Z {
            p.x * (q.y * r.z - q.z * r.y) - p.y * (q.x * r.z - q.z * r.x) + p.z * (q.x * r.y - q.y * r.x)
        }
        // Expanding the 4×4 homogeneous determinant along w. With unit
        // weights it equals minus the affine determinant of the edges.
        let x = exact(a), y = exact(b), z = exact(c), t = exact(d)
        let determinant = y.w * triple(x, z, t) + t.w * triple(x, y, z) - x.w * triple(y, z, t) - z.w * triple(x, y, t)
        return -determinant.signum
    }

    /// Exact signed volume (times six) spanned by four input vertices.
    func orient3dValue(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32) -> Z {
        let p = exact(a), q = exact(b), r = exact(c), s = exact(d)
        let ux = q.x - p.x, uy = q.y - p.y, uz = q.z - p.z
        let vx = r.x - p.x, vy = r.y - p.y, vz = r.z - p.z
        return (uy * vz - uz * vy) * (s.x - p.x) + (uz * vx - ux * vz) * (s.y - p.y) + (ux * vy - uy * vx) * (s.z - p.z)
    }

    /// Sign of a − b along one axis.
    func compare(_ a: Int32, _ b: Int32, axis: Int) -> Int {
        if a == b { return 0 }
        let d = approximate[Int(a)][axis] - approximate[Int(b)][axis]
        let limit = (bound[Int(a)] + bound[Int(b)]) * 1.000001
        if limit == 0 { return d > 0 ? 1 : d < 0 ? -1 : 0 }
        if d > limit + 1e-290 { return 1 }
        if d < -limit - 1e-290 { return -1 }
        exactEvaluations += 1
        let p = exact(a), q = exact(b)
        return Z.order(p[axis] * q.w, q[axis] * p.w)
    }

    /// Order by x, then y, then z. On any line this is order along the line.
    func lexicographic(_ a: Int32, _ b: Int32) -> Int {
        for axis in 0..<3 {
            let sign = compare(a, b, axis: axis)
            if sign != 0 { return sign }
        }
        return 0
    }

    /// An axis whose projection keeps triangle abc non-degenerate, and the
    /// sign of its projected area. Nil for exactly collinear corners.
    func projection(_ a: Int32, _ b: Int32, _ c: Int32) -> (axis: Int, sign: Int)? {
        let u = approximate[Int(b)] - approximate[Int(a)], v = approximate[Int(c)] - approximate[Int(a)]
        let n = SIMD3(abs(u.y * v.z - u.z * v.y), abs(u.z * v.x - u.x * v.z), abs(u.x * v.y - u.y * v.x))
        let biggest = max(n.x, n.y, n.z), tie = biggest * 1e-5
        let first = n.x >= biggest - tie ? 0 : n.y >= biggest - tie ? 1 : 2
        for axis in [first, (first + 1) % 3, (first + 2) % 3] {
            let sign = orient2d(a, b, c, dropping: axis)
            if sign != 0 { return (axis, sign) }
        }
        return nil
    }

    // MARK: Construction

    /// One id per coincident input vertex of the two operands. Register
    /// every vertex that can meet an intersection before creating any.
    func canonical(_ id: Int32) -> Int32 {
        if registered[Int(id)] { return alias[Int(id)] }
        registered[Int(id)] = true
        let p = approximate[Int(id)]
        if let twin = find(p, 0, nil) { alias[Int(id)] = twin }
        else { insert(id) }
        return alias[Int(id)]
    }

    /// The shared id of an input vertex, once registered.
    @inline(__always) func resolved(_ id: Int32) -> Int32 { alias[Int(id)] }

    /// The point where a linear function with values `np` at p and `nq` at
    /// q, of strictly opposite signs, vanishes on segment pq. Both ends are
    /// input vertices. Returns the existing id when the point is known.
    func crossing(_ p: Int32, _ q: Int32, _ np: Z, _ nq: Z) -> Int32 {
        let a = exact(p), b = exact(q)
        var point = MeshBooleanPoint(x: b.x * np - a.x * nq, y: b.y * np - a.y * nq, z: b.z * np - a.z * nq, w: np - nq)
        if point.w.signum < 0 { point = MeshBooleanPoint(x: -point.x, y: -point.y, z: -point.z, w: -point.w) }
        return append(point, unique: true)
    }

    /// The centroid of three points, kept out of the uniqueness index. It
    /// is a probe for classification and never becomes a vertex.
    func centroid(_ a: Int32, _ b: Int32, _ c: Int32) -> Int32 {
        let p = exact(a), q = exact(b), r = exact(c)
        if isExplicit(a) && isExplicit(b) && isExplicit(c) {
            return append(MeshBooleanPoint(x: p.x + q.x + r.x, y: p.y + q.y + r.y, z: p.z + q.z + r.z, w: Z(3)), unique: false)
        }
        let qr = q.w * r.w, pr = p.w * r.w, pq = p.w * q.w
        return append(MeshBooleanPoint(x: p.x * qr + q.x * pr + r.x * pq, y: p.y * qr + q.y * pr + r.y * pq,
                                       z: p.z * qr + q.z * pr + r.z * pq, w: pq * r.w * 3), unique: false)
    }

    private func append(_ point: MeshBooleanPoint, unique: Bool) -> Int32 {
        func coordinate(_ value: Z) -> Double {
            Double(sign: .plus, exponent: -shift, significand: value.ratio(to: point.w))
        }
        let p = SIMD3(coordinate(point.x), coordinate(point.y), coordinate(point.z))
        // Each quotient carries two rounded conversions and one division.
        let error = max(abs(p.x), abs(p.y), abs(p.z)) * 0x1p-50 + 1e-300
        if unique, let known = find(p, error, point) { return known }
        let id = Int32(approximate.count)
        approximate.append(p)
        bound.append(error)
        chain.append(-1)
        exactImplicit.append(point)
        largestBound = max(largestBound, error)
        if unique { insert(id) }
        return id
    }

    private func key(_ p: SIMD3<Double>) -> SIMD3<Int64> {
        SIMD3(Int64((p.x / cell).rounded(.down)), Int64((p.y / cell).rounded(.down)), Int64((p.z / cell).rounded(.down)))
    }

    private func insert(_ id: Int32) {
        let k = key(approximate[Int(id)])
        chain[Int(id)] = cells[k] ?? -1
        cells[k] = id
    }

    /// An equal point is at most two error bounds away, so it is in a
    /// neighboring bucket at worst.
    private func find(_ p: SIMD3<Double>, _ error: Double, _ point: MeshBooleanPoint?) -> Int32? {
        let slack = SIMD3<Double>(repeating: (error + largestBound) * 1.000001 + 1e-290)
        let low = key(p - slack), high = key(p + slack)
        for x in low.x...high.x {
            for y in low.y...high.y {
                for z in low.z...high.z {
                    var id = cells[SIMD3(x, y, z)] ?? -1
                    while id >= 0 {
                        if equal(id, p, error, point) { return id }
                        id = chain[Int(id)]
                    }
                }
            }
        }
        return nil
    }

    private func equal(_ id: Int32, _ p: SIMD3<Double>, _ error: Double, _ point: MeshBooleanPoint?) -> Bool {
        let q = approximate[Int(id)], limit = (error + bound[Int(id)]) * 1.000001
        if limit == 0 { return p == q }
        for axis in 0..<3 where abs(p[axis] - q[axis]) > limit + 1e-290 { return false }
        exactEvaluations += 1
        let a = exact(id)
        let b = point ?? MeshBooleanPoint(x: Z(p.x, shiftedLeft: shift), y: Z(p.y, shiftedLeft: shift),
                                          z: Z(p.z, shiftedLeft: shift), w: Z(1))
        return a.x * b.w == b.x * a.w && a.y * b.w == b.y * a.w && a.z * b.w == b.z * a.w
    }
}
