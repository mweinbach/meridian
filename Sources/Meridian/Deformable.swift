import Foundation

/// Makes an entity a cloth, a rope or a soft solid: particles that stretch,
/// bend and collide with the rigid world. A cloth or a soft body takes its
/// particles from the entity's mesh; a rope from its own path. Everything is
/// in metres, kilograms and seconds. See Docs/Deformables.md.
public struct Deformable: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case cloth, rope, soft }
    public var kind: Kind
    /// Cloth: kilograms per square metre. Rope: per metre. Soft: per cubic metre.
    public var density: Double?
    /// How far a particle keeps from a collider. For a rope, its radius.
    public var thickness: Double?
    /// Metres of stretch per newton along an edge. Zero is inextensible.
    public var stretchCompliance: Double?
    /// Metres of give per newton across a fold. Larger drapes more freely.
    public var bendCompliance: Double?
    /// Soft bodies: how readily the enclosed volume changes, m³ per pascal.
    public var volumeCompliance: Double?
    /// Soft bodies: enclosed volume to hold, as a multiple of the rest volume.
    public var pressure: Double?
    /// Soft bodies: how strongly the whole shape is pulled back each tick, 0...1.
    public var stiffness: Double?
    /// Soft bodies: XPBD shape-matching compliance in metres per newton, 0...1e6.
    /// When set, replaces `stiffness` with mass- and substep-independent shape matching.
    public var shapeCompliance: Double?
    /// Soft bodies: fraction of internal wobble lost per second, 0...100. Default 4.
    public var wobbleDamping: Double?
    /// Soft bodies: rolling resistance as a multiple of weight where touching, 0...2. Default 0.05.
    public var rollResistance: Double?
    /// Soft bodies: sliding grip as a multiple of weight where touching, 0...2. Default 0.1.
    public var slideGrip: Double?
    /// Fraction of velocity lost per second to the air.
    public var damping: Double?
    public var friction: Double?
    /// Multiple of the world's gravity.
    public var gravity: Double?
    /// Multiple of the aerodynamic force of the local wind.
    public var windResponse: Double?
    /// Solver steps per 60 Hz tick.
    public var substeps: Int?
    /// Maximum welded particles, including cloth splits. Dense meshes opt in explicitly.
    public var particleBudget: Int?
    /// False leaves the world out: no colliders, terrain or bodies.
    public var collisions: Bool?
    /// Particles against the body's own triangles, or a rope's own segments.
    public var selfCollision: Bool?
    /// Particles and triangles against other deformables that also enable this.
    public var collideOthers: Bool?
    /// Cloth and soft bodies: strain threshold |L - L0| / L0 above which permanent
    /// deformation begins, 0...2. Nil keeps the body purely elastic.
    public var plasticYield: Double?
    /// Cloth and soft bodies: fraction of excess strain absorbed into the rest shape
    /// each 60 Hz tick, 0...1. Default 0.25 when `plasticYield` is set.
    public var plasticRate: Double?
    /// Cloth and soft bodies: maximum cumulative plastic strain from the original
    /// rest shape, 0...5. Default 0.5 when `plasticYield` is set.
    public var plasticLimit: Double?
    /// Cloth and ropes: tensile strain (L - L0) / L0 above which a link tears,
    /// 0.01...10. Nil keeps the body untearable.
    public var tearStrain: Double?
    public var pins: [DeformablePin]?
    public var rope: DeformableRope?

    public init(kind: Kind, density: Double? = nil, thickness: Double? = nil, stretchCompliance: Double? = nil,
                bendCompliance: Double? = nil, volumeCompliance: Double? = nil, pressure: Double? = nil,
                stiffness: Double? = nil, damping: Double? = nil, friction: Double? = nil,
                gravity: Double? = nil, windResponse: Double? = nil, substeps: Int? = nil,
                collisions: Bool? = nil, selfCollision: Bool? = nil, pins: [DeformablePin]? = nil,
                rope: DeformableRope? = nil, shapeCompliance: Double? = nil, wobbleDamping: Double? = nil,
                rollResistance: Double? = nil, slideGrip: Double? = nil, collideOthers: Bool? = nil,
                plasticYield: Double? = nil, plasticRate: Double? = nil, plasticLimit: Double? = nil,
                tearStrain: Double? = nil, particleBudget: Int? = nil) {
        self.kind = kind
        self.density = density
        self.thickness = thickness
        self.stretchCompliance = stretchCompliance
        self.bendCompliance = bendCompliance
        self.volumeCompliance = volumeCompliance
        self.pressure = pressure
        self.stiffness = stiffness
        self.shapeCompliance = shapeCompliance
        self.wobbleDamping = wobbleDamping
        self.rollResistance = rollResistance
        self.slideGrip = slideGrip
        self.damping = damping
        self.friction = friction
        self.gravity = gravity
        self.windResponse = windResponse
        self.substeps = substeps
        self.particleBudget = particleBudget
        self.collisions = collisions
        self.selfCollision = selfCollision
        self.collideOthers = collideOthers
        self.plasticYield = plasticYield
        self.plasticRate = plasticRate
        self.plasticLimit = plasticLimit
        self.tearStrain = tearStrain
        self.pins = pins
        self.rope = rope
    }

    public static let substepRange = 1...64, defaultParticleBudget = 20_000, maximumParticles = 100_000, maximumPins = 64

    var resolvedDensity: Double { density ?? (kind == .cloth ? 0.3 : (kind == .rope ? 0.1 : 400)) }
    var resolvedThickness: Double { thickness ?? (kind == .rope ? 0.02 : 0.01) }
    var resolvedStretch: Double { stretchCompliance ?? (kind == .soft ? 1e-4 : 0) }
    var resolvedBend: Double { bendCompliance ?? (kind == .cloth ? 0.5 : (kind == .rope ? 0.02 : 1e-3)) }
    var resolvedStiffness: Double { stiffness ?? 0.25 }
    var resolvedDamping: Double { damping ?? (kind == .cloth ? 0.6 : 0.3) }
    var resolvedFriction: Double { friction ?? 0.5 }
    var resolvedParticleBudget: Int { particleBudget ?? Self.defaultParticleBudget }
    var resolvedSubsteps: Int { substeps ?? 8 }
    var resolvedPlasticRate: Double { plasticRate ?? 0.25 }
    var resolvedPlasticLimit: Double { plasticLimit ?? 0.5 }

    public var isValid: Bool {
        func within(_ value: Double?, _ range: ClosedRange<Double>) -> Bool { value.map(range.contains) ?? true }
        guard within(density, 1e-4...1e5), within(thickness, 1e-4...10), within(stretchCompliance, 0...1e3),
              within(bendCompliance, 0...1e6), within(volumeCompliance, 0...1e3), within(pressure, 0...10),
              within(stiffness, 0...1), within(shapeCompliance, 0...1e6), within(wobbleDamping, 0...100),
              within(rollResistance, 0...2), within(slideGrip, 0...2), within(damping, 0...100),
              within(friction, 0...4), within(gravity, -10...10), within(windResponse, 0...10),
              within(plasticYield, 0...2), within(plasticRate, 0...1), within(plasticLimit, 0...5),
              within(tearStrain, 0.01...10),
              (1...Self.maximumParticles).contains(resolvedParticleBudget),
              substeps.map(Self.substepRange.contains) ?? true,
              (pins?.count ?? 0) <= Self.maximumPins, pins?.allSatisfy(\.isValid) != false else { return false }
        // Options of another kind are refused, so a typo cannot silently do nothing.
        if kind != .soft && (volumeCompliance != nil || pressure != nil || stiffness != nil
                             || shapeCompliance != nil || wobbleDamping != nil || rollResistance != nil
                             || slideGrip != nil) { return false }
        if kind == .rope && (plasticYield != nil || plasticRate != nil || plasticLimit != nil) { return false }
        if kind == .soft && tearStrain != nil { return false }
        return kind == .rope ? rope?.isValid == true && particleBudget == nil : rope == nil
    }

    /// Changes that keep the particles: the material, not the topology.
    func sameStructure(as other: Deformable) -> Bool {
        kind == other.kind && rope == other.rope
    }
}

