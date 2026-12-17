import Foundation

/// A rotation as a unit quaternion in double precision, Hamilton convention:
/// `(a * b).rotate(v)` applies b first, then a. Saved as `[x, y, z, w]`.
public struct Quaternion: Sendable, Equatable, Codable {
    public var x, y, z, w: Double

    public static let identity = Quaternion(x: 0, y: 0, z: 0, w: 1)

    public init(x: Double, y: Double, z: Double, w: Double) {
        self.x = x
        self.y = y
        self.z = z
        self.w = w
    }

    /// Right-handed turn of `angle` radians about a unit axis.
    public init(axis: D3, angle: Double) {
        let s = sin(angle * 0.5)
        self.init(x: axis.x * s, y: axis.y * s, z: axis.z * s, w: cos(angle * 0.5))
    }

    /// Exponential map of a rotation vector: its direction is the axis and
    /// its length the angle. An angular velocity times a time step is one.
    public init(rotationVector v: D3) {
        let angle = (v * v).sum().squareRoot()
        // sin(θ/2)/θ tends to one half. The series avoids dividing by a
        // residual spin whose squared norm underflows.
        let k = angle > 1e-8 ? sin(angle * 0.5) / angle : 0.5 - angle * angle / 48
        self.init(x: v.x * k, y: v.y * k, z: v.z * k, w: cos(angle * 0.5))
    }

