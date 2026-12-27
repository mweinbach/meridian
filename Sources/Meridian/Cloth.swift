import Foundation

/// A flexible plane with a fixed edge or seam. The plane's top is UV row
/// zero, at local −Z. Pitch it by +π/2 for a hanging strip facing +Z.
public struct ClothSettings: Codable, Equatable, Sendable {
    public enum Pins: String, Codable, CaseIterable, Sendable { case top, left, corners, border }
    public var pins: Pins
    public var bend, damping, gravity, windResponse: Float
    public var collisions: Bool
    /// Animated collision volumes in the sheet's own bind space. These
    /// follow its parent joint and do not become gameplay colliders.
    public var capsules: [CollisionCapsule]?
    /// Opt in to mass, directional compliance, aerodynamic drag and water
    /// retention. A fabric uses bendCompliance in place of the legacy bend.
    public var fabric: FabricSettings?
    /// Render the sheet as two faces joined by a rounded edge. The solver
    /// still advances one grid at the center of the material.
    public var closedHem: Bool?

    public init(pins: Pins = .top, bend: Float = 0.18, damping: Float = 0.036,
                gravity: Float = 1, windResponse: Float = 1, collisions: Bool = true,
                capsules: [CollisionCapsule]? = nil, fabric: FabricSettings? = nil, closedHem: Bool? = nil) {
        self.pins = pins
        self.bend = bend
        self.damping = damping
        self.gravity = gravity
        self.windResponse = windResponse
        self.collisions = collisions
        self.capsules = capsules
        self.fabric = fabric
        self.closedHem = closedHem
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        pins = try c.decodeIfPresent(Pins.self, forKey: .pins) ?? pins
        bend = try c.decodeIfPresent(Float.self, forKey: .bend) ?? bend
        damping = try c.decodeIfPresent(Float.self, forKey: .damping) ?? damping
        gravity = try c.decodeIfPresent(Float.self, forKey: .gravity) ?? gravity
        windResponse = try c.decodeIfPresent(Float.self, forKey: .windResponse) ?? windResponse
        collisions = try c.decodeIfPresent(Bool.self, forKey: .collisions) ?? collisions
        capsules = try c.decodeIfPresent([CollisionCapsule].self, forKey: .capsules)
        fabric = try c.decodeIfPresent(FabricSettings.self, forKey: .fabric)
        closedHem = try c.decodeIfPresent(Bool.self, forKey: .closedHem)
    }

    func valid(for recipe: ShapeRecipe?) -> Bool {
        guard let recipe, recipe.kind == "plane", recipe.segments <= 32, recipe.edits == nil, recipe.smoothing == nil
        else { return false }
        return (0...1).contains(bend) && (0...1).contains(damping) &&
            (0...4).contains(gravity) && (0...4).contains(windResponse) &&
            (capsules?.count ?? 0) <= 16 && capsules?.allSatisfy(\.isValid) != false && fabric?.isValid != false
    }
}

/// Compile either the legacy links or the physical fabric grid once per
/// rest shape, pin pattern and scale. All lengths are world metres.
struct ClothGrid {
    struct Link {
        let a, b: Int
        let length, weightA, weightB: Float
    }

    let rest: Mesh
    let scale: V3
    let fixed: [Bool]
    let links: [Link]
    let fabric: FabricGrid?
    var hem: ClothHem?
    let side: Int
    let padding: Float

    init(_ mesh: Mesh, recipe: ShapeRecipe, scale: V3, settings: ClothSettings) {
        self.rest = mesh
        self.scale = scale
        let n = recipe.segments, width = n + 1
        side = width
        padding = min(0.018, 0.12 * min(2 * recipe.radius * scale.x, recipe.height * scale.z) / Float(n))
        let fixed = mesh.vertices.indices.map { i in
            let row = i / width, column = i % width
            switch settings.pins {
            case .top: return row == 0
            case .left: return column == 0
            case .corners: return row == 0 && (column == 0 || column == n)
            case .border: return row == 0 || row == n || column == 0 || column == n
            }
        }
        self.fixed = fixed
        if let material = settings.fabric {
            fabric = FabricGrid(material: material, recipe: recipe, scale: scale, fixed: fixed, seam: settings.pins)
            self.links = []
            return
        }
        fabric = nil
        var links = [Link]()
        links.reserveCapacity(6 * mesh.vertices.count)
        func connect(_ i: Int, _ j: Int, _ stiffness: Float) {
            guard stiffness > 0 && !(fixed[i] && fixed[j]) else { return }
            let size = length((mesh.vertices[i].position - mesh.vertices[j].position) * scale)
            let share = fixed[i] || fixed[j] ? stiffness : stiffness * 0.5
            links.append(Link(a: i, b: j, length: size, weightA: fixed[i] ? 0 : share, weightB: fixed[j] ? 0 : share))
        }
        for row in 0...n {
            for column in 0...n {
                let i = row * width + column
                if column > 0 { connect(i, i - 1, 1) }
                if row > 0 { connect(i, i - width, 1) }
                if column > 0 && row > 0 {
                    connect(i, i - width - 1, 0.68)
                    connect(i - 1, i - width, 0.68)
                }
                if column > 1 { connect(i, i - 2, settings.bend) }
                if row > 1 { connect(i, i - 2 * width, settings.bend) }
            }
        }
        self.links = links
    }
}

