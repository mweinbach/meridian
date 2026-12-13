import Foundation

extension PolyMesh {
    /// Bend, twist or taper the selected vertices along `axis`. The effect
    /// grows from the selection's low end to its high end: `twist` turns by
    /// `sweep` about the axis line through `pivot`, `taper` scales across the
    /// axis toward `amount`, and `bend` curls the axis by `sweep` toward
    /// `normal` (default the next axis), keeping lengths along the axis line.
    func deformed(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let k = ["x", "y", "z"].firstIndex(of: edit.axis!)!
        var axis = V3.zero
        axis[k] = 1
        let picked = chosen.indices.filter { chosen[$0] }
        guard !picked.isEmpty else { return self }
        let lo = picked.map { positions[$0][k] }.min()!, hi = picked.map { positions[$0][k] }.max()!, span = Double(hi - lo)
        guard span > 0 else { throw ModelingError("deform needs a selection with extent along \(edit.axis!)") }
        let pivot = edit.pivot ?? centroid(chosen)
        var out = positions
        switch edit.mode! {
        case "twist":
            for v in picked {
                let s = Float(Double(positions[v][k] - lo) / span)
                out[v] = pivot + rotate(positions[v] - pivot, about: axis, angle: edit.modifier.sweep! * s)
            }
        case "taper":
            let end = edit.amount!
            for v in picked {
                let s = Float(Double(positions[v][k] - lo) / span)
                var q = (positions[v] - pivot) * (1 + (end - 1) * s)
                q[k] = positions[v][k] - pivot[k]
                out[v] = pivot + q
            }
        default:
            var d = edit.normal ?? { var n = V3.zero; n[(k + 1) % 3] = 1; return n }()
            d -= axis * dot(d, axis)
            guard length(d) > 1e-6 else { throw ModelingError("bend direction must not lie along the axis") }
            d = normalized(d)
            let sweep = Double(edit.modifier.sweep!)
            guard sweep != 0 else { return self }
            let radius = span / sweep
            for v in picked {
                let p = positions[v], z = Double(p[k] - lo), x = Double(dot(p - pivot, d))
                let theta = sweep * z / span, arm = radius - x
                let x2 = radius - arm * cos(theta), z2 = arm * sin(theta)
                out[v] = p + d * Float(x2 - x) + axis * Float(z2 - z)
            }
        }
        return try moving(out)
    }

    /// Move selected vertices along their normals by `amount` times a value:
    /// fractal value noise of feature `size` (mode `noise`, `count` octaves,
    /// minus `midlevel`), or a texture's mean channel at the vertex's UV less
    /// `midlevel` (default 0.5). The noise is integer-hashed and interpolated
    /// with polynomials only, so it is the same on every platform.
    func displaced(_ chosen: [Bool], _ edit: PolyEdit, inputs: PolyModifierInputs) throws -> PolyMesh {
        let amount = edit.amount!, normals = (0..<vertexCount).map(vertexNormal)
        var out = positions
        if edit.mode == "texture" {
            let map = try inputs.texture(edit), mid = edit.modifier.midlevel ?? 0.5
            for v in 0..<vertexCount where chosen[v] && vertexCorners[v] >= 0 {
                let c = map.sample(uvs[vertexCorners[v]], lod: 0)
                out[v] += normals[v] * (amount * ((c.x + c.y + c.z) / 3 - mid))
            }
        } else {
            let size = Double(edit.modifier.size ?? 1), seed = UInt64(bitPattern: Int64(edit.modifier.seed ?? 0))
            let octaves = edit.count ?? 3, mid = edit.modifier.midlevel ?? 0
            for v in 0..<vertexCount where chosen[v] {
                var value = 0.0, weight = 1.0, total = 0.0, p = D3(positions[v]) / size
                for o in 0..<octaves {
                    value += weight * Self.valueNoise(p, seed: seed &+ UInt64(o) &* 0x9E37_79B9_7F4A_7C15)
                    total += weight
                    weight *= 0.5
                    p *= 2
                }
                out[v] += normals[v] * (amount * (Float(value / total) - mid))
            }
        }
        return try moving(out)
    }

    /// Trilinear value noise in −1...1 with a quintic fade.
    static func valueNoise(_ p: D3, seed: UInt64) -> Double {
        let base = p.rounded(.down), f = p - base
        let i = SIMD3<Int64>(Int64(base.x), Int64(base.y), Int64(base.z))
        func fade(_ t: Double) -> Double { t * t * t * (t * (t * 6 - 15) + 10) }
        func corner(_ dx: Int64, _ dy: Int64, _ dz: Int64) -> Double {
            var h = seed ^ UInt64(bitPattern: (i.x &+ dx) &* 0x1F1F_1F1F) ^ UInt64(bitPattern: (i.y &+ dy) &* 0x5851_F42D_4C95_7F2D)
            h ^= UInt64(bitPattern: (i.z &+ dz) &* 0x2545_F491_4F6C_DD1D)
            h = (h ^ (h >> 33)) &* 0xFF51_AFD7_ED55_8CCD
            h = (h ^ (h >> 33)) &* 0xC4CE_B9FE_1A85_EC53
            h ^= h >> 33
            return Double(h >> 11) / Double(1 << 52) - 1
        }
        let u = fade(f.x), v = fade(f.y), w = fade(f.z)
        func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
        let x00 = lerp(corner(0, 0, 0), corner(1, 0, 0), u), x10 = lerp(corner(0, 1, 0), corner(1, 1, 0), u)
        let x01 = lerp(corner(0, 0, 1), corner(1, 0, 1), u), x11 = lerp(corner(0, 1, 1), corner(1, 1, 1), u)
        return lerp(lerp(x00, x10, v), lerp(x01, x11, v), w)
    }
}
