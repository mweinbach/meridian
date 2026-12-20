import Foundation

/// Validation error for `noiseThreshold` and `minSamples` adaptive sampling parameters.
public struct AdaptiveSamplingError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Deterministic per-pixel adaptive path-tracing configuration.
///
/// Tracks Welford online luminance mean and variance per pixel and evaluates
/// convergence at fixed intervals (`checkInterval`, plus `minSamples` itself)
/// once a pixel reaches `max(2, minSamples)`. Halted pixels skip remaining
/// samples and record their exact sample count, so identical input produces
/// identical output regardless of thread count or GPU batch size.
public struct AdaptiveSampling: Equatable, Sendable {
    public static let thresholdRange: ClosedRange<Float> = 0.0001...1.0
    public static let defaultMinSamples = 16
    public static let checkInterval = 4
    /// Floor on the luminance denominator so pure-black pixels converge cleanly
    /// instead of spending the entire sample budget on zero-valued variance.
    public static let luminanceFloor: Float = 0.01

    public let noiseThreshold: Float
    public let minSamples: Int

    public init(noiseThreshold: Float, minSamples: Int) {
        self.noiseThreshold = noiseThreshold
        self.minSamples = minSamples
    }

    /// Validate optional adaptive fields against `samples`. Returns `nil` when
    /// `noiseThreshold` is `nil` (adaptive sampling disabled).
    public static func resolve(noiseThreshold: Float?, minSamples: Int?, samples: Int) throws -> AdaptiveSampling? {
        guard let threshold = noiseThreshold else {
            if let minSamples {
                throw AdaptiveSamplingError("minSamples (\(minSamples)) requires noiseThreshold to be set")
            }
            return nil
        }
        guard threshold.isFinite, thresholdRange.contains(threshold) else {
            throw AdaptiveSamplingError(
                "noiseThreshold is \(threshold); expected a finite value in \(thresholdRange.lowerBound)...\(thresholdRange.upperBound)"
            )
        }
        let resolvedMin = minSamples ?? min(samples, defaultMinSamples)
        guard (1...samples).contains(resolvedMin) else {
            throw AdaptiveSamplingError("minSamples is \(resolvedMin); expected 1...\(samples) (at most samples)")
        }
        return AdaptiveSampling(noiseThreshold: threshold, minSamples: resolvedMin)
    }

    /// Clamp an optional `minSamples` down to a reduced per-stratum budget
    /// (for example when splitting samples across `shutterSamples`).
    public static func clampedMinSamples(_ minSamples: Int?, for samples: Int) -> Int? {
        guard let minSamples else { return nil }
        return max(1, min(samples, minSamples))
    }

    /// Returns `true` when `count` is a scheduled convergence checkpoint and
    /// the relative standard error of the luminance mean meets `noiseThreshold`.
    @inline(__always)
    func hasConverged(mean: Float, m2: Float, count: Int) -> Bool {
        let floorCount = max(2, minSamples)
        guard count >= floorCount else { return false }
        guard count == floorCount || count % Self.checkInterval == 0 else { return false }
        let variance = max(0, m2) / Float(count - 1)
        let stdErr = (variance / Float(count)).squareRoot()
        let scale = max(mean, Self.luminanceFloor)
        return stdErr / scale <= noiseThreshold
    }
}

/// Summary metrics reported after an adaptive path-traced frame completes.
public struct AdaptiveStats: Codable, Equatable, Sendable {
    public let averageSamples: Double
    public let convergedFraction: Double
    public let minSamples: Int
    public let maxSamples: Int

    public init(averageSamples: Double, convergedFraction: Double, minSamples: Int, maxSamples: Int) {
        self.averageSamples = averageSamples
        self.convergedFraction = convergedFraction
        self.minSamples = minSamples
        self.maxSamples = maxSamples
    }

    static func summarize(totalSamples: UInt64, convergedPixels: UInt64, pixelCount: Int,
                          minSamples: Int, maxSamples: Int) -> AdaptiveStats {
        let denom = Double(max(1, pixelCount))
        return AdaptiveStats(
            averageSamples: Double(totalSamples) / denom,
            convergedFraction: Double(convergedPixels) / denom,
            minSamples: minSamples,
            maxSamples: maxSamples
        )
    }
}
