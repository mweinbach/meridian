import Foundation

/// Signed time difference in samples between two ears. A 17 cm baseline
/// at the coldest supported air temperature still fits the 32-sample tap.
struct EarDelay: Sendable {
    private var samples = SIMD32<Float>.zero
    private var head = 0

    mutating func stereo(_ x: Float, offset: Float) -> V2 {
        samples[head] = x
        let frames = Int(abs(offset)), t = abs(offset) - Float(frames)
        let a = samples[(head - frames) & 31], b = samples[(head - frames - 1) & 31]
        let delayed = a + t * (b - a)
        head = (head + 1) & 31
        return offset > 0 ? V2(delayed, x) : V2(x, delayed)
    }
}
