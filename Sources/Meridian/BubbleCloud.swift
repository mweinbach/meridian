import Foundation

/// A group of splashes starts together, then small impacts drain away.
/// A Poisson arrival probability p and decay 1-p give an expected
/// envelope of one at any packet rate. The short attack avoids clicks.
struct SplashEnvelope: Sendable {
    private var energy: Float = 1, envelope: Float = 1

    mutating func sample(rate: Float, noise: inout SoundNoise) -> Float {
        let chance = rate / 48_000
        let u = noise.stereo()
        energy -= chance * energy
        if 0.5 * (u.x + 1) < chance { energy += 1 + 0.62 * u.y }
        envelope += (energy - envelope) * 0.013
        return 0.62 + 0.345 * min(3.8, envelope)
    }
}

/// The resolved tail of an entrained population. Above the Hinze scale
/// the measured number spectrum falls as r^(-10/3). Weighting by projected
/// area gives an inverse CDF linear in r^(-1/3).
struct BubbleSpectrum: Sendable {
    let density, pressure, tension, rate: Float
    let pocketRadius, packetRate: Float
    let dynamicViscosity: Float?
    private let low, span: Float

    init(_ flow: FluidRadiation) {
        density = Float(flow.density)
        pressure = Float(flow.pressure)
        tension = Float(flow.surfaceTension)
        dynamicViscosity = flow.dynamicViscosity.map(Float.init)
        let r = Float(flow.radius)
        low = 1 / cbrtf(0.78 * r)
        span = 1 / cbrtf(min(0.015, 16 * r)) - low
        // Bound the number of audible pockets instead of turning all
        // entrained volume into a continuous stream of identical clicks.
        let volume = 4 * Double.pi * flow.radius * flow.radius * flow.radius / 3
        let gas = min(1000, flow.volumeRate * flow.airFraction)
        let active = sqrt(gas / (gas + 0.08))
        rate = Float(min(155 + 400 * active, gas / volume))
        // A breaking front traps groups of small bubbles. Estimate the
        // length of a coherent pocket from the volume per resolved burst.
        // Its collective resonance is lower than the breakup-scale tone.
        let length = min(0.09, cbrt(gas / max(1, Double(rate))))
        pocketRadius = Float(min(0.009, max(0.0015, 0.72 * sqrt(flow.radius * length))))
        packetRate = Float(9 + 19 * active + min(18, 0.6 * flow.speed / max(0.012, flow.head)))
    }

    func radius(_ uniform: Float) -> Float {
        let r = 1 / (low + span * uniform)
        return r * r * r
    }
}

/// Small pressure pulses from a cloud of entrained gas. Each slot is the
/// complex pole of one dissipative, linearized bubble in liquid. Fixed-size
/// banks avoid allocating, sorting or evaluating trig on every audio frame.
struct BubbleCloud: Sendable {
    private typealias Bank = SIMD16<Float>
    private var real = Bank.zero, imaginary = Bank.zero
    private var decayCos = Bank.zero, decaySin = Bank.zero
    private var glide = Bank.zero, settling = Bank.zero
    private var side = Bank.zero
    private var next = 0, remaining = 0
    private var random: SoundNoise

    init(seed: UInt64) { random = SoundNoise(seed: seed) }

    /// Minnaert resonance with the optional Laplace pressure correction.
    /// Radius is in metres, absolute pressure in Pa and density in kg/m³.
    static func frequency(radius: Float, pressure: Float, density: Float, surfaceTension: Float = 0) -> Float {
        guard radius > 0, pressure > 0, density > 0, surfaceTension >= 0 else { return 0 }
        let stiffness = 4.2 * pressure + 6.4 * surfaceTension / radius
        return sqrtf(stiffness / density) / (2 * Float.pi * radius)
    }

    mutating func excite(radius: Float, pressure: Float, density: Float, gain: Float,
                         surfaceTension: Float = 0, dynamicViscosity: Float? = nil) {
        inject(radius: radius, pressure: pressure, density: density, gain: gain,
               surfaceTension: surfaceTension, dynamicViscosity: dynamicViscosity, rate: 0)
    }

