import Foundation

/// A box with the entity's full dimensions and orientation, or an inscribed sphere
/// whose diameter is the shortest scale component. Dimensions are in metres.
/// A capsule or a cylinder lies along one local axis, and a hull, a mesh or a
/// decomposition is built from the entity's own mesh. See Docs/Colliders.md.
public struct Body: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case dynamic, kinematic, trigger }
    public enum Shape: String, Codable, Sendable, CaseIterable { case box, sphere, capsule, cylinder, hull, mesh, decomposed }
    public var kind: Kind
    public var mass, restitution, friction, gravity: Float
    /// Dynamic angular velocity in right-handed world radians/s, independent of `Entity.spin`.
    public var angularVelocity: V3?
    public var shape: Shape?
    /// Maximum displaced water mass divided by rigid body mass. A value
    /// of two floats at half volume under normal gravity.
    public var buoyancy: Float?
    /// Fraction of the collider's volume sealed against the ocean. When
    /// supplied, lift follows displaced mass instead of an authored ratio.
    public var displacement: Float?
    /// Quadratic drag coefficient in displacement mode.
    public var waterDrag: Float?
    /// Fraction of critical heave damping distributed over the moving
    /// ocean waterplane. This resistance radiates waves, not bubbles.
    public var waveDamping: Float?
    /// Fraction of collider volume occupied by the named solid. Use a
    /// small value for a thin sealed hull. Omit to author the mass directly.
    public var solidFraction: Float?
    /// Effective drop of the mass center for buoyant torque, as a fraction
    /// of the hull's half-height along local Y. Zero leaves the hull unballasted.
    public var ballast: Float?
    /// Principal radii of gyration (metres, local axes) for an assembly
    /// whose mass extends beyond its collider. I = m k² for each axis.
    public var radiusOfGyration: V3?
    /// Options of the shape: axis, hull vertex budget, part budget, two-sided mesh.
    public var collider: ColliderSettings?

    public init(kind: Kind = .dynamic, mass: Float = 1, restitution: Float = 0.15,
                friction: Float = 0.6, gravity: Float = 1, angularVelocity: V3? = nil, shape: Shape? = nil,
                buoyancy: Float? = nil, ballast: Float? = nil, displacement: Float? = nil,
                waterDrag: Float? = nil, solidFraction: Float? = nil, radiusOfGyration: V3? = nil,
                waveDamping: Float? = nil, collider: ColliderSettings? = nil) {
        self.kind = kind
        self.mass = mass
        self.restitution = restitution
        self.friction = friction
        self.gravity = gravity
        self.angularVelocity = angularVelocity
        self.shape = shape
        self.buoyancy = buoyancy
        self.ballast = ballast
        self.displacement = displacement
        self.waterDrag = waterDrag
        self.waveDamping = waveDamping
        self.solidFraction = solidFraction
        self.radiusOfGyration = radiusOfGyration
        self.collider = collider
    }

    public var displacesWater: Bool { (displacement ?? buoyancy ?? 0) > 0 }
    public var effectiveWaterDrag: Float { waterDrag ?? (shape == .sphere ? 0.47 : 1.05) }

    /// Kilograms displaced at full immersion. Legacy ratio-based hulls
    /// specify the same quantity in multiples of their own mass.
    public func displacedMass(scale: V3, in physics: WorldPhysics) -> Double {
        if let buoyancy { return Double(buoyancy) * Double(mass) }
        guard let displacement else { return 0 }
        return volume(scale: scale) * Double(displacement) * physics.waterDensity
    }

    public func volume(scale: V3) -> Double {
        let size = D3(scale)
        if shape == .capsule || shape == .cylinder {
            // A mesh-built shape has no volume without its mesh and keeps
            // that of its box here; `colliderReport` gives the real one.
            let axis = collider?.axis?.index ?? 1
            let r = min(size[(axis + 1) % 3], size[(axis + 2) % 3]) * 0.5
            if shape == .cylinder { return .pi * r * r * size[axis] }
            return .pi * r * r * (2 * max(0, size[axis] * 0.5 - r) + 4.0 / 3 * r)
        }
        return shape == .sphere ? Double.pi / 6 * pow(size.min(), 3) : size.x * size.y * size.z
    }

    /// Volume of material, excluding a concentric cavity. Factor the
    /// difference before multiplication to preserve thin wall precision.
    public func materialVolume(scale: V3, wallThickness: Float? = nil) -> Double {
        guard let wallThickness else { return volume(scale: scale) }
        let t = Double(wallThickness), size = D3(scale)
        guard t > 0 && 2 * t < size.min() else { return 0 }
        if shape == .sphere {
            let r = size.min() * 0.5, inner = r - t
            return 4 * .pi / 3 * t * (r*r + r*inner + inner*inner)
        }
        let inner = size - 2 * t
        return 2 * t * (size.y * size.z + inner.x * size.z + inner.x * inner.y)
    }

    public var isValid: Bool { fault == nil }

    /// The first setting the body cannot hold, in words, or nil. Text is
    /// built only on failure, so `isValid` costs the same comparisons.
    public var fault: String? {
        let dynamic = kind == .dynamic
        if let k = radiusOfGyration {
            guard dynamic else { return "radiusOfGyration needs a dynamic body; this one is \(kind.rawValue)" }
            guard k.min() >= 0.0001, k.max() <= 1e6 else { return "radiusOfGyration needs each radius in 0.0001...1e6 m" }
            let squared = D3(k)*D3(k)
            guard squared.max()*2 <= squared.sum() else {
                return "radiusOfGyration cannot be met by any mass: the largest radius squared must not exceed the sum of the other two squared"
            }
        }
        guard (0.001...1e6).contains(mass) else { return "mass is \(mass) kg; use 0.001...1e6 kg" }
        guard (0...1).contains(restitution) else { return "restitution is \(restitution); use 0...1" }
        guard (0...1).contains(friction) else { return "friction is \(friction); use 0...1" }
        guard (-10...10).contains(gravity) else { return "gravity is \(gravity) times world gravity; use -10...10" }
        guard D3(angularVelocity ?? .zero).inWorld else { return "angularVelocity must be finite rad/s" }
        guard dynamic || angularVelocity == nil || angularVelocity == .zero else {
            return "angularVelocity needs a dynamic body; turn a \(kind.rawValue) body with spin instead"
        }
        if let buoyancy {
            guard dynamic else { return "buoyancy needs a dynamic body; this one is \(kind.rawValue)" }
            guard (0...20).contains(buoyancy) else { return "buoyancy is \(buoyancy); use 0...20 times the body's mass" }
        }
        if let displacement {
            guard dynamic else { return "displacement needs a dynamic body; this one is \(kind.rawValue)" }
            guard buoyancy == nil else {
                return "displacement and buoyancy are two ways to float a body; set one and send the other as null"
            }
            guard (0...1).contains(displacement) else { return "displacement is \(displacement); use 0...1 of the collider's volume" }
        }
        if let waterDrag {
            guard displacement != nil else { return "waterDrag needs displacement; it does not apply to a buoyancy ratio" }
            guard (0...10).contains(waterDrag) else { return "waterDrag is \(waterDrag); use 0...10" }
        }
        if let waveDamping {
            guard (displacement ?? 0) > 0 else {
                return "waveDamping needs a displacement above 0; it spreads heave damping over the displaced waterplane"
            }
            guard (0...4).contains(waveDamping) else { return "waveDamping is \(waveDamping); use 0...4" }
        }
        if let solidFraction {
            guard dynamic else { return "solidFraction needs a dynamic body; this one is \(kind.rawValue)" }
            guard solidFraction > 0 && solidFraction <= 1 else { return "solidFraction is \(solidFraction); use above 0 and at most 1" }
        }
        if let ballast {
            guard dynamic else { return "ballast needs a dynamic body; this one is \(kind.rawValue)" }
            guard (0...1).contains(ballast) else { return "ballast is \(ballast); use 0...1 of the half-height" }
        }
        if let collider {
            guard !collider.isEmpty else { return "collider options are empty; omit them" }
            if let reason = collider.fault(for: shape) { return reason }
        }
        // A concave surface has no inside for a moving body to be pushed
        // out of, and no volume to sense with. Decompose it instead.
        guard shape != .mesh || kind == .kinematic else {
            return "a mesh collider suits only a kinematic body; use hull or decomposed for a \(kind.rawValue) body"
        }
        return nil
    }
}