struct ClothMotion: Codable, Sendable {
    struct Particle: Codable, Sendable {
        var point, prior: V3
    }

    // World-oriented metres relative to the moving anchor. Only the origin
    // is a global coordinate. A spinning carrier moves its pins, not the air.
    private(set) var particles: [Particle] = []
    private(set) var saturation: Float?
    private(set) var soak: FabricSoak?
    private var origin: D3?
    private var angles = V3.zero
    private(set) var scale = V3(repeating: 1)

    /// The prior Verlet sample covers only the final fabric substep. Capture
    /// the whole tick for guide sweeps, rebasing in double precision first.
    func wearableStart(at entity: Entity, radius: Float) -> [V3]? {
        guard let origin, scale == entity.scale, !particles.isEmpty else { return nil }
        let shift = V3(origin - entity.position)
        guard length(shift) <= max(1, 2 * radius) else { return nil }
        return particles.map { $0.point + shift }
    }

    /// A director cut changes the anchor in zero physical time. Carry both
    /// Verlet samples with it, preserving folds, velocity and absorbed water.
    mutating func placeAfterCut(_ entity: Entity) {
        guard origin != nil, scale == entity.scale else { return }
        let next = V3(entity.pitch ?? 0, entity.yaw, entity.roll ?? 0)
        if next != angles {
            let old = Basis(pitch: angles.x, yaw: angles.y, roll: angles.z)
            let new = Basis(entity)
            let transfer = Basis(x: new.rotate(old.inverse(D3(1, 0, 0))),
                                 y: new.rotate(old.inverse(D3(0, 1, 0))),
                                 z: new.rotate(old.inverse(D3(0, 0, 1))))
            for i in particles.indices {
                particles[i].point = V3(transfer.rotate(D3(particles[i].point)))
                particles[i].prior = V3(transfer.rotate(D3(particles[i].prior)))
            }
            angles = next
        }
        origin = entity.position
    }

    func valid(for recipe: ShapeRecipe) -> Bool {
        guard origin?.inWorld == true, (0...1).contains(saturation ?? 0),
              soak?.valid(saturation: saturation ?? 0) != false,
              (0.000001...1e9).contains(scale.min()), scale.max() <= 1e9,
              angles.x.isFinite, angles.y.isFinite, angles.z.isFinite,
              particles.count == (recipe.segments + 1) * (recipe.segments + 1) else { return false }
        let bound = 10 + 4 * (2 * recipe.radius * scale.x + recipe.height * scale.z)
        return particles.allSatisfy { length($0.point) <= bound && length($0.prior) <= bound }
    }