    private mutating func inject(radius: Float, pressure: Float, density: Float, gain: Float,
                                 surfaceTension: Float, dynamicViscosity: Float?, rate: Float,
                                 pocket: Bool = false) {
        let f = Self.frequency(radius: radius, pressure: pressure, density: density, surfaceTension: surfaceTension)
        guard (40...18_000).contains(f), gain > 0, gain.isFinite else { return }
        let omega = 2 * Float.pi * f
        // Linearized radial dynamics. The viscous decay rate is 2ν/R².
        // Do not create a ringing pole for an overdamped pressure pulse.
        // Unconfigured media preserve the original water calibration.
        let randomPair = random.stereo()
        var radiationAndHeat = omega * (omega * radius / 1480 + 0.029 + 0.008 * randomPair.x) * 0.5
        if pocket { radiationAndHeat += omega * (0.046 + 0.02 * randomPair.y) + 27 }
        let waterDamping = radiationAndHeat + 0.002 / (density * radius * radius)
        let liquidDamping = dynamicViscosity.map { radiationAndHeat + 2 * $0 / (density * radius * radius) } ?? waterDamping
        guard liquidDamping > 0, liquidDamping < omega else { return }
        // A moving cloud loses phase coherence faster than a single
        // bubble. This broadens the line without changing its frequency.
        let broadening: Float = rate > 0 ? omega * (pocket ? 0.033 : 0.046) : 0
        let damping = liquidDamping + broadening
        let angle = (dynamicViscosity == nil ? omega : sqrtf(omega * omega - liquidDamping * liquidDamping)) / 48_000
        let decay = expf(-damping / 48_000)
        // For a Poisson stream of damped pressure pulses, expected
        // mean-square pressure is approximately rate * A² / (4 beta).
        // Recover part of the shorter packet's energy at onset, without
        // compensating for extra viscous losses or creating a sharp click.
        let reference = min(liquidDamping, waterDamping) + 0.45 * broadening
        let level = rate > 0 ? min(1.25, gain * sqrtf(4 * reference / rate)) : gain
        real[next] = randomPair.y < 0 ? -level : level
        imaginary[next] = 0
        decayCos[next] = decay * cosf(angle)
        decaySin[next] = decay * sinf(angle)
        if rate > 0 {
            // Distribute a small, finite pitch rise over the decaying pulse.
            // Geometric increments sum to at most the chosen fraction
            // of the original angular frequency, even during a long tail.
            let rise: Float = 0.04 + randomPair.x * 0.03
            glide[next] = min(0.00012, angle * (1 - decay) * rise)
            settling[next] = decay
            side[next] = random.stereo().x
        } else {
            glide[next] = 0
            side[next] = 0
        }
        next = (next + 1) & 15
        remaining = max(remaining, Int(ceilf(12 * 48_000 / damping)))
    }

    /// First component is the common pressure, second is the lateral
    /// moment of sources spread across the moving surface.
    mutating func field(_ spectrum: BubbleSpectrum?, rms: Float) -> V2 {
        if let spectrum, spectrum.rate > 0 {
            let u = 0.5 * (random.stereo() + 1)
            if u.x * 48_000 < spectrum.rate {
                let v = random.stereo()
                let pocket = v.x < 0.68
                let r = pocket ? spectrum.pocketRadius * exp2f(2.8 * u.y - 1.2) : spectrum.radius(u.y)
                let strength = (1 + 0.51 * v.y) * (pocket ? 1.05 : 0.62)
                inject(radius: r, pressure: spectrum.pressure, density: spectrum.density,
                       gain: rms * strength, surfaceTension: spectrum.tension,
                       dynamicViscosity: spectrum.dynamicViscosity, rate: spectrum.rate, pocket: pocket)
            }
        }
        guard remaining > 0 else { return .zero }
        let pressure = sample()
        // Below 0.00012 radians, cosine rounds to one in Float.
        let prior = decayCos
        decayCos -= decaySin * glide
        decaySin += prior * glide
        glide *= settling
        return V2(pressure, (imaginary * side).sum())
    }

    mutating func sample() -> Float {
        guard remaining > 0 else { return 0 }
        let a = real
        real = a * decayCos - imaginary * decaySin
        imaginary = a * decaySin + imaginary * decayCos
        remaining -= 1
        if remaining == 0 { real = .zero; imaginary = .zero }
        return imaginary.sum()
    }
}