/// Normal points from b towards a. Terrain is identified by the reserved empty ID.
public struct Contact: Sendable, Codable, Equatable {
    public let a, b: String
    /// The IDs above always identify the two struck shapes. These IDs
    /// identify a different body that receives a welded shape's impulse.
    public internal(set) var ownerA, ownerB: String?
    var participantA: String { ownerA ?? a }
    var participantB: String { ownerB ?? b }
    public internal(set) var normal: V3
    public let trigger: Bool
    /// Total resolved normal impulse (N·s) over the tick, always zero for a trigger.
    public internal(set) var impulse: Float
    /// Portion above the steady support threshold. A newly landed object
    /// may also have several resting rows during the same simulation tick.
    public internal(set) var impactImpulse: Float = 0
    /// World-space centre of pressure; overlapping triggers report their contact location.
    public internal(set) var point: D3
    /// Same patch in each struck collider's local axes, in meters. These
    /// remain attached to the material while the bodies move after impact.
    public internal(set) var localPointA, localPointB: V3?
    /// Fastest pre-solve closing speed and effective mass of its loaded
    /// patch, including the rotational inertia of both participants.
    public internal(set) var closingSpeed, effectiveMass: Float
    /// Dissipated normal and tangential work in joules. Numerical position
    /// correction and steady support do not excite a second impact.
    public internal(set) var impactEnergy, tangentSpeed, frictionWork: Float
    /// Actual work removed by the angular resistance row, separate from slip.
    public internal(set) var rollingSpeed: Float = 0
    public internal(set) var rollingWork: Float = 0
    /// Fractions of the normal impulse carried by a wet patch and by
    /// actual immersion. A damp surface can have no liquid column.
    public internal(set) var wetness: Float?
    public internal(set) var submergedFraction: Float?
    /// The pressure-weighted water column on the immersed part only.
    public internal(set) var water: FluidContact?
    /// World velocity of the moving surface at the strongest strike.
    public internal(set) var incidentVelocity: V3?

