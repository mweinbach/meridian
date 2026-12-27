import Foundation

/// A strike contains at most eight distinct frequency bands per member.
public struct MeshStrike: Codable, Equatable, Sendable {
    public let frequenciesHz: [Double]
    public let coupling: [Float]
    public let mass, area: Double
}

/// The material, oriented dimensions and local point that determine how
/// contact excites one solid. Distances are in metres. An omitted radius
/// means a flat tool or panel, not an infinitely sharp mesh edge.
public struct ContactRadiator: Codable, Equatable, Sendable {
    public let material: PhysicalMaterial
    /// The coating at the contact and the member vibrating underneath
    /// it can differ. Multiple face proxies can share a single shell.
    public let substrate: PhysicalMaterial?
    public let shellID: String?
    public let meshStrike: MeshStrike?
    public var resonantMaterial: PhysicalMaterial { substrate ?? material }
    public let size, localPoint: V3
    public let radius: Double?
    public let wallThickness, ringRadius: Double?

    public init(_ material: PhysicalMaterial, size: V3, localPoint: V3 = .zero, radius: Double? = nil,
                wallThickness: Double? = nil, ringRadius: Double? = nil,
                substrate: PhysicalMaterial? = nil, shellID: String? = nil, meshStrike: MeshStrike? = nil) {
        self.material = material
        self.substrate = substrate
        self.shellID = shellID
        self.meshStrike = meshStrike
        self.size = size
        self.localPoint = localPoint
        self.radius = radius
        self.wallThickness = wallThickness
        self.ringRadius = ringRadius
    }

    /// In-plane bending modes of a thin circular strip. Use the median
    /// wall radius and I/A = t²/12. A casting need not be a named sound.
    public func circumferentialFrequency(mode: Int) -> Double? {
        guard mode >= 2, let r = ringRadius, let t = wallThickness,
              r > 0, t > 0, t < r, resonantMaterial.isValid else { return nil }
        let n = Double(mode)
        let speed = resonantMaterial.waveSpeed * t / (sqrt(12.0) * r * r)
        return speed * n * (n*n - 1) / (2 * .pi * sqrt(n*n + 1))
    }
}

/// One mechanical event. Positive normal speeds point into the contact.
/// A solver can supply resolved impulse and dissipated work. With only
/// mass and speed the event uses the pair's restitution for a free blow.
public struct ContactExcitation: Codable, Equatable, Sendable {
    public let a, b: ContactRadiator
    public let effectiveMass, closingSpeed, tangentSpeed: Double
    public let normalImpulse, impactEnergy, frictionWork: Double
    /// The material pair can vibrate over surface relief at zero slip.
    /// Keep this estimate separate from the solver's measured shear work.
    public let rollingSpeed, rollingWork: Double
    /// Time for the center of pressure to traverse an extended contact.
    /// A nil value means one rigid-body solver interval of friction work.
    public let sweepSeconds: Double?
    public let wetness, waterDepth, waterDensity, gravity: Double
    /// Fraction of the load with simulated liquid in the contact gap.
    /// Older single-point events infer full coverage from positive depth.
    public let submergedFraction: Double?
    public let airPressure, surfaceTension: Double
    public let dynamicViscosity: Double?
    /// Absent in contact events saved before atmospheric controls.
    public let airTemperature: Double?
    public let waterVelocity: D3
    public var pair: ContactMaterial { ContactMaterial(a.material, b.material, wetness: wetness) }

