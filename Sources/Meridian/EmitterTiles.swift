import Foundation

/// Where a mapped emitter's light is bright, laid over the rectangle that
/// stands for it: each texel is the surface's radiance there as a share of
/// the rectangle's mean, so the mean of the whole is one in every channel
/// and a light that reads it gives off what it did without.
///
/// A point near a large mapped surface is lit mostly by the part of it close
/// by. One mean radiance for the whole rectangle would light a stone on a
/// bed of lava as brightly over a dark crust as over an open crack. The
/// levels halve down to a single texel, and a point reads the level whose
/// texels are as wide as the part of the surface that lights it.
///
/// The values are ratios, so an emission colour or strength that is
/// animated changes nothing here.
@_spi(MeridianShaders) public final class EmitterTile: Sendable {
    public static let side = 32, levelCount = 6
    /// A surface no further from even than this is lit by its mean alone.
    static let even: Float = 0.05

    /// Rows of red, green, blue and one, from the full tile to its one texel.
    public let levels: [[V4]]

    /// `texels` is `side` rows of `side`, along the rectangle's first edge
    /// and then its second. Nil when the light is even enough not to need one.
    init?(_ texels: [V3]) {
        let side = Self.side
        guard texels.count == side * side else { return nil }
        let mean = texels.reduce(V3.zero, +) / Float(texels.count)
        guard mean.max() > 0, mean.max().isFinite else { return nil }
        let scale = V3(mean.x > 0 ? 1 / mean.x : 0, mean.y > 0 ? 1 / mean.y : 0, mean.z > 0 ? 1 / mean.z : 0)
        var level = texels.map { V4($0 * scale, 1) }
        var uneven: Float = 0
        let weight = V3(rayLuminance(V3(mean.x, 0, 0)), rayLuminance(V3(0, mean.y, 0)), rayLuminance(V3(0, 0, mean.z)))
        let whole = max(1e-20, weight.sum())
        for texel in level {
            let gap = V3(texel.x - 1, texel.y - 1, texel.z - 1) * weight
            uneven += abs(gap.x + gap.y + gap.z) / whole
        }
        guard uneven / Float(level.count) > Self.even else { return nil }
        var all = [level]
        var size = side
        while size > 1 {
            let half = size / 2
            var next = [V4](repeating: .zero, count: half * half)
            for y in 0..<half {
                for x in 0..<half {
                    let at = 2 * y * size + 2 * x
                    next[y * half + x] = (level[at] + level[at + 1] + level[at + size] + level[at + size + 1]) * 0.25
                }
            }
            all.append(next)
            level = next
            size = half
        }
        levels = all
    }

    /// The share of the mean at `uv`, zero to one along each edge, read as
    /// the graphics card reads it: between texels, between levels, and held
    /// at the edges.
    func sample(_ uv: V2, lod: Float) -> V3 {
        let l = max(0, min(Float(levels.count - 1), lod)), low = Int(l), high = min(levels.count - 1, low + 1)
        let near = read(low, uv)
        return high == low ? near : near + (read(high, uv) - near) * (l - Float(low))
    }

    private func read(_ level: Int, _ uv: V2) -> V3 {
        let n = Self.side >> level, texels = levels[level], last = Float(n - 1)
        let x = max(0, min(last, uv.x * Float(n) - 0.5)), y = max(0, min(last, uv.y * Float(n) - 0.5))
        let x0 = Int(x), y0 = Int(y), x1 = min(n - 1, x0 + 1), y1 = min(n - 1, y0 + 1)
        let fx = x - Float(x0), fy = y - Float(y0)
        let top = texels[y0 * n + x0] + (texels[y0 * n + x1] - texels[y0 * n + x0]) * fx
        let bottom = texels[y1 * n + x0] + (texels[y1 * n + x1] - texels[y1 * n + x0]) * fx
        let value = top + (bottom - top) * fy
        return V3(value.x, value.y, value.z)
    }

    /// Where on a tile, and at which level, a point reads the light that
    /// reaches it along `direction`: `c` is the rectangle's centre from the
    /// point, `face` the side of it the point is on, and `width` how wide the
    /// part that lights the point is for each metre the light travels.
    ///
    /// A direction that leaves the plane beside the rectangle reads its
    /// edge, and the light there comes from the part of the rectangle
    /// nearest the point, as far away as that part is. A point on a wall
    /// just behind a sign mounted flat on it meets the sign's plane a
    /// centimetre or two away; read that sharply, every point up the wall
    /// would repeat the edge's texels as streaks.
    @inline(__always)
    static func place(_ c: V3, along direction: V3, face: V3, u: V3, v: V3, half: V2, width: Float) -> V3 {
        let slope = dot(direction, face)
        let reach = slope < -1e-4 ? dot(c, face) / slope : max(0, dot(c, direction))
        let hit = direction * reach - c
        let at = V2(dot(hit, u), dot(hit, v))
        let held = c + u * max(-half.x, min(half.x, at.x)) + v * max(-half.y, min(half.y, at.y))
        let texels = width * max(reach, length(held)) * Float(side) / max(half.x, half.y)
        return V3(at.x / half.x * 0.5 + 0.5, at.y / half.y * 0.5 + 0.5, log2f(max(1, texels)))
    }
}
