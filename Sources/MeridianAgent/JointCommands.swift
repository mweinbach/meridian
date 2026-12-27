import Foundation
import Meridian

extension Catalog {
    static let jointFrame = Operation("Where a joint sits on one side: a point and axes in that body's own space, or in the world for the side without a body.", [
        "position": "[x,y,z] meters, default the body's origin",
        "rotation": "[x,y,z,w] unit quaternion; its X is the hinge pin, slider rail, twist axis or axle"
    ])
    static let axisLimit = Operation("Range of a limited axis: meters for x, y, z and radians for twist, swingY, swingZ.",
                                     required: ["lower", "upper"], [
        "lower": "≤ upper", "upper": "twist within ±π, a swing within ±1.55, both swings of a cone within ±3.1",
        "restitution": "0...1 of the arriving speed a rigid stop returns", "stiffness": "makes the stop a spring past the range, N/m or N·m/rad",
        "damping": "of that spring; needs stiffness"
    ])
    static let axisMotor = Operation("Drives the axis at a speed with a bounded effort.", required: ["velocity", "maxForce"], [
        "velocity": "m/s or rad/s, within ±1e6", "maxForce": "N or N·m, 0...1e15"
    ])
    static let axisSpring = Operation("Pulls the axis towards a target. Give stiffness and damping, or frequency and dampingRatio.", [
        "target": "meters or radians, default 0", "stiffness": "N/m or N·m/rad", "damping": "N·s/m or N·m·s/rad",
        "frequency": "hertz, 0.01...1e4, relative to the mass the axis moves", "dampingRatio": "0...100, default 1 (critical)",
        "maxForce": "largest force or torque it applies"
    ])
    static let jointAxis = Operation("One of a joint's six axes. Fields given replace the axis's own; null clears one.", [
        "motion": "free | limited | locked. A limit alone makes the axis limited", "limit": "axisLimit or null",
        "motor": "axisMotor or null", "spring": "axisSpring or null",
        "friction": "largest force (N) or torque (N·m) resisting motion, or null"
    ])
    static let linearAxes = Operation("Sliding along B's frame axes.", ["x": "jointAxis", "y": "jointAxis", "z": "jointAxis"])
    static let angularAxes = Operation("Turning: twist about the shared X, swing about B's Y and Z.",
                                       ["twist": "jointAxis", "swingY": "jointAxis", "swingZ": "jointAxis"])
    static let orientationDrive = Operation("Pulls A's frame towards an orientation relative to B's along the shortest arc.",
                                            required: ["spring"], [
        "target": "[x,y,z,w] unit quaternion of A's frame in B's, default aligned", "spring": "axisSpring; its target is unused"
    ])
    static let ragdollBone = Operation("One skeleton joint that becomes a body, joined to the nearest described bone above it.",
                                       required: ["joint"], [
        "joint": "rig joint name", "shape": "capsule | box | sphere, fitted to the skin the bone carries. Omit for a capsule along a bone that runs to one described child and is longer than it is wide, and a box for any other",
        "kind": "coneTwist (default) | hinge | ball | fixed", "twist": "cone-twist: half range about the bone, 0...π rad",
        "swing": "cone-twist: [y,z] half ranges, 0...3.1 rad", "bend": "hinge: [x,y,z] model-space direction the bone folds towards",
        "axis": "hinge: the pin itself in model space, instead of bend", "range": "hinge: [lower, upper] rad including 0, the rest pose",
        "mass": "share of the total; without any shares mass follows volume", "mode": "animated | powered | limp override"
    ])
    static let ragdollDescription = Operation("Which bones become bodies and how they are joined. Bodies are fitted to the skin.",
                                              required: ["bones"], [
        "bones": "array of ragdollBone, 1...256, in any order", "mass": "kilograms shared among the bodies, default 70",
        "friction": "0...10, default 0.8", "restitution": "0...1, default 0",
        "jointFriction": "N·m resisting every free joint axis, which settles a limp body"
    ])

