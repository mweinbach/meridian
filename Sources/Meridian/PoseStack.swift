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
    /// Time origin for playing the source. Defaults to inTick, otherwise 0.
    public var start: Int?
    public var speed, offset: Float?
    public var loop: Bool?
    /// Inclusive owner ticks. Without bounds the layer is always active.
    public var inTick, outTick: Int?
    /// A split hands the exact cut tick to the strip on the right.
    public var endExclusive: Bool?
    /// Source interval in clip ticks. Trimming never changes the clip itself.
    public var trimFrom, trimTo: Double?
    /// Linear fades in owner ticks, multiplied by weight.
    public var blendIn, blendOut: Int?
    /// Original owner-clock fade edges retained when a split cuts a fade.
    public var fadeFrom, fadeTo: Int?
    public var muted: Bool?

    public init(clip: String, blend: PoseBlend? = nil, mask: PoseMask? = nil, weight: Curve? = nil, start: Int? = nil,
                speed: Float? = nil, offset: Float? = nil, loop: Bool? = nil, inTick: Int? = nil, outTick: Int? = nil,
                trimFrom: Double? = nil, trimTo: Double? = nil, blendIn: Int? = nil, blendOut: Int? = nil, muted: Bool? = nil) {
        self.clip = clip
        self.blend = blend
        self.mask = mask
        self.weight = weight
        self.start = start
        self.speed = speed
        self.offset = offset
        self.loop = loop
        self.inTick = inTick
        self.outTick = outTick
        self.trimFrom = trimFrom
        self.trimTo = trimTo
        self.blendIn = blendIn
        self.blendOut = blendOut
        self.muted = muted
    }

    public var loops: Bool {
        get { loop ?? true }
        set { loop = newValue }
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
    var quaternion: Quaternion {
        guard let turn, turn.count == 3 else { return .identity }
        return Quaternion(pitch: turn[1], yaw: turn[0], roll: turn[2]).normalized ?? .identity
    }
}

/// Rigid-plus-scale transform used for `childOf` inverse offsets and space switching.
/// Omitted fields default to identity: zero offset, zero yaw/pitch/roll turn, unit scale.
public struct ConstraintTransform: Codable, Hashable, Sendable {
    public var offset: D3?
    /// Yaw, pitch and roll in radians (entity Euler convention, double precision).
    public var turn: [Double]?
    public var scale: D3?

    public static let identity = ConstraintTransform()

    public init(offset: D3? = nil, turn: [Double]? = nil, scale: D3? = nil) {
        self.offset = offset
        self.turn = turn
        self.scale = scale
    }

    public init(translation: D3, quaternion: Quaternion, scale: D3 = D3(1, 1, 1)) {
        let q = quaternion.normalized ?? .identity
        let angles = q.euler
        let t = [angles.yaw, angles.pitch, angles.roll]
        self.offset = (translation * translation).sum() > 0 ? translation : nil
        self.turn = (t[0] != 0 || t[1] != 0 || t[2] != 0) ? t : nil
        self.scale = scale == D3(1, 1, 1) ? nil : scale
    }

    public var translation: D3 { offset ?? .zero }
    public var quaternion: Quaternion {
        guard let turn, turn.count == 3 else { return .identity }
        return Quaternion(pitch: turn[1], yaw: turn[0], roll: turn[2]).normalized ?? .identity
    }
    public var factors: D3 { scale ?? D3(1, 1, 1) }

    /// Compose `self * child` using Meridian's intrinsic TRS (no shear).
    public func applied(to child: ConstraintTransform) -> ConstraintTransform {
        let pRot = quaternion
        let pScale = factors
        let cPos = child.translation
        let scaled = D3(cPos.x * pScale.x, cPos.y * pScale.y, cPos.z * pScale.z)
        let worldPos = translation + pRot.rotate(scaled)
        let worldRot = (pRot * child.quaternion).normalized ?? .identity
        let cScale = child.factors
        let worldScale = D3(pScale.x * cScale.x, pScale.y * cScale.y, pScale.z * cScale.z)
        return ConstraintTransform(translation: worldPos, quaternion: worldRot, scale: worldScale)
    }

    var isValid: Bool {
        if let offset, !offset.inWorld { return false }
        if let turn, !(turn.count == 3 && turn.allSatisfy { $0.isFinite && abs($0) <= 1000 }) { return false }
        if let scale {
            let ok = scale.x.isFinite && scale.y.isFinite && scale.z.isFinite
                && abs(scale.x) <= 1e9 && abs(scale.y) <= 1e9 && abs(scale.z) <= 1e9
            if !ok { return false }
        }
        return true
    }
}

