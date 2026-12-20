import Foundation

/// A single `(min, max)` amplitude peak bucket of a mono-folded audio waveform.
public struct WaveformPeak: Equatable, Sendable {
    public let min: Float
    public let max: Float

    public init(min: Float, max: Float) {
        self.min = min
        self.max = max
    }
}

/// Portable, deterministic peak-envelope extractor for `AudioClip` waveform display.
public enum EditWaveform {
    public static let maximumBuckets = 65_536

    /// Compute deterministic `(min, max)` mono-folded amplitude peaks for `clip` across
    /// `buckets` evenly spaced slices over `[trimStart, trimStart + durationSeconds)`.
    /// When `durationSeconds` is `nil`, uses the remainder of `clip` past `trimStart`.
    /// When `loop` is `true`, reads past the end wrap back to sample 0.
    /// Returns an empty array if `buckets <= 0` or `clip.frames.isEmpty`.
    public static func peaks(for clip: AudioClip, buckets: Int,
                             trimStart: Double = 0, durationSeconds: Double? = nil,
                             loop: Bool = false) -> [WaveformPeak] {
        let count = clip.frames.count
        guard buckets > 0, count > 0 else { return [] }
        let clampedBuckets = min(buckets, Self.maximumBuckets)
        let rate = Double(clip.sampleRate)
        let trim = trimStart.isFinite ? max(0, trimStart) : 0
        let span: Double
        if let durationSeconds, durationSeconds.isFinite {
            span = max(0, durationSeconds)
        } else {
            span = max(0, clip.duration - trim)
        }
        guard span > 0 else {
            return [WaveformPeak](repeating: WaveformPeak(min: 0, max: 0), count: clampedBuckets)
        }
        let startFrame = trim * rate
        let spanFrames = span * rate
        var result = [WaveformPeak]()
        result.reserveCapacity(clampedBuckets)
        let dCount = Double(count)
        @inline(__always) func mono(at index: Int) -> Float {
            let f = clip.frames[index]
            return 0.5 * (f.x + f.y)
        }
        var fullRange: WaveformPeak?
        for b in 0..<clampedBuckets {
            let f0 = startFrame + spanFrames * Double(b) / Double(clampedBuckets)
            let f1 = startFrame + spanFrames * Double(b + 1) / Double(clampedBuckets)
            let i0 = Int(f0.rounded(.down))
            let i1 = max(i0 + 1, Int(f1.rounded(.up)))
            if loop && (i1 - i0) >= count {
                if let cached = fullRange {
                    result.append(cached)
                } else {
                    var lo: Float = .infinity, hi: Float = -.infinity
                    for idx in 0..<count {
                        let s = mono(at: idx)
                        if s < lo { lo = s }
                        if s > hi { hi = s }
                    }
                    let peak = WaveformPeak(min: lo.isFinite ? lo : 0, max: hi.isFinite ? hi : 0)
                    fullRange = peak
                    result.append(peak)
                }
                continue
            }
            var lo: Float = .infinity
            var hi: Float = -.infinity
            for idx in i0..<i1 {
                let sample: Float
                if loop {
                    var wrapped = Double(idx).truncatingRemainder(dividingBy: dCount)
                    if wrapped < 0 { wrapped += dCount }
                    sample = mono(at: Int(wrapped) % count)
                } else if idx >= 0 && idx < count {
                    sample = mono(at: idx)
                } else {
                    sample = 0
                }
                if sample < lo { lo = sample }
                if sample > hi { hi = sample }
            }
            if !lo.isFinite || !hi.isFinite {
                result.append(WaveformPeak(min: 0, max: 0))
            } else {
                result.append(WaveformPeak(min: lo, max: hi))
            }
        }
        return result
    }
}
