import Foundation

extension Vertex {
    /// A second set of texture coordinates and how much of it to show, as
    /// the bark of a growth carries near each fork. The vertex's own `uv` is
    /// what a reader of one set sees. A renderer that reads both takes the
    /// first set as `uv` less `weight` times `difference`, and the second as
    /// the first plus `difference`, reads the maps at each, and mixes the two
    /// by `weight`. Kept in the vertex's spare bytes: the difference in
    /// 1/256 of a repeat, the weight in 1/32767.
    @_spi(MeridianShaders) public struct Fork: Equatable, Sendable {
        /// Steps of the stored difference in one repeat.
        static let steps: Float = 256
        /// The largest difference the vertex can hold, in repeats.
        static let reach = Float(Int16.max) / steps

        var difference: V2
        var weight: Float

        /// The second set less the first, and the second's share, 0...1.
        /// Nil when the difference is too large to keep.
        init?(difference: V2, weight: Float) {
            guard abs(difference.x) < Self.reach, abs(difference.y) < Self.reach, weight.isFinite else { return nil }
            self.difference = difference
            self.weight = max(0, min(1, weight))
        }

        init(_ stored: SIMD4<Int16>) {
            difference = V2(Float(stored.x), Float(stored.y)) / Self.steps
            weight = max(0, Float(stored.z) / Float(Int16.max))
        }

        var stored: SIMD4<Int16> {
            SIMD4(Int16((difference.x * Self.steps).rounded()), Int16((difference.y * Self.steps).rounded()),
                  Int16((weight * Float(Int16.max)).rounded()), 0)
        }

        /// The two sets at a vertex whose single set is `uv`.
        func sets(_ uv: V2) -> (first: V2, second: V2) {
            let first = uv - difference * weight
            return (first, first + difference)
        }
    }

    @_spi(MeridianShaders) public var fork: Fork {
        get { Fork(liquid) }
        set { liquid = newValue.stored }
    }
}

/// A point of a forked surface as the renderers read it: the maps at both of
/// its sets of coordinates, mixed by the weight. Each set runs on without a
/// break, so the mix does too, where one set alone, or the two eased into one,
/// would slip. Nil for a triangle none of whose corners carries a second set.
struct ForkTaps {
    /// The second set's share.
    let weight: Float
    let first, second: SoftwareUV
    /// Each set's directions across the triangle, as `TangentFrame` keeps them.
    private let frames: ((V3, V3), (V3, V3))

    /// At a point of one of the draw's triangles, given the corners' shares
    /// of it, and `dx` and `dy` steps along the surface in the world, one
    /// sample's footprint.
    init?(_ draw: Draw, triangle i: Int, at w: V3, dx: V3, dy: V3) {
        let mesh = draw.mesh
        let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[i + 1])]
        let c = mesh.vertices[Int(mesh.indices[i + 2])]
        guard a.liquid != .zero || b.liquid != .zero || c.liquid != .zero else { return nil }
        self.init(a, b, c, ab: draw.transform(b.position - a.position) - draw.offset,
                  ac: draw.transform(c.position - a.position) - draw.offset, at: w, dx: dx, dy: dy)
    }

    /// The same taps from a triangle's corners and two of its edge vectors,
    /// for a bake reading a mesh that has no draw of its own.
    init(_ a: Vertex, _ b: Vertex, _ c: Vertex, ab: V3, ac: V3, at w: V3, dx: V3, dy: V3) {
        let fa = a.fork.sets(a.uv), fb = b.fork.sets(b.uv), fc = c.fork.sets(c.uv)
        weight = max(0, min(1, a.fork.weight * w.x + b.fork.weight * w.y + c.fork.weight * w.z))
        let n = cross(ab, ac), area = dot(n, n)
        // How far each step goes toward the second and third corners.
        let ds = area > 0 ? cross(ac, n) / area : .zero, dt = area > 0 ? cross(n, ab) / area : .zero
        let toward = (V2(dot(dx, ds), dot(dx, dt)), V2(dot(dy, ds), dot(dy, dt)))
        func read(_ p: V2, _ q: V2, _ r: V2) -> (SoftwareUV, (V3, V3)) {
            let s = q - p, t = r - p
            let det = s.x * t.y - s.y * t.x
            let sign: Float = det == 0 ? 0 : (det < 0 ? -1 : 1)
            return (SoftwareUV(uv: p * w.x + q * w.y + r * w.z, dx: s * toward.0.x + t * toward.0.y,
                               dy: s * toward.1.x + t * toward.1.y),
                    ((ab * t.y - ac * s.y) * sign, (ac * s.x - ab * t.x) * sign))
        }
        let one = read(fa.first, fb.first, fc.first), two = read(fa.second, fb.second, fc.second)
        (first, second) = (one.0, two.0)
        frames = (one.1, two.1)
    }

    /// A point of a triangle given in the world: its corners' shares of it.
    static func weights(of p: V3, _ draw: Draw, triangle i: Int) -> V3 {
        let mesh = draw.mesh
        let a = draw.transform(mesh.vertices[Int(mesh.indices[i])].position)
        let ab = draw.transform(mesh.vertices[Int(mesh.indices[i + 1])].position) - a
        let ac = draw.transform(mesh.vertices[Int(mesh.indices[i + 2])].position) - a
        let n = cross(ab, ac), area = dot(n, n)
        guard area > 0 else { return V3(1, 0, 0) }
        let r = p - a, y = dot(cross(r, ac), n) / area, z = dot(cross(ab, r), n) / area
        return V3(1 - y - z, y, z)
    }

    private func mix(_ read: (SoftwareUV) -> V4) -> V4 {
        if weight <= 0 { return read(first) }
        if weight >= 1 { return read(second) }
        return read(first) * (1 - weight) + read(second) * weight
    }

    func sample(_ map: Texture2D) -> V4 { mix { $0.sample(map) } }

    func rgb(_ map: Texture2D) -> V3 {
        let p = sample(map)
        return V3(p.x, p.y, p.z)
    }

    /// A normal map turned on to the surface in each set's own frame, and
    /// only then mixed. `encoded` carries the mean length of the two texels,
    /// which is all that roughness filtering reads.
    func mapped(_ map: Texture2D, around n: V3) -> (normal: V3, encoded: V3) {
        func lean(_ uv: SoftwareUV, _ frame: (V3, V3)) -> (V3, Float) {
            let m = uv.detail(map) * 2 - V3(repeating: 1)
            let t = normalized(frame.0 - n * dot(frame.0, n))
            let b = cross(n, t), hand = dot(b, frame.1)
            guard hand != 0, t.x.isFinite else { return (n, length(m)) }
            let leaned = t * m.x + b * (hand < 0 ? -m.y : m.y) + n * m.z
            return (leaned == .zero ? n : normalized(leaned), length(m))
        }
        var sum = V3.zero, span: Float = 0
        if weight < 1 {
            let (normal, size) = lean(first, frames.0)
            sum += normal * (1 - weight)
            span += size * (1 - weight)
        }
        if weight > 0 {
            let (normal, size) = lean(second, frames.1)
            sum += normal * weight
            span += size * weight
        }
        return (sum == .zero ? n : normalized(sum), V3(0.5, 0.5, 0.5 + 0.5 * span))
    }
}
