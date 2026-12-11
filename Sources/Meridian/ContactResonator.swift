import Foundation

/// A single finite collision, slip interval, or strike on a wet surface.
/// Geometry, energy and damping are resolved once. The audio callback
/// advances sixteen damped modes and a short band-limited excitation. It
/// does not access the scene graph, a waveform bank or random global state.
public struct ContactResonator: Sendable {
    private typealias Bank = SIMD16<Float>
    private var real = Bank.zero, imag = Bank.zero, poleX = Bank.zero, poleY = Bank.zero
    private var weights = Bank.zero
    private var pulse = V2.zero, rotation = V2.zero
    private var area: Float = 0, strike: Float = 0, scrape: Float = 0, grain: Float = 0
    private var low: Float = 0, slow: Float = 0, cutoff: Float = 0, friction: Float = 0
    private var water: ContactWater?
    private var pressureFront: Float = 0, pressureRate: Float = 0
    private var pressurePower = Bank.zero
    private var sweep = 0, scrapeFrames = 800
    private var noise: SoundNoise
    private var age = 0, end = 0, contactFrames = 0
    private var peak: Float = 0
    private static let rate: Double = 48_000
    static let maximumTailSeconds = 3.0
    public var finished: Bool { age >= end }

    /// A bounded priority for voice stealing. Keep a new strong transient
    /// ahead of a faint material tail when many collisions arrive together.
    public var strength: Float {
        if finished { return 0 }
        return age < max(contactFrames, scrapeFrames) ? peak : pointwiseMax(real, -real).sum() + pointwiseMax(imag, -imag).sum() + (water?.level ?? 0)
    }

    public init(_ hit: ContactExcitation, seed: UInt64 = 1, solid: Bool = true) {
        noise = SoundNoise(seed: seed)
        guard hit.a.material.isValid, hit.b.material.isValid, hit.effectiveRadius > 0,
              hit.normalImpulse.isFinite, hit.duration.isFinite, hit.impactEnergy.isFinite,
              hit.frictionWork.isFinite, hit.rollingWork.isFinite, hit.waterWork.isFinite else { return }
        let pair = hit.pair
        if solid && hit.solidWork > 0 {
            // Convert mechanical energy to an amplitude. The transfer term
            // controls the radiated share. Output gain is in listening units,
            // not a calibration to absolute sound pressure at the eardrum.
            let transfer = sqrt(pair.transmission)
            let transmission = (0.36 + 0.64 * transfer) / (1 + 1.8 * pair.lossFactor)
            let share = hit.solidWork / hit.dissipatedWork
            let e = min(1e8, hit.impactEnergy * share)
            let force = min(hit.peakForce, 1e10)
            let radiation = sqrt(force / (force + 85))
            strike = Float(0.47 * transmission * radiation * sqrt(e / (1 + 0.18 * e)))
            contactFrames = max(3, Int(min(0.12, hit.duration) * Self.rate + 0.5))
            let angle = Float.pi / Float(contactFrames)
            area = sinf(angle * 0.5)
            pulse = V2(area, cosf(angle * 0.5))
            rotation = V2(sinf(angle), cosf(angle))
            let texture = pair.roughness / (pair.roughness + 0.0003)
            grain = Float(0.16 + 0.84 * texture)
            // A solver row carries one tick of friction work. A distributed
            // contact instead transfers pressure over its measured sweep.
            if let travel = hit.sweepSeconds, travel > 0 {
                sweep = Int(min(0.25, travel) * Self.rate)
                scrapeFrames = max(800, sweep + 3 * contactFrames)
            }
            let work = min(1e8, (hit.frictionWork + hit.rollingWork) * share)
            let energy = sqrt(work / (0.12 + work)) * sqrt(800 / Double(scrapeFrames))
            scrape = Float(0.19 * transmission * (0.35 + texture) * energy)
            let corr = max(0.00035, 4 * pair.roughness)
            let rate = (max(hit.tangentSpeed, hit.rollingSpeed) + 0.28 * hit.closingSpeed) / corr
            cutoff = Float(1 - exp(-2 * Double.pi * min(12_000, 180 + rate) / Self.rate))
            end = max(contactFrames + 400, scrapeFrames + 200)
            var power = 0.0
            addModes(hit.a, first: 0, hit: hit, normalization: &power)
            addModes(hit.b, first: 8, hit: hit, normalization: &power)
            weights /= Float(max(1, sqrt(power)))
        }
        water = ContactWater(hit, seed: seed)
        end = max(end, water?.end ?? 0)
        peak = strike + scrape + (water?.peak ?? 0)
    }