/// Evaluation space for `copyLocation` and `copyRotation` constraints.
public enum ConstraintSpace: String, Codable, Hashable, Sendable, CaseIterable {
    case world, local
}

/// Clamping behavior for `limitDistance` constraints.
public enum LimitDistanceMode: String, Codable, Hashable, Sendable, CaseIterable {
    case inside, outside, onSurface
}

/// Volume preservation axes for `stretchTo` constraints.
public enum StretchVolumeMode: String, Codable, Hashable, Sendable, CaseIterable {
    case none, xz, x, z
}

/// Length scaling mode along the bone Y axis for `splineIK` constraints.
public enum SplineYScaleMode: String, Codable, Hashable, Sendable, CaseIterable {
    case none, fitCurve, boneOriginal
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
    /// Parent a joint (or whole entity) to the target using an optional saved
    /// inverse offset transform (`childWorld = parentWorld * inverse`).
    case childOf
    /// Copy the target's scale onto a joint (or whole entity), per axis.
    case copyScale
    /// Clamp a joint's local translation offset from rest (or entity's local position).
    case limitLocation
    /// Clamp a joint's scale factor from rest (or entity's local scale).
    case limitScale
    /// Keep a joint (or whole entity) on the positive side of a plane.
    case floor
    /// Place a joint (or whole entity) along a named curve shape asset by arc length.
    case followPath
    /// Align a bone chain of `chainLength` joints along a named curve shape asset.
    case splineIK
    /// Aim and scale a joint (or whole entity) along +Y to reach the target with optional volume preservation.
    case stretchTo
    /// Rotate a joint (or whole entity) by the shortest swing aligning `trackAxis` with the target.
    case dampedTrack
    /// Clamp the distance between a joint (or whole entity) and the target (`inside`, `outside`, `onSurface`).
    case limitDistance
    /// Copy the target's translation with per-axis enable, inversion, offset and space controls.
    case copyLocation
    /// Copy the target's rotation with per-axis enable, inversion, offset and space controls.
    case copyRotation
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
    /// Aim axis, followPath forward axis, or floor plane normal (default +Y for floor).
    /// For aim/followPath on a joint, defaults to the local axis pointing along +Z at rest.
    public var axis, up: V3?
    /// Copy/childOf channels, default true.
    public var position, rotation, scale: Bool?
    public var limits: [JointLimit]?
    /// Chain solver passes, 1...64, default 16.
    public var iterations: Int?
    /// 0...1 influence keyed on the owner's clock, default 1.
    public var influence: Curve?
    /// Saved inverse offset for `childOf` (`parentWorld⁻¹ * childWorld`).
    public var inverse: ConstraintTransform?
    /// Per-axis toggles `[x, y, z]` for `copyScale`, default `[true, true, true]`.
    public var axes: [Bool]?
    /// Per-axis lower and upper bounds `[x, y, z]` for `limitLocation` and `limitScale`.
    public var min, max: [Double]?
    /// Signed distance offset along the floor plane normal, default 0.
    public var floorOffset: Double?
    /// Named curve shape asset for `followPath`.
    public var curve: String?
    /// Keyable normalized arc-length offset (0...1, default 0) for `followPath`.
    public var offset: Curve?
    /// Orient along the spline tangent for `followPath`, default true.
    public var followCurve: Bool?
    /// Wrap `followPath` offset modulo 1 when true (default false clamps to 0...1).
    public var loop: Bool?
    /// Per-axis enable toggles for `copyLocation` and `copyRotation`, default true.
    public var useX, useY, useZ: Bool?
    /// Per-axis sign inversion toggles for `copyLocation` and `copyRotation`, default false.
    public var invertX, invertY, invertZ: Bool?
    /// Add the copied translation or rotation onto the owner's current transform (default false).
    public var useOffset: Bool?
    /// Evaluation spaces for `copyLocation` and `copyRotation`, default `.world`.
    public var ownerSpace, targetSpace: ConstraintSpace?
    /// Distance threshold in meters (`>= 0`) for `limitDistance`.
    public var distance: Double?
    /// Distance clamping mode for `limitDistance`, default `.inside`.
    public var limitMode: LimitDistanceMode?
    /// Cardinal track axis (`+X`, `-X`, `+Y`, `-Y`, `+Z`, `-Z`) for `dampedTrack`, default `+Y`.
    public var trackAxis: String?
    /// Rest length in meters (`> 0`) for `stretchTo`. Auto-computed from rest pose when omitted.
    public var restLength: Double?
    /// Volume preservation mode for `stretchTo`, default `.xz`.
    /// Note: pass `StretchVolumeMode.none` explicitly in Swift so it does not bind to `Optional.none`.
    public var volumeMode: StretchVolumeMode?
    /// Volume variation exponent (`>= 0`, default `1`) for `stretchTo`.
    public var volumeVariation: Double?
    /// Optional minimum and maximum bulge scale factors (`> 0`, `bulgeMin <= bulgeMax`) for `stretchTo`.
    public var bulgeMin, bulgeMax: Double?
    /// Number of joints (`1...64`, default `1`) in a `splineIK` chain ending at `joint`.
    public var chainLength: Int?
    /// Distribute `splineIK` joints evenly along arc length when true (default false uses rest proportions).
    public var evenDivisions: Bool?
    /// Length scaling mode along the bone Y axis for `splineIK`, default `.fitCurve`.
    /// Note: pass `SplineYScaleMode.none` explicitly in Swift so it does not bind to `Optional.none`.
    public var yScaleMode: SplineYScaleMode?