    public init(_ a: ContactRadiator, _ b: ContactRadiator, effectiveMass: Double, closingSpeed: Double,
                normalImpulse: Double? = nil, impactEnergy: Double? = nil,
                tangentSpeed: Double = 0, frictionWork: Double = 0, sweepSeconds: Double? = nil,
                rollingSpeed: Double = 0, rollingWork: Double = 0,
                wetness: Double = 0, waterDepth: Double = 0, submergedFraction: Double? = nil, waterDensity: Double = 1000,
                gravity: Double = WorldPhysics.standardGravity, waterVelocity: D3 = .zero,
                airPressure: Double = WorldPhysics.standardPressure,
                airTemperature: Double = 20,
                surfaceTension: Double = WorldPhysics.standardTension, dynamicViscosity: Double? = nil) {
        self.a = a
        self.b = b
        self.effectiveMass = max(0, effectiveMass)
        self.closingSpeed = max(0, closingSpeed)
        self.tangentSpeed = max(0, tangentSpeed)
        self.waterDepth = max(0, waterDepth)
        self.waterDensity = waterDensity
        self.gravity = gravity
        self.airPressure = airPressure
        self.airTemperature = airTemperature
        self.surfaceTension = surfaceTension
        self.dynamicViscosity = dynamicViscosity
        self.waterVelocity = waterVelocity
        self.submergedFraction = waterDepth > 0 ? min(1, max(0, submergedFraction ?? 1)) : nil
        self.wetness = min(1, max(0, wetness, self.submergedFraction ?? 0))
        let restitution = ContactMaterial(a.material, b.material, wetness: self.wetness).restitution
        self.normalImpulse = max(0, normalImpulse ?? self.effectiveMass * self.closingSpeed * (1 + restitution))
        let incident = 0.5 * self.effectiveMass * self.closingSpeed * self.closingSpeed
        self.impactEnergy = max(0, impactEnergy ?? incident * (1 - restitution * restitution))
        self.frictionWork = max(0, frictionWork)
        self.rollingSpeed = max(0, rollingSpeed)
        self.rollingWork = max(0, rollingWork)
        self.sweepSeconds = sweepSeconds
    }

    /// Radius of curvature in Hertz's reduced contact. Two flat surfaces
    /// use a local patch based on the smaller thickness and surface relief.
    public var effectiveRadius: Double {
        if let ra = a.radius, let rb = b.radius { return ra * rb / (ra + rb) }
        if let radius = a.radius ?? b.radius { return radius }
        return max(0.0001, min(0.05, 0.08 * Double(min(a.size.min(), b.size.min())) + pair.roughness))
    }

    /// Approximate Hertz compression/restitution duration, in seconds.
    /// The continuous half-sine pulse integrates to the measured impulse.
    public var duration: Double {
        guard closingSpeed > 0, effectiveMass > 0, normalImpulse > 0 else { return 0 }
        let stiffness = pair.effectiveModulus
        let ratio = effectiveMass * effectiveMass / (effectiveRadius * stiffness * stiffness * closingSpeed)
        return 2.87 * pow(ratio, 0.2)
    }

    public var peakForce: Double { duration > 0 ? normalImpulse * .pi / (2 * duration) : 0 }

    /// Immersed rows displace the measured column up to the patch limit.
    /// Only the remaining exposed rows can carry a weather film.
    func loadedDepth(film: Double, limit: Double) -> Double {
        let covered = submergedFraction ?? (waterDepth > 0 ? 1 : 0)
        return covered * min(limit, waterDepth) + max(0, wetness - covered) * min(limit, film)
    }

    public var displacedWaterMass: Double {
        let pores = (1 - a.material.porosity) * (1 - b.material.porosity)
        let film = min(0.001, 0.00035 + pair.roughness) * pores
        let radius = effectiveRadius
        let depth = loadedDepth(film: film, limit: 2 * radius)
        return waterDensity * .pi * radius * radius * depth
    }

    /// Reduced mass bounds transfer even in a dense fluid or a deep pool.
    private var unconstrainedWaterImpulse: D3 {
        let mass = displacedWaterMass
        guard mass > 0, effectiveMass > 0 else { return .zero }
        return waterVelocity * (mass * effectiveMass / (mass + effectiveMass))
    }

