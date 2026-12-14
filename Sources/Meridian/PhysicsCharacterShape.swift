import Foundation

/// What the standing cylinder of a character meets in an obstacle that is
/// neither a box nor a sphere: a convex polyhedron in world axes about the
/// obstacle's centre. A capsule or a cylinder is a twelve-sided one, exact
/// along its length and within 3.5% of its radius around it. A triangle of
/// a mesh is a sheet with no thickness.
struct ObstacleSolid {
    struct Face {
        var normal: D3
        var offset: Double
        /// Run of `loops` naming the corners counter-clockwise from outside.
        var first, count: Int
    }
    private(set) var vertices = [D3]()
    private(set) var edges = [(Int32, Int32)]()
    private(set) var faces = [Face]()
    private(set) var loops = [Int32]()
    /// How many leading faces may push a character sideways, and which
    /// edges may, with their ends. A triangle buried in a flat run of a mesh
    /// pushes along its own normal only, or a wall would snag at every seam.
    private var pushing = 0
    private var struck: UInt8?

    /// Nothing to meet: what a mesh is to a query that has not its triangles.
    init() {}

    init(_ hull: ConvexHull, basis: Basis) {
        vertices = hull.vertices.map(basis.rotate)
        loops = hull.loops
        faces = hull.faces.map { Face(normal: basis.rotate($0.normal), offset: $0.offset, first: $0.first, count: $0.count) }
        pushing = faces.count
        link()
    }

    /// Corners relative to the centre, counter-clockwise about `normal`.
    init(triangle a: D3, _ b: D3, _ c: D3, normal: D3, active: UInt8) {
        vertices = [a, b, c]
        loops = [0, 1, 2, 0, 2, 1]
        faces = [Face(normal: normal, offset: (normal * a).sum(), first: 0, count: 3),
                 Face(normal: -normal, offset: -(normal * a).sum(), first: 3, count: 3)]
        for (i, j) in [(0, 1), (1, 2), (2, 0)] {
            var side = (vertices[j] - vertices[i]).crossed(with: normal)
            side /= side.norm
            faces.append(Face(normal: side, offset: (side * vertices[i]).sum(), first: loops.count, count: 2))
            loops += [Int32(i), Int32(j)]
        }
        edges = [(0, 1), (1, 2), (2, 0)]
        struck = active
        pushing = 1
    }

    /// Sines and cosines of twelfths of a turn, exact to the last bit on
    /// every platform, which a library call is not.
    private static let ring: [(Double, Double)] = {
        let h = 0.5, s = 0.8660254037844386
        return [(1, 0), (s, h), (h, s), (0, 1), (-h, s), (-s, h), (-1, 0), (-s, -h), (-h, -s), (0, -1), (h, -s), (s, -h)]
    }()

    /// A cylinder, or a capsule when `round`, of core half-length `half`
    /// along `basis[axis]`.
    init(axis: Int, half: Double, radius: Double, round: Bool, basis: Basis) {
        let a = basis[axis], u = basis[(axis + 2) % 3], w = basis[(axis + 1) % 3]
        func circle(_ height: Double, _ r: Double) -> Int {
            let first = vertices.count
            for (c, s) in Self.ring { vertices.append(a * height + (u * c + w * s) * r) }
            return first
        }
        let bottom = circle(-half, radius), top = circle(half, radius)
        for k in 0..<12 {
            let next = (k + 1) % 12
            add([bottom + k, top + k, top + next, bottom + next])
        }
        if round {
            let lift = radius * 0.7071067811865476
            for (base, sign) in [(bottom, -1.0), (top, 1.0)] {
                let middle = circle(sign * (half + lift), lift), pole = vertices.count
                vertices.append(a * (sign * (half + radius)))
                for k in 0..<12 {
                    let next = (k + 1) % 12
                    add([base + k, base + next, middle + next, middle + k])
                    add([middle + k, middle + next, pole])
                }
            }
        } else {
            add((0..<12).map { bottom + $0 })
            add((0..<12).map { top + $0 })
        }
        pushing = faces.count
        link()
    }

