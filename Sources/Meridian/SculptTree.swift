import Foundation

/// Questions about the surface as it is now. The tree behind them is refitted
/// with every dab, so they are current in the middle of a stroke and nothing
/// is ever rebuilt. Ties go to the face with the lower number.
extension Sculpt {
    public struct Hit: Sendable, Equatable {
        public let face: Int
        /// The triangle's vertices and their barycentric weights.
        public let vertices: SIMD3<Int32>
        public let weights: V3
        public let position: V3
        /// Smooth unit normal there.
        public let normal: V3
        public let distance: Float
    }

    /// The first face a ray meets, from either side. With `frontOnly`, faces turned away are passed through.
    public func raycast(from origin: V3, direction: V3, within reach: Float = .greatestFiniteMagnitude, frontOnly: Bool = false) -> Hit? {
        let d = normalized(direction)
        guard d != .zero else { return nil }
        if let dyn = dynamic { return dynamicRaycast(dyn, from: origin, direction: d, within: reach, frontOnly: frontOnly) }
        let view = view, ray = TriangleRay(origin, d), slabs = RaySlabs(origin, d), table = boxes.table
        var limit = reach, best: (face: Int, corners: SIMD3<Int32>, weights: V3)?
        func entry(_ node: Int) -> Float {
            let box = table[node >> 8][node & 255]
            return box.low.x > box.high.x ? .infinity : slabs.entry(box, 0, limit)
        }
        var stack = [(node: Int, entry: Float)]()
        if entry(1).isFinite { stack.append((1, 0)) }
        while let top = stack.popLast() {
            guard top.entry <= limit else { continue }
            if top.node >= leafBase {
                for f in view.facesOwned(top.node - leafBase) {
                    view.triangles(f) { a, b, c in
                        let p = view.position(a), q = view.position(b), r = view.position(c)
                        guard let (distance, w) = ray.intersect(p, q, r, 0, limit),
                              distance < limit || best == nil || f < best!.face,
                              !frontOnly || dot(cross(q - p, r - p), d) < 0 else { return }
                        limit = distance
                        best = (f, SIMD3(Int32(a), Int32(b), Int32(c)), w)
                    }
                }
                continue
            }
            let a = 2 * top.node, near = entry(a), far = entry(a + 1)
            let first = near <= far ? (a, near) : (a + 1, far), second = near <= far ? (a + 1, far) : (a, near)
            if second.1.isFinite { stack.append(second) }
            if first.1.isFinite { stack.append(first) }
        }
        return best.map { hit(view, $0.face, $0.corners, $0.weights, limit) }
    }

    private func hit(_ view: SculptView, _ face: Int, _ c: SIMD3<Int32>, _ w: V3, _ distance: Float) -> Hit {
        let a = Int(c.x), b = Int(c.y), d = Int(c.z)
        let p = view.position(a) * w.x + view.position(b) * w.y + view.position(d) * w.z
        var n = normalized(view.normal(a) * w.x + view.normal(b) * w.y + view.normal(d) * w.z)
        if n == .zero { n = normalized(cross(view.position(b) - view.position(a), view.position(d) - view.position(a))) }
        return Hit(face: face, vertices: c, weights: w, position: p, normal: n, distance: distance)
    }

    /// The nearest point of the surface, or nil when none lies within `reach`.
    public func closest(to p: V3, within reach: Float = .greatestFiniteMagnitude) -> Hit? {
        if let dyn = dynamic { return dynamicClosest(dyn, to: p, within: reach) }
        let view = view, table = boxes.table
        var limit = reach, best: (face: Int, corners: SIMD3<Int32>, weights: V3)?
        func gap(_ node: Int) -> Float {
            let box = table[node >> 8][node & 255]
            guard box.low.x <= box.high.x else { return .infinity }
            let d = pointwiseMax(pointwiseMax(box.low - p, p - box.high), .zero)
            return length(d)
        }
        var stack = [(node: 1, gap: gap(1))]
        while let top = stack.popLast() {
            // Rounding must not hide an equally near face with a lower number.
            guard top.gap <= limit * (1 + 4 * Float.ulpOfOne) else { continue }
            if top.node >= leafBase {
                for f in view.facesOwned(top.node - leafBase) {
                    view.triangles(f) { a, b, c in
                        let pa = view.position(a), pb = view.position(b), pc = view.position(c)
                        let (w, distance) = TriangleGrid.closest(p, pa, pb, pc)
                        guard distance < limit || (distance == limit && (best == nil || f < best!.face)) else { return }
                        limit = distance
                        best = (f, SIMD3(Int32(a), Int32(b), Int32(c)), w)
                    }
                }
                continue
            }
            let a = 2 * top.node, near = gap(a), far = gap(a + 1)
            stack.append(near <= far ? (a + 1, far) : (a, near))
            stack.append(near <= far ? (a, near) : (a + 1, far))
        }
        return best.map { hit(view, $0.face, $0.corners, $0.weights, limit) }
    }