    mutating func step(_ entity: Entity, settings: ClothSettings, grid: ClothGrid, frame: ClothFrame, ground: TerrainStream?) {
        let weather = frame.weather
        let shift = V3((origin ?? entity.position) - entity.position)
        let rotation = Basis(entity)
        let radius = grid.rest.radius * entity.scale.max()
        let reset = particles.isEmpty || scale != entity.scale || length(shift) > max(1, 2 * radius)
        let previousAngles = angles
        origin = entity.position
        angles = V3(entity.pitch ?? 0, entity.yaw, entity.roll ?? 0)
        scale = entity.scale
        let rest = grid.rest.vertices
        func anchor(_ i: Int) -> V3 { V3(rotation.rotate(D3(rest[i].position * entity.scale))) }
        if reset {
            particles = rest.indices.map { i in
                let p = anchor(i)
                return Particle(point: p, prior: p)
            }
        }

        if let fabric = grid.fabric {
            let rebase = reset ? V3.zero : shift
            let samples = frame.water.map { sea in
                particles.indices.map { i in
                    let offset = grid.fixed[i] ? anchor(i) : particles[i].point + rebase
                    return sea.sample(offset, thickness: fabric.material.thickness)
                }
            }
            let immersed = samples.map { fabric.submergedFraction($0) } ?? 0
            let water = fabric.material.saturation(after: saturation, weather: weather, immersed: immersed,
                                                   porosity: frame.water?.porosity, soak: &soak)
            saturation = water
            fabric.step(&particles, entity: entity, settings: settings, frame: frame, ground: ground,
                        saturation: water, samples: immersed > 0 ? samples : nil,
                        previousAngles: reset ? angles : previousAngles, shift: rebase, radius: radius, anchor: anchor)
            return
        }

        let time = Float(frame.tick % 216000) / 60
        let wetness = weather?.wetness ?? 0
        let wind = (weather?.wind ?? .zero) * settings.windResponse
        let attenuation = (1 - settings.damping) * (1 - 0.035 * wetness)
        let limit = max(0.005, min(0.35, radius * 0.24))
        let obstacles = frame.obstacles
        let capsules = (settings.capsules ?? []).map { $0.inClothFrame(rotation, scale: entity.scale) }
        let side = grid.side

        particles.withUnsafeMutableBufferPointer { points in
            for i in points.indices {
                if grid.fixed[i] {
                    let p = anchor(i)
                    points[i] = Particle(point: p, prior: p)
                    continue
                }
                let p = points[i].point
                let velocity = p - points[i].prior
                let phase = 3.1 * time + 2.3 * p.x + 1.7 * p.z
                let relative = wind * (1 + 0.23 * sinf(phase) + 0.13 * cosf(2.7 * phase)) - velocity * 60
                let column = i % side
                let du = points[column + 1 < side ? i + 1 : i].point - points[column == 0 ? i : i - 1].point
                let dv = points[i + side < points.count ? i + side : i].point - points[i < side ? i : i - side].point
                let normal = normalized(cross(dv, du))
                let along = min(40, max(-40, dot(relative, normal)))
                let pressure = normal * (along * abs(along) * 0.84) + relative * 0.42
                let weight = frame.airDensity / Float(WorldPhysics().airDensity)
                let acceleration = frame.gravity + pressure * weight / (1 + wetness * 0.72)
                let delta = velocity * attenuation + acceleration / 3600
                let start = p + (reset ? .zero : shift)
                points[i] = Particle(point: start + delta * min(1, limit / max(length(delta), 1e-10)), prior: start)
            }
            for pass in 0..<6 {
                // Alternate solve direction to avoid a bias toward one corner.
                for index in grid.links.indices {
                    let link = grid.links[pass.isMultiple(of: 2) ? index : grid.links.count - 1 - index]
                    let d = points[link.b].point - points[link.a].point
                    let size = length(d)
                    if size <= 1e-12 { continue }
                    let c = d * (1 - link.length / size)
                    points[link.a].point += c * link.weightA
                    points[link.b].point -= c * link.weightB
                }
                if !obstacles.isEmpty || !capsules.isEmpty {
                    for i in points.indices where !grid.fixed[i] {
                        for obstacle in obstacles {
                            points[i].point = obstacle.project(points[i].point, padding: grid.padding)
                        }
                        for cap in capsules {
                            points[i].point = cap.project(points[i].point, padding: grid.padding)
                        }
                    }
                }
            }
            if let ground {
                for i in points.indices where !grid.fixed[i] {
                    let p = entity.position + D3(points[i].point)
                    let floor = Float(ground.height(x: p.x, z: p.z) - entity.position.y) + grid.padding
                    points[i].point.y = max(points[i].point.y, floor)
                }
            }
        }
    }

    func mesh(_ rest: Mesh, side: Int, hem: ClothHem? = nil) -> Mesh {
        let rotation = Basis(pitch: angles.x, yaw: angles.y, roll: angles.z)
        var vertices = rest.vertices
        for i in vertices.indices {
            vertices[i].position = V3(rotation.inverse(D3(particles[i].point))) / scale
        }
        for i in vertices.indices {
            let column = i % side
            let du = vertices[column + 1 < side ? i + 1 : i].position - vertices[column == 0 ? i : i - 1].position
            let dv = vertices[i + side < vertices.count ? i + side : i].position - vertices[i < side ? i : i - side].position
            let normal = normalized(cross(dv, du))
            vertices[i].normal = normal == .zero ? rest.vertices[i].normal : normal
        }
        return hem?.deform(vertices) ?? Mesh(deforming: rest, vertices: vertices)
    }
}
