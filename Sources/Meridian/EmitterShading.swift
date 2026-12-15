import Foundation

/// One real-time light fitted to an emitting surface, in metres from the eye.
/// Packed as the Metal shaders read it.
@_spi(MeridianShaders) public struct SurfaceLight: Sendable, BitwiseCopyable, Equatable {
    /// Kinds, held in `center.w`.
    public static let rectangle: Float = 0, sphere: Float = 1, tube: Float = 2, sheet: Float = 3

    /// Position, and the kind: a rectangle lit on one face, a sphere, a tube,
    /// or a sheet, which is a rectangle lit on both.
    public var center: V4
    /// A rectangle's first edge and half its length; a tube's axis and half
    /// its length; for a sphere only the radius, in `w`.
    public var u: V4
    /// A rectangle's second edge and half its length; `w` is a tube's radius.
    public var v: V4
    /// Mean radiance, and the shadow slot it is occluded through, or -1.
    public var radiance: V4
    /// One over the squared distance its light is faded out by, the size
    /// its shadow is softened for, and the luminous power it gives off.
    public var range: V4

    var position: V3 { V3(center.x, center.y, center.z) }
    var color: V3 { V3(radiance.x, radiance.y, radiance.z) }
    var first: V3 { V3(u.x, u.y, u.z) }
    var second: V3 { V3(v.x, v.y, v.z) }
    var facing: V3 { cross(first, second) }
    /// The radius of a ball about the centre that holds the light.
    var extent: Float {
        center.w == Self.sphere ? u.w : center.w == Self.tube ? u.w + v.w : (u.w * u.w + v.w * v.w).squareRoot()
    }
}

/// What a surface light delivers to a point, before the surface's response.
struct EmitterGather {
    /// Share of the hemisphere's cosine the light fills, with the part under
    /// the horizon cut away. Irradiance is π times this times the radiance.
    var form: Float
    /// Mean direction the light arrives from.
    var toward: V3
    /// The solid angle it takes up, for widening a highlight.
    var solid: Float
    /// Direction to the point on the light nearest the mirror direction.
    var mirror: V3
    /// The light's fade toward the end of its range.
    var fade: Float
    /// Where on the light's tile the diffuse and the glossy part read its
    /// brightness, and at which level. Only for a light that has a tile.
    var spot = V3.zero, glint = V3.zero
}

enum EmitterMath {
    /// The highlight of a light is taken from one point of it, the one
    /// nearest the mirror direction. At the very edge that would count the
    /// whole of a reflection of which half misses the light, and two lights
    /// side by side would each count it. So the point is held in from the
    /// edge by this much of the reflection's width at that distance, which
    /// is where a reflection centred on the edge has fallen to a half; a
    /// light narrower than that is seen from its middle.
    static let inset: Float = 1.29

    /// Form factor of a sphere whose centre makes `cosine` with the normal
    /// and whose angular radius has the squared sine `sine2`: exact, including
    /// when the horizon cuts the disc (after Snyder, as Lagarde and de Rousiers give it).
    @inline(__always)
    static func sphere(_ cosine: Float, _ sine2: Float) -> Float {
        let s2 = min(0.9999, sine2)
        if cosine * cosine > s2 { return cosine > 0 ? s2 * cosine : 0 }
        let sine = max(1e-6, (1 - cosine * cosine).squareRoot())
        let x = (1 / s2 - 1).squareRoot()
        let y = max(-1, min(1, -x * cosine / sine))
        let reach = sine * (1 - y * y).squareRoot()
        return max(0, ((cosine * acosf(y) - x * reach) * s2 + atanf(reach / x)) / .pi)
    }

