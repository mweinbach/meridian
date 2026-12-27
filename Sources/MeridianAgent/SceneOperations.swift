import Foundation
import Meridian

extension Catalog {
    static let ocean = Operation("Open sea in world meters. Swell and optional wind waves drive the surface, floating bodies and spray.", [
        "level": "mean waterline in meters", "height": "approximate peak displacement in meters, 0...16",
        "wavelength": "dominant wavelength in meters, 1...200", "direction": "nonzero horizontal [x,z] travel direction",
        "chop": "crest sharpness 0...1", "foam": "breaker brightness 0...1", "color": "linear water scatter RGB",
        "spray": "spray from hulls, plunges, waterline contacts and crest droplets, 0...1, default off",
        "windSpeed": "sustained wind in m/s at 10 m for spectral wind waves, 0...40, default off",
        "shoals": "up to 64 shallow foam zones", "reflections": "enable the planar reflection pass, default true",
        "breakers": "up to eight legacy scripted wave groups. Omit when a 3D volume is present",
        "volume": "world-anchored 3D free-surface solve with a finite-depth wind sea outside its open boundaries"
    ])
    static let oceanVolume = Operation("Staggered pressure and volume-of-fluid grid. X and Z are horizontal, Y points up. Maximum 1,572,864 cells.", required:["center"], [
        "center":"domain center in world [x,z]", "cells":"integer [X,Y,Z] resolution, default [64,24,80]",
        "cellSize":"cubic cell side in metres, 0.04...4", "waterLayers":"layers below still water, leave at least three above",
        "iterations":"pressure sweeps per step, 2...80", "boundaryCells":"relaxation band in cells, zero closes the tank",
        "windFetch":"wind travel distance in metres, 0...1000000", "windDirection":"optional horizontal wind direction, defaults to swell direction",
        "bed":"source soundings in metres below mean water", "bedMeshes":"fixed mesh entity IDs to extend to the seabed",
        "startAtRest":"initialize flat and let waves enter through the outer band"
    ])
    static let soundings = Operation("Bilinear seabed in the volume bounds.",required:["columns","rows","depths"],[
        "columns":"horizontal samples in X", "rows":"horizontal samples in Z",
        "depths":"row-major depths, X fastest, positive down from mean sea level in metres"
    ])
    static let breaker = Operation("A breaking wave packet in world metres.",
                                   required: ["center","direction","height","width","firstTick"], [
        "center": "impact point [x,z] at the waterline", "direction": "nonzero [x,z] travel vector toward the shore",
        "width": "span along the crest in metres, 0.4...8", "height": "breaker height in metres, 0.1...3.5",
        "duration": "duration of the incoming surge in seconds, 0.25...1.8, default 0.92",
        "formation": "seconds to grow from zero to full height at firstTick, 0.25...2.25. Omit for an offshore swell",
        "shelter": "fraction of ambient swell dissipated in the lee of this breaker, 0...1, default 0",
        "firstTick": "impact time on the 60 Hz world clock",
        "interval": "repetition in ticks, at least 480. Omit or set to zero for a single wave",
        "seed": "unsigned seed for the shape and breakup of the crest"
    ])
    static let shoal = Operation("A circular shoal.", required: ["center", "radius"], [
        "center": "world [x,z]", "radius": "foam radius in meters, 0.1...5000"
    ])
    static let weatherSystem = Operation("Procedural dynamics layered over fixed weather, daylight and cinematic keys.", [
        "seed": "unsigned 32-bit variation seed", "gustSpeed": "peak added wind in m/s, 0...60",
        "gustPeriod": "dominant gust period in seconds, 0.1...3600", "cloudCover": "cloud bank coverage 0...1",
        "soakSeconds": "seconds for sustained heavy rain to saturate a dry surface",
        "drySeconds": "seconds to dry after rain", "mist": "additional density 0...1",
        "lightning": "optional timed strikes and distance-delayed thunder"
    ])
    static let lightning = Operation("A seeded pattern of distant storm discharges.", required: ["position"], [
        "position": "first strike location in world meters", "firstTick": "world tick of first strike, default 360",
        "interval": "ticks between strikes, minimum 360", "spread": "subsequent strike radius in meters, 0...450",
        "intensity": "flash and sound strength 0...4"
    ])
    static let ambientOcclusion = Operation("Optional deterministic horizon-based GTAO. When enabled, replaces the legacy 20-tap contact shading probe.", [
        "enabled": "enable GTAO, default false",
        "radius": "world-space search radius in meters, 0.05...20.0, default 0.75",
        "strength": "occlusion exponent, 0...4.0, default 1.0",
        "bias": "horizon angle cosine bias to prevent self-occlusion, 0...0.5, default 0.05",
        "directions": "slice directions per pixel, 1...8, default 4",
        "steps": "march steps per half-slice, 2...12, default 6",
        "falloff": "distance attenuation exponent, 0.1...100.0, default 2.0",
        "bilateral": "apply depth-aware separable bilateral blur, default true"
    ])
    static let effects = Operation("Directional penumbra, screen contact shading and display finishing.", [
        "farShadowRadius": "optional second sunlight cascade for distant scenery, in meters",
        "sunAngle": "angular radius of the light in radians, 0...0.62", "occlusion": "screen-space contact strength 0...2",
        "saturation": "saturation 0...2", "vignette": "corner light falloff 0...1", "bloom": "enable Metal bloom and edge smoothing",
        "ambientOcclusion": "optional horizon-based GTAO settings, or null for legacy contact shading"
    ])
    static let skyLight = Operation("Image lighting, reflections and distant background from an equirectangular HDR environment.", required: ["map"], [
        "map": "registered environment asset", "rotation": "world yaw in radians", "intensity": "radiance multiplier, default 1",
        "tint": "linear RGB multiplier 0...16", "background": "camera background multiplier 0...16, default 1",
        "blur": "background mip level 0...12, default 0", "horizon": "start the sky dome at this positive elevation, 0...1.35 radians"
    ])
    static let triggerInput = Operation("Actions on the edges of a player trigger volume.", [
        "enter": "action when the player enters", "exit": "action when the player leaves",
        "once": "finish after one enter and exit, default false"
    ])
    static let triggerAction = Operation("Combine any of these actions on one crossing.", [
        "show": "make a subtree visible", "hide": "hide a different subtree",
        "sound": "play a WAV from the volume center", "cutscene": "play a named sequence",
        "slide": "translate a kinematic object"
    ])
    static let slideInput = Operation("Smooth kinematic translation.", required: ["target", "to", "duration"], [
        "target": "kinematic root without a velocity", "to": "absolute position in meters", "duration": "1...216000 ticks"
    ])
    static let animationKey = Operation("Play a native or retargeted clip, or return to rest.", required: ["tick"], [
        "tick": "absolute world tick or sequence-local tick", "clip": "clip name on the model or its retarget source, omit for rest",
        "fadeTicks": "blend from the preceding motion over this many ticks", "speed": "playback rate -16...16",
        "offset": "start time in clip seconds", "loop": "repeat or hold the last frame, default true"
    ])
    static let lens = Operation("Thin lens. Omit focusDistance on a targeted key for autofocus.", required: ["fStop"], [
        "fStop": "0.7...64", "focusDistance": "0.01...1e9 meters, default 5 or track camera target",
        "sensorHeightMM": "vertical gate 1...70 mm, default 24",
        "shadowRadius": "override the near shadow half-width for this lens in meters"
    ])
    static let distanceJoint = Operation("Distance constraint. At least one endpoint must be a dynamic body.",
                                         required: ["a", "length"], [
        "a": "first collider ID", "b": "second collider ID or omit for a fixed world anchor",
        "anchorA": "local offset in meters", "anchorB": "local offset on b or fixed world position",
        "length": "rest length in meters, 0.0001...1e9", "mode": "rod | rope | spring",
        "frequency": "spring frequency 0.01...60 Hz", "dampingRatio": "spring damping 0...4, 1 critical",
        "swingDamping": "viscous angular resistance of a rod at its B pivot in N m s/rad, default 0",
        "breakForce": "maximum force in N, omit for unbreakable", "collideConnected": "default true",
        "wireRadius": "optional visible connection radius in meters", "wireColor": "linear RGB for the connection"
    ])
    static let cameraKey = Operation("Director camera key.", required: ["tick", "position"], [
        "pinholeSensorHeightMM": "physical gate metadata in mm for a camera without an aperture",
        "tick": "60 Hz time from the start", "position": "world position or local offset in meters from anchor",
        "orthographicHeight": "vertical span in metres for parallel projection",
        "yaw": "radians", "pitch": "radians", "roll": "bank in radians, shortest arc", "fovY": "vertical field of view in radians",
        "anchor": "entity to follow", "target": "look at this entity", "aimOffset": "world offset from target",
        "interpolation": "outgoing segment, default linear", "lens": "thin lens or omit for a pinhole"
    ])
    static let actorKey = Operation("Local visual pose of a noncolliding subtree.", required: ["tick", "position"], [
        "tick": "60 Hz time from the start", "position": "local position", "yaw": "radians", "pitch": "radians",
        "roll": "radians", "hidden": "visibility flag held to next key", "interpolation": "outgoing segment"
    ])
    static let reachTrack = Operation("Bend a named limb toward a world point or actor. Supply an anchor or target.",
                                      required: ["root", "joint", "end", "keys"], [
        "root": "upper arm or thigh joint", "joint": "elbow or knee joint", "end": "hand or foot joint",
        "anchor": "optional entity defining a rotating frame in meters, independent of its scale",
        "target": "world point or anchor offset [x,y,z]. Omit for the anchor origin",
        "pole": "optional bend point [x,y,z] in the same frame as the target",
        "keys": "ordered reachKey array starting at tick zero"
    ])
    static let reachKey = Operation("Blend the limb from the clip to its reachable goal.", required: ["tick", "weight"], [
        "tick": "sequence-local tick at 60 Hz", "weight": "0 for animation through 1 for full reach",
        "interpolation": "outgoing blend, default smooth"
    ])
    static let cue = Operation("Caption, WAV, or both.", required: ["tick", "duration"], [
        "tick": "start tick", "duration": "duration in ticks", "caption": "up to 160 characters, no overlapping captions",
        "sound": "audio asset key", "source": "entity for spatial playback, omit for centered stereo", "gain": "0...4, default 1",
        "bus": "mix channel, default dialogue"
    ])
    static let weatherInput = Operation("Weather layer.", [
        "wind": "world velocity in m/s up to 100", "rain": "precipitation 0...1", "wetness": "surface water film 0...1"
    ])
    static let skyKey = Operation("Time of day or cutscene lighting.", required: ["tick", "sunDirection", "sunColor", "fogDensity"], [
        "tick": "60 Hz time", "sunDirection": "direction toward the sun", "sunColor": "linear radiance",
        "fogDensity": "0...10", "weather": "optional weather", "interpolation": "outgoing segment"
    ])
    static let cycleInput = Operation("Repeating daylight track.", required: ["duration", "keys"], [
        "duration": "cycle length in ticks", "keys": "ordered sky keys starting at zero and before duration"
    ])
    static let timeline = Operation("All key tracks start at zero and increase strictly. Cues are ordered by start time.",
                                     required: ["duration", "cameras"], [
        "duration": "length in ticks at 60 Hz", "cameras": "camera keys", "actors": "entity IDs mapped to arrays of actor keys",
        "clips": "entity IDs mapped to arrays of animation keys",
        "reaches": "entity IDs mapped to arrays of reachTrack objects applied in order",
        "sky": "optional sky keys", "cues": "ordered captions and sounds", "skippable": "allow interact to skip, default true",
        "tracks": "property curves applied after camera, actor and sky keys, in order; omit to keep the sequence's tracks, [] to clear them",
        "shots": "ordered, non-overlapping shot objects; boundaries are cuts"
    ])
    static let emitter = Operation("Point source following the entity, including joint transforms.", required: ["clip"], [
        "bus": "mix channel, default effects", "spatial": "false preserves the stereo image without distance falloff",
        "onlyWhenVisible": "mute when this object or any parent is hidden, default false",
        "waterline": "drive spatial gain, position and filtering from spectral ocean contact on this mesh, default false",
        "clip": "audio asset key", "gain": "0...4", "pitch": "playback ratio in 0.25...4", "referenceDistance": "full level to this distance",
        "maxDistance": "silent beyond this radius in meters", "loop": "repeat, default true", "startTick": "absolute world tick",
        "occlusion": "solid walls muffle the source, default true", "doppler": "relative motion changes pitch, default true"
    ])
    static let soundMix = Operation("Channel levels from zero (muted) to two. Unspecified levels are one.", [
        "master": "final gain", "ambience": "outdoor and atmospheric sound", "effects": "foley and impact gain",
        "dialogue": "default cutscene voice bus", "music": "music gain", "interface": "mission beacons and signals"
    ])
    static let room = Operation("Oriented acoustic volume with an optional weather shelter. Dimensions come from entity scale.", [
        "wet": "reverb level 0...1", "decay": "low-frequency decay time in seconds, 0.1...8",
        "damping": "high-frequency attenuation 0...1", "blend": "outer blend distance in meters",
        "outdoorGain": "outdoor ambience gain 0...1", "priority": "higher values override lower ones",
        "shelter": "exclude rain, surface wetness and wind inside the box, independent of the audio blend, default false"
    ])
    static let hairInput = Operation("Local guide dynamics for a hair mesh.", [
        "stiffness": "shape recovery 0...1", "damping": "velocity loss 0...1", "gravity": "multiplier 0...4",
        "windResponse": "wind multiplier 0...4", "capsules": "up to 16 local collision capsules",
        "collisions": "contact with terrain and solid props, default false",
        "clothCollisions": "contact with solved garments and sheets, default false",
        "contactResponse": "optional moving contact settings for capsules and enabled world or cloth collisions"
    ])
    static let clothInput = Operation("Simulate a nonsolid plane with 3 to 32 segments per side.", [
        "pins": "top seam, left seam, two upper corners, or full border",
        "bend": "resistance to folding 0...1", "damping": "velocity loss 0...1", "gravity": "multiplier 0...4",
        "windResponse": "wind multiplier 0...4", "collisions": "project out of terrain and solid colliders, default true",
        "capsules": "up to 16 collision capsules local to the sheet, e.g. to protect a shoulder",
        "closedHem": "render two faces with a rounded edge at fabric thickness, default false",
        "fabric": "physical fabric settings, omit for the original cloth model"
    ])
    static let capsule = Operation("Use equal endpoints for a sphere.", required: ["start", "end", "radius"], [
        "start": "first endpoint", "end": "second endpoint", "radius": "radius in local meters"
    ])
}