    init(a: String, b: String, normal: V3, trigger: Bool, impulse: Float, point: D3) {
        self.a = a
        self.b = b
        self.normal = normal
        self.trigger = trigger
        self.impulse = impulse
        self.point = point
        closingSpeed = 0
        effectiveMass = 0
        impactEnergy = 0
        tangentSpeed = 0
        frictionWork = 0
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(a: c.decode(String.self, forKey: .a), b: c.decode(String.self, forKey: .b),
                      normal: c.decode(V3.self, forKey: .normal), trigger: c.decode(Bool.self, forKey: .trigger),
                      impulse: c.decode(Float.self, forKey: .impulse), point: c.decode(D3.self, forKey: .point))
        closingSpeed = try c.decodeIfPresent(Float.self, forKey: .closingSpeed) ?? 0
        impactImpulse = try c.decodeIfPresent(Float.self, forKey: .impactImpulse) ?? 0
        effectiveMass = try c.decodeIfPresent(Float.self, forKey: .effectiveMass) ?? 0
        impactEnergy = try c.decodeIfPresent(Float.self, forKey: .impactEnergy) ?? 0
        tangentSpeed = try c.decodeIfPresent(Float.self, forKey: .tangentSpeed) ?? 0
        frictionWork = try c.decodeIfPresent(Float.self, forKey: .frictionWork) ?? 0
        ownerA = try c.decodeIfPresent(String.self, forKey: .ownerA)
        ownerB = try c.decodeIfPresent(String.self, forKey: .ownerB)
        localPointA = try c.decodeIfPresent(V3.self, forKey: .localPointA)
        localPointB = try c.decodeIfPresent(V3.self, forKey: .localPointB)
        rollingSpeed = try c.decodeIfPresent(Float.self, forKey: .rollingSpeed) ?? 0
        rollingWork = try c.decodeIfPresent(Float.self, forKey: .rollingWork) ?? 0
        wetness = try c.decodeIfPresent(Float.self, forKey: .wetness)
        submergedFraction = try c.decodeIfPresent(Float.self, forKey: .submergedFraction)
        water = try c.decodeIfPresent(FluidContact.self, forKey: .water)
        incidentVelocity = try c.decodeIfPresent(V3.self, forKey: .incidentVelocity)
    }
}

