import Foundation

extension Ocean {
    /// Breaking waves use the same shore and optical passes in a lull.
    public var hasCoastalSurface: Bool {
        volume != nil || hasReceivers || (windSpeed ?? 0) > 0 || breakers?.isEmpty == false
    }

    /// Zero denotes a lake, one the legacy ocean, and 2+U the coupled
    /// surface, including a calm sea with authored breakers.
    @_spi(MeridianShaders) public var shaderControls: V4 {
        V4(hasCoastalSurface ? 2+(windSpeed ?? 0) : 1,swellHeight,chop,foam)
    }

    func reach(at p: SIMD2<Double>, radius: Float, seconds: Double) -> Float {
        var peak = OceanContact.band(self)
        for wave in drivenBreakers ?? [] {
            if let group = BreakerWave(wave,anchor:p,seconds:seconds,gravity:gravity) {
                peak += group.reach(at:.zero,radius:radius)
            }
        }
        return peak
    }
}

public extension Ocean {
    /// A localized incoming group. The leading edge strikes the nominated
    /// point at firstTick. Travel continues across any geometry it overtops.
    struct Breaker: Codable, Sendable, Equatable {
        public var center: SIMD2<Double>
        public var direction: V2
        public var width, height, duration: Float
        /// Seconds from the start of a locally forming wave to full height
        /// at impact. An omitted value keeps the offshore swell profile.
        public var formation: Float?
        public var shelter: Float
        public var firstTick, interval: Int
        public var seed: UInt32

        public init(center: SIMD2<Double>, direction: V2, width: Float, height: Float,
                    firstTick: Int, duration: Float = 0.92, interval: Int = 0, seed: UInt32 = 1, shelter: Float = 0,
                    formation: Float? = nil) {
            self.center = center
            self.direction = direction
            self.width = width
            self.height = height
            self.firstTick = firstTick
            self.duration = duration
            self.formation = formation
            self.shelter = shelter
            self.interval = interval
            self.seed = seed
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(center: c.decode(SIMD2<Double>.self, forKey: .center),
                          direction: c.decode(V2.self, forKey: .direction),
                          width: c.decode(Float.self, forKey: .width), height: c.decode(Float.self, forKey: .height),
                          firstTick: c.decode(Int.self, forKey: .firstTick),
                          duration: c.decodeIfPresent(Float.self, forKey: .duration) ?? 0.92,
                          interval: c.decodeIfPresent(Int.self, forKey: .interval) ?? 0,
                          seed: c.decodeIfPresent(UInt32.self, forKey: .seed) ?? 1,
                          shelter: c.decodeIfPresent(Float.self, forKey: .shelter) ?? 0,
                          formation: c.decodeIfPresent(Float.self, forKey: .formation))
        }

        public var isValid: Bool {
            let norm = (direction*direction).sum()
            return abs(center.x) <= 1e13 && abs(center.y) <= 1e13 && norm > 1e-12 && norm.isFinite &&
                (0.4...8).contains(width) && (0.1...3.5).contains(height) && (0.25...1.8).contains(duration) &&
                (0.25...2.25).contains(formation ?? 2.25) &&
                (0...1).contains(shelter) && (0...5_184_000).contains(firstTick) &&
                (interval == 0 || (480...5_184_000).contains(interval))
        }

        /// Negative ages are the lead-in to the first (or next) impact.
        public func age(at tick: Int) -> Float {
            let delta = tick - firstTick
            guard interval > 0, delta >= 0 else { return Float(delta) / 60 }
            let phase = delta % interval
            return Float(phase >= interval-135 ? phase-interval : phase) / 60
        }

        var travel: V2 { direction / (direction*direction).sum().squareRoot() }
        var transverse: V2 { let d = travel; return V2(d.y,-d.x) }
        /// Earth reference speed. The live packet scales this by sqrt(g/g₀).
        var speed: Float { (Float(WorldPhysics.standardGravity) * (0.36 + 0.54*height)).squareRoot() }
        var rise: Float { min(0.66*height,0.58+0.15*height) }

