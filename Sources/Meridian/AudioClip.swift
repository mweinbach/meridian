import Foundation

/// Immutable resident audio. Samples stay at their source rate. The mixer
/// interpolates in fractional source frames, including across a loop seam.
public final class AudioClip: Sendable {
    public enum Failure: Error, Equatable { case invalidWave, unsupportedFormat, invalidSamples }
    public let sampleRate: Int
    public let frames: [V2]
    public var duration: Double { Double(frames.count) / Double(sampleRate) }

    public init(sampleRate: Int, frames: [V2]) throws {
        guard (8000...192000).contains(sampleRate), !frames.isEmpty,
              frames.count <= Self.maximumFrames, frames.allSatisfy({ abs($0.x) <= 1 && abs($0.y) <= 1 })
        else { throw Failure.invalidSamples }
        self.sampleRate = sampleRate
        self.frames = frames
    }

    // Keep the decoded footprint of a single resident clip below 128 MiB.
    private static let maximumFrames = 16 * 1024 * 1024

    /// RIFF/WAVE mono or stereo 8/16/24/32-bit PCM and IEEE float32. Unknown
    /// chunks are skipped with RIFF's odd-byte padding, including before fmt.
    public init(wave data: Data) throws {
        let result: (Int, [V2]) = try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            func u16(_ i: Int) -> Int { Int(bytes[i]) | (Int(bytes[i + 1]) << 8) }
            func u32(_ i: Int) -> Int { u16(i) | (u16(i + 2) << 16) }
            guard bytes.count >= 12, u32(0) == 0x46464952, u32(8) == 0x45564157 else { throw Failure.invalidWave }
            let end = u32(4) + 8
            guard end >= 12, end <= bytes.count else { throw Failure.invalidWave }
            var fmt: Int?, payload: Range<Int>?, i = 12
            while i < end {
                guard i + 8 <= end else { throw Failure.invalidWave }
                let id = u32(i), length = u32(i + 4)
                let start = i + 8, limit = start + length
                i = limit + (length & 1)
                guard i <= end else { throw Failure.invalidWave }
                switch id {
                case 0x20746d66:
                    guard fmt == nil, length >= 16 else { throw Failure.invalidWave }
                    fmt = start
                case 0x61746164:
                    guard payload == nil, length > 0 else { throw Failure.invalidWave }
                    payload = start..<limit
                default: break
                }
            }
            guard let f = fmt, let range = payload else { throw Failure.invalidWave }
            let type = u16(f), channels = u16(f + 2), rate = u32(f + 4)
            let align = u16(f + 12), bits = u16(f + 14), size = bits / 8
            guard (1...2).contains(channels), (8000...192000).contains(rate),
                  (type == 1 && [8, 16, 24, 32].contains(bits)) || (type == 3 && bits == 32)
            else { throw Failure.unsupportedFormat }
            guard align == size * channels, u32(f + 8) == rate * align,
                  range.count.isMultiple(of: align), range.count / align <= Self.maximumFrames
            else { throw Failure.invalidWave }
            func sample(_ index: Int) throws -> Float {
                switch bits {
                case 8: return Float(Int(bytes[index]) - 128) / 128
                case 16: return Float(Int16(truncatingIfNeeded: u16(index))) / 32768
                case 24:
                    let hi = Int(Int8(bitPattern: bytes[index + 2]))
                    return Float((hi << 16) | u16(index)) / 8388608
                default:
                    let word = UInt32(u32(index))
                    if type == 1 { return Float(Int32(bitPattern: word)) / 2147483648 }
                    let value = Float(bitPattern: word)
                    guard value.isFinite else { throw Failure.invalidSamples }
                    return min(1, max(-1, value))
                }
            }
            var frames: [V2] = []
            frames.reserveCapacity(range.count / align)
            for offset in stride(from: range.lowerBound, to: range.upperBound, by: align) {
                let left = try sample(offset)
                let right = channels == 1 ? left : try sample(offset + size)
                frames.append(V2(left, right))
            }
            return (rate, frames)
        }
        (sampleRate, frames) = result
    }
}