    /// A face by its corners in either order. The centre is inside, so the
    /// side of the plane it is on says which way is out.
    private mutating func add(_ corner: [Int]) {
        let o = vertices[corner[0]]
        var n = (vertices[corner[1]] - o).crossed(with: vertices[corner[2]] - o)
        n /= n.norm
        var order = corner
        if (n * o).sum() < 0 {
            n = -n
            order.reverse()
        }
        faces.append(Face(normal: n, offset: (n * o).sum(), first: loops.count, count: order.count))
        loops += order.map(Int32.init)
    }

    /// Every edge once. Each is walked by two faces in opposite directions.
    private mutating func link() {
        for face in faces {
            for k in 0..<face.count {
                let i = loops[face.first + k], j = loops[face.first + (k + 1) % face.count]
                if i < j { edges.append((i, j)) }
            }
        }
    }

    private func contains(_ q: D3, on face: Face) -> Bool {
        for k in 0..<face.count {
            let a = vertices[Int(loops[face.first + k])], b = vertices[Int(loops[face.first + (k + 1) % face.count])]
            if ((b - a).crossed(with: q - a) * face.normal).sum() < -1e-12 { return false }
        }
        return true
    }

    /// Lowest and highest of the solid over a disk about `p`, both relative
    /// to the centre. Extremes lie on an edge cut by the disk or on the
    /// steepest point of a face inside it.
    func span(_ p: D3, _ radius: Double) -> (bottom: Double, top: Double)? {
        var bottom = Double.infinity, top = -Double.infinity
        for (i, j) in edges {
            let a = vertices[Int(i)], b = vertices[Int(j)]
            let u = D3(a.x - p.x, 0, a.z - p.z), v = D3(b.x - a.x, 0, b.z - a.z)
            let length = v.projected(on: v), gap = u.projected(on: u) - radius * radius
            var start = 0.0, end = 1.0
            if length < 1e-20 {
                if gap >= 0 { continue }
            } else {
                let mid = -u.projected(on: v), discriminant = mid * mid - length * gap
                if discriminant <= 0 { continue }
                let root = discriminant.squareRoot()
                start = max(0, (mid - root) / length)
                end = min(1, (mid + root) / length)
                if start >= end { continue }
            }
            let lo = a.y + (b.y - a.y) * start, hi = a.y + (b.y - a.y) * end
            bottom = min(bottom, lo, hi)
            top = max(top, lo, hi)
        }
        for face in faces where abs(face.normal.y) >= 1e-10 {
            let n = face.normal, slope = D3(n.x, 0, n.z), steep = slope.norm
            // The point of the disk farthest out along the face's own lean.
            let xz = steep > 0 ? p - slope * (radius / steep) : p
            let y = (face.offset - n.x * xz.x - n.z * xz.z) / n.y
            if contains(D3(xz.x, y, xz.z), on: face) {
                bottom = min(bottom, y)
                top = max(top, y)
            }
        }
        return bottom <= top ? (bottom, top) : nil
    }

    /// Horizontal move that takes a cylinder of `height` standing at `p`
    /// clear of the solid, by the least of the separating axes of the part
    /// of the solid within the cylinder's height.
    func separation(_ p: D3, _ reach: Double, height: Double) -> D3 {
        var outline = [D3](), free = [Bool]()
        let head = p.y + height
        for (k, (i, j)) in edges.enumerated() {
            let a = vertices[Int(i)], b = vertices[Int(j)], dy = b.y - a.y
            if max(a.y, b.y) < p.y || min(a.y, b.y) > head { continue }
            let open = struck.map { $0 & 1 << UInt8(k) != 0 } ?? true
            free += [open, open]
            if dy == 0 {
                outline.append(a - p)
                outline.append(b - p)
            } else {
                let lo = (p.y - a.y) / dy, hi = (head - a.y) / dy
                outline.append(a - p + (b - a) * max(0, min(lo, hi)))
                outline.append(a - p + (b - a) * min(1, max(lo, hi)))
            }
        }
        var best = Double.infinity, result = D3.zero
        func test(_ direction: D3) {
            let horizontal = D3(direction.x, 0, direction.z), length = horizontal.norm
            if length < 1e-10 { return }
            let axis = horizontal / length
            var low = Double.infinity, high = -Double.infinity
            for v in outline {
                let t = v.projected(on: axis)
                low = min(low, t)
                high = max(high, t)
            }
            let d = high < -low ? high + reach : low - reach
            if abs(d) < best { best = abs(d); result = axis * d }
        }
        for face in faces.prefix(pushing) { test(face.normal) }
        for (k, (i, j)) in edges.enumerated() where struck.map({ $0 & 1 << UInt8(k) != 0 }) ?? true {
            let along = vertices[Int(j)] - vertices[Int(i)]
            test(D3(-along.z, 0, along.x))
        }
        for (k, vertex) in outline.enumerated() where free[k] { test(vertex) }
        return result
    }

