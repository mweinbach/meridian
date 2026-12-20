import Foundation

/// Local rotation (radians) or translation (meters) offset channel written by a joint driver.
public enum DriverJointChannel: String, Codable, Hashable, Sendable, CaseIterable {
    /// Pitch about local X (radians, matches `DriverJointAxis.x` / `.pitch`).
    case rotX
    /// Yaw about local Y (radians, matches `DriverJointAxis.y` / `.yaw`).
    case rotY
    /// Roll about local Z (radians, matches `DriverJointAxis.z` / `.roll`).
    case rotZ
    /// Local translation offset along X in parent space (meters).
    case posX
    /// Local translation offset along Y in parent space (meters).
    case posY
    /// Local translation offset along Z in parent space (meters).
    case posZ

    public var isRotation: Bool {
        switch self {
        case .rotX, .rotY, .rotZ: true
        case .posX, .posY, .posZ: false
        }
    }

    var valueRange: ClosedRange<Double> {
        isRotation ? -PoseClip.rotationLimit...PoseClip.rotationLimit
                   : -PoseClip.translationLimit...PoseClip.translationLimit
    }
}

/// What a property driver writes: a single channel of an animatable property,
/// a named shape-key weight on an entity, or a local joint transform channel.
public enum DriverTarget: Hashable, Sendable, Equatable, Codable {
    case property(target: AnimationTarget, path: String, channel: Int? = nil)
    case shapeKey(entity: String, shapeKey: String)
    case joint(entity: String, joint: String, channel: DriverJointChannel)

    private enum CodingKeys: String, CodingKey {
        case kind, target, path, channel, entity, shapeKey, joint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decodeIfPresent(String.self, forKey: .kind)
        let target = try c.decodeIfPresent(AnimationTarget.self, forKey: .target)
        let path = try c.decodeIfPresent(String.self, forKey: .path)
        let entity = try c.decodeIfPresent(String.self, forKey: .entity)
        let shapeKey = try c.decodeIfPresent(String.self, forKey: .shapeKey)
        let joint = try c.decodeIfPresent(String.self, forKey: .joint)
        let hasChannel = c.contains(.channel) && ((try? c.decodeNil(forKey: .channel)) != true)
        let resolvedKind: String
        if let kind {
            resolvedKind = kind
        } else if joint != nil {
            resolvedKind = "joint"
        } else if entity != nil || shapeKey != nil {
            resolvedKind = "shapeKey"
        } else if target != nil || path != nil {
            resolvedKind = "property"
        } else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c,
                debugDescription: "Driver target needs (target, path), (entity, shapeKey), or (entity, joint, channel)")
        }
        switch resolvedKind {
        case "property":
            guard entity == nil && shapeKey == nil && joint == nil else {
                throw DecodingError.dataCorruptedError(forKey: .kind, in: c,
                    debugDescription: "Property driver target cannot also specify entity, shapeKey or joint")
            }
            guard let target, let path else {
                throw DecodingError.dataCorruptedError(forKey: .target, in: c,
                    debugDescription: "Property driver target requires target and path")
            }
            let channel = try c.decodeIfPresent(Int.self, forKey: .channel)
            self = .property(target: target, path: path, channel: channel)
        case "shapeKey":
            guard target == nil && path == nil && !hasChannel && joint == nil else {
                throw DecodingError.dataCorruptedError(forKey: .kind, in: c,
                    debugDescription: "Shape-key driver target cannot also specify target, path, channel or joint")
            }
            guard let entity, let shapeKey else {
                throw DecodingError.dataCorruptedError(forKey: .entity, in: c,
                    debugDescription: "Shape-key driver target requires entity and shapeKey")
            }
            self = .shapeKey(entity: entity, shapeKey: shapeKey)
        case "joint":
            guard target == nil && path == nil && shapeKey == nil else {
                throw DecodingError.dataCorruptedError(forKey: .kind, in: c,
                    debugDescription: "Joint driver target cannot also specify target, path or shapeKey")
            }
            guard let entity, let joint else {
                throw DecodingError.dataCorruptedError(forKey: .entity, in: c,
                    debugDescription: "Joint driver target requires entity, joint and channel")
            }
            let channel = try c.decode(DriverJointChannel.self, forKey: .channel)
            self = .joint(entity: entity, joint: joint, channel: channel)
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c,
                debugDescription: "Unknown driver target kind '\(resolvedKind)'; use property, shapeKey or joint")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .property(let target, let path, let channel):
            try c.encode("property", forKey: .kind)
            try c.encode(target, forKey: .target)
            try c.encode(path, forKey: .path)
            try c.encodeIfPresent(channel, forKey: .channel)
        case .shapeKey(let entity, let shapeKey):
            try c.encode("shapeKey", forKey: .kind)
            try c.encode(entity, forKey: .entity)
            try c.encode(shapeKey, forKey: .shapeKey)
        case .joint(let entity, let joint, let channel):
            try c.encode("joint", forKey: .kind)
            try c.encode(entity, forKey: .entity)
            try c.encode(joint, forKey: .joint)
            try c.encode(channel, forKey: .channel)
        }
    }

    public var entityID: String? {
        switch self {
        case .property(let target, _, _): target.entityID
        case .shapeKey(let entity, _): entity
        case .joint(let entity, _, _): entity
        }
    }

    public var label: String {
        switch self {
        case .property(let target, let path, let channel):
            channel.map { "\(target).\(path)[\($0)]" } ?? "\(target).\(path)"
        case .shapeKey(let entity, let shapeKey):
            "entity:\(entity).shapeKey.\(shapeKey)"
        case .joint(let entity, let joint, let channel):
            "entity:\(entity).joint.\(joint).\(channel.rawValue)"
        }
    }
}

