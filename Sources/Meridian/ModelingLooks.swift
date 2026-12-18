import Foundation

/// The curve between what a modeling view wants on the display and the
/// light a renderer has to write for the display transform to put it there.
/// A modeling look is designed as it should appear, so it does not change
/// with the scene's light or exposure.
enum ModelingTone {
    /// Light as the display transform shows it, before the sRGB encoding.
    static func display(_ light: V3) -> V3 {
        let x = clamped3(light, .zero, V3(repeating: 8))
        let y = x * (x * 2.51 + 0.03) / (x * (x * 2.43 + 0.59) + 0.14)
        return clamped3(y, .zero, V3(repeating: 1))
    }

    /// The light that `display` turns into `shown`.
    static func light(_ shown: V3) -> V3 {
        let y = clamped3(shown, .zero, V3(repeating: 0.985))
        let a = V3(repeating: 2.51) - y * 2.43, b = V3(repeating: 0.03) - y * 0.59
        return ((b * b + a * y * 0.56).squareRoot() - b) / (a * 2)
    }

    /// An sRGB-encoded value as light.
    static func decoded(_ c: V3) -> V3 {
        V3(decoded(c.x), decoded(c.y), decoded(c.z))
    }

    static func decoded(_ s: Float) -> Float {
        s <= 0.04045 ? s / 12.92 : powf((s + 0.055) / 1.055, 2.4)
    }

    static func luminance(_ c: V3) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
}

private func clamped3(_ v: V3, _ low: V3, _ high: V3) -> V3 {
    V3(min(high.x, max(low.x, v.x)), min(high.y, max(low.y, v.y)), min(high.z, max(low.z, v.z)))
}

/// The painted spheres that `clay` and `matcap` shading read, and the
/// checker of `uvCheck`. Each look is a function of the direction a surface
/// faces the viewer, written here once and baked to a small table that the
/// software renderer and the Metal renderers both sample, so they agree.
enum ModelingLooks {
    /// Texels along a side of a look.
    static let side = 256
    /// Texels along a side of the checker, and cells along it.
    static let checkerSide = 512, checkerCells = 8

    static let neutral = bake(neutralClay)
    static let checker = makeChecker()
    private static let matcaps: [Texture2D] = Matcap.allCases.map { look in
        switch look {
        case .clay: bake(warmClay)
        case .redWax: bake(redWax)
        case .pearl: bake(pearl)
        case .darkMetal: bake(darkMetal)
        case .chrome: bake(chrome)
        case .zebra: bake(zebra)
        }
    }

    static func matcap(_ look: Matcap) -> Texture2D { matcaps[Matcap.allCases.firstIndex(of: look)!] }

    /// The table a view shades with: its matcap, or the neutral clay every other shading is lit by.
    static func table(for view: ModelingView) -> Texture2D {
        view.shading == .matcap ? matcap(view.matcap) : neutral
    }

    private static let neutralTexels = texels(of: neutral)
    private static let matcapTexels = matcaps.map(texels)

    /// The same table as plain colours, row by row, for the software renderer to read without a lock or a count.
    static func texels(for view: ModelingView) -> [V3] {
        view.shading == .matcap ? matcapTexels[Matcap.allCases.firstIndex(of: view.matcap)!] : neutralTexels
    }

    private static func texels(of table: Texture2D) -> [V3] {
        let level = table.levels[0]
        return (0..<side * side).map { V3(level[$0].x, level[$0].y, level[$0].z) }
    }

    /// The table read between its four nearest texels at `at`, which `coordinates` keeps off the border.
    static func sample(_ texels: [V3], at: V2) -> V3 {
        let fx = at.x * Float(side) - 0.5, fy = at.y * Float(side) - 0.5
        let x0 = min(side - 1, max(0, Int(fx))), y0 = min(side - 1, max(0, Int(fy)))
        let x1 = min(side - 1, x0 + 1), y1 = min(side - 1, y0 + 1)
        let tx = min(1, max(0, fx - Float(x0))), ty = min(1, max(0, fy - Float(y0)))
        let top = texels[y0 * side + x0] * (1 - tx) + texels[y0 * side + x1] * tx
        let bottom = texels[y1 * side + x0] * (1 - tx) + texels[y1 * side + x1] * tx
        return top * (1 - ty) + bottom * ty
    }

