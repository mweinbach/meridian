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
