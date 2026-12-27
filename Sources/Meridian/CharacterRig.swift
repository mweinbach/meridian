import Foundation

/// The order is also the solve order. Move the body before planting hands and feet.
public enum CharacterPart: String, Codable, CaseIterable, Sendable, Hashable {
    case hips, spine, chest, head, leftArm, rightArm, leftLeg, rightLeg

    public var label: String {
        switch self {
        case .hips: "Hips"
        case .spine: "Spine"
        case .chest: "Chest"
        case .head: "Head"
        case .leftArm: "Left arm"
        case .rightArm: "Right arm"
        case .leftLeg: "Left leg"
        case .rightLeg: "Right leg"
        }
    }

    public var roles: [String] {
        switch self {
        case .leftArm, .rightArm: ["Upper arm", "Elbow", "Wrist"]
        case .leftLeg, .rightLeg: ["Thigh", "Knee", "Foot"]
        default: [label]
        }
    }

    public var isLimb: Bool { roles.count == 3 }

    var aliases: [String] {
        switch self {
        case .leftArm: ["larm", "lforearm", "lhand"]
        case .rightArm: ["rarm", "rforearm", "rhand"]
        case .leftLeg: ["lthigh", "lshin", "lfoot"]
        case .rightLeg: ["rthigh", "rshin", "rfoot"]
        default: [rawValue]
        }
    }
}

public enum CharacterMode: String, Codable, Sendable { case fk, ik }

/// Position, bend hint and tip orientation in the actor's model frame.
public struct CharacterGoal: Codable, Hashable, Sendable {
    public var target, pole: V3
    public var rotation: V4

    public var angles: [Double] { TrackRotation(rotation).angles }
}

/// Preserve the complete local basis, including any shear from solving under
/// scaled parents. These are control keys, never new joints or inverse binds.
struct ControlLocal: Codable, Hashable, Sendable {
    let x, y, z, t: V3

    init(_ frame: GLTFAffine) {
        x = frame.x
        y = frame.y
        z = frame.z
        t = frame.t
    }

    var frame: GLTFAffine { GLTFAffine(x: x, y: y, z: z, t: t) }
}

public struct CharacterKey: Codable, Hashable, Sendable {
    public let tick: Int
    public internal(set) var goal: CharacterGoal?
    var local: [ControlLocal]

    public var mode: CharacterMode { goal == nil ? .fk : .ik }
}

public struct CharacterGroup: Codable, Equatable, Sendable {
    public let part: CharacterPart
    /// One FK controller or a two-bone chain ordered top, bend, tip.
    public var joints: [String]
    public var visible, selectable: Bool
    public internal(set) var keys: [CharacterKey]

    public init(_ part: CharacterPart, joints: [String], visible: Bool = true, selectable: Bool = true) {
        self.part = part
        self.joints = joints
        self.visible = visible
        self.selectable = selectable
        self.keys = []
    }

    public var controller: String { part.isLimb ? part.label + " · " + part.roles[2] : part.label }
    public var poleName: String? { part.isLimb ? part.label + " · " + part.roles[1] + " pole" : nil }
    public var canPick: Bool { visible && selectable }
}

public struct CharacterRig: Codable, Equatable, Sendable {
    public var groups: [CharacterGroup]

    public init(groups: [CharacterGroup]) { self.groups = groups }

    public func group(_ part: CharacterPart) -> CharacterGroup? { groups.first { $0.part == part } }
    public func group(containing joint: String) -> CharacterGroup? { groups.first { $0.joints.contains(joint) } }