    /// The vector form factor of a polygon about the origin: each edge adds
    /// its angle along the normal of the plane it makes with the origin. Its
    /// length is the form factor seen face on.
    @inline(__always)
    static func polygon(_ a: V3, _ b: V3, _ c: V3, _ d: V3) -> V3 {
        let p = (normalized(a), normalized(b), normalized(c), normalized(d))
        @inline(__always) func edge(_ from: V3, _ to: V3) -> V3 {
            let cosine = max(-1, min(1, dot(from, to))), side = cross(from, to)
            let sine = length(side)
            return sine > 1e-7 ? side * (acosf(cosine) / sine) : .zero
        }
        return (edge(p.0, p.1) + edge(p.1, p.2) + edge(p.2, p.3) + edge(p.3, p.0)) / (2 * .pi)
    }

    /// The form factor of a four-sided polygon about the origin onto a
    /// surface facing `n`, with the part of it under that surface's horizon
    /// cut away: the edges that stay above, and the stretch of horizon that
    /// closes them. Signed by the way the corners wind.
    @inline(__always)
    static func above(_ a: V3, _ b: V3, _ c: V3, _ d: V3, normal n: V3) -> Float {
        @inline(__always) func arc(_ from: V3, _ to: V3) -> Float {
            let p = normalized(from), q = normalized(to)
            let side = cross(p, q), sine = length(side)
            return sine > 1e-7 ? dot(n, side) * (acosf(max(-1, min(1, dot(p, q)))) / sine) : 0
        }
        let corners = (a, b, c, d, a), heights = (dot(n, a), dot(n, b), dot(n, c), dot(n, d), dot(n, a))
        var sum: Float = 0, leave = V3.zero, enter = V3.zero, left = false, entered = false
        @inline(__always) func edge(_ p: V3, _ q: V3, _ hp: Float, _ hq: Float) {
            guard hp > 0 || hq > 0 else { return }
            var from = p, to = q
            if hp <= 0 {
                if hp < 0 { from = p + (q - p) * (hp / (hp - hq)) }
                enter = from
                entered = true
            }
            if hq <= 0 {
                if hq < 0 { to = p + (q - p) * (hp / (hp - hq)) }
                leave = to
                left = true
            }
            sum += arc(from, to)
        }
        edge(corners.0, corners.1, heights.0, heights.1)
        edge(corners.1, corners.2, heights.1, heights.2)
        edge(corners.2, corners.3, heights.2, heights.3)
        edge(corners.3, corners.4, heights.3, heights.4)
        if left && entered { sum += arc(leave, enter) }
        return sum / (2 * .pi)
    }

    /// How far a ray from `point` along `direction` goes before it reaches the light.
    static func distance(_ light: SurfaceLight, from point: V3, along direction: V3) -> Float {
        let c = light.position - point
        if light.center.w == SurfaceLight.sphere { return max(0, length(c) - light.u.w) }
        if light.center.w == SurfaceLight.tube {
            let away = c - light.first * dot(c, light.first)
            return max(0, length(away) - light.v.w)
        }
        let face = light.facing, slope = dot(direction, face)
        let reach = abs(slope) > 1e-5 ? dot(c, face) / slope : -1
        return reach > 0 ? reach : length(c)
    }

