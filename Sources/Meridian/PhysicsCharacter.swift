import Foundation

/// Collision against the controller's standing cylinder. A pitched surface can
/// have different support and headroom at each end of one horizontal step.
struct CharacterObstacle {
    let id: String
    let center, half: D3
    let basis: Basis
    let sphere: Double
    let upright: Bool
    /// Geometry of a collider that is neither a box nor a sphere. Without
    /// it such a collider is the box of its scale, and a mesh is nothing.
    var solid: ObstacleSolid?

    init(_ entity: Entity) {
        id = entity.id
        center = entity.position
        half = D3(entity.scale) * 0.5
        basis = Basis(entity)
        sphere = entity.body?.shape == .sphere ? half.min() : 0
        upright = (entity.pitch ?? 0) == 0 && (entity.roll ?? 0) == 0
        if entity.body?.shape == .mesh { solid = ObstacleSolid() }
    }

    init(_ body: RigidBody, _ solid: ObstacleSolid) {
        id = body.id
        center = body.position
        half = body.half
        basis = body.basis
        sphere = 0
        upright = false
        self.solid = solid
    }

    private func edges(_ visit: (D3, D3) -> Void) {
        for i in 0..<3 {
            let j = (i + 1) % 3, k = (i + 2) % 3
            let arm = basis[i] * half[i]
            for sign in 0..<4 {
                let a = basis[j] * (sign & 1 == 0 ? half[j] : -half[j])
                let b = basis[k] * (sign & 2 == 0 ? half[k] : -half[k])
                visit(a + b - arm, a + b + arm)
            }
        }
    }

    /// Range of feet heights blocked by the obstacle. Extremes over the disk
    /// lie on a clipped edge or on the steepest point of a face inside the disk.
    func span(_ point: D3, _ radius: Double) -> (clearance: Double, top: Double)? {
        let p = D3(point.x - center.x, 0, point.z - center.z)
        if let solid {
            return solid.span(p, radius).map { (center.y + $0.bottom - CharacterController.height, center.y + $0.top) }
        }
        if sphere > 0 {
            let d = max(0, p.norm - radius)
            guard d < sphere else { return nil }
            let extent = (sphere * sphere - d * d).squareRoot()
            return (center.y - extent - CharacterController.height, center.y + extent)
        }
        if upright {
            let local = basis.inverse(p).absolute - half
            let x = max(0, local.x), z = max(0, local.z)
            guard x * x + z * z < radius * radius else { return nil }
            return (center.y - half.y - CharacterController.height, center.y + half.y)
        }
        guard p.norm < half.norm + radius else { return nil }
        var bottom = Double.infinity, top = -Double.infinity
        edges { a, b in
            let u = D3(a.x - p.x, 0, a.z - p.z)
            let v = D3(b.x - a.x, 0, b.z - a.z)
            let length = v.projected(on: v)
            let gap = u.projected(on: u) - radius * radius
            var start = 0.0, end = 1.0
            if length < 1e-20 {
                if gap >= 0 { return }
            } else {
                let mid = -u.projected(on: v)
                let discriminant = mid * mid - length * gap
                if discriminant <= 0 { return }
                let root = discriminant.squareRoot()
                start = max(0, (mid - root) / length)
                end = min(1, (mid + root) / length)
                if start >= end { return }
            }
            let lo = a.y + (b.y - a.y) * start, hi = a.y + (b.y - a.y) * end
            bottom = min(bottom, lo, hi)
            top = max(top, lo, hi)
        }
        for i in 0..<3 {
            let n = basis[i]
            if abs(n.y) < 1e-10 { continue }
            let slope = D3(n.x, 0, n.z)
            let uphill = slope.norm > 0 ? slope * (radius / slope.norm) : .zero
            for side in 0..<2 {
                let sign = side == 0 ? 1.0 : -1.0
                let xz = p - uphill * sign
                let y = (half[i] * sign - xz.projected(on: n)) / n.y
                let local = basis.inverse(D3(xz.x, y, xz.z)).absolute - half
                if local[(i + 1) % 3] <= 0 && local[(i + 2) % 3] <= 0 {
                    bottom = min(bottom, y)
                    top = max(top, y)
                }
            }
        }
        guard bottom <= top else { return nil }
        return (center.y + bottom - CharacterController.height, center.y + top)
    }

