import Foundation

/// One event of an edit: a shot or tick range of a sequence, trimmed, with
/// an optional transition in and fades. Times are 60 Hz ticks.
public struct EditClip: Codable, Equatable, Sendable {
    public var name: String?
    public var sequence: String
    /// A shot of the sequence. Its camera and look hold through trims and transitions.
    public var shot: String?
    /// Source range in sequence ticks when there is no shot, default the whole sequence.
    public var start, end: Int?
    /// Ticks removed from the head and tail of the shot or range.
    public var trimStart, trimEnd: Int?
    /// Cross-dissolve from the previous clip, which plays on past its out point.
    public var dissolve: Int?
    /// Fade from black at the head and to black at the tail.
    public var fadeIn, fadeOut: Int?

    public init(sequence: String, shot: String? = nil, start: Int? = nil, end: Int? = nil) {
        self.sequence = sequence
        self.shot = shot
        self.start = start
        self.end = end
    }

    public var label: String { name ?? shot ?? sequence }
}

/// A named cut of sequences and shots stored with the scene.
public struct Edit: Codable, Equatable, Sendable {
    public static let maximumClips = 1024
    public var clips: [EditClip]
    /// Conform frame rate for EDL and OpenTimelineIO, default 24.
    public var fps: Int?
    /// Extra source ticks rendered around every shot for conforming, default 0.
    public var handles: Int?

    public init(clips: [EditClip], fps: Int? = nil, handles: Int? = nil) {
        self.clips = clips
        self.fps = fps
        self.handles = handles
    }

    /// Every shot of a sequence in order, or the whole sequence when it has none.
    public static func shots(of sequence: String, in timeline: Cutscene) -> Edit {
        guard let shots = timeline.shots, !shots.isEmpty else { return Edit(clips: [EditClip(sequence: sequence)]) }
        return Edit(clips: shots.map { EditClip(sequence: sequence, shot: $0.name) })
    }

    public func timeline(_ sequences: [String: Cutscene]) throws -> EditTimeline {
        try EditTimeline(self, sequences: sequences)
    }

    func validate(name: String, sequences: [String: Cutscene]) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 160 else {
            throw TrackError("An edit needs a nonblank name of up to 160 characters")
        }
        do { _ = try timeline(sequences) } catch let error as TrackError { throw TrackError("Edit \(name): \(error.message)") }
    }
}

/// An edit resolved against its sequences: where each clip sits on the record
/// timeline and which source ticks it plays.
public struct EditTimeline: Sendable {
    public struct Span: Sendable, Equatable {
        public let index: Int
        public let clip: EditClip
        /// Sequence ticks shown, and the edit ticks they occupy.
        public let source, record: Range<Int>
        /// The shot's full range, or the clip's untrimmed range.
        public let available: Range<Int>
        public let sequenceDuration: Int
        public var length: Int { record.count }
    }

    /// One source visible at an edit tick. Weights already include fades.
    public struct Layer: Sendable, Equatable {
        public let clip: Int
        public let tick: Int
        public let weight: Double
    }

    public let spans: [Span]
    public let duration: Int

    init(_ edit: Edit, sequences: [String: Cutscene]) throws {
        guard (1...Edit.maximumClips).contains(edit.clips.count) else { throw TrackError("An edit needs 1...\(Edit.maximumClips) clips") }
        guard [24, 25, 30, 60].contains(edit.fps ?? 24) else { throw TrackError("fps must be 24, 25, 30 or 60") }
        guard (0...216_000).contains(edit.handles ?? 0) else { throw TrackError("handles must be 0...216000 ticks") }
        var spans = [Span](), record = 0
        for (i, clip) in edit.clips.enumerated() {
            func fail(_ message: String) -> TrackError { TrackError("clip \(i + 1) (\(clip.label)): \(message)") }
            guard let sequence = sequences[clip.sequence] else { throw fail("no sequence named \(clip.sequence)") }
            guard clip.name.map({ !$0.isEmpty && $0.count <= 160 }) != false else { throw fail("names are 1...160 characters") }
            let available: Range<Int>
            if let name = clip.shot {
                guard let shot = sequence.shot(named: name) else { throw fail("\(clip.sequence) has no shot \(name)") }
                guard clip.start == nil && clip.end == nil else { throw fail("give a shot or a start and end, not both") }
                available = shot.range
            } else {
                let start = clip.start ?? 0, end = clip.end ?? sequence.duration
                guard 0 <= start, start < end, end <= sequence.duration else {
                    throw fail("needs 0 ≤ start < end ≤ \(sequence.duration)")
                }
                available = start..<end
            }
            let head = clip.trimStart ?? 0, tail = clip.trimEnd ?? 0
            guard head >= 0, tail >= 0, head + tail < available.count else { throw fail("trims must leave at least one tick") }
            let source = (available.lowerBound + head)..<(available.upperBound - tail)
            let dissolve = clip.dissolve ?? 0, fadeIn = clip.fadeIn ?? 0, fadeOut = clip.fadeOut ?? 0
            guard dissolve >= 0, fadeIn >= 0, fadeOut >= 0, clip.dissolve != 0, clip.fadeIn != 0, clip.fadeOut != 0 else {
                throw fail("transition lengths must be positive")
            }
            guard dissolve + fadeOut <= source.count, fadeIn + fadeOut <= source.count else {
                throw fail("transitions and fades are longer than the clip's \(source.count) ticks")
            }
            if dissolve > 0 {
                guard let previous = spans.last else { throw fail("the first clip cannot dissolve; use fadeIn") }
                guard fadeIn == 0 else { throw fail("a clip cannot both dissolve and fade in") }
                guard previous.clip.fadeOut == nil else { throw fail("the previous clip fades out, so it cannot dissolve into this one") }
                guard previous.source.upperBound + dissolve <= previous.sequenceDuration else {
                    throw fail("the dissolve needs \(dissolve) ticks of \(previous.clip.label) after its out point; its sequence ends \(previous.sequenceDuration - previous.source.upperBound) ticks later")
                }
            }
            spans.append(Span(index: i, clip: clip, source: source, record: record..<(record + source.count),
                              available: available, sequenceDuration: sequence.duration))
            record += source.count
        }
        guard record <= 5_184_000 else { throw TrackError("An edit can run at most 5184000 ticks") }
        self.spans = spans
        duration = record
    }

