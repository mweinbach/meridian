import Foundation

/// Deterministic fixed-resolution integrated time lookup table for `EditClip.speedCurve`.
///
/// The curve maps clip-local record ticks `t >= 0` to instantaneous speed in
/// `EditClip.speedRange` (`0.1...16.0`). Integrating `u(t) = ∫₀ᵗ speed(τ) dτ` with
/// composite Simpson quadrature over fixed segments yields the exact record duration
/// `T` where `u(T) == sourceCount`, followed by a strictly monotonic uniform lookup
/// table `cumulative[0...resolution]` so playback, rendering, audio resampling, and
/// conform exports agree identically on source time for every output instant.
public struct EditSpeedRamp: Sendable, Equatable {
    public static let minimumResolution = 1024
    public static let maximumResolution = 4096
    public static let maximumRecordTicks = 5_184_000
    private static let samplesPerKeySegment = 16
    private static let bisectionIterations = 48

    public let curve: Curve
    /// Exact source span length in ticks traversed over `0...duration`.
    public let sourceCount: Double
    /// Exact record duration in ticks where the integrated source offset equals `sourceCount`.
    public let duration: Double
    /// Number of uniform segments in `cumulative` (`cumulative.count == resolution + 1`).
    public let resolution: Int
    /// Cumulative source-tick offsets at `i * (duration / resolution)` for `i in 0...resolution`.
    public let cumulative: [Double]

    /// Average speed over the clip's record span (`sourceCount / duration`).
    public var averageSpeed: Double { duration > 0 ? sourceCount / duration : 1.0 }

    /// Build and strictly validate a speed ramp for `sourceCount` source ticks.
    public init(curve: Curve, sourceCount: Int) throws {
        guard sourceCount >= 1 else {
            throw TrackError("speedCurve requires at least one source tick")
        }
        if let problem = curve.problem {
            throw TrackError("speedCurve: \(problem)")
        }
        self.curve = curve
        let target = Double(sourceCount)
        self.sourceCount = target

        // Validate every authored key and interior segment samples first so overshoot
        // (e.g. aggressive Bezier handles or backIn/backOut easing) fails cleanly.
        for (i, key) in curve.keys.enumerated() {
            guard key.value.isFinite, EditClip.speedRange.contains(key.value) else {
                throw TrackError("speedCurve key \(i) value \(key.value) must be finite in 0.1...16.0")
            }
            if i + 1 < curve.keys.count {
                let next = curve.keys[i + 1]
                let span = next.tick - key.tick
                for s in 1..<Self.samplesPerKeySegment {
                    let t = key.tick + span * Double(s) / Double(Self.samplesPerKeySegment)
                    _ = try Self.checkedSpeed(curve, at: t)
                }
            }
        }
        _ = try Self.checkedSpeed(curve, at: 0)

        let limit = Double(Self.maximumRecordTicks)
        let exactDuration = try Self.solveDuration(curve: curve, targetSource: target, maxRecord: limit)
        guard exactDuration.isFinite, exactDuration > 0, exactDuration <= limit else {
            throw TrackError("speedCurve exceeds maximum clip duration of \(Self.maximumRecordTicks) ticks")
        }
        self.duration = exactDuration

        let rounded = max(1, Int(exactDuration.rounded()))
        let res = min(Self.maximumResolution, max(Self.minimumResolution, rounded <= Self.maximumResolution / 8 ? rounded * 8 : Self.maximumResolution))
        self.resolution = res

        var table = [Double]()
        table.reserveCapacity(res + 1)
        table.append(0)
        var acc = 0.0
        let allStops = Self.breakpoints(for: curve, from: 0, to: exactDuration)
        var stopCursor = 0
        for i in 0..<res {
            let t0 = exactDuration * Double(i) / Double(res)
            let t1 = exactDuration * Double(i + 1) / Double(res)
            while stopCursor < allStops.count && allStops[stopCursor] <= t0 { stopCursor += 1 }
            var cursor = t0
            var step = 0.0
            var j = stopCursor
            while j < allStops.count && allStops[j] < t1 {
                let bp = allStops[j]
                step += try Self.simpsonChecked(curve, from: cursor, to: bp)
                cursor = bp
                j += 1
            }
            step += try Self.simpsonChecked(curve, from: cursor, to: t1)
            acc += max(0, step)
            table.append(acc)
        }
        // Renormalize tiny quadrature residual so cumulative[res] == sourceCount exactly
        // while preserving strict monotonicity of every segment.
        if acc > 0 {
            let scale = target / acc
            for i in 1..<res {
                let scaled = table[i] * scale
                table[i] = max(table[i - 1], min(target, scaled))
            }
            table[res] = target
        }
        self.cumulative = table
    }

    /// Rounded whole-tick record length (at least 1 tick).
    public var recordLength: Int { max(1, Int(duration.rounded())) }

