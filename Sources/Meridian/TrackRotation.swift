import Foundation

/// Unit quaternion behind rotation tracks. It converts through Basis, so it
/// shares the entity's yaw, pitch and roll convention exactly. Kept small and
/// internal so an engine-wide orientation type can replace it later.
struct TrackRotation: Equatable {
    var w, x, y, z: Double

    init(w: Double, x: Double, y: Double, z: Double) {
        self.w = w
        self.x = x
        self.y = y
        self.z = z
    }

    init(yaw: Double, pitch: Double, roll: Double) {
        let b = Basis(pitch: Float(pitch), yaw: Float(yaw), roll: Float(roll))
        // Columns are the rotated local axes.
        let m00 = b.x.x, m10 = b.x.y, m20 = b.x.z, m01 = b.y.x, m11 = b.y.y, m21 = b.y.z
        let m02 = b.z.x, m12 = b.z.y, m22 = b.z.z
        let trace = m00 + m11 + m22
        if trace > 0 {
            let s = (trace + 1).squareRoot() * 2
            self.init(w: s / 4, x: (m21 - m12) / s, y: (m02 - m20) / s, z: (m10 - m01) / s)
        } else if m00 > m11 && m00 > m22 {
            let s = (1 + m00 - m11 - m22).squareRoot() * 2
            self.init(w: (m21 - m12) / s, x: s / 4, y: (m01 + m10) / s, z: (m02 + m20) / s)
        } else if m11 > m22 {
            let s = (1 + m11 - m00 - m22).squareRoot() * 2
            self.init(w: (m02 - m20) / s, x: (m01 + m10) / s, y: s / 4, z: (m12 + m21) / s)
        } else {
            let s = (1 + m22 - m00 - m11).squareRoot() * 2
            self.init(w: (m10 - m01) / s, x: (m02 + m20) / s, y: (m12 + m21) / s, z: s / 4)
        }
        self = normalized
    }

    var basis: Basis {
        Basis(x: D3(1 - 2 * (y * y + z * z), 2 * (x * y + w * z), 2 * (x * z - w * y)),
              y: D3(2 * (x * y - w * z), 1 - 2 * (x * x + z * z), 2 * (y * z + w * x)),
              z: D3(2 * (x * z + w * y), 2 * (y * z - w * x), 1 - 2 * (x * x + y * y)))
    }

    /// Yaw, pitch and roll in the entity convention.
    var angles: [Double] {
        var probe = Entity(id: "", position: .zero)
        basis.apply(to: &probe)
        return [Double(probe.yaw), Double(probe.pitch ?? 0), Double(probe.roll ?? 0)]
    }

    var normalized: Self {
        let n = (w * w + x * x + y * y + z * z).squareRoot()
        return n > 0 ? Self(w: w / n, x: x / n, y: y / n, z: z / n) : Self(w: 1, x: 0, y: 0, z: 0)
    }

    func dot(_ o: Self) -> Double { w * o.w + x * o.x + y * o.y + z * o.z }
    var negated: Self { Self(w: -w, x: -x, y: -y, z: -z) }
    var conjugate: Self { Self(w: w, x: -x, y: -y, z: -z) }

    static func * (a: Self, b: Self) -> Self {
        Self(w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
             x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
             y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
             z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w)
    }

    /// Same hemisphere as a reference, so interpolation takes the short arc.
    func near(_ reference: Self) -> Self { dot(reference) < 0 ? negated : self }

    func slerp(_ to: Self, _ t: Double, shortest: Bool = true) -> Self {
        let end = shortest ? to.near(self) : to
        let cosine = min(1, max(-1, dot(end)))
        if abs(cosine) > 0.9995 {
            return Self(w: w + (end.w - w) * t, x: x + (end.x - x) * t, y: y + (end.y - y) * t,
                        z: z + (end.z - z) * t).normalized
        }
        let angle = acos(cosine), s = sin(angle)
        let a = sin((1 - t) * angle) / s, b = sin(t * angle) / s
        return Self(w: w * a + end.w * b, x: x * a + end.x * b, y: y * a + end.y * b, z: z * a + end.z * b)
    }

    var log: Self {
        let v = (x * x + y * y + z * z).squareRoot()
        guard v > 1e-12 else { return Self(w: 0, x: x, y: y, z: z) }
        let k = atan2(v, w) / v
        return Self(w: 0, x: x * k, y: y * k, z: z * k)
    }

    var exp: Self {
        let angle = (x * x + y * y + z * z).squareRoot()
        guard angle > 1e-12 else { return Self(w: 1, x: x, y: y, z: z).normalized }
        let k = sin(angle) / angle
        return Self(w: cos(angle), x: x * k, y: y * k, z: z * k)
    }

    /// Shoemake's inner control point, giving a C1 spline through the keys.
    /// Neighbours must already be in the current key's hemisphere.
    static func control(_ previous: Self?, _ current: Self, _ next: Self?) -> Self {
        guard let previous, let next else { return current }
        let inverse = current.conjugate
        let a = (inverse * next).log, b = (inverse * previous).log
        let sum = Self(w: 0, x: -(a.x + b.x) / 4, y: -(a.y + b.y) / 4, z: -(a.z + b.z) / 4)
        return current * sum.exp
    }

    static func squad(_ a: Self, _ b: Self, _ sa: Self, _ sb: Self, _ t: Double) -> Self {
        a.slerp(b, t, shortest: false).slerp(sa.slerp(sb, t, shortest: false), 2 * t * (1 - t), shortest: false).normalized
    }
}