extension Game {
    /// A passive collider under a dynamic ancestor is a fixture on that
    /// body. Independent movers and sensors cannot take a rigid impulse.
    public func dynamicOwner(of id: String) -> String? {
        guard let shape = entities[id], shape.collides, shape.body?.kind != .trigger else { return nil }
        guard let owner = Physics.dynamicOwner(shape, in: entities), !isKeyframed(owner) else { return nil }
        return owner
    }

    /// Why `applyImpulse` has no dynamic body to push, in words.
    private func impulseFault(_ id: String) -> String {
        guard let shape = entities[id] else { return "does not exist, so no impulse can reach it" }
        if let owner = Physics.dynamicOwner(shape, in: entities), isKeyframed(owner) {
            return "follows physics.kinematic on \(owner). Key 0 there to release it before applying an impulse"
        }
        let advice = "impulse pushes a dynamic body or a collider fixed to one"
        guard shape.collides else { return "has no body. \(advice); give it body dynamic first" }
        if shape.body?.kind == .trigger { return "is a trigger, which senses contacts and takes no impulse" }
        if let (actor, ragdoll) = ragdolls.first(where: { $0.value.bones.contains { $0.body == id } }) {
            if ragdoll.weight == 0 && ragdoll.keys?.values.contains(where: { $0.weight != nil }) != true {
                return "is a bone of ragdoll \(actor), which follows its animation while its weight is 0. Set the ragdoll's weight above 0 first, for example {\"op\":\"ragdoll\",\"entity\":\"\(actor)\",\"weight\":1}"
            }
            return "is a bone of ragdoll \(actor) that is kinematic now; its weight is 0 at this tick or the bone's mode is animated"
        }
        if let kind = shape.body?.kind { return "has a \(kind.rawValue) body, which moves only as it is told. \(advice)" }
        return "is solid but no dynamic body carries it. \(advice)"
    }

    /// Apply a world-space impulse in N·s through the specified point or
    /// the selected collider's center. Off-center fixtures produce torque.
    public func applyImpulse(_ impulse: D3, to id: String, at point: D3? = nil) throws {
        guard let owner = dynamicOwner(of: id), var entity = entities[owner] else {
            throw SceneError.invalidEntity(id, reason: impulseFault(id))
        }
        guard impulse.inWorld else { throw SceneError.invalidEntity(id, reason: "impulse must be finite N·s, within 1e13") }
        guard point?.inWorld != false else { throw SceneError.invalidEntity(id, reason: "impulse point must lie within 1e13 m of the origin") }
        let body = rigidBody(entity)
        entity.velocity += impulse * body.inverseMass
        if let point = point ?? (owner == id ? nil : worldEntity(id)?.position) {
            let torque = (point - body.position).crossed(with: impulse)
            entity.body?.angularVelocity = V3(body.motion.angular + body.inverseInertia(torque))
        }
        guard entity.velocity.inWorld, entity.body?.isValid == true else {
            throw SceneError.invalidEntity(id, reason: "this impulse would spin or move \(owner) faster than the solver allows; use a smaller impulse")
        }
        setMotion(owner, velocity: entity.velocity, angular: entity.body?.angularVelocity)
    }
}

extension D3 {
    func crossed(with b: D3) -> D3 { D3(y*b.z - z*b.y, z*b.x - x*b.z, x*b.y - y*b.x) }
    func projected(on b: D3) -> Double { (self * b).sum() }
    var norm: Double { projected(on: self).squareRoot() }
    var absolute: D3 { D3(abs(x), abs(y), abs(z)) }
}

struct RigidMotion {
    var linear = D3.zero, angular = D3.zero

    func velocity(at arm: D3) -> D3 { linear + angular.crossed(with: arm) }
}