/// Which component of a joint's local rotation offset from rest to read, in radians.
public enum DriverJointAxis: String, Codable, Hashable, Sendable, CaseIterable {
    /// Pitch about local X (same as `pitch`).
    case x
    /// Yaw about local Y (same as `yaw`).
    case y
    /// Roll about local Z (same as `roll`).
    case z
    /// Yaw about local Y in Meridian's Euler convention.
    case yaw
    /// Pitch about local X in Meridian's Euler convention.
    case pitch
    /// Roll about local Z in Meridian's Euler convention.
    case roll
    /// Total shortest-arc rotation angle from rest, in `0...π` radians.
    case angle
}

/// Source kind of a single input variable in a `PropertyDriver`.
public enum DriverVariableKind: String, Codable, Hashable, Sendable, CaseIterable {
    case property
    case shapeKey
    case jointAngle
    case distance
    case angleBetween
}

/// A named scalar input to a `PropertyDriver`.
public struct DriverVariable: Codable, Hashable, Sendable, Equatable {
    public var name: String
    public var kind: DriverVariableKind
    /// For `.property`: animation target, property path and optional channel (default 0).
    public var target: AnimationTarget?
    public var path: String?
    public var channel: Int?
    /// For `.shapeKey` and `.jointAngle`: entity ID.
    public var entity: String?
    /// For `.shapeKey`: shape key name.
    public var shapeKey: String?
    /// For `.jointAngle`: rig joint name and rotation axis (default `.angle`).
    public var joint: String?
    public var axis: DriverJointAxis?
    /// For `.distance` and `.angleBetween`: world targets (entity, joint, camera or world offset).
    public var a: PoseTarget?
    public var b: PoseTarget?
    /// For `.angleBetween`: local axes on `a` and `b` (default `+Z` each).
    public var axisA: V3?
    public var axisB: V3?
    /// For `.angleBetween`: when true, returns the shortest rotational angle between orientations.
    public var orientation: Bool?

    public init(name: String, kind: DriverVariableKind, target: AnimationTarget? = nil, path: String? = nil,
                channel: Int? = nil, entity: String? = nil, shapeKey: String? = nil, joint: String? = nil,
                axis: DriverJointAxis? = nil, a: PoseTarget? = nil, b: PoseTarget? = nil,
                axisA: V3? = nil, axisB: V3? = nil, orientation: Bool? = nil) {
        self.name = name
        self.kind = kind
        self.target = target
        self.path = path
        self.channel = channel
        self.entity = entity
        self.shapeKey = shapeKey
        self.joint = joint
        self.axis = axis
        self.a = a
        self.b = b
        self.axisA = axisA
        self.axisB = axisB
        self.orientation = orientation
    }

