import Foundation

/// A camera move baked into ordinary property-track keys on a sequence: the
/// result plays, retimes and edits like any hand-keyed animation.
public struct CameraMove: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case dolly, crane, rail, orbit, lookAt, follow, shake, focusPull, bank }
    public enum Easing: String, Codable, Sendable { case linear, smooth }

    public var kind: Kind
    /// First and last keyed tick, inside the sequence.
    public var from, to: Int
    /// A camera entity, keyed in its parent's frame. Omitted: the camera of the shot at `from`, else the sequence camera.
    public var camera: String?
    /// Entity to orbit, aim at, follow or hold in focus.
    public var target: String?
    /// Meters added to the target's position; for follow, the camera's offset from it.
    public var offset: D3?
    /// Dolly meters along the view (negative pulls back); crane meters up.
    public var distance, height: Double?
    /// Two world-space handles and the end of a cubic rail starting at the current eye.
    public var rail: [D3]?
    /// Orbit angle about the target, counter-clockwise seen from above.
    public var degrees: Double?
    /// Seconds for a follow or aim to close 63% of the gap; 0 is rigid.
    public var damping: Double?
    /// Shake: peak rotation in degrees and roughness in hertz, from a seed.
    public var amplitude, frequency: Double?
    /// Optional peak bank in degrees, independent of yaw and pitch shake.
    public var rollAmplitude: Double?
    public var seed: UInt64?
    /// Ticks between keys. Default 4, shake keys every 1–2 ticks.
    public var step: Int?
    public var easing: Easing?

    public init(kind: Kind, from: Int, to: Int) {
        self.kind = kind
        self.from = from
        self.to = to
    }

    public var problem: String? {
        func finite(_ v: Double?, _ range: ClosedRange<Double>) -> Bool { v.map { $0.isFinite && range.contains($0) } ?? true }
        if from < 0 || to <= from || to > 216_000 { return "from and to must satisfy 0 <= from < to <= 216000" }
        if let offset, ![offset.x, offset.y, offset.z].allSatisfy({ $0.isFinite && abs($0) <= 1e6 }) { return "offset must be finite meters" }
        if !finite(distance, -1e5...1e5) || !finite(height, -1e5...1e5) { return "distance and height must be within 100 km" }
        if !finite(degrees, -3600...3600) { return "degrees must be -3600...3600" }
        if !finite(damping, 0...10) { return "damping must be 0...10 seconds" }
        if !finite(amplitude, 0...45) || amplitude == 0 { return "amplitude must be positive and at most 45 degrees" }
        if !finite(frequency, 0.05...30) { return "frequency must be 0.05...30 Hz" }
        if !finite(rollAmplitude, 0...45) { return "rollAmplitude must be 0...45 degrees" }
        if let step, !(1...60).contains(step) { return "step must be 1...60 ticks" }
        if kind == .shake, Double(step ?? 1) * (frequency ?? 2) > 30 {
            return "Use a smaller step to sample this shake frequency at least twice per cycle"
        }
        switch kind {
        case .dolly where distance == nil: return "dolly needs distance"
        case .crane where height == nil: return "crane needs height"
        case .rail:
            guard let rail, rail.count == 3, rail.allSatisfy(\.inWorld) else {
                return "rail needs two control points and an end point in world metres"
            }
            return nil
        case .bank where degrees == nil: return "bank needs degrees"
        case .orbit where degrees == nil || target == nil: return "orbit needs target and degrees"
        case .lookAt where target == nil, .follow where target == nil, .focusPull where target == nil:
            return "\(kind.rawValue) needs target"
        case .shake where amplitude == nil: return "shake needs amplitude"
        default: return nil
        }
    }

    func ease(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        return easing == .linear ? t : t * t * (3 - 2 * t)
    }

    /// Smooth seeded noise in -1...1: cosine-blended random knots, two octaves.
    static func noise(_ seed: UInt64, axis: UInt64, at x: Double) -> Double {
        func knot(_ i: Int64, _ octave: UInt64) -> Double {
            var z = seed &+ axis &* 0x9E3779B97F4A7C15 &+ octave &* 0xD1B54A32D192ED03 &+ UInt64(bitPattern: i) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            return Double(z >> 11) / Double(1 << 52) - 1
        }
        func octave(_ x: Double, _ n: UInt64) -> Double {
            let i = floor(x), t = x - i, w = (1 - cos(t * .pi)) / 2
            return knot(Int64(i), n) * (1 - w) + knot(Int64(i) + 1, n) * w
        }
        return (octave(x, 0) * 2 + octave(x * 2.03, 1)) / 3
    }
}

/// What a move wrote.
public struct CameraMoveResult: Codable, Sendable, Equatable {
    public let camera: String
    public let paths: [String]
    public let keys: Int
}

