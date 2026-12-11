import Foundation

/// A rigid skin transform in glTF's (x, y, z, w) quaternion convention.
struct GLTFDualQuaternion: Sendable {
    private(set) var real, dual: V4

    private static func product(_ a: V4, _ b: V4) -> Float {
        a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
    }

    init?(_ m: GLTFAffine) {
        let x = m.x, y = m.y, z = m.z
        // Allow accumulated Float error through the joint hierarchy. A scale,
        // shear or reflection needs the full affine skinning path.
        let tolerance: Float = 0.0001
        guard abs(dot(x, x) - 1) < tolerance, abs(dot(y, y) - 1) < tolerance,
              abs(dot(z, z) - 1) < tolerance, abs(dot(x, y)) < tolerance,
              abs(dot(x, z)) < tolerance, abs(dot(y, z)) < tolerance,
              dot(cross(x, y), z) > 0, m.t.x.isFinite, m.t.y.isFinite, m.t.z.isFinite
        else { return nil }

        // Select a well-conditioned quaternion component even near a half turn.
        let q: V4
        let trace = x.x + y.y + z.z
        if trace > 0 {
            q = V4(y.z - z.y, z.x - x.z, x.y - y.x, 1 + trace)
        } else if x.x > y.y && x.x > z.z {
            q = V4(1 + x.x - y.y - z.z, x.y + y.x, x.z + z.x, y.z - z.y)
        } else if y.y > z.z {
            q = V4(x.y + y.x, 1 + y.y - x.x - z.z, y.z + z.y, z.x - x.z)
        } else {
            q = V4(x.z + z.x, y.z + z.y, 1 + z.z - x.x - y.y, x.y - y.x)
        }
        real = q / Self.product(q, q).squareRoot()
        let v = V3(real.x, real.y, real.z)
        dual = V4(m.t * real.w + cross(m.t, v), -dot(m.t, v)) * 0.5
    }

    mutating func scale(by weight: Float) {
        real *= weight
        dual *= weight
    }

    mutating func add(_ other: Self, weight: Float, alignedTo reference: V4) {
        // q and -q represent the same motion. Flip both halves together.
        let signedWeight = Self.product(reference, other.real) < 0 ? -weight : weight
        real += other.real * signedWeight
        dual += other.dual * signedWeight
    }

    mutating func normalize() {
        // With nonnegative weights and a contributing reference quaternion,
        // the sum's projection onto that reference is at least its weight.
        scale(by: 1 / Self.product(real, real).squareRoot())
        dual -= real * Self.product(real, dual)
    }

    // Fuse rotation and translation to avoid constructing a matrix per vertex.
    func point(_ p: V3) -> V3 {
        let r = V3(real.x, real.y, real.z)
        let u = cross(r, p) + V3(dual.x, dual.y, dual.z)
        return p + (u * real.w + cross(r, u) - r * dual.w) * 2
    }

    func direction(_ n: V3) -> V3 {
        let r = V3(real.x, real.y, real.z), u = cross(r, n)
        return n + (u * real.w + cross(r, u)) * 2
    }
}
