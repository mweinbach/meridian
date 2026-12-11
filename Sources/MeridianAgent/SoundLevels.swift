import Foundation

/// Measure the exact stereo PCM emitted by GameSound.wave, including its
/// 16-bit quantization. Silent channels omit dBFS instead of encoding -∞.
struct SoundLevels: Encodable {
    static let sampleRate = 48_000

    struct Window: Encodable {
        let startSeconds, durationSeconds, monoRMSdBFS: Double
    }

    let silent: Bool
    let fullScaleSamples: Int
    let samplePeakdBFS, leftRMSdBFS, rightRMSdBFS, monoRMSdBFS, correlation: Double?
    let loudestWindow: Window?

    init(preview wave: Data, frames: Int) {
        let hop = Self.sampleRate / 20, window = 5 * hop
        var left = 0.0, right = 0.0, cross = 0.0, mono = 0.0, peak = 0.0
        var rails = 0, start = 0, best = 0.0, rolling = 0.0
        var bins = [Double](repeating: 0, count: 5)
        // Only consume the trailing interleaved sample payload. This is
        // the engine's own writer, not a general RIFF file decoder.
        wave.withUnsafeBytes { pcm in
            let first = pcm.count - frames * 4
            for base in stride(from: 0, to: frames, by: hop) {
                let end = min(frames, base + hop)
                var power = 0.0
                for i in base..<end {
                    let offset = first + 4 * i
                    let l = Double(Int16(littleEndian: pcm.loadUnaligned(fromByteOffset: offset, as: Int16.self)))
                    let r = Double(Int16(littleEndian: pcm.loadUnaligned(fromByteOffset: offset+2, as: Int16.self)))
                    left += l*l
                    right += r*r
                    cross += l*r
                    power += (l+r)*(l+r)
                    peak = max(peak, abs(l), abs(r))
                    if l == -32768 || l == 32767 { rails += 1 }
                    if r == -32768 || r == 32767 { rails += 1 }
                }
                mono += power
                guard end - base == hop else { continue }
                let slot = (base / hop) % bins.count
                rolling += power - bins[slot]
                bins[slot] = power
                if end >= window && rolling > best {
                    best = rolling
                    start = end - window
                }
            }
        }
        func rms(_ sum: Double, _ count: Int) -> Double? {
            sum > 0 ? 10 * log10(sum / Double(count) / (32768 * 32768)) : nil
        }
        silent = peak == 0
        fullScaleSamples = rails
        samplePeakdBFS = rms(peak * peak, 1)
        leftRMSdBFS = rms(left, frames)
        rightRMSdBFS = rms(right, frames)
        monoRMSdBFS = rms(mono * 0.25, frames)
        correlation = left > 0 && right > 0 ? min(1, max(-1, cross / sqrt(left * right))) : nil
        let length = min(window, frames), rate = Double(Self.sampleRate)
        let energy = frames < window ? mono : best
        loudestWindow = rms(energy * 0.25, length).map {
            Window(startSeconds: Double(start) / rate, durationSeconds: Double(length) / rate, monoRMSdBFS: $0)
        }
    }
}
