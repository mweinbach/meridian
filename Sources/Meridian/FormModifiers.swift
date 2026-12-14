import Foundation

/// A rotation as the images of the three axes: roll about +Z, then pitch
/// about +X, then yaw about -Y, the order `Mesh.transformed` uses.
struct FormRotation: Sendable, Equatable {
    var x = V3(1, 0, 0), y = V3(0, 1, 0), z = V3(0, 0, 1)

    static let identity = FormRotation()

    init() {}

    init(yaw: Float, pitch: Float, roll: Float) {
        let cx = cosf(pitch), sx = sinf(pitch), cy = cosf(yaw), sy = sinf(yaw), cz = cosf(roll), sz = sinf(roll)
        func turn(_ p: V3) -> V3 {
            let x = p.x * cz - p.y * sz, y = p.x * sz + p.y * cz
            let z = y * sx + p.z * cx
            return V3(x * cy - z * sy, y * cx - p.z * sx, x * sy + z * cy)
        }
        x = turn(V3(1, 0, 0))
        y = turn(V3(0, 1, 0))
        z = turn(V3(0, 0, 1))
    }

    /// The shortest turn that carries +Y onto `direction`.
    init(aligningY direction: V3) {
        let up = normalized(direction)
        let axis = V3(up.z, 0, -up.x), s = length(axis)
        guard s > 1e-6 else {
            if up.y < 0 { (y, z) = (V3(0, -1, 0), V3(0, 0, -1)) }
            return
        }
        // Rodrigues about the axis that lies in the XZ plane.
        let side = axis / s, c = up.y
        func turn(_ p: V3) -> V3 { p * c + cross(side, p) * s + side * (dot(side, p) * (1 - c)) }
        x = turn(V3(1, 0, 0))
        y = turn(V3(0, 1, 0))
        z = turn(V3(0, 0, 1))
    }

    @inline(__always) func apply(_ p: V3) -> V3 { x * p.x + y * p.y + z * p.z }
    @inline(__always) func inverse(_ p: V3) -> V3 { V3(dot(x, p), dot(y, p), dot(z, p)) }
}

/// A field with one child that it reshapes. Subclasses say how to rebuild
/// themselves around a pruned child.
class FormWrapper: FormField, @unchecked Sendable {
    let child: FormField

    init(child: FormField, bounds: FormBounds, guardBox: FormBounds?) {
        self.child = child
        super.init(bounds: bounds, guardBox: guardBox)
    }

    /// The same modifier around another child, or nil when it cannot be rebuilt.
    func rebuilt(around child: FormField) -> FormField? { nil }
    /// The box and window a child must stay exact in for this field to stay exact in `box`.
    func childRegion(_ box: FormBounds, _ window: Float) -> (FormBounds, Float)? { nil }
    func local(_ p: V3) -> V3 { p }

    override func pruned(to box: FormBounds, window: Float) -> FormField? {
        if let guardBox, guardBox.distance(to: box) > window { return nil }
        guard let (inner, margin) = childRegion(box, window) else { return self }
        guard let next = child.pruned(to: inner, window: margin) else { return nil }
        if next === child { return self }
        guard let result = rebuilt(around: next) else { return self }
        result.part = part
        return result
    }

    override func part(at p: V3, inherited: Int32) -> Int32 {
        child.part(at: local(p), inherited: part >= 0 ? part : inherited)
    }
}

/// Place, turn and scale a child. Uneven scale keeps the surface exact but
/// the distances short, so the field loses its guard box.
final class FormTransform: FormWrapper, @unchecked Sendable {
    let position, scale, inverseScale: V3
    let rotation: FormRotation
    let least: Float

    init(child: FormField, position: V3, rotation: FormRotation, scale: V3) {
        self.position = position
        self.rotation = rotation
        self.scale = scale
        inverseScale = 1 / scale
        least = min(scale.x, scale.y, scale.z)
        let uniform = scale.x == scale.y && scale.y == scale.z
        func carry(_ box: FormBounds) -> FormBounds {
            guard box.isFinite else { return box }
            return .containing(box.corners.map { rotation.apply($0 * scale) + position })
        }
        super.init(child: child, bounds: carry(child.bounds), guardBox: uniform ? child.guardBox.map(carry) : nil)
    }

    override func local(_ p: V3) -> V3 { rotation.inverse(p - position) * inverseScale }
    override func distance(_ p: V3) -> Float { child.distance(local(p)) * least }

