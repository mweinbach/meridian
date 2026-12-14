import Foundation

/// What `generateClip` makes for a rigged character. Lengths are meters,
/// angles radians, times 60 Hz ticks unless a field says seconds. Every
/// numeric field has a default scaled to the rig's leg length.
public struct ClipRecipe: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case walk, jog, run, sneak, trot, pace, canter, gallop, tripod, ripple, idle, wave, point, reach, nod, shakeHead, look, sit, stand, secondary, transition
    }

    public enum Mood: String, Codable, Sendable, CaseIterable { case neutral, tired, proud, happy, sad }

    public var kind: Kind
    /// Joint roles to rig joint names: hips, spine, chest, neck, head, and per
    /// side leftThigh, leftShin, leftFoot, leftToe, leftShoulder, leftArm,
    /// leftForearm, leftHand (and right…). Missing roles are found by name.
    public var joints: [String: String]?
    /// Model-space direction the character faces, default from the toes or +Z.
    public var forward: [Double]?
    public var duration: Double?
    public var mood: Mood?

    // Locomotion.
    public var speed, strideLength, cadence, stepHeight, hipSway, bounce, armSwing, elbowBend, lean, crouch: Double?
    public var hipTwist, heelRoll, toeRoll, stance: Double?
    public var rootMotion: Bool?
    /// Walk on two legs (absent or biped), four (quadruped), or whichever the
    /// rig has (auto). Trot, pace, canter and gallop are always four-legged;
    /// tripod and ripple six-legged, and wave too with hexapod (or auto on a
    /// six-legged rig), where it is otherwise the hand gesture.
    public var legs: TravelRecipe.Legs?

    // Idles and gestures.
    public var breathing, weightShift, lookAround: Double?
    public var seed: UInt64?
    public var side: String?
    public var at: [Double]?
    public var count: Double?
    public var amount: Double?

    // Secondary motion and transitions.
    public var clip: String?
    public var chain: [String]?
    public var frequency, dampingRatio, gravity, drag: Double?
    public var to: String?
    public var fromTick, toTick: Double?

    public init(kind: Kind) { self.kind = kind }
}

/// What a generated clip measured on the clip as it plays back.
public struct GeneratedClip: Codable, Equatable, Sendable {
    public var name: String
    public var duration: Double
    public var joints: Int
    public var keys: Int
    public var loop: Bool
    /// Meters per second the character should travel for the feet to stay
    /// planted (locomotion only).
    public var rootSpeed: Double?
    /// Largest drift of a planted foot over its flat stance, in meters per cycle.
    public var footSlide: Double?
    /// Largest joint turn between the first and last frame, in radians.
    public var loopSeam: Double?
    /// Ticks where a knee bent backwards, and where a joint left its skeleton limits.
    public var kneeBackwards: Int?
    public var limitViolations: Int?
    /// For transitions: the tick of the destination clip to continue from.
    public var continueAt: Double?
    /// Roles that were mapped to joints, for checking auto-detection.
    public var roles: [String: String]
}

/// Joints a generator moves, by role.
struct ClipLimbs {
    var hips: Int
    var spine: [Int]
    var neck: Int?
    var head: Int?
    struct Leg { var thigh, shin, foot: Int; var toe: Int? }
    struct Arm { var shoulder: Int?; var arm, forearm, hand: Int }
    var legs: [Leg?]
    var arms: [Arm?]
    var roles: [String: String]

    static let roleAliases: [String: String] = [
        "hips": "hips", "spine": "spine", "chest": "chest", "upperChest": "upperchest", "neck": "neck", "head": "head",
        "leftThigh": "lthigh", "leftShin": "lshin", "leftFoot": "lfoot", "leftToe": "ltoe", "leftShoulder": "lshoulder",
        "leftArm": "larm", "leftForearm": "lforearm", "leftHand": "lhand",
        "rightThigh": "rthigh", "rightShin": "rshin", "rightFoot": "rfoot", "rightToe": "rtoe", "rightShoulder": "rshoulder",
        "rightArm": "rarm", "rightForearm": "rforearm", "rightHand": "rhand"
    ]

    init(_ rig: ClipRig, mapping: [String: String]?) throws {
        var roles: [String: String] = [:]
        var found: [String: Int] = [:]
        for (role, alias) in Self.roleAliases.sorted(by: { $0.key < $1.key }) {
            if let name = mapping?[role] {
                guard let i = rig.byName[name] else { throw TrackError("joints.\(role): no joint named '\(name)'") }
                found[role] = i
            } else if let i = rig.byAlias[alias] {
                found[role] = i
            }
            if let i = found[role] { roles[role] = rig.links[i].name }
        }
        for key in (mapping ?? [:]).keys.sorted() where Self.roleAliases[key] == nil {
            throw TrackError("Unknown joint role '\(key)'. Roles: " + Self.roleAliases.keys.sorted().joined(separator: ", "))
        }
        guard let hips = found["hips"] else {
            throw TrackError("No hips joint found; map it with joints.hips. Joints: " + rig.links.compactMap(\.name).prefix(12).joined(separator: ", "))
        }
        self.hips = hips
        spine = ["spine", "chest", "upperChest"].compactMap { found[$0] }
        neck = found["neck"]
        head = found["head"]
        legs = ["left", "right"].map { side in
            guard let t = found[side + "Thigh"], let s = found[side + "Shin"], let f = found[side + "Foot"] else { return nil }
            return Leg(thigh: t, shin: s, foot: f, toe: found[side + "Toe"])
        }
        arms = ["left", "right"].map { side in
            guard let a = found[side + "Arm"], let f = found[side + "Forearm"], let h = found[side + "Hand"] else { return nil }
            return Arm(shoulder: found[side + "Shoulder"], arm: a, forearm: f, hand: h)
        }
        self.roles = roles
    }
}
