import Foundation

/// Override replaces the pose below, scaled by weight. Additive adds the
/// clip's offset from rest on top of it, so a head turn layers over a walk.
public enum PoseBlend: String, Codable, Sendable, CaseIterable { case override, additive }

/// Joints a layer affects. Include and exclude name subtree roots. A missing
/// include means every joint. Weights scale single joints, not their subtrees.
public struct PoseMask: Codable, Hashable, Sendable {
    public var include, exclude: [String]?
    public var weights: [String: Float]?

    public init(include: [String]? = nil, exclude: [String]? = nil, weights: [String: Float]? = nil) {
        self.include = include
        self.exclude = exclude
        self.weights = weights
    }

    var names: [String] { (include ?? []) + (exclude ?? []) + (weights.map { Array($0.keys) } ?? []) }

    /// Per-node factor. The deeper of an include and an exclude wins, and
    /// nodes outside the rig follow a mask without includes.
    func factors(_ rig: GLTFRig, nodes: Int) -> [Float] {
        var factor = Array(repeating: Float(include == nil ? 1 : 0), count: nodes)
        var inside = Array(repeating: false, count: rig.links.count)
        let roots = Set((include ?? []).compactMap { rig.byName[$0] }), cut = Set((exclude ?? []).compactMap { rig.byName[$0] })
        for (i, link) in rig.links.enumerated() {
            var on = link.parent >= 0 ? inside[link.parent] : include == nil
            if roots.contains(i) { on = true }
            if cut.contains(i) { on = false }
            inside[i] = on
            factor[link.node] = on ? link.name.flatMap { weights?[$0] } ?? 1 : 0
        }
        return factor
    }
}

/// A clip played over the base motion. Weight is keyed on the owner's clock:
/// world ticks for an entity, sequence ticks for a staged actor.
public struct PoseLayer: Codable, Equatable, Sendable {
    public var clip: String
    public var blend: PoseBlend?
    public var mask: PoseMask?
    /// 0...1, default 1.
    public var weight: Curve?
    /// Owner tick at which the layer's clip time is zero, default 0.
    public var start: Int?
    public var speed, offset: Float?
    public var loop: Bool?

    public init(clip: String, blend: PoseBlend? = nil, mask: PoseMask? = nil, weight: Curve? = nil, start: Int? = nil,
                speed: Float? = nil, offset: Float? = nil, loop: Bool? = nil) {
        self.clip = clip
        self.blend = blend
        self.mask = mask
        self.weight = weight
        self.start = start
        self.speed = speed
        self.offset = offset
        self.loop = loop
    }
}

/// Forward-kinematic keys for one joint, as offsets from rest like a pose clip.
/// Override replaces the keyed channels; additive turns, moves and scales on
/// top of the pose below. Weight is a 0...1 influence curve.
public struct JointTrack: Codable, Equatable, Sendable {
    public var joint: String
    public var blend: PoseBlend?
    public var rotation, translation, scale: [Curve]?
    public var weight: Curve?

    public init(joint: String, blend: PoseBlend? = nil, rotation: [Curve]? = nil, translation: [Curve]? = nil,
                scale: [Curve]? = nil, weight: Curve? = nil) {
        self.joint = joint
        self.blend = blend
        self.rotation = rotation
        self.translation = translation
        self.scale = scale
        self.weight = weight
    }
}

/// What a constraint follows. Name an entity (optionally one of its joints),
/// a joint of the posed actor itself, or the presented camera. Offset is in
/// meters along the target's axes, ignoring its scale, or a world point when
/// nothing else is named. A joint of the actor itself uses model units.
public struct PoseTarget: Codable, Hashable, Sendable {
    public var entity, joint: String?
    public var camera: Bool?
    public var offset: D3?
    /// Yaw, pitch and roll in the target's frame, for copied orientation.
    public var turn: [Double]?

    public init(entity: String? = nil, joint: String? = nil, camera: Bool? = nil, offset: D3? = nil, turn: [Double]? = nil) {
        self.entity = entity
        self.joint = joint
        self.camera = camera
        self.offset = offset
        self.turn = turn
    }

    var rotation: TrackRotation { turn.map { TrackRotation(yaw: $0[0], pitch: $0[1], roll: $0[2]) } ?? .identity }
}