struct RigidBody {
    let id: String
    let material: Body
    let half: D3
    let radius: Double
    let inverseMass: Double
    var inverseMoments: D3
    /// The quaternion is the state; the basis is its matrix, refreshed on
    /// every turn so that contact code never pays for the conversion.
    private(set) var orientation: Quaternion
    private(set) var basis: Basis
    var position: D3
    var motion: RigidMotion
    /// Velocity contributed by external loads in this integration slice.
    /// Contact work must distinguish resting support from approach speed.
    var external = RigidMotion()
    var rotated = false
    var sleeping = false
    /// Set only for a massless collider rigidly attached to another slot.
    var owner: Int?
    var orbitRadius = 0.0
    /// Geometry of anything but a box or a sphere, in this body's frame.
    let shape: ColliderShape?
    var respondsToTerrain: Bool { inverseMass > 0 || (owner != nil && material.kind != .trigger) }
    var moving: Bool { motion.linear != .zero || motion.angular != .zero }

    /// `geometry` is the collider of a hull, a mesh or a decomposition.
    /// Without it such a body falls back to its box.
    init(_ entity: Entity, prescribed: RigidMotion? = nil, shape geometry: ColliderShape? = nil, driven: Bool = false) {
        id = entity.id
        material = entity.body ?? Body(kind: .kinematic)
        inverseMass = material.kind == .dynamic && !driven ? 1 / Double(material.mass) : 0
        let shape = geometry ?? ColliderShape(primitive: entity)
        self.shape = shape
        half = shape?.half ?? D3(entity.scale) * 0.5
        radius = material.shape == .sphere ? half.min() : 0
        if let k = material.radiusOfGyration, inverseMass > 0 {
            inverseMoments = inverseMass / (D3(k)*D3(k))
        } else if let shape, inverseMass > 0 {
            inverseMoments = inverseMass / shape.gyration
        } else if let thickness = entity.wallThickness, inverseMass > 0 {
            let t = Double(thickness)
            if radius > 0 {
                let k = (radius - t) / radius
                let ratio = (1 + k + k*k) / (1 + k + k*k + k*k*k + k*k*k*k)
                inverseMoments = D3(repeating: 2.5 * inverseMass * ratio / (radius * radius))
            } else {
                let interior = half - t
                let volume = material.materialVolume(scale: entity.scale, wallThickness: thickness)
                let empty = 8 * interior.x * interior.y * interior.z / volume
                let h = half * half + empty * t * (half + interior)
                inverseMoments = (3 * inverseMass) / D3(h.y + h.z, h.z + h.x, h.x + h.y)
            }
        } else if radius > 0 {
            inverseMoments = D3(repeating: 2.5 * inverseMass / (radius * radius))
        } else {
            let h = half * half
            inverseMoments = (3 * inverseMass) / D3(h.y + h.z, h.z + h.x, h.x + h.y)
        }
        position = entity.position
        orientation = entity.rotation
        basis = Basis(entity)
        if let shape, shape.center != .zero || shape.tilt != nil {
            // The body's frame is the centre of mass and the principal axes.
            position += basis.rotate(shape.center)
            if let tilt = shape.tilt {
                orientation = orientation * tilt
                basis = Basis(orientation)
            }
        }
        motion = RigidMotion(linear: entity.velocity, angular: D3(material.angularVelocity ?? .zero))
        if inverseMass == 0 {
            // Game advances prescribed motion first. Sweep it over the same interval as
            // dynamic bodies, but never write the temporary poses back to the scene.
            if let prescribed { motion = prescribed }
            else { motion.angular.y = -Double(entity.spin) }
            position -= motion.linear * Game.timeStep
            rotate(motion.angular * -Game.timeStep)
        }
    }

    var extent: D3 {
        if radius > 0 { return D3(repeating: radius) }
        return basis.x.absolute * half.x + basis.y.absolute * half.y + basis.z.absolute * half.z
    }

    func inverseInertia(_ torque: D3) -> D3 {
        basis.rotate(basis.inverse(torque) * inverseMoments)
    }