    /// Integrated source-tick offset for a clip-local record time `local >= 0`.
    /// Linearly interpolates between adjacent fixed-resolution LUT entries so the
    /// mapping is strictly monotonic even across `constant`-interpolated speed jumps.
    public func sourceOffset(at local: Double) -> Double {
        if local <= 0 { return 0 }
        if local <= duration {
            let u = local * Double(resolution) / duration
            let idx = Int(u.rounded(.down))
            if idx >= resolution { return sourceCount }
            if idx < 0 { return 0 }
            let frac = u - Double(idx)
            let a = cumulative[idx]
            let b = cumulative[idx + 1]
            return a + (b - a) * frac
        }
        return sourceCount + tailOffset(after: local - duration)
    }

    /// Integrated source-tick advance `delta` record ticks past the clip's exact out point.
    public func tailOffset(after delta: Double) -> Double {
        if delta <= 0 { return 0 }
        let end = duration + delta
        let maxStep = max(Self.integrationStep(for: delta), delta / Double(Self.maximumResolution))
        let stops = Self.breakpoints(for: curve, from: duration, to: end)
        var acc = 0.0
        for s in 0..<(stops.count - 1) {
            let segStart = stops[s], segEnd = stops[s + 1]
            let segLen = segEnd - segStart
            guard segLen > 0 else { continue }
            let count = max(1, Int((segLen / maxStep).rounded(.up)))
            for k in 0..<count {
                let t0 = segStart + segLen * Double(k) / Double(count)
                let t1 = segStart + segLen * Double(k + 1) / Double(count)
                acc += Self.simpsonClamped(curve, from: t0, to: t1)
            }
        }
        return acc
    }

    /// Validate that the speed curve stays finite and within `EditClip.speedRange`
    /// across a dissolve tail of `recordTicks` past the clip's out point.
    public func validateTail(recordTicks: Int) throws {
        guard recordTicks > 0 else { return }
        let delta = Double(recordTicks)
        let end = duration + delta
        let maxStep = max(Self.integrationStep(for: delta), delta / Double(Self.maximumResolution))
        let stops = Self.breakpoints(for: curve, from: duration, to: end)
        for s in 0..<(stops.count - 1) {
            let segStart = stops[s], segEnd = stops[s + 1]
            let segLen = segEnd - segStart
            guard segLen > 0 else { continue }
            let count = max(1, Int((segLen / maxStep).rounded(.up)))
            for k in 0..<count {
                let t0 = segStart + segLen * Double(k) / Double(count)
                let t1 = segStart + segLen * Double(k + 1) / Double(count)
                _ = try Self.simpsonChecked(curve, from: t0, to: t1)
            }
        }
    }

    private static func isCyclic(_ mode: Extrapolation?) -> Bool {
        mode == .cycle || mode == .cycleOffset || mode == .pingPong
    }

    /// Right-hand limit `lim_{τ -> tick⁺} curve(τ)` over `[tick, upTo]`.
    private static func rawRightLimit(_ curve: Curve, at tick: Double, upTo: Double) -> Double {
        if let first = curve.keys.first, tick < first.tick, curve.before == .pingPong {
            return curve.value(at: min(upTo, tick.nextUp))
        }
        if let last = curve.keys.last, tick >= last.tick, curve.after == .pingPong {
            return curve.value(at: min(upTo, tick.nextUp))
        }
        if let last = curve.keys.last, tick == last.tick, (curve.after == .cycle || curve.after == .cycleOffset) {
            return curve.value(at: min(upTo, tick.nextUp))
        }
        return curve.value(at: tick)
    }

    /// Left-hand limit `lim_{τ -> tick⁻} curve(τ)` over `[downTo, tick]`.
    private static func rawLeftLimit(_ curve: Curve, at tick: Double, downTo: Double) -> Double {
        guard let first = curve.keys.first, let last = curve.keys.last else { return 0 }
        if tick > first.tick && tick <= last.tick {
            let i = curve.segment(containing: tick)
            if i > 0 && curve.keys[i].tick == tick && curve.keys[i - 1].shape == .constant {
                return curve.keys[i - 1].value
            }
            return curve.value(at: tick)
        }
        if tick <= first.tick && isCyclic(curve.before) {
            return curve.value(at: max(downTo, tick.nextDown))
        }
        if tick > last.tick && isCyclic(curve.after) {
            return curve.value(at: max(downTo, tick.nextDown))
        }
        return curve.value(at: tick)
    }

    private static func clamped(_ v: Double) -> Double {
        guard v.isFinite else { return EditClip.speedRange.lowerBound }
        return min(EditClip.speedRange.upperBound, max(EditClip.speedRange.lowerBound, v))
    }

    private static func checked(_ v: Double, at tick: Double) throws -> Double {
        guard v.isFinite, EditClip.speedRange.contains(v) else {
            throw TrackError("speedCurve value \(v) at tick \(String(format: "%.3f", tick)) must be finite in 0.1...16.0")
        }
        return v
    }

    /// Evaluate the curve at `tick` and reject non-finite or out-of-range speeds.
    private static func checkedSpeed(_ curve: Curve, at tick: Double) throws -> Double {
        try checked(curve.value(at: tick), at: tick)
    }