    public static let cardinalAxisLabels = ["+X", "-X", "+Y", "-Y", "+Z", "-Z"]
    public static let maximumSplineChain = 64

    public init(kind: PoseConstraintKind, joint: String? = nil, root: String? = nil, target: PoseTarget? = nil,
                pole: PoseTarget? = nil, axis: V3? = nil, up: V3? = nil, position: Bool? = nil, rotation: Bool? = nil,
                scale: Bool? = nil, limits: [JointLimit]? = nil, iterations: Int? = nil, influence: Curve? = nil,
                inverse: ConstraintTransform? = nil, axes: [Bool]? = nil, min: [Double]? = nil, max: [Double]? = nil,
                floorOffset: Double? = nil, curve: String? = nil, offset: Curve? = nil,
                followCurve: Bool? = nil, loop: Bool? = nil,
                useX: Bool? = nil, useY: Bool? = nil, useZ: Bool? = nil,
                invertX: Bool? = nil, invertY: Bool? = nil, invertZ: Bool? = nil,
                useOffset: Bool? = nil, ownerSpace: ConstraintSpace? = nil, targetSpace: ConstraintSpace? = nil,
                distance: Double? = nil, limitMode: LimitDistanceMode? = nil,
                trackAxis: String? = nil, restLength: Double? = nil,
                volumeMode: StretchVolumeMode? = nil, volumeVariation: Double? = nil,
                bulgeMin: Double? = nil, bulgeMax: Double? = nil,
                chainLength: Int? = nil, evenDivisions: Bool? = nil, yScaleMode: SplineYScaleMode? = nil) {
        self.kind = kind
        self.joint = joint
        self.root = root
        self.target = target
        self.pole = pole
        self.axis = axis
        self.up = up
        self.position = position
        self.rotation = rotation
        self.scale = scale
        self.limits = limits
        self.iterations = iterations
        self.influence = influence
        self.inverse = inverse
        self.axes = axes
        self.min = min
        self.max = max
        self.floorOffset = floorOffset
        self.curve = curve
        self.offset = offset
        self.followCurve = followCurve
        self.loop = loop
        self.useX = useX
        self.useY = useY
        self.useZ = useZ
        self.invertX = invertX
        self.invertY = invertY
        self.invertZ = invertZ
        self.useOffset = useOffset
        self.ownerSpace = ownerSpace
        self.targetSpace = targetSpace
        self.distance = distance
        self.limitMode = limitMode
        self.trackAxis = trackAxis
        self.restLength = restLength
        self.volumeMode = volumeMode
        self.volumeVariation = volumeVariation
        self.bulgeMin = bulgeMin
        self.bulgeMax = bulgeMax
        self.chainLength = chainLength
        self.evenDivisions = evenDivisions
        self.yScaleMode = yScaleMode
    }

    private enum CodingKeys: String, CodingKey {
        case kind, joint, root, target, pole, axis, up, position, rotation, scale
        case limits, iterations, influence, inverse, axes, min, max, floorOffset
        case curve, offset, followCurve, loop
        case useX, useY, useZ, invertX, invertY, invertZ, useOffset, ownerSpace, targetSpace
        case distance, limitMode, trackAxis, restLength, volumeMode, volumeVariation, bulgeMin, bulgeMax
        case chainLength, evenDivisions, yScaleMode
    }