    public var dissipatedWork: Double { impactEnergy + frictionWork + rollingWork }
    /// Persistent rubbing keeps the same pressure history when the next
    /// solver update arrives. A fresh strike gets a separate attack.
    var sustainedMotion: Bool {
        let motion = frictionWork + rollingWork
        return motion > 0 && impactEnergy <= 0.04 * motion
    }
    private var squeezeWork: Double { 0.5 * unconstrainedWaterImpulse.projected(on: waterVelocity) }
    public var waterWork: Double { min(dissipatedWork, squeezeWork) }
    var crossesSurface: Bool { waterDepth > 0 && waterDepth <= 2 * effectiveRadius && waterWork > 0 }
    public var solidWork: Double { dissipatedWork - waterWork }
    public var waterImpulse: D3 {
        let possible = squeezeWork
        return possible > 0 ? unconstrainedWaterImpulse * min(1, dissipatedWork / possible) : .zero
    }
}

/// Retain the resolved materials and dimensions at the instant of impact.
/// An object may fracture, despawn or leave the listener's view before
/// the host asks for the next audio snapshot.
public struct ContactSoundEvent: Sendable, Codable {
    public let tick: Int
    public let a, b: String
    public let point: D3
    public let excitation: ContactExcitation
    public let seed: UInt64

    public func involves(_ id: String, in game: Game) -> Bool {
        a == id || b == id || excitation.a.shellID == id || excitation.b.shellID == id ||
            game.dynamicOwner(of: a) == id || game.dynamicOwner(of: b) == id
    }
}

extension Game {
    public var contactSoundEvents: [ContactSoundEvent] { recentContactSounds }

    func radiator(_ id: String, at p: D3, direction: V3 = V3(0,1,0)) -> ContactRadiator {
        let material = physicalMaterial(of: id, at: p)
        guard let e = worldEntity(id) else {
            // The infinite terrain has no authored finite dimensions.
            // Model a local patch whose boundary absorbs long vibrations.
            return ContactRadiator(material, size: V3(2.4, 0.25, 1.8))
        }
        // A group of collision pieces can belong to one continuous shell.
        // Derive the vibrating dimensions from that shell, not each proxy.
        let shell = structuralShell(of: e)
        if let bake = assets.vibrations[shell.id] {
            let modes = bake.solution, basis = Basis(shell)
            let structure = physicalMaterial(of: shell)
            let local = V3(basis.inverse(p - shell.position))
            let response = bake.strike(structure, at: local, direction: V3(basis.inverse(D3(direction))))
            let gauge = bake.key.thickness
            let span = pointwiseMax(modes.size, V3(repeating: Float(gauge ?? 0)))
            return ContactRadiator(material, size: span, localPoint: local - V3(modes.center),
                                    radius: e.body?.shape == .sphere ? Double(e.scale.min()) / 2 : nil,
                                    wallThickness: gauge, substrate: structure,
                                    shellID: shell.id, meshStrike: response)
        }
        if let wall = shell.wallThickness {
            let pivot = V3(Basis(shell).inverse(p - shell.position))
            var span = shell.scale, local = pivot
            var ring: Double?
            if let bounds = shellBounds(shell.mesh) {
                span = pointwiseMax((bounds.high - bounds.low) * shell.scale, V3(repeating: wall))
                local -= (bounds.low + bounds.high) * (0.5 * shell.scale)
                if abs(span.x - span.z) < 0.04 * max(span.x, span.z), isRoundShell(shell.mesh, bounds) {
                    ring = Double((span.x + span.z) * 0.25 - wall * 0.5)
                }
            }
            return ContactRadiator(material, size: span, localPoint: local,
                                   radius: e.body?.shape == .sphere ? Double(e.scale.min()) / 2 : nil,
                                   wallThickness: Double(wall), ringRadius: ring,
                                   substrate: shell.id == e.id ? nil : physicalMaterial(of: shell), shellID: shell.id)
        }
        let sphere = e.body?.shape == .sphere
        let size = sphere ? V3(repeating: e.scale.min()) : e.scale
        return ContactRadiator(material, size: size, localPoint: V3(Basis(e).inverse(p - e.position)),
                               radius: sphere ? Double(size.x) / 2 : nil)
    }

