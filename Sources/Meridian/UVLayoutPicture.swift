import Foundation

/// How to draw a texture layout as a picture.
public struct UVPictureOptions: Sendable, Equatable {
    /// Picture size in pixels; a height of nil follows the window's shape.
    public var width = 512
    public var height: Int?
    /// The texture area shown, v running down; nil fits the tiles and every island.
    public var low: V2?, high: V2?
    /// islands (a tint each), stretch (density against the island's, blue to red),
    /// angle (shear, blue to red) or plain (no fill).
    public var color = "islands"
    /// Drawn under the islands across the whole picture, repeating; nil leaves plain tiles.
    public var texture: Texture2D?
    /// A grey checker under the islands, eight squares to a tile.
    public var checker = false
    /// Island numbers at each island's middle.
    public var labels = false
    /// Edges of every face as well as island borders; borders and marked seams always show.
    public var edges = true
    /// Faces drawn; nil draws every face.
    public var faces: [Bool]?
    /// Faces drawn highlighted.
    public var selected: [Bool]?
    /// Tiles along u outlined from u = 0.
    public var tiles = 1
    /// Four samples a pixel for smooth edges.
    public var smooth = true

    public init() {}

    public static func == (a: Self, b: Self) -> Bool {
        a.width == b.width && a.height == b.height && a.low == b.low && a.high == b.high && a.color == b.color
            && a.texture === b.texture && a.checker == b.checker && a.labels == b.labels && a.edges == b.edges
            && a.faces == b.faces && a.selected == b.selected && a.tiles == b.tiles && a.smooth == b.smooth
    }

    public static let colors = ["islands", "stretch", "angle", "plain"]
}

/// A drawn texture layout: packed sRGB triples, rows top to bottom, and the texture
/// window it shows so a pointer can be mapped back to texture coordinates.
public struct UVPicture: Sendable, Equatable {
    public var width: Int, height: Int
    public var rgb: [UInt8]
    /// Texture coordinates at the picture's top-left and bottom-right corners.
    public var low: V2, high: V2

    public func png() -> Data { HDRFrame.png(width: width, height: height, rgb: rgb) }

    /// The texture coordinate under a picture point in pixels.
    public func uv(at point: V2) -> V2 {
        low + (high - low) * point / V2(Float(width), Float(height))
    }
}

