import Foundation
import Meridian

extension Catalog {
    static let poseClip = Operation("An editable skeletal clip. Curves are offsets from rest; keys lie in 0...duration.",
                                    required: ["model", "duration", "joints"], [
        "model": "skinned model asset key", "duration": "ticks, 1...216000", "loop": "default true; false holds the last frame",
        "joints": "array of jointCurves", "morphs": "array of morphCurve", "rootMotion": "optional rootMotion"
    ])
    static let jointCurves = Operation("Curves for one joint. Omitted channels stay at rest.", required: ["joint"], [
        "joint": "rig joint name", "rotation": "3 curves: yaw, pitch, roll radians in the joint's axes, sharing key ticks",
        "translation": "3 curves: meters added to the rest offset in the parent's space", "scale": "3 curves multiplying rest scale"
    ])
    static let morphCurve = Operation("One morph target weight.", required: ["node", "target", "curve"], [
        "node": "glTF mesh node name", "target": "morph target index", "curve": "weight curve, -100...100"
    ])
    static let rootMotion = Operation("Horizontal travel of a root joint.", required: ["joint", "mode"], [
        "joint": "joint with translation curves", "mode": "inPlace | accumulate"
    ])
    static let poseStack = Operation("Layers, joint keys and constraints, applied in that order after the clip.", [
        "layers": "array of poseLayer", "joints": "array of jointTrack", "constraints": "array of poseConstraint",
        "bake": "legacy single poseBake", "bakes": "array of named poseBake takes, mutually exclusive with bake", "controlRig": "optional character rig with its keyed controls"
    ])
    static let poseBake = Operation("Solved keys that take over from the joint constraints in a closed range.", required: ["from", "to", "joints"], [
        "from": "first owner tick", "to": "last owner tick", "joints": "unweighted override joint tracks",
        "name": "unique take name", "muted": "skip the take while retaining its keys"
    ])
    static let poseLayer = Operation("A clip blended over the motion below.", required: ["clip"], [
        "clip": "clip name on the actor's model", "blend": "override (default) | additive", "mask": "optional poseMask",
        "weight": "0...1 curve on the owner's clock", "start": "source time origin on the owner clock, default inTick or 0",
        "speed": "-16...16, default 1", "offset": "seconds added to clip time", "loop": "default true unless disabled on the clip",
        "inTick": "first active owner tick, paired with outTick; omit both to play at all times",
        "outTick": "last active owner tick, greater than inTick",
        "trimFrom": "first source tick, default 0", "trimTo": "last source tick, default clip duration",
        "blendIn": "fade up from zero over this many owner ticks", "blendOut": "fade down to zero over this many owner ticks",
        "muted": "skip this layer without removing it", "endExclusive": "right half owns the exact split tick",
        "fadeFrom": "original fade start after splitting", "fadeTo": "original fade end after splitting"
    ])
    static let poseMask = Operation("Joints a layer affects.", [
        "include": "subtree root joints, default every joint", "exclude": "subtree root joints to leave out",
        "weights": "object of joint name to 0...1 factor"
    ])
    static let jointTrack = Operation("FK keys for one joint as offsets from rest.", required: ["joint"], [
        "joint": "rig joint name", "blend": "override (default) | additive",
        "rotation": "3 curves of yaw, pitch, roll", "translation": "3 curves in meters", "scale": "3 factor curves",
        "weight": "0...1 influence curve"
    ])
    static let constraintTransform = Operation("Rigid-plus-scale inverse offset for childOf constraints.", [
        "offset": "[x,y,z] meters in the parent's frame",
        "turn": "[yaw,pitch,roll] radians in the parent's frame",
        "scale": "[x,y,z] scale factors in the parent's frame"
    ])
    static let poseConstraint = Operation("Runs after FK in authored order.", required: ["kind"], [
        "kind": "chain | aim | copyTransform | limitRotation | childOf | copyScale | limitLocation | limitScale | floor | followPath | splineIK | stretchTo | dampedTrack | limitDistance | copyLocation | copyRotation",
        "joint": "tip or constrained joint; omit to move the whole entity (copyTransform, childOf, copyScale, limitLocation, limitScale, floor, followPath, copyLocation, copyRotation, limitDistance, dampedTrack, stretchTo)",
        "root": "chain root joint, an ancestor within 32 links", "target": "poseTarget", "pole": "poseTarget the chain bends towards",
        "axis": "aim/followPath axis vector or floor normal ([x,y,z], or +X/-X/+Y/-Y/+Z/-Z; default +Y for floor)",
        "up": "up axis kept towards world up", "position": "copy/childOf position, default true",
        "rotation": "copy/childOf rotation, default true", "scale": "childOf scale, default true",
        "limits": "array of jointLimit", "iterations": "chain passes 1...64, default 16",
        "influence": "0...1 curve on the owner's clock",
        "inverse": "saved constraintTransform offset for childOf (parentWorld⁻¹ * childWorld)",
        "axes": "[x,y,z] booleans for copyScale, default [true,true,true]",
        "min": "[x,y,z] lower bounds for limitLocation or limitScale (> 0 for scale)",
        "max": "[x,y,z] upper bounds for limitLocation or limitScale (> 0 for scale)",
        "floorOffset": "signed distance offset along the floor normal, default 0",
        "curve": "curve shape asset name for followPath or splineIK",
        "offset": "keyable normalized arc-length curve for followPath (0...1, or any finite when loop is true)",
        "followCurve": "orient along the spline tangent for followPath, default true",
        "loop": "wrap followPath offset modulo 1 when true, default false",
        "useX": "enable X axis for copyLocation/copyRotation, default true",
        "useY": "enable Y axis for copyLocation/copyRotation, default true",
        "useZ": "enable Z axis for copyLocation/copyRotation, default true",
        "invertX": "negate copied X axis for copyLocation/copyRotation, default false",
        "invertY": "negate copied Y axis for copyLocation/copyRotation, default false",
        "invertZ": "negate copied Z axis for copyLocation/copyRotation, default false",
        "useOffset": "add copied translation or rotation onto owner's current transform (copyLocation/copyRotation), default false",
        "ownerSpace": "world | local evaluation space for copyLocation/copyRotation owner, default world",
        "targetSpace": "world | local evaluation space for copyLocation/copyRotation target, default world",
        "distance": "distance threshold in meters (>= 0) for limitDistance",
        "limitMode": "inside | outside | onSurface clamping mode for limitDistance, default inside",
        "trackAxis": "cardinal track axis (+X | -X | +Y | -Y | +Z | -Z) for dampedTrack, default +Y",
        "restLength": "rest length in meters (> 0) for stretchTo; auto-computed from rest pose when omitted",
        "volumeMode": "none | xz | x | z volume preservation mode for stretchTo, default xz",
        "volumeVariation": "volume preservation exponent (>= 0, default 1) for stretchTo",
        "bulgeMin": "optional minimum bulge scale factor (> 0) for stretchTo",
        "bulgeMax": "optional maximum bulge scale factor (> 0, >= bulgeMin) for stretchTo",
        "chainLength": "number of joints (1...64, default 1) ending at joint for splineIK",
        "evenDivisions": "distribute splineIK joints evenly along arc length when true, default false",
        "yScaleMode": "none | fitCurve | boneOriginal bone Y scaling mode for splineIK, default fitCurve"
    ])
    static let poseTarget = Operation("What a constraint follows.", [
        "entity": "entity ID", "joint": "joint of that entity, or of the actor itself without entity",
        "camera": "true for the presented camera", "offset": "[x,y,z] meters in the target's axes, or a world point alone",
        "turn": "[yaw,pitch,roll] radians in the target's frame"
    ])
    static let jointLimit = Operation("Yaw, pitch and roll bounds from rest in radians.", required: ["joint", "min", "max"], [
        "joint": "rig joint name", "min": "[yaw,pitch,roll] ≥ -2π", "max": "[yaw,pitch,roll] ≤ 2π"
    ])
    static let poseTolerance = Operation("Key reduction bounds, each 0...1.", [
        "rotation": "radians, default 0.002", "translation": "meters, default 0.0005", "scale": "ratio, default 0.001",
        "weight": "morph weight, default 0.001"
    ])
    private static let controlFields = [
        "part": "hips, spine, chest, head, leftArm, rightArm, leftLeg or rightLeg",
        "joints": "one torso joint or three limb joints from top to tip",
        "visible": "show the group", "selectable": "allow selection"
    ]
    private static let owner: [String: String] = [
        "entity": "actor entity ID", "sequence": "cutscene whose clock to use; default the world clock"
    ]
    static let poseCommands: [String: Operation] = [
        "importBVH": Operation("Preview BVH bone matches or bake body motion into a new editable pose clip. Give path or bvh.",
                               required: ["model"], [
            "model": "target skinned model asset key", "path": "project or workspace .bvh path", "bvh": "inline BVH text",
            "name": "new authored clip name, required to bake", "preview": "true to report the mapping without changing the scene",
            "bones": "BVH name to target joint overrides", "ignore": "source names to skip during matching",
            "metersPerUnit": "meters per BVH unit, default 0.01", "handedness": "right (default) | left (reflect Z)",
            "up": "y (default) | z", "rest": "offsets (default) | firstFrame",
            "root": "travel (default) | inPlace | accumulate", "smoothing": "bounded jitter filter, 0 (default) to 1",
            "detectContacts": "find low, slow left and right foot intervals, default false",
            "locks": "array of {foot,from,through} in target names and inclusive 60 Hz ticks; replaces detection on that foot"
        ]),
        "faceMap": Operation("Inspect a character's face targets or replace its reusable control bindings.",
                             required: ["entity"], [
            "entity": "skinned actor ID", "bindings": "array of faceBinding, [] clears, omit to inspect"
        ]),
        "faceTake": Operation("Bake timed face cues and capture samples into editable curves of an existing poseClip.",
                              required: ["entity", "clip"], [
            "entity": "actor with a faceMap", "clip": "authored clip on the actor's model",
            "take": "inline faceTake document", "path": "or a project-relative .json faceTake file",
            "envelope": "or a dialogue audio key for a jawOpen level preview (no phoneme recognition)",
            "offset": "override offset in signed 60 Hz ticks", "strength": "override take gain, 0...2",
            "blend": "override crossfade half-width, 0...30 ticks", "smoothing": "override smoothing radius, 0...12 ticks",
            "preview": "true returns the proposed editable clip and diagnostics without storing it"
        ]),
        "propHandoff": Operation("Compile or retime table → giver → receiver → dynamics at 60 Hz. Retiming keeps captured wrists. Use joints to list targets.",
                                 required: ["sequence", "prop", "giver", "receiver", "pickUp", "handOff", "letGo"], [
            "sequence": "existing sequence", "prop": "unparented dynamic rigid body",
            "giver": "handGrip for the first character", "receiver": "handGrip for the second character",
            "pickUp": "contactWindow for the giver's pickup", "handOff": "contactWindow for the transfer between hands",
            "letGo": "contactWindow ending keyed ownership at its central tick",
            "meeting": "optional world position [x,y,z] of the prop at transfer, default follow the giver",
            "recapture": "true to replace remembered contact poses with current animation, default false"
        ]),
        "removePropHandoff": Operation("Remove a handoff and its generated keys or keep the keys as independent animation.",
                                       required: ["sequence", "prop"], [
            "sequence": "existing sequence", "prop": "prop entity", "keepKeys": "detach the source and keep curves and constraints, default false"
        ]),
        "controlRig": Operation("Inspect, suggest, configure or remove character controls. Setup without groups maps complete suggestions.",
                                required: ["entity"], owner.merging([
            "action": "inspect (default) | suggest | setup | remove", "groups": "explicit control maps for setup",
            "tick": "sample inspect on this owner tick, default 0"
        ]) { a, _ in a }),
        "controlKey": Operation("Match this limb to IK or FK at a tick. Optional edits move the matched control.",
                                required: ["entity", "part", "mode", "tick"], owner.merging([
            "part": "mapped character group", "mode": "ik | fk", "tick": "whole owner tick",
            "target": "model-space wrist or foot [x,y,z]", "pole": "model-space elbow or knee hint [x,y,z]",
            "joint": "FK joint in the group, optional for torso controls",
            "rotation": "[yaw,pitch,roll] radians, IK tip in model space or FK offset from rest",
            "translation": "FK [x,y,z] from rest, parent frame"
        ]) { a, _ in a }),
        "removeControlKey": Operation("Delete a control key, revealing the previous mode or source pose.",
                                      required: ["entity", "part", "tick"], owner.merging([
            "part": "mapped character group", "tick": "whole owner tick"
        ]) { a, _ in a }),
        "poseClip": Operation("Get, set or remove (clip: null) an authored clip. It plays anywhere a model clip name does.",
                              required: ["name"], ["name": "clip name, unique among the model's clips", "clip": "poseClip or null"]),
        "poseStack": Operation("Get, set or clear (stack: null) an actor's layers, joint keys and constraints.",
                               required: ["entity"], owner.merging(["stack": "poseStack or null"]) { a, _ in a }),
        "jointKey": Operation("Key or delete one joint's offsets at a tick in a clip, or in an actor's joint tracks.",
                              required: ["joint", "tick"], owner.merging([
            "clip": "authored clip to key instead of an actor", "joint": "rig joint name", "tick": "clip or owner tick ≥ 0",
            "take": "require this active take to own the joint and tick",
            "rotation": "[yaw,pitch,roll] radians from rest", "translation": "[x,y,z] meters from rest", "scale": "[x,y,z] factors",
            "interpolation": "constant | linear | bezier (default)", "delete": "remove keys at this tick from the given channels or all"
        ]) { a, _ in a }),
        "joints": Operation("List rig joints with parents and rest, local, model and world transforms as presented.", owner.merging([
            "model": "list a model's joint names instead of an actor's pose", "tick": "sequence or world tick, default now"
        ]) { a, _ in a }),
        "capturePose": Operation("Return the presented pose as offsets from rest, and optionally key it.", required: ["entity"], owner.merging([
            "tick": "sequence or world tick, default now", "joints": "joint names, default every joint off rest",
            "mirror": "swap left and right first", "into": "clip:<name> | world | sequence:<name> to key the pose",
            "at": "key tick, default tick or 0", "interpolation": "constant | linear | bezier (default)"
        ]) { a, _ in a }),
        "convertClip": Operation("Sample a model clip at 60 Hz into an editable clip with error-bounded key reduction.",
                                 required: ["model", "clip", "name"], [
            "model": "skinned model asset key", "clip": "clip to convert", "name": "new authored clip name", "tolerance": "poseTolerance"
        ]),
        "bakePose": Operation("Bake joint constraints to editable keys in an inclusive range. Keeps all original tracks and constraints.", required: ["entity"], owner.merging([
            "from": "first tick, default 0", "to": "last tick, default the sequence end or the current world tick", "tolerance": "poseTolerance",
            "name": "unique take name", "joints": "exact joints to own, default all constrained joints",
            "replace": "re-solve one named take from live motion, reusing omitted range and joint selection"
        ]) { a, _ in a }),
        "poseTake": Operation("Select a take by name and return its keys. Optionally mute or unmute it.", required: ["entity", "name"], owner.merging([
            "name": "take name", "muted": "true to resume live motion, false to play the take"
        ]) { a, _ in a }),
        "removePoseBake": Operation("Remove one take and resume its original motion.", required: ["entity"],
                                    owner.merging(["name": "required when the stack has several takes"]) { a, _ in a }),
        "editPoseStrip": Operation("Edit one action lane without changing its source clip. Returns the updated layers.", required: ["entity", "index", "action"], owner.merging([
            "index": "zero-based source layer", "action": "split | trim | reuse | move | blend | remove",
            "tick": "cut, new in tick, or placement tick", "through": "last owner tick for trim",
            "lane": "zero-based destination lane, or later override lane for blend", "ticks": "positive blend duration"
        ]) { a, _ in a }),
        "setConstraintInverse": Operation("Compute and store the exact inverse transform on a childOf constraint at a tick so enabling it causes zero pop.",
                                          required: ["entity", "index"], owner.merging([
            "index": "0-based constraint index in the pose stack",
            "tick": "sequence or world tick, default now",
            "keyInfluence": "default false; when true, keys influence on tick-1 (hold prior) and tick (1) with constant interpolation"
        ]) { a, _ in a }),
        "switchSpace": Operation("Switch the active childOf parent on an entity or joint at a tick with zero pop, optionally keying competing influences on tick-1 and tick.",
                                 required: ["entity"], owner.merging([
            "index": "0-based childOf constraint index to activate, or null to disable all childOf constraints on the joint/entity",
            "joint": "optional joint name (used when index is null to select which joint's childOf constraints to disable)",
            "tick": "sequence or world tick, default now",
            "keyInfluence": "default true; key competing childOf influences on tick-1 and tick with constant interpolation"
        ]) { a, _ in a }),
        "mirrorClip": Operation("Store a left/right mirror of an authored clip.", required: ["clip", "name"], [
            "clip": "authored clip", "name": "new clip name"
        ]),
        "editClip": Operation("Trim, then retime, then loop-match an authored clip.", required: ["clip"], [
            "clip": "authored clip", "name": "store under a new name, default replace", "trimFrom": "first kept tick",
            "trimTo": "last kept tick", "retime": "duration factor, e.g. 2 plays half as fast",
            "loopMatch": "ticks over which the end eases into the start; 0 snaps", "loop": "set the loop flag"
        ]),
        "exportAnimatedModel": Operation("Write a skinned model with its authored clips as a GLB for Blender.", required: ["model"], [
            "model": "model asset key", "path": "default @models/<model>-animated.glb", "clips": "authored clip names, default all",
            "overwrite": "replace an existing file with different contents"
        ])
    ]

