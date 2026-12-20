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
        for i in 0..<res {
            let t0 = exactDuration * Double(i) / Double(res)
            let t1 = exactDuration * Double(i + 1) / Double(res)
            let tm = 0.5 * (t0 + t1)
            let f0 = try Self.checkedSpeed(curve, at: t0)
            let fm = try Self.checkedSpeed(curve, at: tm)
            let f1 = try Self.checkedSpeed(curve, at: t1)
            let step = ((t1 - t0) / 6.0) * (f0 + 4.0 * fm + f1)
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
        let segments = max(1, min(Self.maximumResolution, Int((delta / Self.integrationStep(for: delta)).rounded(.up))))
        let h = delta / Double(segments)
        var acc = 0.0
        for i in 0..<segments {
            let t0 = duration + Double(i) * h
            let t1 = duration + Double(i + 1) * h
            let tm = 0.5 * (t0 + t1)
            let f0 = Self.clampedSpeed(curve, at: t0)
            let fm = Self.clampedSpeed(curve, at: tm)
            let f1 = Self.clampedSpeed(curve, at: t1)
            acc += (h / 6.0) * (f0 + 4.0 * fm + f1)
        }
        return acc
    }

    /// Validate that the speed curve stays finite and within `EditClip.speedRange`
    /// across a dissolve tail of `recordTicks` past the clip's out point.
    public func validateTail(recordTicks: Int) throws {
        guard recordTicks > 0 else { return }
        let delta = Double(recordTicks)
        let segments = max(1, min(Self.maximumResolution, Int((delta / Self.integrationStep(for: delta)).rounded(.up))))
        let h = delta / Double(segments)
        for i in 0..<segments {
            let t0 = duration + Double(i) * h
            let t1 = duration + Double(i + 1) * h
            let tm = 0.5 * (t0 + t1)
            _ = try Self.checkedSpeed(curve, at: t0)
            _ = try Self.checkedSpeed(curve, at: tm)
            _ = try Self.checkedSpeed(curve, at: t1)
        }
    }

    /// Evaluate the curve at `tick` and clamp into `EditClip.speedRange`.
    private static func clampedSpeed(_ curve: Curve, at tick: Double) -> Double {
        let v = curve.value(at: tick)
        guard v.isFinite else { return EditClip.speedRange.lowerBound }
        return min(EditClip.speedRange.upperBound, max(EditClip.speedRange.lowerBound, v))
    }

    /// Evaluate the curve at `tick` and reject non-finite or out-of-range speeds.
    private static func checkedSpeed(_ curve: Curve, at tick: Double) throws -> Double {
        let v = curve.value(at: tick)
        guard v.isFinite, EditClip.speedRange.contains(v) else {
            throw TrackError("speedCurve value \(v) at tick \(String(format: "%.3f", tick)) must be finite in 0.1...16.0")
        }
        return v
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
        var stops = [Double]()
        stops.append(0)
        for key in curve.keys where key.tick > 0 && key.tick < searchLimit {
            stops.append(key.tick)
        }
        stops.append(searchLimit)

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
                let tm = 0.5 * (t0 + t1)
                let f0 = try checkedSpeed(curve, at: t0)
                let fm = try checkedSpeed(curve, at: tm)
                let f1 = try checkedSpeed(curve, at: t1)
                let area = ((t1 - t0) / 6.0) * (f0 + 4.0 * fm + f1)
                if acc + area >= targetSource {
                    let remaining = targetSource - acc
                    var lo = t0, hi = t1
                    for _ in 0..<bisectionIterations {
                        let mid = 0.5 * (lo + hi)
                        let mm = 0.5 * (t0 + mid)
                        let sub = ((mid - t0) / 6.0) * (f0 + 4.0 * clampedSpeed(curve, at: mm) + clampedSpeed(curve, at: mid))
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
