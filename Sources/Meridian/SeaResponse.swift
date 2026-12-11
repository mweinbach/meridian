import Foundation

private extension Ocean {
    /// Unit-width swells and finite breaking sheets use the same transfer
    /// as a channel. Here Q is width × depth × incident speed.
    func bubbles(at point: D3, speed: Float, depth: Float, width: Float, exposure: Float,
                 in physics: WorldPhysics) -> BubbleSpectrum? {
        guard depth > 0, speed > 0, gravity > 0 else { return nil }
        let volume = Double(depth * speed * width)
        let power = 0.5 * Double(waterDensity * speed * speed) * volume
        return FluidRadiation(point: point, power: power, volumeRate: volume, head: Double(depth * 0.5),
                              density: Double(waterDensity), gravity: Double(gravity),
                              surfaceTension: tension, lengthScale: Double(depth), exposure: Double(exposure),
                              airPressure: physics.airPressure, dynamicViscosity: physics.dynamicViscosity)
            .map(BubbleSpectrum.init)
    }
}

/// The nearby moving surface. Even a swell without wind or an authored
/// breaker follows its own orbital velocity and crest instead of a loop.
struct SurfaceWash: Sendable {
    let level: Float
    let lapping: BubbleSpectrum?
    let plunge: Float

    init?(_ ocean: Ocean?, camera: Camera, game: Game) {
        guard let ocean, ocean.swellHeight > 0 else { return nil }
        let flow = ocean.sample(x: camera.position.x, z: camera.position.z, seconds: Double(game.tick) * Game.timeStep,
                                beds: game.breakerBeds)
        let speed = length(flow.velocity)
        let agitation = saturate(speed / 0.21 + flow.crest)
        level = 0.43 * agitation + 0.29 * min(2, speed) + 0.24 * flow.crest
        let depth = min(0.16 * ocean.swellHeight, speed * speed / max(0.001, 2 * ocean.gravity))
        plunge = saturate(-flow.velocity.y / max(0.01, speed))
        lapping = ocean.bubbles(at: camera.position, speed: speed, depth: depth, width: 1,
                                exposure: min(1, 0.19 + flow.crest + 0.56 * plunge), in: game.physics)
    }
}

/// Sampled at the simulation rate. The audio callback receives no mesh,
/// scene graph or camera references, even for a moving breaker front.
struct SeaResponse: Sendable {
    var impact = V2.zero
    var collapse = V2.zero
    var bubbleShare = V2.zero
    var spectrum: BubbleSpectrum?
    var front: BubbleSpectrum?

    init?(_ ocean: Ocean?, camera: Camera, game: Game,
          observe: ((Int, FluidRadiation) -> Void)? = nil) {
        guard let ocean, ocean.hasCoastalSurface else { return nil }
        guard let breakers = ocean.drivenBreakers, !breakers.isEmpty else { return }
        // Wave particle speed scales as √g. The square root of kinetic
        // power carries the corresponding density factor into pressure.
        let scale = min(2, ocean.waveRate * sqrtf(ocean.waterDensity / 1000))
        let receiver = game.soundMedium(at: camera.position)
        let listenerSpeed = Float(receiver.speed)
        var dominant: Float = 0, frontPower: Float = 0
        for (slot, crest) in breakers.enumerated() {
            let h = crest.height
            let span = crest.width
            let duration = crest.duration
            // A ballistic round trip plus a short overtopping delay.
            let flight = 2 * sqrtf(2 * h / ocean.gravity) + 0.115 * duration * h
            // Treat the breaker as an extended source. Near the crest
            // either ear hears part of the front, even when hard-panned.
            let point = D3(crest.center.x, ocean.level + Double(h) * 0.5, crest.center.y)
            let distance = length(V3(point - camera.position))
            let reference = min(9, max(2, 1.7 * span))
            let limit = reference * 8
            let age = crest.age(at: game.tick) - distance / listenerSpeed
            guard distance < limit, age >= -duration, age < flight + 4 else { continue }
            func pressure(at source: D3) -> V2 {
                let delta = V3(source - camera.position), r = length(delta)
                let pan = 0.97 * dot(camera.right, delta) / max(0.25, hypotf(r, span))
                var gain = V2(1 - pan, 1 + pan).squareRoot() * (reference / max(reference, r))
                gain *= 1 - softwareSmooth(limit * 0.78, limit, r)
                let path = game.acousticPath(from: camera.position, to: source, clearance: 0.1,
                                             includeReflections: false, atInterface: true)
                if path.barriers > 0 { gain *= Float(pow(10, -path.loss250Hz / 20)) }
                return gain
            }
            let gain = pressure(at: point) * scale
            // The low impulse arrives first. Aerated water peaks as the
            // sheet falls back and decays more slowly while it drains.
            let strike = softwareSmooth(-0.53 * duration, 0.14 * duration, age)
                * exp2f(-max(0, age - 0.14 * duration) / (0.26 * duration))
            let spray = softwareSmooth(-duration, flight, age)
                * exp2f(-max(0, age - flight - 0.34) / 0.55)
            let size = min(1.4, h / 1.75)
            // A broad receiving shelf spreads the same wave over time.
            // The low strike remains at the front. The later impact and
            // hiss follow the moving center of the admitted water power.
            var intercepted: Float = 0
            // Audio previews can reach the front before any visual sample,
            // including a driven breaker over an otherwise flat sea.
            if let bed = game.breakerBeds[slot], !bed.deposits.isEmpty {
                let audio = bed.acoustic ?? BreakerAcoustics(bed)
                if bed.acoustic == nil { game.cachedBreakerBeds?[slot]?.acoustic = audio }
                intercepted = audio.intercepted
                // The resolved grid publishes actual wet work and landings
                // separately. Its estimated first drop must not play too.
                if !game.resolvesShore(bed), let sheet = audio.sample(age: age) {
                    let source = bed.origin + D3(sheet.center)
                    let local = pressure(at: source)
                    // At the reference distance 5 kW of turbulent flow
                    // drives one unit of combined pressure and spray power.
                    let energy = local * local * (sheet.power / 5000)
                    // A falling sheet spreads more of its work over
                    // small splash events than the first compact strike.
                    let foamFraction = 0.45 + 0.34 * sheet.returnFraction
                    impact += energy * (1 - foamFraction)
                    collapse += energy * foamFraction
                    if let radiation = FluidRadiation(point: source, power: Double(sheet.power),
                            volumeRate: Double(sheet.volumeRate), head: Double(sheet.head),
                            density: Double(ocean.waterDensity), gravity: Double(ocean.gravity),
                            surfaceTension: ocean.tension, lengthScale: Double(bed.cell), exposure: 1,
                            airPressure: game.physics.airPressure, dynamicViscosity: game.physics.dynamicViscosity) {
                        observe?(slot, radiation)
                        // Resolve a bounded part of the existing foam
                        // energy. Simultaneous distant lanes share the
                        // radius distribution of the strongest local fall.
                        let resolved = energy * (foamFraction * 0.16 * Float(radiation.airFraction))
                        bubbleShare += resolved
                        if resolved.sum() > dominant {
                            dominant = resolved.sum()
                            spectrum = BubbleSpectrum(radiation)
                        }
                    }
                }
            }
            let body = gain * (size * sqrtf(size) * strike * (1 - 0.75 * intercepted))
            let fizz = gain * (sqrtf(size) * spray * (1 - 0.5 * intercepted))
            impact += body * body
            collapse += fizz * fizz
            let power = (body * body + fizz * fizz).sum()
            if power > frontPower {
                frontPower = power
                // The falling sheet sets the velocity and discharge of the
                // unimpeded front. Avoid a second emitter for the ledge.
                front = ocean.bubbles(at: point, speed: sqrtf(2 * ocean.gravity * h), depth: min(0.25, 0.14 * h),
                                      width: span, exposure: 1, in: game.physics)
            }
        }
        bubbleShare /= pointwiseMax(collapse, V2(repeating: 1e-12))
        impact = pointwiseMin(impact.squareRoot(), V2(repeating: 1.7))
        collapse = pointwiseMin(collapse.squareRoot(), V2(repeating: 1.7))
        if receiver.isLiquid {
            impact *= 0.68
            collapse *= 0.13
        }
    }
}

