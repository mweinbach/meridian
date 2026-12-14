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