/// A rope's rest path in the entity's own axes. The particles lie evenly
/// along it; a `length` beyond the path's own hangs the rope in a sag.
public struct DeformableRope: Codable, Equatable, Sendable {
    public var points: [D3]
    public var segments: Int
    public var length: Double?
    /// Sides of the tube it is drawn as.
    public var sides: Int?

    public init(points: [D3], segments: Int, length: Double? = nil, sides: Int? = nil) {
        self.points = points
        self.segments = segments
        self.length = length
        self.sides = sides
    }

    var pathLength: Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + ($1.1 - $1.0).norm }
    }

    public var isValid: Bool {
        guard (2...64).contains(points.count), (1...2048).contains(segments), points.allSatisfy(\.inWorld),
              sides.map((3...32).contains) ?? true else { return false }
        let path = pathLength
        guard path.isFinite, path > 1e-6, path <= 1e5 else { return false }
        return length.map { $0 >= path && $0 <= path * 8 } ?? true
    }
}

/// Holds particles in place. Without `to` they keep their rest places in
/// the entity's own frame, so they follow the entity when it is moved or
/// animated. With `to` they follow that entity, or one of its joints, at
/// `offsets` in its frame. `attach` ties them to a dynamic rigid body both
/// ways: the body holds the particles and the particles pull on the body.
public struct DeformablePin: Codable, Equatable, Sendable {
    /// Vertices of the entity's mesh, or particles of a rope counted from its start.
    public var vertices: [Int]
    public var to: String?
    public var joint: String?
    public var attach: Bool?
    /// One point per vertex in the target's own axes, as a child entity's
    /// position would be. Filled in when the pin is first bound.
    public var offsets: [D3]?