    static let jointCommands: [String: Operation] = [
        "bodyJoint": Operation("Get, make, change or remove a six-axis joint between two bodies, or a body and the world. With kind it is made anew; without kind the fields given change the existing joint, which keeps its loads when only motors, springs or drives move. Read /bodyJoints and /jointStates.", required: ["name"], [
            "name": "joint name, unique among joints, couplings and distance constraints",
            "kind": "ball | hinge | slider | fixed | coneTwist | universal | wheel | sixDOF",
            "a": "collider entity ID", "b": "second collider, or omit to join a to the world",
            "anchor": "world [x,y,z] the joint passes through now; frames are taken from where both bodies stand",
            "axis": "with anchor: world direction of the pin, rail, twist axis or axle, default [1,0,0]",
            "up": "with anchor: world direction of the joint's Y, the travel of a wheel's suspension",
            "frameA": "jointFrame on a, instead of anchor", "frameB": "jointFrame on b or in the world, instead of anchor",
            "linear": "linearAxes overriding the kind's own", "angular": "angularAxes overriding the kind's own",
            "drive": "orientationDrive or null", "breakForce": "N the joint transmits before it comes apart, or null",
            "breakTorque": "N·m before it comes apart, or null", "collideConnected": "let the two joined bodies touch, default false",
            "bond": "bondMaterial for progressive damage on a fixed joint with breakForce or breakTorque. Null restores instantaneous breaking",
            "cutBond": "true to sever this support immediately and retain damage history. Takes only name",
            "resetBond": "true to clear damage and reconnect a failed bond at its current pose. Takes only name",
            "remove": "true to remove the joint"
        ]),
        "coupling": Operation("Get, set or remove a gear or pulley between one axis of each of two six-axis joints. A gear holds qA + ratio·qB constant; a pulley is a cord that keeps qA + ratio·qB ≤ length.", required: ["name"], [
            "name": "coupling name, unique among joints", "kind": "gear (default) | pulley", "a": "first joint", "b": "second joint",
            "axisA": "x | y | z | twist | swingY | swingZ, default twist", "axisB": "likewise, default twist",
            "ratio": "1e-6...1e6 in size, either sign, default 1", "length": "pulley cord length in A's units",
            "remove": "true to remove the coupling"
        ]),
        "jointReport": Operation("Measure six-axis joints and couplings. Includes axes, reactions, strain, bond load, stress, permanent set, fatigue, failure tick and cause. unsupportedFragments lists dynamic fragments with no intact fixed path to an anchor.", [
            "name": "one joint or coupling, default all"
        ]),
        "ragdoll": Operation("Get, build, change or remove an actor's ragdoll. A preset or description fits one hidden body to each bone and joins them; the other fields set how far simulation replaces the clip. Weight 0 plays the clip and carries the bodies; above 0 they simulate, and at 1 the skeleton shows them alone.", required: ["entity"], [
            "entity": "actor with a skinned model, at the root of the scene",
            "preset": "humanoid: hips, spine, neck, head, arms and legs found by joint name",
            "description": "ragdollDescription, instead of preset", "mass": "kilograms for the build, default 70 or the description's",
            "weight": "0...1", "power": "0...1 strength of the drives on powered bones",
            "mode": "animated | powered | limp for bones without their own",
            "modes": "object of rig joint name to animated | powered | limp, or null to follow mode",
            "drive": "axisSpring of a powered bone at full power; default frequency 5, dampingRatio 1",
            "follow": "move the actor under the fallen body while weight is 1, default true",
            "balance": "ragdollBalance patch. {} enables supported balance at positive weight and power with a powered root. Null restores passive simulation",
            "hit": "ragdollHit on an existing ragdoll, delivered once on release. Null cancels a queued hit",
            "sequence": "cutscene whose clock weightKeys and powerKeys use; default the world clock",
            "weightKeys": "curve in ticks replacing weight while set, or null", "powerKeys": "curve replacing power, or null",
            "remove": "true to take the ragdoll apart"
        ]),
        "ragdollPreset": Operation("Return the ragdollDescription a preset gives for a model, to edit and pass to ragdoll.", required: ["model"], [
            "model": "skinned model asset key", "preset": "humanoid (default)", "mass": "kilograms, default 70"
        ])
    ]

