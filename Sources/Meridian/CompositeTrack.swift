import Foundation

/// Explicit order avoids directory enumeration and filename assumptions at render time.
/// Timing, like a track sample, is in the compositor's integer frameIndex domain.
public struct CompositePlate: Codable, Equatable, Sendable {
    public var paths: [String]
    public var firstFrame: Int

    public init(paths: [String], firstFrame: Int = 0) {
        self.paths = paths
        self.firstFrame = firstFrame
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        try c.rejectUnknown(["paths", "firstFrame"], context: "plate")
        try self.init(paths: c.decode([String].self, forKey: AnyCodingKey("paths")),
                      firstFrame: c.decodeIfPresent(Int.self, forKey: AnyCodingKey("firstFrame")) ?? 0)
    }

    func validate() throws {
        guard (1...21600).contains(paths.count), firstFrame >= 0, firstFrame <= Int(Int32.max) - (paths.count - 1) else {
            throw CompositeError("plate: expected 1...21600 EXRs and a nonnegative first frame")
        }
    }

    public func image(at frame: Int, root: URL) throws -> HDRFrame {
        try validate()
        let index = frame <= firstFrame ? 0 : min(paths.count - 1, frame - firstFrame)
        return try Compositor.loadImage(paths[index], root: root)
    }

    public func analyze(_ track: CompositeTrack, root: URL) throws -> CompositeTrack {
        try validate()
        guard let start = track.samples.first?.frame, start >= firstFrame else {
            throw CompositeError("plate: place the first seed within this sequence before analysis")
        }
        return try track.analyzed(through: firstFrame + paths.count - 1) { try image(at: $0, root: root) }
    }
}

/// Authored and measured points share normalized, top-left-origin image coordinates.
/// A lost observation holds the last accepted position until reacquired or reseeded.
public struct CompositeTrack: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        case matchMove, stabilize, cornerPin
    }

    public struct Sample: Codable, Equatable, Sendable {
        public enum State: String, Codable, Sendable { case seed, tracked, lost }
        public var frame: Int
        public var points: [V2]
        public var state: State
        public var confidence: Float

        public init(frame: Int, points: [V2], state: State = .seed, confidence: Float = 1) {
            self.frame = frame
            self.points = points
            self.state = state
            self.confidence = confidence
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: AnyCodingKey.self)
            try c.rejectUnknown(["frame", "points", "state", "confidence"], context: "track.sample")
            try self.init(frame: c.decode(Int.self, forKey: AnyCodingKey("frame")),
                          points: c.decode([V2].self, forKey: AnyCodingKey("points")),
                          state: c.decodeIfPresent(State.self, forKey: AnyCodingKey("state")) ?? .seed,
                          confidence: c.decodeIfPresent(Float.self, forKey: AnyCodingKey("confidence")) ?? 1)
        }
    }

    public var samples: [Sample]
    public var mode: Mode
    public var patchRadius: Int
    public var searchRadius: Int
    public var minimumConfidence: Float

    public init(samples: [Sample], mode: Mode = .matchMove, patchRadius: Int = 4,
                searchRadius: Int = 12, minimumConfidence: Float = 0.7) {
        self.samples = samples
        self.mode = mode
        self.patchRadius = patchRadius
        self.searchRadius = searchRadius
        self.minimumConfidence = minimumConfidence
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        try c.rejectUnknown(["samples", "mode", "patchRadius", "searchRadius", "minimumConfidence"], context: "track")
        try self.init(samples: c.decode([Sample].self, forKey: AnyCodingKey("samples")),
                      mode: c.decodeIfPresent(Mode.self, forKey: AnyCodingKey("mode")) ?? .matchMove,
                      patchRadius: c.decodeIfPresent(Int.self, forKey: AnyCodingKey("patchRadius")) ?? 4,
                      searchRadius: c.decodeIfPresent(Int.self, forKey: AnyCodingKey("searchRadius")) ?? 12,
                      minimumConfidence: c.decodeIfPresent(Float.self, forKey: AnyCodingKey("minimumConfidence")) ?? 0.7)
    }

    public func validate() throws {
        guard let first = samples.first, first.state == .seed, samples.count <= 21600,
              [1, 4].contains(first.points.count), mode != .cornerPin || first.points.count == 4 else {
            throw CompositeError("track: start with one point or four ordered corners. A corner pin needs four.")
        }
        guard (2...12).contains(patchRadius), (1...64).contains(searchRadius),
              (0.1...1).contains(minimumConfidence) else {
            throw CompositeError("track: patch radius 2...12, search radius 1...64, minimum confidence 0.1...1")
        }
        var previous = -1
        var held = first.points
        for sample in samples {
            guard sample.frame > previous, sample.frame <= Int(Int32.max), (0...1).contains(sample.confidence),
                  sample.points.count == first.points.count, Self.valid(sample.points),
                  sample.state != .lost || sample.points == held else {
                throw CompositeError("track frame \(sample.frame): check frame order, confidence and point geometry")
            }
            previous = sample.frame
            held = sample.points
        }
    }

    /// Clockwise corners in image space. A folded quadrilateral has no usable pin.
    static func valid(_ points: [V2]) -> Bool {
        guard points.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else { return false }
        if points.count == 1 { return true }
        guard points.count == 4 else { return false }
        for i in 0..<4 {
            let a = points[(i + 1) % 4] - points[i]
            let b = points[(i + 2) % 4] - points[(i + 1) % 4]
            if a.x * b.y - a.y * b.x <= 1e-6 { return false }
        }
        return true
    }

    /// Replace a measurement and invalidate predictions only up to the next hand correction.
    public mutating func setSeed(frame: Int, points: [V2]) throws {
        var next = self
        let end = samples.first { $0.frame > frame && $0.state == .seed }?.frame ?? Int.max
        next.samples.removeAll { $0.frame >= frame && $0.frame < end }
        next.samples.append(.init(frame: frame, points: points))
        next.samples.sort { $0.frame < $1.frame }
        try next.validate()
        self = next
    }

    /// Hold endpoints and lost segments. Interpolate sparse valid corrections on a seek.
    public func sample(at frame: Int) -> Sample? {
        guard let first = samples.first else { return nil }
        if frame <= first.frame { return first }
        var lo = 0, hi = samples.count
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if samples[mid].frame <= frame { lo = mid } else { hi = mid }
        }
        let a = samples[lo]
        guard a.frame != frame, hi < samples.count, a.state != .lost else { return a }
        let b = samples[hi]
        guard b.state != .lost else { return a }
        let t = Float(frame - a.frame) / Float(b.frame - a.frame)
        let points = zip(a.points, b.points).map { $0 + ($1 - $0) * t }
        guard Self.valid(points) else { return Sample(frame: frame, points: a.points, state: .lost, confidence: 0) }
        return Sample(frame: frame, points: points, state: .tracked, confidence: min(a.confidence, b.confidence))
    }
}