public enum PoseConstraintKind: String, Codable, Sendable, CaseIterable {
    /// N-bone IK from root to joint, bending towards a pole, within limits.
    case chain
    /// Turn a joint so its aim axis points at the target, keeping up near up.
    case aim
    /// Copy the target's position and orientation onto a joint, or onto the
    /// whole entity when no joint is named, as with a prop held in a hand.
    case copyTransform
    /// Clamp joints' yaw, pitch and roll offsets from rest.
    case limitRotation
}

/// Yaw, pitch and roll bounds in radians, as offsets from the rest pose.
public struct JointLimit: Codable, Hashable, Sendable {
    public var joint: String
    public var min, max: [Double]

    public init(joint: String, min: [Double], max: [Double]) {
        self.joint = joint
        self.min = min
        self.max = max
    }

    var isValid: Bool {
        min.count == 3 && max.count == 3 && zip(min, max).allSatisfy { $0.isFinite && $1.isFinite && $0 <= $1 && abs($0) <= 2 * .pi && abs($1) <= 2 * .pi }
    }
}

public struct PoseConstraint: Codable, Equatable, Sendable {
    public static let maximumChain = 32
    public var kind: PoseConstraintKind
    public var joint, root: String?
    public var target, pole: PoseTarget?
    /// Aim axis and up axis in the joint's own space. Defaults are the local
    /// axes that point along the model's +Z and +Y at rest.
    public var axis, up: V3?
    /// Copy channels, default both.
    public var position, rotation: Bool?
    public var limits: [JointLimit]?
    /// Chain solver passes, 1...64, default 16.
    public var iterations: Int?
    /// 0...1 influence keyed on the owner's clock, default 1.
    public var influence: Curve?

    public init(kind: PoseConstraintKind, joint: String? = nil, root: String? = nil, target: PoseTarget? = nil,
                pole: PoseTarget? = nil, axis: V3? = nil, up: V3? = nil, position: Bool? = nil, rotation: Bool? = nil,
                limits: [JointLimit]? = nil, iterations: Int? = nil, influence: Curve? = nil) {
        self.kind = kind
        self.joint = joint
        self.root = root
        self.target = target
        self.pole = pole
        self.axis = axis
        self.up = up
        self.position = position
        self.rotation = rotation
        self.limits = limits
        self.iterations = iterations
        self.influence = influence
    }

    var targets: [PoseTarget] { [target, pole].compactMap { $0 } }
}

/// Everything layered over an actor's clip, evaluated in a fixed order:
/// layers, then joint keys, then constraints, each list in authored order.
public struct PoseStack: Codable, Equatable, Sendable {
    public static let maximumLayers = 16, maximumJointTracks = 256, maximumConstraints = 32
    public var layers: [PoseLayer]?
    public var joints: [JointTrack]?
    public var constraints: [PoseConstraint]?

    public init(layers: [PoseLayer]? = nil, joints: [JointTrack]? = nil, constraints: [PoseConstraint]? = nil) {
        self.layers = layers
        self.joints = joints
        self.constraints = constraints
    }

    public var isEmpty: Bool { (layers ?? []).isEmpty && (joints ?? []).isEmpty && (constraints ?? []).isEmpty }

    /// Only whole-entity copies apply to an entity without a skin.
    var posesJoints: Bool { !(layers ?? []).isEmpty || !(joints ?? []).isEmpty || (constraints ?? []).contains { $0.joint != nil } }
    var needsScene: Bool { (constraints ?? []).contains { $0.targets.contains { $0.entity != nil || $0.camera == true } } }
    var follows: [PoseConstraint] { (constraints ?? []).filter { $0.kind == .copyTransform && $0.joint == nil } }

    public func references(anyOf ids: Set<String>) -> Bool {
        (constraints ?? []).contains { $0.targets.contains { $0.entity.map(ids.contains) == true } }
    }

    public func renamingEntity(_ old: String, to name: String) -> Self {
        var copy = self
        for i in (constraints ?? []).indices {
            if constraints![i].target?.entity == old { copy.constraints![i].target!.entity = name }
            if constraints![i].pole?.entity == old { copy.constraints![i].pole!.entity = name }
        }
        return copy
    }
}
