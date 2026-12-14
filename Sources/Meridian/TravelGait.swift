import Foundation

/// The settings of one gait at one moment: how fast the legs cycle, how long
/// each is planted, the phase each leg keeps, and how the body moves. A
/// travel blends these continuously as its speed crosses gait thresholds.
struct TravelGaitState {
    var name: String
    /// Full cycles per second (two steps for a biped).
    var rate: Double
    /// Share of the cycle a leg is planted.
    var duty: Double
    /// Phase of each leg within the cycle, in cycles.
    var offsets: [Double]
    var stepHeight, bounce, sway, twist, armSwing, elbow, lean, crouch, heel, toe, headPitch: Double
    /// +1 when the hips rise over the planted leg (walking), -1 when they sink into it (running).
    var vault: Double
    var spineFlex: Double
    /// Speed at which this gait was tuned.
    var natural: Double
    /// How far ahead of the body a foot lands at that speed: half the planted excursion.
    var reach: Double { natural * duty / (2 * baseRate) }
    var baseRate: Double = 1

    static func blend(_ a: Self, _ b: Self, _ w: Double) -> Self {
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * w }
        var out = w < 0.5 ? a : b
        out.rate = mix(a.rate, b.rate)
        out.duty = mix(a.duty, b.duty)
        out.offsets = zip(a.offsets, b.offsets).map { x, y in
            var d = (y - x).truncatingRemainder(dividingBy: 1)
            if d > 0.5 { d -= 1 } else if d < -0.5 { d += 1 }
            return x + d * w
        }
        out.stepHeight = mix(a.stepHeight, b.stepHeight); out.bounce = mix(a.bounce, b.bounce); out.sway = mix(a.sway, b.sway)
        out.twist = mix(a.twist, b.twist); out.armSwing = mix(a.armSwing, b.armSwing); out.elbow = mix(a.elbow, b.elbow)
        out.lean = mix(a.lean, b.lean); out.crouch = mix(a.crouch, b.crouch); out.heel = mix(a.heel, b.heel); out.toe = mix(a.toe, b.toe)
        out.headPitch = mix(a.headPitch, b.headPitch); out.vault = mix(a.vault, b.vault); out.spineFlex = mix(a.spineFlex, b.spineFlex)
        out.natural = mix(a.natural, b.natural)
        out.baseRate = mix(a.baseRate, b.baseRate)
        return out
    }
}

/// The gaits a body can use, in order of speed, and the speeds between them.
struct TravelGaits {
    var presets: [TravelGaitState]
    var thresholds: [Double]
    var fixed: Bool