    override func range(_ p: V3, _ radius: Float) -> (low: Float, high: Float) {
        let r = child.range(local(p), radius / least)
        return (r.low * least, r.high * least)
    }

    override func childRegion(_ box: FormBounds, _ window: Float) -> (FormBounds, Float)? {
        (.containing(box.corners.map(local)), window / least)
    }

    override func rebuilt(around child: FormField) -> FormField? {
        FormTransform(child: child, position: position, rotation: rotation, scale: scale)
    }
}

/// Grow a solid by a radius, which rounds every convex edge.
final class FormRound: FormWrapper, @unchecked Sendable {
    let radius: Float
    init(child: FormField, radius: Float) {
        self.radius = radius
        super.init(child: child, bounds: child.bounds.expanded(by: radius), guardBox: child.guardBox?.expanded(by: radius))
    }
    override func distance(_ p: V3) -> Float { child.distance(p) - radius }
    override func range(_ p: V3, _ r: Float) -> (low: Float, high: Float) {
        let v = child.range(p, r)
        return (v.low - radius, v.high - radius)
    }
    override func childRegion(_ box: FormBounds, _ window: Float) -> (FormBounds, Float)? { (box, window + radius) }
    override func rebuilt(around child: FormField) -> FormField? { FormRound(child: child, radius: radius) }
}

/// Hollow a solid: keep its outside surface and a wall of the given thickness.
final class FormShell: FormWrapper, @unchecked Sendable {
    let thickness: Float
    init(child: FormField, thickness: Float) {
        self.thickness = thickness
        super.init(child: child, bounds: child.bounds, guardBox: child.guardBox)
    }
    override func distance(_ p: V3) -> Float {
        let d = child.distance(p)
        return max(d, -d - thickness)
    }
    override func range(_ p: V3, _ r: Float) -> (low: Float, high: Float) {
        let v = child.range(p, r)
        return (max(v.low, -v.high - thickness), max(v.high, -v.low - thickness))
    }
    override func childRegion(_ box: FormBounds, _ window: Float) -> (FormBounds, Float)? { (box, window + thickness) }
    override func rebuilt(around child: FormField) -> FormField? { FormShell(child: child, thickness: thickness) }
}

/// Stretch a solid by inserting a straight section of the given half-lengths through its middle.
final class FormElongate: FormWrapper, @unchecked Sendable {
    let half: V3
    init(child: FormField, half: V3) {
        self.half = half
        super.init(child: child, bounds: child.bounds.expanded(by: half), guardBox: child.guardBox?.expanded(by: half))
    }
    override func local(_ p: V3) -> V3 { p - pointwiseMax(-half, pointwiseMin(half, p)) }
    override func distance(_ p: V3) -> Float { child.distance(local(p)) }
    override func range(_ p: V3, _ r: Float) -> (low: Float, high: Float) { child.range(local(p), r) }
}

/// A solid joined to its reflection in the plane through the origin across one axis.
final class FormMirror: FormWrapper, @unchecked Sendable {
    let axis: Int
    let blend: Float
    init(child: FormField, axis: Int, blend: Float) {
        self.axis = axis
        self.blend = blend
        func flip(_ box: FormBounds) -> FormBounds {
            var low = box.low, high = box.high
            (low[axis], high[axis]) = (-box.high[axis], -box.low[axis])
            return box.union(FormBounds(low: low, high: high)).expanded(by: 0.75 * blend)
        }
        super.init(child: child, bounds: flip(child.bounds), guardBox: child.guardBox.map(flip))
    }
    private func mirrored(_ p: V3) -> V3 { var q = p; q[axis] = -q[axis]; return q }
    override func local(_ p: V3) -> V3 { child.distance(p) <= child.distance(mirrored(p)) ? p : mirrored(p) }
    override func distance(_ p: V3) -> Float {
        withUnsafeTemporaryAllocation(of: Float.self, capacity: 2) { v in
            v[0] = child.distance(p)
            v[1] = child.distance(mirrored(p))
            return formBlend(v, count: 2, blend: blend)
        }
    }
    override func range(_ p: V3, _ r: Float) -> (low: Float, high: Float) {
        let a = child.range(p, r), b = child.range(mirrored(p), r)
        return (min(a.low, b.low) - 0.75 * blend, min(a.high, b.high))
    }
}

