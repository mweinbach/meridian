import Foundation

// Local detail uses its own stream, never the placement hash. Adding needles to
// a branch, for example, cannot move the next tree or change its dimensions.
struct SceneryRandom {
    private var state: UInt32

    init(_ seed: UInt32) { state = seed }

    mutating func unit() -> Float {
        state = state &* 1_664_525 &+ 1_013_904_223
        return Float(state >> 8) * 0x1p-24
    }

    mutating func signed() -> Float { unit() * 2 - 1 }
}

/// A tile has one batch per material. Geometry stays in metres relative to the
/// tile, even for small details like the tips of the branches.
struct SceneryMesh {
    var vertices = [Vertex]()
    var indices = [UInt32]()
    let repeatMetres: Float

    init(repeatMetres: Float = 1) { self.repeatMetres = repeatMetres }

    func append(to parts: inout [TerrainPart], center: D3, material: @autoclosure () -> Material) {
        if !indices.isEmpty {
            let mesh = Mesh(vertices: vertices, indices: indices)
            parts.append(TerrainPart(mesh: mesh, material: material(), center: center))
        }
    }

    mutating func quad(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) {
        indices.append(a); indices.append(b); indices.append(c)
        indices.append(c); indices.append(d); indices.append(a)
    }

    // Choose one projection per face, not per vertex, so no triangle interpolates
    // across a projection discontinuity. Horizontal stone courses share a datum.
    mutating func face(_ a: V3, _ b: V3, _ c: V3, _ d: V3? = nil) {
        let n = normalized(cross(b - a, c - a))
        let vertical = abs(n.y) > max(abs(n.x), abs(n.z))
        let side = abs(n.x) > abs(n.z)
        let scale = repeatMetres
        func vertex(_ p: V3) -> Vertex {
            let uv = vertical ? V2(p.x, p.z) : V2(side ? p.z : p.x, -p.y)
            return Vertex(position: p, normal: n, uv: uv / scale)
        }
        let i = UInt32(vertices.count)
        vertices.append(vertex(a)); vertices.append(vertex(b)); vertices.append(vertex(c))
        if let d {
            vertices.append(vertex(d))
            quad(i, i + 1, i + 2, i + 3)
        } else {
            indices.append(i); indices.append(i + 1); indices.append(i + 2)
        }
    }

    /// Tapered round section. A duplicate seam keeps a continuous tangent basis;
    /// winding around the circumference uses whole repeats of the bark or metal.
    mutating func shaft(_ a: V3, _ b: V3, _ base: Float, _ tip: Float, sides: Int, capped: Bool = false) {
        let height = length(b - a)
        let axis = (b - a) / height
        let reference = abs(axis.z) < 0.9 ? V3(0, 0, 1) : V3(0, 1, 0)
        let x = normalized(cross(axis, reference)), y = cross(axis, x)
        let repeats = max(1, (Float.pi * (base + tip) / repeatMetres).rounded())
        let start = UInt32(vertices.count)
        for i in 0...sides {
            let angle = Float(i % sides) * (2 * .pi / Float(sides))
            let radial = x * cosf(angle) + y * sinf(angle)
            let n = normalized(radial + axis * ((base - tip) / height))
            let u = Float(i) / Float(sides) * repeats
            vertices.append(Vertex(position: a + radial * base, normal: n, uv: V2(u, height / repeatMetres)))
            vertices.append(Vertex(position: b + radial * tip, normal: n, uv: V2(u, 0)))
            if i > 0 {
                let j = start + UInt32(i * 2)
                quad(j - 2, j, j + 1, j - 1)
            }
        }
        if capped {
            for i in 0..<sides {
                let p = Int(start) + i * 2
                face(a, vertices[p + 2].position, vertices[p].position)
                face(b, vertices[p + 1].position, vertices[p + 3].position)
            }
        }
    }
}
