import Foundation

/// A load on one structural member. The two work terms are shares of the
/// same boundary loss, before conversion to sound. The point and normal
/// here are in world space. The original input is local to its fluid source.
public struct LiquidResonance: Encodable, Sendable {
    public let tank: String
    public let input: LiquidBoundaryWork
    public let point, normal: D3
    public let receiver: ContactRadiator
    public let splashWork, structuralWork, addedMassPerArea, riseSeconds, spreadSeconds: Double
    public let modes: [ContactMode]

    init(tank: Entity, load: LiquidBoundaryWork, receiver: ContactRadiator,
         density: Double, physics: WorldPhysics) {
        let axes = Basis(tank)
        self.init(source: tank.id, load: load, point: tank.position + axes.rotate(D3(load.point)),
                  normal: axes.rotate(D3(load.normal)), receiver: receiver, density: density, physics: physics)
    }

    init(source: String, load: LiquidBoundaryWork, point: D3, normal: D3,
         receiver: ContactRadiator, density: Double, physics: WorldPhysics, immersion: Double = 0) {
        self.tank = source
        self.input = load
        self.point = point
        self.normal = normal
        self.receiver = receiver
        let surface = receiver.material
        let fluid = AcousticMedium(liquidDensity: density)
        let limit = surface.liquidTransfer(density: density).flexure
        splashWork = load.energy * load.coupling
        let spans = D3(receiver.size)
        let thickness = spans.min()
        let area = receiver.meshStrike?.area ?? (spans.x * spans.y * spans.z / thickness)
        let mass = receiver.meshStrike?.mass ??
            (area * (receiver.wallThickness ?? thickness) * receiver.resonantMaterial.density)
        let wetMass = density * load.volume
        // A simply supported bending mode has a quarter of the member's
        // mass at an antinode. Net impulse bounds the coherent response.
        let kick = 2 * load.momentum.projected(on: load.momentum) / (mass + wetMass)
        // Only the pressure coupled into the face can bend it. A soft
        // porous skin passes much less impulse to the underlying member.
        structuralWork = min(kick * load.coupling, load.energy * min(limit, 1 - load.coupling))
        let loading = wetMass / area
        let speed = 2 * load.energy / load.impulse
        // Pressure cannot rise faster than propagation across the
        // footprint or the time to cover the surface relief.
        let radius = cbrt(0.75 * load.volume / .pi)
        riseSeconds = hypot(radius / fluid.speed, surface.roughness / speed)
        spreadSeconds = min(0.035, max(0.002, radius / speed))
        var frequencies = [ContactMode]()
        // The passing splash is only part of the load on a floating shell.
        // For bending waves below acoustic coincidence, the attached water
        // decays with depth as exp(-qz), q² = k_bend² - k_water². Limit
        // this local plate approximation to the finite span of the member.
        let structure = receiver.resonantMaterial
        let flexure = structure.waveSpeed * (receiver.wallThickness ?? 0)
            / sqrt(12 * (1 - structure.poissonRatio * structure.poissonRatio))
        receiver.visitModes(air: physics, loading: { _, depth, frequency in
            var carried = loading
            if immersion > 0, flexure > 0 {
                let omega = 2 * Double.pi * frequency
                let acoustic = omega / fluid.speed
                let q2 = omega / flexure - acoustic * acoustic
                if q2 > 0 {
                    carried = max(carried, density * immersion * min(depth, 1 / sqrt(q2)))
                }
            }
            return min(carried, density * depth)
        }) {
            _, mode in frequencies.append(mode)
        }
        modes = frequencies
        addedMassPerArea = frequencies.first?.addedMassPerArea ?? loading
    }
}

extension Game {
    func liquidReceiver(_ id: String, involves selection: String) -> Bool {
        guard let entity = entities[id] else { return false }
        return selection == id || structuralShell(of: entity).id == selection || dynamicOwner(of: id) == selection
    }

    /// Inspect without sampling audio or changing its publication history.
    public func liquidResonances(involving filter: String? = nil) -> [LiquidResonance] {
        var result = [LiquidResonance]()
        for id in liquidStates.keys.sorted() {
            guard let loads = liquidStates[id]?.dissipation?.receivers,
                  let tank = worldEntity(id), let settings = tank.liquid else { continue }
            let basis = Basis(tank), density = effectiveLiquidSettings(settings).massDensity
            for load in loads {
                guard let face = worldEntity(load.collider) else { continue }
                if let filter, filter != id, !liquidReceiver(face.id, involves: filter) { continue }
                let contact = tank.position + basis.rotate(D3(load.point))
                let member = radiator(face.id, at: contact, direction: V3(basis.rotate(D3(load.normal))))
                result.append(LiquidResonance(tank: tank, load: load, receiver: member, density: density, physics: physics))
            }
        }
        return result
    }
}

/// The listener path is sampled with the physical load at its emission
/// tick. A skipped display frame must not move or retrigger the impact.
struct LiquidReceiverCue: Sendable {
    let tick: Int
    let arrival: ContactArrival
    let pair: ContactVoices.Pair
    let source: ContactResonator

    static func capture(_ game: Game, camera: Camera, solo: String?, ocean: OceanTransfers = .init()) -> [Self] {
        guard !game.liquidStates.isEmpty || !ocean.receivers.isEmpty else { return [] }
        var cues = [Self]()
        func push(_ event: LiquidResonance, source: String, excluding: String?, path: AcousticPath? = nil) {
            let face = event.input.collider
            guard event.structuralWork > 0, !event.modes.isEmpty,
                  let path = ContactArrival(point: event.point, game: game, camera: camera, near: 1, reach: 64,
                                            a: excluding, b: face, atInterface: event.input.exposure > 0,
                                            propagation: path) else { return }
            let seed = (source + "\0" + face).utf8.reduce(game.seed ^ UInt64(game.tick)) {
                ($0 ^ UInt64($1)) &* 1_099_511_628_211
            }
            let resonator = ContactResonator(event, air: game.physics, seed: seed)
            guard resonator.strength > 0 else { return }
            cues.append(Self(tick: game.tick, arrival: path, pair: .init(a: source, b: face), source: resonator))
        }
        if !ocean.boundariesOnly {
            for event in game.liquidResonances(involving: solo) where game.entities[event.tank]?.hidden != true {
                push(event, source: event.tank, excluding: event.tank)
            }
        }
        for contact in ocean.receivers {
            push(contact.response, source: "\0" + contact.response.tank, excluding: contact.body, path: contact.propagation)
        }
        if cues.count > LiquidBoundaryWork.limit {
            cues.sort { $0.source.strength * $0.arrival.pan.sum() > $1.source.strength * $1.arrival.pan.sum() }
            cues.removeLast(cues.count - LiquidBoundaryWork.limit)
        }
        return cues
    }
}