        func hasCrestWash(at tick: Int) -> Bool {
            let time = age(at:tick)
            return time > 0 && time < duration+2.35
        }
    }
}

/// Dissipation of ambient swell on a sheltered reef. It does not attenuate
/// the incoming packet. Retain the spatial derivative for the surface normal.
struct BreakerShelter: Sendable {
    let center: V2
    let width, attenuation: Float

    init?(_ wave: Ocean.Breaker, anchor: SIMD2<Double>) {
        guard wave.shelter > 0 else { return nil }
        width = wave.width
        center = V2(wave.center-anchor)+wave.travel*(width*0.53)
        attenuation = wave.shelter
    }

    func at(_ p: V2) -> (amount: Float, gradient: V2) {
        let d = p-center
        let r2 = (d*d).sum()
        if r2 >= 2.56*width*width { return (0,.zero) }
        let r = r2.squareRoot()
        let t = saturate((r/width-0.65)/0.95)
        let slope = attenuation * (6*t*(1-t))/(0.95*width*max(r,0.0001))
        return (attenuation*(1-t*t*(3-2*t)),d*slope)
    }
}

/// Compact, finite wave group. The same analytic spatial derivative is
/// used for the surface normal and for the crest's vertical velocity.
struct BreakerWave: Sendable {
    let source: Ocean.Breaker
    let center, travel, across: V2
    let age, speed, span, gravity: Float
    let shadow: BreakerShadow?

    private var rise: Float { source.rise }
    private var drawdown: Float { min(0.48*rise,0.235) }
    private static let lag: Float = 1.94
    private static let breadth: Float = 1.45

    /// Upper bound over this horizontal triangle and the preceding half
    /// second of spray. Projection extrema occur at its three vertices.
    func crestBound(_ a: V3, _ b: V3, _ c: V3) -> Float {
        let p = V2(a.x,a.z)-center, q = V2(b.x,b.z)-center, r = V2(c.x,c.z)-center
        let s0 = (p*across).sum(), s1 = (q*across).sum(), s2 = (r*across).sum()
        let side = max(0,min(s0,s1,s2),-max(s0,s1,s2))/(0.72*source.width)
        guard side < 1 else { return 0 }
        let u = (p*travel).sum(), v = (q*travel).sum(), w = (r*travel).sum()
        let front = min(u,v,w), back = max(u,v,w)
        // The bend term stays in [-0.006, 0.244] over the crest width.
        let lag = max(0,front-speed*age-0.006*source.height,
                        (age-0.5)*speed-back-0.244*source.height)/span
        guard lag < 1, front < span else { return 0 }
        let acrossGain = 1-side*side*side*side, alongGain = 1-lag*lag
        let damping = 1-softwareSmooth(0,span,front)
        return rise*alongGain*alongGain*acrossGain*acrossGain*damping
    }

    /// Space swept by the group, including the preceding spray window.
    /// A breaker on one skerry must not activate a distant pier.
    func reach(at p: V2, radius: Float, crestOnly: Bool = false) -> Float {
        let d = p-center
        let along = (d*travel).sum()
        let turn = 0.25*source.height
        guard abs((d*across).sum()) <= 0.72*source.width+radius, along <= span+radius,
              along <= age*speed+span+radius+turn else { return 0 }
        let trail = (age-0.51)*speed-radius-turn
        if along >= trail-span { return rise }
        if !crestOnly && along >= trail-span*(Self.lag+Self.breadth) { return drawdown }
        return 0
    }