    /// Vertices within `radius` of a point, ascending.
    public func vertices(within radius: Float, of p: V3) -> [Int] {
        let view = view
        return pages(within: radius, of: p).flatMap { page in
            view.range(page).filter { v in
                guard view.isAlive(v) else { return false }
                let d = view.position(v) - p
                return dot(d, d) <= radius * radius
            }
        }
    }

    /// Pages whose box comes within `radius` of a point, ascending.
    func pages(within radius: Float, of p: V3) -> [Int] {
        if let dyn = dynamic { return dyn.vertexBVH.pages(within: radius, of: p) }
        let table = boxes.table
        var found: [Int] = [], stack = [1]
        while let node = stack.popLast() {
            let box = table[node >> 8][node & 255]
            guard box.low.x <= box.high.x else { continue }
            let d = pointwiseMax(pointwiseMax(box.low - p, p - box.high), .zero)
            guard dot(d, d) <= radius * radius else { continue }
            if node >= leafBase { found.append(node - leafBase); continue }
            stack.append(2 * node + 1)
            stack.append(2 * node)
        }
        return found
    }

    private func dynamicRaycast(_ dyn: SculptDynamic, from origin: V3, direction d: V3, within reach: Float, frontOnly: Bool) -> Hit? {
        guard dyn.faceBVH.root >= 0 else { return nil }
        let view = view, ray = TriangleRay(origin, d), slabs = RaySlabs(origin, d), table = dyn.faceBVH.nodes.table
        let faces = dyn.faces.table
        var limit = reach, best: (face: Int, corners: SIMD3<Int32>, weights: V3)?
        func entry(_ idx: Int32) -> Float {
            let n = table[Int(idx) >> 8][Int(idx) & 255]
            return n.low.x > n.high.x ? .infinity : slabs.entry(n.bounds, 0, limit)
        }
        var stack: [(node: Int32, entry: Float)] = []
        if entry(dyn.faceBVH.root).isFinite { stack.append((dyn.faceBVH.root, 0)) }
        while let top = stack.popLast() {
            guard top.entry <= limit else { continue }
            let n = table[Int(top.node) >> 8][Int(top.node) & 255]
            if n.isLeaf {
                let fp = Int(n.right), r = dyn.faces.range(fp), ft = faces[fp]
                for i in 0..<r.count {
                    let t = ft[i]
                    guard t.x >= 0 else { continue }
                    let f = r.lowerBound + i
                    let a = Int(t.x), b = Int(t.y), c = Int(t.z)
                    let p = view.position(a), q = view.position(b), rr = view.position(c)
                    guard let (distance, w) = ray.intersect(p, q, rr, 0, limit),
                          distance < limit || best == nil || f < best!.face,
                          !frontOnly || dot(cross(q - p, rr - p), d) < 0 else { continue }
                    limit = distance
                    best = (f, SIMD3(t.x, t.y, t.z), w)
                }
                continue
            }
            let near = entry(n.left), far = entry(n.right)
            let first = near <= far ? (n.left, near) : (n.right, far)
            let second = near <= far ? (n.right, far) : (n.left, near)
            if second.1.isFinite { stack.append(second) }
            if first.1.isFinite { stack.append(first) }
        }
        return best.map { hit(view, $0.face, $0.corners, $0.weights, limit) }
    }

