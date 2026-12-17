import Foundation

/// The benchmark scene for rolling that grows with the load: round bodies
/// of four materials and three sizes rolling to rest on a rubber mat, where
/// what a body weighs decides how far it sinks in and so how soon it stops.
/// Built from integers alone, like the others, and replaying to the last bit.
extension PhysicsBenchmark {
    /// The materials of `loaded`, a lane each for every size.
    public static let loadedMaterials: [FootstepSurface] = [.stone, .wood, .metal, .rubber]

    /// Twenty-eight bodies on a rubber mat. Twelve solid balls of stone,
    /// wood, metal and rubber at radii of 15, 25 and 35 cm, and four solid
    /// drums of the same four lying across their lanes, all rolling without
    /// slip at a metre a second. Two rubber balls of one size, one of 5 kg
    /// and one cored to 300 kg, side by side. And two boards of 20 and of
    /// 400 kg, each carried on four rubber balls and sent off at 0.4 m/s
    /// over balls rolling at half that. Nothing here sets `rolling` or
    /// `spin`: every coefficient comes from the two materials and the load.
    func buildLoaded(_ game: Game) throws {
        var mat = Entity(id: "mat", position: D3(0, -0.5, 0), scale: V3(160, 1, 160), solid: true)
        mat.physicalMaterial = FootstepSurface.rubber.rawValue
        try game.upsert(mat)
        func roller(_ id: String, _ material: FootstepSurface, radius: Double, at: D3, speed: Double = 1, mass: Double? = nil,
                    drum: Bool = false) throws {
            var scale = V3(repeating: Float(2 * radius))
            var body = Body(mass: 0, restitution: 0, shape: drum ? .cylinder : .sphere)
            if drum {
                // Lying across its lane, twice as long as it is wide.
                scale.x *= 2
                body.collider = ColliderSettings(axis: .x)
            }
            body.mass = Float(mass ?? PhysicalMaterial.preset(material).density * Double(body.volume(scale: scale)))
            body.angularVelocity = V3(Float(speed / radius), 0, 0)
            var entity = Entity(id: id, mesh: drum ? "cube" : "sphere", position: at + D3(0, radius, 0), scale: scale,
                                velocity: D3(0, 0, speed), body: body)
            entity.physicalMaterial = material.rawValue
            try game.upsert(entity)
        }
        for (m, material) in Self.loadedMaterials.enumerated() {
            for (k, radius) in [0.15, 0.25, 0.35].enumerated() {
                try roller("ball.\(material.rawValue)\(k)", material, radius: radius, at: D3(Double(4 * m + k) * 3 - 30, 0, -40))
            }
            try roller("drum.\(material.rawValue)", material, radius: 0.25, at: D3(Double(4 * m + 3) * 3 - 30, 0, -40), drum: true)
        }
        try roller("light", .rubber, radius: 0.25, at: D3(21, 0, -40), mass: 5)
        try roller("heavy", .rubber, radius: 0.25, at: D3(24, 0, -40), mass: 300)
        for (n, mass) in [20.0, 400].enumerated() {
            let centre = D3(Double(n) * 8 + 32, 0, -40)
            for (k, (x, z)) in [(-1.0, -1.0), (1, -1), (-1, 1), (1, 1)].enumerated() {
                try roller("board\(n).ball\(k)", .rubber, radius: 0.25, at: centre + D3(x, 0, z), speed: 0.2, mass: 5)
            }
            try game.upsert(Entity(id: "board\(n)", position: centre + D3(0, 0.6, 0), scale: V3(5, 0.2, 5), velocity: D3(0, 0, 0.4),
                                   body: Body(mass: Float(mass), restitution: 0)))
        }
    }
}