extension Game {
    /// Active ledge sources keyed by the authored breaker index. The
    /// phase includes travel to the listener. Power precedes attenuation.
    public func breakerRadiation() -> [Int: FluidRadiation] {
        var active = [Int: FluidRadiation]()
        _ = SeaResponse(currentEnvironment.ocean, camera: viewCamera, game: self) { active[$0] = $1 }
        return active
    }
}

struct BreakerVoice: Sendable {
    private var noise: SoundNoise
    private var pressure = V2.zero, spray = V2.zero
    private var fine = V2.zero, air = V2.zero, body = V2.zero, sub = V2.zero
    private var mist = V2.zero
    private var cloud, surface: BubbleCloud
    private var packets = SplashEnvelope()
    private var eddy = V2.zero, backwash = V2.zero
    private var share = V2.zero

    init(seed: UInt64 = 1) {
        noise = SoundNoise(seed: seed ^ 0x8b539bd4)
        cloud = BubbleCloud(seed: seed ^ 0x216ac103)
        surface = BubbleCloud(seed: seed ^ 0x413c97e9)
    }

    mutating func sample(_ control: SeaResponse) -> V2 {
        if control.impact == .zero && control.collapse == .zero &&
           pressure.sum() + spray.sum() < 0.00001 { return .zero }
        pressure += (control.impact - pressure) * 0.0025
        spray += (control.collapse - spray) * 0.0015
        let packet = packets.sample(rate: control.front?.packetRate ?? 24, noise: &noise)
        let random = noise.stereo()
        let front = 0.37 * random + V2(repeating: 0.5 * random.sum())
        fine += (front - fine) * 0.49
        air += (fine - air) * 0.16
        body += (air - body) * 0.050
        sub += (body - sub) * 0.007
        // Slow water pushed aside by the impact, followed by a more
        // diffuse turbulent sheet. The two have independent envelopes.
        eddy += (front - eddy) * 0.011
        backwash += (eddy - backwash) * 0.0035
        let strike = 0.68 * (body - sub) + 0.11 * (air - body) + 0.67 * (eddy - backwash)
        let foam = 0.365 * (air - body) + 0.05 * (fine - air)
        mist += (foam - mist) * 0.57
        let pulses = surface.field(control.front, rms: 0.047)
        let voices = V2(pulses.x + 0.68 * pulses.y, pulses.x - 0.68 * pulses.y)
        let fold = 0.93 * mist * (0.57 + 0.43 * packet) + 0.30 * voices * packet
        share += (control.bubbleShare - share) * 0.0015
        let splash = cloud.field(control.spectrum, rms: 0.0516)
        let returnFlow = V2(splash.x - splash.y, splash.x + splash.y)
        let froth = fold * (1 - share).squareRoot() + returnFlow * share.squareRoot()
        // Saturate the combined pressure of overlapping fronts smoothly.
        let surge = 1.32 * pressure / (1 + 4.2 * pressure * pressure).squareRoot()
        let white = 1.72 * spray / (1 + 4.6 * spray * spray).squareRoot()
        return strike * surge * (0.69 + 0.31 * packet) + froth * white
    }
}