    private func dynamicClosest(_ dyn: SculptDynamic, to p: V3, within reach: Float) -> Hit? {
        guard dyn.faceBVH.root >= 0 else { return nil }
        let view = view, table = dyn.faceBVH.nodes.table, faces = dyn.faces.table
        var limit = reach, best: (face: Int, corners: SIMD3<Int32>, weights: V3)?
        func gap(_ idx: Int32) -> Float {
            let n = table[Int(idx) >> 8][Int(idx) & 255]
            guard n.low.x <= n.high.x else { return .infinity }
            let d = pointwiseMax(pointwiseMax(n.low - p, p - n.high), .zero)
            return length(d)
        }
        var stack: [(node: Int32, gap: Float)] = [(dyn.faceBVH.root, gap(dyn.faceBVH.root))]
        while let top = stack.popLast() {
            guard top.gap <= limit * (1 + 4 * Float.ulpOfOne) else { continue }
            let n = table[Int(top.node) >> 8][Int(top.node) & 255]
            if n.isLeaf {
                let fp = Int(n.right), r = dyn.faces.range(fp), ft = faces[fp]
                for i in 0..<r.count {
                    let t = ft[i]
                    guard t.x >= 0 else { continue }
                    let f = r.lowerBound + i
                    let pa = view.position(Int(t.x)), pb = view.position(Int(t.y)), pc = view.position(Int(t.z))
                    let (w, distance) = TriangleGrid.closest(p, pa, pb, pc)
                    guard distance < limit || (distance == limit && (best == nil || f < best!.face)) else { continue }
                    limit = distance
                    best = (f, SIMD3(t.x, t.y, t.z), w)
                }
                continue
            }
            let near = gap(n.left), far = gap(n.right)
            stack.append(near <= far ? (n.right, far) : (n.left, near))
            stack.append(near <= far ? (n.left, near) : (n.right, far))
        }
        return best.map { hit(view, $0.face, $0.corners, $0.weights, limit) }
    }
}

/// Why a ray cast against a sculpt did not return a visible surface hit.
public enum SculptRayMiss: String, Codable, CaseIterable, Sendable {
    /// The ray does not pass through the surface (and neither does its reverse).
    case outside
    /// The ray met only faces belonging to hidden face groups.
    case hidden
    /// The surface lies behind the ray's origin (along `-direction`).
    case behind
}

/// The outcome of a ray cast against a sculpt, including the reason and
/// nearest surface point when the ray misses.
public enum SculptRayResult: Sendable, Equatable {
    case hit(Sculpt.Hit)
    case miss(reason: SculptRayMiss, nearest: V3?, distance: Float?)
}

extension Sculpt {
    /// Cast a ray against the sculpt, returning either the first visible hit
    /// or why the ray missed along with the nearest surface point and distance.
    public func castRay(from origin: V3, direction: V3, frontOnly: Bool = false, hiding: Set<Int32> = []) -> SculptRayResult {
        let d = normalized(direction)
        guard d != .zero else { return .miss(reason: .outside, nearest: nil, distance: nil) }
        if let found = raycast(from: origin, direction: d, frontOnly: frontOnly, hiding: hiding) {
            return .hit(found)
        }
        if !hiding.isEmpty, let hiddenHit = raycast(from: origin, direction: d, frontOnly: frontOnly) {
            return .miss(reason: .hidden, nearest: hiddenHit.position, distance: 0)
        }
        if let backHit = raycast(from: origin, direction: -d, frontOnly: false, hiding: hiding) {
            return .miss(reason: .behind, nearest: backHit.position, distance: backHit.distance)
        }
        if !hiding.isEmpty, let backHidden = raycast(from: origin, direction: -d, frontOnly: false) {
            return .miss(reason: .behind, nearest: backHidden.position, distance: backHidden.distance)
        }
        if let near = closest(toRayFrom: origin, direction: d, hiding: hiding) {
            return .miss(reason: .outside, nearest: near.point, distance: near.distance)
        }
        return .miss(reason: .outside, nearest: nil, distance: nil)
    }