    /// Nested object schemas, for MCP and for checking unknown fields.
    static let bondMaterial = Operation("Progressive fixed bond. All fields optional. Fractions use the unweakened force and torque limits.", [
        "endurance": "load fraction below which there is no fatigue, default 0.4",
        "yieldPoint": "load fraction for permanent set, from endurance to below 1, default 0.75",
        "plasticRate": "plastic yield rate per second, 0...60, default 2",
        "fatigueRate": "fatigue rate per second, 0...60, default 0.4",
        "recovery": "stress recovery per second, 0...60, default 3",
        "yieldTravel": "permanent travel at full yield in meters, 0...1, default 0.01",
        "impactEnergy": "local pulse energy at ultimate load in joules, 0.0001...1e15, default 50"
    ])

    static let jointSchemas: [String: Operation] = [
        "ragdollBalance": Operation("Balance and recover using contact impulses and the mass centre. Omitted fields keep their values.", [
            "feet": "one to four ragdoll joint names that can support a stance, default humanoid feet",
            "fallSpeed": "knockdown impulse divided by total mass, 0.2...10 m/s, default 1.6",
            "settleTicks": "quiet ticks on the ground before rising, 1...600, default 24",
            "riseTicks": "minimum get-up time in ticks, 30...600, default 90",
            "recovery": "automatic (default), stayDown to fall and wait, or faceUp or faceDown to direct the get-up"
        ]),
        "ragdollHit": Operation("One world-space impulse to a simulated bone.", required: ["joint", "impulse"], [
            "joint": "ragdoll joint name", "impulse": "[x,y,z] in N·s at the bone centre, adding up to 40 m/s"
        ]),
        "bondMaterial": bondMaterial,
        "jointFrame": jointFrame, "axisLimit": axisLimit, "axisMotor": axisMotor, "axisSpring": axisSpring, "jointAxis": jointAxis,
        "linearAxes": linearAxes, "angularAxes": angularAxes, "orientationDrive": orientationDrive,
        "ragdollBone": ragdollBone, "ragdollDescription": ragdollDescription
    ]

    /// The schema each object-valued field holds, by the schema it sits in.
    static let jointNesting: [String: [String: String]] = [
        "bodyJoint": ["frameA": "jointFrame", "frameB": "jointFrame", "linear": "linearAxes", "angular": "angularAxes",
                      "drive": "orientationDrive", "bond": "bondMaterial"],
        "linearAxes": ["x": "jointAxis", "y": "jointAxis", "z": "jointAxis"],
        "angularAxes": ["twist": "jointAxis", "swingY": "jointAxis", "swingZ": "jointAxis"],
        "jointAxis": ["limit": "axisLimit", "motor": "axisMotor", "spring": "axisSpring"],
        "orientationDrive": ["spring": "axisSpring"],
        "ragdoll": ["description": "ragdollDescription", "drive": "axisSpring", "balance": "ragdollBalance", "hit": "ragdollHit"],
        "ragdollDescription": ["bones": "ragdollBone"]
    ]

    /// Reject misspelled and missing fields at any depth before decoding.
    static func checkJoint(_ fields: [String: JSON], _ schema: String, at path: String) throws {
        for (name, child) in (jointNesting[schema] ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let value = fields[name], value != .null else { continue }
            let nested = path.isEmpty ? name : path + "." + name
            func check(_ item: JSON, at place: String) throws {
                try jointSchemas[child]!.decode(item, at: place) { _ in }
                if case .object(let inner) = item { try checkJoint(inner, child, at: place) }
            }
            if case .array(let items) = value, child == "ragdollBone" {
                for (i, item) in items.enumerated() { try check(item, at: "\(nested)[\(i)]") }
            } else {
                try check(value, at: nested)
            }
        }
    }

    /// Decode a checked value, naming the field a wrong type sits in.
    static func decodeJoint<T: Decodable>(_ value: JSON, at path: String) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value)) }
        catch let error as DecodingError {
            let (context, what): (DecodingError.Context, String)
            switch error {
            case .typeMismatch(_, let c): (context, what) = (c, "has the wrong type")
            case .valueNotFound(_, let c): (context, what) = (c, "is missing")
            case .keyNotFound(let key, let c): (context, what) = (c, "needs \(key.stringValue)")
            case .dataCorrupted(let c): (context, what) = (c, c.debugDescription)
            @unknown default: throw Fault("Invalid \(path)")
            }
            let place = ([path] + context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }).joined(separator: ".")
                .replacingOccurrences(of: ".[", with: "[")
            throw Fault("\(place) \(what)")
        }
    }
}