    /// Pressure drives only the receiving member. The liquid's own
    /// turbulence and entrained air are already rendered by FluidMixer.
    init(_ load: LiquidResonance, air: WorldPhysics, seed: UInt64) {
        noise = SoundNoise(seed: seed)
        let power = load.modes.reduce(0.0) { $0 + $1.participation * $1.participation }
        // A small calibrated fraction of blocked work becomes coherent
        // vibration. Radiation and internal losses come from the same
        // modes as a solid strike. Apply the finite front's bandwidth.
        let energy = 0.000024 * load.structuralWork / max(1, power)
        let pressure = sqrt(2 * air.airDensity * air.soundSpeed * energy / .pi)
        for (i, mode) in load.modes.enumerated() {
            let omega = 2 * Double.pi * mode.frequencyHz
            let gain = pressure * mode.participation * sqrt(mode.radiationRate) / hypot(1, omega * load.riseSeconds)
            let decay = exp(-mode.decayRate / Self.rate)
            poleX[i] = Float(cos(omega / Self.rate) * decay)
            poleY[i] = Float(sin(omega / Self.rate) * decay)
            weights[i] = Float(gain)
            end = max(end, 800 + Int(min(Self.maximumTailSeconds, 9 / mode.decayRate) * Self.rate))
        }
        // A resolved front gives a short impulse. The remaining pressure
        // fluctuates through the step. Uniform white excitation has E[x²]=1/3.
        let scattered = Float(0.28 + 0.5 * load.input.exposure)
        pressureFront = sqrtf(1 - scattered)
        pressureRate = Float(-expm1(-1 / (Self.rate * load.spreadSeconds)))
        end = max(end, 800 + Int(9 / pressureRate))
        peak = weights.sum()
    }

    private mutating func addModes(_ body: ContactRadiator, first: Int, hit: ContactExcitation,
                                  normalization: inout Double) {
        let air = WorldPhysics(airTemperature: hit.airTemperature ?? 20, airPressure: hit.airPressure)
        let impedance = air.airDensity * air.soundSpeed
        hit.visitModes(body) { k, mode in
            let angle = 2 * Double.pi * mode.frequencyHz / Self.rate
            let decay = exp(-mode.decayRate / Self.rate)
            poleX[first+k] = Float(cos(angle) * decay)
            poleY[first+k] = Float(sin(angle) * decay)
            normalization += mode.participation * mode.participation
            // Pressure at one metre for a mode losing 2γE joules per
            // second into free space. Only a small part of a collision's
            // dissipated work reaches coherent flexure.
            let pressure = sqrt(impedance * mode.radiationRate / .pi)
            weights[first+k] = Float(0.21 * mode.participation * pressure)
            let tail = min(Self.maximumTailSeconds, 9 / mode.decayRate)
            end = max(end, max(scrapeFrames, contactFrames) + Int(tail * Self.rate))
        }
    }

    /// Consecutive solver intervals drive the same vibrating structure.
    /// Keep its phase and the current surface noise, while admitting only
    /// the next interval's measured input work.
    mutating func continueMotion(from prior: Self, swapping: Bool) {
        real = swapping ? Bank(lowHalf: prior.real.highHalf, highHalf: prior.real.lowHalf) : prior.real
        imag = swapping ? Bank(lowHalf: prior.imag.highHalf, highHalf: prior.imag.lowHalf) : prior.imag
        low = prior.low
        slow = prior.slow
        noise = prior.noise
        friction = prior.friction
        if pressureRate > 0, prior.pressureRate > 0 {
            // A continuous stream has no second onset. A gap restores
            // the initial pressure kick as the preceding load drains.
            let unloaded = Float(max(0, prior.age - 800)) * prior.pressureRate
            pressureFront *= -expm1f(-unloaded)
            pressurePower = prior.pressurePower
        }
        if let old = prior.water {
            water?.pressure = old.pressure
            water?.envelope = old.envelope
        }
    }

    /// One mono sample at 48 kHz. Pan, propagation and room are host concerns.
    public mutating func sample() -> Float {
        guard age < end else { return 0 }
        let white = noise.stereo()
        low += cutoff * (white.x - low)
        slow += 0.018 * (low - slow)
        var excitation: Float = 0, direct: Float = 0
        if age < contactFrames && strike > 0 {
            let p = pulse.x * strike
            // Midpoint samples with exact unit sum over the pulse.
            excitation = p * area
            direct = p * (0.24 * pulse.y + grain * 0.68 * (low - slow))
            pulse = V2(pulse.x * rotation.y + pulse.y * rotation.x,
                       pulse.y * rotation.y - pulse.x * rotation.x)
        }
        if scrape > 0 {
            if sweep > 0 {
                let t = min(1, Float(age) / Float(scrapeFrames))
                let progress = Float(age - sweep) / Float(max(1, scrapeFrames - sweep))
                friction = scrape * 4 * t * (1 - t) * (0.45 + 1.35 * max(0, 1 - progress * progress))
            } else {
                friction += ((age < scrapeFrames ? scrape : 0) - friction) * 0.024
            }
            let grain = (low - slow) * friction
            excitation += grain * 0.16
            direct += grain
        }
        let previous = real
        var drive = weights * excitation
        if pressureRate > 0 {
            // Smooth squared pressure, not a copy of the output signal.
            // The integral is unchanged when the load spans block edges.
            let variance: Float = age < 800 ? (1 - pressureFront*pressureFront) * (3.0 / 800) : 0
            pressurePower += (weights * weights * variance - pressurePower) * pressureRate
            drive = pressurePower.squareRoot() * white.x
            if age == 0 { drive += weights * pressureFront }
        }
        real = previous * poleX - imag * poleY + drive
        imag = previous * poleY + imag * poleX
        let signal = direct + imag.sum() + (water?.sample(age: age) ?? 0)
        age += 1
        return signal * min(1, Float(end - age) / 96)
    }
}