    /// The nearest point of the surface (skipping faces in `hiding`) to the
    /// half-line `origin + t * normalized(direction)` for `t >= 0`.
    public func closest(toRayFrom origin: V3, direction: V3, hiding: Set<Int32> = []) -> (point: V3, rayParameter: Float, distance: Float)? {
        let d = normalized(direction)
        guard d != .zero else { return nil }
        let view = view, ray = TriangleRay(origin, d), slabs = RaySlabs(origin, d)
        var bestDist2 = Float.infinity
        var bestPoint = V3.zero
        var bestT: Float = 0
        var bestFace = Int.max

        func visitTriangle(_ f: Int, _ pa: V3, _ pb: V3, _ pc: V3) {
            if !hiding.isEmpty, hiding.contains(groups[f]) { return }
            if let (tHit, w) = ray.intersect(pa, pb, pc, 0, .greatestFiniteMagnitude) {
                if 0 < bestDist2 || (bestDist2 == 0 && (tHit < bestT || (tHit == bestT && f < bestFace))) {
                    bestDist2 = 0
                    bestT = tHit
                    bestPoint = pa * w.x + pb * w.y + pc * w.z
                    bestFace = f
                }
                return
            }
            let (cp, ct, cd2) = Self.rayTriangleClosest(origin, d, pa, pb, pc)
            if cd2 < bestDist2 || (cd2 == bestDist2 && f < bestFace) {
                bestDist2 = cd2
                bestPoint = cp
                bestT = ct
                bestFace = f
            }
        }

        if let dyn = dynamic {
            guard dyn.faceBVH.root >= 0 else { return nil }
            let table = dyn.faceBVH.nodes.table, faces = dyn.faces.table
            func gap2(_ idx: Int32) -> Float {
                let n = table[Int(idx) >> 8][Int(idx) & 255]
                guard n.low.x <= n.high.x else { return .infinity }
                if slabs.entry(n.bounds, 0, .greatestFiniteMagnitude).isFinite { return 0 }
                return Self.rayBoxDistance2(origin, d, n.low, n.high)
            }
            var stack: [(node: Int32, d2: Float)] = [(dyn.faceBVH.root, gap2(dyn.faceBVH.root))]
            while let top = stack.popLast() {
                guard top.d2 <= bestDist2 * (1 + 16 * Float.ulpOfOne) else { continue }
                let n = table[Int(top.node) >> 8][Int(top.node) & 255]
                if n.isLeaf {
                    let fp = Int(n.right), r = dyn.faces.range(fp), ft = faces[fp]
                    for i in 0..<r.count {
                        let t = ft[i]
                        guard t.x >= 0 else { continue }
                        visitTriangle(r.lowerBound + i, view.position(Int(t.x)), view.position(Int(t.y)), view.position(Int(t.z)))
                    }
                    continue
                }
                let near = gap2(n.left), far = gap2(n.right)
                stack.append(near <= far ? (n.right, far) : (n.left, near))
                stack.append(near <= far ? (n.left, near) : (n.right, far))
            }
        } else {
            guard faceCount > 0 else { return nil }
            let table = boxes.table
            func gap2(_ node: Int) -> Float {
                let box = table[node >> 8][node & 255]
                guard box.low.x <= box.high.x else { return .infinity }
                if slabs.entry(box, 0, .greatestFiniteMagnitude).isFinite { return 0 }
                return Self.rayBoxDistance2(origin, d, box.low, box.high)
            }
            var stack: [(node: Int, d2: Float)] = [(1, gap2(1))]
            while let top = stack.popLast() {
                guard top.d2 <= bestDist2 * (1 + 16 * Float.ulpOfOne) else { continue }
                if top.node >= leafBase {
                    for f in view.facesOwned(top.node - leafBase) {
                        view.triangles(f) { a, b, c in
                            visitTriangle(f, view.position(a), view.position(b), view.position(c))
                        }
                    }
                    continue
                }
                let a = 2 * top.node, near = gap2(a), far = gap2(a + 1)
                stack.append(near <= far ? (a + 1, far) : (a, near))
                stack.append(near <= far ? (a, near) : (a + 1, far))
            }
        }
        guard bestFace != Int.max else { return nil }
        return (bestPoint, bestT, bestDist2.squareRoot())
    }

    /// Exact squared distance from the ray `o + t * d` (`t >= 0`, `||d|| == 1`) to the box `[low, high]`.
    private static func rayBoxDistance2(_ o: V3, _ d: V3, _ low: V3, _ high: V3) -> Float {
        var cuts: (Float, Float, Float, Float, Float, Float, Float) = (0, .infinity, .infinity, .infinity, .infinity, .infinity, .infinity)
        var count = 1
        func insert(_ t: Float) {
            guard t.isFinite, t > 0 else { return }
            withUnsafeMutablePointer(to: &cuts) { ptr in
                ptr.withMemoryRebound(to: Float.self, capacity: 7) { buf in
                    var i = count
                    while i > 0 && buf[i - 1] > t {
                        buf[i] = buf[i - 1]
                        i -= 1
                    }
                    if i > 0 && buf[i - 1] == t { return }
                    buf[i] = t
                    count += 1
                }
            }
        }
        for k in 0..<3 {
            let dk = d[k]
            if abs(dk) > 1e-12 {
                insert((low[k] - o[k]) / dk)
                insert((high[k] - o[k]) / dk)
            }
        }
        func eval(_ t: Float) -> Float {
            let p = o + d * t
            let q = pointwiseMax(pointwiseMax(low - p, p - high), .zero)
            return dot(q, q)
        }
        var best = eval(0)
        withUnsafePointer(to: &cuts) { ptr in
            ptr.withMemoryRebound(to: Float.self, capacity: 7) { buf in
                for i in 0..<count {
                    let t0 = buf[i]
                    let t1 = (i + 1 < count) ? buf[i + 1] : Float.infinity
                    let mid = t1.isFinite ? 0.5 * (t0 + t1) : (t0 + 1)
                    let pm = o + d * mid
                    var num: Float = 0, den: Float = 0
                    for k in 0..<3 {
                        let dk = d[k]
                        if pm[k] < low[k] {
                            num += (o[k] - low[k]) * dk
                            den += dk * dk
                        } else if pm[k] > high[k] {
                            num += (o[k] - high[k]) * dk
                            den += dk * dk
                        }
                    }
                    if den > 1e-18 {
                        let tStar = min(t1, max(t0, -num / den))
                        if tStar.isFinite { best = min(best, eval(tStar)) }
                    }
                    if t1.isFinite { best = min(best, eval(t1)) }
                }
            }
        }
        return best
    }

