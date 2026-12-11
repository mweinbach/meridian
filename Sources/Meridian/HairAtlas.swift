import Foundation

public extension HairGroom {
    /// Eight tapered groups of pigmented fibers in one cutout map. Draw
    /// their coverage in linear, premultiplied space to preserve wispy ends.
    static func atlasPNG(size: Int = 1024, seed: UInt32 = 1,
                         color: V3 = V3(0.048, 0.017, 0.008)) throws -> Data {
        guard [512, 1024, 2048].contains(size), (0..<3).allSatisfy({ (0...1).contains(color[$0]) }) else {
            throw ModelingError("Choose a 512, 1024 or 2048 pixel hair atlas and linear color in 0...1")
        }
        let width = size / 8
        var rng = SceneryRandom(seed)
        var data = [UInt8](repeating: 0, count: size * size * 4)
        let counts = [196, 166, 149, 124, 91, 57, 27, 11]
        for column in 0..<8 {
            var map = [V4](repeating: .zero, count: width * size)
            let count = counts[column]
            let tone: Float = [0.57, 0.78, 1.04, 1.29, 0.93, 1.12, 1.24, 1.39][column]
            for _ in 0..<count {
                let group = (column % 3) + 3
                let root = 0.037 + rng.unit() * 0.926
                let bundle = (floorf(root * Float(group)) + 0.5) / Float(group)
                let across = rng.signed() * (column < 5 ? 0.065 : 0.17)
                let end = 0.69 + 0.309 * powf(rng.unit(), 0.6)
                let phase = rng.unit() * 6.2831853
                let waviness = 0.008 + rng.unit() * (column < 5 ? 0.025 : 0.058)
                let freq = 5.5 + 5 * rng.unit()
                let breadth = Float(width) * (0.0033 + 0.0035 * rng.unit())
                let brightness = exp2f(1.18 * rng.signed() + 0.36 * sinf(root * 41))
                let tint = V3(1 + rng.signed() * 0.1, 1, 1 + rng.signed() * 0.18)
                let base = color * tint * (tone * brightness)
                for row in 0..<Int(end * Float(size)) {
                    let t = (Float(row) + 0.5) / Float(size)
                    let fraction = t / end
                    let clump = 0.62 * fraction * fraction
                    let smooth = root + (bundle - root) * clump + t * across
                    let curl = sinf(phase + freq * t) * waviness + sinf(29 * t + phase) * 0.0032
                    let center = (smooth + curl * (0.3 + t)) * Float(width)
                    let radius = breadth * (1 - 0.87 * powf(fraction, 5))
                    let start = max(1, Int(floorf(center - radius)))
                    let stop = min(width - 2, Int(ceilf(center + radius)))
                    if stop < start { continue }
                    let pigment = base * ((0.45 + 0.61 * sqrtf(t)) * (1 + 0.07 * sinf(phase + 24*t)))
                    for x in start...stop {
                        let l = max(center - radius, Float(x)), r = min(center + radius, Float(x + 1))
                        let alpha = saturate(r - l) * 0.96
                        let i = (size - 1 - row) * width + x
                        map[i] = map[i] * (1 - alpha) + V4(pigment * alpha, alpha)
                    }
                }
            }
            for j in 0..<size {
                for x in 0..<width {
                    let c = map[j * width + x]
                    let base = c.w > 0 ? V3(c.x, c.y, c.z) / c.w : color * tone
                    let i = (j * size + width * column + x) * 4
                    data[i] = pngByte(base.x, sRGB: true)
                    data[i + 1] = pngByte(base.y, sRGB: true)
                    data[i + 2] = pngByte(base.z, sRGB: true)
                    data[i + 3] = pngByte(c.w)
                }
            }
        }
        return HDRFrame.png(width: size, height: size, components: 4, bytes: data)
    }
}
