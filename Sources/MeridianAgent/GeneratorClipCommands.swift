import Foundation
import Meridian

extension Catalog {
    static let clipRecipe = Operation("""
        What generateClip makes. Lengths are meters, angles radians, durations 60 Hz ticks. Numeric defaults scale with the \
        rig's leg length. Joints are found by their usual names (Mixamo, Blender .L/.R, Biped); map any role with joints.
        """, required: ["kind"], [
        "kind": "walk | jog | run | sneak (looping cycles); trot | pace | canter | gallop (four-legged looping cycles; walk too with legs quadruped); tripod | ripple (six-legged looping cycles; wave too with legs hexapod); idle (looping); wave | point | reach | nod | shakeHead | look | sit | stand (one-shot gestures); secondary (overlap down a chain of an existing clip); transition (in-between from one clip to another)",
        "joints": "object of role to joint name: hips, spine, chest, upperChest, neck, head, leftThigh, leftShin, leftFoot, leftToe, leftShoulder, leftArm, leftForearm, leftHand, and right… the same",
        "forward": "[x,y,z] model-space facing, default from the toes or +Z",
        "duration": "ticks: idle default 480, gestures 120, sit and stand 90; locomotion is set by cadence",
        "mood": "neutral | tired | proud | happy | sad: adjusts stride, cadence, lean, arm swing, bounce and head; four legs also the tail, step height and paw fold",
        "speed": "locomotion meters per second; sets stride from cadence (or cadence from strideLength); four-legged default the gait's natural speed",
        "strideLength": "meters per step, default 0.75 leg lengths (jog 1.0, run 1.35, sneak 0.5)",
        "cadence": "steps per minute, default 112 (jog 150, run 168, sneak 80); four-legged: cycles per minute, default from the gait and speed",
        "stepHeight": "meters the swing foot lifts, default 0.1 leg lengths", "hipSway": "meters of side-to-side hips, default 0.03 leg lengths",
        "bounce": "meters of hips rise and fall per step, default 0.03 leg lengths", "armSwing": "radians each way, default 0.3 (run 0.8)",
        "elbowBend": "radians, default 0.25 (run 1.5)", "lean": "forward lean in radians, default 0.04 (run 0.2, sneak 0.3)",
        "crouch": "meters the hips sit lower, default 0.03 leg lengths (sneak 0.16)", "hipTwist": "pelvis yaw each way, radians",
        "heelRoll": "toes-up angle at heel strike, radians", "toeRoll": "heel-up angle at toe off, radians",
        "stance": "share of the cycle each foot is planted, default 0.62 (run 0.36)",
        "legs": "walk: biped (default) | quadruped | auto (four legs when forelegs reach the ground); wave: hexapod (the six-legged gait) or auto (six legs when the rig has them), otherwise the gesture; trot, pace, canter and gallop are four-legged, tripod and ripple six-legged",
        "rootMotion": "true to move the hips forward and set accumulate root motion; default false, in place: move the entity at rootSpeed",
        "breathing": "idle: chest pitch in radians, default 0.035", "weightShift": "idle: hips shift in leg lengths, default 0.04",
        "lookAround": "idle: head turn in radians, default 0.45", "seed": "idle: integer seed for the look-around and blinks",
        "side": "wave, point, reach: left | right (default)", "at": "point, reach, look: [x,y,z] in the model's space",
        "count": "wave, nod, shakeHead: repeats, default 3 for wave and 2 otherwise",
        "amount": "wave: forearm swing; nod, shakeHead, look: head angle; sit: hips drop in meters",
        "clip": "secondary, transition: the source clip on this model",
        "chain": "secondary: joint names from the root of the chain to its tip, such as a tail",
        "frequency": "secondary: spring frequency in Hz, default 2.5", "dampingRatio": "secondary: default 0.4",
        "gravity": "secondary: droop in m/s², default 0", "drag": "secondary: 0...1 extra lag, default 0.3",
        "to": "transition: destination clip", "fromTick": "transition: tick of the source clip where the transition starts, default 0",
        "toTick": "transition: tick of the destination to land on; default the tick whose feet best match"
    ])
    static let generatorClipCommands: [String: Operation] = [
        "generateClip": Operation("""
            Make a pose clip for a rigged model from a recipe: walk, jog, run and sneak cycles with planted feet, four-legged \
            trot, pace, canter and gallop and six-legged tripod, ripple and wave cycles, idles, gestures, \
            secondary overlap and transitions. The clip is an ordinary authored clip (poseClip, editClip, mirrorClip, export). Returns \
            the root speed to move the character at and measurements: foot slide, loop seam, backward knees and limit violations.
            """, required: ["model", "name", "recipe"], [
            "model": "skinned model asset key", "name": "new or replaced clip name", "recipe": "clipRecipe",
            "tolerance": "poseTolerance for key reduction"
        ])
    ]
}

extension AgentSession {
    func generateClip(_ a: Arguments) throws -> GeneratedClip {
        guard let raw = a.fields["recipe"] else { throw Fault("Missing field: recipe") }
        try Catalog.clipRecipe.decode(raw, at: "recipe") { _ in () }
        let recipe: ClipRecipe
        do { recipe = try JSONDecoder().decode(ClipRecipe.self, from: JSONEncoder().encode(raw)) }
        catch { throw Fault("Invalid recipe: \(error)") }
        return try game.generateClip(model: try a.string("model"), name: try a.string("name"), recipe: recipe,
                                     tolerance: try generatorTolerance(a))
    }
}