    init?(_ wave: Ocean.Breaker, anchor: SIMD2<Double>, seconds: Double, shadow: BreakerShadow? = nil,
          gravity: Float = Float(WorldPhysics.standardGravity)) {
        let tick = floor(seconds*60)
        guard abs(tick) < 1e16 else { return nil }
        let t = wave.age(at: Int(tick)) + Float(seconds - tick/60)
        guard t >= -(wave.formation ?? 2.25) && t < wave.duration+3.58 else { return nil }
        source = wave
        self.shadow = shadow
        age = t
        travel = wave.travel
        across = wave.transverse
        center = V2(wave.center-anchor)
        self.gravity = gravity
        speed = wave.speed * sqrtf(gravity / Float(WorldPhysics.standardGravity))
        guard speed > 0 else { return nil }
        span = max(0.54,wave.duration*speed*0.58)
    }

    func evaluate(_ p: V2, history: Float, footprint: Float = 0) -> (h: Float, slope: V2, flow: V3, crest: Float) {
        let d = p-center
        let side = (d*across).sum() / (0.72*source.width)
        let along = (d*travel).sum()
        let t = age-history
        guard abs(side) < 1, along < span else { return (0,.zero,.zero,0) }
        // Keep a broad central face and let the shoulders of the crest
        // reach the shore at slightly different times.
        let bend = 0.18*side*side + 0.064*side
        let u = (along-speed*t+bend*source.height)/span
        guard u < 1, u > -(Self.lag+Self.breadth) else { return (0,.zero,.zero,0) }
        // A broader, shallower trough trails the crest. It uncovers
        // wet edges and gives the draining film room to fall. Keep both
        // ends at zero slope for smooth velocities and contact normals.
        let tail = (u+Self.lag)/Self.breadth
        let a = max(0,1-u*u), q = max(0,1-tail*tail)
        let fraction = drawdown/rise
        let profile = a*a - fraction*q*q
        let changeRate = -4*u*a + 4*fraction*tail*q/Self.breadth
        let b = 1-side*side*side*side
        // The same smooth envelope drives lift and its time derivative.
        // Changing the approach leaves the overtopping dose unchanged.
        let ramp = source.formation ?? 1.05
        // A sufficiently slow packet can still be over the ledge when
        // its finite clock ends. Let its last half-second fade smoothly
        // and include that withdrawal in the measured vertical speed.
        let remaining = source.duration + 3.58 - t
        let formation = remaining < 0.5 ? max(0,2*remaining) : saturate((t+(source.formation ?? 2.25))/ramp)
        let lead = formation*formation*(3-2*formation)
        let damping = 1 - softwareSmooth(0,span,along)
        // Throw height includes water that has separated from the crest.
        let scale = rise * (1 - softwareSmooth(0.33,1,footprint/span))
        let amplitude = scale*lead
        let main = amplitude*profile*b*b
        let h = main * damping
        let derivative = amplitude*b*b*damping*changeRate/span
        let edge = amplitude*profile*damping*(-8*side*side*side*b)
        let sideSlope = (edge+derivative*(0.36*side+0.064)*source.height)/(0.72*source.width)
        let progress = saturate(along/span)
        let slope = derivative-main*6*progress*(1-progress)/span
        let drift = travel * (h*gravity/speed)
        let growth = scale*profile*b*b*damping*(6*formation*(1-formation)/(remaining < 0.5 ? -0.5 : ramp))
        let velocity = V3(drift.x,growth-speed*derivative,drift.y)
        let gradient = travel*slope+across*sideSlope
        // A long, low surge carries less air than a steep lip even at
        // its own maximum height. Do not scale down its actual lift.
        let steepness = rise/span
        let crest = saturate(h/rise*0.87)*softwareSmooth(0.065,0.31,steepness)
        guard let shadow else { return (h,gradient,velocity,crest) }
        let lee = shadow.sample(across:(d*across).sum(),along:along)
        let change = across*lee.slope.x + travel*lee.slope.y
        return (h*lee.gain, gradient*lee.gain+h*change, velocity*lee.gain, crest*lee.gain)
    }
}