    /// The engine's intrinsic angles: roll about +Z, then pitch about +X,
    /// then yaw about −Y, which turns +Z towards −X like `Entity.yaw`.
    public init(pitch: Double, yaw: Double, roll: Double) {
        let a = cos(roll * 0.5), b = sin(roll * 0.5), c = cos(pitch * 0.5), d = sin(pitch * 0.5)
        let u = cos(yaw * 0.5), v = -sin(yaw * 0.5)
        self.init(x: u*d*a + v*c*b, y: v*c*a - u*d*b, z: u*c*b - v*d*a, w: u*c*a + v*d*b)
    }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        try self.init(x: c.decode(Double.self), y: c.decode(Double.self), z: c.decode(Double.self), w: c.decode(Double.self))
        guard c.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "A quaternion has four components")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(x)
        try c.encode(y)
        try c.encode(z)
        try c.encode(w)
    }

    public var lengthSquared: Double { x*x + y*y + z*z + w*w }

    /// Saved rotations stay within rounding of unit length. Authoring
    /// operations normalize first, so a hand-typed value is never rejected.
    public var isValid: Bool { lengthSquared.isFinite && abs(lengthSquared - 1) <= 1e-6 }

    /// Nil for a zero or non-finite quaternion, which has no direction.
    public var normalized: Quaternion? {
        let n = lengthSquared.squareRoot()
        guard n.isFinite, n > 1e-150 else { return nil }
        return Quaternion(x: x / n, y: y / n, z: z / n, w: w / n)
    }

    /// The inverse rotation of a unit quaternion.
    public var conjugate: Quaternion { Quaternion(x: -x, y: -y, z: -z, w: w) }

    public static func * (a: Quaternion, b: Quaternion) -> Quaternion {
        Quaternion(x: a.w*b.x + a.x*b.w + a.y*b.z - a.z*b.y,
                   y: a.w*b.y - a.x*b.z + a.y*b.w + a.z*b.x,
                   z: a.w*b.z + a.x*b.y - a.y*b.x + a.z*b.w,
                   w: a.w*b.w - a.x*b.x - a.y*b.y - a.z*b.z)
    }

    public func rotate(_ v: D3) -> D3 {
        // v + 2w(u × v) + 2u × (u × v) costs two cross products and no matrix.
        let u = D3(x, y, z)
        let t = 2 * D3(u.y*v.z - u.z*v.y, u.z*v.x - u.x*v.z, u.x*v.y - u.y*v.x)
        return v + w * t + D3(u.y*t.z - u.z*t.y, u.z*t.x - u.x*t.z, u.x*t.y - u.y*t.x)
    }

    /// The same rotation applied after turning by a world-space rotation
    /// vector, renormalized so that repeated integration cannot drift.
    public func turned(by rotationVector: D3) -> Quaternion {
        (Quaternion(rotationVector: rotationVector) * self).normalized ?? self
    }

    /// World-space rotation vector of the shortest turn from identity.
    public var rotationVector: D3 {
        let q = w < 0 ? Quaternion(x: -x, y: -y, z: -z, w: -w) : self
        let s = (q.x*q.x + q.y*q.y + q.z*q.z).squareRoot()
        guard s > 1e-12 else { return D3(q.x, q.y, q.z) * 2 }
        return D3(q.x, q.y, q.z) * (2 * atan2(s, q.w) / s)
    }

    /// Constant angular speed along the shorter great arc. Both q and −q are
    /// the same rotation, so the far hemisphere is flipped before blending.
    public func slerp(to end: Quaternion, _ t: Double) -> Quaternion {
        var cosine = x*end.x + y*end.y + z*end.z + w*end.w
        let b = cosine < 0 ? Quaternion(x: -end.x, y: -end.y, z: -end.z, w: -end.w) : end
        cosine = abs(cosine)
        var p = 1 - t, q = t
        // Below about 0.03° the arc and the chord agree to rounding, and
        // 1/sin of the angle would amplify the last bits of the dot product.
        if cosine < 1 - 1e-7 {
            let angle = acos(cosine), scale = 1 / sin(angle)
            p = sin((1 - t) * angle) * scale
            q = sin(t * angle) * scale
        }
        let r = Quaternion(x: p*x + q*b.x, y: p*y + q*b.y, z: p*z + q*b.z, w: p*w + q*b.w)
        return r.normalized ?? self
    }

    /// World directions of the rotated local +X, +Y and +Z axes. The scale
    /// keeps the frame orthonormal even if rounding left the norm off one.
    public var axes: (x: D3, y: D3, z: D3) {
        let s = 2 / lengthSquared
        let xx = s*x*x, yy = s*y*y, zz = s*z*z, xy = s*x*y, xz = s*x*z, yz = s*y*z, wx = s*w*x, wy = s*w*y, wz = s*w*z
        return (D3(1 - yy - zz, xy + wz, xz - wy), D3(xy - wz, 1 - xx - zz, yz + wx), D3(xz + wy, yz - wx, 1 - xx - yy))
    }

    /// From an orthonormal right-handed frame. Dividing by the largest of
    /// the four candidates keeps every branch well conditioned.
    public init(x a: D3, y b: D3, z c: D3) {
        let trace = a.x + b.y + c.z
        let q: Quaternion
        if trace > 0 {
            let s = (trace + 1).squareRoot() * 2
            q = Quaternion(x: (b.z - c.y) / s, y: (c.x - a.z) / s, z: (a.y - b.x) / s, w: s * 0.25)
        } else if a.x > b.y && a.x > c.z {
            let s = (1 + a.x - b.y - c.z).squareRoot() * 2
            q = Quaternion(x: s * 0.25, y: (b.x + a.y) / s, z: (c.x + a.z) / s, w: (b.z - c.y) / s)
        } else if b.y > c.z {
            let s = (1 + b.y - a.x - c.z).squareRoot() * 2
            q = Quaternion(x: (b.x + a.y) / s, y: s * 0.25, z: (c.y + b.z) / s, w: (c.x - a.z) / s)
        } else {
            let s = (1 + c.z - a.x - b.y).squareRoot() * 2
            q = Quaternion(x: (c.x + a.z) / s, y: (c.y + b.z) / s, z: s * 0.25, w: (a.y - b.x) / s)
        }
        self = q.normalized ?? .identity
    }

    /// Engine angles of this rotation. Pitch is within ±π/2, and at the
    /// poles the whole turn about the vertical is reported as yaw.
    public var euler: (pitch: Double, yaw: Double, roll: Double) { Basis(self).angles }
}

extension Basis {
    init(_ q: Quaternion) {
        let axes = q.axes
        self.init(x: axes.x, y: axes.y, z: axes.z)
    }
}

extension Quaternion {
    init(_ basis: Basis) { self.init(x: basis.x, y: basis.y, z: basis.z) }
}

extension Entity {
    /// The entity's rotation in its parent's space: the stored quaternion,
    /// or the one its authored angles describe. Assigning stores it and
    /// refreshes `yaw`, `pitch` and `roll` for code that reads angles.
    public var rotation: Quaternion {
        get { orientation ?? Quaternion(pitch: Double(pitch ?? 0), yaw: Double(yaw), roll: Double(roll ?? 0)) }
        set { orientation = newValue }
    }

    /// Advance by a turn about the vertical in the sense of `yaw` and `spin`.
    mutating func turn(yaw angle: Float) {
        guard let q = orientation else {
            yaw = (yaw + angle).remainder(dividingBy: 2 * .pi)
            return
        }
        if angle != 0 { orientation = (Quaternion(axis: D3(0, -1, 0), angle: Double(angle)) * q).normalized ?? q }
    }
}
