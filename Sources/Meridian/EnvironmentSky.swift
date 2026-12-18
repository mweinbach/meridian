import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// The background of a generated environment before stars, discs, clouds
/// and lights: a sky model, a studio backdrop, or black.
struct EnvironmentBackground: Sendable {
    private enum Source: Sendable {
        case black
        case physical(PhysicalSky)
        case engine(sun: V3, light: V3)
        case gradient(zenith: V3, horizon: V3, nadir: V3, exponent: Float)
        case backdrop(top: V3, bottom: V3, center: Float, spread: Float)
    }
    private let source: Source
    private let gain: Float
    /// Sunlight reaching the ground through the atmosphere, physical sky only.
    let transmittedSun: V3?

    /// The engine's default sun colour, which also colours its procedural sky.
    static let engineSun = V3(5.8, 4.4, 3.0)

    init(_ recipe: EnvironmentRecipe, sunLight: V3?) {
        if let backdrop = recipe.backdrop {
            source = .backdrop(top: backdrop.top ?? V3(0.6, 0.6, 0.62), bottom: backdrop.bottom ?? V3(0.08, 0.08, 0.085),
                               center: (backdrop.elevation ?? 10) * .pi / 180, spread: (backdrop.spread ?? 40) * .pi / 180)
            gain = 1
            transmittedSun = nil
            return
        }
        guard let sky = recipe.sky else {
            source = .black
            gain = 1
            transmittedSun = nil
            return
        }
        gain = sky.intensity ?? 1
        let sun = recipe.sunDirection ?? V3(0, 1, 0)
        switch sky.model ?? .physical {
        case .physical:
            let model = PhysicalSky(sun: sun, turbidity: sky.turbidity ?? 2.5, albedo: sky.groundAlbedo ?? 0.3)
            source = .physical(model)
            transmittedSun = model.direct * gain
        case .engine:
            source = .engine(sun: sun, light: sunLight ?? Self.engineSun)
            transmittedSun = nil
        case .gradient:
            source = .gradient(zenith: sky.zenith ?? V3(0.12, 0.26, 0.62), horizon: sky.horizon ?? V3(0.7, 0.8, 0.92),
                               nadir: sky.nadir ?? V3(0.16, 0.15, 0.14), exponent: sky.exponent ?? 0.5)
            transmittedSun = nil
        }
    }

    /// Whether the lower hemisphere is the ground of a sky, rather than the
    /// sky's own colour or a backdrop that continues below the horizon.
    var hasImplicitGround: Bool {
        switch source {
        case .physical, .engine: true
        default: false
        }
    }

    func radiance(_ d: V3) -> V3 {
        switch source {
        case .black: return .zero
        case .physical(let sky): return sky.radiance(d) * gain
        case .engine(let sun, let light):
            let ray = V3(d.x, max(0, d.y), d.z)
            return SoftwareLighting.clearSky(ray, mu: saturate(dot(ray, sun)), sun: light,
                                             day: softwareSmooth(0, 0.40, sun.y), disc: 0) * gain
        case .gradient(let zenith, let horizon, let nadir, let exponent):
            let t = powf(abs(d.y), exponent)
            return (d.y >= 0 ? mix(horizon, zenith, t) : mix(horizon, nadir, t)) * gain
        case .backdrop(let top, let bottom, let center, let spread):
            let elevation = asinf(max(-1, min(1, d.y)))
            let t = saturate((elevation - (center - spread / 2)) / spread)
            return mix(bottom, top, t * t * (3 - 2 * t))
        }
    }
}

/// Single scattering of sunlight in a clear spherical atmosphere of air,
/// aerosol and ozone, with an approximate second order from the sky and the
/// lit ground. The sky is symmetric about the sun's vertical plane, so one
/// table of elevation and azimuth from the sun covers every direction.
struct PhysicalSky: Sendable {
    private static let planet = 6_360_000.0, top = 6_420_000.0, eye = 2.0
    private static let rayleigh = SIMD3<Double>(5.802e-6, 13.558e-6, 33.1e-6)
    private static let ozone = SIMD3<Double>(0.650e-6, 1.881e-6, 0.085e-6)
    /// Sunlight above the atmosphere, in the units of environment.sunColor.
    static let extraterrestrial = SIMD3<Double>(EnvironmentColor.blackbody(5778)) * 5.6
    private static let rows = 129, columns = 97

    private let table: [V3]
    private let sun: V3
    private let sunAzimuth: Float
    /// Sunlight at the ground after the atmosphere, for a surface facing the sun.
    let direct: V3