    private static func simpsonChecked(_ curve: Curve, from t0: Double, to t1: Double) throws -> Double {
        guard t1 > t0 else { return 0 }
        let tm = 0.5 * (t0 + t1)
        let f0 = try checked(rawRightLimit(curve, at: t0, upTo: t1), at: t0)
        let fm = try checked(curve.value(at: tm), at: tm)
        let f1 = try checked(rawLeftLimit(curve, at: t1, downTo: t0), at: t1)
        return ((t1 - t0) / 6.0) * (f0 + 4.0 * fm + f1)
    }

    private static func simpsonClamped(_ curve: Curve, from t0: Double, to t1: Double) -> Double {
        guard t1 > t0 else { return 0 }
        let tm = 0.5 * (t0 + t1)
        let f0 = clamped(rawRightLimit(curve, at: t0, upTo: t1))
        let fm = clamped(curve.value(at: tm))
        let f1 = clamped(rawLeftLimit(curve, at: t1, downTo: t0))
        return ((t1 - t0) / 6.0) * (f0 + 4.0 * fm + f1)
    }

    /// Sorted breakpoint ticks partitioning `[start, end]` at every key (and cyclic wrap boundary).
    private static func breakpoints(for curve: Curve, from start: Double, to end: Double) -> [Double] {
        var stops = [Double]()
        stops.append(start)
        for key in curve.keys where key.tick > start && key.tick < end {
            stops.append(key.tick)
        }
        let period = curve.period
        if period > 0, let first = curve.keys.first, let last = curve.keys.last {
            func appendCycles(from lo: Double, to hi: Double, mode: Extrapolation?) {
                guard hi > lo, isCyclic(mode), (hi - lo) / period <= 512 else { return }
                let n0 = Int(((lo - first.tick) / period).rounded(.down))
                let n1 = Int(((hi - first.tick) / period).rounded(.up))
                for n in n0...n1 {
                    let base = first.tick + Double(n) * period
                    let reversed = mode == .pingPong && (n & 1) != 0
                    if base > lo && base < hi { stops.append(base) }
                    for key in curve.keys {
                        let offset = key.tick - first.tick
                        let t = base + (reversed ? period - offset : offset)
                        if t > lo && t < hi { stops.append(t) }
                    }
                }
            }
            if start < first.tick { appendCycles(from: start, to: min(end, first.tick), mode: curve.before) }
            if end > last.tick { appendCycles(from: max(start, last.tick), to: end, mode: curve.after) }
        }
        stops.append(end)
        stops.sort()
        var unique = [Double]()
        unique.reserveCapacity(stops.count)
        for t in stops {
            if unique.last != t { unique.append(t) }
        }
        return unique
    }

    private static func integrationStep(for span: Double) -> Double {
        if span <= 1024 { return 0.25 }
        if span <= 16_384 { return 1.0 }
        return max(1.0, (span / 16_384.0).rounded(.up))
    }

    /// Integrate `curve` forward from `0` across key breakpoints until reaching `targetSource`.
    private static func solveDuration(curve: Curve, targetSource: Double, maxRecord: Double) throws -> Double {
        // Upper bound on search window given minimum allowed speed 0.1x.
        let searchLimit = min(maxRecord + 1.0, targetSource / EditClip.speedRange.lowerBound + 1.0)
        let stops = breakpoints(for: curve, from: 0, to: searchLimit)

        let maxStep = integrationStep(for: targetSource)
        var acc = 0.0
        for s in 0..<(stops.count - 1) {
            let segStart = stops[s]
            let segEnd = stops[s + 1]
            let segLen = segEnd - segStart
            guard segLen > 0 else { continue }
            let count = max(1, Int((segLen / maxStep).rounded(.up)))
            for k in 0..<count {
                let t0 = segStart + segLen * Double(k) / Double(count)
                let t1 = segStart + segLen * Double(k + 1) / Double(count)
                let area = try simpsonChecked(curve, from: t0, to: t1)
                if acc + area >= targetSource {
                    let remaining = targetSource - acc
                    let f0 = clamped(rawRightLimit(curve, at: t0, upTo: t1))
                    var lo = t0, hi = t1
                    for _ in 0..<bisectionIterations {
                        let mid = 0.5 * (lo + hi)
                        let mm = 0.5 * (t0 + mid)
                        let sub = ((mid - t0) / 6.0) * (f0 + 4.0 * clamped(curve.value(at: mm)) + clamped(rawLeftLimit(curve, at: mid, downTo: t0)))
                        if sub < remaining { lo = mid } else { hi = mid }
                    }
                    let solved = 0.5 * (lo + hi)
                    if solved > maxRecord {
                        throw TrackError("speedCurve exceeds maximum clip duration of \(Self.maximumRecordTicks) ticks")
                    }
                    return solved
                }
                acc += area
            }
        }
        throw TrackError("speedCurve exceeds maximum clip duration of \(Self.maximumRecordTicks) ticks")
    }
}
