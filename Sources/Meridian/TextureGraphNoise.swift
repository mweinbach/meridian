import Foundation

/// Periodic noise on whole-number lattices. Inputs are in lattice units
/// (u times the period), so every function repeats exactly once per tile.
enum TextureNoise {
    @inline(__always) static func wrap(_ i: Int, _ p: Int) -> Int {
        let r = i % p
        return r < 0 ? r + p : r
    }

    @inline(__always) static func fade(_ t: Float) -> Float { t * t * t * (t * (t * 6 - 15) + 10) }

    private static let directions: [SIMD2<Float>] = (0..<16).map {
        let a = (Float($0) + 0.5) * (.pi / 8)
        return SIMD2(cosf(a), sinf(a))
    }

    @inline(__always) private static func gradient(_ x: Int, _ y: Int, _ seed: UInt32) -> SIMD2<Float> {
        directions[Int(TextureHash.cell(x, y, seed) & 15)]
    }

    /// Smoothly interpolated random values, -1...1.
    static func value(_ x: Float, _ y: Float, _ px: Int, _ py: Int, _ seed: UInt32) -> Float {
        let fx = floorf(x), fy = floorf(y)
        let i = wrap(Int(fx), px), j = wrap(Int(fy), py), i1 = i + 1 == px ? 0 : i + 1, j1 = j + 1 == py ? 0 : j + 1
        let s = fade(x - fx), t = fade(y - fy)
        func h(_ a: Int, _ b: Int) -> Float { TextureHash.unit(TextureHash.cell(a, b, seed)) * 2 - 1 }
        let a = h(i, j) + (h(i1, j) - h(i, j)) * s
        let b = h(i, j1) + (h(i1, j1) - h(i, j1)) * s
        return a + (b - a) * t
    }

    /// Gradient noise with sixteen directions, about -1...1.
    static func perlin(_ x: Float, _ y: Float, _ px: Int, _ py: Int, _ seed: UInt32) -> Float {
        let fx = floorf(x), fy = floorf(y)
        let i = wrap(Int(fx), px), j = wrap(Int(fy), py), i1 = i + 1 == px ? 0 : i + 1, j1 = j + 1 == py ? 0 : j + 1
        let dx = x - fx, dy = y - fy
        func d(_ a: Int, _ b: Int, _ ox: Float, _ oy: Float) -> Float {
            let g = gradient(a, b, seed)
            return g.x * ox + g.y * oy
        }
        let s = fade(dx), t = fade(dy)
        let a = d(i, j, dx, dy) + (d(i1, j, dx - 1, dy) - d(i, j, dx, dy)) * s
        let b = d(i, j1, dx, dy - 1) + (d(i1, j1, dx - 1, dy - 1) - d(i, j1, dx, dy - 1)) * s
        return (a + (b - a) * t) * 1.42
    }

    /// Simplex-style noise: three radial kernels per triangle of a square
    /// lattice split along its diagonal. The kernel reaches exactly to the
    /// excluded corner, so it is continuous and keeps the square period.
    static func simplex(_ x: Float, _ y: Float, _ px: Int, _ py: Int, _ seed: UInt32) -> Float {
        let fx = floorf(x), fy = floorf(y)
        let i = wrap(Int(fx), px), j = wrap(Int(fy), py), i1 = i + 1 == px ? 0 : i + 1, j1 = j + 1 == py ? 0 : j + 1
        let dx = x - fx, dy = y - fy
        func k(_ a: Int, _ b: Int, _ ox: Float, _ oy: Float) -> Float {
            let t = 0.5 - ox * ox - oy * oy
            guard t > 0 else { return 0 }
            let g = gradient(a, b, seed), t2 = t * t
            return t2 * t2 * (g.x * ox + g.y * oy)
        }
        var sum = k(i, j, dx, dy) + k(i1, j1, dx - 1, dy - 1)
        sum += dx > dy ? k(i1, j, dx - 1, dy) : k(i, j1, dx, dy - 1)
        return max(-1, min(1, sum * 50))
    }

    struct Cells {
        var f1: Float, f2: Float, id: Float, edge: Float
    }

    /// Worley distances in cell widths, the nearest cell's id, and the
    /// distance to the border between the nearest two cells when asked.
    static func cellular(_ x: Float, _ y: Float, _ px: Int, _ py: Int, _ seed: UInt32, jitter: Float, edge: Bool) -> Cells {
        let fx = floorf(x), fy = floorf(y)
        let ci = Int(fx), cj = Int(fy)
        let lx = x - fx, ly = y - fy
        @inline(__always) func point(_ a: Int, _ b: Int) -> SIMD2<Float> {
            let h = TextureHash.cell(wrap(ci + a, px), wrap(cj + b, py), seed)
            let rx = TextureHash.unit(h), ry = TextureHash.unit(TextureHash.mix(h ^ 0x68e31da4))
            return SIMD2(Float(a) + 0.5 + jitter * (rx - 0.5), Float(b) + 0.5 + jitter * (ry - 0.5))
        }
        var f1: Float = 9, f2: Float = 9, near = SIMD2<Float>(0, 0), na = 0, nb = 0
        for b in -1...1 {
            for a in -1...1 {
                let q = point(a, b)
                let ox = q.x - lx, oy = q.y - ly
                let d = ox * ox + oy * oy
                if d < f1 { f2 = f1; f1 = d; near = q; na = a; nb = b } else if d < f2 { f2 = d }
            }
        }
        let id = TextureHash.unit(TextureHash.cell(wrap(ci + na, px), wrap(cj + nb, py), seed ^ 0x5bd1e995))
        var border: Float = 0
        if edge {
            border = 9
            let p = SIMD2(lx, ly)
            for b in (nb - 2)...(nb + 2) {
                for a in (na - 2)...(na + 2) where a != na || b != nb {
                    let q = point(a, b), d = q - near
                    let length = (d.x * d.x + d.y * d.y).squareRoot()
                    guard length > 1e-6 else { continue }
                    let m = (near + q) * 0.5 - p
                    border = min(border, (m.x * d.x + m.y * d.y) / length)
                }
            }
        }
        return Cells(f1: f1.squareRoot(), f2: f2.squareRoot(), id: id, edge: border)
    }

    /// One octave of a basis, mapped to -1...1.
    @inline(__always) static func basis(_ kind: Int, _ x: Float, _ y: Float, _ px: Int, _ py: Int, _ seed: UInt32) -> Float {
        switch kind {
        case 0: return perlin(x, y, px, py, seed)
        case 1: return value(x, y, px, py, seed)
        case 2: return simplex(x, y, px, py, seed)
        default: return min(1, cellular(x, y, px, py, seed, jitter: 1, edge: false).f1 * 1.6) * 2 - 1
        }
    }
}