    init(sun: V3, turbidity: Float, albedo: Float) {
        self.sun = sun
        sunAzimuth = atan2f(sun.x, -sun.z)
        let t = Double(turbidity)
        let mie = 1.5e-6 * t * t
        let elevation = Double(asinf(max(-1, min(1, sun.y))))
        let s = SIMD3<Double>(0, sin(elevation), -cos(elevation))
        let origin = SIMD3<Double>(0, Self.planet + Self.eye, 0)
        let atmosphere = Atmosphere(mie: mie)
        let sunAtEye = atmosphere.transmittance(origin, s)
        direct = V3(Self.extraterrestrial * sunAtEye)
        // Light the ground under the eye receives from the sun, for the bounce.
        let groundLight = sunAtEye * max(0, s.y) * Double(albedo) / .pi
        let columns = Self.columns
        table = [V3](unsafeUninitializedCapacity: Self.rows * columns) { buffer, count in
            // Rows are disjoint, and every entry depends only on its own direction.
            nonisolated(unsafe) let output = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: Self.rows) { row in
                let u = Double(row) / Double(Self.rows - 1)
                let e = u * u * .pi / 2
                for column in 0..<columns {
                    let a = Double(column) / Double(columns - 1) * .pi
                    let v = SIMD3<Double>(sin(a) * cos(e), sin(e), -cos(a) * cos(e))
                    let light = atmosphere.inscatter(origin, v, sun: s, ground: groundLight)
                    output.advanced(by: row * columns + column).initialize(to: V3(light * Self.extraterrestrial))
                }
            }
            count = Self.rows * columns
        }
    }

    func radiance(_ d: V3) -> V3 {
        let y = max(0, min(1, d.y))
        let row = (asinf(y) / (.pi / 2)).squareRoot() * Float(Self.rows - 1)
        var a = atan2f(d.x, -d.z) - sunAzimuth
        a = abs(remainderf(a, 2 * .pi))
        let column = a / .pi * Float(Self.columns - 1)
        let r0 = min(Self.rows - 2, Int(row)), c0 = min(Self.columns - 2, Int(column))
        let fr = row - Float(r0), fc = column - Float(c0)
        let i = r0 * Self.columns + c0
        let top = mix(table[i], table[i + 1], fc), bottom = mix(table[i + Self.columns], table[i + Self.columns + 1], fc)
        return mix(top, bottom, fr)
    }

    private struct Atmosphere {
        let mie: Double

        private func extinction(_ height: Double) -> SIMD3<Double> {
            let ozoneDensity = max(0, 1 - abs(height - 25_000) / 15_000)
            return PhysicalSky.rayleigh * exp(-height / 8000) + SIMD3(repeating: mie / 0.9 * exp(-height / 1200))
                + PhysicalSky.ozone * ozoneDensity
        }

        /// Distance along a ray to a sphere of `radius` about the planet's centre.
        private func distance(_ p: SIMD3<Double>, _ d: SIMD3<Double>, _ radius: Double) -> Double? {
            let b = (p * d).sum(), c = (p * p).sum() - radius * radius
            let disc = b * b - c
            guard disc >= 0 else { return nil }
            let root = disc.squareRoot()
            if -b - root > 0 { return -b - root }
            return -b + root > 0 ? -b + root : nil
        }

        private func groundHit(_ p: SIMD3<Double>, _ d: SIMD3<Double>) -> Double? {
            let b = (p * d).sum(), c = (p * p).sum() - PhysicalSky.planet * PhysicalSky.planet
            let disc = b * b - c
            guard disc >= 0, -b - disc.squareRoot() > 0 else { return nil }
            return -b - disc.squareRoot()
        }

        func transmittance(_ p: SIMD3<Double>, _ d: SIMD3<Double>) -> SIMD3<Double> {
            if groundHit(p, d) != nil { return .zero }
            let length = distance(p, d, PhysicalSky.top) ?? 0
            let steps = 16
            var depth = SIMD3<Double>.zero
            for i in 0..<steps {
                let a = Double(i) / Double(steps), b = Double(i + 1) / Double(steps)
                let t = length * (a * a + b * b) / 2, dt = length * (b * b - a * a)
                let q = p + d * t
                depth += extinction(((q * q).sum()).squareRoot() - PhysicalSky.planet) * dt
            }
            return SIMD3(exp(-depth.x), exp(-depth.y), exp(-depth.z))
        }

        /// Light scattered toward the eye along `v` per unit of sunlight.
        func inscatter(_ p: SIMD3<Double>, _ v: SIMD3<Double>, sun s: SIMD3<Double>,
                       ground: SIMD3<Double>) -> SIMD3<Double> {
            let length = groundHit(p, v) ?? distance(p, v, PhysicalSky.top) ?? 0
            let mu = (v * s).sum()
            let phaseR = 3 / (16 * Double.pi) * (1 + mu * mu)
            let g = 0.8, g2 = g * g
            let phaseM = 3 / (8 * Double.pi) * (1 - g2) * (1 + mu * mu)
                / ((2 + g2) * pow(1 + g2 - 2 * g * mu, 1.5))
            let steps = 40
            var depth = SIMD3<Double>.zero, light = SIMD3<Double>.zero
            for i in 0..<steps {
                let a = Double(i) / Double(steps), b = Double(i + 1) / Double(steps)
                let t = length * (a * a + b * b) / 2, dt = length * (b * b - a * a)
                let q = p + v * t
                let height = ((q * q).sum()).squareRoot() - PhysicalSky.planet
                let air = PhysicalSky.rayleigh * exp(-height / 8000)
                let haze = mie * exp(-height / 1200)
                let step = extinction(height) * dt
                depth += step * 0.5
                let view = SIMD3(exp(-depth.x), exp(-depth.y), exp(-depth.z))
                let up = q / ((q * q).sum()).squareRoot()
                let sunlight = transmittance(q, s)
                // Second order: light scattered once elsewhere in the sky
                // reaches this point from all around, and the lit ground
                // glows from below. Both scatter evenly in every direction.
                let around = sunlight * (0.9 * max(0.05, (up * s).sum() + 0.15)) / (4 * .pi)
                let source = (air * phaseR + SIMD3(repeating: haze * phaseM)) * sunlight
                    + (air + SIMD3(repeating: haze)) * (around + ground * 0.5)
                light += view * source * dt
                depth += step * 0.5
            }
            return light
        }
    }
}