    mutating func advance(_ dt: Double) {
        position += motion.linear * dt
        let omega = motion.angular
        if omega == .zero { return }
        guard inverseMass > 0, inverseMoments.min() != inverseMoments.max(), omega.norm * dt < 0.5 else {
            rotate(omega * dt)
            return
        }
        // Torque-free Euler equations in principal coordinates. An implicit
        // midpoint step paired with the Cayley rotation conserves both world
        // angular momentum and rotational energy, even on an asymmetric box.
        let moments = 1 / inverseMoments
        let ratio = D3(moments.y - moments.z, moments.z - moments.x,
                       moments.x - moments.y) * inverseMoments * (dt * 0.5)
        let initial = basis.inverse(omega)
        var mid = initial
        for _ in 0..<8 {
            let next = initial + D3(mid.y * mid.z, mid.z * mid.x, mid.x * mid.y) * ratio
            if next == mid { break }
            mid = next
        }
        if mid == initial {
            rotate(omega * dt)
        } else {
            let speed = mid.norm
            rotate(basis.rotate(mid) * (2 * atan(speed * dt * 0.5) / speed))
            motion.angular = basis.rotate(mid * 2 - initial)
        }
    }

    /// Reject free motion and require both small post-solve velocities and
    /// sub-slop displacement. An unbalanced stack can move while nearly still.
    func atRest(from entity: Entity, gravity: Double) -> Bool {
        var origin = entity.position, initial = Basis(entity)
        if let shape, shape.center != .zero || shape.tilt != nil {
            origin += initial.rotate(shape.center)
            if let tilt = shape.tilt { initial = Basis(entity.rotation * tilt) }
        }
        if motion.linear == .zero && motion.angular == .zero && !rotated && position == origin { return true }
        let tolerance = min(0.0001, abs(Double(material.gravity)) * 0.001 * (gravity / WorldPhysics.standardGravity))
        guard motion.linear.absolute.max() < tolerance && motion.angular.absolute.max() < tolerance,
              (position - origin).absolute.max() < min(1e-6, half.min() * 1e-5) else { return false }
        return (initial.x - basis.x).absolute.max() < 1e-6 && (initial.y - basis.y).absolute.max() < 1e-6
    }

    /// Exponential map, left-multiplied because angular velocity is in world space.
    mutating func rotate(_ vector: D3) {
        // Resting friction can leave nonzero residuals whose squared norm
        // underflows to zero. Such a turn is the identity at any precision.
        guard vector.norm > 0 else { return }
        orient(orientation.turned(by: vector))
        rotated = true
    }

    mutating func orient(_ q: Quaternion) {
        orientation = q
        basis = Basis(q)
    }

    /// A point given in the entity's axes, in the body's.
    func local(_ offset: D3) -> D3 {
        guard let shape, shape.center != .zero || shape.tilt != nil else { return offset }
        return shape.tilt.map { $0.conjugate.rotate(offset - shape.center) } ?? offset - shape.center
    }

    /// Where the entity sits when its body is here. They differ only for a
    /// shape whose centre of mass or principal axes are not the entity's.
    var entityOrientation: Quaternion { shape?.tilt.map { orientation * $0.conjugate } ?? orientation }
    var entityPosition: D3 {
        guard let shape, shape.center != .zero else { return position }
        return position - entityOrientation.rotate(shape.center)
    }
}

enum Physics {
    static func dynamicOwner(_ shape: Entity, in entities: [String: Entity]) -> String? {
        var node = shape
        while node.body?.kind != .dynamic {
            guard !node.moves, let parent = node.parent, let ancestor = entities[parent] else { return nil }
            node = ancestor
        }
        return node.id
    }

    /// Child velocities live in parent space. Include the linear and angular
    /// motion inherited from each carrier when sweeping a prescribed collider.
    static func inheritedMotion(_ world: Entity, in entities: [String: Entity]) -> RigidMotion {
        var node = world, result = RigidMotion()
        while true {
            let parent = node.parent.flatMap { entities[$0]?.resolved(in: entities) }
            let basis = parent.map(Basis.init)
            let linear = basis.map { $0.rotate(node.velocity * D3(parent!.scale)) } ?? node.velocity
            let spin = (basis?.y ?? D3(0, 1, 0)) * -Double(node.spin)
            let omega = spin + D3(node.body?.angularVelocity ?? .zero)
            result.linear += linear + omega.crossed(with: world.position - node.position)
            result.angular += omega
            guard let parent else { break }
            node = parent
        }
        return result
    }

