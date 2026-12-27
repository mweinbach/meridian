import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Monotone Fritsch-Carlson cubic Hermite spline defined over strictly increasing `x` in `0...1`.
public struct MonotoneCurve: Equatable, Sendable {
    public let xs: [Float]
    public let ys: [Float]
    private let tangents: [Float]

    public init(points: [[Float]]) throws {
        try CurvesGrade.validateCurve(points, field: "curve")
        let n = points.count
        let xs = points.map { $0[0] }
        let ys = points.map { $0[1] }
        var secants = [Float](repeating: 0, count: n - 1)
        for k in 0..<(n - 1) {
            secants[k] = (ys[k + 1] - ys[k]) / (xs[k + 1] - xs[k])
        }
        var m = [Float](repeating: 0, count: n)
        m[0] = secants[0]
        m[n - 1] = secants[n - 2]
        if n > 2 {
            for k in 1..<(n - 1) {
                let d0 = secants[k - 1], d1 = secants[k]
                m[k] = d0 * d1 <= 0 ? 0 : (d0 + d1) * 0.5
            }
        }
        for k in 0..<(n - 1) {
            let dk = secants[k]
            if dk == 0 {
                m[k] = 0
                m[k + 1] = 0
            } else {
                let alpha = m[k] / dk
                let beta = m[k + 1] / dk
                let mag2 = alpha * alpha + beta * beta
                if mag2 > 9 {
                    let tau = 3 / mag2.squareRoot()
                    m[k] = tau * alpha * dk
                    m[k + 1] = tau * beta * dk
                }
            }
        }
        self.xs = xs
        self.ys = ys
        self.tangents = m
    }

    public func evaluate(_ x: Float) -> Float {
        guard x.isFinite else { return ys[0] }
        if x <= xs[0] { return ys[0] }
        let last = xs.count - 1
        if x >= xs[last] { return ys[last] }
        var lo = 0, hi = last
        while lo + 1 < hi {
            let mid = (lo + hi) >> 1
            if xs[mid] <= x { lo = mid } else { hi = mid }
        }
        let h = xs[hi] - xs[lo]
        let t = (x - xs[lo]) / h
        let t2 = t * t
        let t3 = t2 * t
        let h00 = 2 * t3 - 3 * t2 + 1
        let h10 = t3 - 2 * t2 + t
        let h01 = -2 * t3 + 3 * t2
        let h11 = t3 - t2
        let value = h00 * ys[lo] + h10 * h * tangents[lo] + h01 * ys[hi] + h11 * h * tangents[hi]
        return min(1, max(0, value))
    }

    func bakedTable(samples: Int = 4096) -> [Float] {
        let denom = Float(samples - 1)
        return (0..<samples).map { evaluate(Float($0) / denom) }
    }

    var isIdentity: Bool {
        zip(xs, ys).allSatisfy { $0 == $1 } && xs.first == 0 && xs.last == 1
    }
}

enum CompositeOps {

    static func parallelRows(height: Int, threads: Int? = nil, _ body: @Sendable (Range<Int>) -> Void) {
        guard height > 0 else { return }
        let limit = threads.map { max(1, $0) }
        #if canImport(Dispatch)
        let blocks = limit ?? min(height, max(1, ProcessInfo.processInfo.activeProcessorCount * 2))
        if blocks <= 1 || height < 16 {
            body(0..<height)
            return
        }
        let chunk = (height + blocks - 1) / blocks
        let count = (height + chunk - 1) / chunk
        DispatchQueue.concurrentPerform(iterations: count) { b in
            let lo = b * chunk
            let hi = min(height, lo + chunk)
            if lo < hi { body(lo..<hi) }
        }
        #else
        _ = limit
        body(0..<height)
        #endif
    }

    @inline(__always) static func clamp01(_ x: Float) -> Float {
        x > 0 ? (x < 1 ? x : 1) : 0
    }