    /// Nested object schemas, for MCP and for checking unknown fields.
    static let poseSchemas: [String: Operation] = [
        "bvhLock": Operation("Plant an ankle in model space.", required: ["foot", "from", "through"], [
            "foot": "target foot joint", "from": "landing tick", "through": "last planted tick"
        ]),
        "faceBinding": faceBinding, "faceTake": faceDocument, "faceCue": faceCue, "faceSample": faceSample,
        "handGrip": Operation("Wrist goal on the prop.", required: ["actor", "joint"], [
            "actor": "skinned actor ID", "joint": "wrist or control joint",
            "root": "optional ancestor for chain IK, omit for a translatable control",
            "offset": "wrist pivot [x,y,z] in meters along the prop's axes, default zero"
        ]),
        "contactWindow": Operation("Non-overlapping approach, contact and withdrawal in ticks.",
                                   required: ["tick", "lead", "trail"], [
            "tick": "contact tick", "lead": "positive approach ticks", "trail": "positive withdrawal ticks"
        ]),
        "actorControls": Operation("Character control rig.", required: ["groups"], ["groups": "array of controlGroup"]),
        "controlMap": Operation("Controller mapping.", required: ["part", "joints"], controlFields),
        "controlGroup": Operation("A saved control group.", required: ["part", "joints", "visible", "selectable", "keys"],
                                  controlFields.merging(["keys": "array of controlFrame"]) { a, _ in a }),
        "controlFrame": Operation("Matched key.", required: ["tick", "local"], [
            "tick": "owner tick", "local": "local bases in joint order", "goal": "IK control, absent for FK"
        ]),
        "controlLocal": Operation("Local affine basis.", required: ["x", "y", "z", "t"], [
            "x": "first column", "y": "second column", "z": "third column", "t": "translation"
        ]),
        "controlGoal": Operation("IK goal.", required: ["target", "pole", "rotation"], [
            "target": "model point", "pole": "model point", "rotation": "model quaternion [x,y,z,w]"
        ]),
        "poseClip": poseClip, "jointCurves": jointCurves, "morphCurve": morphCurve, "rootMotion": rootMotion,
        "poseStack": poseStack, "poseBake": poseBake, "poseLayer": poseLayer, "poseMask": poseMask, "jointTrack": jointTrack,
        "poseConstraint": poseConstraint, "constraintTransform": constraintTransform, "poseTarget": poseTarget,
        "jointLimit": jointLimit, "poseTolerance": poseTolerance
    ]