    /// Where the table holds the look of a surface facing `x` right, `y`
    /// up and `z` toward the viewer. Facings turned away read the rim.
    static func coordinates(x: Float, y: Float, z: Float) -> V2 {
        var x = x, y = y
        let r = x * x + y * y
        if z < 0 || r > 1 {
            let s = 1 / max(1e-6, r.squareRoot())
            x *= s
            y *= s
        }
        let edge = 0.5 / Float(side)
        return V2(min(1 - edge, max(edge, x * 0.5 + 0.5)), min(1 - edge, max(edge, 0.5 - y * 0.5)))
    }

    private static func bake(_ look: (V3) -> V3) -> Texture2D {
        var bytes = [SIMD4<UInt8>]()
        bytes.reserveCapacity(side * side)
        for j in 0..<side {
            for i in 0..<side {
                var x = (Float(i) + 0.5) / Float(side) * 2 - 1, y = 1 - (Float(j) + 0.5) / Float(side) * 2
                let r = x * x + y * y
                if r > 1 {
                    let s = 1 / r.squareRoot()
                    x *= s
                    y *= s
                }
                let c = look(V3(x, y, max(0, 1 - x * x - y * y).squareRoot()))
                bytes.append(Texture2D.Level.encoded(V4(c, 1), sRGB: true))
            }
        }
        return Texture2D(singleLevel: Texture2D.Level(validatedWidth: side, height: side, storage: .rgba8(bytes, sRGB: true)))
    }

    // Lights fixed to the viewer: a key above the left shoulder, a fill
    // from the right, and a rim from behind and above.
    private static let key = normalized(V3(-0.42, 0.58, 0.70))
    private static let fill = normalized(V3(0.82, -0.08, 0.42))
    private static let behind = normalized(V3(0.30, 0.62, -0.72))

    private static func wrapped(_ n: V3, _ l: V3, _ wrap: Float) -> Float { max(0, (dot(n, l) + wrap) / (1 + wrap)) }
    /// The view direction mirrored in the surface.
    private static func mirrored(_ n: V3) -> V3 { n * (2 * n.z) - V3(0, 0, 1) }
    private static func glint(_ n: V3, _ l: V3, _ power: Float) -> Float { powf(max(0, dot(mirrored(n), l)), power) }
    private static func rim(_ n: V3, _ power: Float) -> Float {
        powf(1 - n.z, power) * saturate(0.25 + 0.75 * wrapped(n, behind, 0.9))
    }

    private static func matte(_ n: V3, albedo: V3, wrap: Float, ambient: Float) -> V3 {
        let k = wrapped(n, key, wrap), f = wrapped(n, fill, 0.55)
        // Light from below is weaker, as under an open sky.
        let sky = ambient * (0.72 + 0.28 * n.y)
        return albedo * (V3(repeating: sky) + V3(1, 0.975, 0.94) * (0.82 * k) + V3(0.78, 0.87, 1) * (0.17 * f))
    }

    private static func neutralClay(_ n: V3) -> V3 {
        matte(n, albedo: V3(0.57, 0.57, 0.58), wrap: 0.12, ambient: 0.09)
            + V3(0.86, 0.92, 1) * (0.18 * rim(n, 2.6)) + V3(repeating: 0.035 * glint(n, key, 14))
    }

    private static func warmClay(_ n: V3) -> V3 {
        matte(n, albedo: V3(0.62, 0.37, 0.25), wrap: 0.22, ambient: 0.12)
            + V3(1, 0.85, 0.7) * (0.14 * rim(n, 2.4)) + V3(1, 0.93, 0.85) * (0.07 * glint(n, key, 22))
    }

