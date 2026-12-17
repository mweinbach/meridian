import Foundation
import Meridian

extension Catalog {
    static let trackRecipe = Operation("""
        One layer of generated motion. Times are 60 Hz ticks on the sequence or loop clock; values are in the property's units \
        (meters, radians, intensity). Layers apply in order, each blended onto the result below; the first layer starts from the \
        existing track or the property's current value. Kinds: wave, noise, shake, flicker (signals); spring, bounce, ease, tween, \
        follow, wheel, ramp (dynamics and derived motion); path, orbit, turntable, lookAt (placement and aiming); frame, focus, handheld (camera).
        """, required: ["kind"], [
        "kind": "wave | noise | shake | flicker | spring | bounce | ease | tween | follow | wheel | ramp | path | orbit | turntable | lookAt | frame | focus | handheld",
        "blend": "replace | add | multiply | mix. Default add for noise and shake, multiply for flicker and for bounce on scale, replace otherwise",
        "weight": "0...1 share for mix, and a gain on every blend, default 1",
        "start": "tick where the recipe's own time begins, default the range start; dynamics hold their start value before it",
        "duration": "ticks for tween, ramp, path (without speed), orbit and turntable (with turns), and focus blends; default to the range end (focus: 20)",
        "shape": "wave: sine (default) | triangle | square | saw | pulse",
        "amplitude": "wave, noise: peak deviation, a number or one per channel such as [0,0.3,0]; default 1 (shake 0.02, flicker 0.3); handheld: sway in meters, default 0.03, with jitter a fifth of it",
        "offset": "wave, noise: centre value per channel, default 0 (flicker 1); follow: added after scaling",
        "frequency": "wave, noise: cycles per second, default 1 (shake 1.5, flicker 8); handheld: rate scale, default 1; spring, follow: natural frequency in Hz, default 2",
        "period": "wave: seconds per cycle instead of frequency", "phase": "wave, noise: start phase in cycles (0.25 is a quarter turn), default 0",
        "duty": "pulse: fraction of each cycle at 1, default 0.5",
        "amplitudeEnvelope": "wave, noise: curve over ticks multiplying the amplitude, e.g. fade in",
        "frequencyEnvelope": "wave, noise: curve over ticks multiplying the frequency; phase is integrated so it never jumps",
        "seed": "noise, shake, flicker, handheld: integer seed, default 1. The same seed gives the same motion",
        "octaves": "noise: 1...8 fractal layers, default 1 (shake 3, flicker 2)", "lacunarity": "noise: frequency ratio per octave, default 2",
        "gain": "noise: amplitude ratio per octave, default 0.5",
        "correlation": "noise: 0...1 share of one signal common to all channels, default 0 (independent)",
        "from": "spring, ease, tween, ramp: start value per channel, default the value below at start; bounce: drop height",
        "to": "ease, tween: end value per channel", "target": "spring: rest value per channel (or to)",
        "velocity": "spring: start velocity per second; bounce: upward start speed",
        "dampingRatio": "spring, follow: 0 rings forever, 1 settles without overshoot; default 0.35",
        "stiffness": "spring: N/m per unit mass instead of frequency", "damping": "spring: N·s/m instead of dampingRatio",
        "mass": "spring: kg, default 1", "gravity": "bounce: units per second², default 9.80665",
        "restitution": "bounce: 0...0.99 share of speed kept at each impact, default 0.7",
        "floor": "bounce: resting value of the bounced channel, default 0; with squash on position it is also the body's radius",
        "squash": "bounce: 0...1 squash at impact and stretch in flight. On a scale track it writes volume-keeping scale; on position it sinks the centre to keep the bottom on the floor",
        "channel": "bounce: which channel falls, default 1 (y) for 3 channels",
        "halfLife": "ease: seconds to close half the gap, default 0.25", "rate": "ease: approach rate per second instead of halfLife; ramp: full rate in units per second (default 2π); orbit, turntable: radians per second instead of turns",
        "easing": "tween, path: linear | smooth (default for tween) | easeIn | easeOut | easeInOut | backIn | backOut",
        "source": "follow, wheel, spring: {target, path} of another track in the same sequence or loop to read",
        "delay": "follow: ticks behind the source", "scale": "follow: factor on the source; wheel and ramp: −1 reverses",
        "mirror": "follow: negate the source", "radius": "wheel: meters, default 0.35; orbit: meters, default 5",
        "rampUp": "ramp: seconds to reach full rate, default 1", "rampDown": "ramp: seconds to stop at the end, default 1",
        "points": "path: 2...4096 [x,y,z] points", "closed": "path: loop back to the first point",
        "spline": "path: catmullRom (default) through the points, or linear",
        "ground": "path: put each point on the terrain plus height", "speed": "path: meters per second; without it the path spans duration",
        "height": "path: meters above the points or the ground; orbit: above the centre; lookAt, frame, focus: meters above the entity's origin (default 0, frame and focus 1)",
        "bank": "path: roll per radian-per-second of turning, default 0", "maxBank": "path: largest roll in radians, default 0.6",
        "turns": "orbit, turntable: full turns over duration, default 1; negative turns the other way",
        "angle": "orbit, turntable: start angle in radians, default 0",
        "center": "orbit: [x,y,z] centre, default origin; frame on position: fixed [x,y,z] offset from the subject",
        "entity": "orbit: entity to circle; lookAt: entity to face; frame: subject to follow",
        "at": "lookAt: [x,y,z] point instead of entity", "face": "orbit on angles: center (default) or tangent",
        "lag": "lookAt, frame: seconds the aim or the framing camera trails its subject, default 0",
        "lead": "frame: seconds of the subject's velocity to look ahead, default 0",
        "distance": "frame on position: meters behind the subject's heading, default 4",
        "side": "frame on position: meters to the subject's right, default 0",
        "elevation": "frame on position: meters above the subject point, default 0.6",
        "screen": "frame on aim: [u,v] where the subject sits, 0...1 from the top left; default [0.5,0.45]. Thirds are 0.333 or 0.667",
        "fovY": "frame on aim: vertical field of view in radians, default the sequence's first camera key or 1.05",
        "subjects": "focus: [{entity, tick}] in order; from each tick the focus distance follows that entity"
    ])
    static let keyFit = Operation("How samples become keys.", [
        "mode": "bezier (default): fewest Bézier keys within tolerance; linear: fewest linear keys; tick: a linear key every step",
        "tolerance": "largest error at any sample, in the property's units (radians for rotation), default 0.001",
        "step": "ticks between samples, default 1"
    ])
    static let recipeStagger = Operation("Repeat the recipes across targets, each later than the one before.", required: ["delay"], [
        "delay": "ticks between one target and the next", "variation": "0...1 seeded jitter in time (× delay) and in gain, default 0",
        "seed": "integer seed for the jitter, default 1"
    ])
    static let generatorCommands: [String: Operation] = [
        "generateClip": generatorClipCommands["generateClip"]!, "bakeMotion": bakeMotionCommand,
        "generateTravel": generatorTravelCommands["generateTravel"]!,
        "generateTrack": Operation("""
            Write ordinary property-track keys from recipes over a tick range: waves, noise and camera shake, springs, bounces \
            with squash, eases, follows and wheels, paths with banking, orbits, aiming, camera framing and rack focus. Keys outside \
            the range stay. The result edits like hand keys (trackKey, retimeTrack, sampleTrack). Returns keys per channel and the \
            largest fitting error for each track.
            """, required: ["path"], [
            "sequence": "cutscene to write into", "loop": "scene loop to write into instead",
            "duration": "ticks per repeat when this creates the loop",
            "target": "entity:<id> | light:<index> | material:<name> | environment | camera (sequences only)",
            "targets": "array of targets for one recipe each, used with stagger", "path": "property path, as animatable lists",
            "recipe": "one trackRecipe", "recipes": "array of trackRecipe layered in order",
            "from": "first tick, default 0", "to": "last tick, default the sequence or loop duration",
            "fit": "keyFit", "stagger": "recipeStagger", "fresh": "ignore the existing track's values and start from the property's value"
        ])
    ]
    static let generatorSchemas: [String: Operation] = ["trackRecipe": trackRecipe, "keyFit": keyFit, "recipeStagger": recipeStagger,
                                                        "clipRecipe": clipRecipe, "travelRecipe": travelRecipe]