    private static func raySegmentClosest(_ o: V3, _ d: V3, _ p0: V3, _ p1: V3) -> (point: V3, t: Float, dist2: Float) {
        let e = p1 - p0, r = o - p0
        let c = dot(e, e), dr = dot(d, r), er = dot(e, r), de = dot(d, e)
        var bestS: Float = 0, bestT: Float = max(0, -dr)
        let q0 = r + d * bestT
        var bestD2 = dot(q0, q0)
        @inline(__always) func consider(_ t: Float, _ s: Float) {
            let tc = max(0, t), sc = saturate(s)
            let q = r + d * tc - e * sc
            let d2 = dot(q, q)
            if d2 < bestD2 { bestD2 = d2; bestT = tc; bestS = sc }
        }
        guard c > 1e-18 else { return (p0, bestT, bestD2) }
        consider(max(0, -(dr - de)), 1)
        consider(0, er / c)
        let det = c - de * de
        if det > 1e-12 * c {
            let s = (er - de * dr) / det
            if s > 0 && s < 1 {
                let t = de * s - dr
                if t > 0 { consider(t, s) }
            }
        }
        return (p0 + e * bestS, bestT, bestD2)
    }

    private static func rayTriangleClosest(_ o: V3, _ d: V3, _ a: V3, _ b: V3, _ c: V3) -> (point: V3, t: Float, dist2: Float) {
        let (w, dist0) = TriangleGrid.closest(o, a, b, c)
        var bestP = a * w.x + b * w.y + c * w.z
        var bestT: Float = 0
        var bestD2 = dist0 * dist0
        let e0 = raySegmentClosest(o, d, a, b)
        if e0.dist2 < bestD2 { bestP = e0.point; bestT = e0.t; bestD2 = e0.dist2 }
        let e1 = raySegmentClosest(o, d, b, c)
        if e1.dist2 < bestD2 { bestP = e1.point; bestT = e1.t; bestD2 = e1.dist2 }
        let e2 = raySegmentClosest(o, d, c, a)
        if e2.dist2 < bestD2 { bestP = e2.point; bestT = e2.t; bestD2 = e2.dist2 }
        return (bestP, bestT, bestD2)
    }
}

/// A surface a `BrushPath` can be laid on.
public protocol BrushSurface {
    /// The first front face a ray meets.
    func brushPoint(from origin: V3, direction: V3) -> (position: V3, normal: V3)?
    /// The nearest point of the surface.
    func brushPoint(near p: V3) -> (position: V3, normal: V3)?
}

extension SurfaceTree: BrushSurface {
    public func brushPoint(from origin: V3, direction: V3) -> (position: V3, normal: V3)? {
        raycast(from: origin, direction: direction, frontOnly: true).map { ($0.position, $0.normal) }
    }
    public func brushPoint(near p: V3) -> (position: V3, normal: V3)? { closest(to: p).map { ($0.position, $0.normal) } }
}

extension Sculpt: BrushSurface {
    public func brushPoint(from origin: V3, direction: V3) -> (position: V3, normal: V3)? {
        raycast(from: origin, direction: direction, frontOnly: true).map { ($0.position, $0.normal) }
    }
    public func brushPoint(near p: V3) -> (position: V3, normal: V3)? { closest(to: p).map { ($0.position, $0.normal) } }
}
