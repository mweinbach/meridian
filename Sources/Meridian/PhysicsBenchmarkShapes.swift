import Foundation

/// The benchmark scenes that use capsules, cylinders, hulls and triangle
/// meshes. Like the others they are built from integers and one hash.
extension PhysicsBenchmark {
    /// A hexagonal bipyramid a metre across: eight corners and twelve faces,
    /// none of them square to an axis.
    static var gem: Mesh {
        let ring = [(0.5, 0.0), (0.25, 0.4330127), (-0.25, 0.4330127), (-0.5, 0.0), (-0.25, -0.4330127), (0.25, -0.4330127)]
        var vertices = ring.map { Vertex(position: V3(Float($0.0), 0, Float($0.1)), normal: V3(0, 1, 0), uv: .zero) }
        vertices.append(Vertex(position: V3(0, 0.5, 0), normal: V3(0, 1, 0), uv: .zero))
        vertices.append(Vertex(position: V3(0, -0.5, 0), normal: V3(0, -1, 0), uv: .zero))
        var indices = [UInt32]()
        for i in 0..<6 {
            let a = UInt32(i), b = UInt32((i + 1) % 6)
            indices += [6, b, a, 7, a, b]
        }
        return Mesh(vertices: vertices, indices: indices)
    }

    /// A square sheet of `cells` by `cells` quads, one unit across, lifted
    /// to `height` at each corner.
    static func sheet(cells: Int, height: (Int, Int) -> Double) -> Mesh {
        var vertices = [Vertex](), indices = [UInt32]()
        for j in 0...cells {
            for i in 0...cells {
                let p = V3(Float(Double(i) / Double(cells) - 0.5), Float(height(i, j)), Float(Double(j) / Double(cells) - 0.5))
                vertices.append(Vertex(position: p, normal: V3(0, 1, 0), uv: .zero))
            }
        }
        for j in 0..<cells {
            for i in 0..<cells {
                let a = UInt32(j * (cells + 1) + i), b = a + 1, c = a + UInt32(cells + 1), d = c + 1
                indices += [a, c, b, b, c, d]
            }
        }
        return Mesh(vertices: vertices, indices: indices)
    }

    /// Body `n` of a mixed scene: a box, a ball, a capsule, a cylinder or a
    /// gem, 0.6 to 1 m across and 400 kg/m³ by the volume of its box.
    static func mixed(_ n: Int, named id: String, at position: D3, kinds: Int = 5) -> Entity {
        let kind = min(kinds - 1, Int(unit(n, 3) * Double(kinds)))
        let size = { (salt: UInt64) in Float(0.6 + 0.4 * unit(n, salt)) }
        let axis = ColliderSettings.Axis.allCases[min(2, Int(unit(n, 7) * 3))]
        var scale = V3(size(4), size(5), size(6))
        var body = Body(mass: 0, restitution: 0.1, shape: [.box, .sphere, .capsule, .cylinder, .hull][kind])
        if kind == 1 { scale = V3(repeating: scale.x) }
        if kind == 2 || kind == 3 {
            // Twice as long as it is wide, along any of its own axes.
            scale = V3(repeating: 0.5 * scale.x)
            scale[axis.index] *= 2
            body.collider = ColliderSettings(axis: axis)
        }
        var entity = Entity(id: id, mesh: kind == 1 ? "sphere" : kind == 4 ? "gem" : "cube", position: position, scale: scale, body: body)
        entity.body?.mass = Float(400 * Double(scale.x * scale.y * scale.z))
        return entity
    }

    func buildShapes(_ game: Game, name: (Int) -> String) throws {
        game.register(mesh: Self.gem, as: "gem")
        switch self {
        case .landscape:
            // A dish 24 m across and 1.8 m deep at the corners with every
            // corner of a triangle knocked up to 12 cm out of true, so no
            // two faces lie flat, and the pen of the pile standing in it.
            let cells = 48
            let land = Self.sheet(cells: cells) { i, j in
                let x = Double(i) / Double(cells) - 0.5, z = Double(j) / Double(cells) - 0.5
                return 3.6 * (x * x + z * z) + 0.12 * Self.unit(j * (cells + 1) + i, 9)
            }
            game.register(mesh: land, as: "land")
            try game.upsert(Entity(id: "land", mesh: "land", position: .zero, scale: V3(24, 1, 24), body: Body(kind: .kinematic, shape: .mesh)))
            for (n, side) in [D3(1, 0, 0), D3(-1, 0, 0), D3(0, 0, 1), D3(0, 0, -1)].enumerated() {
                try game.upsert(Entity(id: "wall\(n)", position: D3(side.x * 5, 4, side.z * 5),
                                       scale: side.x != 0 ? V3(1, 24, 11) : V3(11, 24, 1), solid: true))
            }
            for n in 0..<200 {
                let p = D3(Double(n % 5 - 2) * 1.4 + 0.2 * (Self.unit(n, 1) - 0.5), 2 + Double(n / 25) * 1.4,
                           Double(n / 5 % 5 - 2) * 1.4 + 0.2 * (Self.unit(n, 2) - 0.5))
                try game.upsert(Self.mixed(n, named: name(n), at: p))
            }
        case .scatter:
            // 2,500 bodies three metres apart on one flat sheet of 20,000
            // triangles, among 625 fixed posts. Few of them ever touch, so
            // finding which do is most of the work.
            let side = 50, pitch = 3.0
            game.register(mesh: Self.sheet(cells: 100) { _, _ in 0 }, as: "ground")
            let span = Float(Double(side + 2) * pitch)
            try game.upsert(Entity(id: "ground", mesh: "ground", position: .zero, scale: V3(span, 1, span), body: Body(kind: .kinematic, shape: .mesh)))
            for n in 0..<side * side {
                let x = (Double(n % side) - Double(side - 1) * 0.5) * pitch, z = (Double(n / side) - Double(side - 1) * 0.5) * pitch
                if n % side % 2 == 1 && n / side % 2 == 1 {
                    try game.upsert(Entity(id: "post\(n)", position: D3(x + 1.5, 1, z + 1.5), scale: V3(0.6, 2, 0.6), solid: true))
                }
                // Two to five centimetres above the sheet, whatever its shape.
                var body = Self.mixed(n, named: "b" + String(10_000 + n).dropFirst(), at: .zero)
                body.position = D3(x + 0.8 * (Self.unit(n, 1) - 0.5), Double(body.scale.y) * 0.5 + 0.02 + 0.03 * Self.unit(n, 8),
                                   z + 0.8 * (Self.unit(n, 2) - 0.5))
                try game.upsert(body)
            }
        default: break
        }
    }
}