    static func step(_ entities: inout [String: Entity], ids: [String], ground: TerrainStream?,
                     joints: [String: DistanceJoint], mechanisms: Mechanisms = Mechanisms(),
                     rest: inout PhysicsRest, world: inout PhysicsWorld,
                     ocean: Ocean? = nil, seconds: Double = 0, retry: Int = 0, beds: BreakerBeds = [:],
                     settings: WorldPhysics = WorldPhysics(), basins: [BasinDomain] = [],
                     surfaces: ContactSurfaces = ContactSurfaces(), shapes: ColliderSource? = nil)
        -> (contacts: [Contact], sleeping: Bool, broken: [String], entries: [OceanEntry],
            reactions: [BasinReaction], dragWork: [String: WaterDragWork]) {
        // Reuse contacts only at a fixed point of the full solver: all inputs
        // unchanged, including inherited transforms on prescribed colliders.
        world.begin(settings: settings, basins: basins, surfaces: surfaces)
        var sleeping = world.seat(entities, ids: ids, joints: joints, mechanisms: mechanisms, rest: &rest,
                                  wet: ocean != nil || !basins.isEmpty, shapes: shapes)
        let loads = (world.manifolds, world.jointLoads)
        world.simulate(ground: ground, ocean: ocean, seconds: seconds, beds: beds)
        if let id = world.wake {
            // No results have been committed. Replay this tick with the actual
            // masses of the sleeping island, including the incoming collision.
            // Each replay wakes one more island; a tick that keeps finding
            // them wakes the whole scene and is done with it.
            (world.manifolds, world.jointLoads) = loads
            if retry >= 8 { rest = PhysicsRest() } else {
                rest.wake(id, joints: joints, mechanisms: mechanisms, in: entities)
            }
            return step(&entities, ids: ids, ground: ground, joints: joints, mechanisms: mechanisms, rest: &rest,
                        world: &world, ocean: ocean,
                        seconds: seconds, retry: retry + 1, beds: beds, settings: settings, basins: basins, surfaces: surfaces,
                        shapes: shapes)
        }
        world.keepSleeping(from: loads.0)
        var entries = [OceanEntry]()
        for body in world.bodies where body.inverseMass > 0 && !body.sleeping {
            guard body.position.inWorld, body.motion.linear.inWorld, body.motion.angular.inWorld,
                  var entity = entities[body.id] else { sleeping = false; continue }
            if body.atRest(from: entity, gravity: settings.gravity) {
                if entity.velocity != .zero || (entity.body?.angularVelocity ?? .zero) != .zero {
                    entity.velocity = .zero
                    entity.body?.angularVelocity = .zero
                    entities[body.id] = entity
                    sleeping = false
                }
                continue
            }
            sleeping = false
            if let ocean, (ocean.spray ?? 0) > 0, entries.count < HullSplash.capacity / 3,
               let entry = OceanEntry.crossing(from: entity, to: body, sea: ocean, seconds: seconds, beds: beds) {
                entries.append(entry)
            }
            entity.position = body.entityPosition
            entity.velocity = body.motion.linear
            if body.motion.angular != .zero || entity.body?.angularVelocity != nil {
                entity.body?.angularVelocity = V3(body.motion.angular)
            }
            if body.rotated { entity.orientation = body.entityOrientation }
            entities[body.id] = entity
        }
        let contacts = world.contacts + rest.contacts
        // Bodies that lie exactly still are not yet asleep. Step on until
        // they are, so that waking one island later leaves them alone.
        if !sleeping { rest.settle(world, entities: &entities) }
        else if world.holds, rest.settle(world, entities: &entities) { sleeping = false }
        let reactions = world.basins.compactMap { $0.reaction.momentum.isEmpty ? nil : $0.reaction }
        let still = sleeping && world.broken.isEmpty
        // The caller stops stepping a world that changed nothing, but a
        // reloaded copy steps once more. Keep the loads this tick started
        // from, so that the extra step repeats this one exactly.
        if still { (world.manifolds, world.jointLoads) = loads }
        return (contacts, still, world.broken.sorted(), entries, reactions, world.dragWork)
    }
}