extension PolyMesh {
    /// Draw the texture layout: tiles, an optional checker or texture underneath,
    /// islands tinted or coloured by stretch, faces turned over in red, edges, island
    /// borders in white, marked seams in orange and the selection in yellow.
    public func uvPicture(_ options: UVPictureOptions = .init()) throws -> UVPicture {
        guard (16...4096).contains(options.width) else { throw ModelingError("Expected a picture width in 16...4096, got \(options.width)") }
        if let h = options.height, !(16...4096).contains(h) { throw ModelingError("Expected a picture height in 16...4096, got \(h)") }
        guard UVPictureOptions.colors.contains(options.color) else {
            throw ModelingError("Unknown layout colour '\(options.color)'; expected one of \(UVPictureOptions.colors.joined(separator: ", "))")
        }
        guard (1...100).contains(options.tiles) else { throw ModelingError("Expected 1...100 texture tiles, got \(options.tiles)") }
        for (name, flags) in [("faces", options.faces), ("selected", options.selected)] where flags != nil && flags!.count != faceCount {
            throw ModelingError("Expected one \(name) flag per face")
        }
        let shown = (0..<faceCount).map { options.faces?[$0] != false }
        // The window: the tiles and every shown island, with a little room, unless given.
        var low = V2(0, 0), high = V2(Float(options.tiles), 1)
        for f in 0..<faceCount where shown[f] {
            for h in face(f) where uvs[h].x.isFinite && uvs[h].y.isFinite {
                low = pointwiseMin(low, uvs[h])
                high = pointwiseMax(high, uvs[h])
            }
        }
        let pad = max(high.x - low.x, high.y - low.y) * 0.03
        low = options.low ?? low - pad
        high = options.high ?? high + pad
        guard high.x > low.x, high.y > low.y, (high - low).x.isFinite, (high - low).y.isFinite else {
            throw ModelingError("Expected a window whose high corner lies right of and below its low corner")
        }
        let width = options.width
        let height = options.height ?? max(16, min(4096, Int((Float(width) * (high.y - low.y) / (high.x - low.x)).rounded())))
        // Square texels: widen the window along the axis with room to spare.
        let perPixel = max((high.x - low.x) / Float(width), (high.y - low.y) / Float(height))
        let middle = (low + high) / 2, half = V2(Float(width), Float(height)) * perPixel / 2
        low = middle - half
        high = middle + half
        let canvas = UVCanvas(width: width, height: height, samples: options.smooth ? 2 : 1, low: low, perPixel: perPixel)
        var image = canvas.blank(V3(0.16, 0.16, 0.17))

        // Underneath: tiles, then the texture or checker over the whole window.
        canvas.fill(&image, V3(0.24, 0.24, 0.26)) { uv in uv.x >= 0 && uv.y >= 0 && uv.x < Float(options.tiles) && uv.y < 1 }
        if let texture = options.texture {
            canvas.paint(&image) { uv in
                let c = texture.sample(V2(uv.x - uv.x.rounded(.down), uv.y - uv.y.rounded(.down)), lod: 0)
                return (UVCanvas.display(V3(c.x, c.y, c.z)), 1)
            }
        } else if options.checker {
            canvas.paint(&image) { uv in
                let odd = (Int((uv.x * 8).rounded(.down)) + Int((uv.y * 8).rounded(.down))) & 1 == 1
                let inside = uv.x >= 0 && uv.y >= 0 && uv.x < Float(options.tiles) && uv.y < 1
                return (V3(repeating: odd ? 0.42 : 0.58) * (inside ? 1 : 0.6), 1)
            }
        }

        // Faces: tinted by island, or by stretch against the island's own density.
        let (island, count) = uvIslands()
        let tc = triangleCorners(), owners = triangleFaces()
        var texture = [Double](repeating: 0, count: count), surface = [Double](repeating: 0, count: count)
        var shapes: [UVTriangleShape] = []
        shapes.reserveCapacity(tc.count / 3)
        for t in 0..<tc.count / 3 {
            let shape = uvShape(tc[t * 3], tc[t * 3 + 1], tc[t * 3 + 2])
            shapes.append(shape)
            texture[island[owners[t]]] += shape.image
            surface[island[owners[t]]] += shape.area
        }
        let fillAlpha: Float = options.texture != nil || options.checker ? 0.45 : 0.75
        for t in shapes.indices where shown[owners[t]] {
            let i = island[owners[t]], shape = shapes[t]
            let flipped = shape.image != 0 && (shape.image < 0) != (texture[i] < 0)
            var color: V3
            switch options.color {
            case "islands": color = UVCanvas.tint(i)
            case "plain": color = V3(repeating: 0.5)
            default:
                let density = surface[i] > 0 ? abs(texture[i]) / surface[i] : 0
                var amount: Double
                if options.color == "angle" {
                    amount = shape.small > 0 ? shape.large / shape.small - 1 : 1
                } else {
                    let ratio = density > 0 ? shape.large * shape.small / density : 0
                    amount = ratio > 0 ? max(ratio, 1 / ratio) - 1 : 1
                }
                color = UVCanvas.heat(Float(min(1, max(0, amount))))
            }
            if flipped { color = V3(0.9, 0.12, 0.1) }
            let alpha: Float = options.color == "plain" && !flipped ? 0.25 : fillAlpha
            canvas.triangle(&image, uvs[tc[t * 3]], uvs[tc[t * 3 + 1]], uvs[tc[t * 3 + 2]], color, alpha)
        }
        if let selected = options.selected {
            for t in shapes.indices where shown[owners[t]] && selected[owners[t]] {
                canvas.triangle(&image, uvs[tc[t * 3]], uvs[tc[t * 3 + 1]], uvs[tc[t * 3 + 2]], V3(1, 0.72, 0.2), 0.45)
            }
        }

        // Edges: inner ones faint and only when long enough to read, borders white, seams orange.
        let pixel = perPixel
        for f in 0..<faceCount where shown[f] {
            for h in face(f) {
                let a = uvs[h], b = uvs[next(h)], t = twins[h]
                let border = t < 0 || !uvContinuous(h) || !shown[cornerFaces[t]]
                if seams[edges[h]] { canvas.line(&image, a, b, V3(1, 0.45, 0.1), 1, width: 2) }
                else if border { canvas.line(&image, a, b, V3(0.95, 0.95, 0.95), 0.95, width: 1.25) }
                else if options.edges && h < t && ((b - a) * (b - a)).sum() > 9 * pixel * pixel { canvas.line(&image, a, b, V3(0.05, 0.05, 0.06), 0.45, width: 1) }
            }
        }
        if let selected = options.selected {
            for f in 0..<faceCount where shown[f] && selected[f] {
                for h in face(f) where twins[h] < 0 || !selected[cornerFaces[twins[h]]] || !uvContinuous(h) {
                    canvas.line(&image, uvs[h], uvs[next(h)], V3(1, 0.72, 0.2), 1, width: 1.5)
                }
            }
        }
        // Tile outlines.
        for k in 0...options.tiles { canvas.line(&image, V2(Float(k), 0), V2(Float(k), 1), V3(0.55, 0.55, 0.6), 0.8, width: 1) }
        for v: Float in [0, 1] { canvas.line(&image, V2(0, v), V2(Float(options.tiles), v), V3(0.55, 0.55, 0.6), 0.8, width: 1) }

        var picture = canvas.resolve(image)
        if options.labels {
            // Each island's number at the middle of its area.
            var centers = [D2](repeating: .zero, count: count), weights = [Double](repeating: 0, count: count)
            for t in shapes.indices where shown[owners[t]] {
                let i = island[owners[t]], w = abs(shapes[t].image) + 1e-12
                let sum: V2 = uvs[tc[t * 3]] + uvs[tc[t * 3 + 1]] + uvs[tc[t * 3 + 2]]
                centers[i] += D2(sum) / 3 * w
                weights[i] += w
            }
            // The middle of a ring lies in its hole: take the triangle middle nearest it instead.
            var nearest = [(distance: Double, point: D2)](repeating: (.infinity, .zero), count: count)
            for t in shapes.indices where shown[owners[t]] {
                let sum: V2 = uvs[tc[t * 3]] + uvs[tc[t * 3 + 1]] + uvs[tc[t * 3 + 2]]
                let i = island[owners[t]], middle = D2(sum) / 3
                let d = middle - centers[i] / weights[i], distance = (d * d).sum()
                if distance < nearest[i].distance { nearest[i] = (distance, middle) }
            }
            // Largest islands first; a number that would cover one already drawn is left out.
            var drawn: [SIMD4<Float>] = []
            for i in (0..<count).sorted(by: { weights[$0] != weights[$1] ? weights[$0] > weights[$1] : $0 < $1 }) where weights[i] > 0 {
                let at = (V2(nearest[i].point) - low) / perPixel
                let half = V2(Float(String(i).count * 6), 7) + 2
                let box = SIMD4(at.x - half.x, at.y - half.y, at.x + half.x, at.y + half.y)
                guard !drawn.contains(where: { $0.x < box.z && box.x < $0.z && $0.y < box.w && box.y < $0.w }) else { continue }
                drawn.append(box)
                canvas.label(&picture, String(i), at: at)
            }
        }
        return UVPicture(width: width, height: height, rgb: picture, low: low, high: high)
    }
}

