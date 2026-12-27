import Foundation

/// A closed cardinal spline. Vertices keep their correspondence across keys.
/// Coordinates and feather (fraction of picture height) scale with the output.
public struct CompositeRoto: Codable, Equatable, Sendable {
    public struct Key: Codable, Equatable, Sendable {
        public var frame: Int
        public var points: [V2]
        public var feather: Float

        public init(frame: Int, points: [V2], feather: Float = 0) {
            self.frame = frame
            self.points = points
            self.feather = feather
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: AnyCodingKey.self)
            try c.rejectUnknown(["frame", "points", "feather"], context: "roto.key")
            try self.init(frame: c.decode(Int.self, forKey: AnyCodingKey("frame")),
                          points: c.decode([V2].self, forKey: AnyCodingKey("points")),
                          feather: c.decodeIfPresent(Float.self, forKey: AnyCodingKey("feather")) ?? 0)
        }
    }

    public var keys: [Key]
    public var smoothness: Float
    public var invert: Bool

    public init(keys: [Key], smoothness: Float = 1, invert: Bool = false) {
        self.keys = keys
        self.smoothness = smoothness
        self.invert = invert
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        try c.rejectUnknown(["keys", "smoothness", "invert"], context: "roto")
        try self.init(keys: c.decode([Key].self, forKey: AnyCodingKey("keys")),
                      smoothness: c.decodeIfPresent(Float.self, forKey: AnyCodingKey("smoothness")) ?? 1,
                      invert: c.decodeIfPresent(Bool.self, forKey: AnyCodingKey("invert")) ?? false)
    }

    public func validate() throws {
        guard let first = keys.first, (3...128).contains(first.points.count),
              keys.count <= 4096, (0...1).contains(smoothness) else {
            throw CompositeError("roto: expected 1...4096 keys, 3...128 points and smoothness 0...1")
        }
        var last = -1
        for key in keys {
            guard key.frame > last, key.frame <= Int(Int32.max), key.points.count == first.points.count,
                  key.points.allSatisfy({ (-1...2).contains($0.x) && (-1...2).contains($0.y) }),
                  (0...0.25).contains(key.feather) else {
                throw CompositeError("roto frame \(key.frame): check frame order, point count, coordinates and feather")
            }
            last = key.frame
        }
    }

    public func shape(at frame: Int) -> Key? {
        guard let first = keys.first else { return nil }
        guard frame > first.frame else { return first }
        guard let i = keys.firstIndex(where: { $0.frame >= frame }) else { return keys.last }
        let a = keys[i - 1], b = keys[i]
        if frame == b.frame { return b }
        let t = Float(frame - a.frame) / Float(b.frame - a.frame)
        let points = zip(a.points, b.points).map { $0 + ($1 - $0) * t }
        return Key(frame: frame, points: points, feather: a.feather + (b.feather - a.feather) * t)
    }

    public mutating func setKey(_ key: Key) throws {
        var next = self
        next.keys.removeAll { $0.frame == key.frame }
        next.keys.append(key)
        next.keys.sort { $0.frame < $1.frame }
        try next.validate()
        self = next
    }

    /// Closed cubic Hermite segments with symmetric tangents. Used both for the
    /// authoring overlay and the CPU scan converter, including the closing edge.
    public func outline(at frame: Int, size: V2) -> [V2] {
        guard let shape = shape(at: frame) else { return [] }
        let p = shape.points.map { $0 * size }
        if smoothness == 0 { return p }
        var vertices = [V2]()
        for i in p.indices {
            let a = p[i], b = p[(i + 1) % p.count]
            let m = (b - p[(i + p.count - 1) % p.count]) * (smoothness * 0.5)
            let n = (p[(i + 2) % p.count] - a) * (smoothness * 0.5)
            let length = max(abs(a.x - b.x), abs(a.y - b.y))
            let steps = min(128, max(8, Int(ceilf(length / 12))))
            for k in 0..<steps {
                let t = Float(k) / Float(steps), u = 1 - t
                let s = t * t * (3 - 2 * t)
                let center = a * (1 - s) + b * s
                vertices.append(center + (m * u - n * t) * (t * u))
            }
        }
        return vertices
    }

    func matte(width: Int, height: Int, frame: Int, threads: Int?) -> [V3] {
        let contour = outline(at: frame, size: V2(Float(width), Float(height)))
        var weights = [Float](repeating: 0, count: width * height)
        // Even-odd fill at four sub-rows per pixel. Accumulate exact horizontal
        // coverage of each span so a moving, unfeathered edge stays antialiased.
        var crossings = [[Float]](repeating: [], count: height * 4)
        var a = contour.last!
        for b in contour {
            let start = max(0, Int(ceilf(min(a.y, b.y) * 4 - 0.5)))
            let end = min(height * 4, Int(ceilf(max(a.y, b.y) * 4 - 0.5)))
            if start < end {
                for row in start..<end {
                    let y = (Float(row) + 0.5) * 0.25
                    crossings[row].append(a.x + (b.x - a.x) * ((y - a.y) / (b.y - a.y)))
                }
            }
            a = b
        }
        for (row, hits) in crossings.enumerated() where hits.count >= 2 {
            let sorted = hits.sorted()
            let offset = (row / 4) * width
            for i in stride(from: 0, to: sorted.count - 1, by: 2) {
                let left = max(0, sorted[i]), right = min(Float(width), sorted[i + 1])
                guard left < right else { continue }
                for x in Int(left)..<Int(ceilf(right)) {
                    let span = min(Float(x + 1), right) - max(Float(x), left)
                    weights[offset + x] += 0.25 * span
                }
            }
        }
        // Use the compositor's existing bounded scalar feather kernel.
        let radius = min(128, shape(at: frame)!.feather * Float(height))
        if radius > 0 {
            weights = CompositeOps.gaussianBlurScalar(weights, width: width, height: height, radius: radius, threads: threads)
        }
        return weights.map { V3(repeating: invert ? 1 - $0 : $0) }
    }
}
