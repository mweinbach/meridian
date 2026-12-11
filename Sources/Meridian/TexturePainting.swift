import Foundation

/// Resolution-independent decal layers in top-left UV coordinates. Source-over
/// and cutouts operate on premultiplied linear color. Coverage is integrated
/// over four samples per pixel, before sRGB conversion and mip generation.
public struct TexturePainting: Sendable, Codable, Equatable {
    public struct Layer: Sendable, Codable, Equatable {
        public enum Shape: String, Codable, CaseIterable, Sendable { case polygon, ellipse, line, rectangle }
        public var shape: Shape
        public var points: [V2]
        public var color: V3?
        public var opacity: Float?
        public var width: Float?
        public var erase: Bool?

        public init(shape: Shape, points: [V2], color: V3? = nil, opacity: Float? = nil,
                    width: Float? = nil, erase: Bool? = nil) {
            self.shape = shape
            self.points = points
            self.color = color
            self.opacity = opacity
            self.width = width
            self.erase = erase
        }
    }

    public var width, height: Int
    public var background: V3?
    public var layers: [Layer]

    public init(width: Int, height: Int, background: V3? = nil, layers: [Layer]) {
        self.width = width
        self.height = height
        self.background = background
        self.layers = layers
    }

    public func png() throws -> Data {
        guard (1...8192).contains(width), (1...8192).contains(height), !layers.isEmpty, layers.count <= 2048,
              layers.reduce(0, { $0 + $1.points.count }) <= 32768, background?.validRadiance != false else {
            throw ModelingError("Use 1...8192 pixels per axis and up to 2048 vector layers")
        }
        let size = V2(Float(width), Float(height))
        struct Stroke {
            let columns, rows: Range<Int>
            let source: V4
            let remaining: Float
            let inside: (V2) -> Bool
        }
        var strokes: [Stroke] = []
        for layer in layers {
            guard layer.points.count >= (layer.shape == .polygon ? 3 : 2),
                  (layer.shape == .line || layer.shape == .polygon || layer.points.count == 2),
                  layer.points.allSatisfy({ abs($0.x) <= 16 && abs($0.y) <= 16 }),
                  layer.color?.validRadiance != false, (0...1).contains(layer.opacity ?? 1),
                  (0.00001...4).contains(layer.width ?? 0.012) else { throw ModelingError("Invalid decal layer") }
            let p = layer.points.map { $0 * size }
            let color = layer.color ?? V3(repeating: 1)
            let radius = layer.shape == .line ? (layer.width ?? 0.012) * min(size.x, size.y) * 0.5 : 0
            let minX = p.map(\.x).min()!, maxX = p.map(\.x).max()!, minY = p.map(\.y).min()!, maxY = p.map(\.y).max()!
            let lo = V2(minX, minY), hi = V2(maxX, maxY)
            let x0 = max(0, Int(floorf(minX - radius))), x1 = min(width, Int(ceilf(maxX + radius)))
            let y0 = max(0, Int(floorf(minY - radius))), y1 = min(height, Int(ceilf(maxY + radius)))
            if x0 >= x1 || y0 >= y1 { continue }
            func inside(_ point: V2) -> Bool {
                switch layer.shape {
                case .rectangle:
                    return point.x >= lo.x && point.x <= hi.x && point.y >= lo.y && point.y <= hi.y
                case .ellipse:
                    let q = (2 * point - lo - hi) / (hi - lo)
                    return (q*q).sum() <= 1
                case .polygon:
                    var fill = false, previous = p[p.count - 1]
                    for vertex in p {
                        if (vertex.y > point.y) != (previous.y > point.y) {
                            let t = (point.y - previous.y) / (vertex.y - previous.y)
                            if point.x < previous.x + (vertex.x - previous.x) * t { fill.toggle() }
                        }
                        previous = vertex
                    }
                    return fill
                case .line:
                    for i in 1..<p.count {
                        let a = p[i-1], d = p[i] - a
                        let t = saturate(((point - a) * d).sum() / max(1e-9, (d*d).sum()))
                        let v = point - (a + d*t)
                        if (v*v).sum() <= radius * radius { return true }
                    }
                    return false
                }
            }
            let a = layer.opacity ?? 1
            strokes.append(Stroke(columns: x0..<x1, rows: y0..<y1,
                                  source: layer.erase == true ? .zero : V4(color * a, a),
                                  remaining: 1 - a, inside: inside))
        }
        // Composite every layer at the same four positions before resolving
        // the pixel. A single scanline keeps the extra sample storage bounded.
        let offsets = [V2(0.25, 0.25), V2(0.75, 0.25), V2(0.25, 0.75), V2(0.75, 0.75)]
        let clear = background.map { V4($0, 1) } ?? .zero
        // Stream large decals without a full-resolution intermediate. Keep
        // the original RGB/alpha detection for byte-identical legacy paints.
        let stream = width * height > Texture2D.Level.packingThreshold
            ? PNGScanlines(width: width, height: height, format: .rgba, compress: true) : nil
        var pixels: [V4] = [], row: [UInt8] = []
        if stream == nil { pixels.reserveCapacity(width * height) }
        else { row.reserveCapacity(width * 4) }
        for y in 0..<height {
            var samples = [V4](repeating: clear, count: width * 4)
            for stroke in strokes where stroke.rows.contains(y) {
                for x in stroke.columns {
                    let v = V2(Float(x), Float(y))
                    for s in offsets.indices where stroke.inside(v + offsets[s]) {
                        let i = x * 4 + s
                        samples[i] = samples[i] * stroke.remaining + stroke.source
                    }
                }
            }
            for i in stride(from: 0, to: samples.count, by: 4) {
                let c = samples[i] + samples[i + 1] + samples[i + 2] + samples[i + 3]
                let pixel = c.w > 0 ? V4(c.x / c.w, c.y / c.w, c.z / c.w, c.w * 0.25) : .zero
                if stream == nil { pixels.append(pixel) }
                else {
                    let p = Texture2D.Level.encoded(pixel, sRGB: true)
                    row.append(p.x)
                    row.append(p.y)
                    row.append(p.z)
                    row.append(p.w)
                }
            }
            if let stream {
                stream.append(row)
                row.removeAll(keepingCapacity: true)
            }
        }
        if let stream { return stream.finish() }
        return Texture2D(singleLevel: .init(validatedWidth: width, height: height, pixels: pixels)).png()
    }
}
