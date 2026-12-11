import Foundation

/// Filter coefficients, power partition and bubble population prepared
/// once per source update, outside the per-sample loop.
struct WaterTone: Sendable {
    let spectrum: BubbleSpectrum
    let filters: V4
    let highPass: Float
    let release: SplashRelease
    let scattering: V2

    init(_ flow: FluidRadiation, boundary: PhysicalMaterial? = nil) {
        spectrum = BubbleSpectrum(flow)
        if let boundary {
            // RMS relief spreads the arrival of the pressure front. Include
            // the transit time across the patch in the receiving material.
            // Airborne spray bypasses the wet boundary.
            let radius = cbrt(0.75 * flow.volumeRate * Game.timeStep / .pi)
            let width = hypot(boundary.roughness / flow.speed, radius / boundary.waveSpeed)
            let through = 0.5 * flow.airFraction * (1 - boundary.porosity)
            scattering = V2(Float(-expm1(-1 / (48_000 * width))), Float(1 - through))
        } else { scattering = V2(1,0) }
        // Depth can change by a cell at a time. It controls the duration
        // of a splash, never the pitch of a sweeping noise filter.
        let speed = flow.speed / (flow.speed + 1.15)
        let low = 1 - exp(-2 * .pi * (670 + 530 * speed) / 48_000)
        let high = 1 - exp(-2 * .pi * (88 + 72 * speed) / 48_000)
        highPass = Float(high)
        // Unit RMS for the difference of two one-poles driven by the same
        // uniform noise. Independent bands retain their assigned power as
        // eddy turnover changes, including slow, heavy sluice motion.
        func normalization(_ a: Double, _ b: Double) -> Double {
            let variance = a / (2 - a) + b / (2 - b) - 2 * a * b / (a + b - a * b)
            return sqrt(3 / variance)
        }
        // A compliant or porous boundary reduces the fast pressure
        // component. Reassign that share to bulk flow without changing
        // the total power or retuning the intrinsic bubble resonance.
        let aerated = sqrt(flow.airFraction / (flow.airFraction + 0.055))
        let spray = (0.007 + 0.075 * aerated) * sqrt(flow.coupling)
        let bubbles = 0.57 * aerated
        filters = V4(Float(low), Float(sqrt(1 - spray - bubbles) * normalization(low, high)),
                     Float(sqrt(spray) * normalization(0.38, 0.095)), Float(sqrt(bubbles) / 0.095))
        release = SplashRelease(flow)
    }
}

/// A unit-pressure stereo field. Its common and lateral components
/// collapse to the same mono response at a compact point of contact.
struct WaterPressureField: Sendable {
    private var noise: SoundNoise
    private var bubbles: BubbleCloud
    private var film = V2.zero, spray = V2.zero, bass = V2.zero, hiss = V2.zero
    private var surface = V2.zero
    private var boundary = V2.zero, scattering: V2
    private var bursts = SplashEnvelope()
    private var filters: V4
    private var highPass: Float

    init(_ tone: WaterTone, seed: UInt64) {
        filters = tone.filters
        scattering = tone.scattering
        highPass = tone.highPass
        noise = SoundNoise(seed: seed)
        bubbles = BubbleCloud(seed: seed ^ 0x78dc031d)
    }

    mutating func sample(_ tone: WaterTone, spread: V2) -> V2 {
        filters += (tone.filters - filters) * 0.00036
        highPass += (tone.highPass - highPass) * 0.00036
        let splash = bursts.sample(rate: tone.spectrum.packetRate, noise: &noise)
        let body = noise.stereo(), droplets = noise.stereo()
        film += (body - film) * filters.x
        bass += (body - bass) * highPass
        spray += (droplets - spray) * 0.38
        hiss += (droplets - hiss) * 0.095
        // Water already thrown up can re-enter after the driving force
        // has stopped. The same pressure decay governs its entire tail.
        let froth = bubbles.field(tone.spectrum, rms: 0.095)
        let liquid = (film - bass) * (filters.y * (0.61 + 0.38 * splash))
        let sprayNoise = (spray - hiss) * (filters.z * splash)
        let diffuse = liquid + sprayNoise
        let mid = (diffuse.x + froth.x * (filters.w * splash)) * spread.x
        let side = (diffuse.y + 1.6 * froth.y * (filters.w * splash)) * spread.y
        let field = V2(mid + side, mid - side)
        surface += (field - surface) * 0.53
        if tone.scattering.y > 0 {
            scattering += (tone.scattering - scattering) * 0.002
            boundary += (surface - boundary) * scattering.x
            return surface + (boundary - surface) * scattering.y
        }
        return surface
    }
}

/// Redistribute a fraction of the *existing* source power over time.
/// The airborne and return stages form a distribution of flight times,
/// rather than a second copy of the sound at one fixed delay.
struct SplashRelease: Sendable {
    let fraction, fallRate: Float

