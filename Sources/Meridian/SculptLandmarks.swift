import Foundation

/// A named point that rides on a sculpt: a triangle's three vertices and the
/// weights of the point among them. Brushes and filters move vertices and
/// never renumber them, so the point follows the surface through every edit.
public struct SculptLandmark: Codable, Sendable, Equatable {
    public var vertices: SIMD3<Int32>
    public var weights: V3

    public init(vertices: SIMD3<Int32>, weights: V3) {
        self.vertices = vertices
        self.weights = weights
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case vertices, weights }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "landmark")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(vertices: try c.decode(SIMD3<Int32>.self, forKey: .vertices), weights: try c.decode(V3.self, forKey: .weights))
    }
}

/// What a scene keeps beside a sculpt's surface: its landmarks and how many
/// strokes have been laid on it. Saved with the scene, and only when used.
public struct SculptNotes: Codable, Sendable, Equatable {
    public static let mostLandmarks = 256

    public var landmarks: [String: SculptLandmark]
    public var strokes: Int
    public var hiddenGroups: Set<Int32> = []

    public init(landmarks: [String: SculptLandmark] = [:], strokes: Int = 0) {
        self.landmarks = landmarks
        self.strokes = strokes
    }

    public var isEmpty: Bool { landmarks.isEmpty && strokes == 0 && hiddenGroups.isEmpty }

    enum CodingKeys: String, CodingKey, CaseIterable { case landmarks, strokes, hiddenGroups }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "sculpt notes")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(landmarks: try c.decodeIfPresent([String: SculptLandmark].self, forKey: .landmarks) ?? [:],
                  strokes: try c.decodeIfPresent(Int.self, forKey: .strokes) ?? 0)
        hiddenGroups = try c.decodeIfPresent(Set<Int32>.self, forKey: .hiddenGroups) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if !landmarks.isEmpty { try c.encode(landmarks, forKey: .landmarks) }
        if strokes != 0 { try c.encode(strokes, forKey: .strokes) }
        if !hiddenGroups.isEmpty { try c.encode(hiddenGroups.sorted(), forKey: .hiddenGroups) }
    }

    /// Throws unless every landmark lies on `sculpt` and the counts are in range.
    public func validate(on sculpt: Sculpt) throws {
        guard hiddenGroups.allSatisfy({ $0 >= 0 }) else { throw ModelingError("Hidden face groups must be nonnegative") }
        guard strokes >= 0 else { throw ModelingError("A sculpt's stroke count must be 0 or more") }
        guard landmarks.count <= Self.mostLandmarks else {
            throw ModelingError("A sculpt keeps at most \(Self.mostLandmarks) landmarks; this has \(landmarks.count)")
        }
        for name in landmarks.keys.sorted() {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 160 else {
                throw ModelingError("A landmark needs a name of 1...160 characters")
            }
            guard sculpt.position(of: landmarks[name]!) != nil else {
                throw ModelingError("Landmark \(name) is not on the surface: it names a vertex the sculpt does not have, or weights that do not add up to 1")
            }
        }
    }

    /// The same notes for another surface: each landmark goes to the point of
    /// `next` nearest to where it was on `old`. One that `old` cannot place is dropped.
    public func moved(from old: Sculpt, to next: Sculpt) -> SculptNotes {
        var result = self
        for name in landmarks.keys.sorted() {
            result.landmarks[name] = old.position(of: landmarks[name]!).flatMap { next.landmark(at: $0) }
        }
        return result
    }
}

extension Sculpt {
    /// The landmark at the point of the surface nearest to `point`.
    public func landmark(at point: V3) -> SculptLandmark? {
        closest(to: point).map { SculptLandmark(vertices: $0.vertices, weights: $0.weights) }
    }

    private func holds(_ landmark: SculptLandmark) -> Bool {
        let v = landmark.vertices, w = landmark.weights
        guard v.x >= 0, v.y >= 0, v.z >= 0, Int(max(v.x, v.y, v.z)) < vertexSlotCount,
              isVertexAlive(Int(v.x)), isVertexAlive(Int(v.y)), isVertexAlive(Int(v.z)) else { return false }
        guard w.x.isFinite, w.y.isFinite, w.z.isFinite, w.min() >= -1e-4 else { return false }
        return abs(w.x + w.y + w.z - 1) <= 1e-3
    }

    /// Where a landmark is now, or nil when it does not belong to this surface.
    public func position(of landmark: SculptLandmark) -> V3? {
        guard holds(landmark) else { return nil }
        let v = landmark.vertices, w = landmark.weights
        let a = position(Int(v.x)) * w.x, b = position(Int(v.y)) * w.y, c = position(Int(v.z)) * w.z
        return a + b + c
    }

    /// The smooth unit normal at a landmark.
    public func normal(of landmark: SculptLandmark) -> V3? {
        guard holds(landmark) else { return nil }
        let v = landmark.vertices, w = landmark.weights
        let a = normal(Int(v.x)) * w.x, b = normal(Int(v.y)) * w.y, c = normal(Int(v.z)) * w.z
        return normalized(a + b + c)
    }
}

extension Game {
    /// The landmarks and stroke count kept beside a sculpt.
    public func sculptNotes(_ name: String) -> SculptNotes { assets.sculptNotes[name] ?? SculptNotes() }

    /// Replace a sculpt's notes. Nothing changes on failure.
    public func setSculptNotes(_ notes: SculptNotes, for name: String) throws {
        guard let sculpt = assets.sculpts[name] else { throw ModelingError("No sculpt named \(name)") }
        try notes.validate(on: sculpt)
        assets.sculptNotes[name] = notes.isEmpty ? nil : notes
    }

    /// Put a landmark at the point of a sculpt nearest to `point`, replacing
    /// one of the same name, or with nil take it away. Returns where it lies.
    @discardableResult
    public func setSculptLandmark(_ landmark: String, on name: String, at point: V3?) throws -> V3? {
        guard let sculpt = assets.sculpts[name] else { throw ModelingError("No sculpt named \(name)") }
        var notes = sculptNotes(name)
        guard let point else {
            guard notes.landmarks.removeValue(forKey: landmark) != nil else {
                throw ModelingError("Sculpt \(name) has no landmark named \(landmark)")
            }
            try setSculptNotes(notes, for: name)
            return nil
        }
        guard PolyBuilder.valid(point), let placed = sculpt.landmark(at: point) else {
            throw ModelingError("A landmark needs a finite point within ±1000000 meters")
        }
        notes.landmarks[landmark] = placed
        try setSculptNotes(notes, for: name)
        return sculpt.position(of: placed)
    }

    /// Count strokes laid on a sculpt, as `sculptNotes` reports them. An
    /// editor calls this when a stroke ends; undoing one passes a negative count.
    public func countSculptStrokes(_ count: Int, on name: String) throws {
        var notes = sculptNotes(name)
        notes.strokes = max(0, notes.strokes + count)
        try setSculptNotes(notes, for: name)
    }
}