    /// Gathers one light at a point, in the same space as the light. Nil when
    /// none of it reaches: out of range, behind its face, or under the horizon.
    /// `spread` is how wide a glossy surface's reflection opens: its roughness, squared.
    static func gather(_ light: SurfaceLight, at point: V3, normal n: V3, reflected r: V3,
                       spread: Float = 0) -> EmitterGather? {
        let c = light.position - point, d2 = dot(c, c)
        // Held near one until the last of the range, so light is not lost
        // well inside it: a tenth gone at half the way out.
        let part = d2 * light.range.x, fade = 1 - part * part
        guard fade > 0, d2 > 1e-12 else { return nil }
        if light.center.w == SurfaceLight.sphere {
            let radius = light.u.w, d = d2.squareRoot()
            guard d > radius else { return nil }
            let toward = c / d, sine2 = radius * radius / d2
            let form = sphere(dot(n, toward), sine2)
            guard form > 0 else { return nil }
            // The point of the ball nearest the mirror direction (Karis),
            // held in from its edge as `inset` says.
            let off = r * dot(c, r) - c, miss = length(off)
            let near = c + off * min(1, max(0, radius - inset * spread * d) / max(1e-6, miss))
            return EmitterGather(form: form, toward: toward, solid: .pi * sine2, mirror: normalized(near), fade: fade)
        }
        var u = light.first, v = light.second, half = V2(light.u.w, light.v.w)
        if light.center.w == SurfaceLight.tube {
            // A tube seen from a point is a strip as wide as itself, turned to face it.
            let away = -c - u * dot(-c, u), reach = length(away)
            guard reach > half.y else { return nil }
            v = cross(away / reach, u)
        }
        var face = cross(u, v)
        let side = -dot(c, face)
        if light.center.w == SurfaceLight.rectangle { guard side > 0 else { return nil } }
        else if side < 0 { face = -face }
        guard abs(side) > 1e-6 else { return nil }
        let x = u * half.x, y = v * half.y
        var sum = polygon(c - x - y, c + x - y, c + x + y, c - x + y)
        let turned = dot(sum, c) < 0
        if turned { sum = -sum }
        let size = length(sum)
        guard size > 1e-9 else { return nil }
        let toward = sum / size
        let form = above(c - x - y, c + x - y, c + x + y, c - x + y, normal: n) * (turned ? -1 : 1)
        guard form > 0 else { return nil }
        // Where the mirror direction meets the light's plane, held within its edges.
        let slope = dot(r, face)
        let reach = slope < -1e-5 ? dot(c, face) / slope : max(0, dot(c, r))
        let hit = r * reach - c
        @inline(__always) func held(_ margin: Float) -> V3 {
            let x = max(0, half.x - margin), y = max(0, half.y - margin)
            return c + u * max(-x, min(x, dot(hit, u))) + v * max(-y, min(y, dot(hit, v)))
        }
        var near = held(0)
        if spread > 0 { near = held(inset * spread * length(near)) }
        var found = EmitterGather(form: form, toward: toward, solid: .pi * size, mirror: normalized(near), fade: fade)
        if light.range.w > 0 {
            // A surface is lit most from between where it faces and where
            // the light lies, by a part of the light about as wide as it is far.
            let lean = normalized(toward + n)
            found.spot = EmitterTile.place(c, along: dot(lean, face) < -1e-4 ? lean : toward, face: face,
                                           u: u, v: v, half: half, width: 1)
            found.glint = EmitterTile.place(c, along: found.mirror, face: face, u: u, v: v, half: half, width: 2 * spread)
        }
        return found
    }
}

extension SurfaceLight {
    /// Visits points spread evenly over the face of the light that a point
    /// sees, for casting shadow rays. `shift` moves the whole pattern, zero to one.
    func each(from point: V3, count side: Int, shift: V2, _ body: (V3) -> Void) {
        let c = position - point
        var a = first, b = second, half = V2(u.w, v.w)
        if center.w == Self.sphere {
            let toward = normalized(c)
            a = normalized(cross(abs(toward.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0), toward))
            b = cross(toward, a)
            half = V2(u.w, u.w)
        } else if center.w == Self.tube {
            let away = -c - a * dot(-c, a)
            b = cross(normalized(away), a)
        }
        for j in 0..<side {
            for i in 0..<side {
                var s = (Float(i) + shift.x) / Float(side) * 2 - 1, t = (Float(j) + shift.y) / Float(side) * 2 - 1
                if center.w == Self.sphere, s != 0 || t != 0 {
                    // Shirley's square to disc, so the pattern stays even.
                    let wide = abs(s) > abs(t), radius = wide ? s : t
                    let angle = wide ? (.pi / 4) * (t / s) : .pi / 2 - (.pi / 4) * (s / t)
                    s = radius * cosf(angle)
                    t = radius * sinf(angle)
                }
                body(position + a * (s * half.x) + b * (t * half.y))
            }
        }
    }
}