    /// Reject misspelled fields at any depth before decoding.
    static func checkPose(_ value: JSON, _ schema: String, at path: String) throws {
        let operation = poseSchemas[schema]!
        try operation.decode(value, at: path) { args in
            for name in args.fields.keys.sorted() {
                let item = args.fields[name]!, nested = path + "." + name
                func each(_ child: String) throws {
                    for (i, entry) in try args.array(name).enumerated() { try checkPose(entry, child, at: "\(nested)[\(i)]") }
                }
                switch (schema, name) {
                case ("faceTake", "cues"): try each("faceCue")
                case ("faceTake", "samples"): try each("faceSample")
                case ("poseClip", "joints"): try each("jointCurves")
                case ("poseClip", "morphs"): try each("morphCurve")
                case ("poseClip", "rootMotion"): try checkPose(item, "rootMotion", at: nested)
                case ("poseStack", "layers"): try each("poseLayer")
                case ("poseStack", "bake"): try checkPose(item, "poseBake", at: nested)
                case ("poseStack", "bakes"): try each("poseBake")
                case ("poseStack", "controlRig"): try checkPose(item, "actorControls", at: nested)
                case ("actorControls", "groups"): try each("controlGroup")
                case ("controlGroup", "keys"): try each("controlFrame")
                case ("controlFrame", "local"): try each("controlLocal")
                case ("controlFrame", "goal"): try checkPose(item, "controlGoal", at: nested)
                case ("controlGoal", "rotation"): break
                case ("poseStack", "joints"), ("poseBake", "joints"): try each("jointTrack")
                case ("poseStack", "constraints"): try each("poseConstraint")
                case ("poseLayer", "mask"): try checkPose(item, "poseMask", at: nested)
                case ("poseConstraint", "target"), ("poseConstraint", "pole"): try checkPose(item, "poseTarget", at: nested)
                case ("poseConstraint", "inverse"): try checkPose(item, "constraintTransform", at: nested)
                case ("poseConstraint", "limits"): try each("jointLimit")
                case ("poseConstraint", "offset"):
                    if case .bool = item,
                       let kind = args.fields["kind"],
                       kind == .string("copyLocation") || kind == .string("copyRotation") {
                        break
                    }
                    _ = try decodeChannels(.array([item]), at: nested)
                case (_, "rotation") where schema != "poseConstraint" && schema != "poseTolerance",
                     (_, "translation") where schema != "poseTolerance",
                     (_, "scale") where schema != "poseTolerance" && schema != "poseConstraint" && schema != "constraintTransform":
                    _ = try decodeChannels(item, at: nested)
                case (_, "weight") where schema != "poseTolerance", (_, "influence"),
                     (_, "curve") where schema != "poseConstraint":
                    _ = try decodeChannels(.array([item]), at: nested)
                default: break
                }
            }
        }
    }

    static func decodePose<T: Decodable>(_ value: JSON, _ schema: String, at path: String) throws -> T {
        try checkPose(value, schema, at: path)
        do { return try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value)) }
        catch { throw Fault("Invalid \(path): \(error)") }
    }
}

struct ClipSummary: Encodable {
    let name: String
    let duration: Double
    let joints: Int
    let keys: Int
    let morphs: Int

    init(_ name: String, _ clip: PoseClip) {
        self.name = name
        duration = clip.duration
        joints = clip.joints.count
        keys = clip.joints.reduce(0) { $0 + $1.channelKeyCount }
        morphs = clip.morphs?.count ?? 0
    }
}

extension JointCurves {
    var channelKeyCount: Int { [rotation, translation, scale].compactMap { $0?.first?.keys.count }.reduce(0, +) }
}