extension Arguments {
    /// Updating the density or gravity of a running tank must not silently
    /// replace its dimensions with the defaults and reseed every particle.
    func fluidPatch<T: Codable>(_ key: String, _ previous: T?, schema: Operation) throws -> T? {
        guard let previous, case .object(let changes) = fields[key] else {
            return try patch(key, previous, schema: schema)
        }
        let prior = try JSONDecoder().decode([String: JSON].self, from: JSONEncoder().encode(previous))
        let merged = prior.merging(changes) { _, value in value }
        return try Arguments(fields: [key: .object(merged)]).patch(key, previous, schema: schema)
    }

    /// Codable is the same representation used by saved scenes. Check
    /// unknown nested keys as well so misspelled director settings fail early.
    func patch<T: Decodable>(_ key: String, _ previous: T?, schema: Operation? = nil) throws -> T? {
        guard let value = fields[key] else { return previous }
        guard value != .null else { return nil }
        if let schema { try validate(value, operation: schema, at: key) }
        do { return try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value)) }
        catch let error as DecodingError { throw Fault("Invalid \(key): \(error.fieldMessage)") }
        catch { throw Fault("Invalid \(key) for \(T.self): \(error)") }
    }

    private func validate(_ value: JSON, operation: Operation, at path: String) throws {
        try operation.decode(value, at: path) { args in
            for (name, item) in args.fields {
                let nested = path + "." + name
                switch name {
                case "enter", "exit": try validate(item, operation: Catalog.triggerAction, at: nested)
                case "slide": try validate(item, operation: Catalog.slideInput, at: nested)
                case "weather": try validate(item, operation: Catalog.weatherInput, at: nested)
                case "lightning": try validate(item, operation: Catalog.lightning, at: nested)
                case "ambientOcclusion" where path == "effects" && item != .null:
                    try validate(item, operation: Catalog.ambientOcclusion, at: nested)
                case "jet" where item != .null: try validate(item, operation: Catalog.liquidJet, at: nested)
                case "patches" where path == "basin":
                    for (i, patch) in try args.array(name).enumerated() {
                        try validate(patch, operation: Catalog.basinPatch, at: "\(nested)[\(i)]")
                    }
                case "fabric" where path == "cloth": try validate(item, operation: Catalog.fabric, at: nested)
                case "volume" where path == "ocean" && item != .null:
                    try validate(item,operation:Catalog.oceanVolume,at:nested)
                case "bed" where path == "ocean.volume" && item != .null:
                    try validate(item,operation:Catalog.soundings,at:nested)
                case "breakers":
                    for (i, wave) in try args.array(name).enumerated() {
                        try validate(wave, operation: Catalog.breaker, at: "\(nested)[\(i)]")
                    }
                case "shoals":
                    for (i, shoal) in try args.array(name).enumerated() {
                        try validate(shoal, operation: Catalog.shoal, at: "\(nested)[\(i)]")
                    }
                case "lens": try validate(item, operation: Catalog.lens, at: nested)
                case "contactResponse" where item != .null: try validate(item, operation: Catalog.contactResponse, at: nested)
                case "shots":
                    for (i, entry) in try args.array(name).enumerated() { try validate(entry, operation: Catalog.shot, at: "shots[\(i)]") }
                case "tracks", "channels",
                     "keys" where path.hasPrefix("channels") || path.hasSuffix(".gainCurve") || path.hasSuffix(".speedCurve"):
                    let schema = name == "tracks" ? Catalog.propertyTrack : (name == "channels" ? Catalog.curve : Catalog.curveKey)
                    for (i, entry) in try args.array(name).enumerated() {
                        try validate(entry, operation: schema, at: "\(name)[\(i)]")
                    }
                case "keys", "sky", "cameras", "capsules", "cues":
                    let schema: Operation
                    switch name {
                    case "cameras": schema = Catalog.cameraKey
                    case "capsules": schema = path == "garment" ? Catalog.garmentCapsule : Catalog.capsule
                    case "cues": schema = Catalog.cue
                    case "keys" where path.hasPrefix("reaches."): schema = Catalog.reachKey
                    default: schema = Catalog.skyKey
                    }
                    for (i, entry) in try args.array(name).enumerated() {
                        try validate(entry, operation: schema, at: "\(name)[\(i)]")
                    }
                case "clips" where path == "edit":
                    for (i, entry) in try args.array(name).enumerated() { try validate(entry, operation: Catalog.editClip, at: "clips[\(i)]") }
                case "videoTracks" where path == "edit":
                    for (i, entry) in try args.array(name).enumerated() {
                        try validate(entry, operation: Catalog.editVideoClip, at: "videoTracks[\(i)]")
                    }
                case "clip" where path.hasPrefix("videoTracks["):
                    try validate(item, operation: Catalog.editClip, at: nested)
                case "overlays" where path == "edit":
                    for (i, entry) in try args.array(name).enumerated() { try validate(entry, operation: Catalog.editOverlay, at: "overlays[\(i)]") }
                case "audioTracks" where path == "edit":
                    for (i, entry) in try args.array(name).enumerated() { try validate(entry, operation: Catalog.editAudioClip, at: "audioTracks[\(i)]") }
                case "gainCurve" where path.hasPrefix("audioTracks["):
                    try validate(item, operation: Catalog.curve, at: nested)
                case "speedCurve" where path.hasPrefix("clips[") || path.hasPrefix("videoTracks["):
                    try validate(item, operation: Catalog.curve, at: nested)
                case "actors", "clips", "reaches":
                    guard case .object(let tracks) = item else { throw Fault("\(name) must be an object") }
                    let schema = name == "actors" ? Catalog.actorKey : (name == "clips" ? Catalog.animationKey : Catalog.reachTrack)
                    for (id, keys) in tracks {
                        guard case .array(let values) = keys else { throw Fault("\(name).\(id) requires a key array") }
                        for (i, entry) in values.enumerated() {
                            try validate(entry, operation: schema, at: "\(name).\(id)[\(i)]")
                        }
                    }
                default: break
                }
            }
        }
    }
}
