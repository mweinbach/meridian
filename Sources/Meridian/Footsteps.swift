import Foundation

public enum FootstepSurface: String, Codable, CaseIterable, Sendable {
    case stone, wood, metal, rubber, gravel, grass, sand, snow, water
}

extension Game {
    func surfaceTag(of entity: Entity) -> FootstepSurface? {
        entity.surface ?? appearance(of: entity).texture.flatMap { assets.files[$0]?.surface }
    }

    /// Shared by footfalls, collider queries and water contacts. The ORM
    /// multiplier alone says nothing about a mapped surface's metal content.
    public func surfaceMaterial(of entity: Entity) -> FootstepSurface {
        assets.defaultSurface(of: entity)
    }

    /// A single collider cannot identify a part of a mixed model. A mesh
    /// intersection can use the exact material the renderer resolved.
    func surfaceMaterial(of source: Entity, part: Material?) -> FootstepSurface {
        if let surface = surfaceTag(of: source) { return surface }
        let entity = appearance(of: source)
        let metal = entity.metallic != 0 ? entity.metallic : (part?.metallic ?? 0)
        return entity.orm == nil && part?.orm == nil && metal > 0.75 ? .metal : .stone
    }
}

/// A simulation event, independent of how often a host publishes audio. The
/// side and contact instant come from the same gait as the articulated feet.
public struct Footfall: Codable, Equatable, Sendable {
    public let tick: Int
    /// Nil identifies the player. NPCs use the scene entity ID.
    public let actor: String?
    public let point: D3
    public let surface: FootstepSurface
    public let left, landing: Bool
    /// Normalized performance intensity for authored sample banks. The
    /// transient itself uses the SI measurements in excitation.
    public let force: Float
    public internal(set) var wetness: Float
    public internal(set) var sound: String?
    /// The collider directly beneath this sole, even at a material seam.
    public internal(set) var support: String?
    public internal(set) var excitation: ContactExcitation?
}

extension Assets {
    func validateFootsteps(_ soundsBySurface: [String: [String]]) throws {
        for (name, keys) in soundsBySurface {
            guard FootstepSurface(rawValue: name) != nil, (1...32).contains(keys.count) else {
                throw SceneError.invalidAsset(name)
            }
            for key in keys where sounds[key] == nil { throw SceneError.missingAsset(key) }
        }
    }
}

extension Game {
    /// Drop a surface from the bank to restore its procedural contact sound.
    public func setFootstepSounds(_ bank: [String: [String]]) throws {
        try assets.validateFootsteps(bank)
        footstepSounds = bank
    }

    func recordFootfall(from before: CharacterController, input: Input, carry: D3) {
        guard let player, player.grounded || player.swimming else { return }
        let landed = !before.grounded && !before.swimming || player.swimming != before.swimming
        let pose = player.gait, last = before.gait
        let travel = player.feet - before.feet - carry
        let speed = Float(hypot(travel.x, travel.z) / Game.timeStep)
        let walking = (input.move.x != 0 || input.move.z != 0) && speed > 0.1
        let crossed = (last.cycle < 0) != (pose.cycle < 0)
        guard landed || (walking && (last.stride <= 0.01 || crossed)) else { return }
        let side: Float = pose.cycle < 0 ? -1 : 1
        let contact = sole(for: player, side: side, at: tick + 1)
        let surface = contact.surface
        let force = landed ? 0.85 + 0.95 * saturate(Float(before.fallingSpeed) / 11) :
            0.54 + 0.66 * saturate(speed / (player.swimming ? 2.4 : 6))
        let wetness = weather(at: contact.point)?.wetness ?? 0
        let sounds = usesRecordedAudio ? footstepSounds[surface.rawValue] : nil
        let variation = Int(truncatingIfNeeded: seed &+ UInt64(tick) &* 2654435761) & Int.max
        var sound: String?
        if let sounds {
            var index = variation % sounds.count
            if sounds.count > 1 && sounds[index] == lastFootfall?.sound { index = (index + 1) % sounds.count }
            sound = sounds[index]
        }
        emitFootfall(Footfall(tick: tick + 1, actor: nil, point: contact.point, surface: surface,
                             left: side < 0, landing: landed, force: force, wetness: wetness, sound: sound,
                             support: contact.support),
                     travel: D3(travel.x, 0, travel.z) / Self.timeStep, falling: before.fallingSpeed)
    }

    func emitFootfall(_ event: Footfall, travel: D3, falling: Double = 0) {
        var contact = event
        if !usesRecordedAudio { contact.sound = nil }
        // A swimmer's audible source sits at the interface. Measure the
        // immersion and current at the foot rather than at the air above it.
        var probe = contact.point
        if contact.actor == nil, let player, player.swimming { probe.y = player.feet.y }
        let water = fluidContact(at: probe)
        if water != nil || contact.surface == .water { contact.wetness = 1 }
        let hit = stepExcitation(contact, stride: travel, falling: falling, water: water)
        contact.excitation = hit
        if water?.entity != nil {
            applyFluidImpulse(at: probe, momentum: hit.waterImpulse, radius: Float(hit.effectiveRadius))
        }
        rememberFootfall(contact)
        if let key = contact.sound {
            // Schedule at the end of the motion tick. The first snapshot then
            // reads sample zero, and long tails can overlap the next step.
            let source = SoundEmitter(clip: key, gain: contact.force * 1.414, referenceDistance: 2.3,
                                      maxDistance: 40, loop: false, doppler: false, startTick: contact.tick)
            let lifted = contact.point + D3(0, 0.035, 0)
            enqueueSound(source, at: lifted.inWorld ? lifted : contact.point)
        }
    }

