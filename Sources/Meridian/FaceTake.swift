import Foundation

/// An authored phoneme or viseme interval in source seconds. "sil" is neutral.
public struct FaceCue: Codable, Equatable, Sendable {
    public var start, end: Double
    public var control: String
    public var strength: Double?

    public init(start: Double, end: Double, control: String, strength: Double? = nil) {
        self.start = start
        self.end = end
        self.control = control
        self.strength = strength
    }
}

/// Capture time is in seconds. A sparse frame only keys the controls it carries.
public struct FaceSample: Codable, Equatable, Sendable {
    public var time: Double
    public var weights: [String: Double]

    public init(time: Double, weights: [String: Double]) {
        self.time = time
        self.weights = weights
    }
}

/// Interchange document for a face pass. Positive offsets delay the performance.
/// The source stays independent of any particular character's rig.
public struct FaceTake: Codable, Equatable, Sendable {
    public var cues: [FaceCue]?
    public var samples: [FaceSample]?
    public var offset, blend, smoothing: Int?
    public var strength: Double?

    public init(cues: [FaceCue]? = nil, samples: [FaceSample]? = nil, offset: Int? = nil, blend: Int? = nil,
                smoothing: Int? = nil, strength: Double? = nil) {
        self.cues = cues
        self.samples = samples
        self.offset = offset
        self.blend = blend
        self.smoothing = smoothing
        self.strength = strength
    }

    /// RMS energy only. A rough jaw preview for a dialogue stem without cues.
    public static func jawEnvelope(_ clip: AudioClip, control: String = "jawOpen") -> FaceTake {
        let count = (clip.frames.count * 60 + clip.sampleRate - 1) / clip.sampleRate
        var samples = [FaceSample]()
        for tick in 0..<count {
            let first = tick * clip.sampleRate / 60
            let end = min(clip.frames.count, (tick + 1) * clip.sampleRate / 60)
            var sum = 0.0
            for i in first..<end {
                let f = clip.frames[i]
                sum += Double(f.x * f.x + f.y * f.y)
            }
            let rms = (sum / Double(2 * (end - first))).squareRoot()
            let weight = min(1, max(0, (rms - 0.01) * 5))
            samples.append(FaceSample(time: Double(tick) / 60, weights: [control: weight]))
        }
        samples.append(FaceSample(time: Double(count) / 60, weights: [control: 0]))
        return FaceTake(samples: samples, smoothing: 2)
    }

    static func validControl(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 128 && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Control curves on the source clock. Speech and capture are separate
    /// streams so one line's silence never suppresses blinks or eye movement.
    func signals(mapped: Set<String>) throws -> (channels: [String: Curve], missing: [String]) {
        let offset = offset ?? 0, blend = blend ?? 2, smoothing = smoothing ?? 0
        let cues = cues ?? [], frames = samples ?? []
        guard (-216_000...216_000).contains(offset), (0...30).contains(blend), (0...12).contains(smoothing),
              (0...2).contains(strength ?? 1) else {
            throw TrackError("Face offset must be within ±216000 ticks, blend 0...30, smoothing 0...12 and strength 0...2")
        }
        guard !cues.isEmpty || !frames.isEmpty, cues.count <= 36_000, frames.count <= 216_001 else {
            throw TrackError("A face take needs cues or samples, up to 36000 cues and 216001 samples")
        }
        let time = 0...(PoseClip.maximumTicks / 60)
        var previous = 0.0, missing = Set<String>()
        var speech = Set<String>()
        for (i, cue) in cues.enumerated() {
            guard Self.validControl(cue.control), time.contains(cue.start), time.contains(cue.end),
                  cue.start >= previous, cue.end > cue.start, (0...1).contains(cue.strength ?? 1) else {
                throw TrackError("Cue \(i) needs a control, ordered nonoverlapping start/end seconds and strength 0...1")
            }
            previous = cue.end
            if cue.control == "sil" { continue }
            if mapped.contains(cue.control) { speech.insert(cue.control) }
            else { missing.insert(cue.control) }
        }

        // Adjacent phones share one crossfade, limited by the shorter phone.
        // A gap, silence or unmapped sound releases to rest at the boundary.
        func sourceTick(_ seconds: Double) -> Double {
            let tick = seconds * 60
            // Decimal seconds converted from an integer tick can differ by
            // a few ulps. Don't trim or append a frame at that boundary.
            return abs(tick.rounded() - tick) < 1e-8 ? tick.rounded() : tick
        }
        var channels = [String: Curve]()
        for control in speech.sorted() {
            var keys = [CurveKey]()
            func key(_ t: Double, _ value: Double) {
                if let last = keys.last, abs(last.tick - t) < 1e-8 { keys.removeLast() }
                keys.append(CurveKey(tick: t, value: value, interpolation: blend == 0 ? .constant : .linear))
            }
            func width(_ cue: FaceCue) -> Double { min(Double(blend), (cue.end - cue.start) * 30) }
            key(sourceTick(cues[0].start), 0)
            for i in cues.indices where cues[i].control == control {
                let cue = cues[i], a = sourceTick(cue.start), b = sourceTick(cue.end), v = cue.strength ?? 1
                let left = i > 0 && cues[i - 1].end == cue.start && speech.contains(cues[i - 1].control)
                let right = i + 1 < cues.count && cues[i + 1].start == cue.end && speech.contains(cues[i + 1].control)
                let attack = left ? min(width(cue), width(cues[i - 1])) : width(cue)
                let release = right ? min(width(cue), width(cues[i + 1])) : width(cue)
                if blend == 0 { key(a, v); key(b, 0); continue }
                if !left || cues[i - 1].control != control { key(a - (left ? attack : 0), 0) }
                key(a + attack, v)
                key(b - release, v)
                if !right || cues[i + 1].control != control { key(b + (right ? release : 0), 0) }
            }
            key(sourceTick(cues[cues.count - 1].end), 0)
            channels[control] = Curve(keys: keys)
        }

        var captured = [String: [CurveKey]]()
        previous = -1
        for (i, frame) in frames.enumerated() {
            guard time.contains(frame.time), frame.time > previous, (1...256).contains(frame.weights.count) else {
                throw TrackError("Face sample \(i) needs strictly increasing seconds and 1...256 channels")
            }
            previous = frame.time
            for name in frame.weights.keys.sorted() {
                let value = frame.weights[name]!
                guard Self.validControl(name), name != "sil", (-1...1).contains(value) else {
                    throw TrackError("Face sample \(i) needs named weights in -1...1")
                }
                guard mapped.contains(name) else { missing.insert(name); continue }
                guard !speech.contains(name) else { throw TrackError("Use either cues or samples for '\(name)' in one take") }
                let tick = sourceTick(frame.time)
                if let last = captured[name]?.last, last.tick >= tick {
                    throw TrackError("Face sample \(i) duplicates the previous time for '\(name)'")
                }
                captured[name, default: []].append(CurveKey(tick: tick, value: value, interpolation: .linear))
            }
        }
        for (name, var keys) in captured {
            // An isolated capture point (or a manual expression key) has no
            // interval to interpolate. Put it on the nearest simulation tick.
            if keys.count == 1 { keys[0].tick.round() }
            channels[name] = Curve(keys: keys)
        }
        guard !channels.isEmpty else {
            throw TrackError("No mapped control in the take. Unmapped: \(missing.sorted().joined(separator: ", "))")
        }
        return (channels, missing.sorted())
    }
}
