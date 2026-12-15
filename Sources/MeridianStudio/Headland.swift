#if os(macOS)
import Meridian
import Foundation

extension Editor {
    enum Template: String, CaseIterable {
        case headland = "North Point", terrain = "Landscape", blank = "Empty Stage"
    }

    func newScene(_ template: Template) throws {
        let next = Game(terrain: template != .blank)
        if template == .headland { try buildHeadland(in: next) }
        if template == .blank { next.camera = Camera(position: D3(0, 2.5, 6), pitch: -0.28) }
        let folder = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        install(next, url: nil, root: folder, name: template.rawValue,
                selection: template == .headland ? .entity("Lighthouse") : .world)
        if template == .headland {
            collapsed.remove("Lighthouse")
            tool = .select
        }
    }
}

/// An editable, asset-free scene. Profiles are in metres; the light tower is assembled
/// from the same parametric meshes, local transforms and PBR surfaces as user objects.
private func buildHeadland(in game: Game) throws {
    let ground = game.groundHeight(x: -56, z: -82) ?? 0
    let origin = D3(-56, ground + 8, -82)
    let viewHeight = max(ground + 12.5, (game.groundHeight(x: -60, z: -48) ?? 0) + 6)
    game.camera = Camera(position: D3(-60, viewHeight, -48), yaw: -0.105,
                         pitch: Float(atan2(ground + 8.5 - viewHeight, 34)), fovY: 0.94)
    let chalk = V3(0.87, 0.79, 0.65), red = V3(0.68, 0.048, 0.018)
    let iron = V3(0.042, 0.065, 0.082), brass = V3(0.66, 0.35, 0.072)
    let stone = V3(0.28, 0.27, 0.255)
    func profile(_ name: String, _ points: [V2]) throws {
        try game.modelShape(ShapeRecipe(kind: "lathe", segments: 64, profile: points), as: name)
    }
    // Solid boxes use transform scale as their full dimensions. Normalize the two
    // colliding mesh profiles to match, keeping the detail measurements in metres.
    let towerSize = V3(5.3, 15, 5.3), baseSize = V3(6.7, 1.5, 6.7)
    let shaft = [V2(3.05, -7.8), V2(3.05, -7.2), V2(2.9, -7), V2(2.16, 5.6), V2(2.24, 5.9)]
    let plinth = [V2(4.1, -6), V2(4.1, -0.6), V2(3.55, -0.34), V2(3.55, 0.48), V2(3.16, 0.76)]
    try profile("Tapered masonry", shaft.map { $0 / V2(towerSize.x, towerSize.y) })
    try profile("Granite plinth", plinth.map { $0 / V2(baseSize.x, baseSize.y) })
    try profile("Signal band", [V2(2.69, -1.45), V2(2.52, 1.45)])
    try profile("Corbel", [V2(2.25, -0.42), V2(2.25, -0.25), V2(2.36, -0.25), V2(2.8, 0.12), V2(2.93, 0.12), V2(2.93, 0.32)])
    try profile("Copper cap", [V2(2.01, -0.1), V2(2.01, 0.06), V2(1.43, 0.24), V2(0.61, 0.9), V2(0.24, 1.06), V2(0.2, 1.36)])
    try game.modelShape(ShapeRecipe(kind: "cylinder", radius: 1, segments: 64), as: "Cylinder")
    try game.modelShape(ShapeRecipe(kind: "torus", radius: 2.76, thickness: 0.049, segments: 64), as: "Gallery rail")

    func piece(_ id: String, _ mesh: String, _ p: D3, _ tint: V3, scale: V3 = V3(repeating: 1),
               parent: String? = "Lighthouse", metal: Float = 0, emission: V3 = .zero, solid: Bool = false,
               lights: Bool? = nil) throws {
        let units = parent == "Lighthouse" ? towerSize : V3(repeating: 1)
        var entity = Entity(id: id, mesh: mesh, position: p / D3(units), scale: scale / units, color: tint, emission: emission,
                            metallic: metal, roughness: metal > 0 ? 0.31 : 0.76, parent: parent, solid: solid)
        entity.emissionLight = lights
        try game.upsert(entity)
    }
    try piece("Lighthouse", "Tapered masonry", origin, chalk, scale: towerSize, parent: nil, solid: true)
    try piece("Foundation", "Granite plinth", D3(0, -8, 0), stone, scale: baseSize, solid: true)
    try piece("Signal stripe", "Signal band", D3(0, -1.9, 0), red)
    try piece("Gallery", "Corbel", D3(0, 6, 0), iron, metal: 0.68)
    try piece("Upper balustrade", "Gallery rail", D3(0, 1.38, 0), iron, parent: "Gallery", metal: 0.7)
    try piece("Lower balustrade", "Gallery rail", D3(0, 0.83, 0), iron, parent: "Gallery", metal: 0.7)
    try piece("Lantern room", "Cylinder", D3(0, 7, 0), red, scale: V3(1.71, 1.45, 1.71))
    try piece("Sill", "Cylinder", D3(0, 0.72, 0), iron, scale: V3(1.06, 0.09, 1.06), parent: "Lantern room", metal: 0.82)
    try piece("Fresnel lens", "Cylinder", D3(0, 1.38, 0), brass, scale: V3(0.87, 1.22, 0.87),
              parent: "Lantern room", metal: 0.5, emission: V3(5, 2.15, 0.48), lights: false)
    try piece("Roof", "Copper cap", D3(0, 9.95, 0), red, metal: 0.43)
    try piece("Finial", "sphere", D3(0, 1.48, 0), brass, scale: V3(repeating: 0.27), parent: "Roof", metal: 0.84)
    try piece("Lightning rod", "Cylinder", D3(0, 2.18, 0), iron, scale: V3(0.037, 1.5, 0.037), parent: "Roof", metal: 0.82)
    for i in 0..<16 {
        let angle = Double(i) * .pi / 8
        let radial = D3(sin(angle), 0, cos(angle))
        try piece("Upright \(i + 1)", "Cylinder", radial * 2.76 + D3(0, 0.85, 0), iron,
                  scale: V3(0.044, 1.12, 0.044), parent: "Gallery", metal: 0.66)
        if i.isMultiple(of: 2) {
            try piece("Mullion \(i / 2 + 1)", "Cylinder", radial * 0.9 + D3(0, 1.38, 0), iron,
                      scale: V3(0.047, 1.3, 0.047), parent: "Lantern room", metal: 0.74)
        }
    }
    try piece("Entrance", "cube", D3(0, -5.81, 2.94), iron, scale: V3(1.52, 2.87, 0.26), metal: 0.38)
    try piece("Door", "cube", D3(0, 0, 0.59), red, scale: V3(0.8, 0.91, 0.31), parent: "Entrance")
    try piece("Latch", "sphere", D3(0.26, -0.02, 0.9), brass, scale: V3(0.07, 0.037, 0.31), parent: "Entrance", metal: 0.8)
    try piece("Window", "cube", D3(0, 2.59, 2.32), iron, scale: V3(0.75, 1.56, 0.27), metal: 0.47)
    try piece("Pane", "cube", D3(0, 0, 0.51), brass, scale: V3(0.72, 0.84, 0.17), parent: "Window", emission: V3(1, 0.44, 0.12))
    // The lens and the porch lantern each have a light here that stands for
    // their glow, so their own glow lights nothing a second time.
    game.environment.lights = [
        PointLight(position: origin + D3(-1.1, 8.8, 1.46), color: V3(1, 0.49, 0.14), intensity: 34, radius: 9),
        PointLight(position: origin + D3(0, -3.8, 3.75), color: V3(1, 0.64, 0.26), intensity: 7, radius: 5)
    ]

    // A short, editable route from the starting overlook to the lighthouse door.
    let shore = max(0, game.groundHeight(x: -57.5, z: -69) ?? 0)
    try piece("Lamp post", "Cylinder", D3(-57.5, shore - 0.5, -69), iron, scale: V3(0.28, 3, 0.28), parent: nil, metal: 0.65)
    try piece("Signal lamp", "Cylinder", D3(-57.5, shore + 1.34, -69), brass, scale: V3(0.21, 0.55, 0.21),
              parent: nil, emission: V3(5, 2.15, 0.48))
    for (id, y) in [("Lamp base", -0.55), ("Lamp cap", 0.55)] {
        try piece(id, "Cylinder", D3(0, y, 0), iron, scale: V3(1.25, 0.14, 1.25), parent: "Signal lamp", metal: 0.8)
    }
    var lantern = Entity(id: "Porch lantern", mesh: "Cylinder", position: origin + D3(0, -3.8, 3.75),
                         scale: V3(0.21, 0.55, 0.21), color: brass, emission: V3(5, 2.15, 0.48), hidden: true)
    lantern.emissionLight = false
    try game.upsert(lantern)
    try game.setMission(title: "The Night Watch", steps: [
        MissionStep(target: "Signal lamp", title: "Collect the signal lamp", radius: 2.5, hide: true),
        MissionStep(target: "Foundation", title: "Reach the lighthouse", radius: 10, automatic: true, checkpoint: true),
        MissionStep(target: "Entrance", title: "Hang the lamp by the door", radius: 5, reveal: "Porch lantern"),
    ])
}
#endif
