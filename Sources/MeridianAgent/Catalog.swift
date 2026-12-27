import Foundation
import Meridian

struct Operation: Encodable, Sendable {
    let description: String
    let required: [String]
    let fields: [String: String]

    init(_ description: String, required: [String] = [], _ fields: [String: String] = [:]) {
        self.description = description
        self.required = required
        self.fields = fields
    }

    func validate(_ args: Arguments, allowEnvelope: Bool = true) throws {
        for key in required where args.fields[key] == nil { throw Fault("Missing field: \(key)") }
        for key in args.fields.keys where fields[key] == nil {
            if allowEnvelope && (key == "id" || key == "op") { continue }
            throw Fault("Unexpected field: \(key). It takes \(fields.keys.sorted().joined(separator: ", "))")
        }
    }

    func decode<T>(_ value: JSON, at path: String, _ parse: (Arguments) throws -> T) throws -> T {
        guard case .object(let fields) = value else { throw Fault("\(path) must be an object") }
        let args = Arguments(fields: fields)
        do {
            try validate(args, allowEnvelope: false)
            return try parse(args)
        } catch let error as Fault {
            throw Fault("\(path): \(error.message)", code: error.code)
        }
    }

    func decode<T>(_ values: [JSON], at path: String, _ parse: (Arguments) throws -> T) throws -> [T] {
        try values.enumerated().map { i, value in try decode(value, at: "\(path)[\(i)]", parse) }
    }
}