    @inline(__always) static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = clamp01((x - edge0) / (edge1 - edge0))
        return t * t * (3 - 2 * t)
    }

    @inline(__always) static func luminance(_ c: V3, weights: V3 = SceneColorSpace.rec709.luma) -> Float {
        weights.x * c.x + weights.y * c.y + weights.z * c.z
    }

    @inline(__always) static func blend(_ base: V3, _ effect: V3, mode: CompositeBlend) -> V3 {
        switch mode {
        case .normal: return effect
        case .add: return base + effect
        case .multiply: return base * effect
        case .screen:
            let br: Float = min(base.x, 1), bg: Float = min(base.y, 1), bb: Float = min(base.z, 1)
            let er: Float = min(effect.x, 1), eg: Float = min(effect.y, 1), eb: Float = min(effect.z, 1)
            return V3(base.x + effect.x - br * er,
                      base.y + effect.y - bg * eg,
                      base.z + effect.z - bb * eb)
        case .overlay:
            return V3(overlayChannel(base.x, effect.x),
                      overlayChannel(base.y, effect.y),
                      overlayChannel(base.z, effect.z))
        }
    }

    @inline(__always) private static func overlayChannel(_ b: Float, _ e: Float) -> Float {
        if b < 0.5 { return 2 * b * e }
        let screened: Float = 1 - 2 * (1 - min(b, 1)) * (1 - min(e, 1))
        return max(b, screened)
    }

    @inline(__always) static func mixMasked(base: V3, effect: V3, mode: CompositeBlend, weight: Float) -> V3 {
        if weight <= 0 { return base }
        let blended = blend(base, effect, mode: mode)
        if weight >= 1 { return blended }
        return base + (blended - base) * weight
    }

    /// Build a per-pixel mask in `0...1`, or `nil` when the mask does not restrict any pixel.
    static func buildMask(_ mask: CompositeMask?, width: Int, height: Int, passes: PassFrame?,
                          threads: Int?) -> [Float]? {
        guard let mask, !mask.isEmpty else { return nil }
        let count = width * height
        let startValue: Float = mask.objects?.isEmpty == false ? 0 : 1
        var values = [Float](repeating: startValue, count: count)
        if let objects = mask.objects, !objects.isEmpty, let passes {
            let ids = Set(objects.map(ObjectMatte.id))
            let ranks = PassFrame.matteRanks
            let matte = passes.matte
            values.withUnsafeMutableBufferPointer { buf in
                nonisolated(unsafe) let dst = buf
                parallelRows(height: height, threads: threads) { rows in
                    for y in rows {
                        let row = y * width
                        for x in 0..<width {
                            let p = row + x
                            var cov: Float = 0
                            let base = p * ranks
                            for r in 0..<ranks {
                                let entry = matte[base + r]
                                if entry.coverage > 0 && ids.contains(entry.id) { cov += entry.coverage }
                            }
                            dst[p] = min(1, cov)
                        }
                    }
                }
            }
        }
        if let exclude = mask.exclude, !exclude.isEmpty, let passes {
            let ids = Set(exclude.map(ObjectMatte.id))
            let ranks = PassFrame.matteRanks
            let matte = passes.matte
            values.withUnsafeMutableBufferPointer { buf in
                nonisolated(unsafe) let dst = buf
                parallelRows(height: height, threads: threads) { rows in
                    for y in rows {
                        let row = y * width
                        for x in 0..<width {
                            let p = row + x
                            var cov: Float = 0
                            let base = p * ranks
                            for r in 0..<ranks {
                                let entry = matte[base + r]
                                if entry.coverage > 0 && ids.contains(entry.id) { cov += entry.coverage }
                            }
                            if cov > 0 { dst[p] = max(0, dst[p] - cov) }
                        }
                    }
                }
            }
        }
        if let depthMask = mask.depth, let passes {
            let depth = passes.depth
            let near = depthMask.near, far = depthMask.far
            values.withUnsafeMutableBufferPointer { buf in
                nonisolated(unsafe) let dst = buf
                parallelRows(height: height, threads: threads) { rows in
                    for y in rows {
                        let row = y * width
                        for x in 0..<width {
                            let p = row + x
                            let z = depth[p]
                            let ramp: Float = (z.isFinite && z < PassFrame.background) ? smoothstep(near, far, z) : 1
                            dst[p] *= ramp
                        }
                    }
                }
            }
        }
        if mask.invert == true {
            values.withUnsafeMutableBufferPointer { buf in
                nonisolated(unsafe) let dst = buf
                parallelRows(height: height, threads: threads) { rows in
                    for y in rows {
                        let row = y * width
                        for x in 0..<width {
                            let p = row + x
                            dst[p] = 1 - dst[p]
                        }
                    }
                }
            }
        }
        if let feather = mask.feather, feather > 0 {
            values = gaussianBlurScalar(values, width: width, height: height, radius: feather, threads: threads)
        }
        return values
    }

    /// 1. Exposure and luminance-preserving white balance.
    static func applyExposure(_ g: ExposureGrade, src: [V3], width: Int, height: Int,
                              blend mode: CompositeBlend, opacity: Float, mask: [Float]?,
                              threads: Int?, weights: V3 = SceneColorSpace.rec709.luma) -> [V3] {
        let stops = g.stops ?? 0
        let temp = g.temperature ?? 0
        let tint = g.tint ?? 0
        if stops == 0 && temp == 0 && tint == 0 {
            return mode == .normal ? src : applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { $0 }
        }
        let evGain: Float = stops == 0 ? 1 : exp2f(stops)
        let gain: V3
        if temp == 0 && tint == 0 {
            gain = V3(repeating: evGain)
        } else {
            let wr: Float = exp2f(temp * 0.5)
            let wg: Float = exp2f(-tint * 0.35)
            let wb: Float = exp2f(-temp * 0.5)
            let invLum: Float = 1 / luminance(V3(wr, wg, wb), weights: weights)
            gain = V3(wr * invLum * evGain, wg * invLum * evGain, wb * invLum * evGain)
        }
        return applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { c in
            c * gain
        }
    }

    /// 2. ASC CDL 1.2 (slope, offset, power, saturation).
    static func applyCDL(_ g: CDLGrade, src: [V3], width: Int, height: Int,
                         blend mode: CompositeBlend, opacity: Float, mask: [Float]?,
                         threads: Int?, weights: V3 = SceneColorSpace.rec709.luma) -> [V3] {
        let slope = g.slope ?? V3(repeating: 1)
        let offset = g.offset ?? .zero
        let power = g.power ?? V3(repeating: 1)
        let sat = g.saturation ?? 1
        let identity = slope == V3(repeating: 1) && offset == .zero && power == V3(repeating: 1) && sat == 1
        if identity {
            return mode == .normal ? src : applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { $0 }
        }
        let hasPower = power != V3(repeating: 1)
        let hasSat = sat != 1
        return applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { c in
            var r: Float = max(0, c.x * slope.x + offset.x)
            var g: Float = max(0, c.y * slope.y + offset.y)
            var b: Float = max(0, c.z * slope.z + offset.z)
            if hasPower {
                if power.x != 1 { r = r > 0 ? powf(r, power.x) : 0 }
                if power.y != 1 { g = g > 0 ? powf(g, power.y) : 0 }
                if power.z != 1 { b = b > 0 ? powf(b, power.z) : 0 }
            }
            if hasSat {
                let lum = luminance(V3(r, g, b), weights: weights)
                r = max(0, lum + sat * (r - lum))
                g = max(0, lum + sat * (g - lum))
                b = max(0, lum + sat * (b - lum))
            }
            return V3(r, g, b)
        }
    }

    /// 3. Pivot-invariant log/power contrast with smooth tonal bands.
    static func applyContrast(_ g: ContrastGrade, src: [V3], width: Int, height: Int,
                              blend mode: CompositeBlend, opacity: Float, mask: [Float]?,
                              threads: Int?, weights: V3 = SceneColorSpace.rec709.luma) -> [V3] {
        let contrast = g.contrast ?? 1
        let pivot = g.pivot ?? 0.18
        let highlights = g.highlights ?? 0
        let shadows = g.shadows ?? 0
        let whites = g.whites ?? 0
        let blacks = g.blacks ?? 0
        let hasBands = highlights != 0 || shadows != 0 || whites != 0 || blacks != 0
        if contrast == 1 && !hasBands {
            return mode == .normal ? src : applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { $0 }
        }
        let invPivot: Float = 1 / pivot
        let hasContrast = contrast != 1
        return applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { c in
            var r: Float = c.x > 0 ? c.x : 0
            var g: Float = c.y > 0 ? c.y : 0
            var b: Float = c.z > 0 ? c.z : 0
            if hasContrast {
                if contrast == 0 {
                    r = pivot; g = pivot; b = pivot
                } else {
                    r = r > 0 ? min(65504, pivot * powf(r * invPivot, contrast)) : 0
                    g = g > 0 ? min(65504, pivot * powf(g * invPivot, contrast)) : 0
                    b = b > 0 ? min(65504, pivot * powf(b * invPivot, contrast)) : 0
                }
            }
            if hasBands {
                let lum = luminance(V3(r, g, b), weights: weights)
                let t: Float = lum > 0 ? clamp01((log2f(lum * invPivot) + 5) * 0.1) : 0
                let wBlack: Float = smoothstep(0.35, 0.0, t)
                let wShadow: Float = smoothstep(0.0, 0.2, t) * smoothstep(0.55, 0.25, t)
                let wHighlight: Float = smoothstep(0.45, 0.75, t) * smoothstep(1.0, 0.8, t)
                let wWhite: Float = smoothstep(0.65, 1.0, t)
                let delta: Float = blacks * 1.2 * wBlack + shadows * 1.5 * wShadow
                    + highlights * 1.5 * wHighlight + whites * 1.2 * wWhite
                let mult: Float = exp2f(delta)
                let lift: Float = blacks * 0.02 * wBlack
                r = max(0, min(65504, r * mult + lift))
                g = max(0, min(65504, g * mult + lift))
                b = max(0, min(65504, b * mult + lift))
            }
            return V3(r, g, b)
        }
    }

    /// 4. HDR-safe HSV hue (degrees), saturation and value.
    static func applyHueSaturation(_ g: HueSaturationGrade, src: [V3], width: Int, height: Int,
                                   blend mode: CompositeBlend, opacity: Float, mask: [Float]?,
                                   threads: Int?) -> [V3] {
        let hue = g.hue ?? 0
        let sat = g.saturation ?? 1
        let val = g.value ?? 1
        if hue == 0 && sat == 1 && val == 1 {
            return mode == .normal ? src : applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { $0 }
        }
        let hueShift: Float = hue / 360
        return applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { c in
            let r: Float = c.x > 0 ? c.x : 0
            let g: Float = c.y > 0 ? c.y : 0
            let b: Float = c.z > 0 ? c.z : 0
            let hi: Float = max(r, max(g, b))
            let lo: Float = min(r, min(g, b))
            let delta: Float = hi - lo
            var h: Float = 0
            if delta > 0 {
                if hi == r { h = (g - b) / delta + (g < b ? 6 : 0) }
                else if hi == g { h = (b - r) / delta + 2 }
                else { h = (r - g) / delta + 4 }
                h /= 6
            }
            h += hueShift
            h -= floorf(h)
            let s: Float = hi > 0 ? clamp01((delta / hi) * sat) : 0
            let v: Float = hi * val
            if s <= 0 || v <= 0 { return V3(repeating: v) }
            let sector: Float = h * 6
            let idx = Int(sector) % 6
            let f: Float = sector - floorf(sector)
            let p: Float = v * (1 - s)
            let q: Float = v * (1 - s * f)
            let t: Float = v * (1 - s * (1 - f))
            switch idx {
            case 0: return V3(v, t, p)
            case 1: return V3(q, v, p)
            case 2: return V3(p, v, t)
            case 3: return V3(p, q, v)
            case 4: return V3(t, p, v)
            default: return V3(v, p, q)
            }
        }
    }

    /// 5. Monotone Fritsch-Carlson cubic curves in the offset-log2 domain.
    static func applyCurves(_ g: CurvesGrade, src: [V3], width: Int, height: Int,
                            blend mode: CompositeBlend, opacity: Float, mask: [Float]?,
                            threads: Int?) throws -> [V3] {
        func table(_ pts: [[Float]]?) throws -> [Float]? {
            guard let pts else { return nil }
            let curve = try MonotoneCurve(points: pts)
            return curve.isIdentity ? nil : curve.bakedTable()
        }
        let mTab = try table(g.master)
        let rTab = try table(g.red)
        let gTab = try table(g.green)
        let bTab = try table(g.blue)
        if mTab == nil && rTab == nil && gTab == nil && bTab == nil {
            return mode == .normal ? src : applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { $0 }
        }
        let invEps: Float = 1 / CurvesGrade.logEpsilon
        let eps: Float = CurvesGrade.logEpsilon
        let invSpan: Float = 1 / CurvesGrade.logSpanEV
        let span: Float = CurvesGrade.logSpanEV
        let maxLin: Float = CurvesGrade.logMaximum
        @inline(__always) @Sendable func lookup(_ lut: [Float], _ u: Float) -> Float {
            let scaled = clamp01(u) * Float(lut.count - 1)
            let i0 = min(lut.count - 2, Int(scaled))
            let f = scaled - Float(i0)
            return lut[i0] + (lut[i0 + 1] - lut[i0]) * f
        }
        @inline(__always) @Sendable func mapChannel(_ x: Float, _ channel: [Float]?) -> Float {
            guard mTab != nil || channel != nil else { return x }
            let clamped = x > 0 ? x : 0
            if clamped > maxLin {
                var u: Float = 1
                if let mTab { u = lookup(mTab, u) }
                if let channel { u = lookup(channel, u) }
                let mappedTop = eps * (exp2f(u * span) - 1)
                return clamped * (mappedTop / maxLin)
            }
            var u: Float = clamped == 0 ? 0 : log2f(1 + clamped * invEps) * invSpan
            if let mTab { u = lookup(mTab, u) }
            if let channel { u = lookup(channel, u) }
            return u <= 0 ? 0 : eps * (exp2f(u * span) - 1)
        }
        return applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { c in
            V3(mapChannel(c.x, rTab), mapChannel(c.y, gTab), mapChannel(c.z, bTab))
        }
    }

    /// 6. 3D `.cube` LUT with tetrahedral interpolation and intensity blend.
    static func applyLUT(_ lut: CubeLUT, intensity: Float, src: [V3], width: Int, height: Int,
                         blend mode: CompositeBlend, opacity: Float, mask: [Float]?,
                         threads: Int?) -> [V3] {
        if intensity <= 0 {
            return mode == .normal ? src : applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { $0 }
        }
        let full = intensity >= 1
        return applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { c in
            let mapped = lut.sample(c)
            return full ? mapped : c + (mapped - c) * intensity
        }
    }

    /// 7. Glare (bloom, fogGlow pyramid, or radial streaks).
    static func applyGlare(_ g: GlareGrade, src: [V3], width: Int, height: Int,
                           blend mode: CompositeBlend, opacity: Float, mask: [Float]?,
                           threads: Int?) -> [V3] {
        let mix = g.mix ?? 0.25
        if mix <= 0 {
            return mode == .normal ? src : applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { $0 }
        }
        let glareMode = g.mode ?? .bloom
        let threshold = g.threshold ?? 1.0
        let softKnee = g.softKnee ?? 0.5
        let radius = g.radius ?? 16.0
        let streaksCount = g.streaks ?? 4
        let angleDeg = g.angle ?? 0.0
        let count = width * height
        let knee: Float = threshold * softKnee

        var bright = [V3](repeating: .zero, count: count)
        var anyBright = false
        bright.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let dst = buf
            parallelRows(height: height, threads: threads) { rows in
                for y in rows {
                    let row = y * width
                    for x in 0..<width {
                        let i = row + x
                        let c = src[i]
                        let r: Float = c.x > 0 ? c.x : 0
                        let g: Float = c.y > 0 ? c.y : 0
                        let b: Float = c.z > 0 ? c.z : 0
                        let br: Float = max(r, max(g, b))
                        if br <= threshold - knee || br <= 0 { continue }
                        let contrib: Float
                        if knee > 0 {
                            let soft = min(max(br - threshold + knee, 0), 2 * knee)
                            let quad = (soft * soft) / (4 * knee + 1e-6)
                            contrib = max(quad, br - threshold) / br
                        } else {
                            contrib = (br - threshold) / br
                        }
                        if contrib > 0 { dst[i] = V3(r * contrib, g * contrib, b * contrib) }
                    }
                }
            }
        }
        for v in bright where v.x > 0 || v.y > 0 || v.z > 0 { anyBright = true; break }
        if !anyBright {
            return mode == .normal ? src : applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { $0 }
        }

        let glow: [V3]
        switch glareMode {
        case .bloom:
            glow = blurRGBFast(bright, width: width, height: height, radius: radius, threads: threads)
        case .fogGlow:
            let weights: [Float] = [0.40, 0.30, 0.20, 0.10]
            let scales: [Float] = [0.5, 1.0, 2.0, 4.0]
            var acc = [V3](repeating: .zero, count: count)
            for (w, s) in zip(weights, scales) {
                let level = blurRGBFast(bright, width: width, height: height, radius: max(1, radius * s), threads: threads)
                acc.withUnsafeMutableBufferPointer { buf in
                    nonisolated(unsafe) let dst = buf
                    parallelRows(height: height, threads: threads) { rows in
                        for y in rows {
                            let row = y * width
                            for x in 0..<width {
                                let i = row + x
                                dst[i] += level[i] * w
                            }
                        }
                    }
                }
            }
            glow = acc
        case .streaks:
            glow = renderStreaks(bright, width: width, height: height, radius: radius,
                                 count: streaksCount, angleDeg: angleDeg, threads: threads)
        }

        return combineWithEffect(src: src, effect: glow, width: width, height: height,
                                 blend: mode, opacity: opacity, mask: mask, threads: threads) { base, gl in
            base + gl * mix
        }
    }

    /// 8. Depth-based mist blended toward a linear RGB color.
    static func applyMist(_ g: MistGrade, src: [V3], depth: [Float], width: Int, height: Int,
                          blend mode: CompositeBlend, opacity: Float, mask: [Float]?,
                          threads: Int?, factors: [Float]? = nil) -> [V3] {
        let intensity = g.intensity ?? 1
        if intensity <= 0 {
            return mode == .normal ? src : applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { $0 }
        }
        let color = g.color ?? V3(repeating: 1)
        return applyIndexed(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { i, c in
            let w = (factors?[i] ?? mistFactor(g, depth: depth[i])) * intensity
            return c * (1 - w) + color * w
        }
    }

    @inline(__always) static func mistFactor(_ g: MistGrade, depth z: Float) -> Float {
        let invDepth: Float = 1 / (g.depth ?? 100)
        let t: Float = (z.isFinite && z < PassFrame.background) ? clamp01((z - (g.start ?? 0)) * invDepth) : 1
        switch g.falloff ?? .quadratic {
        case .linear: return t
        case .quadratic: return t * t
        case .inverseQuadratic: return t.squareRoot()
        }
    }

    /// 9. Optical finishing: chromatic aberration, sharpen, vignette and deterministic grain.
    static func applyLens(_ g: LensGrade, src: [V3], width: Int, height: Int, frameIndex: Int,
                          blend mode: CompositeBlend, opacity: Float, mask: [Float]?,
                          threads: Int?, weights: V3 = SceneColorSpace.rec709.luma) -> [V3] {
        let ca = g.chromaticAberration ?? 0
        let sharpen = g.sharpen ?? 0
        let vignette = g.vignette ?? 0
        let roundness = g.vignetteRoundness ?? 1
        let grain = g.grain ?? 0
        let grainSize = g.grainSize ?? 1
        let grainSeed = g.grainSeed ?? 0
        if ca <= 0 && sharpen <= 0 && vignette <= 0 && grain <= 0 {
            return mode == .normal ? src : applyPointwise(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { $0 }
        }
        let count = width * height
        var working = src
        let cx: Float = Float(width - 1) * 0.5
        let cy: Float = Float(height - 1) * 0.5
        let invCx: Float = cx > 0 ? 1 / cx : 0
        let invCy: Float = cy > 0 ? 1 / cy : 0

        if ca > 0 && (width > 1 || height > 1) {
            let input = working
            var next = [V3](repeating: .zero, count: count)
            next.withUnsafeMutableBufferPointer { buf in
                nonisolated(unsafe) let dst = buf
                parallelRows(height: height, threads: threads) { rows in
                    for y in rows {
                        let dy: Float = (Float(y) - cy) * invCy
                        let row = y * width
                        for x in 0..<width {
                            let dx: Float = (Float(x) - cx) * invCx
                            let r: Float = (dx * dx + dy * dy).squareRoot()
                            let scale: Float = r * ca * 0.5
                            let sx: Float = dx * scale
                            let sy: Float = dy * scale
                            let red = sampleBilinearChannel(input, width: width, height: height, x: Float(x) + sx, y: Float(y) + sy, channel: 0)
                            let green = input[row + x].y
                            let blue = sampleBilinearChannel(input, width: width, height: height, x: Float(x) - sx, y: Float(y) - sy, channel: 2)
                            dst[row + x] = V3(red, green, blue)
                        }
                    }
                }
            }
            working = next
        }

        if sharpen > 0 && width > 1 && height > 1 {
            let input = working
            var next = [V3](repeating: .zero, count: count)
            next.withUnsafeMutableBufferPointer { buf in
                nonisolated(unsafe) let dst = buf
                parallelRows(height: height, threads: threads) { rows in
                    for y in rows {
                        let ym = max(0, y - 1) * width
                        let yc = y * width
                        let yp = min(height - 1, y + 1) * width
                        for x in 0..<width {
                            let xm = max(0, x - 1)
                            let xp = min(width - 1, x + 1)
                            let corners = input[ym + xm] + input[ym + xp] + input[yp + xm] + input[yp + xp]
                            let edges = (input[ym + x] + input[yc + xm] + input[yc + xp] + input[yp + x]) * 2
                            let center = input[yc + x]
                            let blurred = (corners + edges + center * 4) * (1.0 / 16.0)
                            let out = center + (center - blurred) * sharpen
                            dst[yc + x] = V3(max(0, out.x), max(0, out.y), max(0, out.z))
                        }
                    }
                }
            }
            working = next
        }

        if vignette > 0 || grain > 0 {
            let invRound: Float = 1 / roundness
            let invGrainSize: Float = 1 / grainSize
            let seedA: UInt64 = UInt64(grainSeed) &* 0x9E37_79B9_7F4A_7C15
            let seedB: UInt64 = UInt64(bitPattern: Int64(frameIndex)) &+ 0xBF58_476D_1CE4_E5B9
            let frameSeed: UInt64 = mix64(seedA ^ (seedB &* 0x94D0_49BB_1331_11EB))
            let interpolateGrain = grainSize > 1.0001
            working.withUnsafeMutableBufferPointer { buf in
                nonisolated(unsafe) let dst = buf
                parallelRows(height: height, threads: threads) { rows in
                    for y in rows {
                        let uy: Float = (Float(y) - cy) * invCy
                        let row = y * width
                        for x in 0..<width {
                            var c = dst[row + x]
                            if vignette > 0 {
                                let ux: Float = (Float(x) - cx) * invCx
                                let r2: Float = (ux * ux) * invRound + (uy * uy) * roundness
                                let dist: Float = r2.squareRoot() * 0.70710678
                                let v: Float = smoothstep(0.35, 1.0, dist)
                                c *= (1 - vignette * v)
                            }
                            if grain > 0 {
                                let n: Float
                                if interpolateGrain {
                                    n = grainValueBilinear(x: Float(x) * invGrainSize, y: Float(y) * invGrainSize, seed: frameSeed)
                                } else {
                                    let gx = Int64(floorf(Float(x) * invGrainSize))
                                    let gy = Int64(floorf(Float(y) * invGrainSize))
                                    n = grainNoise(gx: gx, gy: gy, seed: frameSeed)
                                }
                                let lum: Float = max(0, luminance(c, weights: weights))
                                let amp: Float = grain * (0.04 + 0.22 * min(lum, 4).squareRoot())
                                let delta: Float = n * amp
                                c = V3(max(0, c.x + delta), max(0, c.y + delta), max(0, c.z + delta))
                            }
                            dst[row + x] = c
                        }
                    }
                }
            }
        }

        if mode == .normal && opacity >= 1 && mask == nil { return working }
        return combineWithEffect(src: src, effect: working, width: width, height: height,
                                 blend: mode, opacity: opacity, mask: mask, threads: threads) { _, eff in eff }
    }

    // MARK: - Helpers

    private static func applyPointwise(src: [V3], width: Int, height: Int, blend mode: CompositeBlend,
                                       opacity: Float, mask: [Float]?, threads: Int?,
                                       _ op: @Sendable (V3) -> V3) -> [V3] {
        applyIndexed(src: src, width: width, height: height, blend: mode, opacity: opacity, mask: mask, threads: threads) { _, c in op(c) }
    }

    private static func applyIndexed(src: [V3], width: Int, height: Int, blend mode: CompositeBlend,
                                     opacity: Float, mask: [Float]?, threads: Int?,
                                     _ op: @Sendable (Int, V3) -> V3) -> [V3] {
        let count = width * height
        return [V3](unsafeUninitializedCapacity: count) { buf, initialized in
            nonisolated(unsafe) let dst = buf
            if let mask {
                parallelRows(height: height, threads: threads) { rows in
                    for y in rows {
                        let row = y * width
                        for x in 0..<width {
                            let i = row + x
                            let w = opacity * mask[i]
                            let base = src[i]
                            if w <= 0 {
                                dst[i] = base
                            } else {
                                dst[i] = mixMasked(base: base, effect: op(i, base), mode: mode, weight: w)
                            }
                        }
                    }
                }
            } else if mode == .normal && opacity >= 1 {
                parallelRows(height: height, threads: threads) { rows in
                    for y in rows {
                        let row = y * width
                        for x in 0..<width {
                            let i = row + x
                            dst[i] = op(i, src[i])
                        }
                    }
                }
            } else {
                parallelRows(height: height, threads: threads) { rows in
                    for y in rows {
                        let row = y * width
                        for x in 0..<width {
                            let i = row + x
                            let base = src[i]
                            dst[i] = mixMasked(base: base, effect: op(i, base), mode: mode, weight: opacity)
                        }
                    }
                }
            }
            initialized = count
        }
    }

    private static func combineWithEffect(src: [V3], effect: [V3], width: Int, height: Int,
                                          blend mode: CompositeBlend, opacity: Float, mask: [Float]?,
                                          threads: Int?,
                                          _ combine: @Sendable (V3, V3) -> V3) -> [V3] {
        let count = width * height
        return [V3](unsafeUninitializedCapacity: count) { buf, initialized in
            nonisolated(unsafe) let dst = buf
            parallelRows(height: height, threads: threads) { rows in
                for y in rows {
                    let row = y * width
                    for x in 0..<width {
                        let i = row + x
                        let base = src[i]
                        let w = mask.map { opacity * $0[i] } ?? opacity
                        if w <= 0 {
                            dst[i] = base
                        } else {
                            let eff = combine(base, effect[i])
                            dst[i] = mixMasked(base: base, effect: eff, mode: mode, weight: w)
                        }
                    }
                }
            }
            initialized = count
        }
    }

    private static func gaussianKernel(radius: Float) -> [Float] {
        let half = max(1, min(128, Int(ceilf(radius))))
        let sigma = max(0.25, radius / 2.5)
        let inv2s2: Float = -0.5 / (sigma * sigma)
        var kernel = [Float](repeating: 0, count: half * 2 + 1)
        var sum: Float = 0
        for k in -half...half {
            let fk = Float(k)
            let w = expf(fk * fk * inv2s2)
            kernel[k + half] = w
            sum += w
        }
        let invSum = 1 / sum
        for i in kernel.indices { kernel[i] *= invSum }
        return kernel
    }

    private static func gaussianBlurScalar(_ src: [Float], width: Int, height: Int, radius: Float,
                                           threads: Int?) -> [Float] {
        let kernel = gaussianKernel(radius: radius)
        let half = kernel.count >> 1
        var temp = [Float](repeating: 0, count: width * height)
        temp.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let dst = buf
            parallelRows(height: height, threads: threads) { rows in
                for y in rows {
                    let row = y * width
                    for x in 0..<width {
                        var sum: Float = 0
                        for k in -half...half {
                            let sx = min(width - 1, max(0, x + k))
                            sum += src[row + sx] * kernel[k + half]
                        }
                        dst[row + x] = sum
                    }
                }
            }
        }
        let horiz = temp
        var out = [Float](repeating: 0, count: width * height)
        out.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let dst = buf
            parallelRows(height: height, threads: threads) { rows in
                for y in rows {
                    let row = y * width
                    for x in 0..<width {
                        var sum: Float = 0
                        for k in -half...half {
                            let sy = min(height - 1, max(0, y + k))
                            sum += horiz[sy * width + x] * kernel[k + half]
                        }
                        dst[row + x] = clamp01(sum)
                    }
                }
            }
        }
        return out
    }

    private static func gaussianBlurRGB(_ src: [V3], width: Int, height: Int, radius: Float,
                                        threads: Int?) -> [V3] {
        let kernel = gaussianKernel(radius: radius)
        let half = kernel.count >> 1
        var temp = [V3](repeating: .zero, count: width * height)
        temp.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let dst = buf
            parallelRows(height: height, threads: threads) { rows in
                for y in rows {
                    let row = y * width
                    for x in 0..<width {
                        var sum = V3.zero
                        for k in -half...half {
                            let sx = min(width - 1, max(0, x + k))
                            sum += src[row + sx] * kernel[k + half]
                        }
                        dst[row + x] = sum
                    }
                }
            }
        }
        let horiz = temp
        var out = [V3](repeating: .zero, count: width * height)
        out.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let dst = buf
            parallelRows(height: height, threads: threads) { rows in
                for y in rows {
                    let row = y * width
                    for x in 0..<width {
                        var sum = V3.zero
                        for k in -half...half {
                            let sy = min(height - 1, max(0, y + k))
                            sum += horiz[sy * width + x] * kernel[k + half]
                        }
                        dst[row + x] = sum
                    }
                }
            }
        }
        return out
    }

    static func blurRGBFast(_ src: [V3], width: Int, height: Int, radius: Float,
                                    threads: Int?) -> [V3] {
        var cur = src
        var cw = width, ch = height
        var cr = radius
        var chain = [(Int, Int)]()
        while cr > 10 && cw >= 64 && ch >= 64 && chain.count < 4 {
            chain.append((cw, ch))
            let nw = max(1, cw >> 1)
            let nh = max(1, ch >> 1)
            cur = downsample2x(cur, width: cw, height: ch, outWidth: nw, outHeight: nh, threads: threads)
            cw = nw; ch = nh
            cr *= 0.5
        }
        cur = gaussianBlurRGB(cur, width: cw, height: ch, radius: max(1, cr), threads: threads)
        for (tw, th) in chain.reversed() {
            cur = upsampleBilinear(cur, width: cw, height: ch, outWidth: tw, outHeight: th, threads: threads)
            cw = tw; ch = th
        }
        return cur
    }

    private static func downsample2x(_ src: [V3], width: Int, height: Int, outWidth: Int, outHeight: Int,
                                     threads: Int?) -> [V3] {
        var out = [V3](repeating: .zero, count: outWidth * outHeight)
        out.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let dst = buf
            parallelRows(height: outHeight, threads: threads) { rows in
                for y in rows {
                    let sy0 = min(height - 1, y * 2) * width
                    let sy1 = min(height - 1, y * 2 + 1) * width
                    let drow = y * outWidth
                    for x in 0..<outWidth {
                        let sx0 = min(width - 1, x * 2)
                        let sx1 = min(width - 1, x * 2 + 1)
                        let sum = src[sy0 + sx0] + src[sy0 + sx1] + src[sy1 + sx0] + src[sy1 + sx1]
                        dst[drow + x] = sum * 0.25
                    }
                }
            }
        }
        return out
    }

    private static func upsampleBilinear(_ src: [V3], width: Int, height: Int, outWidth: Int, outHeight: Int,
                                         threads: Int?) -> [V3] {
        var out = [V3](repeating: .zero, count: outWidth * outHeight)
        let sxScale: Float = Float(width) / Float(outWidth)
        let syScale: Float = Float(height) / Float(outHeight)
        out.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let dst = buf
            parallelRows(height: outHeight, threads: threads) { rows in
                for y in rows {
                    let fy = (Float(y) + 0.5) * syScale - 0.5
                    let drow = y * outWidth
                    for x in 0..<outWidth {
                        let fx = (Float(x) + 0.5) * sxScale - 0.5
                        dst[drow + x] = sampleBilinearRGB(src, width: width, height: height, x: fx, y: fy)
                    }
                }
            }
        }
        return out
    }

    private static func renderStreaks(_ bright: [V3], width: Int, height: Int, radius: Float,
                                      count streakCount: Int, angleDeg: Float, threads: Int?) -> [V3] {
        var src = bright
        var cw = width, ch = height
        var cr = radius
        var downsampled = false
        if width * height > 256 * 256 && radius > 20 && width >= 64 && height >= 64 {
            let nw = width >> 1, nh = height >> 1
            src = downsample2x(bright, width: width, height: height, outWidth: nw, outHeight: nh, threads: threads)
            cw = nw; ch = nh
            cr = radius * 0.5
            downsampled = true
        }
        let steps = max(1, min(64, Int(ceilf(cr))))
        let stridePx: Float = max(1, cr / Float(steps))
        let fade: Float = expf(-3.5 / Float(steps))
        let baseAngle: Float = angleDeg * (Float.pi / 180)
        let stepAngle: Float = (2 * Float.pi) / Float(streakCount)
        var dirs = [(Float, Float)]()
        dirs.reserveCapacity(streakCount)
        for s in 0..<streakCount {
            let theta = baseAngle + Float(s) * stepAngle
            dirs.append((cosf(theta) * stridePx, sinf(theta) * stridePx))
        }
        var weights = [Float](repeating: 0, count: steps)
        var wCur: Float = fade
        var wSum: Float = 0
        for k in 0..<steps {
            let taper: Float = 1 - Float(k + 1) / Float(steps + 1)
            let w: Float = wCur * taper
            weights[k] = w
            wSum += w
            wCur *= fade
        }
        let norm: Float = 1 / max(1, wSum * Float(streakCount) * 0.35)
        let input = src
        let fixedW = cw, fixedH = ch
        let fixedDirs = dirs
        let fixedWeights = weights
        var out = [V3](repeating: .zero, count: fixedW * fixedH)
        out.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let dst = buf
            parallelRows(height: fixedH, threads: threads) { rows in
                for y in rows {
                    let row = y * fixedW
                    for x in 0..<fixedW {
                        var sum = V3.zero
                        let fx0 = Float(x), fy0 = Float(y)
                        for dir in fixedDirs {
                            let dx = dir.0, dy = dir.1
                            for k in 0..<steps {
                                let dist = Float(k + 1)
                                let sx = fx0 + dx * dist
                                let sy = fy0 + dy * dist
                                if sx < 0 || sy < 0 || sx > Float(fixedW - 1) || sy > Float(fixedH - 1) { break }
                                sum += sampleBilinearRGB(input, width: fixedW, height: fixedH, x: sx, y: sy) * fixedWeights[k]
                            }
                        }
                        dst[row + x] = sum * norm
                    }
                }
            }
        }
        if downsampled {
            return upsampleBilinear(out, width: cw, height: ch, outWidth: width, outHeight: height, threads: threads)
        }
        return out
    }

    @inline(__always) private static func sampleBilinearRGB(_ src: [V3], width: Int, height: Int, x: Float, y: Float) -> V3 {
        let cx = min(Float(width - 1), max(0, x))
        let cy = min(Float(height - 1), max(0, y))
        let x0 = Int(cx), y0 = Int(cy)
        let x1 = min(width - 1, x0 + 1), y1 = min(height - 1, y0 + 1)
        let fx = cx - Float(x0), fy = cy - Float(y0)
        let top = src[y0 * width + x0] * (1 - fx) + src[y0 * width + x1] * fx
        let bot = src[y1 * width + x0] * (1 - fx) + src[y1 * width + x1] * fx
        return top * (1 - fy) + bot * fy
    }

    @inline(__always) private static func sampleBilinearChannel(_ src: [V3], width: Int, height: Int,
                                                                x: Float, y: Float, channel: Int) -> Float {
        let cx = min(Float(width - 1), max(0, x))
        let cy = min(Float(height - 1), max(0, y))
        let x0 = Int(cx), y0 = Int(cy)
        let x1 = min(width - 1, x0 + 1), y1 = min(height - 1, y0 + 1)
        let fx = cx - Float(x0), fy = cy - Float(y0)
        let a = src[y0 * width + x0][channel]
        let b = src[y0 * width + x1][channel]
        let c = src[y1 * width + x0][channel]
        let d = src[y1 * width + x1][channel]
        let top = a + (b - a) * fx
        let bot = c + (d - c) * fx
        return top + (bot - top) * fy
    }

    @inline(__always) private static func mix64(_ z0: UInt64) -> UInt64 {
        var z = z0 &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    @inline(__always) private static func grainNoise(gx: Int64, gy: Int64, seed: UInt64) -> Float {
        let h0 = mix64(seed ^ UInt64(bitPattern: gx &* 0x517C_C1B7_2722_0A95) ^ UInt64(bitPattern: gy &* 0x2545_F491_4F6C_DD1D))
        let h1 = mix64(h0 ^ 0xA076_1D64_78BD_642F)
        let h2 = mix64(h1 ^ 0xE703_7ED1_A0B4_28DB)
        let scale: Float = 2.0 / 16_777_215.0
        let u0: Float = Float(h0 >> 40) * scale - 1
        let u1: Float = Float(h1 >> 40) * scale - 1
        let u2: Float = Float(h2 >> 40) * scale - 1
        return (u0 + u1 + u2) * 0.57735027
    }

    @inline(__always) private static func grainValueBilinear(x: Float, y: Float, seed: UInt64) -> Float {
        let fx = floorf(x), fy = floorf(y)
        let tx = x - fx, ty = y - fy
        let ix = Int64(fx), iy = Int64(fy)
        let n00 = grainNoise(gx: ix, gy: iy, seed: seed)
        let n10 = grainNoise(gx: ix + 1, gy: iy, seed: seed)
        let n01 = grainNoise(gx: ix, gy: iy + 1, seed: seed)
        let n11 = grainNoise(gx: ix + 1, gy: iy + 1, seed: seed)
        let top = n00 + (n10 - n00) * tx
        let bot = n01 + (n11 - n01) * tx
        return top + (bot - top) * ty
    }
}
