import Foundation

/// Curves for one joint, as offsets from its rest pose. Rotation is yaw, pitch
/// and roll in radians about the joint's own axes, keyed at shared ticks and
/// interpolated as orientations. Translation is meters in the parent's space,
/// added to the rest offset. Scale multiplies the rest scale. Omitted channels
/// stay at rest, so a clip only needs the joints it moves.
public struct JointCurves: Codable, Equatable, Sendable {
    public var joint: String
    public var rotation, translation, scale: [Curve]?

    public init(joint: String, rotation: [Curve]? = nil, translation: [Curve]? = nil, scale: [Curve]? = nil) {
        self.joint = joint
        self.rotation = rotation
        self.translation = translation
        self.scale = scale
    }

    var keyTicks: [Double] {
        Array(Set([rotation, translation, scale].compactMap { $0 }.flatMap { $0.flatMap { $0.keys.map(\.tick) } })).sorted()
    }
}

/// One morph target weight of a mesh node, named as in the glTF file.
public struct MorphCurve: Codable, Equatable, Sendable {
    public var node: String
    public var target: Int
    public var curve: Curve

    public init(node: String, target: Int, curve: Curve) {
        self.node = node
        self.target = target
        self.curve = curve
    }
}

/// How a root joint's horizontal travel plays. In place removes it, so a walk
/// can be driven by gameplay. Accumulate carries the travel of each completed
/// loop forward, so a looping walk keeps moving in a sequence.
public struct PoseRootMotion: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable { case inPlace, accumulate }
    public var joint: String
    public var mode: Mode

    public init(joint: String, mode: Mode) {
        self.joint = joint
        self.mode = mode
    }
}

/// An editable skeletal clip stored in the scene's asset library. It plays
/// anywhere an imported clip name does: entity animation, animation keys,
/// avatar bindings, retarget sources, foot grounding and pose layers.
public struct PoseClip: Codable, Equatable, Sendable {
    public static let maximumCount = 512, maximumJoints = 512, maximumMorphs = 256, maximumTicks = 216_000.0
    public static let rotationLimit = 1000.0, translationLimit = 1e4, scaleRange = 1e-4...1e4, weightLimit = 100.0
    /// Model asset key whose rig the joint names refer to.
    public var model: String
    /// Length in 60 Hz ticks. Keys lie in 0...duration.
    public var duration: Double
    /// Default true. A clip that does not loop holds its last frame.
    public var loop: Bool?
    public var joints: [JointCurves]
    public var morphs: [MorphCurve]?
    public var rootMotion: PoseRootMotion?

    public init(model: String, duration: Double, loop: Bool? = nil, joints: [JointCurves] = [],
                morphs: [MorphCurve]? = nil, rootMotion: PoseRootMotion? = nil) {
        self.model = model
        self.duration = duration
        self.loop = loop
        self.joints = joints
        self.morphs = morphs
        self.rootMotion = rootMotion
    }

    public var seconds: Double { duration / 60 }
    public var loops: Bool {
        get { loop ?? true }
        set { loop = newValue }
    }

    /// Every key tick in the clip, in order, without repeats.
    public var keyTicks: [Double] {
        var ticks = Set(joints.flatMap(\.keyTicks))
        for morph in morphs ?? [] { ticks.formUnion(morph.curve.keys.map(\.tick)) }
        return ticks.sorted()
    }

