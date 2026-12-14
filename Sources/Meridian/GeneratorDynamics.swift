import Foundation

/// Springs, bounces, eases, follows, wheels and ramps. Each is integrated
/// tick by tick with fixed substeps, so the result depends only on the recipe.
extension TrackRecipe {
    /// Spring constants per unit mass: from frequency (Hz) and damping ratio,
    /// or from stiffness and damping with a mass.
    var springConstants: (k: Double, c: Double) {
        if let stiffness {
            let m = max(1e-6, mass ?? 1)
            return (stiffness / m, (damping ?? 2 * (stiffness * m).squareRoot() * (dampingRatio ?? 0.5)) / m)
        }
        let w = 2 * Double.pi * max(1e-3, frequency ?? 2)
        return (w * w, 2 * (dampingRatio ?? 0.35) * w)
    }

    /// A damped spring from `from` (default the value below at the start)
    /// towards `target` (or `to`), or towards a source track as it moves.
    func springValues(_ context: RecipeContext) throws -> [[Double]] {
        let (k, c) = springConstants
        let first = startIndex(context)
        guard first < context.ticks.count else { return context.base }
        let start = context.base[first]
        var x = (0..<context.channels).map { from?[$0] ?? start[$0] }
        var v = (0..<context.channels).map { velocity?[$0] ?? 0 }
        let goal = target ?? to
        var out = context.base
        let substeps = 8
        for i in first..<context.ticks.count {
            let t = context.ticks[i]
            let aim: [Double] = try source.map { try context.source($0, t) } ?? (0..<context.channels).map { goal?[$0] ?? start[$0] }
            if i > first {
                let h = (t - context.ticks[i - 1]) / 60 / Double(substeps)
                for _ in 0..<substeps {
                    for ch in 0..<context.channels {
                        v[ch] += (-k * (x[ch] - aim[min(ch, aim.count - 1)]) - c * v[ch]) * h
                        x[ch] += v[ch] * h
                    }
                }
            }
            out[i] = x
        }
        return out
    }

    /// A body dropped from `from` onto `floor` under `gravity`, losing speed
    /// at each impact by `restitution`. On a scale track the same motion
    /// gives volume-keeping squash and stretch; on a position track with
    /// `squash`, the centre also sinks so the squashed body stays on the floor.
    func bounceValues(_ context: RecipeContext) -> [[Double]] {
        let ch = channel ?? (context.channels == 3 ? 1 : 0), first = startIndex(context)
        guard first < context.ticks.count else { return context.base }
        let g = gravity ?? 9.80665, e = min(0.99, max(0, restitution ?? 0.7)), rest = floor ?? 0
        let h0 = from?[ch] ?? (context.path == "scale" ? rest + 1 : context.base[first][min(ch, context.channels - 1)])
        var y = h0, v = velocity?[ch] ?? 0
        let reference = max(1e-6, (2 * g * max(1e-6, h0 - rest)).squareRoot() + abs(v))
        let amount = squash ?? 0
        var impact: (time: Double, strength: Double)?
        var out = context.base
        var time = 0.0
        for i in first..<context.ticks.count {
            if i > first {
                var left = (context.ticks[i] - context.ticks[i - 1]) / 60
                var guardCount = 0
                while left > 0, guardCount < 64 {
                    guardCount += 1
                    // Time until the floor along the current parabola.
                    let a = -0.5 * g, b = v, cst = y - rest
                    let disc = b * b - 4 * a * cst
                    let hit = disc >= 0 ? (-b - disc.squareRoot()) / (2 * a) : .infinity
                    if hit > 1e-12, hit <= left, v - g * hit < 0 {
                        let speed = abs(v - g * hit)
                        time += hit
                        left -= hit
                        y = rest
                        v = speed * e
                        impact = (time, min(1, speed / reference))
                        if v < 0.05 * reference { v = 0 }
                    } else if y <= rest && v <= 0 {
                        y = rest
                        v = 0
                        time += left
                        left = 0
                    } else {
                        y += v * left - 0.5 * g * left * left
                        v -= g * left
                        time += left
                        left = 0
                    }
                }
            }
            let stretch = 1 + amount * squashFactor(time: time, impact: impact, speed: abs(v), reference: reference)
            if context.path == "scale" {
                let side = 1 / max(0.05, stretch).squareRoot()
                out[i] = (0..<context.channels).map { $0 == ch ? stretch : side }
            } else {
                var row = context.base[i]
                // The bottom stays where an unsquashed body's would be; `floor` is its radius.
                row[ch] = y - (amount > 0 ? max(0, rest) * (1 - stretch) : 0)
                out[i] = row
            }
        }
        return out
    }