    /// Collision manifolds have already been coalesced by the rigid solver.
    /// Keep the most energetic four events per tick in stable contact order.
    /// This small history bridges hosts publishing less than once per tick.
    func recordContactSounds(_ baked: [ContactSoundEvent]? = nil) {
        if let oldest = recentContactSounds.first, tick - oldest.tick >= 4 {
            recentContactSounds.removeAll { tick - $0.tick >= 4 }
        }
        if let baked {
            recentContactSounds += baked
            return
        }
        guard !physicsSleeping, !contacts.isEmpty else { return }
        let start = recentContactSounds.count
        for contact in contacts where !contact.trigger && contact.impulse > 0 {
            // Cached island contacts can persist while an unrelated body
            // keeps the scene awake. Their load was already accounted for.
            if physicsRest.sleeping(contact.participantA) || physicsRest.sleeping(contact.participantB) { continue }
            let e = Double(contact.impactEnergy), slip = Double(contact.tangentSpeed)
            let friction = Double(contact.frictionWork)
            let rolling = Double(contact.rollingSpeed), rollingWork = Double(contact.rollingWork)
            guard e > 1e-7 || friction + rollingWork > 1e-8 else { continue }
            // The strike location stays fixed in world space for sound
            // propagation. For vibration, follow the same material patch
            // into the final pose used to resolve the containing shell.
            func receiver(_ id: String, _ local: V3?, direction: V3) -> ContactRadiator {
                guard let local, let shape = worldEntity(id), shape.fracture == nil else {
                    return radiator(id, at: contact.point, direction: direction)
                }
                return radiator(id, at: shape.position + Basis(shape).rotate(D3(local)), direction: direction)
            }
            let a = receiver(contact.a, contact.localPointA, direction: contact.normal)
            let b = receiver(contact.b, contact.localPointB, direction: -contact.normal)
            let water = contact.water, wet = Double(contact.wetness ?? 0)
            let impulse = Double(contact.impactImpulse > 0 ? contact.impactImpulse : contact.impulse)
            let v = Double(contact.closingSpeed)
            let input = ContactExcitation(a, b, effectiveMass: Double(contact.effectiveMass), closingSpeed: v,
                normalImpulse: impulse, impactEnergy: e, tangentSpeed: slip, frictionWork: friction,
                rollingSpeed: rolling, rollingWork: rollingWork,
                wetness: wet, waterDepth: Double(water?.depth ?? 0),
                submergedFraction: contact.submergedFraction.map(Double.init),
                waterDensity: water?.density ?? physics.waterDensity, gravity: water?.gravity ?? physics.gravity,
                waterVelocity: wet > 0 ? D3(contact.incidentVelocity ?? .zero) - D3(water?.velocity ?? .zero) : .zero,
                airPressure: physics.airPressure, airTemperature: physics.airTemperature,
                surfaceTension: water?.surfaceTension ?? physics.interfaceTension,
                dynamicViscosity: water?.dynamicViscosity ?? physics.dynamicViscosity)
            let energy = e + friction + rollingWork
            let slot = recentContactSounds[start...].firstIndex {
                $0.excitation.impactEnergy + $0.excitation.frictionWork + $0.excitation.rollingWork < energy
            } ?? recentContactSounds.endIndex
            guard slot - start < 4 else { continue }
            if recentContactSounds.count - start == 4 { recentContactSounds.removeLast() }
            var key = seed &+ UInt64(tick) &* 0x9E3779B97F4A7C15
            for byte in contact.a.utf8 { key = (key ^ UInt64(byte)) &* 1099511628211 }
            key &*= 1099511628211
            for byte in contact.b.utf8 { key = (key ^ UInt64(byte)) &* 1099511628211 }
            recentContactSounds.insert(ContactSoundEvent(tick: tick, a: contact.a, b: contact.b, point: contact.point,
                                                          excitation: input, seed: key), at: slot)
        }
    }

}