    /// Decode a nested object after rejecting misspelled fields.
    static func decodeGenerator<T: Decodable>(_ value: JSON, _ schema: String, at path: String) throws -> T {
        try generatorSchemas[schema]!.decode(value, at: path) { _ in () }
        do { return try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value)) }
        catch let error as DecodingError { throw Fault("Invalid \(path): \(error.fieldMessage)") }
        catch { throw Fault("Invalid \(path): \(error)") }
    }
}

extension AgentSession {
    func generatorOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        switch op {
        case "generateTrack": return changed(try generateTrack(a))
        case "generateClip": return changed(try generateClip(a))
        case "bakeMotion": return changed(try bakeMotion(a))
        case "generateTravel": return changed(try generateTravel(a))
        default: throw Fault("Unknown generator operation \(op)")
        }
    }

    private func generateTrack(_ a: Arguments) throws -> [GeneratedTrack] {
        let place: TrackPlace
        switch (a.fields["sequence"], a.fields["loop"]) {
        case (.string(let name), nil): place = .sequence(name)
        case (nil, .string(let name)): place = .loop(name, duration: a.fields["duration"] == nil ? nil : try a.integer("duration", default: 60))
        default: throw Fault("Give exactly one of sequence or loop")
        }
        var names: [String] = []
        if case .string(let one) = a.fields["target"] { names = [one] }
        if a.fields["targets"] != nil {
            guard names.isEmpty else { throw Fault("Give target or targets, not both") }
            names = try a.array("targets").map { guard case .string(let s) = $0 else { throw Fault("targets must be strings") }; return s }
        }
        guard !names.isEmpty else { throw Fault("Give target or targets") }
        let targets = try names.map { text -> AnimationTarget in
            guard let t = AnimationTarget(text) else { throw Fault("Unknown animation target '\(text)'") }
            return t
        }
        guard a.fields["recipe"] == nil || a.fields["recipes"] == nil else {
            throw Fault("Give recipe or recipes, not both; put every recipe in recipes to layer them")
        }
        var recipes: [TrackRecipe] = []
        if let one = a.fields["recipe"] { recipes.append(try Catalog.decodeGenerator(one, "trackRecipe", at: "recipe")) }
        if a.fields["recipes"] != nil {
            recipes += try a.array("recipes").enumerated().map { try Catalog.decodeGenerator($0.element, "trackRecipe", at: "recipes[\($0.offset)]") }
        }
        guard !recipes.isEmpty else { throw Fault("Give recipe or recipes") }
        let fit: KeyFit = try a.fields["fit"].map { try Catalog.decodeGenerator($0, "keyFit", at: "fit") } ?? KeyFit()
        let stagger: RecipeStagger? = try a.fields["stagger"].map { try Catalog.decodeGenerator($0, "recipeStagger", at: "stagger") }
        let from = a.fields["from"] == nil ? nil : try a.double("from", default: 0, in: 0...1e9)
        let to = a.fields["to"] == nil ? nil : try a.double("to", default: 0, in: 0...1e9)
        do {
            return try game.generateTrack(TrackGeneration(place: place, targets: targets, path: try a.string("path"), recipes: recipes,
                                                          from: from, to: to, fit: fit, stagger: stagger,
                                                          fresh: try a.bool("fresh", default: false)))
        } catch let error as RecipeError {
            throw Fault(error.message)
        }
    }
}