extension Game {
    /// Bake a move into the sequence's property tracks, replacing keys of the
    /// same paths between `from` and `to`. The base pose comes from playing a fork.
    @discardableResult
    public func applyCameraMove(_ move: CameraMove, in name: String) throws -> CameraMoveResult {
        guard let sequence = cutscenes[name] else { throw TrackError("No sequence named \(name)") }
        if let problem = move.problem { throw TrackError(problem) }
        guard move.to <= sequence.duration else { throw TrackError("to must be at most the sequence duration \(sequence.duration)") }
        let subject = move.camera ?? sequence.shotIndex(at: move.from).flatMap { sequence.shots?[$0].camera }
        let target: AnimationTarget = subject.map { .entity($0) } ?? .camera
        var focusPath = "lens.focusDistance"
        if let subject {
            guard let entity = entities[subject], let rig = entity.camera else { throw TrackError("\(subject) is not a camera entity") }
            if move.kind == .focusPull, let fixed = rig.focusTarget { throw TrackError("\(subject) already focuses on \(fixed)") }
            if move.kind == .focusPull && rig.fStop == nil {
                throw TrackError("Set an f-stop on \(subject) before pulling focus")
            }
            focusPath = "camera.focusDistance"
        }
        if let id = move.target, entities[id] == nil { throw TrackError("No entity named \(id)") }
        let shakeSpacing = (move.frequency ?? 2) > 7.5 ? 1 : 2
        let step = move.step ?? (move.kind == .shake ? shakeSpacing : 4)
        if let degrees = move.degrees, move.kind == .bank || move.kind == .orbit {
            let delta = abs(degrees) * Double(min(step, move.to - move.from)) / Double(move.to - move.from)
            guard delta * (move.easing == .linear ? 1 : 1.5) < 180 else {
                throw TrackError("Decrease step or extend the turn to keep the bank or orbit below 180 degrees per key")
            }
        }
        if move.kind == .focusPull {
            for shot in sequence.shots ?? [] where shot.camera == subject && shot.start <= move.to && shot.end > move.from {
                if shot.lens?.focusDistance != nil {
                    throw TrackError("Clear the fixed lens focus on shot \(shot.name) before pulling focus")
                }
            }
        }

        var ticks = Array(stride(from: 0, to: move.to - move.from, by: step))
        ticks.append(move.to - move.from)
        guard ticks.count <= Curve.maximumKeys else { throw TrackError("Increase step or shorten the move to fit \(Curve.maximumKeys) keys") }
        // Convert back to mount space before advancing the pose clock, including
        // the joint animation and constraints sampled by the presented view.
        let game = try fork()
        try game.playCutscene(name)
        game.step(ticks: move.from)
        let last = min(move.to, sequence.duration - 1)
        let span = Double(move.to - move.from), dt = 1.0 / 60
        let alpha = (move.damping ?? 0) > 0 ? 1 - exp(-dt / move.damping!) : 1
        let parent = subject.flatMap { entities[$0]?.parent }
        var initial: Camera?
        var centre = D3.zero, smoothed = D3.zero
        var position = [D3](), yaw = [Double](), pitch = [Double](), roll = [Double](), focus = [Double]()
        for tick in move.from...move.to {
            if tick > move.from && tick <= last { game.step(Input()) }
            guard let shot = game.cutscenes[name] else { throw TrackError("Sequence \(name) changed while sampling") }
            var eye: Camera
            if let subject {
                guard let view = game.cameraView(subject) else { throw TrackError("Cannot pose \(subject) at tick \(tick)") }
                eye = view
            } else {
                eye = game.keyedCamera(shot, at: min(tick, last))
                shot.tracks?.apply(to: &eye, at: Double(min(tick, last)))
            }
            var point = D3.zero
            if let id = move.target {
                guard let actor = game.presentedEntity(id) else { throw TrackError("Cannot pose \(id) at tick \(tick)") }
                point = actor.position + (move.kind == .follow ? .zero : move.offset ?? .zero)
            }
            let start = initial ?? eye, i = tick - move.from
            if i == 0 {
                initial = start
                centre = point
                smoothed = point
            }
            let t = move.ease(Double(i) / span)
            var p = eye.position, look: D3?
            switch move.kind {
            case .dolly: p = start.position + D3(start.forward) * (move.distance! * t)
            case .crane:
                p = start.position + D3(0, move.height! * t, 0)
                look = move.target == nil ? nil : point
            case .rail:
                let path = move.rail!, u = 1 - t
                let a = start.position * (u * u * u) + path[0] * (3 * u * u * t)
                let b = path[1] * (3 * u * t * t) + path[2] * (t * t * t)
                p = a + b
                look = move.target == nil ? nil : point
            case .orbit:
                let angle = move.degrees! * .pi / 180 * t
                let r = start.position - centre, c = cos(angle), s = sin(angle)
                p = centre + D3(r.x * c + r.z * s, r.y, -r.x * s + r.z * c)
                look = point
            case .follow:
                let goal = point + (move.offset ?? (start.position - centre))
                smoothed = i == 0 ? goal : smoothed + (goal - smoothed) * alpha
                p = smoothed
                look = point
            case .lookAt:
                smoothed += (point - smoothed) * alpha
                look = smoothed
            case .bank, .shake, .focusPull: break
            }
            var pose = eye
            pose.position = p
            if move.kind == .dolly || move.kind == .crane && look == nil { pose.yaw = start.yaw; pose.pitch = start.pitch }
            if let look { pose.aim(at: look) }
            if move.kind == .bank { pose.roll = (eye.roll ?? 0) + Float(move.degrees! * .pi / 180 * t) }
            if move.kind == .shake {
                let x = Double(move.from + i) / 60 * (move.frequency ?? 2), seed = move.seed ?? 1
                let peak = Float(move.amplitude! * .pi / 180)
                pose.yaw += peak * Float(CameraMove.noise(seed, axis: 0, at: x))
                pose.pitch = min(.pi / 2, max(-.pi / 2, pose.pitch + peak * 0.7 * Float(CameraMove.noise(seed, axis: 1, at: x))))
                if let bank = move.rollAmplitude, bank > 0 {
                    pose.roll = (eye.roll ?? 0) + Float(bank * .pi / 180 * CameraMove.noise(seed, axis: 2, at: x))
                }
            }
            if let subject, parent != nil, move.kind != .focusPull {
                // A parented camera keys its local transform under the rig as posed at that tick.
                let local = try game.placingCamera(subject, at: pose)
                position.append(local.position)
                yaw.append(Double(local.yaw))
                pitch.append(Double(local.pitch ?? 0))
                roll.append(Double(local.roll ?? 0))
            } else {
                position.append(p)
                yaw.append(Double(pose.yaw))
                pitch.append(Double(pose.pitch))
                roll.append(Double(pose.roll ?? 0))
            }
            guard move.kind == .focusPull else { continue }
            guard !eye.isOrthographic else { throw TrackError("A focus pull needs a perspective camera") }
            let ramp = move.ease(min(1, Double(i) / max(1, min(span, 12))))
            let current = Double(eye.lens?.focusDistance ?? 5), tracked = Double(Self.focusDistance(from: eye, to: point))
            // Rack in diopters, as camera keys do, then hold the subject.
            focus.append(min(1e9, 1 / (1 / current * (1 - ramp) + 1 / tracked * ramp)))
        }
        yaw = unwrappedAngles(yaw)
        roll = unwrappedAngles(roll)

        var values = [String: [[Double]]]()
        switch move.kind {
        case .dolly, .crane, .rail, .orbit, .follow:
            values["position"] = ticks.map { position[$0].channels }
            if move.kind != .dolly { values["yaw"] = ticks.map { [yaw[$0]] }; values["pitch"] = ticks.map { [pitch[$0]] } }
        case .lookAt, .shake:
            values["yaw"] = ticks.map { [yaw[$0]] }
            values["pitch"] = ticks.map { [pitch[$0]] }
        case .bank: values["roll"] = ticks.map { [roll[$0]] }
        case .focusPull: values[focusPath] = ticks.map { [focus[$0]] }
        }
        if (move.kind == .crane || move.kind == .rail) && move.target == nil { values["yaw"] = nil; values["pitch"] = nil }
        let rest = subject.flatMap { entities[$0]?.roll } ?? 0
        let shakeBank = move.kind == .shake && (move.rollAmplitude ?? 0) > 0
        if values["yaw"] != nil, shakeBank || parent != nil && roll.contains(where: { abs($0 - Double(rest)) > 1e-6 }) {
            values["roll"] = ticks.map { [roll[$0]] }
        }
        var updated = sequence, tracks = sequence.tracks ?? []
        if values["yaw"] != nil || values["roll"] != nil,
           tracks.contains(where: { $0.target == target && $0.path == "rotation" }) {
            // Keep an existing quaternion track as one editable orientation.
            values["rotation"] = ticks.map { [yaw[$0], pitch[$0], roll[$0]] }
            values["yaw"] = nil
            values["pitch"] = nil
            values["roll"] = nil
        }
        let interpolation: CurveInterpolation = move.kind == .shake || move.easing == .linear ? .linear : .bezier
        for path in values.keys.sorted() {
            let keys = zip(ticks, values[path]!).map { (tick: Double(move.from + $0), value: $1) }
            let fresh = PropertyTrack(target: target, path: path, keys: keys, interpolation: interpolation)
            if let index = tracks.firstIndex(where: { $0.target == target && $0.path == path }) {
                for c in tracks[index].channels.indices {
                    var kept = tracks[index].channels[c].keys.filter { $0.tick < Double(move.from) || $0.tick > Double(move.to) }
                    kept += fresh.channels[c].keys
                    tracks[index].channels[c].keys = kept.sorted { $0.tick < $1.tick }
                }
            } else { tracks.append(fresh) }
        }
        updated.tracks = tracks
        try setCutscene(updated, named: name)
        return CameraMoveResult(camera: subject ?? "camera", paths: values.keys.sorted(), keys: ticks.count * values.count)
    }
}