    /// Dissolves that play a shot past its end, with the handle ticks a render
    /// of that shot alone needs to hold them, as conform exports require.
    public var dissolveHandles: [(from: Span, to: Span, ticks: Int)] {
        zip(spans, spans.dropFirst()).compactMap { a, b in
            guard let dissolve = b.clip.dissolve, a.clip.shot != nil else { return nil }
            let ticks = a.source.upperBound + dissolve - a.available.upperBound
            return ticks > 0 ? (a, b, ticks) : nil
        }
    }

    /// Warnings for an edit whose dissolves need more handles than it has.
    public func handleWarnings(_ handles: Int) -> [String] {
        dissolveHandles.filter { $0.ticks > handles }.map {
            "\($0.to.clip.label) dissolves over \($0.ticks) ticks of \($0.from.clip.label) after its shot ends: renders play them, "
                + "but exportEdit and shot renders need handles of at least \($0.ticks)"
        }
    }

    public func span(at tick: Int) -> Span? {
        guard (0..<duration).contains(tick) else { return nil }
        var lo = 0, hi = spans.count
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if spans[mid].record.lowerBound <= tick { lo = mid } else { hi = mid }
        }
        return spans[lo]
    }

    /// Picture sources at an edit tick, mixed in scene-linear light. Weights
    /// sum to one except inside a fade, where the remainder is black.
    public func layers(at tick: Int) -> [Layer] {
        guard let span = span(at: tick) else { return [] }
        let local = tick - span.record.lowerBound
        var weight = fade(span, at: Double(local) + 0.5)
        var layers = [Layer]()
        if let dissolve = span.clip.dissolve, local < dissolve {
            let mix = (Double(local) + 0.5) / Double(dissolve)
            let previous = spans[span.index - 1]
            layers.append(Layer(clip: previous.index, tick: previous.source.upperBound + local, weight: 1 - mix))
            weight *= mix
        }
        layers.append(Layer(clip: span.index, tick: span.source.lowerBound + local, weight: weight))
        return layers
    }

    /// Sound sources at an edit tick with linear gains at the tick's start and
    /// end. Dissolves cross-fade at equal power. A hard cut overlaps the
    /// outgoing clip for one tick so the join never clicks.
    public func audio(at tick: Int) -> [(clip: Int, tick: Int, gain: (Double, Double))] {
        guard let span = span(at: tick) else { return [] }
        let local = tick - span.record.lowerBound
        let a = Double(local), b = a + 1
        var result = [(clip: Int, tick: Int, gain: (Double, Double))]()
        var head = (0.0, 1.0)
        if span.index > 0 {
            let previous = spans[span.index - 1]
            let overlap = span.clip.dissolve ?? (previous.clip.fadeOut == nil && span.clip.fadeIn == nil ? 1 : 0)
            if local < overlap {
                let d = Double(overlap)
                head = (min(1, a / d), min(1, b / d))
                result.append((previous.index, previous.source.upperBound + local,
                               (cos(head.0 * .pi / 2), cos(head.1 * .pi / 2))))
                head = (sin(head.0 * .pi / 2), sin(head.1 * .pi / 2))
            } else { head = (1, 1) }
        } else { head = (1, 1) }
        result.append((span.index, span.source.lowerBound + local, (head.0 * fade(span, at: a), head.1 * fade(span, at: b))))
        return result
    }

    /// Fade gain at a clip-local time.
    func fade(_ span: Span, at local: Double) -> Double {
        var gain = 1.0
        if let ticks = span.clip.fadeIn { gain *= min(1, max(0, local / Double(ticks))) }
        if let ticks = span.clip.fadeOut { gain *= min(1, max(0, (Double(span.length) - local) / Double(ticks))) }
        return gain
    }
}

extension Game {
    /// Set a named edit, or remove it with nil.
    public func setEdit(_ edit: Edit?, named name: String) throws {
        if let edit {
            guard edits.count < 256 || edits[name] != nil else { throw TrackError("At most 256 edits") }
            try edit.validate(name: name, sequences: cutscenes)
        }
        edits[name] = edit
    }

    /// Edits must still resolve after a sequence changes.
    func validateEdits(replacing name: String, with sequence: Cutscene) throws {
        guard edits.values.contains(where: { $0.clips.contains { $0.sequence == name } }) else { return }
        var sequences = cutscenes
        sequences[name] = sequence
        for (key, edit) in edits.sorted(by: { $0.key < $1.key }) where edit.clips.contains(where: { $0.sequence == name }) {
            try edit.validate(name: key, sequences: sequences)
        }
    }

    public func editTimeline(_ name: String) throws -> EditTimeline {
        guard let edit = edits[name] else { throw SceneError.missingAsset(name) }
        return try edit.timeline(cutscenes)
    }
}