    func separation(_ point: D3, _ radius: Double) -> D3 {
        let p = point - center
        let reach = radius + 0.00001
        if let solid { return solid.separation(p, reach, height: CharacterController.height) }
        if sphere > 0 {
            let y = max(0, p.y, -p.y - CharacterController.height)
            let bound = max(0, sphere * sphere - y * y).squareRoot() + reach
            let radial = D3(p.x, 0, p.z)
            return radial.norm > 0 ? radial * (bound / radial.norm - 1) : D3(bound, 0, 0)
        }
        if upright {
            let local = basis.inverse(p)
            let x = local.x - min(half.x, max(-half.x, local.x))
            let z = local.z - min(half.z, max(-half.z, local.z))
            let distance = hypot(x, z)
            if distance > 0 { return basis.rotate(D3(x, 0, z)) * (reach / distance - 1) }
            if half.x - abs(local.x) < half.z - abs(local.z) {
                return basis.x * (copysign(half.x + reach, local.x) - local.x)
            }
            return basis.z * (copysign(half.z + reach, local.z) - local.z)
        }
        // Project just the portion inside the character's vertical slab. Its
        // outline uses original box edges and horizontal cuts through faces.
        var vertices = [D3]()
        let head = p.y + CharacterController.height
        edges { a, b in
            let dy = b.y - a.y
            if max(a.y, b.y) < p.y || min(a.y, b.y) > head { return }
            if dy == 0 {
                vertices.append(a - p)
                vertices.append(b - p)
            } else {
                let lo = (p.y - a.y) / dy, hi = (head - a.y) / dy
                vertices.append(a - p + (b - a) * max(0, min(lo, hi)))
                vertices.append(a - p + (b - a) * min(1, max(lo, hi)))
            }
        }
        var best = Double.infinity, result = D3.zero
        func test(_ direction: D3) {
            let horizontal = D3(direction.x, 0, direction.z)
            let length = horizontal.norm
            if length < 1e-10 { return }
            let axis = horizontal / length
            var low = Double.infinity, high = -Double.infinity
            for v in vertices {
                let t = v.projected(on: axis)
                low = min(low, t)
                high = max(high, t)
            }
            let d = high < -low ? high + reach : low - reach
            if abs(d) < best { best = abs(d); result = axis * d }
        }
        for i in 0..<3 {
            test(basis[i])
            test(D3(-basis[i].z, 0, basis[i].x))
        }
        for vertex in vertices { test(vertex) }
        return result
    }

    /// Segment against the shape expanded by the camera's near-plane clearance.
    func entry(from point: D3, along arm: D3, margin: Double) -> Double {
        if let solid { return solid.entry(point - center, arm, margin: margin)?.fraction ?? 1 }
        let p = basis.inverse(point - center), d = basis.inverse(arm)
        if sphere > 0 {
            let bound = sphere + margin
            let gap = p.projected(on: p) - bound * bound
            if gap <= 0 { return 0 }
            let approach = -p.projected(on: d)
            let determinant = approach * approach - d.projected(on: d) * gap
            if approach <= 0 || determinant < 0 { return 1 }
            return min(1, gap / (approach + determinant.squareRoot()))
        }
        var near = 0.0, far = 1.0
        for axis in 0..<3 {
            let bound = half[axis] + margin
            if abs(d[axis]) < 1e-10 {
                if abs(p[axis]) > bound { return 1 }
                continue
            }
            let a = (-bound - p[axis]) / d[axis], b = (bound - p[axis]) / d[axis]
            near = max(near, min(a, b))
            far = min(far, max(a, b))
            if near > far { return 1 }
        }
        return near
    }
}
