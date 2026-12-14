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
    /// Fraction of velocity lost per second to the air.
    public var damping: Double?
    public var friction: Double?
    /// Multiple of the world's gravity.
    public var gravity: Double?
    /// Multiple of the aerodynamic force of the local wind.
    public var windResponse: Double?
    /// Solver steps per 60 Hz tick.
    public var substeps: Int?
    /// False leaves the world out: no colliders, terrain or bodies.
    public var collisions: Bool?
    /// Particles against the body's own triangles, or a rope's own segments.
    public var selfCollision: Bool?
    public var pins: [DeformablePin]?
    public var rope: DeformableRope?

    public init(kind: Kind, density: Double? = nil, thickness: Double? = nil, stretchCompliance: Double? = nil,
                bendCompliance: Double? = nil, volumeCompliance: Double? = nil, pressure: Double? = nil,
                stiffness: Double? = nil, damping: Double? = nil, friction: Double? = nil,
                gravity: Double? = nil, windResponse: Double? = nil, substeps: Int? = nil,
                collisions: Bool? = nil, selfCollision: Bool? = nil, pins: [DeformablePin]? = nil,
                rope: DeformableRope? = nil) {
        self.kind = kind
        self.density = density
        self.thickness = thickness
        self.stretchCompliance = stretchCompliance
        self.bendCompliance = bendCompliance
        self.volumeCompliance = volumeCompliance
        self.pressure = pressure
        self.stiffness = stiffness
        self.damping = damping
        self.friction = friction
        self.gravity = gravity
        self.windResponse = windResponse
        self.substeps = substeps
        self.collisions = collisions
        self.selfCollision = selfCollision
        self.pins = pins
        self.rope = rope
    }

    public static let substepRange = 1...64, maximumParticles = 20_000, maximumPins = 64

    var resolvedDensity: Double { density ?? (kind == .cloth ? 0.3 : (kind == .rope ? 0.1 : 400)) }
    var resolvedThickness: Double { thickness ?? (kind == .rope ? 0.02 : 0.01) }
    var resolvedStretch: Double { stretchCompliance ?? (kind == .soft ? 1e-4 : 0) }
    var resolvedBend: Double { bendCompliance ?? (kind == .cloth ? 0.5 : (kind == .rope ? 0.02 : 1e-3)) }
    var resolvedStiffness: Double { stiffness ?? 0.25 }
    var resolvedDamping: Double { damping ?? (kind == .cloth ? 0.6 : 0.3) }
    var resolvedFriction: Double { friction ?? 0.5 }
    var resolvedSubsteps: Int { substeps ?? 8 }

    public var isValid: Bool {
        func within(_ value: Double?, _ range: ClosedRange<Double>) -> Bool { value.map(range.contains) ?? true }
        guard within(density, 1e-4...1e5), within(thickness, 1e-4...10), within(stretchCompliance, 0...1e3),
              within(bendCompliance, 0...1e6), within(volumeCompliance, 0...1e3), within(pressure, 0...10),
              within(stiffness, 0...1), within(damping, 0...100), within(friction, 0...4), within(gravity, -10...10),
              within(windResponse, 0...10), substeps.map(Self.substepRange.contains) ?? true,
              (pins?.count ?? 0) <= Self.maximumPins, pins?.allSatisfy(\.isValid) != false else { return false }
        // Options of another kind are refused, so a typo cannot silently do nothing.
        if kind != .soft && (volumeCompliance != nil || pressure != nil || stiffness != nil) { return false }
        return kind == .rope ? rope?.isValid == true : rope == nil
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

/// Particle positions and velocities in world space, as saved. The rest
/// shape is not saved: it is rebuilt from the mesh, which gives the same
/// particles in the same order every time.
public struct DeformableState: Codable, Equatable, Sendable {
    public var points: [D3]
    public var velocities: [D3]
    /// Ticks in a row that nothing moved faster than the rest speed.
    public var calm: Int?
    /// Set while asleep: a digest of everything around that could wake it.
    public var asleep: UInt64?

    func valid(count: Int) -> Bool {
        points.count == count && velocities.count == count && (calm ?? 0) >= 0 && (calm ?? 0) <= 1 << 20
            && points.allSatisfy(\.inWorld) && velocities.allSatisfy({ $0.inWorld && $0.absolute.max() <= 1e6 })
    }
}