    private static func redWax(_ n: V3) -> V3 {
        // Light soaks through wax: it reaches round the terminator and glows at thin edges.
        let body = matte(n, albedo: V3(0.50, 0.035, 0.03), wrap: 0.55, ambient: 0.16)
        let through = V3(0.42, 0.05, 0.02) * (powf(1 - n.z, 1.6) * wrapped(n, behind, 1.0) * 0.55)
        let shine = 0.85 * glint(n, key, 130) + 0.10 * glint(n, key, 16) + 0.22 * glint(n, fill, 220)
        return body + through + V3(1, 0.94, 0.9) * shine
    }

    private static func pearl(_ n: V3) -> V3 {
        let edge = 1 - n.z
        // A faint shift of hue with angle, as a thin coat gives.
        let sheen = V3(cosf(5 * edge), cosf(5 * edge + 2.1), cosf(5 * edge + 4.2)) * 0.035 + V3(repeating: 1)
        return matte(n, albedo: V3(0.70, 0.68, 0.65), wrap: 0.42, ambient: 0.13) * sheen
            + V3(0.84, 0.92, 1) * (0.30 * powf(edge, 2.4)) + V3(repeating: 0.26 * glint(n, key, 40))
    }

    /// A long soft strip light at height `at`, seen in direction `r`.
    private static func strip(_ r: V3, at: Float, width: Float) -> Float {
        let d = (r.y - at) / width
        return expf(-d * d) * softwareSmooth(1.0, 0.55, abs(r.x))
    }

    private static func darkMetal(_ n: V3) -> V3 {
        let r = mirrored(n)
        let facing = 0.22 + 0.78 * powf(1 - n.z, 4)
        let room = 0.9 * strip(r, at: 0.55, width: 0.16) + 0.18 * strip(r, at: -0.32, width: 0.07)
            + 0.07 * (0.5 + 0.5 * r.y)
        return V3(0.030, 0.032, 0.038) + V3(0.74, 0.78, 0.86) * (facing * room) + V3(repeating: 0.45 * glint(n, key, 70))
    }

    /// A studio: a pale sky over a dark floor, with two soft boxes.
    private static func studio(_ r: V3) -> V3 {
        let sky = mix(V3(0.74, 0.79, 0.85), V3(0.20, 0.27, 0.42), powf(saturate(r.y), 0.6))
        let floor = mix(V3(0.19, 0.17, 0.155), V3(0.025, 0.025, 0.028), saturate(-r.y * 1.7))
        var light = mix(floor, sky, softwareSmooth(-0.03, 0.03, r.y))
        let turn = atan2f(r.x, r.z), rise = asinf(max(-1, min(1, r.y)))
        func box(_ at: V2, _ half: V2) -> Float {
            softwareSmooth(half.x, half.x * 0.8, abs(turn - at.x)) * softwareSmooth(half.y, half.y * 0.8, abs(rise - at.y))
        }
        light = mix(light, V3(0.97, 0.96, 0.93), box(V2(-0.75, 0.72), V2(0.42, 0.26)))
        light = mix(light, V3(0.80, 0.84, 0.90), 0.8 * box(V2(1.05, 0.42), V2(0.22, 0.30)))
        return light
    }

    private static func chrome(_ n: V3) -> V3 { studio(mirrored(n)) * 0.95 }

    private static func zebra(_ n: V3) -> V3 {
        let r = mirrored(n)
        let band = sinf(asinf(max(-1, min(1, r.y))) * 28)
        return V3(repeating: 0.03 + 0.89 * softwareSmooth(-0.3, 0.3, band))
    }