    init(_ recipe: TravelRecipe, body: TravelBody) throws {
        let l = body.legLength
        if body.quadruped {
            // Rates and speeds scale like a pendulum of the leg's length (Froude similarity).
            let k = (l / 0.5).squareRoot()
            func q(_ name: String, _ rate: Double, _ speed: Double, _ duty: Double, _ offsets: [Double], bounce: Double,
                   height: Double, flex: Double, lean: Double, vault: Double) -> TravelGaitState {
                TravelGaitState(name: name, rate: rate / k, duty: duty, offsets: offsets, stepHeight: height * l, bounce: bounce * l,
                                sway: 0.01 * l, twist: 0.04, armSwing: 0, elbow: 0, lean: lean, crouch: 0.03 * l, heel: 0, toe: 0,
                                headPitch: 0, vault: vault, spineFlex: recipe.spineFlex ?? flex, natural: speed * k)
            }
            // Leg order: hind left, hind right, front left, front right.
            let walk = q("walk", 1.05, 0.95, 0.66, [0, 0.5, 0.25, 0.75], bounce: 0.02, height: 0.16, flex: 0.02, lean: 0, vault: 1)
            let trot = q("trot", 1.7, 2.2, 0.42, [0, 0.5, 0.5, 0], bounce: 0.05, height: 0.22, flex: 0.03, lean: 0, vault: -1)
            let pace = q("pace", 1.6, 2.0, 0.45, [0, 0.5, 0, 0.5], bounce: 0.04, height: 0.2, flex: 0.02, lean: 0, vault: -1)
            let canter = q("canter", 1.9, 3.3, 0.4, [0.3, 0, 0.6, 0.3], bounce: 0.06, height: 0.24, flex: 0.12, lean: 0, vault: -1)
            let gallop = q("gallop", 2.4, 4.8, 0.3, [0.1, 0, 0.6, 0.5], bounce: 0.06, height: 0.26, flex: 0.22, lean: 0, vault: -1)
            switch recipe.gait ?? .auto {
            case .auto:
                presets = [walk, trot, canter, gallop]
                thresholds = [recipe.trotAbove ?? 1.6 * k, recipe.canterAbove ?? 2.9 * k, recipe.gallopAbove ?? 4.1 * k]
                fixed = false
            case .walk: presets = [walk]; thresholds = []; fixed = true
            case .trot: presets = [trot]; thresholds = []; fixed = true
            case .pace: presets = [pace]; thresholds = []; fixed = true
            case .canter: presets = [canter]; thresholds = []; fixed = true
            case .gallop: presets = [gallop]; thresholds = []; fixed = true
            case .jog, .run, .sneak: throw TrackError("A quadruped walks, trots, paces, canters or gallops")
            }
        } else {
            func biped(_ kind: ClipRecipe.Kind) -> TravelGaitState {
                var clip = ClipRecipe(kind: kind)
                clip.mood = recipe.mood
                let g = Gait(clip, legLength: l)
                let rate = g.cadence / 120
                return TravelGaitState(name: kind.rawValue, rate: rate, duty: min(0.9, max(0.1, g.stance)), offsets: [0, 0.5],
                                       stepHeight: g.stepHeight, bounce: g.bounce, sway: g.sway, twist: g.twist, armSwing: g.armSwing,
                                       elbow: g.elbow, lean: g.lean, crouch: g.crouch, heel: g.heel, toe: g.toe, headPitch: g.headPitch,
                                       vault: g.runs ? -1 : 1, spineFlex: 0, natural: 2 * g.stride * rate)
            }
            let k = (l / 0.9).squareRoot()
            switch recipe.gait ?? .auto {
            case .auto:
                presets = [biped(.walk), biped(.jog), biped(.run)]
                thresholds = [recipe.jogAbove ?? 1.9 * k, recipe.runAbove ?? 2.9 * k]
                fixed = false
            case .walk: presets = [biped(.walk)]; thresholds = []; fixed = true
            case .jog: presets = [biped(.jog)]; thresholds = []; fixed = true
            case .run: presets = [biped(.run)]; thresholds = []; fixed = true
            case .sneak: presets = [biped(.sneak)]; thresholds = []; fixed = true
            case .trot, .pace, .canter, .gallop: throw TrackError("A biped walks, jogs, runs or sneaks; \(recipe.gait!.rawValue) needs four legs")
            }
        }
        guard thresholds.allSatisfy({ $0.isFinite && $0 > 0 }), zip(thresholds, thresholds.dropFirst()).allSatisfy({ $0 < $1 }) else {
            throw TrackError("Gait thresholds must be positive and increasing")
        }
        for i in presets.indices { presets[i].baseRate = presets[i].rate }
        if let h = recipe.stepHeight { for i in presets.indices { presets[i].stepHeight = h } }
        if let v = recipe.lean { for i in presets.indices { presets[i].lean = v } }
    }

    /// The natural speed of the first gait: the default cruise speed.
    var cruise: Double { presets[0].natural }

    /// One preset run at speed `v`: steps lengthen and quicken together.
    private func scaled(_ g: TravelGaitState, _ v: Double) -> TravelGaitState {
        var g = g
        g.rate *= min(1.6, max(0.7, (max(0, v) / g.natural).squareRoot()))
        return g
    }

    /// The gait at speed `v`, blended over a band either side of each threshold.
    func state(at v: Double) -> TravelGaitState {
        guard !fixed, presets.count > 1 else { return scaled(presets[0], v) }
        for (i, t) in thresholds.enumerated() {
            let band = 0.12 * t
            if v < t - band { return scaled(presets[i], v) }
            if v <= t + band {
                let u = (v - (t - band)) / (2 * band)
                return TravelGaitState.blend(scaled(presets[i], v), scaled(presets[i + 1], v), u * u * (3 - 2 * u))
            }
        }
        return scaled(presets[presets.count - 1], v)
    }
}