    /// Map a cardinal axis shorthand (`+X`, `-X`, `+Y`, `-Y`, `+Z`, `-Z`) to a unit vector.
    public static func cardinalAxis(_ label: String) -> V3? {
        switch label {
        case "+X", "X", "+x", "x": V3(1, 0, 0)
        case "-X", "-x": V3(-1, 0, 0)
        case "+Y", "Y", "+y", "y": V3(0, 1, 0)
        case "-Y", "-y": V3(0, -1, 0)
        case "+Z", "Z", "+z", "z": V3(0, 0, 1)
        case "-Z", "-z": V3(0, 0, -1)
        default: nil
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(PoseConstraintKind.self, forKey: .kind)
        joint = try c.decodeIfPresent(String.self, forKey: .joint)
        root = try c.decodeIfPresent(String.self, forKey: .root)
        target = try c.decodeIfPresent(PoseTarget.self, forKey: .target)
        pole = try c.decodeIfPresent(PoseTarget.self, forKey: .pole)
        if let label = try? c.decodeIfPresent(String.self, forKey: .axis) {
            guard let vector = Self.cardinalAxis(label) else {
                throw DecodingError.dataCorruptedError(forKey: .axis, in: c,
                    debugDescription: "Unknown axis '\(label)'; use [x,y,z] or one of +X, -X, +Y, -Y, +Z, -Z")
            }
            axis = vector
        } else {
            axis = try c.decodeIfPresent(V3.self, forKey: .axis)
        }
        up = try c.decodeIfPresent(V3.self, forKey: .up)
        position = try c.decodeIfPresent(Bool.self, forKey: .position)
        rotation = try c.decodeIfPresent(Bool.self, forKey: .rotation)
        scale = try c.decodeIfPresent(Bool.self, forKey: .scale)
        limits = try c.decodeIfPresent([JointLimit].self, forKey: .limits)
        iterations = try c.decodeIfPresent(Int.self, forKey: .iterations)
        influence = try c.decodeIfPresent(Curve.self, forKey: .influence)
        inverse = try c.decodeIfPresent(ConstraintTransform.self, forKey: .inverse)
        axes = try c.decodeIfPresent([Bool].self, forKey: .axes)
        min = try c.decodeIfPresent([Double].self, forKey: .min)
        max = try c.decodeIfPresent([Double].self, forKey: .max)
        floorOffset = try c.decodeIfPresent(Double.self, forKey: .floorOffset)
        curve = try c.decodeIfPresent(String.self, forKey: .curve)
        useOffset = try c.decodeIfPresent(Bool.self, forKey: .useOffset)
        if (kind == .copyLocation || kind == .copyRotation),
           let boolOffset = try? c.decodeIfPresent(Bool.self, forKey: .offset) {
            if useOffset != nil {
                throw DecodingError.dataCorruptedError(forKey: .offset, in: c,
                    debugDescription: "Specify either offset or useOffset, not both")
            }
            useOffset = boolOffset
            offset = nil
        } else {
            offset = try c.decodeIfPresent(Curve.self, forKey: .offset)
        }
        followCurve = try c.decodeIfPresent(Bool.self, forKey: .followCurve)
        loop = try c.decodeIfPresent(Bool.self, forKey: .loop)
        useX = try c.decodeIfPresent(Bool.self, forKey: .useX)
        useY = try c.decodeIfPresent(Bool.self, forKey: .useY)
        useZ = try c.decodeIfPresent(Bool.self, forKey: .useZ)
        invertX = try c.decodeIfPresent(Bool.self, forKey: .invertX)
        invertY = try c.decodeIfPresent(Bool.self, forKey: .invertY)
        invertZ = try c.decodeIfPresent(Bool.self, forKey: .invertZ)
        ownerSpace = try c.decodeIfPresent(ConstraintSpace.self, forKey: .ownerSpace)
        targetSpace = try c.decodeIfPresent(ConstraintSpace.self, forKey: .targetSpace)
        distance = try c.decodeIfPresent(Double.self, forKey: .distance)
        limitMode = try c.decodeIfPresent(LimitDistanceMode.self, forKey: .limitMode)
        trackAxis = try c.decodeIfPresent(String.self, forKey: .trackAxis)
        restLength = try c.decodeIfPresent(Double.self, forKey: .restLength)
        volumeMode = try c.decodeIfPresent(StretchVolumeMode.self, forKey: .volumeMode)
        volumeVariation = try c.decodeIfPresent(Double.self, forKey: .volumeVariation)
        bulgeMin = try c.decodeIfPresent(Double.self, forKey: .bulgeMin)
        bulgeMax = try c.decodeIfPresent(Double.self, forKey: .bulgeMax)
        chainLength = try c.decodeIfPresent(Int.self, forKey: .chainLength)
        evenDivisions = try c.decodeIfPresent(Bool.self, forKey: .evenDivisions)
        yScaleMode = try c.decodeIfPresent(SplineYScaleMode.self, forKey: .yScaleMode)
    }

    var targets: [PoseTarget] { [target, pole].compactMap { $0 } }

    var isWholeEntityConstraint: Bool {
        guard joint == nil else { return false }
        switch kind {
        case .copyTransform, .childOf, .copyScale, .limitLocation, .limitScale, .floor, .followPath,
             .copyLocation, .copyRotation, .limitDistance, .dampedTrack, .stretchTo: return true
        case .chain, .aim, .limitRotation, .splineIK: return false
        }
    }

    /// Walk `length` links upward from `tip`, returning links ordered root-to-tip.
    /// Returns `nil` when `tip` does not have enough ancestors.
    static func ancestorChain(rig: GLTFRig, tip: Int, length: Int) -> [Int]? {
        guard length >= 1, rig.links.indices.contains(tip) else { return nil }
        var path: [Int] = [tip]
        var cursor = rig.links[tip].parent
        while path.count < length {
            guard cursor >= 0 else { return nil }
            path.append(cursor)
            cursor = rig.links[cursor].parent
        }
        return path.reversed()
    }
}

/// Everything layered over an actor's clip, evaluated in a fixed order:
/// layers, then joint keys, then constraints, each list in authored order.
public struct PoseStack: Codable, Equatable, Sendable {
    public static let maximumLayers = 16, maximumJointTracks = 256, maximumConstraints = 32, maximumBakes = 64
    public var layers: [PoseLayer]?
    public var joints: [JointTrack]?
    public var constraints: [PoseConstraint]?
    public var controlRig: CharacterRig?
    public var bakes: [PoseBake]