/// A supersampled colour buffer over a window of texture space, in display (sRGB) values.
struct UVCanvas {
    let width: Int, height: Int, samples: Int
    let low: V2, perPixel: Float
    var columns: Int { width * samples }
    var rows: Int { height * samples }

    func blank(_ color: V3) -> [V3] { [V3](repeating: color, count: columns * rows) }

    /// Picture sample position of a texture coordinate.
    func place(_ uv: V2) -> V2 { (uv - low) / perPixel * Float(samples) }
    func texture(_ x: Int, _ y: Int) -> V2 { low + (V2(Float(x), Float(y)) + 0.5) / Float(samples) * perPixel }

    func fill(_ image: inout [V3], _ color: V3, where inside: (V2) -> Bool) {
        for y in 0..<rows { for x in 0..<columns where inside(texture(x, y)) { image[y * columns + x] = color } }
    }

    func paint(_ image: inout [V3], _ shade: (V2) -> (V3, Float)) {
        for y in 0..<rows {
            for x in 0..<columns {
                let (c, a) = shade(texture(x, y))
                image[y * columns + x] += (c - image[y * columns + x]) * a
            }
        }
    }

    func triangle(_ image: inout [V3], _ p: V2, _ q: V2, _ r: V2, _ color: V3, _ alpha: Float) {
        let a = place(p), b = place(q), c = place(r)
        let area = (b - a).cross(c - a)
        guard area != 0, area.isFinite else { return }
        let lowX = max(0, Int(min(a.x, b.x, c.x).rounded(.down))), highX = min(columns - 1, Int(max(a.x, b.x, c.x).rounded(.up)))
        let lowY = max(0, Int(min(a.y, b.y, c.y).rounded(.down))), highY = min(rows - 1, Int(max(a.y, b.y, c.y).rounded(.up)))
        guard lowX <= highX, lowY <= highY else { return }
        let s: Float = area > 0 ? 1 : -1
        for y in lowY...highY {
            for x in lowX...highX {
                let m = V2(Float(x) + 0.5, Float(y) + 0.5)
                let u = (b - a).cross(m - a) * s, v = (c - b).cross(m - b) * s, w = (a - c).cross(m - c) * s
                guard u >= 0, v >= 0, w >= 0 else { continue }
                image[y * columns + x] += (color - image[y * columns + x]) * alpha
            }
        }
    }