    func validate(on rig: GLTFRig, span: ClosedRange<Double>) throws {
        guard !groups.isEmpty else { throw TrackError("Map at least one control group") }
        let order = CharacterPart.allCases
        guard groups.count <= order.count, groups.map(\.part) == order.filter({ group($0) != nil }) else {
            throw TrackError("Each group may occur once, in body-before-limb order")
        }
        var used = Set<String>()
        for group in groups {
            let part = group.part
            guard group.joints.count == part.roles.count else {
                throw TrackError("\(part.label) needs \(part.roles.joined(separator: ", ")) in that order")
            }
            for name in group.joints {
                guard rig.byName[name] != nil else { throw TrackError("\(part.label) names missing joint '\(name)'") }
                guard used.insert(name).inserted else { throw TrackError("Two controls use joint '\(name)'") }
            }
            let names = group.joints
            if part.isLimb {
                guard let chain = LimbChain(rig, root: names[0], joint: names[1], end: names[2]) else {
                    throw TrackError("\(part.label) needs two nonzero bones on one chain, ordered root to tip")
                }
                var node = chain.end
                while node >= 0 {
                    guard (try? rig.links[node].world.linearInverse()) != nil else {
                        throw TrackError("\(part.label) has a singular rest frame at \(rig.links[node].name ?? "helper node")")
                    }
                    node = rig.links[node].parent
                }
            }
            guard group.keys.count <= Int(PoseClip.maximumTicks) + 1 else {
                throw TrackError("Too many \(part.label) control keys")
            }
            var last = -1
            for key in group.keys {
                guard key.tick > last, span.contains(Double(key.tick)), key.local.count == names.count else {
                    throw TrackError("\(part.label) needs one local frame per joint and increasing nonnegative key ticks on the owner's clock")
                }
                last = key.tick
                for pose in key.local {
                    guard pose.t.validControlPoint, pose.x.validControlPoint, pose.y.validControlPoint,
                          pose.z.validControlPoint, (try? pose.frame.linearInverse()) != nil else {
                        throw TrackError("Invalid \(part.label) control transform at \(key.tick)")
                    }
                }
                if let goal = key.goal {
                    let q = TrackRotation(goal.rotation)
                    guard part.isLimb, goal.target.validControlPoint, goal.pole.validControlPoint, abs(q.dot(q) - 1) < 1e-4 else {
                        throw TrackError("Invalid \(part.label) IK target, pole or rotation at \(key.tick)")
                    }
                }
            }
        }
    }
}

private extension V3 {
    var validControlPoint: Bool { (0..<3).allSatisfy { abs(self[$0]) <= 1e9 } }
}

extension Game {
    /// Reuse the retargeter's aliases, including its refusal to guess ambiguous names.
    /// Empty slots stay empty for manual assignment. Never install a partial limb.
    public func suggestCharacterRig(on id: String) throws -> [CharacterGroup] {
        guard let mesh = entities[id]?.mesh, let rig = assets.models[mesh]?.scene?.rig else {
            throw TrackError("\(id) needs a skinned model")
        }
        return CharacterPart.allCases.map { part in
            let names = part.aliases.map { alias -> String in
                if alias == "chest", let i = rig.byAlias["upperchest"], i >= 0 {
                    return rig.links[i].name ?? ""
                }
                guard let i = rig.byAlias[alias], i >= 0 else { return "" }
                return rig.links[i].name ?? ""
            }
            return CharacterGroup(part, joints: names)
        }
    }

    public func characterRig(on id: String, sequence: String? = nil) throws -> CharacterRig? {
        guard let entity = entities[id] else { throw TrackError("No actor named '\(id)'") }
        guard let sequence else { return entity.poseStack?.controlRig }
        guard let shot = cutscenes[sequence] else { throw TrackError("No sequence named '\(sequence)'") }
        return shot.poses?[id]?.controlRig
    }

    /// Reconfiguring the picker keeps every existing key. A keyed chain must be
    /// cleared explicitly before it can drive another set of bones.
    @discardableResult
    public func configureCharacterRig(on id: String, sequence: String? = nil, groups: [CharacterGroup]) throws -> CharacterRig {
        let existing = try characterRig(on: id, sequence: sequence)
        var proposed = CharacterRig(groups: groups)
        guard proposed.groups.count <= CharacterPart.allCases.count else {
            throw TrackError("A character can have at most one group per body part")
        }
        for group in existing?.groups ?? [] where !group.keys.isEmpty {
            guard let index = proposed.groups.firstIndex(where: { $0.part == group.part }), proposed.groups[index].joints == group.joints else {
                throw TrackError("Clear \(group.part.label) keys before changing its mapping")
            }
            proposed.groups[index].keys = group.keys
        }
        let order = CharacterPart.allCases
        proposed.groups.sort { order.firstIndex(of: $0.part)! < order.firstIndex(of: $1.part)! }
        try storeCharacterRig(proposed, on: id, sequence: sequence)
        return proposed
    }

    func storeCharacterRig(_ controls: CharacterRig?, on id: String, sequence: String?) throws {
        if let sequence {
            var stack = cutscenes[sequence]?.poses?[id] ?? PoseStack()
            stack.controlRig = controls
            try setPoseStack(stack, on: id, in: sequence)
        } else {
            var stack = entities[id]?.poseStack ?? PoseStack()
            stack.controlRig = controls
            try setPoseStack(stack, on: id)
        }
    }

    public func removeCharacterRig(on id: String, sequence: String? = nil) throws {
        try storeCharacterRig(nil, on: id, sequence: sequence)
    }
}
