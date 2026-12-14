import Foundation

/// Colour nodes and coordinate (domain) nodes.
extension TextureSpanEvaluator {
    func colour(_ node: TextureProgram.Node, _ spot: TextureSpot) -> TextureLane {
        func arg(_ name: String) -> TextureProgram.Arg { program.arg(node, name) }
        func lane(_ name: String) -> TextureLane { value(arg(name), spot) }
        let n = spot.u.count
        switch node.kind {
        case .ramp:
            guard case .stops(let at, let colours) = arg("stops") else { return lane("input") }
            let x = lane("input").r
            var r = [Float](repeating: 0, count: n), g = r, b = r
            for i in 0..<n {
                let t = saturate(x[i])
                var k = 0
                while k < at.count && at[k] < t { k += 1 }
                let c: V3
                if k == 0 { c = colours[0] }
                else if k == at.count { c = colours[k - 1] }
                else {
                    let span = at[k] - at[k - 1]
                    c = mix(colours[k - 1], colours[k], span > 0 ? (t - at[k - 1]) / span : 1)
                }
                r[i] = c.x; g[i] = c.y; b[i] = c.z
            }
            return TextureLane(r: r, g: g, b: b)
        case .hsv, .variation:
            let source = lane("input")
            let (sr, sg, sb) = (source.channel(0), source.channel(1), source.channel(2))
            var r = [Float](repeating: 0, count: n), g = r, b = r
            if node.kind == .hsv {
                let hue = lane("hue").r, sat = lane("saturation").r, val = lane("value").r
                for i in 0..<n {
                    var c = Self.hsv(V3(sr[i], sg[i], sb[i]))
                    c.x += hue[i]; c.y = saturate(c.y * sat[i]); c.z = max(0, c.z * val[i])
                    let o = Self.rgb(c)
                    r[i] = o.x; g[i] = o.y; b[i] = o.z
                }
            } else {
                let id = lane("id").r
                let dh = arg("hue").number, ds = arg("saturation").number, dv = arg("value").number
                for i in 0..<n {
                    let h = TextureHash.cell(Int(floorf(id[i] * 65536)), 0, node.seed)
                    let a = TextureHash.unit(h), s = TextureHash.unit(TextureHash.mix(h ^ 1)), t = TextureHash.unit(TextureHash.mix(h ^ 2))
                    var c = Self.hsv(V3(sr[i], sg[i], sb[i]))
                    c.x += dh * (2 * a - 1); c.y = saturate(c.y * (1 + ds * (2 * s - 1))); c.z = max(0, c.z * (1 + dv * (2 * t - 1)))
                    let o = Self.rgb(c)
                    r[i] = o.x; g[i] = o.y; b[i] = o.z
                }
            }
            return TextureLane(r: r, g: g, b: b)
        case .channel:
            let source = lane("input")
            guard source.colour else { return source }
            switch arg("channel").word {
            case "r": return TextureLane(r: source.r)
            case "g": return TextureLane(r: source.g)
            case "b": return TextureLane(r: source.b)
            default:
                return TextureLane(r: (0..<n).map { 0.2126 * source.r[$0] + 0.7152 * source.g[$0] + 0.0722 * source.b[$0] })
            }
        case .combine: return TextureLane(r: lane("r").r, g: lane("g").r, b: lane("b").r)
        default: // edgeWear
            let c = lane("input").r, breakup = lane("breakup").r
            let t = 1 - arg("amount").number, w = 1 / arg("contrast").number
            return TextureLane(r: (0..<n).map { softwareSmooth(t - w, t + w, (c[$0] - 0.5) * 2 + breakup[$0] - 0.5) })
        }
    }

    static func hsv(_ c: V3) -> V3 {
        let high = max(c.x, c.y, c.z), low = min(c.x, c.y, c.z), d = high - low
        var h: Float = 0
        if d > 0 {
            if high == c.x { h = (c.y - c.z) / d }
            else if high == c.y { h = 2 + (c.z - c.x) / d }
            else { h = 4 + (c.x - c.y) / d }
            h /= 6
        }
        return V3(h - floorf(h), high > 0 ? d / high : 0, high)
    }

    static func rgb(_ c: V3) -> V3 {
        let h = (c.x - floorf(c.x)) * 6, s = c.y, v = c.z
        let k = SIMD3<Float>(5, 3, 1)
        var out = V3.zero
        for i in 0..<3 {
            let m = (k[i] + h).truncatingRemainder(dividingBy: 6)
            out[i] = v - v * s * max(0, min(m, 4 - m, 1))
        }
        return out
    }

    func domain(_ index: Int, _ node: TextureProgram.Node, _ spot: TextureSpot) -> TextureLane {
        func arg(_ name: String) -> TextureProgram.Arg { program.arg(node, name) }
        let n = spot.u.count
        var u = spot.u, v = spot.v, footprint = spot.footprint
        switch node.kind {
        case .scale:
            let p = arg("by").pairValue
            for i in 0..<n { u[i] *= p.x; v[i] *= p.y }
            footprint *= max(p.x, p.y)
        case .rotate:
            let degrees = arg("angle").number, c = arg("center").pairValue
            var cosA = cosf(degrees * .pi / 180), sinA = sinf(degrees * .pi / 180)
            if degrees.truncatingRemainder(dividingBy: 90) == 0 {
                // Exact quarter turns, so a tiling input still tiles exactly.
                let quarter = ((Int(degrees) / 90) % 4 + 4) % 4
                cosA = [1, 0, -1, 0][quarter]
                sinA = [0, 1, 0, -1][quarter]
            }
            for i in 0..<n {
                let du = u[i] - c.x, dv = v[i] - c.y
                u[i] = c.x + cosA * du - sinA * dv
                v[i] = c.y + sinA * du + cosA * dv
            }
        case .offset:
            let p = arg("by").pairValue
            for i in 0..<n { u[i] += p.x; v[i] += p.y }
        case .warp:
            let amount = arg("amount").number * 2
            let by = value(arg("by"), spot)
            var second = by.g
            if !by.colour {
                let shifted = frame(spot, by: index, variant: 1, u: spot.u.map { $0 + 0.371 }, v: spot.v.map { $0 + 0.613 },
                                    footprint: spot.footprint)
                second = value(arg("by"), shifted).r
            }
            for i in 0..<n {
                u[i] += (by.r[i] - 0.5) * amount
                v[i] += (second[i] - 0.5) * amount
            }
        case .mirror:
            let axis = arg("axis").word
            for i in 0..<n {
                if axis != "v" { let f = u[i] - floorf(u[i]); u[i] = 0.5 - Swift.abs(f - 0.5) }
                if axis != "u" { let f = v[i] - floorf(v[i]); v[i] = 0.5 - Swift.abs(f - 0.5) }
            }
        default: // polar
            let c = arg("center").pairValue
            for i in 0..<n {
                let du = u[i] - c.x, dv = v[i] - c.y
                u[i] = atan2f(dv, du) / (2 * .pi) + 0.5
                v[i] = 2 * (du * du + dv * dv).squareRoot()
            }
            footprint *= 2
        }
        return value(arg("input"), frame(spot, by: index, u: u, v: v, footprint: footprint))
    }
}