    public init(vertices: [Int], to: String? = nil, joint: String? = nil, attach: Bool? = nil, offsets: [D3]? = nil) {
        self.vertices = vertices
        self.to = to
        self.joint = joint
        self.attach = attach
        self.offsets = offsets
    }

    public var isValid: Bool {
        guard !vertices.isEmpty, vertices.count <= Deformable.maximumParticles, vertices.allSatisfy({ $0 >= 0 }),
              Set(vertices).count == vertices.count else { return false }
        if to == nil { return joint == nil && attach == nil && offsets == nil }
        guard joint == nil || attach != true else { return false }
        return offsets.map { $0.count == vertices.count && $0.allSatisfy(\.inWorld) } ?? true
    }
}

/// One deterministic vertex split produced when a cloth tears. Particle
/// `vertex` is duplicated to the next particle slot, and the sorted rig
/// triangle indices in `triangles` move from `vertex` to the duplicate.
public struct DeformableSplit: Codable, Equatable, Sendable {
    public var vertex: Int
    public var triangles: [Int]

    public init(vertex: Int, triangles: [Int]) {
        self.vertex = vertex
        self.triangles = triangles
    }
}

/// Particle positions and velocities in world space, as saved. The rest
/// shape is not saved: it is rebuilt from the mesh, which gives the same
/// particles in the same order every time. Optional plasticity and tearing
/// fields are omitted whenever the deformable stays elastic and intact.
public struct DeformableState: Codable, Equatable, Sendable {
    public var points: [D3]
    public var velocities: [D3]
    /// Ticks in a row that nothing moved faster than the rest speed.
    public var calm: Int?
    /// Set while asleep: a digest of everything around that could wake it.
    public var asleep: UInt64?
    /// Mutated rest lengths of stretch links when plasticity has yielded them.
    public var stretchRest: [Double]?
    /// Mutated rest lengths of bend links when plasticity has yielded them.
    public var bendRest: [Double]?
    /// Mutated rest particle positions (entity axes) for a yielded soft body.
    public var restShape: [D3]?
    /// Sorted indices of broken stretch links on a torn rope.
    public var tornLinks: [Int]?
    /// Ordered vertex splits applied to a torn cloth.
    public var splits: [DeformableSplit]?

    public init(points: [D3], velocities: [D3], calm: Int? = nil, asleep: UInt64? = nil,
                stretchRest: [Double]? = nil, bendRest: [Double]? = nil, restShape: [D3]? = nil,
                tornLinks: [Int]? = nil, splits: [DeformableSplit]? = nil) {
        self.points = points
        self.velocities = velocities
        self.calm = calm
        self.asleep = asleep
        self.stretchRest = stretchRest
        self.bendRest = bendRest
        self.restShape = restShape
        self.tornLinks = tornLinks
        self.splits = splits
    }

    func expectedCount(rigCount: Int) -> Int { rigCount + (splits?.count ?? 0) }

    func valid(rig: DeformableRig) -> Bool {
        if rig.kind != .rope && tornLinks != nil { return false }
        if rig.kind != .cloth && splits != nil { return false }
        if rig.kind != .soft && restShape != nil { return false }
        if let tornLinks {
            var prev = -1
            for index in tornLinks {
                guard index > prev, index < rig.stretch.count else { return false }
                prev = index
            }
        }
        let stretchCount: Int, bendCount: Int, particleCount: Int
        if let splits {
            guard !splits.isEmpty, rig.count + splits.count <= rig.particleBudget,
                  let topology = DeformableTopology.replay(rig, splits: splits) else { return false }
            stretchCount = topology.stretch.count
            bendCount = topology.bend.count
            particleCount = topology.particleCount
        } else {
            stretchCount = rig.stretch.count
            bendCount = rig.bend.count
            particleCount = rig.count
        }
        if let stretchRest {
            guard stretchRest.count == stretchCount,
                  stretchRest.allSatisfy({ $0.isFinite && $0 > 0 && $0 <= 1e6 }) else { return false }
        }
        if let bendRest {
            guard bendRest.count == bendCount,
                  bendRest.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1e6 }) else { return false }
        }
        if let restShape {
            guard restShape.count == rig.count, restShape.allSatisfy(\.inWorld) else { return false }
        }
        return points.count == particleCount && velocities.count == particleCount
            && (calm ?? 0) >= 0 && (calm ?? 0) <= 1 << 20
            && points.allSatisfy(\.inWorld)
            && velocities.allSatisfy({ $0.inWorld && $0.absolute.max() <= 1e6 })
    }
}
