import Foundation

/// Rows run up the meridian; columns go around Y, starting and ending at -Z.
/// Keep distinct seam UVs but reuse the exact same circle positions at the wrap.
struct Revolution {
    private let segments: Int
    private let circle: [V2]
    private var previous: (base: UInt32, pole: Bool)?
    private(set) var mesh: MeshBuilder

    init(segments: Int, rows: Int) {
        self.segments = segments
        circle = (0...segments).map { i in
            if i == 0 || i == segments { return V2(0, -1) }
            let angle = (Float(i) / Float(segments) - 0.5) * (2 * Float.pi)
            return V2(sinf(angle), cosf(angle))
        }
        mesh = MeshBuilder(vertices: rows * (segments + 1), triangles: (rows - 1) * segments * 2)
    }

    /// A pole has one vertex per wedge, not a collapsed ring of quads. The
    /// midpoint azimuth gives a cone tip its per-wedge slope and unwrapped U.
    mutating func ring(_ p: V2, normal: V2, v: Float, join: Bool = true) {
        let pole = p.x == 0, base = UInt32(mesh.vertices.count)
        for i in 0..<(pole ? segments : segments + 1) {
            var d = circle[i]
            if pole && normal.x != 0 {
                d += circle[i + 1]
                d /= hypotf(d.x, d.y)
            }
            let u = (Float(i) + (pole ? 0.5 : 0)) / Float(segments)
            let vertex = Vertex(position: V3(d.x * p.x, p.y, d.y * p.x),
                                normal: V3(d.x * normal.x, normal.y, d.y * normal.x), uv: V2(u, v))
            mesh.vertices.append(vertex)
        }
        if join, let previous {
            for i in 0..<UInt32(segments) {
                let a = previous.base + i, b = base + i
                // Between two rings the pair is a quad cut from a + 1 to b.
                let quad = !previous.pole && !pole
                if !previous.pole { mesh.triangle(a, a + 1, b, sides: quad ? 5 : 7) }
                if !pole { mesh.triangle(a + (previous.pole ? 0 : 1), b + 1, b, sides: quad ? 3 : 7) }
            }
        }
        previous = (base, pole)
    }

    /// Planar UVs and a hard rim for disks and annuli. Circle samples match
    /// the wall exactly, including for odd segment counts.
    mutating func cap(_ p: V2, inner: Float = 0, top: Bool) {
        guard p.x > 0 else { return }
        let base = UInt32(mesh.vertices.count)
        let sign: Float = top ? 1 : -1
        let n = V3(0, sign, 0)
        for i in 0..<segments {
            let d = circle[i]
            let uv = V2(d.x, d.y * sign) * 0.5
            mesh.vertices.append(Vertex(position: V3(d.x * p.x, p.y, d.y * p.x), normal: n, uv: 0.5 + uv))
            if inner > 0 {
                mesh.vertices.append(Vertex(position: V3(d.x * inner, p.y, d.y * inner), normal: n,
                                            uv: 0.5 + uv * (inner / p.x)))
            }
        }
        let center = UInt32(mesh.vertices.count)
        if inner == 0 {
            mesh.vertices.append(Vertex(position: V3(0, p.y, 0), normal: n, uv: V2(repeating: 0.5)))
        }
        for i in 0..<segments {
            let j = (i + 1) % segments
            let a = base + UInt32(top ? i : j) * (inner > 0 ? 2 : 1)
            let b = base + UInt32(top ? j : i) * (inner > 0 ? 2 : 1)
            if inner > 0 { mesh.quad(a + 1, a, b, b + 1) }
            else { mesh.triangle(center, a, b, sides: 2) }
        }
    }

    func build() -> Mesh { mesh.build() }
}

extension ShapeRecipe {
    func cylinder() throws -> Mesh {
        let tube = kind == "tube", cone = kind == "cone"
        let inner: Float = tube ? radius - thickness : 0
        if tube && !(inner > 0 && inner < radius) {
            throw ModelingError("Tube wall must be thinner than the radius")
        }
        var solid = Revolution(segments: segments, rows: tube ? 8 : 4)
        let a = V2(radius, -height / 2), b = V2(cone ? 0 : radius, height / 2)
        let n = V2(height, radius - b.x) / hypotf(height, radius - b.x)
        solid.ring(a, normal: n, v: 1)
        solid.ring(b, normal: n, v: 0)
        if tube {
            solid.ring(V2(inner, b.y), normal: V2(-1, 0), v: 0, join: false)
            solid.ring(V2(inner, a.y), normal: V2(-1, 0), v: 1)
        }
        solid.cap(a, inner: inner, top: false)
        solid.cap(b, inner: inner, top: true)
        return solid.build()
    }

