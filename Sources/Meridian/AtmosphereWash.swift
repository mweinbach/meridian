import Foundation

/// Thin, broken crests catch the light at grazing angles. Shrink their width
/// and height together instead of drawing transparent decals over the lake.
struct AtmosphereWash {
    private var shape = SceneryMesh()
    private static let water = Material(color: V3(0.34, 0.56, 0.59), roughness: 0.23)
    private static let up = V3(0, 1, 0)

    // XZ is the radial direction, Y the width envelope. Sample the broken
    // outline once; only its radius, orientation and steepness change in play.
    private static let arcs: [[V3]] = {
        let spans: [(Float, Float, Int)] = [(-1.54, -0.91, 6), (-0.85, 0.32, 11),
                                          (0.38, 0.79, 4), (0.93, 1.47, 5)]
        return spans.map { start, end, steps in
            (0...steps).map { i in
                let t = Float(i) / Float(steps)
                let a = start + t * (end - start)
                let r = 1 + 0.041 * sinf(a * 9) + 0.018 * cosf(a * 16)
                let width = sinf(.pi * t) * (0.77 + 0.23 * sinf(a * 25))
                return V3(r * cosf(a), width, r * sinf(a))
            }
        }
    }()

    mutating func wake(at center: V3, forward: V3, phase: Float, motion: Float, scale: Float) {
        guard scale > 0.01 else { return }
        let start = phase - 0.76  // right hand enters just after three quarters of a stroke
        let right = V3(-forward.z, 0, forward.x)
        shape.vertices.reserveCapacity(shape.vertices.count + 180)
        shape.indices.reserveCapacity(shape.indices.count + 372)
        for hand in 0..<2 {
            let side: Float = hand == 0 ? 1 : -1
            let outward = right * side
            let cycle = start + Float(hand) * 0.5
            let age = cycle - floorf(cycle)
            let falloff = sinf(.pi * age)
            let trail = age * (0.41 + motion * 2.17) - 0.4
            let source = center + (outward * 0.26 - forward * trail) * scale
            let radius = (0.12 + 0.68 * age) * scale
            let thickness = (0.015 + 0.014 * motion) * falloff * scale
            for arc in Self.arcs {
                for (j, point) in arc.enumerated() {
                    let radial = outward * point.x - forward * point.z
                    let p = source + radial * radius
                    let width = thickness * point.y
                    let crest = Self.up * (0.0015 + width * 0.67)
                    let n = radial * (0.62 * falloff)
                    let i = UInt32(shape.vertices.count)
                    shape.vertices.append(Vertex(position: p + crest - radial * width,
                                                 normal: normalized(Self.up - n), uv: .zero))
                    shape.vertices.append(Vertex(position: p + Self.up * 0.001 + radial * width,
                                                 normal: normalized(Self.up + n), uv: .zero))
                    if j > 0 {
                        if hand == 0 { shape.quad(i - 2, i, i + 1, i - 1) }
                        else { shape.quad(i - 1, i + 1, i, i - 2) }
                    }
                }
            }
            if age < 0.34 && motion > 0.04 {
                spray(source, outward, forward, age / 0.34, scale * motion)
            }
        }
    }

    private mutating func spray(_ source: V3, _ outward: V3, _ forward: V3, _ t: Float, _ size: Float) {
        let envelope = 4 * t * (1 - t) * size
        guard envelope > 0.015 else { return }
        // Mirror the trajectory, not the winding of the droplet.
        let left = V3(forward.z, 0, -forward.x)
        for i in 0..<5 {
            let f = Float(i) * 0.25
            let arc = Self.up * ((i.isMultiple(of: 2) ? 0.075 : 0.14) * envelope)
            let scatter = outward * (0.08 + 0.26 * f) + forward * (0.24 - 0.4 * f)
            let p = source + arc + scatter * (t * size)
            let width = (0.013 - 0.007 * f) * envelope
            let tip = p + (Self.up + scatter * (1 - 2 * t)) * (2.7 * width)
            let a = p - left * width
            let b = p + forward * width
            let c = p + (left - forward) * width
            shape.face(a, b, tip)
            shape.face(b, c, tip)
            shape.face(c, a, tip)
            shape.face(c, b, a)
        }
    }

    func append(to draws: inout [Draw]) {
        guard !shape.vertices.isEmpty else { return }
        let mesh = Mesh(vertices: shape.vertices, indices: shape.indices)
        draws.append(Draw(mesh: mesh, material: Self.water, offset: .zero))
    }
}