    /// Check names, ranges and channel layout against the model's rig.
    func validate(name: String, model: Model?) throws {
        func fail(_ text: String) -> TrackError { TrackError("Pose clip \(name): \(text)") }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 160 else {
            throw TrackError("A pose clip needs a nonblank name of up to 160 characters")
        }
        guard let model else { throw fail("no model named '\(self.model)'") }
        guard let scene = model.scene, let rig = scene.rig else { throw fail("model '\(self.model)' has no skin") }
        guard !scene.clips.contains(where: { $0.name == name && $0.authored == nil }) else {
            throw fail("the model already has an imported clip with this name")
        }
        guard duration.isFinite, (1...Self.maximumTicks).contains(duration) else {
            throw fail("duration must be 1...\(Int(Self.maximumTicks)) ticks")
        }
        guard joints.count <= Self.maximumJoints, (morphs?.count ?? 0) <= Self.maximumMorphs else {
            throw fail("at most \(Self.maximumJoints) joints and \(Self.maximumMorphs) morph curves")
        }
        var seen = Set<String>()
        for entry in joints {
            guard seen.insert(entry.joint).inserted else { throw fail("joint \(entry.joint) appears twice") }
            guard let index = rig.byName[entry.joint] else { throw fail("no joint named '\(entry.joint)'") }
            guard scene.poses[rig.links[index].node].matrix == nil else { throw fail("joint \(entry.joint) uses a fixed matrix") }
            let span = 0...duration
            if let rotation = entry.rotation {
                try Self.check(rotation, "\(entry.joint).rotation", span: span, range: -Self.rotationLimit...Self.rotationLimit, fail)
                try Self.shareTicks(rotation, "\(entry.joint).rotation", fail)
            }
            if let translation = entry.translation {
                try Self.check(translation, "\(entry.joint).translation", span: span,
                               range: -Self.translationLimit...Self.translationLimit, fail)
            }
            if let scale = entry.scale { try Self.check(scale, "\(entry.joint).scale", span: span, range: Self.scaleRange, fail) }
            if entry.rotation == nil && entry.translation == nil && entry.scale == nil { throw fail("joint \(entry.joint) has no curves") }
        }
        var targets = Set<String>()
        for morph in morphs ?? [] {
            guard let node = scene.nodeNames.firstIndex(of: morph.node) else { throw fail("no node named '\(morph.node)'") }
            guard (0..<scene.poses[node].weights.count).contains(morph.target) else {
                throw fail("node \(morph.node) has no morph target \(morph.target)")
            }
            guard targets.insert("\(morph.node)#\(morph.target)").inserted else { throw fail("morph \(morph.node) #\(morph.target) appears twice") }
            try Self.check([morph.curve], "\(morph.node) morph \(morph.target)", count: 1, span: 0...duration,
                           range: -Self.weightLimit...Self.weightLimit, fail)
        }
        if let root = rootMotion {
            guard joints.contains(where: { $0.joint == root.joint && $0.translation != nil }) else {
                throw fail("root motion needs translation curves on \(root.joint)")
            }
        }
    }

    static func check(_ channels: [Curve], _ label: String, count: Int = 3, span: ClosedRange<Double>,
                      range: ClosedRange<Double>, _ fail: (String) -> TrackError) throws {
        guard channels.count == count else { throw fail("\(label) needs \(count) channel\(count == 1 ? "" : "s")") }
        for (c, curve) in channels.enumerated() {
            if let problem = curve.problem { throw fail("\(label) channel \(c): \(problem)") }
            for key in curve.keys {
                guard span.contains(key.tick) else { throw fail("\(label) key at tick \(key.tick) is outside 0...\(span.upperBound)") }
                guard range.contains(key.value) else { throw fail("\(label) value \(key.value) is outside \(range.lowerBound)...\(range.upperBound)") }
            }
        }
    }

    static func shareTicks(_ channels: [Curve], _ label: String, _ fail: (String) -> TrackError) throws {
        let lead = channels[0].keys
        for curve in channels.dropFirst() {
            guard curve.keys.count == lead.count, zip(curve.keys, lead).allSatisfy({
                $0.tick == $1.tick && $0.shape == $1.shape && $0.easing == $1.easing
            }), curve.before == channels[0].before, curve.after == channels[0].after else {
                throw fail("\(label) channels must share key ticks, interpolation, easing and extrapolation")
            }
        }
    }

    func joint(_ name: String) -> JointCurves? { joints.first { $0.joint == name } }
}