    func discardOldFootfalls() {
        if let oldest = recentFootfalls.first, tick - oldest.tick >= 15 {
            recentFootfalls.removeAll { tick - $0.tick >= 15 }
        }
    }

    /// A baked step already carries the water reaction and scheduled sample.
    /// Publish its cue without applying either side effect a second time.
    func rememberFootfall(_ contact: Footfall) {
        if contact.actor == nil { lastFootfall = contact }
        if recentFootfalls.count == 64 { recentFootfalls.removeFirst() }
        recentFootfalls.append(contact)
    }

    /// The character is kinematic, so estimate the shoe's effective mass
    /// and heel travel rather than treating a stride as the whole player
    /// hitting the ground. A landing uses the measured incoming fall speed.
    private func stepExcitation(_ step: Footfall, stride: D3, falling: Double,
                                water: FluidContact?) -> ContactExcitation {
        let shoe = ContactRadiator(footwearMaterial, size: V3(0.105, 0.033, 0.263),
                                   localPoint: V3(0, -0.0165, 0.076), radius: 0.051)
        let support = step.support.map { radiator($0, at: step.point) }
            ?? ContactRadiator(.preset(step.surface), size: V3(2.4, 0.25, 1.8))
        let speed = min(40, stride.norm)
        let shoeMass = 75 * (step.landing ? 0.24 : 0.065)
        let mass: Double
        if let id = step.support, let owner = dynamicOwner(of: id), let object = entities[owner] {
            // Vertical mobility at the actual sole includes rotation about
            // the carrier's center, even when the step hits a child tread.
            let body = RigidBody(object)
            let arm = (step.point - object.position).crossed(with: D3(0, 1, 0))
            mass = 1 / (1 / shoeMass + body.inverseMass + arm.projected(on: body.inverseInertia(arm)))
        } else { mass = shoeMass }
        let heelTravel = 0.019 + 0.069 * min(1, speed / 6)
        let strike = max(falling, sqrt(2 * physics.gravity * heelTravel + 0.012 * speed * speed))
        let slip = stride * 0.085
        let pair = ContactMaterial(shoe.material, support.material, wetness: Double(step.wetness))
        let impulse = mass * strike * (1 + pair.restitution)
        let slide = min(0.5 * mass * slip.projected(on: slip), pair.friction * impulse * slip.norm)
        let energy = 0.5 * mass * strike * strike * (1 - pair.restitution * pair.restitution)
        // Distance from heel center to the metatarsal heads divided by
        // carrier-relative stride speed gives the pressure transfer time.
        let sweep = 0.65 * Double(shoe.size.z) / max(0.95, speed)
        return ContactExcitation(shoe, support, effectiveMass: mass, closingSpeed: strike, normalImpulse: impulse,
                                 impactEnergy: energy, tangentSpeed: slip.norm, frictionWork: slide, sweepSeconds: sweep,
                                 wetness: Double(step.wetness), waterDepth: Double(water?.depth ?? 0),
                                 waterDensity: water?.density ?? physics.waterDensity, gravity: water?.gravity ?? physics.gravity,
                                 waterVelocity: slip - D3(0, strike, 0) - D3(water?.velocity ?? .zero),
                                 airPressure: physics.airPressure, airTemperature: physics.airTemperature,
                                 surfaceTension: water?.surfaceTension ?? physics.interfaceTension,
                                 dynamicViscosity: water?.dynamicViscosity ?? physics.dynamicViscosity)
    }
}

struct FootstepCue: Sendable {
    let event: Footfall
    let arrival: ContactArrival
    let seed: UInt64
    let elapsed: Int
    var pan: V2 { arrival.pan }

    init?(_ event: Footfall, game: Game, camera: Camera) {
        guard event.sound == nil || (event.wetness > 0 && event.surface != .water) else { return nil }
        guard let arrival = ContactArrival(point: event.point, game: game, camera: camera, near: 2.3, reach: 40,
                                           balance: event.left ? -0.15 : 0.15, selfContact: event.actor == nil,
                                           atInterface: event.excitation?.crossesSurface == true)
        else { return nil }
        self.event = event
        self.arrival = arrival
        var key = game.seed &+ UInt64(event.tick) &* 0x9E3779B97F4A7C15
        if let actor = event.actor {
            for byte in actor.utf8 { key = (key ^ UInt64(byte)) &* 1099511628211 }
        }
        seed = event.left ? ~key : key
        elapsed = max(0, game.tick - event.tick)
    }
}
