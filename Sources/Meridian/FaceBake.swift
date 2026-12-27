import Foundation

/// The editable result and a receipt for inputs which could not drive this actor.
public struct FaceBake: Sendable {
    public let clip: PoseClip
    public let controls, unmapped: [String]
    public let from, through: Int
    public let outputs: Int
}

extension Game {
    /// Resolve and bake against a copy. No authored state changes on a bad take.
    public func faceBake(_ take: FaceTake, for id: String, clip name: String) throws -> FaceBake {
        guard let actor = entities[id], let map = actor.faceMap else { throw TrackError("Set a face map on '\(id)' first") }
        guard var clip = poseClips[name], clip.model == actor.mesh else {
            throw TrackError("Choose an authored clip of \(actor.mesh) for \(id)")
        }
        let outputs = try assets.resolveFace(map, on: actor)
        let (channels, missing) = try take.signals(mapped: Set(map.map(\.control)))
        let offset = take.offset ?? 0, radius = take.smoothing ?? 0, end = Int(clip.duration)
        var first = end, last = 0, count = 0, used = Set<String>()
        var turns = [String: [Int: Curve]]()
        var morphs = clip.morphs ?? []
        for output in outputs {
            let inputs = output.inputs.compactMap { input -> (Curve, Double)? in
                guard let signal = channels[input.control] else { return nil }
                return (signal, input.gain)
            }
            guard !inputs.isEmpty else { continue }
            let a = max(0, Int(inputs.map { $0.0.keys[0].tick }.min()!.rounded(.down)) + offset)
            let b = min(end, Int(inputs.map { $0.0.keys.last!.tick }.max()!.rounded(.up)) + offset)
            guard a <= b else { continue }
            first = min(first, a)
            last = max(last, b)
            count += 1
            for input in output.inputs where channels[input.control] != nil { used.insert(input.control) }
            let performance = try output.motion(inputs, ticks: a...b, offset: offset, smoothing: radius, strength: take.strength ?? 1)
            switch output.channel {
            case .morph(let node, let target):
                if let shape = output.shape, actor.shapeKeys?[shape] != nil {
                    throw TrackError("\(id) overrides '\(shape)' after clip playback. Reset its shape key override before baking.")
                }
                let i = morphs.firstIndex { $0.node == node && $0.target == target }
                let previous = i.map { morphs[$0].curve }
                let curve = try performance.punch(into: previous, rest: output.rest, end: clip.duration)
                if let i { morphs[i].curve = curve }
                else { morphs.append(MorphCurve(node: node, target: target, curve: curve)) }
            case .rotation(let joint, let axis):
                turns[joint, default: [:]][axis.index] = performance
            }
        }
        guard count > 0 else { throw TrackError("The face take lies outside clip '\(name)' after applying the offset") }
        if !morphs.isEmpty { clip.morphs = morphs }
        for name in turns.keys.sorted() {
            let i = clip.joints.firstIndex { $0.joint == name }
            var joint = i.map { clip.joints[$0] } ?? JointCurves(joint: name)
            joint.rotation = try Self.faceRotation(turns[name]!, over: joint.rotation, end: clip.duration)
            if let i { clip.joints[i] = joint } else { clip.joints.append(joint) }
        }
        try clip.validate(name: name, model: model(clip.model))
        return FaceBake(clip: clip, controls: used.sorted(), unmapped: missing, from: first, through: last, outputs: count)
    }

    /// Commit the complete take through the regular library, including validation
    /// of playback users, cache invalidation and animated-model export.
    @discardableResult public func applyFaceTake(_ take: FaceTake, to name: String, for id: String) throws -> FaceBake {
        let bake = try faceBake(take, for: id, clip: name)
        try setPoseClip(bake.clip, named: name)
        return bake
    }
}

