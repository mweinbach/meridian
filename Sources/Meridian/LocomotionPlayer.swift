import Foundation

/// One 60 Hz observation. Supply realized velocity after collision and
/// subtract moving supports. Turn is signed heading change per second.
public struct LocomotionInput: Codable, Equatable, Sendable {
    public var forward, lateral, turn: Float
    public var grounded, swimming: Bool
    public var speed: Float { hypotf(forward, lateral) }

    public init(forward: Float, lateral: Float = 0, turn: Float = 0, grounded: Bool = true, swimming: Bool = false) {
        self.forward = forward
        self.lateral = lateral
        self.turn = turn
        self.grounded = grounded
        self.swimming = swimming
    }

    var valid: Bool { speed <= 200 && abs(turn) <= 200 && !(grounded && swimming) }
}

public struct LocomotionMatch: Codable, Equatable, Sendable {
    public let clip: String
    public let seconds, poseCost, trajectoryCost: Float
    public let evaluated: Int
}

public struct LocomotionReport: Codable, Equatable, Sendable {
    public struct Sample: Codable, Equatable, Sendable {
        public let clip: String
        public let seconds, weight: Float
    }
    public let state: String
    public let ticks: Int
    public let input: LocomotionInput
    /// The parameters at the decision, even after the player has braked.
    public let trigger: LocomotionInput?
    public let sourceTicks: Int?
    public let samples: [Sample]
    public let phase: Float
    public let fadingFrom: String?
    public let fadeWeight: Float
    public let rule: Int?
    public let conditions: [LocomotionGraph.Condition]
    public let match: LocomotionMatch?
    public let indexedSamples: Int
}

/// Only the cursor is saved. The immutable feature index is derived from the
/// same validated asset library on load, and shared by in-memory copies.
struct LocomotionCursor: Codable, Equatable, Sendable {
    struct Plant: Codable, Equatable, Sendable {
        let left: Bool
        var point: D3
    }
    var plant: Plant?
    struct Track: Codable, Equatable, Sendable {
        var state: String
        var ticks = 0
        var choice: Int?
        var offset: Float = 0
        var heldInput: LocomotionInput?
    }
    var active: Track
    var previous: Track?
    var phase: Float = 0
    var input = LocomotionInput(forward: 0)
    var rule: Int?
    var trigger: LocomotionInput?
    var sourceTicks: Int?
    var match: LocomotionMatch?
}

/// A value type, separate from avatar placement. A host can drive the same
/// graph from a preview, a route follower or recorded controller inputs.
public struct LocomotionPlayer: Sendable {
    typealias Track = LocomotionCursor.Track
    typealias Motion = LocomotionGraph.Motion
    let library: LocomotionLibrary
    var cursor: LocomotionCursor
    private var graph: LocomotionGraph { library.graph }

    public init(_ graph: LocomotionGraph, on model: Model, leftFoot: String? = nil, rightFoot: String? = nil) throws {
        library = try LocomotionLibrary(graph, on: model, left: leftFoot, right: rightFoot)
        cursor = LocomotionCursor(active: .init(state: graph.initial))
        enter(graph.initial, source: nil)
    }

    mutating func restore(_ saved: LocomotionCursor) throws {
        func valid(_ track: Track) -> Bool {
            guard let state = graph.states.first(where: { $0.name == track.state }),
                  (0...1_000_000_000).contains(track.ticks), track.heldInput?.valid != false else { return false }
            if state.mode == .match {
                guard let i = track.choice, state.motions.indices.contains(i),
                      let take = library.takes[state.motions[i].clip] else { return false }
                return (0...take.duration).contains(track.offset)
            }
            return track.choice == nil && track.offset == 0
        }
        guard valid(saved.active), saved.previous.map(valid) != false, (0..<1).contains(saved.phase),
              saved.input.valid, saved.plant?.point.inWorld != false, saved.active.heldInput == nil else {
            throw TrackError("Invalid locomotion clock, state, phase, plant or input")
        }
        if let i = saved.rule {
            guard graph.transitions.indices.contains(i), graph.transitions[i].to == saved.active.state,
                  saved.trigger?.valid == true, let age = saved.sourceTicks, (0...1_000_000_000).contains(age),
                  saved.previous == nil || (saved.previous?.state == graph.transitions[i].from
                                            && saved.active.ticks < graph.transitions[i].fadeTicks) else {
                throw TrackError("Invalid locomotion transition in snapshot")
            }
        } else if saved.previous != nil || saved.active.state != graph.initial || saved.trigger != nil || saved.sourceTicks != nil {
            throw TrackError("Locomotion cursor is missing its transition")
        }
        if let i = saved.active.choice {
            guard let match = saved.match, match.clip == state(saved.active).motions[i].clip, match.seconds == saved.active.offset,
                  match.poseCost.isFinite, match.trajectoryCost.isFinite, (1...4096).contains(match.evaluated) else {
                throw TrackError("Invalid locomotion match in snapshot")
            }
        } else if saved.match != nil { throw TrackError("A blend state cannot hold a motion match") }
        cursor = saved
    }