    /// A segment `width` picture pixels wide, its ends rounded.
    func line(_ image: inout [V3], _ p: V2, _ q: V2, _ color: V3, _ alpha: Float, width: Float) {
        let a = place(p), b = place(q), r = width * Float(samples) / 2
        guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return }
        let lowX = max(0, Int((min(a.x, b.x) - r).rounded(.down))), highX = min(columns - 1, Int((max(a.x, b.x) + r).rounded(.up)))
        let lowY = max(0, Int((min(a.y, b.y) - r).rounded(.down))), highY = min(rows - 1, Int((max(a.y, b.y) + r).rounded(.up)))
        guard lowX <= highX, lowY <= highY else { return }
        let d = b - a, length = (d * d).sum()
        for y in lowY...highY {
            for x in lowX...highX {
                let m = V2(Float(x) + 0.5, Float(y) + 0.5) - a
                let t = length > 0 ? min(1, max(0, (m * d).sum() / length)) : 0
                let e = m - d * t
                guard (e * e).sum() <= r * r else { continue }
                image[y * columns + x] += (color - image[y * columns + x]) * alpha
            }
        }
    }

    /// Average the samples of each pixel into bytes.
    func resolve(_ image: [V3]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height * 3)
        let weight = 1 / Float(samples * samples)
        for y in 0..<height {
            for x in 0..<width {
                var sum = V3.zero
                for j in 0..<samples { for i in 0..<samples { sum += image[(y * samples + j) * columns + x * samples + i] } }
                let c = pointwiseMin(pointwiseMax(sum * weight, V3.zero), V3.one) * 255
                for k in 0..<3 { out[(y * width + x) * 3 + k] = UInt8(c[k].rounded()) }
            }
        }
        return out
    }

    /// Digits five by seven, two pixels to a dot, white over a dark rim, centred on `at`.
    func label(_ rgb: inout [UInt8], _ text: String, at: V2) {
        let dot = 2, digits = text.compactMap { $0.wholeNumberValue }
        let textWidth = digits.count * 6 * dot - dot, textHeight = 7 * dot
        let x0 = Int(at.x.rounded()) - textWidth / 2, y0 = Int(at.y.rounded()) - textHeight / 2
        func set(_ x: Int, _ y: Int, _ v: UInt8) {
            guard x >= 0, y >= 0, x < width, y < height else { return }
            for k in 0..<3 { rgb[(y * width + x) * 3 + k] = v }
        }
        for pass in 0..<2 {
            for (n, d) in digits.enumerated() {
                for row in 0..<7 {
                    for col in 0..<5 where Self.font[d][row] >> (4 - col) & 1 == 1 {
                        for j in 0..<dot {
                            for i in 0..<dot {
                                let x = x0 + n * 6 * dot + col * dot + i, y = y0 + row * dot + j
                                if pass == 0 { for oy in -1...1 { for ox in -1...1 { set(x + ox, y + oy, 20) } } }
                                else { set(x, y, 255) }
                            }
                        }
                    }
                }
            }
        }
    }

    static let font: [[UInt8]] = [
        [0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E], [0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E],
        [0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F], [0x1F, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0E],
        [0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02], [0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E],
        [0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E], [0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
        [0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E], [0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C],
    ]

    /// A distinct soft colour for each island, by the golden angle around the hue circle.
    static func tint(_ i: Int) -> V3 {
        let hue = Float((Double(i) * 0.618033988749895).truncatingRemainder(dividingBy: 1)) * 6
        let s: Float = 0.55, v: Float = 0.92, sector = Int(hue) % 6, f = hue - Float(Int(hue))
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch sector {
        case 0: return V3(v, t, p)
        case 1: return V3(q, v, p)
        case 2: return V3(p, v, t)
        case 3: return V3(p, q, v)
        case 4: return V3(t, p, v)
        default: return V3(v, p, q)
        }
    }

    /// Blue for none through cyan, green and yellow to red for the most.
    static func heat(_ amount: Float) -> V3 {
        let stops: [V3] = [V3(0.15, 0.3, 0.95), V3(0.1, 0.8, 0.9), V3(0.2, 0.85, 0.3), V3(0.95, 0.85, 0.15), V3(0.95, 0.15, 0.1)]
        let x = amount * Float(stops.count - 1), i = min(stops.count - 2, Int(x))
        return stops[i] + (stops[i + 1] - stops[i]) * (x - Float(i))
    }

    /// Linear light to display values, by search in the byte decoding table so every platform agrees.
    static func display(_ c: V3) -> V3 {
        let table = TextureTransfer.byte
        func one(_ v: Float) -> Float {
            var lo = 0, hi = 255
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if table[mid] <= v { lo = mid } else { hi = mid - 1 }
            }
            return Float(lo) / 255
        }
        return V3(one(c.x), one(c.y), one(c.z))
    }
}

extension SIMD2 where Scalar == Float {
    @inline(__always) func cross(_ o: Self) -> Float { x * o.y - y * o.x }
}