/// Copies of a solid on a line or grid, or around an axis. Each query
/// measures the nearest copy and its neighbour on every repeated axis, so a
/// copy may overhang its cell by up to one spacing.
final class FormRepeat: FormWrapper, @unchecked Sendable {
    enum Layout: Sendable {
        case grid(spacing: V3, count: SIMD3<Int32>, first: SIMD3<Int32>)
        /// `step` is the angle between copies; `closed` when they go all the way round.
        case radial(axis: Int, count: Int, step: Float, closed: Bool)
    }
    let layout: Layout
    let blend: Float

    init(child: FormField, layout: Layout, blend: Float) {
        self.layout = layout
        self.blend = blend
        func spread(_ box: FormBounds) -> FormBounds {
            guard box.isFinite else { return box }
            switch layout {
            case .grid(let spacing, let count, let first):
                let a = V3(Float(first.x), Float(first.y), Float(first.z)) * spacing
                let b = V3(Float(first.x + count.x - 1), Float(first.y + count.y - 1), Float(first.z + count.z - 1)) * spacing
                return FormBounds(low: box.low + pointwiseMin(a, b), high: box.high + pointwiseMax(a, b))
            case .radial(let axis, _, _, _):
                let u = (axis + 1) % 3, v = (axis + 2) % 3
                let reach = box.corners.map { ($0[u] * $0[u] + $0[v] * $0[v]).squareRoot() }.max() ?? 0
                var low = box.low, high = box.high
                (low[u], low[v], high[u], high[v]) = (-reach, -reach, reach, reach)
                return FormBounds(low: low, high: high)
            }
        }
        super.init(child: child, bounds: spread(child.bounds).expanded(by: 0.75 * blend),
                   guardBox: child.guardBox.map { spread($0).expanded(by: 0.75 * blend) })
    }

    /// The query point carried back into up to eight nearby copies.
    @inline(__always) private func copies(_ p: V3, _ body: (V3) -> Void) {
        switch layout {
        case .grid(let spacing, let count, let first):
            var near = SIMD3<Int32>.zero, next = SIMD3<Int32>.zero
            for a in 0..<3 {
                guard spacing[a] != 0, count[a] > 1 else { continue }
                let t = p[a] / spacing[a], low = first[a], high = first[a] + count[a] - 1
                let i = max(low, min(high, Int32(max(-1e9, min(1e9, t.rounded())))))
                near[a] = i
                next[a] = max(low, min(high, t > Float(i) ? i + 1 : i - 1))
            }
            for mask in 0..<8 {
                var pick = near, skip = false
                for a in 0..<3 where mask >> a & 1 == 1 {
                    if next[a] == near[a] { skip = true }
                    pick[a] = next[a]
                }
                if skip { continue }
                body(p - V3(Float(pick.x), Float(pick.y), Float(pick.z)) * spacing)
            }
        case .radial(let axis, let count, let step, let closed):
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            var t = atan2f(p[v], p[u]) / step
            if !closed {
                // Fold the unused part of the circle onto whichever end is nearer.
                let turn = 2 * Float.pi / Swift.abs(step), middle = Float(count - 1) * 0.5
                t -= ((t - middle) / turn).rounded() * turn
            }
            let i = closed ? t.rounded() : max(0, min(Float(count - 1), t.rounded()))
            for k in [i, t > i ? i + 1 : i - 1] {
                var index = Int(k)
                if closed {
                    index %= count
                    if index < 0 { index += count }
                } else if index < 0 || index >= count {
                    continue
                }
                let angle = -Float(index) * step, c = cosf(angle), s = sinf(angle)
                var q = p
                q[u] = p[u] * c - p[v] * s
                q[v] = p[u] * s + p[v] * c
                body(q)
            }
        }
    }

    override func local(_ p: V3) -> V3 {
        var best = Float.infinity, at = p
        copies(p) { q in let d = child.distance(q); if d < best { best = d; at = q } }
        return at
    }

    override func distance(_ p: V3) -> Float {
        withUnsafeTemporaryAllocation(of: Float.self, capacity: 8) { v in
            var n = 0
            copies(p) { q in v[n] = child.distance(q); n += 1 }
            return formBlend(v, count: n, blend: blend)
        }
    }

    override func range(_ p: V3, _ r: Float) -> (low: Float, high: Float) {
        var low = Float.infinity, high = Float.infinity
        copies(p) { q in let v = child.range(q, r); low = min(low, v.low); high = min(high, v.high) }
        return (low - 0.75 * blend, high)
    }
}