    public var report: LocomotionReport {
        let rule = cursor.rule.map { graph.transitions[$0] }
        let samples = layers.map { LocomotionReport.Sample(clip: $0.key.clip!, seconds: $0.key.time, weight: $0.weight) }
        return LocomotionReport(state: cursor.active.state, ticks: cursor.active.ticks, input: cursor.input,
                                trigger: cursor.trigger, sourceTicks: cursor.sourceTicks,
                                samples: samples, phase: cursor.phase, fadingFrom: cursor.previous?.state,
                                fadeWeight: fadeWeight, rule: cursor.rule, conditions: rule?.conditions ?? [],
                                match: cursor.match, indexedSamples: library.sampleCount)
    }

    @discardableResult public mutating func step(_ input: LocomotionInput) throws -> LocomotionReport {
        try play(input, ticks: 1)
        return report
    }

    public mutating func play(_ input: LocomotionInput, ticks: Int) throws {
        guard (1...3600).contains(ticks) else { throw TrackError("Use 1...3600 locomotion ticks") }
        guard input.valid else { throw TrackError("Locomotion needs finite speed and turn within ±200, and one support mode") }
        for _ in 0..<ticks { advance(input) }
    }

    mutating func advance(_ input: LocomotionInput) {
        if cursor.previous == nil {
            for (i, edge) in graph.transitions.enumerated() where edge.from == cursor.active.state {
                guard edge.conditions.allSatisfy({ passes($0, input) }) else { continue }
                var source = cursor.active
                source.heldInput = cursor.input
                let features = feature(of: source)
                cursor.previous = edge.fadeTicks > 0 ? source : nil
                cursor.trigger = input
                cursor.sourceTicks = source.ticks
                cursor.rule = i
                cursor.input = input
                enter(edge.to, source: features)
                break
            }
        }
        cursor.input = input
        cursor.active.ticks = min(cursor.active.ticks + 1, 1_000_000_000)
        if cursor.previous != nil {
            cursor.previous!.ticks = min(cursor.previous!.ticks + 1, 1_000_000_000)
            if fadeWeight >= 1 { cursor.previous = nil }
        }
        // One travelled phase drives every contributing gait, including
        // the outgoing layers of a fade. Freeze phase against a wall.
        if input.grounded, input.speed > 0, let meters = stride {
            let next = cursor.phase + input.speed / (60 * meters)
            cursor.phase = next - floorf(next)
        }
    }

    private func state(_ track: Track) -> LocomotionGraph.State {
        graph.states.first { $0.name == track.state }!
    }

    private func passes(_ condition: LocomotionGraph.Condition, _ input: LocomotionInput) -> Bool {
        let value: Float
        switch condition.parameter {
        case .speed: value = input.speed
        case .forward: value = input.forward
        case .lateral: value = input.lateral
        case .turn: value = input.turn
        case .turnMagnitude: value = abs(input.turn)
        case .grounded: value = input.grounded ? 1 : 0
        case .swimming: value = input.swimming ? 1 : 0
        case .ticks: value = Float(cursor.active.ticks)
        case .finished:
            value = weights(cursor.active).allSatisfy { motion, _ in
                let take = library.takes[motion.clip]!
                return !(motion.loop ?? take.loops) && cursor.active.offset + Float(cursor.active.ticks) / 60 >= take.duration
            } ? 1 : 0
        }
        return value >= (condition.minimum ?? -.infinity) && value <= (condition.maximum ?? .infinity)
    }

    private var fadeWeight: Float {
        guard cursor.previous != nil, let i = cursor.rule else { return 1 }
        let t = Float(cursor.active.ticks) / Float(graph.transitions[i].fadeTicks)
        return min(1, t * t * (3 - 2 * t))
    }

    private func velocityCost(_ motion: Motion, input: LocomotionInput) -> Float {
        let x = (motion.lateral ?? 0) - input.lateral
        let y = (motion.forward ?? 0) - input.forward
        let t = (motion.turn ?? 0) - input.turn
        return x * x + y * y + 0.16 * t * t
    }

    private func weights(_ track: Track) -> [(Motion, Float)] {
        let options = state(track).motions
        if let i = track.choice { return [(options[i], 1)] }
        if options.count == 1 { return [(options[0], 1)] }
        let input = track.heldInput ?? cursor.input
        // Keep the two closest motions in declaration order on ties.
        var first = (index: 0, cost: Float.infinity)
        var second = first
        for (index, motion) in options.enumerated() {
            let cost = velocityCost(motion, input: input)
            if cost < first.cost {
                second = first
                first = (index, cost)
            } else if cost < second.cost {
                second = (index, cost)
            }
        }
        if first.cost == 0 { return [(options[first.index], 1)] }
        let a = first.cost.squareRoot(), b = second.cost.squareRoot()
        let w = a / (a + b)
        return [(options[first.index], 1 - w), (options[second.index], w)]
    }

