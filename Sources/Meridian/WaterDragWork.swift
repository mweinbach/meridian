import Foundation

/// Per-body loss over one accepted rigid tick. Do not emit sound from a
/// tentative solve, from lift, or from energy returned to a resolved wave.
struct WaterDragWork: Codable, Sendable {
    private(set) var energy = 0.0
    private(set) var viscousHeat = 0.0
    private(set) var waveWork = 0.0
    private(set) var oceanEnergy = 0.0, oceanImpulse = 0.0
    private(set) var oceanImmersion = 0.0
    private var point = D3.zero
    private var speedSquared = 0.0, pressureHead = 0.0, exposed = 0.0, span = 0.0

    var isValid: Bool {
        point.inWorld && energy >= 0 && viscousHeat >= 0 && waveWork >= 0 &&
            oceanEnergy >= 0 && oceanEnergy <= energy && oceanImpulse >= 0 &&
            (0...1).contains(oceanImmersion) && (0...1).contains(exposed) &&
            speedSquared >= 0 && pressureHead >= 0 && span >= 0
    }

    mutating func add(_ drag: WaterDrag, _ wet: Immersion, body: RigidBody, ocean: Bool = false) {
        viscousHeat += drag.viscousHeat
        waveWork += drag.waveWork
        guard drag.dissipated > 0, wet.fraction > 0 else { return }
        if ocean {
            oceanEnergy += drag.dissipated
            oceanImpulse += (drag.impulse - drag.viscousImpulse).norm + drag.spinImpulse
            oceanImmersion += (min(1,wet.fraction) - oceanImmersion) * (drag.dissipated / oceanEnergy)
        }
        energy += drag.dissipated
        let weight = drag.dissipated / energy
        let center = body.position + wet.moment / wet.fraction
        point += (center - point) * weight
        speedSquared += (drag.relativeSpeed * drag.relativeSpeed - speedSquared) * weight
        // Only the part crossing the free surface entrains air directly.
        // Approximate the mixing depth by the wetted half-height.
        let fraction = min(1, wet.fraction)
        exposed += (4 * fraction * (1 - fraction) - exposed) * weight
        pressureHead += (body.extent.y * fraction - pressureHead) * weight
        span += (2 * body.half.min() - span) * weight
    }

    func radiation(_ physics: WorldPhysics, material: PhysicalMaterial, excluding surface: Double? = nil) -> FluidRadiation? {
        let resolved = surface ?? 0
        guard energy > resolved, speedSquared > 0 else { return nil }
        let power = (energy - resolved) / Game.timeStep
        // Once the actual waterline has its own pressure integral, the
        // remaining ocean drag is submerged. Do not aerate it a second time.
        let air = surface == nil ? exposed : exposed * max(0,energy-oceanEnergy) / (energy-resolved)
        let rate = 2 * power / (physics.waterDensity * speedSquared)
        let water = AcousticMedium(liquidDensity: physics.waterDensity)
        let boundary = material.impedance / (material.impedance + water.impedance)
        let escape = water.transmittedPower(to: AcousticMedium(air: physics))
        let coupling = (escape + (1 - escape) * air) * boundary * (1 - material.porosity)
        return FluidRadiation(point: point, power: power, volumeRate: rate, head: pressureHead,
                              density: physics.waterDensity, gravity: physics.gravity,
                              surfaceTension: physics.interfaceTension, lengthScale: span,
                              exposure: air, coupling: coupling, airPressure: physics.airPressure,
                              dynamicViscosity: physics.dynamicViscosity,
                              submergedCoupling: boundary * (1 - material.porosity))
    }
}