struct Catalog: Encodable {
    static let oceanPoint = Operation("A world-space gauge and a lookahead relative to the live tick.",
                                      required: ["xz"], ["xz":"world [x,z]","ticks":"0...216000 ticks ahead at 60 Hz, default 0"])
    static let maximumOceanProbes = 256
    static let light = Operation("A world light or an entity-local fixture.", required: ["position"], [
        "position": "[x,y,z]", "color": "[r,g,b] in 0...65504, default white",
        "intensity": "float in 0...1e9, default 20", "radius": "cutoff in 0.001...1e6 meters, default 10",
        "cone": "optional spot cone with direction and half angles",
        "castsShadow": "boolean, default false in raster (spot lights only); true in path tracers unless false",
        "includeCollections": "optional array of trimmed non-empty collection names restricting illumination (null clears; at most 32 linked lights per scene)",
        "excludeCollections": "optional array of trimmed non-empty collection names excluded from illumination (null clears; cannot overlap includeCollections)"
    ])
    static let cone = Operation("Soft spotlight. Inner angle must be below the outer angle.", required: ["direction"], [
        "direction": "nonzero axis pointing out of the fixture",
        "inner": "full intensity half angle in radians, default 0.35", "outer": "cutoff half angle in radians, default 0.6",
        "scattering": "visible beam strength in fog, 0...8, default off"
    ])
    static let step = Operation("One objective centered on the target's world position.", required: ["target", "title"], [
        "target": "existing entity ID (may be hidden)", "title": "nonblank objective, up to \(Mission.maximumTitleLength) characters",
        "radius": "meters in \(Mission.radii), default 2", "automatic": "boolean, complete on proximity during step instead of interact, default false",
        "hide": "boolean, hide the target on completion, default false", "reveal": "entity ID to show on completion or null; cannot also hide it",
        "checkpoint": "boolean, record the player's respawn pose on completion, default false",
        "requiresSight": "reject activation through terrain or a solid collider, default false",
        "cutscene": "play the named cutscene on completion"
    ])
    static let fractureInput = Operation("Replace the entire fracture grid, resetting damage. Requires a stationary, solid root cube with no body, pitch or roll.", [
        "columns": "integer 1...32, default 8; columns × rows ≤ 512", "rows": "integer 1...32, default 5",
        "strength": "break threshold in 0.001...1e6, default 1", "density": "kg/m³ in 0.001...1e6, default 500"
    ])
    static let retargetInput = Operation("Transfer a skeletal clip to the target model. Mutually exclusive with animation.", required: ["source", "clip"], [
        "source": "source model asset key", "clip": "animation name on source",
        "bones": "object mapping source joint names to target joint names; omit for automatic matching",
        "weight": "blend in 0...1, default 1", "rootMotion": "boolean, transfer root motion, default false"
    ])
    static let mapping = Operation("Project and transform texture coordinates. Numeric components must have magnitude ≤ 1e6.", [
        "projection": "original (default) | planar (XZ) | box (per face) | cylindrical (Y axis); planar and box repeat once per meter",
        "scale": "[u,v] nonzero factors, default [1,1]", "offset": "[u,v] translation, default [0,0]",
        "rotation": "radians around [0.5,0.5], default 0",
        "blend": "box only, 0...0.5, default 0: fade each projection into the next where the normal turns from one to the other, instead of a hard line. 0.3 spreads it about 12 degrees either side"
    ])
    static let screen = ["uv": "[u,v] normalized 0...1, top-left origin, default center",
                         "aspect": "positive width/height ratio, default last frame or 16:9"]
    static func brush(_ description: String, center: String) -> Operation {
        Operation(description, required: [center, "radius", "mode", "value"], [
            center: "[x,z] world coordinates, each within ±1e13", "radius": "meters in 0.5...256",
            "mode": "raise | flatten | smooth | clear | paint | exclude | road | river",
            "value": "raise: signed meters ±100; flatten: absolute elevation ±1024; smooth/clear/paint/exclude: blend 0...1; road/river: absolute Y at first control",
            "falloff": "outer fraction feathered in 0...1, default 0.5; 0 is a hard disk",
            "knots": "road/river only: 1...64 subsequent [x,y,z] controls after the first at center XZ and value Y. Radius 2...32 is half-width including banks; falloff 0.15...0.8",
            "biome": "paint only: {kind: woodland|meadow|marsh|natural, seed, altitude, moisture, maxSlope, density}. Natural restores the base mix"
        ])
    }
    static let edit = brush("One saved terrain brush stroke.", center: "center")
    static let damageFields = ["radius": "meters > 0 and ≤ 1e9", "energy": "positive intensity ≤ 1e6"]
    static let soundDuration = 0.05...30.0
    let version = 1
    let request = "One JSON object per line: op (operation name), optional id (string or integer), then operation fields at the top level."
    let response = "One JSON object per request: echoed id if present, ok (boolean), and result or error {code,message}."
    let files = "Start with projectOverview or workBoard. For parallel work use planWork, claimWork, stageWork, reviewWork and mergeWork. Create or link using workspace-relative paths. After linking, paths are project-relative and support @scenes, @models, @textures, @audio, @environments, @scripts, @renders and @builds. Import sources stay workspace-relative. Save direct edits explicitly. Paths cannot traverse symbolic links."
    let coordinates = "+X right, +Y up, -Z forward, angles in radians. Vectors are JSON arrays. Colors are linear RGB."
    let swiftPMEnabled: Bool
    let pointLight = Catalog.light
    let spotCone = Catalog.cone
    let triggerBinding = Catalog.triggerInput
    let triggerAction = Catalog.triggerAction
    let logicGraph = Catalog.logicGraph
    let logicNode = Catalog.logicNode
    let slide = Catalog.slideInput
    let missionStep = Catalog.step
    let terrainEdit = Catalog.edit
    let fracture = Catalog.fractureInput
    let retarget = Catalog.retargetInput
    let uvMapping = Catalog.mapping
    let timeline = Catalog.timeline
    let cameraKey = Catalog.cameraKey
    let lens = Catalog.lens
    let actorKey = Catalog.actorKey
    let animationKey = Catalog.animationKey
    let reachTrack = Catalog.reachTrack
    let reachKey = Catalog.reachKey
    let skyKey = Catalog.skyKey
    let cue = Catalog.cue
    let weather = Catalog.weatherInput
    let dayCycle = Catalog.cycleInput
    let emitter = Catalog.emitter
    let soundMix = Catalog.soundMix
    let reverb = Catalog.room
    let hair = Catalog.hairInput
    let cloth = Catalog.clothInput
    let capsule = Catalog.capsule
    let distanceJoint = Catalog.distanceJoint
    let operations: [String: Operation] = [
        "schema": Operation("Describe the protocol and available operations."),
        "physics": Operation("Read the scene physics or change selected fields, preserving active bodies and liquid particles. Advances no time.", [
            "gravity": "downward acceleration in m/s², 0...100, standard 9.80665",
            "waterDensity": "reference mass density in kg/m³, 1...20000, default 1000",
            "dynamicViscosity": "physical shear viscosity in Pa·s, 0...1000. Water at 20 °C is about 0.001. Null preserves the existing numerical dissipation",
            "airTemperature": "dry-bulb °C, -90...100, default 20. Updates propagation time, Doppler shift and air density.",
            "airPressure": "ambient absolute pressure in Pa, 1000...500000, default 101325",
            "reflectionPaths": "maximum first-order reflected contact paths per source, 0...4, default 2",
            "surfaceTension": "shared interface tension in N/m, 0...1. Null keeps default water optics and per-tank cohesion.",
            "characterGravityScale": "controller multiplier 0...10, default 22/9.80665. Set 1 for physical fall speed.",
            "substeps": "rigid integration steps per 60 Hz tick, 1...16, default 4",
            "velocityIterations": "maximum contact and joint velocity passes, 1...64, default 24",
            "positionIterations": "maximum position passes, 1...48, default 10",
            "usesRecordedAudio": "false for simulation-only sound. Suppresses sample banks, emitters and clip cues.",
            "footwear": "named material used at the player sole or null for rubber",
            "reset": "restore defaults before applying the supplied fields"
        ]),
        "bodyReport": Operation("Read the rigid owner's mass, motion, energy, momentum and water displacement in SI units without advancing the live clock. A ball, capsule or cylinder also returns turning [{on, radius, rolling, spin, load, patch}], one entry per collider it touched in the latest tick (empty on is terrain): the rolling and spin coefficients in force for that pair, whether a physicalMaterial set them or they come from the pair's relief, stiffness, loss and friction under load, the newtons the pair bore, which press the two into a patch of half-width patch in metres. rolling is the tangent of the steepest slope the body stands still on. driven is true when a motor drives the mechanism the body is jointed into, whose bodies are kept from being turned through what they meet; it is absent otherwise.", required: ["name"], [
            "name": "dynamic entity or attached collider", "ticks": "preview 0...216000 ticks from now"
        ]),
        "reset": Operation("Start a fresh game, clearing entities, assets and frame metrics.", [
            "seed": "nonnegative integer, default 1", "terrain": "boolean, default true"
        ]),
        "view": Operation("Switch camera control. Player modes retain the current player or spawn under the camera on solids, terrain or water. Use feet to teleport. Returns tick, camera, viewMode, player, contacts, overlapping playerTriggers and missionStatus.", required: ["mode"], [
            "mode": "fly | firstPerson | thirdPerson", "feet": "[x,y,z] world position, player modes only"
        ]),
        "ground": Operation("Query terrain elevation in meters (height is null with terrain off). Ignores solids.", required: ["xz"], [
            "xz": "[x,z] world coordinates"
        ]),
        "terrainPoint": Operation("Find a world [x,y,z] on terrain beneath a screen point, or null on a miss. Use x and z with sculpt.", Catalog.screen),
        "terrainHabitat": Operation("Read terrain height, slope in degrees, moisture, exclusion and biome weights.", required: ["xz"], [
            "xz": "[x,z] world coordinates"
        ]),
        "placeStreet": Operation("Bake solid editable lots and exclusion stamps along a road or river. Returns the new root names. Skips steep, flooded and reserved sites.", required: ["route", "name"], [
            "route": "zero-based /terrainEdits index of a road or river", "name": "new entity prefix",
            "source": "optional registered mesh/model facing +Z, default modular shopfronts",
            "side": "left, right or both (default) facing downstream", "seed": "integer 0...2147483647",
            "spacing": "station spacing 6...128 m, default 12", "setback": "clearance beyond the shoulder 0...64 m, default 2"
        ]),
        "sculpt": Catalog.brush("Apply one terrain stroke and return the saved terrainEdit. Inspect /terrainEdits for history.", center: "xz"),
        "replaceTerrainEdits": Operation("Replace the full stroke history for undo or replay. Returns the new count.", required: ["edits"], [
            "edits": "terrainEdit objects as in /terrainEdits, with center [x,z]. Up to \(TerrainEdit.maximumCount) stamps and path controls combined. [] clears"
        ]),
        "camera": Operation("Patch the fly camera. Returns the complete camera.", [
            "lens": "thin lens object or null for a pinhole",
            "position": "[x,y,z]", "yaw": "float", "pitch": "float in -pi/2...pi/2; negative pitch looks from above, positive from below",
            "orthographicHeight": "vertical span in metres, 0.00001...1e9, or null for perspective",
            "fovY": "float in 0.01...3.13", "near": "float >= 0.0001", "far": "float > near, <= 1e9"
        ]),
        "environment": Operation("Patch sun, fog, ray-traced indirect lighting or world lights. The view uses up to 32 point or spot lights including attached fixtures.", [
            "ocean": "dynamic open water, foam zones and reflections, or null for the default water",
            "weatherSystem": "gusts, soak and drying rates, cloud cover, mist and lightning or null for fixed/keyframed weather",
            "skin": "natural oil controls on skin materials, or null for defaults",
            "skyLight": "image-based lighting from an environment asset, or null to restore the procedural sky",
            "shadowRadius": "half width in meters of the high-detail sunlight shadow volume, or null for the landscape default",
            "geometryError": "maximum projected mesh displacement, 0...16 pixels. Zero keeps source detail, null restores one pixel.",
            "emitterBudget": "most lights the rasterisers make from emitting surfaces, 0...32. Zero turns them off, null restores 32. The rest merge.",
            "textureBudgetMiB": "Metal raster material mip budget 1...16384 MiB. Critical maps can exceed it. Null for full residency.",
            "effects": "contact shading, sun angle and film controls or null for scene defaults",
            "weather": "weather object or null to clear", "cycle": "dayCycle object or null to clear",
            "soundMix": "replace audio levels or null for unity",
            "indirect": "real-time indirect light gain in 0...4; 0 or null disables",
            "sunDirection": "[x,y,z] nonzero direction toward sun", "sunColor": "[r,g,b] in 0...65504",
            "fogDensity": "float in 0...10", "lights": "array of pointLight objects with position and optional color, intensity, radius; [] clears"
        ]),
        "previewAsset": Catalog.previewAsset,
        "preRoll": Operation("Settle cloth, hair, fitted garments and optionally liquid in the current pose. Does not advance gameplay or the cinematic clock.", [
            "ticks": "1...3600 solver ticks, default 90", "liquids": "settle finite liquid volumes too, default true"
        ]),
        "environmentPreset": Operation("Store, apply or remove a complete named environment. Inspect /environmentPresets for details.", required: ["action", "name"], [
            "name": "preset name", "action": "store, apply or remove"
        ]),
        "renderMovie": Catalog.movie,
        "movieReport": Catalog.movieReport,
        "renderJob": Catalog.renderJob,
        "liquidReport": Operation("Inspect liquid particles, volume, gravity, density, bounds, world center, speed, momentum and energy.", required: ["name"], [
            "name": "liquid entity", "ticks": "preview ticks without mutating the current simulation"
        ]),
        "basinReport": Operation("Inspect a shallow-water grid's volume, mass, local XZ momentum, energy, wet cells and solver substeps.", required: ["name"], [
            "name": "basin entity", "ticks": "look ahead without advancing the live clock"
        ]),
        "basinSample": Operation("Read world bed and water elevation, depth, XZ velocity and bed pressure in Pa, or null outside the basin.", required: ["name", "xz"], [
            "name": "basin entity", "xz": "world [x,z] in meters", "ticks": "look ahead without advancing the live clock"
        ]),
        "adjustBasin": Operation("Pour, drain or stir a water grid. Returns the signed volume applied in m³.", required: ["name", "xz", "radius"], [
            "name": "basin entity", "xz": "world [x,z] in meters", "radius": "affected radius in meters",
            "volume": "cubic meters to add or drain (negative)", "velocity": "world [vx,vz] change in m/s"
        ]),
        "bakeBasinBed": Operation("Build the basin's bed from the highest static mesh or terrain triangle in each column. Changed beds reseed the water.", required: ["name"], [
            "name": "basin entity", "sources": "static visible entity IDs to rasterize", "terrain": "include terrain heights, default false"
        ]),
        "clothReport": Operation("Measure pinned particles, motion, strain, sheet area, submerged fraction, water uptake and mass.", required: ["name"], [
            "name": "cloth entity", "ticks": "preview ticks without changing the active world"
        ]),
        "stirLiquid": Operation("Change liquid velocity around a world-space point with a smooth radial falloff.", required: ["name", "point", "velocity", "radius"], [
            "name": "liquid entity", "point": "world location", "velocity": "world velocity change in m/s", "radius": "radius in meters"
        ]),
        "oceanVolumeReport": Operation("Measure free-surface volume, open boundary exchange, pressure residuals, energy, overturning and body loads at a simulation tick.", [
            "ticks":"preview ahead on an independent copy"
        ]),
        "oceanVolumeSample": Operation("Sample the actual volume at world XYZ. Returns solid and liquid fractions, flow, pressure in Pa, foam, vorticity and vertical liquid layers.", required:["point"], [
            "point":"world position [x,y,z] in metres", "ticks":"preview ahead on an independent copy"
        ]),
        "oceanSample": Operation("Query wave height, normal, orbital velocity and crest at a horizontal point.", required: ["xz"], [
            "xz": "world [x,z]", "ticks": "optional look ahead in 60 Hz ticks",
            "includeContact": "Report run-up, the nearest triangle crossing, material and pressure. Runoff includes foam, foamVelocity in world XZ m/s, rise and recent impacts. On struck geometry the film reports depth, horizontal velocity, aeration and last wet tick. Terrain crossings and films carry isTerrain=true and an empty entity ID. Lookahead advances an isolated copy."
        ]),
        "oceanSurvey": Operation("Sample one or more water contacts across time using one isolated playback. Each result has the world tick, xz and the full oceanSample with contact, or no sample when the sea is disabled. Results follow input order.", required:["probes"], [
            "probes":"1...\(Catalog.maximumOceanProbes) objects each specifying world xz and optional ticks ahead of the same starting pose"
        ]),
        "avatar": Operation("Bind a skinned hierarchy to the player. Use idle and in-place gait clips. The first right foot plant is at time zero. Set entity to null to unbind.", required: ["entity"], [
            "entity": "nonsolid root actor, or null", "idle": "idle clip", "walk": "walking clip", "run": "optional run clip",
            "air": "optional airborne clip", "leftFoot": "left foot joint name", "rightFoot": "right foot joint name",
            "walkStride": "meters per full walk cycle, default 1.36", "runStride": "meters per run cycle, default 2.68",
            "groundFeet": "ground both named foot joints with two-bone inverse kinematics",
            "yawOffset": "model facing offset in radians, default pi for models facing +Z"
        ]),
        "jointPosition": Operation("Resolve a posed joint origin in world meters for attachment placement or a contact check.", required: ["name", "joint"], [
            "name": "model entity", "joint": "joint name", "ticks": "preview ticks", "sequence": "optional cutscene"
        ]),
        "weatherReport": Operation("Sample actual wind, precipitation, wetness, clouds, shelter, the latest flash and the listener's thunder arrival tick.", [
            "ticks": "optional fixed ticks into the future, 0...216000. The active world stays unchanged.",
            "sequence": "optional cutscene for the private simulation"
        ]),
        "shape": Operation("Build a reusable mesh in meters. Use its name as put.mesh. Saved scenes include the recipe.", required: ["name", "kind"], [
            "name": "mesh key", "kind": (ShapeRecipe.kinds + ["mesh", "geometry"]).joined(separator: " | "),
            "geometry": Catalog.geometryGuide,
            "sketch": Catalog.sketchGuide,
            "edits": "optional " + Catalog.polyEditGuide,
            "source": "mesh kind only: cube, sphere, an OBJ mesh asset key, a model, or another shape whose polygons the edits start from",
            "model": "mesh kind alias for source when extracting from a registered glTF/GLB model asset",
            "sourcePart": "mesh kind with a model source: the part to start from, a zero-based index, glTF node name, or material name",
            "part": "mesh kind alias for sourcePart: zero-based index, glTF node name, or material name",
            "preserveModel": "keep all parts, materials, skin, morphs and clips in a live model-part stack. Defaults to true on animated sources",
            "smoothing": "auto-smooth angle of an edited shape in radians, 0...π, default 0.5236",
            "radius": "XZ radius, half-width, hair root disk radius or torus centerline radius, default 0.5",
            "height": "Y span (capsule at least diameter), hair rise along +Y or plane Z depth, default 1",
            "thickness": "torus tube radius, tube wall, hair lock diameter or roundedBox bevel, default 0.1",
            "segments": "integer 3...512; for hair, lock count (7 fibers each), default 32",
            "spine": "sweep path, 2...1024 [x,y,z] points. Repeat the start to close the loop.",
            "radii": "optional radius at every sweep point, otherwise uses radius",
            "profile": "extrude: simple [x,z] polygon, either winding; lathe: [radius,y] bottom to top, auto-capped (up to 1024 points); hair: 1...8 [x,z] Bézier offsets from root in meters, last is tip",
            "curve": "curve kind: {splines, resolution, bevel, fill}; see Docs/Curves.md", "text": "text kind: {string, font | systemFont, size, depth, bevel, ...}; see Docs/Curves.md",
            "loft": "loft kind: {sections, rail, caps, ...} or {patch}; see Docs/Curves.md",
            "skin": "skin kind: {points: [x,y,z] meters, radii: one per point, links: [a,b] index pairs without loops, names: optional joint names, flatEnds: optional single-link indices cut flat, secondRadii: optional per-point through-axis radii (null matches radii)}",
            "retopology": "polygon kinds: {target, part?, offset?, symmetry?, weld?}, the surface the polygons are drawn on; see retopologyTarget"
        ]),
        "editMeshes": Operation("Make selected objects editable and append one stack per distinct surface. Keeps all parts and animation. Returns entity IDs mapped to editable keys.", required: ["objects"], [
            "objects": "array of distinct entity IDs", "part": "zero-based primitive index for each model, default current or 0",
            "singleUser": "copy each object's stack to isolate edits. By default linked shapes update all their users once.",
            "edits": Catalog.polyEditGuide
        ]),
        "shapeEdits": Catalog.shapeEdits,
        "geometryInfo": Catalog.geometryInfo,
        "geometryEdit": Catalog.geometryEdit,
        "sketchInfo": Catalog.sketchInfo,
        "sketchEdit": Catalog.sketchEdit,
        "exportSTL": Catalog.exportSTL,
        "shapeTopology": Catalog.shapeTopology,
        "uvLayout": Catalog.uvLayout,
        "exportOBJ": Operation("Write local geometry of a mesh, generated shape or one model part to OBJ.", required: ["name", "path"], [
            "polygons": "true writes a shape's modeled quads and n-gons with part groups instead of render triangles",
            "reach": "two-bone limb target with named joints and model-space goal",
            "name": "mesh key", "path": "*.obj", "part": "zero-based part index, required for multi-part models",
            "animation": "model clip to pose; incompatible with retarget", "retarget": "retarget object to pose using another skeleton's clip",
            "time": "clip time in seconds >= 0, default current game time; omit both clip inputs for rest pose"
        ]),
        "asset": Operation("Register an OBJ mesh, glTF/GLB model, PNG, PPM or OpenEXR map or WAV clip. An OpenEXR map keeps values above one. Inspect /models for parts, animations and jointNames. Saved scenes reference source files.", required: ["name", "kind", "path"], [
            "name": "asset key, excluding cube and sphere", "kind": "mesh | model | groom | environment (2:1 RGBE .hdr) | texture (sRGB) | normal (linear) | orm (linear) | height (linear) | audio (WAV) | video (MOV or MP4 with optional sound) | font (TrueType or OpenType)", "path": "source file",
            "surface": "optional contact material on a color texture. put.surface overrides this per entity.",
            "physicalMaterial": "optional physical material on a color texture. An entity binding takes precedence."
        ]),
        "put": Operation("Create an entity or patch the named entity. New entities default to a white unit cube at the origin.", required: ["name"], [
            "name": "entity ID", "mesh": "cube | sphere | mesh, shape or model key", "position": "[x,y,z] local to parent",
            "material": "apply a generateMaterial set by name, then apply any explicit map, color or finish overrides",
            "physicalMaterial": "shared material key for contact mechanics and sound. Null clears it. A binding supplies friction and restitution.",
            "visualMaterial": "material library key or preset, or null. Inline color tints, emission adds and other set appearance fields override it.",
            "wallThickness": "hollow wall gauge in metres or null. Changes inertia, material volume and structural vibration.",
            "vibration": "calculate a structure's vibration from connected triangles. Use {} for the current mesh, or null to restore analytic modes",
            "solidFraction": "occupied volume fraction in (0,1] for density-derived mass, requiring a dynamic body and physicalMaterial. Null or explicit mass selects manual mass.",
            "scale": "[x,y,z] positive", "yaw": "float", "pitch": "float", "roll": "float",
            "orientation": "[x,y,z,w] rotation quaternion in parent space, normalized on entry, instead of yaw, pitch and roll. It is stored in double precision and the angles then mirror it. Null returns to the angles. Physics writes it for every dynamic body that turns.",
            "velocity": "[x,y,z] units/s", "spin": "radians/s",
            "parent": "parent ID or null; keeps local coordinates (use reparent to preserve world pose)",
            "joint": "joint name on the parent model (see /models/<key>/jointNames), or null to clear. Author local transforms in the parent model's rest space. No colliders on the attached subtree.",
            "camera": "camera component object making this a viewpoint for shots, or null to remove",
            "hidden": "boolean; hide this subtree", "solid": "boolean; enable collision with full dimensions given by scale",
            "fracture": "fracture object to reset a stationary solid root cube as a wall (no body, pitch or roll), or null to clear",
            "body": "dynamic (no parent) | kinematic | trigger | null to clear; implies collision",
            "collider": "body shape: box (default, or sphere when a new body is put on the sphere mesh) | sphere (diameter is smallest scale component) | capsule | cylinder (length along colliderAxis, diameter the smaller of the other two) | hull (convex hull of the entity's mesh) | decomposed (approximate convex parts) | concave (closed solid with fit limits and source inertia, including dynamic bodies) | mesh (triangle sheet, kinematic only); inspect body.shape and colliderReport",
            "colliderAxis": Catalog.colliderFields["colliderAxis"]!, "hullVertices": Catalog.colliderFields["hullVertices"]!,
            "colliderParts": Catalog.colliderFields["colliderParts"]!, "twoSided": Catalog.colliderFields["twoSided"]!,
            "colliderQuality": Catalog.colliderFields["colliderQuality"]!,
            "angularVelocity": "body [x,y,z] in world radians/s, right-handed",
            "mass": "body mass in 0.001...1e6, default 1", "restitution": "body bounce in 0...1, default 0.15",
            "buoyancy": "dynamic body maximum lift relative to its weight, 0...20. At 2 it floats half submerged. Null disables.",
            "displacement": "sealed fraction of the collider volume, 0...1. Use 1 for a solid hull. Uses water density and mass. Mutually exclusive with buoyancy. Null clears.",
            "waterDrag": "quadratic coefficient 0...10 with displacement. Null restores sphere or box defaults.",
            "waveDamping": "ocean waterplane damping as a fraction of critical heave, 0...4. Requires positive displacement. Null clears.",
            "radiusOfGyration": "dynamic assembly principal radii [kx,ky,kz] in metres. Null restores the collider inertia.",
            "ballast": "dynamic body's effective mass-center drop for buoyancy, 0...1 of hull half-height. Zero or null disables.",
            "friction": "body friction in 0...1, default 0.6", "gravity": "body gravity multiplier in -10...10, default 1",
            "animation": "model clip name or null to clear",
            "clips": "ordered animationKey array on the world clock, or null to clear",
            "retarget": "retarget object for a model, or null to clear; cannot combine with animation",
            "uv": "uvMapping object replacing texture projection and transform, or null to clear",
            "shading": "standard | foliage | skin | hair | fabric | eye | glass. For thin glass use RGB transmission and roughness for frost. Null restores automatic selection.",
            "partShading": "zero-based model part index to shading profile, or null",
            "alphaCutoff": "alpha test in 0...1 or null for the original material",
            "surface": "footstep and water-contact material: stone | wood | metal | rubber | gravel | grass | sand | snow | water or null for default",
            "audio": "emitter object or null to stop", "hair": "guide dynamics and collision capsules or null for defaults",
            "garment": "secondary motion for fitted clothing on a skinned model, or null to remove",
            "liquid": "particle fluid volume with a reconstructed surface on a unit cube, or null to remove",
            "basin": "shallow water over a height field. Choose either basin or liquid. Null removes the basin.",
            "cloth": "flexible plane settings or null to disable",
            "light": "local point light or spotlight attached to this object, or null to remove",
            "reverb": "room acoustics volume, independent of visibility or solidity, or null to clear",
            "color": "[r,g,b]", "emission": "[r,g,b]", "metallic": "float in 0...1", "roughness": "float in 0...1",
            "texture": "texture key or null to clear", "normalMap": "normal key or null to clear",
            "orm": "occlusion (R), roughness (G), metallic (B) map key or null to clear",
            "emissionMap": "color texture key whose texels scale emission, or null to clear; alone it glows at its own values",
            "emissionStrength": "multiplier on emitted radiance, 0...65504, or null for 1",
            "emissionLight": "whether the rasterisers light other surfaces from this object's emission. Null lights unless the object has its own light. Path tracing always lights."
        ]),
        "world": Operation("Read an entity in world coordinates after applying its ancestors. Always reports orientation, the world rotation as a quaternion [x,y,z,w].", required: ["name"], ["name": "entity ID"]),
        "presented": Operation("Read the current visual world pose, including cutscene staging.", required: ["name"], ["name": "entity ID"]),
        "cast": Operation("Nearest collider on a segment, including openings in fractured walls. Returns null on a miss.", required: ["from", "to"], [
            "from": "world start", "to": "world end", "excluding": "entity to ignore", "includeTriggers": "default false"
        ]),
        "findPath": Operation("Find a walkable path up to 512 meters away using terrain, support, clearance and solid collision shapes.", required: ["from", "to"], [
            "from": "start at feet", "to": "destination at feet", "cellSize": "search spacing 0.2...1.5 meters, default 0.55",
            "maxExpanded": "node expansion budget 1...32768, default 4096"
        ]),
        "navigate": Operation("Move a visual root actor along a grounded route. Inspect /routes for progress. Null destination cancels.", required: ["name", "to"], [
            "name": "actor ID with feet at its origin, no solid children, velocity or spin", "to": "destination [x,y,z] or null to stop",
            "speed": "0.05...12 m/s, default 2.2", "yawOffset": "model forward adjustment in radians",
            "walkClip": "clip while moving", "idleClip": "clip on arrival, rest pose if omitted and walkClip used"
        ]),
        "trigger": Operation("Set actions on a trigger body. Clear the binding with null.", required: ["name", "binding"], [
            "name": "trigger volume ID", "binding": "enter, exit and once settings or null"
        ]),
        "logic": Operation("Validate and replace a named gameplay graph on an entity. Resets only this component. Inspect /logic and /logicTrace during play.", required: ["name", "graph"], [
            "name": "Owner entity ID. Player events require body trigger",
            "graph": "logicGraph or null to detach the component"
        ]),
        "slide": Operation("Move a kinematic root to a world point. A null destination stops it.", required: ["name", "to"], [
            "name": "object ID", "to": "world position or null", "duration": "duration in ticks, default 60"
        ]),
        "cutscene": Operation("Set a named, 60 Hz in-engine sequence, or remove it by sending null. A timeline without tracks keeps the sequence's tracks and pose stacks. Returns the stored sequence.", required: ["name", "timeline"], [
            "name": "unique sequence name", "timeline": "timeline object with duration and camera keys, or null"
        ]),
        "director": Operation("Control the active cutscene. Returns its status or null after playback ends.", required: ["action"], [
            "action": "play | pause | resume | seek | skip | stop", "name": "required for play", "tick": "local tick for play or seek"
        ]),
        "replay": Operation("Use a fixed-step input track until it finishes. Step, render and save as usual.", required: ["path"], [
            "path": "input JSON with duration and ordered keys {tick,move?,look?,action?}, or null to resume live input"
        ]),
        "animate": Operation("Start a clip at the current world tick. Overrides the actor's scheduled keys.", required: ["name"], [
            "name": "entity ID", "clip": "clip on this model or retarget source, omit for rest",
            "fadeTicks": "crossfade in ticks", "speed": "rate -16...16, default 1",
            "offset": "clip time in seconds, default 0", "loop": "default true, false holds the last frame"
        ]),
        "footsteps": Operation("Replace footstep samples. Omitted surfaces use synthesized contacts.", required: ["bank"], [
            "bank": "surface names mapped to 1...32 audio asset keys each, {} resets all"
        ]),
        "playSound": Operation("Start a single spatial WAV at a fixed world point.", required: ["clip", "position"], [
            "clip": "audio asset key", "position": "world point", "gain": "volume, default 1", "pitch": "ratio, default 1",
            "referenceDistance": "full-volume distance, default 1", "maxDistance": "cutoff, default 50", "occlusion": "default true"
        ]),
        "pick": Operation("Pick the nearest visible entity by triangle. Returns its world-space entity or null.", Catalog.screen),
        "surfaceHit": Operation("Inspect a posed entity triangle at a screen point. Returns id, part, triangle, world point, distance, face and shading normals, mesh UV and material, or null. Use point XZ with oceanSample. Procedural ocean and terrain are separate.", Catalog.screen),
        "oceanHit": Operation("Inspect the nearest mesh, ground or displaced ocean at a screen point. Returns tick, target and a full water sample at that position, or null on a miss. Use the same sequence, ticks, UV and aspect as the shot.", Catalog.screen.merging([
            "sequence":"optional sequence to start on an isolated copy",
            "ticks":"look ahead 0...216000 ticks, relative to the current world time"
        ]) { _,new in new }),
        "impulse": Operation("Apply a world impulse to a body or welded fixture. Returns the updated dynamic owner.", required: ["name", "impulse"], [
            "name": "entity ID", "impulse": "[x,y,z] Newton-seconds", "point": "[x,y,z] world application point, defaults to the selected collider's center"
        ]),
        "constraint": Operation("Connect two bodies or tether a body to a world point. Inspect /joints and /brokenJoints.", required: ["name", "link"], [
            "name": "unique joint name", "link": "distanceJoint object or null to disconnect"
        ]),
        "damage": Operation("Damage walls and stage local progressive bond pulses around a world point. Returns affected IDs and count released as debris. Step to redistribute bond loads, then inspect jointReport.", required: ["position", "radius", "energy"],
                            Catalog.damageFields.merging(["position": "[x,y,z] world coordinates"]) { _, new in new }),
        "impact": Operation("Damage at the visible surface under a screen point. Default radius 1, energy 2. Returns affected IDs and count released; a miss affects nothing.",
                            Catalog.damageFields.merging(Catalog.screen) { _, new in new }),
        "clone": Operation("Duplicate a subtree. Descendant IDs become name/oldID. Returns the new root in world coordinates.", required: ["source", "name"], [
            "source": "existing entity ID", "name": "new entity ID", "offset": "[x,y,z] translation in parent space, default zero"
        ]),
        "reparent": Operation("Change parent while preserving world pose and clearing any joint attachment. Returns world-space entity.", required: ["name", "parent"], [
            "name": "entity ID", "parent": "parent ID or null to detach"
        ]),
        "remove": Operation("Delete a subtree after clearing any mission, joint and cutscene references.", required: ["name"], ["name": "entity ID"]),
        "setHUD": Operation("Replace the game overlay atomically. Read it back with inspect /hud. Null restores the built-in HUD.", required: ["layout"], [
            "layout": "null or {margin:24,scale:1,widgets:[{id,kind,size:[w,h],anchor,offset:[x,y],visibility,color:[r,g,b,a],text,binding,texture,choices:[{title,action}]}]}. Required widget fields id, kind and size. Kinds panel, label, image (registered texture), progress, prompt and menu (1...8 choices)."
        ]),
        "hudInput": Operation("Send one navigation edge to the visible menu. Returns its focused zero-based choice, or null when closed. Does not advance the simulation.",
                              required: ["command"], ["command": "previous | next | accept | cancel | toggle"]),
        "mission": Operation("Replace the mission and reset progress. Returns missionStatus, or null when cleared.", required: ["steps"], [
            "title": "nonblank mission name, up to \(Mission.maximumTitleLength) characters; required for nonempty steps",
            "steps": "ordered array of up to \(Mission.maximumSteps) missionStep objects; [] clears the mission"
        ]),
        "interact": Operation("Skip a skippable cutscene, or queue interact on overlapping gameplay graphs and attempt the current manual objective. Returns missionStatus. Step to fire queued nodes."),
        "respawn": Operation("Return to the latest checkpoint or mission start without losing progress. Returns missionStatus."),
        "restartMission": Operation("Restore mission visibility and starting pose, and reset progress without rewinding the world. Returns missionStatus."),
        "step": Operation("Apply constant input at 60 Hz. Returns tick, camera, viewMode, player, missionStatus, playerTriggers and latest body contacts {a,b,normal,point,impulse,trigger}. Normal points from b to a; empty b means terrain. Point is world-space; impulse is normal magnitude, zero for triggers.", [
            "ticks": "integer 1...3600, default 1", "move": "[right,up,forward] meters/s; positive up jumps in player modes", "look": "[yaw,pitch] radians/s"
        ]),
        "inspect": Operation("Read seed, terrain, terrainEdits, tick, camera, gameplayCamera, viewMode, player, contacts, joints, bodyJoints, jointStates, couplings, ragdolls, brokenJoints, playerTriggers, triggers, slides, sleepingBodyCount, routes, mission, missionStatus, cutscenes, cutsceneStatus, replay, environment, currentEnvironment, lastFootfall, recentFootfalls, footstepSounds, entities by ID, entityCount, lastDamage, assets, meshNames, models, shapes, residentCount and latest frame metrics. Fracture damage is bottom-up row-major, 1 gone, omitted if pristine.", [
            "path": "JSON Pointer, e.g. /entities/hero/position/2; omit for full state"
        ]),
        "assert": Operation("Check state using exactly one of: equals, exists, or inclusive min/max bounds. Use bounds for floating-point values.", required: ["path"], [
            "path": "JSON Pointer as in inspect", "equals": "any JSON value", "exists": "boolean", "min": "number", "max": "number"
        ]),
        "save": Operation("Save the game and asset references. The linked scene is used when path is omitted.", [
            "path": "*.scene.json", "overwrite": "replace an active scene changed by another writer, default false"
        ]),
        "load": Operation("Replace game state and reload referenced assets from the workspace.", required: ["path"], [
            "path": "*.json", "details": "return the full scene snapshot (default true). Set false for the same progress report as step."
        ]),
        "sound": Operation("Capture a stereo 48 kHz 16-bit WAV. Returns peak and RMS levels, stereo correlation, clipping count and loudest window. Simulation previews run on a copy.", required: ["path"], [
            "simulate": "advance a private copy at 60 Hz to capture cutscenes, physics or walking, default false",
            "solo": "isolate physical sounds involving one entity, shell, body, finite water source or player. Keeps the entire simulation and excludes recorded clips, ambience and interface cues",
            "oceanContacts": "exact surface IDs to hear together at the waterline. List the hull and its fender separately. Includes splash and pressure-driven vibration, excludes open surf, mechanical impacts and clips. May use waterOnly or receiverOnly. Omit solo",
            "waterOnly": "monitor waves, flowing liquid, drag and wet contact pressure without wind, rain, dry vibrations or clips. Combine with solo for one source",
            "receiverOnly": "isolate solid vibration driven by tank or ocean pressure without a clapper strike or free surf. Combine with solo for one surface, shell, hull or tank. Mutually exclusive with waterOnly",
            "move": "simulated movement [right,up,forward] in m/s", "look": "simulated [yaw,pitch] in radians/s",
            "path": "*.wav", "seconds": "duration in \(Catalog.soundDuration), default 1"
        ]),
        "render": Operation("Render a frame with software or Metal. Adding samples selects path tracing. Preview a sequence and advance ticks on an isolated copy. Returns timing position, renderer, dimensions, visible geometry, HDR luminance and fingerprint. A rasterised frame of a scene with emitting surfaces adds emitters: shapes found, lights kept, shapes merged and emitters shadowed.", [
            "viewpoint": "private shot override with position, lookAt, orthographicHeight or fovY and optional lens (uses camera pitch when omitted: negative pitch looks from above, positive from below)",
            "backend": "software (portable default) or metal (Apple GPU)", "denoise": "denoise Metal path tracing", "clamp": Catalog.clampNote,
            "noiseThreshold": Catalog.noiseThresholdNote,
            "minSamples": Catalog.minSamplesNote,
            "sequence": "optional cutscene to start on the copy", "ticks": "advance the preview by 0...216000 ticks",
            "hud": "include gameplay HUD or cinematic subtitles on PNG and inline previews, default false",
            "samples": "path tracing samples per pixel, integer \(RayRenderer.sampleRange); omit for rasterization",
            "bounces": "indirect segments, integer \(RayRenderer.bounceRange), default 2; requires samples",
            "width": "integer 1...16384, default 640", "height": "integer 1...16384, default 360",
            "scale": "float 0.1...4, default 1; both images limited to 16384 per axis and 150,994,944 pixels each",
            "exposure": "float -24...24 EV, default 0", "ppm": "*.ppm tone-mapped output",
            "png": "*.png lossless tone-mapped output",
            "exr": "*.exr OpenEXR linear RGB float32 at internal resolution",
            "pfm": "*.pfm linear float HDR at internal resolution", "hdr": "*.hdr Radiance RGBE at internal resolution"
        ]),
        "profile": Operation("Benchmark a copy with rasterization and 48 kHz audio. Timings are in milliseconds.", [
            "backend": "software (default) or metal",
            "frames": "measured ticks 1...3600, default 60", "warmup": "unmeasured ticks 0...600, default 8",
            "width": "pixels, default 320", "height": "pixels, default 180",
            "move": "constant movement [right,up,forward] in m/s", "look": "constant [yaw,pitch] in radians/s"
        ]),
        "build": Operation("Run swift build in a trusted workspace; requires --allow-swiftpm.", [
            "configuration": "debug (default) | release", "product": "SwiftPM product name"
        ]),
        "test": Operation("Run swift test in a trusted workspace; requires --allow-swiftpm.", [
            "configuration": "debug (default) | release", "filter": "suite or suite/test name"
        ])
    ].merging(Catalog.projectCommands) { a, _ in a }
        .merging(Catalog.questCommands) { a, _ in a }
        .merging(Catalog.mechanicalCommands) { a, _ in a }
        .merging(Catalog.materialCommands) { a, _ in a }
        .merging(Catalog.usdCommands) { a, _ in a }
        .merging(Catalog.geometryInterchange) { a, _ in a }
        .merging(Catalog.benchmarkCommands) { a, _ in a }
        .merging(Catalog.cacheCommands) { a, _ in a }
        .merging(Catalog.authoringCommands) { a, _ in a }
        .merging(Catalog.paintCommands) { a, _ in a }
        .merging(Catalog.workCommands) { a, _ in a }
        .merging(Catalog.curveCommands) { a, _ in a }
        .merging(Catalog.driverCommands) { a, _ in a }
        .merging(Catalog.collectionCommands) { a, _ in a }
        .merging(Catalog.autonomyCommands) { a, _ in a }
        .merging(Catalog.splineCommands) { a, _ in a }
        .merging(Catalog.colliderCommands) { a, _ in a }
        .merging(Catalog.poseCommands) { a, _ in a }
        .merging(Catalog.locomotionCommands) { a, _ in a }
        .merging(Catalog.motionPathCommands) { a, _ in a }
        .merging(Catalog.shotCommands) { a, _ in a }
        .merging(Catalog.modifierCommands) { a, _ in a }
        .merging(Catalog.jointCommands) { a, _ in a }
        .merging(Catalog.rigCommands) { a, _ in a }
        .merging(Catalog.deformableCommands) { a, _ in a }
        .merging(Catalog.cellFractureCommands) { a, _ in a }
        .merging(Catalog.smokeCommands) { a, _ in a }
        .merging(Catalog.particleCommands) { a, _ in a }
        .merging(Catalog.areaLightCommands) { a, _ in a }
        .merging(Catalog.generatorCommands) { a, _ in a }
        .merging(Catalog.environmentCommands) { a, _ in a }
        .merging(Catalog.formCommands) { a, _ in a }
        .merging(Catalog.bakeCommands) { a, _ in a }
        .merging(Catalog.remeshCommands) { a, _ in a }
        .merging(Catalog.sculptCommands) { a, _ in a }
        .merging(Catalog.groomCommands) { a, _ in a }
        .merging(Catalog.compositeCommands) { a, _ in a }
}