    private var contributions: [(Track, Motion, Float)] {
        var result: [(Track, Motion, Float)] = []
        let t = fadeWeight
        if let old = cursor.previous, t < 1 {
            for (motion, w) in weights(old) where w > 0 { result.append((old, motion, w * (1 - t))) }
        }
        for (motion, w) in weights(cursor.active) where w > 0 { result.append((cursor.active, motion, w * t)) }
        return result
    }

    var stride: Float? {
        var meters: Float = 0, total: Float = 0
        for (_, motion, weight) in contributions {
            if let stride = motion.stride { meters += stride * weight; total += weight }
        }
        return total > 0 ? meters / total : nil
    }

    private func phase(_ track: Track, _ motion: Motion) -> Float {
        if motion.stride != nil { return motion.sourcePhase(cursor.phase) }
        let age = track.offset + Float(track.ticks) / 60
        let take = library.takes[motion.clip]!, t = age / take.duration
        return (motion.loop ?? take.loops) ? t - floorf(t) : min(1, t)
    }

    private var layers: [LocomotionLayer] {
        contributions.map { track, motion, weight in
            let take = library.takes[motion.clip]!, t = phase(track, motion)
            let key = ClipSample(clip: motion.clip, time: t * take.duration, loop: false)
            let remove = graph.rootPolicy == .removeTravel ? take.start + take.travel * t : nil
            return LocomotionLayer(key: key, weight: weight, remove: remove)
        }
    }

    var sample: PoseSample {
        let layers = layers
        let dominant = layers.max { $0.weight < $1.weight }!
        return PoseSample(current: dominant.key, weight: dominant.weight,
                          locomotion: LocomotionMix(root: library.root, layers: layers))
    }

    private func feature(of track: Track) -> LocomotionLibrary.Feature {
        let blend = weights(track)
        func at(_ m: Motion) -> LocomotionLibrary.Feature { library.takes[m.clip]!.feature(at: phase(track, m)) }
        let a = at(blend[0].0)
        return blend.count == 1 ? a : a.blended(with: at(blend[1].0), weight: blend[1].1)
    }

    mutating func enter(_ name: String, source: LocomotionLibrary.Feature?) {
        cursor.active = Track(state: name)
        cursor.match = nil
        let destination = state(cursor.active)
        guard destination.mode == .match else { return }
        var best: (cost: Float, motion: Int, phase: Float, pose: Float, trajectory: Float)?
        var count = 0
        func squared(_ a: V3) -> Float { dot(a, a) }
        for (i, motion) in destination.motions.enumerated() {
            let take = library.takes[motion.clip]!
            func consider(_ phase: Float, _ sample: LocomotionLibrary.Feature) {
                count += 1
                var pose: Float = 0
                if let source {
                    pose = squared(source.left - sample.left) + squared(source.right - sample.right)
                    let velocity = squared(source.leftVelocity - sample.leftVelocity) + squared(source.rightVelocity - sample.rightVelocity)
                    pose += velocity * 0.01
                }
                // For in-place imports the authored velocity replaces the
                // absent trajectory. Travelling takes also have a measured speed.
                // Initial entry has no preceding trajectory to match. Start the
                // best authored motion at its first frame.
                let speedError = source == nil || take.travel == .zero ? 0 : sample.speed - cursor.input.speed
                let trajectory = 0.2 * velocityCost(motion, input: cursor.input) + 0.04 * speedError * speedError
                let cost = pose + trajectory
                // Strict improvement preserves authored order, then earliest frame.
                if best == nil || cost < best!.cost { best = (cost, i, phase, pose, trajectory) }
            }
            if motion.stride != nil {
                // Never replace a planted foot with the opposite stance.
                let p = motion.sourcePhase(cursor.phase)
                consider(p, take.feature(at: p))
            } else {
                let count = take.samples.count - 1
                // Keep an exit tail on a stop. Don't match to its held frame.
                let end = (motion.loop ?? take.loops) ? count : max(1, count * 3 / 4)
                for j in 0..<end { consider(Float(j) / Float(count), take.samples[j]) }
            }
        }
        guard let best else { return }
        let motion = destination.motions[best.motion]
        let seconds = best.phase * library.takes[motion.clip]!.duration
        cursor.active.choice = best.motion
        cursor.active.offset = seconds
        cursor.match = LocomotionMatch(clip: motion.clip, seconds: seconds, poseCost: best.pose,
                                       trajectoryCost: best.trajectory, evaluated: count)
    }
}