    /// Source compatibility for the original single-bake API.
    public var bake: PoseBake? {
        get { bakes.first }
        set {
            if let newValue {
                if bakes.isEmpty { bakes.append(newValue) } else { bakes[0] = newValue }
            } else if !bakes.isEmpty { bakes.removeFirst() }
        }
    }

    public init(layers: [PoseLayer]? = nil, joints: [JointTrack]? = nil, constraints: [PoseConstraint]? = nil,
                bake: PoseBake? = nil, bakes: [PoseBake] = [], controlRig: CharacterRig? = nil) {
        self.layers = layers
        self.joints = joints
        self.constraints = constraints
        self.controlRig = controlRig
        self.bakes = (bake.map { [$0] } ?? []) + bakes
    }

    public var isEmpty: Bool { (layers ?? []).isEmpty && (joints ?? []).isEmpty && (constraints ?? []).isEmpty && bakes.isEmpty && controlRig == nil }

    /// Only whole-entity constraints apply to an entity without a skin.
    var posesJoints: Bool {
        controlRig != nil || !bakes.isEmpty || !(layers ?? []).isEmpty || !(joints ?? []).isEmpty
            || (constraints ?? []).contains { $0.joint != nil || $0.kind == .limitRotation || $0.kind == .splineIK }
    }
    var needsScene: Bool {
        !bakes.isEmpty || (constraints ?? []).contains {
            $0.kind == .followPath || $0.kind == .splineIK || $0.targets.contains { $0.entity != nil || $0.camera == true }
        }
    }
    var follows: [PoseConstraint] { (constraints ?? []).filter(\.isWholeEntityConstraint) }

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

    func referencesCurve(_ key: String) -> Bool {
        (constraints ?? []).contains { ($0.kind == .followPath || $0.kind == .splineIK) && $0.curve == key }
    }

    func renamingCurve(_ old: String, to name: String) -> Self {
        var copy = self
        for i in (constraints ?? []).indices where (constraints![i].kind == .followPath || constraints![i].kind == .splineIK)
            && constraints![i].curve == old {
            copy.constraints![i].curve = name
        }
        return copy
    }
}
