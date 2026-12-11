import Foundation

extension MaterialRecipe {
    /// Cubic interpolation keeps the derivative continuous at the tile
    /// boundary and between spectral samples on a high-resolution bake.
    private func rippleBand(_ point: V2) -> V2 {
        let n = WindSea.side, tiles = WindSea.rippleHeights
        let sample = point * Float(n)
        let i = Int(floorf(sample.x)), j = Int(floorf(sample.y))
        let u = sample.x - Float(i), v = sample.y - Float(j)
        func curve(_ a: V2, _ b: V2, _ c: V2, _ d: V2, _ t: Float) -> V2 {
            let slope = (c - a) * 0.5
            let bend = 2 * c - 2.5 * b + a - 0.5 * d
            let cubic = (d - a) * 0.5 + (b - c) * 1.5
            return b + (slope + (bend + cubic * t) * t) * t
        }
        func row(_ y: Int) -> V2 {
            let base = (y & (n - 1)) * n
            return curve(tiles[base + ((i - 1) & (n - 1))], tiles[base + (i & (n - 1))],
                         tiles[base + ((i + 1) & (n - 1))], tiles[base + ((i + 2) & (n - 1))], u)
        }
        return curve(row(j - 1), row(j), row(j + 1), row(j + 2), v)
    }

    /// A repeating short-wave height field. Foam belongs to the dynamic
    /// interface, so the pigment contains no painted whitecaps or glints.
    func waterRipple(_ u: Float, _ v: Float) -> Texel {
        let x = u - floorf(u), z = v - floorf(v)
        let swell = noise(x, z, 4, 4), eddy = noise(z + 0.38, x, 8, 4)
        let warp = noise(x, z, 16, 8)
        let origin = V2(Float(seed & 65535), Float(seed >> 16)) / 65536
        let q = V2(x + 0.031 * eddy + 0.008 * warp, z + 0.04 * swell - 0.005 * warp) + origin
        let main = rippleBand(q)
        var elevation = 0.096 * main.y + 0.043 * main.x
        // The secondary fetch crosses the wind direction. Integer changes
        // of basis preserve tileability without a diagonal repeat seam.
        if size >= 128 {
            let crossing = rippleBand(V2(2*q.x + q.y, 2*q.y - q.x) + V2(0.52,0.13))
            elevation += 0.032 * crossing.x * softwareSmooth(100, 320, Float(size))
            elevation += 0.014 * crossing.y * softwareSmooth(256, 640, Float(size))
        }
        let variation = 0.64 * swell + 0.36 * eddy
        let suspended = wear * (0.5 + 0.5 * variation)
        let tint = color * (1 + 0.045 * variation) * (1 - V3(0.02, 0.085, 0.14) * suspended)
        let finish = roughness + 0.015 * eddy + 0.032 * suspended
        return Texel(base: tint, height: elevation * (1 + 0.32 * swell),
                     ao: 1, roughness: finish, metallic: 0)
    }
}