    init(_ flow: FluidRadiation) {
        let viscosity = flow.dynamicViscosity ?? WorldPhysics.standardDynamicViscosity
        let inertia = flow.density * flow.speed * flow.radius
        let free = inertia / (inertia + 12 * viscosity)
        fraction = flow.gravity > 0 ? Float(0.56 * flow.airFraction * free) : 0
        // Each leg has mean time v_up/g. The unresolved spray is slower
        // than the incident flow. Bound its stay in the realtime mixer.
        let leg = min(0.095, max(0.009, 0.26 * flow.speed / max(0.001, flow.gravity)))
        fallRate = Float(-expm1(-1 / (48_000 * leg)))
    }
}

struct WaterPressureEnvelope: Sendable {
    static let frontRate: Float = 0.00145
    private var front = V3.zero, airborne = V3.zero, returning = V3.zero
    private var carriedRate: Float = 0

    /// Integrate squared pressure, including the send to the reflection
    /// line. Every withdrawal leaves its reservoir exactly once. A change
    /// in flow rate changes the remaining lifetime without rescaling energy.
    mutating func sample(power: V3, release: SplashRelease, discreteLoads: Bool = false) -> V3 {
        let lift = power * release.fraction
        front += power - lift
        let initial = front * Self.frontRate
        front -= initial
        // A weak dribble following a strike must not pull the whole
        // previous splash out of the air. Mix the flight times using
        // incoming and stored pressure energy, excluding the echo send.
        var rate = release.fallRate
        if discreteLoads {
            let input = lift.x + lift.y
            let held = airborne.x + airborne.y + returning.x + returning.y
            if held <= 0 || carriedRate <= 0 { carriedRate = rate }
            else if input > 0 {
                carriedRate = (held + input) / (held / carriedRate + input / rate)
            }
            rate = carriedRate
        }
        airborne += lift
        let fall = airborne * rate
        airborne -= fall
        returning += fall
        let landed = returning * rate
        returning -= landed
        return (initial + landed).squareRoot()
    }
}

/// Squeezing a finite film through a contact patch drives the same
/// water synthesis as a flowing channel. The material pair has already
/// limited this contribution to the work actually available to the fluid.
struct ContactWater: Sendable {
    let tone: WaterTone
    let peak: Float
    let duration, end: Int
    let continuous: Bool
    var pressure: WaterPressureField
    var envelope = WaterPressureEnvelope()
    var level: Float = 0

    init?(_ hit: ContactExcitation, seed: UInt64) {
        let work = hit.waterWork, speed = hit.waterVelocity.norm
        guard work > 0, speed > 0, hit.waterDensity > 0 else { return nil }
        let radius = hit.effectiveRadius
        let area = Double.pi * radius * radius
        let film = hit.displacedWaterMass / (hit.waterDensity * area)
        let depth = max(0.00001, hit.waterDepth, film)
        let drain = sqrt(2 * depth / max(0.01, hit.gravity))
        continuous = hit.sustainedMotion
        // A sliding patch reports one tick of work. A moving pressure
        // footprint can still be squeezing after the first part drains.
        let passage = max(hit.sweepSeconds ?? 0, min(drain, 2 * radius / speed))
        let seconds = continuous ? Game.timeStep : min(0.18, max(0.012, passage))
        // Invert the measured kinetic work for the participating volume.
        // A fully submerged patch has no free surface to entrain fresh gas.
        let power = work / seconds
        let volumeRate = 2 * power / (hit.waterDensity * speed * speed)
        let exposure = max(0, 1 - depth / (2 * radius))
        guard let flow = FluidRadiation(point: .zero, power: power, volumeRate: volumeRate,
                                       head: depth, density: hit.waterDensity, gravity: hit.gravity,
                                       surfaceTension: hit.surfaceTension, lengthScale: min(radius, depth),
                                       exposure: exposure, coupling: min(1, hit.pair.transmission),
                                       airPressure: hit.airPressure, dynamicViscosity: hit.dynamicViscosity) else { return nil }
        tone = WaterTone(flow)
        pressure = WaterPressureField(tone, seed: seed ^ 0x6a09e667)
        // Normalize the drive over its duration. A longer release of the
        // same kinetic work changes shape without increasing total power.
        peak = Float(0.034 * sqrt(0.06 / seconds * work / (0.025 + work)))
        duration = Int(seconds * 48_000)
        let rate = tone.release.fraction > 0 ? min(WaterPressureEnvelope.frontRate, tone.release.fallRate)
                                             : WaterPressureEnvelope.frontRate
        end = duration + Int(12 / rate)
    }

    mutating func sample(age: Int) -> Float {
        guard age < end else { level = 0; return 0 }
        // A single patch widens and empties. A continuing slip supplies
        // constant power within its tick to avoid a 60 Hz pulse train.
        // Both drive shapes have unit integral over the contact.
        let t = min(1, (Float(age) + 0.5) / Float(duration))
        let drive = continuous ? (age < duration ? Float(1) : 0) : 12 * t * (1 - t) * (1 - t)
        let power = drive * peak * peak
        level = envelope.sample(power: V3(power, 0, 0), release: tone.release).x
        return level * pressure.sample(tone, spread: V2(1,0)).x * min(1, Float(end - age) / 96)
    }
}