    /// Eight by eight lettered cells, `A1` at the top left, over a finer
    /// checker of four squares a cell. Columns differ in hue and rows in
    /// brightness, so a cell can be told from its neighbours at a glance.
    private static func makeChecker() -> Texture2D {
        let side = checkerSide, cells = checkerCells, cell = side / cells
        var strokes = [(a: V2, b: V2, cell: Int)]()
        let letters = Array("ABCDEFGH"), size = Float(cell) * 0.36
        for row in 0..<cells {
            for column in 0..<cells {
                let text = "\(letters[column])\(row + 1)"
                let origin = V2(Float(column * cell) + (Float(cell) - 2 * size) * 0.5, Float(row * cell) + (Float(cell) - size) * 0.5)
                for stroke in StrokeText.strokes(text, at: origin, size: size) {
                    strokes.append((stroke.0, stroke.1, row * cells + column))
                }
            }
        }
        var byCell = [[(V2, V2)]](repeating: [], count: cells * cells)
        for stroke in strokes { byCell[stroke.cell].append((stroke.a, stroke.b)) }
        var bytes = [SIMD4<UInt8>]()
        bytes.reserveCapacity(side * side)
        for y in 0..<side {
            for x in 0..<side {
                let column = x / cell, row = y / cell, light = (column + row).isMultiple(of: 2)
                let hue = Float(column) / Float(cells) * 6, c: Float = 0.16
                let k = c * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1))
                let tint: V3 = switch Int(hue) {
                case 0: V3(c, k, 0)
                case 1: V3(k, c, 0)
                case 2: V3(0, c, k)
                case 3: V3(0, k, c)
                case 4: V3(k, 0, c)
                default: V3(c, 0, k)
                }
                var color = V3(repeating: light ? 0.52 : 0.11) + tint * (light ? 1 : 0.45) - V3(repeating: 0.012 * Float(row))
                let fine = ((x * 4 / cell) + (y * 4 / cell)).isMultiple(of: 2)
                color *= fine ? 1.0 : 0.86
                let border = min(x % cell, y % cell, cell - 1 - x % cell, cell - 1 - y % cell)
                if border == 0 { color *= 0.55 }
                let ink = StrokeText.coverage(at: V2(Float(x) + 0.5, Float(y) + 0.5), of: byCell[row * cells + column],
                                              halfWidth: Float(cell) * 0.028)
                color = mix(color, V3(repeating: light ? 0.02 : 0.9), ink)
                bytes.append(Texture2D.Level.encoded(V4(color, 1), sRGB: true))
            }
        }
        return Texture2D(base: Texture2D.Level(validatedWidth: side, height: side, storage: .rgba8(bytes, sRGB: true)))
    }
}

/// Single-line lettering for small pictures: checker cells, the names of
/// the views of a contact sheet, the numbers along a grid.
enum StrokeText {
    /// The pen strokes of `text` with its top left corner at `origin`.
    /// Characters are `size` wide and tall, drawn in capitals.
    static func strokes(_ text: String, at origin: V2, size: Float) -> [(V2, V2)] {
        let unit = size / 8
        var result = [(V2, V2)](), corner = V2(origin.x + unit, origin.y)
        for character in text.uppercased() {
            defer { corner.x += size }
            if character.isWhitespace { continue }
            var pen: V2?
            var digits = PortableHUD.penPath(character).utf8.makeIterator()
            while let a = digits.next() {
                if a == 32 { pen = nil; continue }
                guard let b = digits.next() else { break }
                let next = corner + V2(Float(a - 48), Float(b - 48)) * unit
                if let pen { result.append((pen, next)) }
                pen = next
            }
        }
        return result
    }

    /// How much of the pixel centred on `p` the strokes cover, 0...1.
    static func coverage(at p: V2, of strokes: [(V2, V2)], halfWidth: Float) -> Float {
        var nearest = Float.infinity
        for (a, b) in strokes {
            let d = b - a, q = p - a
            let t = saturate((q.x * d.x + q.y * d.y) / max(1e-6, d.x * d.x + d.y * d.y))
            let off = q - d * t
            nearest = min(nearest, off.x * off.x + off.y * off.y)
        }
        return saturate(halfWidth + 0.5 - nearest.squareRoot())
    }
}