    /// Negative while squashed just after an impact, ringing out over about
    /// a quarter second; positive in fast flight, stretching along the motion.
    private func squashFactor(time: Double, impact: (time: Double, strength: Double)?, speed: Double, reference: Double) -> Double {
        var f = 0.5 * min(1, speed / reference)
        if let impact {
            let tau = time - impact.time
            if tau < 0.4 {
                let ring = -impact.strength * exp(-tau / 0.06) * cos(2 * .pi * tau / 0.22)
                f = ring + f * min(1, tau / 0.08)
            }
        }
        return min(1, max(-0.9, f))
    }

    /// An exponential approach (`ease`, with a half-life in seconds) or a
    /// tween over `duration` ticks shaped by an easing preset.
    func easeValues(_ context: RecipeContext) -> [[Double]] {
        let first = startIndex(context)
        guard first < context.ticks.count else { return context.base }
        let start = context.base[first]
        var out = context.base
        let span = max(1e-6, duration ?? ((context.ticks.last ?? 0) - (self.start ?? context.ticks.first ?? 0)))
        let curve = easing.flatMap(CurveEasing.init(rawValue:))
        for i in first..<context.ticks.count {
            let tau = local(context.ticks[i], context)
            let u: Double
            if kind == .ease {
                u = rate.map { 1 - exp(-$0 * tau / 60) } ?? (1 - pow(2, -tau / 60 / max(1e-6, halfLife ?? 0.25)))
            } else {
                let x = min(1, tau / span)
                u = easing == "linear" ? x : (curve ?? .smooth)(x)
            }
            out[i] = (0..<context.channels).map { ch in
                let a = from?[ch] ?? start[ch], b = to?[ch] ?? target?[ch] ?? start[ch]
                return a + (b - a) * u
            }
        }
        return out
    }

    /// Another track, delayed, scaled, offset or mirrored, and optionally
    /// smoothed through a spring for follow-through.
    func followValues(_ context: RecipeContext) throws -> [[Double]] {
        guard let source else { throw RecipeError("follow needs source {target, path}") }
        let d = delay ?? 0, s = (scale ?? 1) * ((mirror ?? false) ? -1 : 1)
        let raw = try context.ticks.map { t in
            let v = try context.source(source, t - d)
            return (0..<context.channels).map { s * v[min($0, v.count - 1)] + (offset?[$0] ?? 0) }
        }
        guard frequency != nil || stiffness != nil else { return raw }
        let (k, c) = springConstants
        var x = raw.first ?? [], v = Array(repeating: 0.0, count: context.channels)
        return raw.indices.map { i in
            if i > 0 {
                let h = (context.ticks[i] - context.ticks[i - 1]) / 60 / 8
                for _ in 0..<8 {
                    for ch in 0..<context.channels {
                        v[ch] += (-k * (x[ch] - raw[i][ch]) - c * v[ch]) * h
                        x[ch] += v[ch] * h
                    }
                }
            }
            return x
        }
    }

    /// Wheel turn from the distance a source position track travels: the
    /// path length divided by `radius`, times `scale` (−1 turns the other way).
    func wheelValues(_ context: RecipeContext) throws -> [[Double]] {
        guard let source else { throw RecipeError("wheel needs source, a position track of the vehicle") }
        let r = max(1e-6, radius ?? 0.35), s = scale ?? 1
        var travelled = 0.0, last: D3?
        let first = context.base.first ?? Array(repeating: 0, count: context.channels)
        return try context.ticks.map { t in
            let p = try context.source(source, t)
            let here = D3(p[0], p.count > 1 ? p[1] : 0, p.count > 2 ? p[2] : 0)
            if let last { travelled += ((here - last) * (here - last)).sum().squareRoot() }
            last = here
            return (0..<context.channels).map { (offset?[$0] ?? first[$0]) + s * travelled / r }
        }
    }

    /// A rate that ramps from zero to `rate` per second over `rampUp`
    /// seconds, holds, and ramps back to zero over the last `rampDown`
    /// seconds of `duration`; the value is its running sum, as a propeller's angle.
    func rampValues(_ context: RecipeContext) -> [[Double]] {
        let first = startIndex(context)
        guard first < context.ticks.count else { return context.base }
        let full = rate ?? 2 * .pi, up = max(1e-6, rampUp ?? 1), down = max(1e-6, rampDown ?? 1)
        let span = (duration ?? ((context.ticks.last ?? 0) - (start ?? context.ticks.first ?? 0))) / 60
        func r(_ tau: Double) -> Double { full * min(1, tau / up) * min(1, max(0, span - tau) / down) }
        var value = (0..<context.channels).map { from?[$0] ?? context.base[first][$0] }
        var out = context.base
        for i in first..<context.ticks.count {
            if i > first {
                let a = local(context.ticks[i - 1], context) / 60, b = local(context.ticks[i], context) / 60
                let step = 0.5 * (r(a) + r(b)) * (b - a)
                for ch in value.indices { value[ch] += step * (scale ?? 1) }
            }
            out[i] = value
        }
        return out
    }
}
