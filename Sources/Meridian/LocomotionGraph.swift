import Foundation

/// An opt-in gameplay graph. Inputs are in character space (+forward, +right)
/// in m/s and radians/s. Conditions on one edge are ANDed, in author order.
public struct LocomotionGraph: Codable, Equatable, Sendable {
    public enum Parameter: String, Codable, Sendable {
        case speed, forward, lateral, turn, turnMagnitude, grounded, swimming, ticks, finished
    }

    public struct Condition: Codable, Equatable, Sendable {
        public var parameter: Parameter
        public var minimum, maximum: Float?

        public init(_ parameter: Parameter, minimum: Float? = nil, maximum: Float? = nil) {
            self.parameter = parameter
            self.minimum = minimum
            self.maximum = maximum
        }
    }

    public struct Transition: Codable, Equatable, Sendable {
        public var from, to: String
        public var conditions: [Condition]
        public var fadeTicks: Int

        public init(from: String, to: String, conditions: [Condition], fadeTicks: Int = 6) {
            self.from = from
            self.to = to
            self.conditions = conditions
            self.fadeTicks = fadeTicks
        }
    }

    /// A stride, in metres per two steps, selects distance playback. Other
    /// clips use wall time. Markers are fractions of the source cycle.
    public struct Motion: Codable, Equatable, Sendable {
        public var clip: String
        public var forward, lateral, turn, stride, rightPlant, leftPlant: Float?
        public var loop: Bool?

        public init(_ clip: String, forward: Float? = nil, lateral: Float? = nil, turn: Float? = nil,
                    stride: Float? = nil, rightPlant: Float? = nil, leftPlant: Float? = nil, loop: Bool? = nil) {
            self.clip = clip
            self.forward = forward
            self.lateral = lateral
            self.turn = turn
            self.stride = stride
            self.rightPlant = rightPlant
            self.leftPlant = leftPlant
            self.loop = loop
        }

        func sourcePhase(_ phase: Float) -> Float {
            let start = rightPlant ?? 0
            var span = (leftPlant ?? 0.5) - start
            if span < 0 { span += 1 }
            let t = phase < 0.5 ? start + phase * 2 * span : start + span + (phase * 2 - 1) * (1 - span)
            return t - floorf(t)
        }
    }

    public struct State: Codable, Equatable, Sendable {
        public enum Mode: String, Codable, Sendable { case blend, match }
        public var name: String
        public var motions: [Motion]
        /// Blend the two nearest velocity samples continuously, or find a
        /// pose on entry and let that take play uninterrupted.
        public var mode: Mode?

        public init(_ name: String, motions: [Motion], mode: Mode? = nil) {
            self.name = name
            self.motions = motions
            self.mode = mode
        }
    }

    /// The collision controller always owns the world transform. Strip all
    /// planar motion or only the linear cycle drift (keeping authored sway).
    public enum RootPolicy: String, Codable, Sendable { case inPlace, removeTravel }
    public var root, initial: String
    public var rootPolicy: RootPolicy?
    public var states: [State]
    public var transitions: [Transition]

    public init(root: String, initial: String, states: [State], transitions: [Transition],
                rootPolicy: RootPolicy? = nil) {
        self.root = root
        self.initial = initial
        self.states = states
        self.transitions = transitions
        self.rootPolicy = rootPolicy
    }
}

extension PlayerAvatar {
    /// Use the travel planner's nominal speeds with the binding's stride lengths.
    public func locomotionPreset(on model: Model, turn: String? = nil, stop: String? = nil) throws -> LocomotionGraph {
        guard let scene = model.scene, let rig = scene.rig, let hips = rig.byAlias["hips"], hips >= 0,
              let name = rig.links[hips].name else { throw TrackError("Choose a named root joint for this rig") }
        let body = try TravelBody(ClipRig(scene), joints: nil, forward: nil, legs: .auto)
        let gaits = try TravelGaits(TravelRecipe(), body: body)
        func gait(_ clip: String, kind: String, stride: Float) throws -> LocomotionGraph.Motion {
            guard let preset = gaits.presets.first(where: { $0.name == kind }) else {
                throw TrackError("This rig has no \(kind) travel gait. Supply explicit motion speeds.")
            }
            return .init(clip, forward: Float(preset.natural), stride: stride)
        }
        var movement = [try gait(walk, kind: "walk", stride: walkStride)]
        if let run { movement.append(try gait(run, kind: "run", stride: runStride)) }
        var states: [LocomotionGraph.State] = [
            .init("Idle", motions: [.init(idle)]), .init("Move", motions: movement)
        ]
        var rules: [LocomotionGraph.Transition] = []
        if let turn {
            states.append(.init("Turn", motions: [.init(turn, turn: 3)], mode: .match))
            rules.append(.init(from: "Move", to: "Turn", conditions: [.init(.turnMagnitude, minimum: 2)]))
            rules.append(.init(from: "Turn", to: "Move", conditions: [.init(.turnMagnitude, maximum: 1.2)]))
        }
        if let stop {
            states.append(.init("Stop", motions: [.init(stop, loop: false)], mode: .match))
            rules.append(.init(from: "Stop", to: "Move", conditions: [.init(.speed, minimum: 0.12)]))
            rules.append(.init(from: "Stop", to: "Idle", conditions: [.init(.finished, minimum: 1)]))
        }
        rules.append(.init(from: "Idle", to: "Move", conditions: [.init(.speed, minimum: 0.12)]))
        rules.append(.init(from: "Move", to: stop == nil ? "Idle" : "Stop", conditions: [.init(.speed, maximum: 0.06)]))
        if let air {
            let grounded: [LocomotionGraph.Condition] = [.init(.grounded, maximum: 0), .init(.swimming, maximum: 0)]
            rules = states.map { .init(from: $0.name, to: "Air", conditions: grounded, fadeTicks: 3) } + rules
            states.append(.init("Air", motions: [.init(air)]))
            rules.append(.init(from: "Air", to: "Idle", conditions: [.init(.grounded, minimum: 1)]))
            rules.append(.init(from: "Air", to: "Idle", conditions: [.init(.swimming, minimum: 1)]))
        }
        return LocomotionGraph(root: name, initial: "Idle", states: states, transitions: rules)
    }
}