    func capsule() throws -> Mesh {
        let offset = kind == "sphere" ? 0 : height / 2 - radius
        guard offset >= 0 else { throw ModelingError("Capsule height must be at least its diameter") }
        let steps = (segments + 3) / 4
        let length = Float.pi * radius + 2 * offset
        var solid = Revolution(segments: segments, rows: 2 * (steps + 1))
        for i in -steps...steps {
            if i == 0 {
                let n = V2(1, 0)
                if offset > 0 { solid.ring(V2(radius, -offset), normal: n, v: 0.5 + offset / length) }
                solid.ring(V2(radius, offset), normal: n, v: 0.5 - offset / length)
            } else {
                let angle = Float(i) / Float(steps) * (.pi / 2)
                let sign: Float = i < 0 ? -1 : 1
                let n = abs(i) == steps ? V2(0, sign) : V2(cosf(angle), sinf(angle))
                let p = V2(n.x * radius, n.y * radius + sign * offset)
                solid.ring(p, normal: n, v: saturate(0.5 - (radius * angle + sign * offset) / length))
            }
        }
        return solid.build()
    }

    func torus() throws -> Mesh {
        let steps = max(8, (segments + 1) / 2)
        guard thickness < radius, thickness * sinf(2 * .pi / Float(steps)) > radius.ulp else {
            throw ModelingError("Torus minor radius must be resolvable and smaller than the major radius")
        }
        var solid = Revolution(segments: segments, rows: steps + 1)
        for i in 0...steps {
            let t = Float(i) / Float(steps), angle = t * (2 * .pi)
            let n = i == 0 || i == steps ? V2(1, 0) : V2(cosf(angle), sinf(angle))
            solid.ring(V2(radius, 0) + n * thickness, normal: n, v: 1 - t)
        }
        return solid.build()
    }

    func lathe() throws -> Mesh {
        guard profile.count >= 2, profile[0].y < profile[profile.count - 1].y else {
            throw ModelingError("Lathe needs a bottom-to-top (radius, Y) profile")
        }
        let last = profile.count - 1
        // Include the implicit caps and rotation axis when checking the contour,
        // so a return fold cannot cut through an end disk.
        var polygon: [ProjectedCorner] = []
        polygon.reserveCapacity(profile.count + 2)
        if profile[0].x > 0 { polygon.append(ProjectedCorner(x: 0, y: Double(profile[0].y), index: 0)) }
        for (i, p) in profile.enumerated() {
            guard p.x > 0 || (p.x == 0 && (i == 0 || i == last)) else {
                throw ModelingError("Lathe radius must be positive except at the ends")
            }
            polygon.append(ProjectedCorner(x: Double(p.x), y: Double(p.y), index: UInt32(i)))
        }
        if profile[last].x > 0 { polygon.append(ProjectedCorner(x: 0, y: Double(profile[last].y), index: 0)) }
        try ProjectedCorner.validate(polygon)

        var length: Float = 0
        var normals: [V2] = [], distances: [Float] = [0]
        normals.reserveCapacity(last)
        distances.reserveCapacity(profile.count)
        for i in 0..<last {
            let edge = profile[i + 1] - profile[i]
            let step = hypotf(edge.x, edge.y)
            guard step > 0 else { throw ModelingError("Lathe has a zero-length edge") }
            normals.append(V2(edge.y, -edge.x) / step)
            length += step
            distances.append(length)
        }

        // Smooth shallow turns using the tangent bisector. Split sharper ones
        // (over 60 degrees) so a turned lip or shoulder keeps its crisp edge.
        var solid = Revolution(segments: segments, rows: profile.count + 2)
        solid.ring(profile[0], normal: normals[0], v: 1)
        for i in 1..<last {
            let a = normals[i - 1], b = normals[i], v = 1 - distances[i] / length
            if a.x * b.x + a.y * b.y < 0.5 {
                solid.ring(profile[i], normal: a, v: v)
                solid.ring(profile[i], normal: b, v: v, join: false)
            } else {
                let sum = a + b
                solid.ring(profile[i], normal: sum / hypotf(sum.x, sum.y), v: v)
            }
        }
        solid.ring(profile[last], normal: normals[last - 1], v: 0)
        solid.cap(profile[0], top: false)
        solid.cap(profile[last], top: true)
        return solid.build()
    }
}