    public static func property(_ name: String, target: AnimationTarget, path: String, channel: Int? = nil) -> Self {
        Self(name: name, kind: .property, target: target, path: path, channel: channel)
    }

    public static func shapeKey(_ name: String, entity: String, shapeKey: String) -> Self {
        Self(name: name, kind: .shapeKey, entity: entity, shapeKey: shapeKey)
    }

    public static func jointAngle(_ name: String, entity: String, joint: String, axis: DriverJointAxis = .angle) -> Self {
        Self(name: name, kind: .jointAngle, entity: entity, joint: joint, axis: axis)
    }

    public static func distance(_ name: String, a: PoseTarget, b: PoseTarget) -> Self {
        Self(name: name, kind: .distance, a: a, b: b)
    }

    public static func angleBetween(_ name: String, a: PoseTarget, b: PoseTarget,
                                    axisA: V3? = nil, axisB: V3? = nil, orientation: Bool? = nil) -> Self {
        Self(name: name, kind: .angleBetween, a: a, b: b, axisA: axisA, axisB: axisB, orientation: orientation)
    }

    public static func isValidIdentifier(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 64 else { return false }
        var scalars = name.unicodeScalars.makeIterator()
        guard let first = scalars.next() else { return false }
        let isStart = (first >= "a" && first <= "z") || (first >= "A" && first <= "Z") || first == "_"
        guard isStart else { return false }
        while let s = scalars.next() {
            let ok = (s >= "a" && s <= "z") || (s >= "A" && s <= "Z") || (s >= "0" && s <= "9") || s == "_"
            if !ok { return false }
        }
        return true
    }

    func referencesEntity(_ ids: Set<String>) -> Bool {
        if let id = target?.entityID, ids.contains(id) { return true }
        if let entity, ids.contains(entity) { return true }
        if let id = a?.entity, ids.contains(id) { return true }
        if let id = b?.entity, ids.contains(id) { return true }
        return false
    }
}

/// Computes one presented scalar channel or shape-key weight from scene variables
/// via a deterministic expression and/or an existing Meridian `Curve`.
/// Drivers evaluate in topological order after property tracks and pose stacks,
/// and before final mesh skinning and shape-key deformation. They never mutate
/// authored rest state or physics colliders.
public struct PropertyDriver: Codable, Equatable, Sendable {
    public static let maximumPerScene = 2048
    public static let maximumNameLength = 160
    public static let maximumVariables = 16

    public var name: String
    /// Default true when omitted. Disabled drivers are skipped during evaluation.
    public var enabled: Bool?
    public var target: DriverTarget
    public var variables: [DriverVariable]
    /// Safe recursive-descent math expression (max 1,024 chars, max AST depth 32).
    public var expression: String?
    /// Optional 1D lookup mapping the expression result (or the sole variable when
    /// `expression == nil`) to the output using `Curve` interpolation and extrapolation.
    public var curve: Curve?
    /// Optional inclusive output clamp bounds (`clampMin <= clampMax`).
    public var clampMin: Double?
    public var clampMax: Double?

    public init(name: String, enabled: Bool? = nil, target: DriverTarget, variables: [DriverVariable],
                expression: String? = nil, curve: Curve? = nil, clampMin: Double? = nil, clampMax: Double? = nil) {
        self.name = name
        self.enabled = enabled
        self.target = target
        self.variables = variables
        self.expression = expression
        self.curve = curve
        self.clampMin = clampMin
        self.clampMax = clampMax
    }

    public var isEnabled: Bool { enabled != false }

    public func references(anyOf ids: Set<String>) -> Bool {
        if let id = target.entityID, ids.contains(id) { return true }
        return variables.contains { $0.referencesEntity(ids) }
    }
}

/// Result of evaluating a single `PropertyDriver` for inspection or Studio readouts.
public struct DriverEvaluation: Codable, Equatable, Sendable {
    public let name: String
    public let enabled: Bool
    public let target: DriverTarget
    public let variables: [String: Double]
    public let value: Double

    public init(name: String, enabled: Bool, target: DriverTarget, variables: [String: Double], value: Double) {
        self.name = name
        self.enabled = enabled
        self.target = target
        self.variables = variables
        self.value = value
    }
}