private extension FaceOutput {
    /// Evaluate and smooth on the simulation clock, including samples just outside
    /// the clip when a negative offset trims the beginning of a take.
    func motion(_ inputs: [(Curve, Double)], ticks: ClosedRange<Int>, offset: Int, smoothing r: Int, strength: Double) throws -> Curve {
        func delta(_ source: Int) -> Double {
            let t = Double(source)
            var sum = 0.0
            for (signal, gain) in inputs where t >= signal.keys[0].tick && t <= signal.keys.last!.tick {
                sum += gain * signal.value(at: t)
            }
            return sum
        }
        let start = ticks.lowerBound - offset
        let raw = (start - r...ticks.upperBound - offset + r).map(delta)
        var keys = [CurveKey]()
        let width = r * 2 + 1
        var sum = raw.prefix(width).reduce(0, +)
        for (i, tick) in ticks.enumerated() {
            if i > 0 { sum += raw[i + width - 1] - raw[i - 1] }
            let value = max(range.lowerBound, min(range.upperBound, rest + strength * sum / Double(width)))
            // Remove redundant samples along a straight line. Preserve every
            // corner, including the last neutral frame before the next attack.
            if keys.count > 1 {
                let a = keys[keys.count - 2], b = keys[keys.count - 1]
                let line = a.value + (value - a.value) * (b.tick - a.tick) / (Double(tick) - a.tick)
                if abs(line - b.value) < 1e-9 { keys.removeLast() }
            }
            keys.append(CurveKey(tick: Double(tick), value: value, interpolation: .linear))
            guard keys.count <= Curve.maximumKeys else {
                throw TrackError("More than \(Curve.maximumKeys) face keys on one channel; split or shorten the take")
            }
        }
        return Curve(keys: keys)
    }
}

private extension Curve {
    /// Replace this take's interval only. Guard keys one tick to either side
    /// stop held values reaching into the previous or next line of dialogue.
    func punch(into previous: Curve?, rest: Double, end: Double) throws -> Curve {
        let start = keys[0].tick, stop = keys.last!.tick
        var curve = previous ?? Curve(constant: rest)
        if start == stop {
            curve.setKey(keys[0])
            return curve
        }
        if start > 0 {
            let i = curve.insertKey(at: max(0, start - 1))
            curve.keys[i].interpolation = .linear
            curve.keys[i].easing = nil
        }
        if stop < end { curve.insertKey(at: min(end, stop + 1)) }
        curve.keys = curve.keys.filter { $0.tick < start } + keys + curve.keys.filter { $0.tick > stop }
        if let problem = curve.problem { throw TrackError("Face curve \(problem); split or shorten the take") }
        return curve
    }
}

private extension Game {
    /// Rotations share ticks and interpolate as orientations. Resample untouched
    /// axes from the original spline, keeping every body joint and all other
    /// channel families intact.
    static func faceRotation(_ driven: [Int: Curve], over previous: [Curve]?, end: Double) throws -> [Curve] {
        let turns = try (0..<3).map { axis -> Curve in
            guard let signal = driven[axis] else { return previous?[axis] ?? Curve(constant: 0) }
            return try signal.punch(into: previous?[axis], rest: 0, end: end)
        }
        let spline = previous.map(RotationSpline.init)
        let ticks = Set(turns.flatMap { $0.keys.map(\.tick) } + (previous?.first?.keys.map(\.tick) ?? [])).sorted()
        guard ticks.count <= Curve.maximumKeys else { throw TrackError("Too many face rotation keys; shorten the take") }
        var channels = Array(repeating: [CurveKey](), count: 3)
        var old = [Double: Int]()
        for (i, key) in (previous?.first?.keys ?? []).enumerated() { old[key.tick] = i }
        for tick in ticks {
            let punched = driven.values.contains { $0.keys[0].tick - 1 <= tick && tick <= $0.keys.last!.tick }
            if !punched, let previous, let i = old[tick] {
                for axis in 0..<3 { channels[axis].append(previous[axis].keys[i]) }
                continue
            }
            let base = spline?.value(at: tick).angles ?? [0, 0, 0]
            for axis in 0..<3 {
                let signal = driven[axis]
                let active = signal.map { $0.keys[0].tick <= tick && tick <= $0.keys.last!.tick } ?? false
                let value = active ? turns[axis].value(at: tick) : base[axis]
                channels[axis].append(CurveKey(tick: tick, value: value, interpolation: .linear))
            }
        }
        return (0..<3).map { i in Curve(keys: channels[i], before: previous?[i].before, after: previous?[i].after) }
    }
}