    /// Where a segment from `p` along `arm` enters the solid grown by
    /// `margin`, as a fraction of the segment, with the face it enters by.
    func entry(_ p: D3, _ arm: D3, margin: Double) -> (fraction: Double, normal: D3)? {
        guard !faces.isEmpty else { return nil }
        var near = 0.0, far = 1.0, normal = -arm / arm.norm
        for face in faces {
            let speed = (face.normal * arm).sum(), distance = (face.normal * p).sum() - face.offset - margin
            if abs(speed) < 1e-14 {
                if distance > 0 { return nil }
                continue
            }
            let t = -distance / speed
            if speed < 0 {
                if t > near { near = t; normal = face.normal }
            } else { far = min(far, t) }
            if near > far { return nil }
        }
        return (near, normal)
    }
}

extension CharacterObstacle {
    /// Everything of an entity with such a collider that lies within
    /// `range` of a point: itself; each part of a decomposition; each
    /// triangle of a mesh.
    /// Of a mesh, `reach` limits the triangles to a box about the point,
    /// and `sight` adds those along a segment: the camera's arm.
    static func gather(_ entity: Entity, _ shape: ColliderShape, near point: D3, range: Double,
                       reach: (low: D3, high: D3)? = nil, sight: (from: D3, along: D3)? = nil,
                       into list: inout [CharacterObstacle]) {
        let body = RigidBody(entity, prescribed: RigidMotion(), shape: shape)
        guard (body.position - point).absolute.max() <= range + body.half.norm else { return }
        switch shape.form {
        case .capsule(let axis, let half, let radius):
            list.append(CharacterObstacle(body, ObstacleSolid(axis: axis, half: half, radius: radius, round: true, basis: body.basis)))
        case .cylinder(let axis, let half, let radius):
            list.append(CharacterObstacle(body, ObstacleSolid(axis: axis, half: half, radius: radius, round: false, basis: body.basis)))
        case .hull(let hull): list.append(CharacterObstacle(body, ObstacleSolid(hull, basis: body.basis)))
        case .compound(let hulls):
            for hull in hulls { list.append(CharacterObstacle(body, ObstacleSolid(hull, basis: body.basis))) }
        case .mesh(let surface):
            // A box in world axes, as a box about it in the mesh's own.
            let low = reach?.low ?? D3(repeating: -range), high = reach?.high ?? D3(repeating: range)
            let middle = body.basis.inverse(point + (low + high) * 0.5 - body.position), half = (high - low) * 0.5
            var extent = D3.zero
            for i in 0..<3 { extent[i] = (body.basis[i].absolute * half).sum() }
            var chosen = [Int]()
            surface.tree.overlapping(middle - extent, middle + extent) { chosen.append($0) }
            if let sight {
                surface.tree.along(body.basis.inverse(sight.from - body.position), body.basis.inverse(sight.along),
                                   margin: D3(repeating: 0.5), { chosen.append($0) })
                chosen = Array(Set(chosen)).sorted()
            }
            for t in chosen {
                let (a, b, c) = surface.triangle(t)
                list.append(CharacterObstacle(body, ObstacleSolid(triangle: body.basis.rotate(a), body.basis.rotate(b), body.basis.rotate(c),
                                                                  normal: body.basis.rotate(surface.normals[t]),
                                                                  active: surface.active[t] & 7)))
            }
        }
    }
}

extension ColliderSource {
    /// The collider of a world-space entity that is not a box or a sphere.
    func collider(of entity: Entity) -> ColliderShape? {
        guard let shape = entity.body?.shape, shape != .box, shape != .sphere else { return nil }
        return shape.needsMesh ? self.shape(for: entity) : ColliderShape(primitive: entity)
    }
}
