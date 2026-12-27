import Foundation

public struct Input: Codable, Sendable, Equatable {
    /// Local right, world up, local forward in metres/sec; yaw and pitch in radians/sec.
    public var move: V3
    public var look: V2

    public init(move: V3 = .zero, look: V2 = .zero) {
        self.move = move
        self.look = look
    }
}

public struct Entity: Codable, Sendable, Equatable {
    public var id, mesh: String
    public var position: D3
    public var scale: V3
    public var yaw: Float { didSet { if yaw != oldValue, orientation != nil { orientation = nil } } }
    public var velocity: D3
    public var spin: Float
    public var color, emission: V3
    public var metallic, roughness: Float
    public var texture, normalMap: String?
    public var parent: String?
    public var hidden, solid: Bool?
    public var animation, orm: String?
    public var clips: [AnimationKey]?
    public var pitch: Float? { didSet { if pitch != oldValue, orientation != nil { orientation = nil } } }
    public var roll: Float? { didSet { if roll != oldValue, orientation != nil { orientation = nil } } }
    /// Rotation in the parent's space as a unit quaternion. When present it
    /// is authoritative and the angles mirror it in single precision for
    /// renderers and tools. Writing an angle authors Euler rotation again.
    public var orientation: Quaternion? {
        didSet {
            guard let q = orientation else { return }
            let angles = q.euler
            let pitch = Float(angles.pitch), roll = Float(angles.roll)
            yaw = Float(angles.yaw)
            self.pitch = pitch == 0 ? nil : pitch
            self.roll = roll == 0 ? nil : roll
            // Each assignment above read as an edit of the angles and dropped
            // the quaternion. Restore it; an observer never re-enters itself.
            orientation = q
        }
    }
    public var body: Body?
    public var fracture: Fracture?
    /// Impact-triggered Voronoi cell fracture settings. Omitted when nil.
    public var cellFracture: CellFractureTrigger?
    /// Spatial force field (wind, point, vortex, turbulence, drag). Omitted when nil.
    public var forceField: ForceField?
    /// Volumetric smoke/fire simulation domain or static local fog box. Omitted when nil.
    public var smokeVolume: SmokeVolume?
    /// Emitter feeding density, temperature, fuel, and velocity into overlapping smoke domains. Omitted when nil.
    public var smokeEmitter: SmokeEmitter?
    /// Analytic area light (rectangle, disk, sphere, tube). Omitted when nil.
    public var areaLight: AreaLight?
    /// Deterministic instanced particle emitter. Omitted when nil.
    public var particles: ParticleSystem?
    public var retarget: Retarget?
    public var uv: UVMapping?
    public var surface: FootstepSurface?
    /// Optional scene material or built-in preset, independent of visual maps.
    public var physicalMaterial: String?
    /// Wall gauge of a hollow article in metres. A matching child
    /// collider transfers its contact to the whole shell for vibration.
    public var wallThickness: Float?
    /// Opt into elastic modes calculated from the rest mesh or a proxy.
    public var vibration: Vibration?
    public var audio: SoundEmitter?
    public var light: PointLight?
    public var reverb: ReverbZone?
    public var shading: ShadingModel?
    public var partShading: [Int: ShadingModel]?
    public var alphaCutoff: Float?
    public var hair: HairSettings?
    public var cloth: ClothSettings?
    public var garment: GarmentSettings?
    public var liquid: LiquidSettings?
    public var basin: BasinSettings?
    /// Cloth, rope or soft-body particles in place of a rigid shape; see Deformable.
    public var deformable: Deformable?
    /// Scene library material or preset. The inline look above overrides it; see VisualMaterial.
    public var visualMaterial: String?
    /// Inline `metallic` or `roughness` kept even at its neutral value while a
    /// material is bound, so an override can be exactly 0 or 0.7. Sorted, unique.
    public var materialOverrides: [String]?
    /// Colour texture whose texels scale `emission`, so a surface glows in a
    /// pattern. A map with no emission colour glows at its own values.
    public var emissionMap: String?
    /// Multiplies the emitted radiance of the colour and the map. Absent means 1.
    public var emissionStrength: Float?
    /// Whether the real-time renderers light the scene from this entity's
    /// glow. Absent, it does unless the entity carries its own `light`,
    /// which then stands in for it. Path tracers always carry the glow's light.
    public var emissionLight: Bool?
    /// Attach visual children in parent model rest space, not joint-local axes.
    public var joint: String?
    /// Layers, joint keys and constraints over the clip, on the world clock.
    public var poseStack: PoseStack?
    /// Shape key values on this entity, by key name, over the model's own.
    public var shapeKeys: [String: Float]?
    /// Reusable expression, viseme and capture bindings for this character.
    public var faceMap: [FaceBinding]?
    /// Makes this entity a camera that shots can look through. Never drawn.
    public var camera: CameraRig?
    /// Opt this prop into the scene's static render cells. Simulation never moves into a page.
    public var streamed: Bool?
    var fragment: FractureFragment?

    public init(id: String, mesh: String = "cube", position: D3, scale: V3 = V3(repeating: 1),
                yaw: Float = 0, velocity: D3 = .zero, spin: Float = 0, color: V3 = V3(repeating: 1),
                emission: V3 = .zero, metallic: Float = 0, roughness: Float = 0.7,
                texture: String? = nil, normalMap: String? = nil, parent: String? = nil,
                hidden: Bool? = nil, solid: Bool? = nil, animation: String? = nil, orm: String? = nil,
                pitch: Float? = nil, roll: Float? = nil, body: Body? = nil,
                surface: FootstepSurface? = nil, audio: SoundEmitter? = nil,
                shading: ShadingModel? = nil, alphaCutoff: Float? = nil) {
        self.id = id
        self.mesh = mesh
        self.position = position
        self.scale = scale
        self.yaw = yaw
        self.velocity = velocity
        self.spin = spin
        self.color = color
        self.emission = emission
        self.metallic = metallic
        self.roughness = roughness
        self.texture = texture
        self.normalMap = normalMap
        self.parent = parent
        self.hidden = hidden
        self.solid = solid
        self.animation = animation
        self.orm = orm
        self.pitch = pitch
        self.roll = roll
        self.body = body
        self.surface = surface
        self.audio = audio
        self.shading = shading
        self.alphaCutoff = alphaCutoff
    }

    var moves: Bool { velocity != .zero || spin != 0 }
    var collides: Bool { solid == true || body != nil }

    /// The built-in sphere mesh has radius one. A spherical body specifies
    /// its diameter through the smallest world scale component.
    public var visualScale: V3 {
        mesh == "sphere" && body?.shape == .sphere ? V3(repeating: scale.min() * 0.5) : scale
    }
}

/// A rejected change. The optional reason says which setting is wrong and
/// what would be accepted. Equality ignores it, so a test can compare the
/// kind of error and the entity without repeating the sentence.
public enum SceneError: Error, Equatable, CustomStringConvertible {
    case invalidEntity(String, reason: String? = nil), missingAsset(String), invalidAsset(String)
    case invalidSnapshot(reason: String?)

    public static var invalidSnapshot: SceneError { .invalidSnapshot(reason: nil) }

    /// Why the change was refused, when the throw site said.
    public var reason: String? {
        switch self {
        case .invalidEntity(_, let reason), .invalidSnapshot(let reason): reason
        case .missingAsset, .invalidAsset: nil
        }
    }

    public var description: String {
        switch self {
        case .invalidEntity(let id, let reason?): "Entity \(id): \(reason)"
        case .invalidEntity(let id, nil): "Entity \(id) has settings the scene cannot hold"
        case .missingAsset(let key): "Nothing named \(key) is registered in this scene, or it is another kind of asset"
        case .invalidAsset(let key): "Asset \(key) is invalid, or its name is reserved"
        case .invalidSnapshot(let reason): reason ?? "The scene data is invalid"
        }
    }

    public static func == (a: SceneError, b: SceneError) -> Bool {
        switch (a, b) {
        case (.invalidEntity(let x, _), .invalidEntity(let y, _)): x == y
        case (.missingAsset(let x), .missingAsset(let y)), (.invalidAsset(let x), .invalidAsset(let y)): x == y
        case (.invalidSnapshot, .invalidSnapshot): true
        default: false
        }
    }
}

/// Single-writer simulation. Pass immutable RenderScene snapshots to a rendering thread.
public final class Game {
    public static let timeStep = 1.0 / 60
    public var camera: Camera
    public private(set) var tick = 0
    public private(set) var entities: [String: Entity] = [:]
    public private(set) var seed: UInt64
    private(set) var terrain: TerrainStream?
    public var residentCount: Int { terrain?.residentCount ?? 0 }
    public var meridianAssets: [String: SceneAsset] { assets.files }
    public var terrainEnabled: Bool { terrain != nil }
    var assets = Assets() { didSet { worldPager = nil } }
    public private(set) var worldStreaming: WorldStreaming?
    var worldPager: WorldPager?

    public func setWorldStreaming(_ settings: WorldStreaming?) throws {
        try settings?.validate()
        guard worldStreaming != settings else { return }
        worldStreaming = settings
        worldPager = nil
    }

    public internal(set) var assetLinks: [String: AssetLink] = [:]
    private var remainder = 0.0
    private var levelStart: (state: Snapshot, library: Assets, motion: LocomotionPlayer?)?
    private var moving = Set<String>()
    private var renderOrder: [String]? { didSet { if renderOrder == nil { worldPager = nil } } }
    private var colliderIDs: [String]?
    var spatialIndex: ColliderIndex?
    var rainPhase = D3.zero
    var surfaceWater: Double = 0
    var cloudPhase = SIMD2<Double>.zero
    var rainField: RainField?
    var oceanSurface: OceanSurface?
    private var oceanView: (wind: V3, avatarHidden: Bool) = (.zero, false)
    var cachedBreakerBeds: BreakerBeds?
    var cachedOceanMembers: [String]?
    var oceanGrid: OceanGrid?
    var oceanState: OceanGridState?
    var oceanFrame: OceanVolumeFrame?
    var cachedOceanCovers: [String:[OceanCover.Member]]?
    var breakerStates: [Int:BreakerFlow] = [:]
    var breakerFrame: BreakerFrame?
    var emitterIDs: [String]?
    var roomIDs: [String]?
    var soundGeneration = UUID()
    var physicsSleeping = false
    var physicsRest = PhysicsRest()
    var physicsWorld = PhysicsWorld()
    let colliderShapes = ColliderShapeCache()
    var colliderMaterials: [String: PhysicalMaterial]?
    private var variants: [String: [Int: MeshVariant]] = [:]
    var modelingStage = ModelingStage()
    private var wallCount = 0
    public var hasFractures: Bool { wallCount > 0 || !mechanisms.bondNames.isEmpty }
    var cellFractureCount = 0
    var forceFieldCount = 0
    var areaLightCount = 0
    var fractureCache = FractureCache()
    var fractureEvents: [FractureEvent] = []
    var oceanSpray: [HullSplash] = []
    private var irradiance: IrradianceCache?
    var lightingMetrics: IrradianceMetrics? { irradiance?.metrics }
    /// Drop raster light history: the next scene's indirect light is traced from this state alone.
    func forgetLighting() { irradiance = nil }
    var queryCache = RayCache()
    var groomIDs: [String]?
    var groomMotion: [String: HairMotion] = [:]
    var groomRigs: [String: GroomRig] = [:]
    var groomLevels: [String: (detail: Int, geometry: RibbonGeometry)] = [:]
    var groomMeshes: [String: (fibers: Int, mesh: Mesh)] = [:]
    var clothIDs: [String]?
    var clothMotion: [String: ClothMotion] = [:]
    var clothGrids: [String: ClothGrid] = [:]
    var clothMeshes: [String: Mesh] = [:]
    var garments = GarmentRuntime()
    var wearableReports = [String: WearableContactReport]()
    var liquidIDs: [String]?
    var liquidStates: [String: LiquidState] = [:]
    var liquidMeshes: [String: [LiquidSurface.Quality: Mesh]] = [:]
    var basinIDs: [String]?
    var basinStates: [String: BasinState] = [:]
    var basinMeshes: [String: Mesh] = [:]
    var smokeVolumeCount = 0
    var smokeIDs: [String]?
    var smokeEmitterIDs: [String]?
    var smokeStates: [String: SmokeGridState] = [:]
    var smokeForceSingleThreaded = false
    var particleSystemCount = 0
    var particleIDs: [String]?
    var particleStates: [String: ParticleState] = [:]
    var deformables = DeformableRuntime()
    private var maskCache = MaskedTextures()
    /// The animated material library for the frame being built; see `presentedVisualMaterials`.
    var materialStage: [String: VisualMaterial]?

    public func worldEntity(_ id: String) -> Entity? {
        guard let entity = entities[id] else { return nil }
        if entity.parent == nil && avatar?.entity != id { return entity }
        return entity.resolved(in: entities, models: assets.models, clock: gameplayClock)
    }

    // Identical instances playing the same clip share the baked geometry and GPU buffers.
    private struct PoseKey: Hashable {
        let model: String
        let sample: PoseSample
        let binding: Retarget?
        let useControl: Bool
    }
    private enum BakedPose {
        case pending(SceneGeometryTask<[Model.Part]>)
        case ready([Model.Part])
    }
    private static let geometryCPUs = ProcessInfo.processInfo.activeProcessorCount
    private var poseTick = -1
    private var poses: [PoseKey: BakedPose] = [:]
    public internal(set) var mission: Mission? { didSet { if oldValue?.steps != mission?.steps { worldPager = nil } } }
    public internal(set) var hud: HUDLayout?
    var hudFocus = HUDFocus()
    public internal(set) var cutscenes: [String: Cutscene] = [:] {
        didSet { presentedShot = nil; colliderAnimation = nil; worldPager = nil }
    }
    /// The playing sequence with its current shot's visibility tracks.
    var presentedShot: (name: String, shot: Int?, sequence: Cutscene)?
    /// Named edits of sequences and shots, with transitions.
    public internal(set) var edits: [String: Edit] = [:]
    /// Property loops on the world clock, keyed by name.
    public internal(set) var animations: [String: SceneLoop] = [:] { didSet { colliderAnimation = nil; worldPager = nil } }
    var colliderAnimation: ColliderAnimation?
    /// Property drivers evaluated in topological order during presentation; nil when empty.
    public internal(set) var drivers: [PropertyDriver]? { didSet { worldPager = nil } }
    /// Named entity collections for visibility and locking; nil when empty.
    public internal(set) var collections: [SceneCollection]? { didSet { worldPager = nil } }
    var driverPlan: DriverPlan = .empty
    var driverStage: DriverStage?
    var evaluatingDrivers = false
    func clearPoseCache() { poses.removeAll(keepingCapacity: true) }
    public internal(set) var environmentPresets: [String: SceneEnvironment] = [:]
    public internal(set) var replay: ReplayState?
    public internal(set) var playback: CutscenePlayback? {
        didSet {
            if playback?.name != oldValue?.name { colliderAnimation = nil }
            // A paused scrub can change local animation time repeatedly
            // without advancing the simulation or expiring the tick cache.
            if poseTick == tick && playback != oldValue { poses.removeAll(keepingCapacity: true) }
            if playback?.name != oldValue?.name || playback?.tick != oldValue?.tick { invalidateOceanFrame() }
        }
    }
    var soundRevision: UInt64 = 0
    var soundEvents: [SoundEvent] = []
    public internal(set) var lastFootfall: Footfall?
    /// Recent contacts can span several simulation ticks between host audio updates.
    public internal(set) var recentFootfalls: [Footfall] = []
    public internal(set) var footstepSounds: [String: [String]] = [:]
    public internal(set) var physicalMaterials: [String: PhysicalMaterial] = [:]
    public internal(set) var footwear: String?
    /// In simulation-only mode sound comes from the running system, even
    /// if the authored scene includes sample banks or timed cue files.
    public var usesRecordedAudio = true {
        didSet {
            if oldValue != usesRecordedAudio {
                soundGeneration = UUID()
                soundRevision &+= 1
            }
        }
    }
    var recentContactSounds: [ContactSoundEvent] = []
    var fluidSoundHistory: FluidSoundHistory?
    var dragWork: [String: WaterDragWork] = [:]
    /// Offline solver settings for a simulation-cache bake. Never saved or forked.
    var simulationQuality: SimulationQuality?
    /// Sequences presented from baked caches; see SimulationPlayback.swift.
    public internal(set) var bakedPlayback: BakedPlayback?
    /// Presentation time relative to `tick` for sub-tick rendering, in
    /// -0.5..<0.5: a blended state keeps the nearer tick's counters. Cameras,
    /// curves and clips sample at the exact time; simulation never reads it.
    public internal(set) var presentationFraction: Double = 0
    /// Physics belongs to the world. A change of sky or a director key must
    /// never change the gravity used by the waves, the player, or the props.
    public var physics = WorldPhysics() {
        didSet {
            guard physics.isValid else { physics = oldValue; return }
            guard physics != oldValue else { return }
            wakePhysics()
            physicsWorld.forgetAll()
            if physics.gravity != oldValue.gravity || physics.waterDensity != oldValue.waterDensity
                || physics.airDensity != oldValue.airDensity || physics.surfaceTension != oldValue.surfaceTension
                || physics.dynamicViscosity != oldValue.dynamicViscosity {
                rainField = nil
                liquidMeshes.removeAll(keepingCapacity: true)
                basinMeshes.removeAll(keepingCapacity: true)
                if let ocean = environment.ocean { environment.ocean = physics.binding(ocean) }
                environmentPresets = environmentPresets.mapValues(physics.binding)
            }
        }
    }
    public var environment = SceneEnvironment() {
        didSet {
            if worldPager != nil && oldValue.lights != environment.lights { worldPager = nil }
            if let ocean = environment.ocean { environment.ocean = physics.binding(ocean) }
            if environment.weatherSystem == nil { surfaceWater = 0 }
            if (environment.weatherSystem == nil) != (oldValue.weatherSystem == nil) { rainField = nil }
            if environment.ocean != oldValue.ocean {
                if environment.ocean?.volume != oldValue.ocean?.volume || environment.ocean?.level != oldValue.ocean?.level {
                    oceanState = nil
                }
                invalidateOcean()
                if (environment.ocean?.spray ?? 0) <= 0 { oceanSpray.removeAll() }
                rainField = nil
                wakePhysics()
            }
        }
    }
    public private(set) var player: CharacterController?
    public internal(set) var avatar: PlayerAvatar?
    public internal(set) var locomotionPlayer: LocomotionPlayer?
    var footPoseCache: FootPoseCache?
    /// Active dependencies only. Camera evaluation may reenter with a fresh clock.
    var resolvingPoseTargets = Set<PoseDependency>()
    public var viewMode: ViewMode { player?.mode ?? .fly }
    public private(set) var contacts: [Contact] = []
    public internal(set) var joints: [String: DistanceJoint] = [:]
    /// Six-axis joints, couplings and ragdolls. See GameJoints.swift.
    var mechanisms = Mechanisms()
    public internal(set) var ragdolls: [String: Ragdoll] = [:]
    var jointMeshes: [String: (axis: V3, mesh: Mesh)] = [:]
    public internal(set) var routes: [String: ActorRoute] = [:]
    /// setTrigger and setLogic invalidate world pages when definitions change.
    /// Runtime updates to latches and timers keep the same dependencies.
    public internal(set) var triggers: [String: TriggerBinding] = [:]
    /// Gameplay components step alongside trigger bindings. Visits are transient diagnostics.
    public internal(set) var logic: [String: LogicComponent] = [:]
    public internal(set) var logicTrace: [LogicVisit] = []

    public internal(set) var slides: [String: SlidePlayback] = [:]
    public private(set) var brokenJoints: [String] = []
    /// Stable ID order; compare across ticks to detect player entry and exit.
    public var playerTriggers: [String] {
        guard let player else { return [] }
        var ids = [String]()
        let margin = D3(0.31, 0, 0.31)
        collisionIndex.visit(self, low: player.feet - margin, high: player.feet + margin + D3(0, CharacterController.height, 0)) { box in
            if box.body?.kind == .trigger && player.overlapsTrigger(box, colliders: colliderSource) { ids.append(box.id) }
        }
        return ids.sorted()
    }
    public var meshNames: [String] { (Array(assets.meshes.keys) + assets.models.keys + assets.instanceShapes.keys).sorted() }
    public var shapes: [String: ShapeRecipe] { assets.shapes }

    public func mesh(_ key: String) -> Mesh? { assets.meshes[key] }
    public func texture(_ key: String) -> Texture2D? { assets.textures[key] }
    public func environmentProbe(_ key: String) -> EnvironmentProbe? { assets.probes[key] }
    public func model(_ key: String) -> Model? { assets.models[key] }
    public func groom(_ key: String) -> HairGroom? { assets.grooms[key]?.source }
    public func sound(_ key: String) -> AudioClip? { assets.sounds[key] }

    public func modelShape(_ recipe: ShapeRecipe, as key: String) throws {
        var recipe = recipe
        // New live stacks should never accidentally extract the rest pose of a rig.
        // Scene loading still honors the extraction semantics of legacy recipes.
        if recipe.kind == "mesh", let source = recipe.source, model(source)?.hasAnimationData == true {
            guard recipe.preserveModel != false else { throw ModelingError("Keep preserveModel enabled for animated models") }
            recipe.preserveModel = true
        }
        for entity in entities.values where entity.mesh == key && entity.cloth?.valid(for: recipe) == false {
            throw SceneError.invalidEntity(entity.id, reason: "is cloth made from \(key), which must stay a plane of at most 32 segments without edits or smoothing")
        }
        if recipe.kind != "hair", let entity = entities.values.first(where: { $0.mesh == key && $0.hair != nil }) {
            throw SceneError.invalidEntity(entity.id, reason: "is hair made from \(key), which must stay a hair shape")
        }
        if recipe.curve?.splines.isEmpty != false,
           entities.values.contains(where: { $0.poseStack?.referencesCurve(key) == true })
            || cutscenes.values.contains(where: { $0.poses?.values.contains { $0.referencesCurve(key) } == true }) {
            throw ModelingError("Shape \(key) is referenced by a followPath or splineIK constraint and must remain a curve shape")
        }
        var updated = assets
        try updated.build(recipe, as: key)
        if let surface = updated.instanceShapes[key] {
            try updated.checkGeometryBudget(entities)
            for entity in entities.values.filter({ $0.mesh == key }).sorted(by: { $0.id < $1.id }) {
                try surface.validate(entity)
            }
        }
        try updated.prepareVibrations(in: entities, materials: physicalMaterials)
        // Colliders built from this shape, or from shapes that read it, must still build from the new geometry.
        let rebuilt = [key] + ShapeDependencies.dependants(of: key, in: updated.shapes)
        for id in entities.keys.sorted() where rebuilt.contains(entities[id]!.mesh) {
            try validateCollider(entities[id]!, in: entities, assets: updated)
        }
        try validateDeformables(using: rebuilt, assets: updated)
        try installShapes(updated, changed: key)
        for name in rebuilt {
            invalidateDeformations(using: name)
            refreshColliders(using: name)
        }
    }

    public init(seed: UInt64 = 1, terrain: Bool = true) {
        self.seed = seed
        self.terrain = terrain ? TerrainStream(seed: seed) : nil
        if let stream = self.terrain {
            camera = Camera(position: D3(0, stream.height(x: 0, z: 0) + 21, 0), yaw: 0.13, pitch: -0.17)
        } else {
            camera = Camera()
        }
    }

    public func groundHeight(x: Double, z: Double) -> Double? { terrain?.height(x: x, z: z) }

    public func setView(_ mode: ViewMode, at feet: D3? = nil) {
        if avatar != nil { invalidateOceanFrame() }
        if mode == .fly {
            if let avatar, let pose = drivenActor(hide: false) {
                entities[avatar.entity]?.position = pose.feet
                entities[avatar.entity]?.yaw = pose.yaw
            }
            player = nil
            lastFootfall = nil
            return
        }
        if let feet, !feet.inWorld { return }
        if feet != nil { lastFootfall = nil }
        let spawn = player == nil || feet != nil
        if player != nil && feet == nil {
            player?.mode = mode
        } else if let feet {
            player = CharacterController(mode: mode, feet: feet)
        } else if let avatar, let actor = entities[avatar.entity] {
            player = CharacterController(mode: mode, feet: actor.position)
        } else {
            let p = camera.position
            let ground = groundHeight(x: p.x, z: p.z).map { max($0, -1.25) }
            let platform = CharacterController.spawnHeight(under: p, obstacles: playerObstacles, colliders: colliderSource)
            let height = max(ground ?? -.infinity, platform ?? -.infinity)
            let y = height.isFinite ? height : max(-1e13, p.y - 1.7)
            player = CharacterController(mode: mode, feet: D3(p.x, y, p.z))
        }
        if spawn, let avatar, let actor = entities[avatar.entity] { player?.face(actor.yaw - avatar.yawOffset) }
        if spawn { locomotionPlayer?.restart() }
        updatePlayer(Input(), dt: 0)
        recordMissionStart()
    }

    var colliders: [String] {
        if let colliderIDs { return colliderIDs }
        let ids = orderedIDs.filter { entities[$0]!.collides }
        colliderIDs = ids
        return ids
    }

    private var playerObstacles: [Entity] {
        var obstacles: [Entity] = []
        obstacles.reserveCapacity(colliders.count)
        for id in colliders {
            guard entities[id]?.body?.kind != .trigger, let world = worldEntity(id) else { continue }
            // Small loose chips still collide with the environment, but can't
            // turn a navigable breach into a barrier to a walking character.
            if world.fragment != nil && world.scale.max() < 0.42 { continue }
            if world.fracture == nil { obstacles.append(world) }
            else { obstacles.append(contentsOf: fractureColliders(world)) }
        }
        return obstacles
    }

    private func updatePlayer(_ input: Input, dt: Double, carrier: Entity? = nil) {
        guard let previous = player else { return }
        var carry = D3.zero
        if let carrier, let current = worldEntity(carrier.id) {
            let arm = previous.feet - carrier.position
            let rotated = Basis(current).rotate(Basis(carrier).inverse(arm))
            carry = current.position - carrier.position + (rotated - arm)
        }
        var obstacles = [Entity]()
        var pushable = [Entity]()
        let pushing = dt > 0 && (input.move.x != 0 || input.move.z != 0)
        let reach = D3(repeating: 8)
        collisionIndex.visit(self, low: previous.feet - reach, high: previous.feet + reach) { world in
            if pushing && world.body?.kind == .dynamic {
                let offset = world.position - previous.feet
                if hypot(offset.x, offset.z) < 1 + 0.5 * D3(world.scale).norm { pushable.append(world) }
            }
            guard world.body?.kind != .trigger, world.fragment == nil || world.scale.max() >= 0.42 else { return }
            obstacles.append(world)
        }
        obstacles.sort { $0.id < $1.id }
        let field = terrain
        let local = basinBelow(previous.feet, clearance: CharacterController.step)
        let reading = local?.reading
        let water = reading.flatMap { $0.depth > BasinState.dryDepth ? $0.elevation : nil } ?? waterLevel
        let immersion = min(1, max(0, ((reading?.elevation ?? previous.feet.y) - previous.feet.y) / 1.25))
        let flow = (reading?.velocity ?? .zero) * Float(immersion * immersion)
        let basin = local.flatMap { entities[$0.id] }
        let state = local.flatMap { basinState($0.id) }
        player?.update(input: input, camera: &camera, dt: dt,
                       ground: { x, z in
                           let ground = field?.height(x: x, z: z)
                           guard let basin, let settings = basin.basin, let state,
                                 let sample = state.sample(at: basin.basinPoint(SIMD2(x,z)), settings: settings)
                           else { return ground }
                           return max(ground ?? -.infinity, basin.position.y + Double(sample.bed))
                       }, obstacles: obstacles, colliders: colliderSource,
                       waterLevel: water, carry: carry,
                       strideLengths: avatar.map { V2($0.walkStride, $0.run == nil ? $0.walkStride : $0.runStride) },
                       physics: physics, current: flow)
        if !pushable.isEmpty, let player, player.grounded { pushBodies(pushable, from: player, input: input) }
        if dt > 0 {
            if var motion = locomotionPlayer, let current = player {
                motion.advance(from: previous, to: current, carry: carry, moving: input.move.x != 0 || input.move.z != 0)
                updateLocomotionPlant(&motion, player: current, carry: carry)
                player?.synchronizePlants(motion.cursor.phase)
                locomotionPlayer = motion
            }
            recordFootfall(from: previous, input: input, carry: carry)
        }
    }

    /// Step-time writes by code that owns a collider between ticks, as the
    /// physics step owns dynamic bodies: no checks, and no cache but rest.
    func carry(_ id: String, _ change: (inout Entity) -> Void) {
        guard entities[id] != nil else { return }
        change(&entities[id]!)
        spatialIndex = nil
        physicsSleeping = false
    }

    func setMotion(_ id: String, velocity: D3, angular: V3?) {
        invalidateOceanFrame()
        entities[id]?.velocity = velocity
        entities[id]?.body?.angularVelocity = angular
        wakeIsland(of: id)
    }

    /// Studio exports a folder containing a scene and its assets. Agent scripts may
    /// instead save a scene in a subdirectory of the current project.
    @discardableResult public func openScene(at input: URL) throws -> URL {
        let (url, projectContext) = try GameProject.locate(input)
        let data = try Data(contentsOf: url)
        if let projectContext {
            try load(data, assetRoot: projectContext.root)
            return projectContext.root
        }
        let folder = url.deletingLastPathComponent()
        let project = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        struct References: Decodable { let meridianAssets: [String: SceneAsset] }
        var root = folder
        if folder.standardizedFileURL != project.standardizedFileURL {
            let references = try JSONDecoder().decode(References.self, from: data)
            for asset in references.meridianAssets.values {
                let path = try SceneAsset.resolve(asset.path, root: folder)
                if FileManager.default.fileExists(atPath: path.path) { continue }
                // An intentionally offline original must not move the scene's
                // asset root away from its local preview cache.
                if let link = asset.videoLink, link.hasLocalProxy(in: folder) { continue }
                // A project scene in Examples/ can refer to Examples/Models
                // even when opened from Finder. Only infer the parent when
                // every reference is explicitly rooted in this same folder.
                let parent = folder.deletingLastPathComponent()
                let prefix = folder.lastPathComponent + "/"
                let nested = references.meridianAssets.values.allSatisfy { item in
                    guard item.path.hasPrefix(prefix), let url = try? SceneAsset.resolve(item.path, root: parent) else { return false }
                    return FileManager.default.fileExists(atPath: url.path)
                }
                root = nested ? parent : project
                break
            }
        }
        try load(data, assetRoot: root)
        return root
    }

    /// Decode, validate and optionally warm the first scene off the caller's
    /// actor. Transfer exclusive ownership only when the whole level is ready.
    /// A host can keep drawing the current Game throughout the load.
    @concurrent public static func prepareScene(at url: URL, warmup: Bool = true) async throws
        -> sending (game: Game, assetRoot: URL) {
        try Task.checkCancellation()
        let level = Game(terrain: false)
        let root = try level.openScene(at: url)
        try Task.checkCancellation()
        if warmup {
            _ = level.scene()
            _ = level.collisionIndex
            _ = SoundScene(level)
            try Task.checkCancellation()
        }
        return (level, root)
    }

    func invalidateDeformations(using key: String) {
        invalidateOcean()
        groomRigs[key] = nil
        groomLevels[key] = nil
        for entity in entities.values where entity.mesh == key || entity.retarget?.source == key {
            // A single-part model can supply the untagged collider finish.
            if entity.collides && entity.mesh == key { wakePhysics() }
            resetHair(entity.id)
            resetCloth(entity.id)
            garments.reset(entity.id)
            if entity.deformable != nil { deformables.reset(entity.id) }
        }
    }

    @discardableResult public func register(model: Model, as key: String) -> Bool {
        registerGeometry(mesh: nil, model: model, as: key)
    }

    @discardableResult public func register(mesh: Mesh, as key: String) -> Bool {
        registerGeometry(mesh: mesh.preparingDetail(), model: nil, as: key)
    }

    private func registerGeometry(mesh: Mesh?, model: Model?, as key: String) -> Bool {
        var updated = assets
        updated.grooms[key] = nil
        updated.meshes[key] = mesh
        updated.models[key] = model
        updated.shapes[key] = nil
        updated.instanceShapes[key] = nil
        updated.files[key] = nil
        guard (try? updated.rebuildDependants(of: key)) != nil,
              (try? updated.prepareVibrations(in: entities, materials: physicalMaterials)) != nil else { return false }
        let rebuilt = [key] + ShapeDependencies.dependants(of: key, in: updated.shapes)
        guard (try? validateDeformables(using: rebuilt, assets: updated)) != nil else { return false }
        guard (try? validateConcaveSolids(using: rebuilt, assets: updated)) != nil else { return false }
        if let avatar, avatar.locomotion != nil, let actor = entities[avatar.entity], rebuilt.contains(actor.mesh) {
            do { locomotionPlayer = try updatedLocomotion(using: updated) }
            catch { return false }
        }
        for name in rebuilt where name != key { resetDeformables(using: name) }
        invalidateDeformations(using: key)
        poses.removeAll(keepingCapacity: true)
        assets = updated
        for name in rebuilt { refreshColliders(using: name) }
        return true
    }

    public func register(texture: Texture2D, as key: String) {
        if let original = assets.files[key]?.physicalMaterial {
            let bound = entities.values.filter { appearance(of: $0).texture == key && appearance(of: $0).physicalMaterial == nil }
            for object in bound { entities[object.id]?.physicalMaterial = original }
        }
        assets.textures[key] = texture
        assets.files[key] = nil
        wakePhysics()
        invalidateOcean()
    }

    public func register(sound: AudioClip, as key: String) {
        assets.sounds[key] = sound
        assets.files[key] = nil
    }

    /// Run before publishing a texture set as well as when loading a file.
    /// An inherited material can invalidate a body's density-derived mass.
    package func materialUpdates(for asset: SceneAsset, as key: String) throws -> [Entity] {
        if let material = asset.physicalMaterial, physicalMaterial(named: material) == nil {
            throw SceneError.missingAsset(material)
        }
        var updates = [Entity]()
        if asset.kind == "texture", assets.files[key]?.physicalMaterial != asset.physicalMaterial {
            var files = assets.files
            files[key] = asset
            for e in entities.values where appearance(of: e).texture == key && appearance(of: e).physicalMaterial == nil {
                updates.append(try resolvingMaterial(on: e, library: physicalMaterials, files: files))
            }
        }
        return updates
    }

    public func register(_ asset: SceneAsset, as key: String, assetRoot: URL) throws {
        try register(asset, as: key, assetRoot: assetRoot, mesh: nil, publish: {})
    }

    /// Validate geometry, pose dependencies and vibration solutions before
    /// replacing a file. Publish the in-memory assets only after a successful write.
    package func register(_ asset: SceneAsset, as key: String, assetRoot: URL, mesh: Mesh?,
                          model: Model? = nil,
                          publish: () throws -> Void) throws {
        let updates = try materialUpdates(for: asset, as: key)
        var replacement = assets
        try replacement.register(asset, as: key, root: assetRoot, preparedModel: model, preparedMesh: mesh)
        if asset.kind == "video" {
            for (name, edit) in edits { try edit.validate(name: name, sequences: cutscenes, assets: replacement, edits: edits) }
        }
        if asset.kind == "model", assets.models[key] != nil {
            try installModel(replacement, as: key, publish: publish)
        } else {
            try replacement.prepareVibrations(in: entities, materials: physicalMaterials)
            let rebuilt = [key] + ShapeDependencies.dependants(of: key, in: replacement.shapes)
            try validateDeformables(using: rebuilt, assets: replacement)
            try validateConcaveSolids(using: rebuilt, assets: replacement)
            try publish()
            assets = replacement
            for name in rebuilt { resetDeformables(using: name) }
            for updated in updates { entities[updated.id] = updated; physicsWorld.forget(updated.id) }
            if !updates.isEmpty { spatialIndex = nil }
            if asset.kind == "groom" { invalidateDeformations(using: key) }
            if asset.kind == "mesh" || asset.kind == "texture" || asset.kind == "model" {
                for name in rebuilt { refreshColliders(using: name) }
                wakePhysics()
                invalidateOcean()
            }
        }
    }

    /// Validate rig and clip dependencies before a generated GLB replaces a
    /// project file. A failed write also leaves the in-memory model untouched.
    /// Commit an edited pose clip library. Clips keep their names when their
    /// curves change, so poses cached by clip name must be baked again.
    func installPoseLibrary(_ replacement: Assets) {
        assets = replacement
        poses.removeAll(keepingCapacity: true)
        footPoseCache = nil
    }

    func installModel(_ replacement: Assets, as key: String, publish: () throws -> Void = {}) throws {
        if assets.models[key] != nil {
            try avatar?.validateHierarchy(entities, assets: replacement)
            for entity in entities.values where entity.mesh == key || entity.retarget?.source == key {
                try replacement.validate(entity)
            }
            for entity in entities.values where entity.joint != nil {
                guard entity.resolved(in: entities, models: replacement.models) != nil else {
                    throw SceneError.invalidEntity(entity.id, reason: entity.hierarchyFault(in: entities, models: replacement.models))
                }
            }
            for (name, shot) in cutscenes {
                try shot.validate(name: name, entities: entities, assets: replacement)
            }
            for (id, route) in routes { try route.validate(id, in: entities, assets: replacement) }
            if let drivers, !drivers.isEmpty {
                _ = try validateDrivers(drivers, entities: entities, assets: replacement,
                                        lights: environment.lights.count, cutscenes: cutscenes)
            }
        }
        var updated = replacement
        try updated.prepareVibrations(in: entities, materials: physicalMaterials)
        try validateConcaveSolids(using: [key], assets: updated)
        let motion = avatar.flatMap { entities[$0.entity] }?.mesh == key
            ? try updatedLocomotion(using: updated) : locomotionPlayer
        try publish()
        locomotionPlayer = motion
        assets = updated
        if drivers != nil { rebuildDriverPlan() }
        invalidateDeformations(using: key)
        refreshColliders(using: key)
        poses.removeAll(keepingCapacity: true)
    }

    /// Validate all affected masses before committing a shared material edit.
    public func setPhysicalMaterial(_ material: PhysicalMaterial?, named key: String) throws {
        guard Self.validMaterialName(key), material?.isValid != false,
              material != nil || footwear != key else { throw SceneError.invalidAsset(key) }
        var proposed = physicalMaterials
        proposed[key] = material
        guard proposed.count <= 4096 else { throw SceneError.invalidAsset(key) }
        if material == nil && assets.files.values.contains(where: { $0.physicalMaterial == key }) {
            throw SceneError.invalidAsset(key)
        }
        let users = try entities.values.filter { physicalMaterialName(of: $0) == key }.map {
            try resolvingMaterial(on: $0, library: proposed)
        }
        try assets.prepareVibrations(in: entities, materials: proposed)
        physicalMaterials = proposed
        for entity in users { entities[entity.id] = entity; physicsWorld.forget(entity.id) }
        if !users.isEmpty { wakePhysics(); spatialIndex = nil; invalidateOcean() }
    }

    public func upsert(_ entity: Entity) throws {
        let entity = try resolvingMaterial(on: entity, library: physicalMaterials)
        try validateUpsert(entity)
        try installEntity(entity)
    }

    private func validateUpsert(_ entity: Entity) throws {
        try assets.validate(entity)
        if assets.instanceShapes[entity.mesh] != nil { try assets.checkGeometryBudget(entities, replacing: entity) }
        try assets.validatePoseReferences(entity, in: entities)
        try validateCamera(entity)
        try entity.forceField?.validate(for: entity.id)
        try entity.smokeVolume?.validate(for: entity.id)
        try entity.smokeEmitter?.validate(for: entity.id)
        try entity.particles?.validate(for: entity.id)
        try entity.particles?.validateAssets(for: entity.id, in: assets)
        try entity.areaLight?.validate(for: entity.id)
        if let reason = entity.light?.linkFault {
            throw SceneError.invalidEntity(entity.id, reason: "light \(reason)")
        }
        if entity.areaLight.map({ LightLinking.isLinked(include: $0.includeCollections, exclude: $0.excludeCollections) }) == true
            || entity.light?.isLightLinked == true {
            try validateLightLinks(replacing: entity.id, entity: entity)
        }
        try entity.cellFracture?.validate(for: entity.id)
        if let interiorMat = entity.cellFracture?.options.interiorMaterial?.trimmingCharacters(in: .whitespacesAndNewlines),
           !interiorMat.isEmpty, VisualMaterial.named(interiorMat, library: assets.materials) == nil {
            throw SceneError.missingAsset(interiorMat)
        }
        if !logic.isEmpty { try validateLogicOwner(entity) }
        if triggers[entity.id] != nil && entity.body?.kind != .trigger {
            throw SceneError.invalidEntity(entity.id, reason: "has a trigger binding, so its body must stay a trigger; clear the binding first")
        }
        if !entity.canSlide && triggers.values.contains(where: {
            $0.enter?.slide?.target == entity.id || $0.exit?.slide?.target == entity.id
        }) { throw SceneError.invalidEntity(entity.id, reason: "is the target of a trigger's slide, so it must stay " + Slide.requirement) }
        if let old = entities[entity.id], old.mesh != entity.mesh || old.retarget != entity.retarget {
            for shot in cutscenes.values {
                if let keys = shot.clips?[entity.id] {
                    try assets.validateClips(keys, on: entity, through: shot.duration)
                }
                if let reaches = shot.reaches?[entity.id] {
                    try assets.validateReaches(reaches, on: entity, through: shot.duration, in: entities)
                }
                if let stack = shot.poses?[entity.id] { try assets.validatePoseStack(stack, on: entity, span: 0...Double(shot.duration)) }
            }
        }
    }

    private func installEntity(_ entity: Entity) throws {
        let old = entities.updateValue(entity, forKey: entity.id)
        do {
            try validateReplacement(entity, replacing: old)
            try validateCollider(entity, in: entities, assets: assets)
            try validateDeformable(entity)
            if entity.vibration != nil || !assets.vibrations.isEmpty {
                try assets.prepareVibrations(in: entities, materials: physicalMaterials, changing: entity.id)
            }
            if let drivers, !drivers.isEmpty, let old,
               old.mesh != entity.mesh || old.parent != entity.parent || old.poseStack != entity.poseStack
                || (old.light != nil) != (entity.light != nil) || (old.light?.cone != nil) != (entity.light?.cone != nil)
                || (old.forceField != nil) != (entity.forceField != nil)
                || (old.areaLight != nil) != (entity.areaLight != nil)
                || (old.audio != nil) != (entity.audio != nil) || old.camera != entity.camera {
                driverPlan = try validateDrivers(drivers, entities: entities, assets: assets,
                                                 lights: environment.lights.count, cutscenes: cutscenes)
            }
            if avatar?.entity == entity.id, old?.mesh != entity.mesh {
                locomotionPlayer = try updatedLocomotion(using: assets)
            }
        } catch {
            entities[entity.id] = old
            throw error
        }
        refreshBindings(entity, replacing: old)
        refreshPhysics(entity, replacing: old)
        refreshFluid(entity, replacing: old)
        refreshSmoke(entity, replacing: old)
        refreshParticles(entity, replacing: old)
    }

    // A worker can update an entire project on a small dispatch stack.
    // Keep relationship checks, deformation caches and rigid state in
    // separate call frames. No simulation cache changes until validation.
    private func validateReplacement(_ entity: Entity, replacing old: Entity?) throws {
        // Any two valid grids fit. Check larger scenes only when the grid size changes.
        if let domain = entity.smokeVolume, domain.resolution != old?.smokeVolume?.resolution, smokeVolumeCount >= 2 {
            var budget = SmokeVolume.SceneBudget()
            for other in entities.values where other.id != entity.id {
                if let volume = other.smokeVolume { try budget.include(volume, for: entity.id) }
            }
            try budget.include(domain, for: entity.id)
        }
        try validateEntityHierarchy(entity)
        try validateRelationshipChanges(entity, replacing: old)
        try validateAnimatedAncestors(entity, replacing: old)
        try validateDescendantPlacement(entity, replacing: old)
    }

    private func validateEntityHierarchy(_ entity: Entity) throws {
        if entity.parent == nil && entity.joint == nil { return }
        guard entity.resolved(in: entities, models: assets.models) != nil else {
            throw SceneError.invalidEntity(entity.id, reason: entity.hierarchyFault(in: entities, models: assets.models))
        }
    }

    private func validateRelationshipChanges(_ entity: Entity, replacing old: Entity?) throws {
        if let avatar, entity.id == avatar.entity || entity.collides || old?.parent != entity.parent {
            try avatar.validateHierarchy(entities, assets: assets)
        }
        if let old, !joints.isEmpty, old.body?.kind != entity.body?.kind || old.solid != entity.solid ||
            old.parent != entity.parent || old.moves != entity.moves || (old.fracture != nil) != (entity.fracture != nil) {
            // An edited ancestor can also change the owner of a joint's
            // fixture endpoint, even when neither endpoint was edited.
            for (name, joint) in joints { try joint.validate(name, in: entities) }
        }
        if let old, !mechanisms.joints.isEmpty { try validateMechanisms(entity, replacing: old) }
    }

    private func validateAnimatedAncestors(_ entity: Entity, replacing old: Entity?) throws {
        if !cutscenes.isEmpty || !animations.isEmpty || !routes.isEmpty {
            let hierarchyChanged = old?.parent != entity.parent || old?.body?.kind != entity.body?.kind
            let affected = hierarchyChanged ? subtree(entity.id) : [entity.id]
            let lists = cutscenes.values.compactMap(\.tracks) + animations.values.map(\.tracks)
            let motion = lists.compactMap { list -> ColliderTracks? in
                list.contains { $0.movesEntity != nil || $0.path == AnimationRegistry.kinematic.path } ? ColliderTracks(list) : nil
            }
            for plan in motion {
                do { try plan.validateTarget(entity) }
                catch { throw SceneError.invalidEntity(entity.id, reason: String(describing: error)) }
            }
            for id in affected {
                guard let child = entities[id], child.collides else { continue }
                if !routes.isEmpty && child.hasNavigatingParent(in: entities, routes: routes) {
                    throw SceneError.invalidEntity(id, reason: Self.carriedCollider("an ancestor that is navigating"))
                }
                for (name, shot) in cutscenes {
                    if let actors = shot.actors, child.hasStagedAncestor(in: entities, actors: actors) {
                        throw SceneError.invalidEntity(id, reason: Self.carriedCollider("an ancestor staged as an actor in cutscene \(name)"))
                    }
                }
                for plan in motion {
                    do { try plan.validate(child, in: entities) }
                    catch { throw SceneError.invalidEntity(id, reason: String(describing: error)) }
                }
            }
        }
    }

    private func validateDescendantPlacement(_ entity: Entity, replacing old: Entity?) throws {
        if let old, old.parent != entity.parent || old.scale != entity.scale || old.position != entity.position
            || old.pitch != entity.pitch || old.yaw != entity.yaw || old.roll != entity.roll
            || old.mesh != entity.mesh || old.joint != entity.joint {
            // Reparenting the root can overflow a descendant's depth or composed transform.
            if let invalid = subtree(entity.id).dropFirst().first(where: { worldEntity($0) == nil }) {
                throw SceneError.invalidEntity(invalid, reason: "is under \(entity.id), and after this edit "
                    + (entities[invalid]?.hierarchyFault(in: entities, models: assets.models) ?? "it cannot be placed"))
            }
        }
    }

    /// A collider moved by its parent would skip the solver: it would pass
    /// through bodies instead of pushing them.
    static func carriedCollider(_ carrier: String) -> String {
        "is solid or has a body and has \(carrier). Moving it that way would skip collisions; make it visual-only, or unparent it"
    }

    private func refreshBindings(_ entity: Entity, replacing old: Entity?) {
        if entity.streamed == true || old?.streamed == true || entity.parent != old?.parent ||
            entity.camera != old?.camera || entity.poseStack != old?.poseStack ||
            entity.deformable?.pins != old?.deformable?.pins || entity.light != old?.light ||
            entity.areaLight != old?.areaLight { worldPager = nil }
        if old == nil { renderOrder = nil }
        invalidateOcean()
        if slides[entity.id] != nil && (!entity.canSlide || entity.position != old?.position) { stopSlide(entity.id) }
        if routes[entity.id] != nil && (!entity.canNavigate || old?.position != entity.position ||
            old?.mesh != entity.mesh || old?.retarget != entity.retarget) { routes[entity.id] = nil }
        if old?.audio != entity.audio { emitterIDs = nil }
        if old?.reverb != entity.reverb { roomIDs = nil }
        if old != nil || entity.collides { spatialIndex = nil; rainField = nil }
        refreshSurfaceBindings(entity, replacing: old)
    }

    private func refreshSurfaceBindings(_ entity: Entity, replacing old: Entity?) {
        let meshChanged = old?.mesh != entity.mesh
        if meshChanged || old?.hair != entity.hair { resetHair(entity.id) }
        if meshChanged || old?.cloth != entity.cloth { rebindCloth(from: old, to: entity) }
        if meshChanged || old?.garment != entity.garment || old?.retarget != entity.retarget {
            wearableReports[entity.id] = nil
            garments.reset(entity.id)
        }
        refreshDeformable(entity, replacing: old)
        if meshChanged || (entity.pitch == nil && entity.roll == nil && entity.uv == nil) {
            variants[entity.id] = nil
        }
    }

    private func refreshFluid(_ entity: Entity, replacing old: Entity?) {
        if old?.liquid != entity.liquid {
            if let previous = old?.liquid, let next = entity.liquid, previous.matchesSeed(of: next) {
                if !previous.matchesNozzle(of: next) { liquidStates[entity.id]?.resetNozzle() }
                liquidMeshes[entity.id] = nil
            } else { resetLiquid(entity.id) }
        } else if entity.liquid != nil && old?.liquidMapping != entity.liquidMapping {
            liquidMeshes[entity.id] = nil
        }
        if old?.basin != entity.basin {
            if let previous = old?.basin, let next = entity.basin, previous.matchesSeed(of: next) {
                basinMeshes[entity.id] = nil
            } else { resetBasin(entity.id) }
        } else if entity.basin != nil && old?.liquidMapping != entity.liquidMapping {
            basinMeshes[entity.id] = nil
        }
    }

    private func refreshPhysics(_ entity: Entity, replacing old: Entity?) {
        if let old {
            let changed = old.position != entity.position || old.velocity != entity.velocity ||
                old.scale != entity.scale || old.yaw != entity.yaw || old.pitch != entity.pitch || old.roll != entity.roll
            if changed || old.body != entity.body { dragWork[entity.id] = nil }
            if old.collides != entity.collides { colliderIDs = nil }
            forgetLoads(of: entity, replacing: old)
            if changed || entity.collides || old.collides || old.spin != entity.spin || old.parent != entity.parent {
                wakePhysics()
            }
            if old.fracture != nil || old.fragment != nil { fractureCache.remove(entity.id) }
        } else {
            dragWork[entity.id] = nil
            colliderIDs = nil
            wakePhysics()
        }
        func change(_ wasPresent: Bool, _ isPresent: Bool) -> Int {
            (isPresent ? 1 : 0) - (wasPresent ? 1 : 0)
        }
        wallCount += change(old?.fracture != nil, entity.fracture != nil)
        cellFractureCount += change(old?.cellFracture != nil, entity.cellFracture != nil)
        forceFieldCount += change(old?.forceField != nil, entity.forceField != nil)
        areaLightCount += change(old?.areaLight != nil, entity.areaLight != nil)
        if old?.forceField != entity.forceField { wakePhysics() }
        if entity.moves { moving.insert(entity.id) } else { moving.remove(entity.id) }
    }

    func setVisibility(_ id: String, hidden: Bool?) {
        if let pager = worldPager, entities[id]?.streamed == true, entities[id]?.hidden != hidden,
           !pager.manifest.actionTargets.contains(id) { worldPager = nil }
        if (entities[id]?.hidden == true) != (hidden == true) {
            cachedOceanCovers = nil
            if environment.ocean?.volume != nil || visibilityAffectsBed(id) { invalidateOcean() }
            else {
                invalidateOceanFrame()
                if environment.ocean != nil { rainField = nil }
            }
        }
        entities[id]?.hidden = hidden
    }

    func setRoutePose(_ id: String, position: D3, yaw: Float) {
        entities[id]?.position = position
        entities[id]?.yaw = yaw
    }

    /// Never leave dangling mission, shot, actor or dialogue references.
    @discardableResult public func remove(_ id: String) -> Bool {
        guard entities[id] != nil else { return false }
        let keys = subtree(id)
        let removed = Set(keys)
        if let avatar, removed.contains(avatar.entity) { return false }
        guard mission?.references(anyOf: removed) != true,
              !triggers.contains(where: { !removed.contains($0.key) && $0.value.references(removed) }),
              !logicReferences(removed),
              !joints.values.contains(where: { removed.contains($0.a) || $0.b.map(removed.contains) == true }),
              !mechanismsReference(removed), !deformablesReference(removed),
              !cutscenes.values.contains(where: { $0.references(anyOf: removed) }),
              !animations.values.contains(where: { $0.references(anyOf: removed) }),
              !driversReference(anyOf: removed),
              !entities.values.contains(where: { !removed.contains($0.id) && $0.poseStack?.references(anyOf: removed) == true }),
              !entities.values.contains(where: { !removed.contains($0.id) && $0.camera?.focusTarget.map(removed.contains) == true })
        else { return false }
        for key in keys {
            if entities[key]?.fracture != nil { wallCount -= 1 }
            if entities[key]?.cellFracture != nil { cellFractureCount -= 1 }
            if entities[key]?.forceField != nil { forceFieldCount -= 1 }
            if entities[key]?.smokeVolume != nil { smokeVolumeCount -= 1 }
            smokeStates[key] = nil
            if entities[key]?.particles != nil { particleSystemCount -= 1 }
            particleStates[key] = nil
            if entities[key]?.areaLight != nil { areaLightCount -= 1 }
            fractureCache.remove(key)
            resetHair(key)
            resetCloth(key)
            garments.reset(key)
            resetLiquid(key)
            resetBasin(key)
            deformables.reset(key)
            assets.vibrations[key] = nil
            dragWork[key] = nil
            physicsWorld.forget(key)
            routes[key] = nil
            triggers[key] = nil
            logic[key] = nil
            slides[key] = nil
            entities[key] = nil
            assetLinks[key] = nil
            variants[key] = nil
            moving.remove(key)
        }
        if collections != nil { pruneCollections(removing: removed) }
        colliderIDs = nil
        spatialIndex = nil
        rainField = nil
        emitterIDs = nil
        roomIDs = nil
        wakePhysics()
        renderOrder = nil
        smokeIDs = nil
        smokeEmitterIDs = nil
        particleIDs = nil
        invalidateOcean()
        return true
    }

    /// Called before the built-in movement integrator on each fixed tick. Not part of save data.
    public var onTick: ((Game, Input) -> Void)?

    public func step(_ input: Input = Input(), ticks: Int = 1) {
        precondition(ticks >= 0)
        for _ in 0..<ticks {
            if playback?.paused == true { return }
            if let playback, playback.tick == 0 { bakedPlayback?.begin(self, sequence: playback.name) }
            FluidSoundSource.retain(self)
            let submitted = replay == nil ? input : nextReplayInput()
            let input = playback == nil ? submitted : Input()
            if let hook = onTick {
                if let bakedPlayback, bakedPlayback.playing != nil { bakedPlayback.run(hook, in: self, input: input) }
                else { hook(self, input) }
            }
            if bakedPlayback?.advance(self) == true { continue }
            if input.look != .zero {
                camera.yaw = (camera.yaw + input.look.x / 60).remainder(dividingBy: 2 * .pi)
                camera.pitch = min(.pi / 2, max(-.pi / 2, camera.pitch + input.look.y / 60))
            }
            if player == nil && input.move != .zero {
                var velocity = camera.right * input.move.x + camera.forward * input.move.z
                velocity.y += input.move.y
                let next = camera.position + D3(velocity) * Game.timeStep
                if next.inWorld { camera.position = next }
            }
            let carrier = player?.supportID.flatMap { worldEntity($0) }
            let targets = beginColliderAnimation()
            for id in moving {
                var body = entities[id]!
                if body.body?.kind != .dynamic {
                    let next = body.position + body.velocity * Game.timeStep
                    if next.inWorld { body.position = next }
                }
                body.turn(yaw: body.spin / 60)
                entities[id] = body
            }
            let sliding = Array(slides.keys)
            for id in sliding {
                var move = slides[id]!
                move.tick += 1
                let next = move.position
                let delta = next - entities[id]!.position
                entities[id]?.position = next
                // The sweep needs the prescribed velocity for this tick. Do
                // not integrate a second time or leave it on the authored body.
                entities[id]?.velocity = delta / Game.timeStep
                slides[id] = move.tick == move.slide.duration ? nil : move
                physicsSleeping = false
            }
            if !mechanisms.prescribed.isEmpty { mechanisms.prescribed.removeAll(keepingCapacity: true) }
            if !ragdolls.isEmpty { driveRagdolls() }
            if let targets { driveColliders(targets) }
            let ids = colliders
            var entries = [OceanEntry]()
            dragWork = [:]
            if environment.ocean?.volume != nil { prepareOceanVolume(advance:true) }
            brokenJoints.removeAll(keepingCapacity: true)
            let rigidFields: [EvaluatedForceField]
            if forceFieldCount > 0 {
                let now = Double(tick) * Self.timeStep
                rigidFields = activeForceFields(forRigid: true, forDeformable: false)
                if !rigidFields.isEmpty {
                    wakeBodiesForForceFields(rigidFields, ids: ids, time: now)
                }
            } else {
                rigidFields = []
            }
            physicsWorld.forceFields = rigidFields
            if smokeVolumeCount > 0 { applySmokeDragToRigidBodies(ids: ids) }
            physicsWorld.mechanism.bondPeaks.removeAll(keepingCapacity: true)
            if !physicsSleeping {
                if ids.contains(where: { entities[$0]?.body != nil }) {
                    let beds = breakerBeds, basins = physicsBasins(), surfaces = contactSurfaces()
                    let reactions: [BasinReaction]
                    let water = liveOcean
                    (contacts, physicsSleeping, brokenJoints, entries, reactions, dragWork) = Physics.step(
                        &entities, ids: ids, ground: terrain, joints: joints, mechanisms: mechanisms, rest: &physicsRest,
                        world: &physicsWorld, ocean: water, seconds: Double(tick) * Self.timeStep, beds: beds,
                        settings: simulationQuality?.physics(physics) ?? physics, basins: basins, surfaces: surfaces,
                        shapes: colliderSource)
                    if !reactions.isEmpty { applyBasinReactions(reactions) }
                    for key in brokenJoints { joints[key] = nil; jointMeshes[key] = nil }
                    if !brokenJoints.isEmpty, !mechanisms.joints.isEmpty { retireMechanisms(brokenJoints) }
                    if wallCount > 0 && !contacts.isEmpty { resolveImpacts(contacts) }
                    if cellFractureCount > 0 && !contacts.isEmpty { resolveCellFractureImpacts(contacts) }
                } else {
                    contacts.removeAll(keepingCapacity: true)
                    physicsSleeping = true
                }
            }
            if !ragdolls.isEmpty { recordRagdollSupport() }
            if !mechanisms.bondNames.isEmpty {
                let failures = advanceBonds()
                brokenJoints.append(contentsOf: failures)
            }
            if !physicsWorld.forceFields.isEmpty { physicsWorld.forceFields.removeAll(keepingCapacity: true) }
            // Preserve the accepted sweep through its final tick for the
            // tank solve. The authored collider still stops immediately.
            var slideVelocities: [String: D3] = [:]
            for id in sliding {
                if liquidIDs?.isEmpty != true { slideVelocities[id] = entities[id]?.velocity }
                entities[id]?.velocity = .zero
                if slides[id] == nil { refreshRestingShore(id) }
            }
            if let targets { captureColliders(targets) }
            let directing = playback != nil
            let previousPlayer = directing ? nil : player
            advanceRoutes()
            if player != nil {
                updatePlayer(input, dt: Game.timeStep, carrier: carrier)
                if !directing && mission != nil { advanceMission() }
            }
            tick += 1
            recordContactSounds()
            discardFinishedSounds()
            discardOldFootfalls()
            if directing { advanceCutscene(); stagedFootstep() }
            else { advanceTriggers() }
            advanceWeather()
            advanceOceanSpray(from: previousPlayer, entries: entries)
            advanceSecondaryMotion(coupleBodies: true, slideVelocities: slideVelocities)
            if let first = fractureEvents.first, tick - first.tick >= FractureEvent.lifetime {
                fractureEvents.removeAll { tick - $0.tick >= FractureEvent.lifetime }
            }
        }
    }

    /// An independent tank and sheet can solve from immutable inputs.
    /// Join both before any caller can observe, save or render this tick.
    func advanceSecondaryMotion(liquids: Bool = true, coupleBodies: Bool = false, slideVelocities: [String: D3] = [:]) {
        let overlap = Self.geometryCPUs >= 8 && !clothMotion.isEmpty
        let pending = liquids ? advanceLiquids(overlapCloth: overlap, coupleBodies: coupleBodies,
                                               slideVelocities: slideVelocities) : nil
        if liquids { advanceBasins() }
        let water = FabricWaterCache(pending: pending)
        let wearables = WearableFrame(couple: coupleBodies)
        let layers = updateGarments(water: water, frame: wearables)
        wearables.captureSheets(in: self)
        updateCloth(overlap: overlap, water: water)
        updateHair(layers: layers, frame: wearables)
        wearables.commit(to: self)
        if let pending { liquidStates[pending.id] = pending.task.finish() }
        advanceDeformables(coupleBodies: coupleBodies)
        if smokeVolumeCount > 0 { advanceSmokeVolumes() }
        if particleSystemCount > 0 { advanceParticleSystems() }
    }

    /// Interactive hosts cap catch-up after a suspend. Replays use `step` directly.
    public func advance(_ input: Input, seconds: Double) {
        guard seconds.isFinite && seconds > 0 && playback?.paused != true else { return }
        remainder += min(0.25, seconds) * 60
        let count = Int(remainder)
        remainder -= Double(count)
        step(input, ticks: count)
    }

    var orderedIDs: [String] {
        if let renderOrder { return renderOrder }
        let ids = entities.keys.sorted()
        renderOrder = ids
        return ids
    }

    var seconds: Float { Float(Double(tick) * Game.timeStep) }

    private struct MeshVariant: Sendable {
        let source, result: Mesh
        let scale: V3
        let pitch, roll: Float
        let uv: UVMapping?

        init(_ mesh: Mesh, scale: V3, pitch: Float, roll: Float, uv: UVMapping?) {
            source = mesh
            self.scale = scale
            self.pitch = pitch
            self.roll = roll
            self.uv = uv
            let mapped = uv.map { mesh.mapped($0, scale: scale) } ?? mesh
            result = pitch != 0 || roll != 0 ? mapped.applyingTransform(scale: scale, pitch: pitch, roll: roll) : mapped
        }

        func matches(_ mesh: Mesh, scale: V3, pitch: Float, roll: Float, uv: UVMapping?) -> Bool {
            source === mesh && self.scale == scale && self.pitch == pitch && self.roll == roll && self.uv == uv
        }
    }

    func draw(_ entity: Entity, mesh: Mesh, material: Material, part: Int, eye: D3) -> Draw {
        let relative = V3(entity.position - eye)
        let scale = entity.visualScale
        let pitch = entity.pitch ?? 0, roll = entity.roll ?? 0
        let tilted = pitch != 0 || roll != 0
        let mesh = stagedMesh(mesh, for: entity, part: part)
        if !tilted && entity.uv == nil {
            return staged(Draw(mesh: mesh, material: stagedMaterial(material, for: entity, part: part), offset: relative,
                               scale: scale, yaw: entity.yaw), for: entity)
        }
        let result: Mesh
        if let posed = livePose(mesh, for: entity, part: part, scale: scale, pitch: pitch, roll: roll) {
            result = posed
        } else if let variant = variants[entity.id]?[part],
           variant.matches(mesh, scale: scale, pitch: pitch, roll: roll, uv: entity.uv) {
            result = variant.result
        } else {
            let variant = MeshVariant(mesh, scale: scale, pitch: pitch, roll: roll, uv: entity.uv)
            variants[entity.id, default: [:]][part] = variant
            result = variant.result
        }
        var material = stagedMaterial(material, for: entity, part: part)
        // A strand mesh keeps its coordinates: they run along the strands.
        material.boxBlend = result.topology.strandColumns > 0 ? nil
            : BoxBlend(entity.uv, material: material, pitch: pitch, roll: roll)
        // A mapping of the entity's own moves or replaces the first set of a
        // forked mesh and not the second: read the first alone.
        if let uv = entity.uv, uv != UVMapping() { material.forked = false }
        let draw = Draw(mesh: result, material: material, offset: relative,
                        scale: tilted ? V3(repeating: 1) : scale, yaw: entity.yaw)
        return tilted ? staged(draw, for: entity, scale: scale, pitch: pitch, roll: roll) : staged(draw, for: entity)
    }

    private func poseKey(for entity: Entity, clock: PoseClock, eye: D3, fovY: Float?) -> PoseKey? {
        guard let sample = clock.sample(entity) else { return nil }
        if poseTick != tick {
            poses.removeAll(keepingCapacity: true)
            poseTick = tick
        }
        let reduced = fovY.flatMap {
            assets.models[entity.mesh]?.control?.fits(entity, eye: eye, fovY: $0, tolerance: currentEnvironment.geometryError ?? 1)
        } ?? false
        return PoseKey(model: entity.mesh, sample: sample, binding: entity.retarget, useControl: reduced)
    }

    /// Start the expensive avatar bake while assembling the rest of the scene.
    /// Ground contacts and reach targets are sampled here on the game thread.
    private func prepareAvatar(_ clock: PoseClock, camera: Camera) -> String? {
        guard Self.geometryCPUs >= 8, let avatar = clock.avatar,
              let actor = entities[avatar.id]?.resolved(in: entities, models: assets.models, clock: clock),
              actor.hidden != true, let model = assets.models[actor.mesh],
              model.parts.reduce(0, { $0 + $1.mesh.vertices.count }) >= 80_000,
              let key = poseKey(for: actor, clock: clock, eye: camera.position, fovY: camera.fovY),
              poses[key] == nil else { return nil }
        let source = key.binding.flatMap { assets.models[$0.source] }
        poses[key] = .pending(SceneGeometryTask {
            model.parts(sample: key.sample, binding: key.binding, source: source, useControl: key.useControl)
        })
        return actor.id
    }

    // The previous draw identifies large joint attachments. Resolve the current
    // pose and camera detail before starting work, then recheck at draw time.
    private func prepareGrooms(_ clock: PoseClock, camera: Camera) -> [String: SceneGeometryTask<MeshVariant>] {
        guard Self.geometryCPUs >= 12, !assets.grooms.isEmpty else { return [:] }
        let candidates = variants.compactMap { id, parts in
            (parts[0]?.source.vertices.count ?? 0) >= 64_000 ? id : nil
        }.sorted()
        var pending: [String: SceneGeometryTask<MeshVariant>] = [:]
        for id in candidates {
            guard let source = entities[id], source.joint != nil, let groom = assets.grooms[source.mesh],
                  let entity = source.resolved(in: entities, models: assets.models, clock: clock).map(appearance),
                  entity.hidden != true else { continue }
            let scale = entity.visualScale, pitch = entity.pitch ?? 0, roll = entity.roll ?? 0, uv = entity.uv
            guard pitch != 0 || roll != 0 else { continue }
            let mesh = hairMesh(entity, rest: groom.full.mesh, eye: camera.position, fovY: camera.fovY)
            guard mesh.vertices.count >= 64_000,
                  variants[id]?[0]?.matches(mesh, scale: scale, pitch: pitch, roll: roll, uv: uv) != true else { continue }
            pending[id] = SceneGeometryTask { MeshVariant(mesh, scale: scale, pitch: pitch, roll: roll, uv: uv) }
            if pending.count == 2 { break }
        }
        return pending
    }

    private func prepareLiquid(_ clock: PoseClock, camera: Camera, quality: LiquidSurface.Quality?)
        -> (id: String, quality: LiquidSurface.Quality, task: SceneGeometryTask<Mesh>)? {
        guard Self.geometryCPUs >= 8, let liquidIDs else { return nil }
        for id in liquidIDs {
            guard let tank = entities[id]?.resolved(in: entities, models: assets.models, clock: clock),
                  tank.hidden != true, let settings = tank.liquid, let state = liquidStates[id] else { continue }
            let selected = selectedLiquidQuality(for: tank, eye: camera.position, fovY: camera.fovY, override: quality)
            guard liquidMeshes[id]?[selected] == nil else { continue }
            let resolved = effectiveLiquidSettings(settings), mapping = tank.liquidMapping
            return (id, selected, SceneGeometryTask {
                LiquidSurface.mesh(state: state, settings: resolved, quality: selected, mapping: mapping)
            })
        }
        return nil
    }

    func parts(of model: Model, for entity: Entity, eye: D3, fovY: Float?) -> [Model.Part] {
        guard let key = withDriverStage({ poseKey(for: entity, clock: poseClock, eye: eye, fovY: fovY) }) else { return model.parts }
        let parts: [Model.Part]
        switch poses[key] {
        case .ready(let cached): return cached
        case .pending(let work): parts = work.finish()
        case nil:
            let source = key.binding.flatMap { assets.models[$0.source] }
            parts = model.parts(sample: key.sample, binding: key.binding, source: source, useControl: key.useControl)
        }
        poses[key] = .ready(parts)
        return parts
    }

    func draws(for entity: Entity, eye: D3? = nil, fovY: Float? = nil,
               liquidQuality: LiquidSurface.Quality? = nil, forRender: Bool = false) -> [Draw] {
        var output: [Draw] = []
        appendDraws(for: entity, eye: eye ?? viewCamera.position, fovY: fovY, liquidQuality: liquidQuality,
                    forRender: forRender, to: &output)
        return output
    }

    private func appendDraws(for source: Entity, eye: D3, fovY: Float?,
                             liquidQuality: LiquidSurface.Quality?, basinFilm: BasinFilmSource? = nil,
                             forRender: Bool = false, to output: inout [Draw]) {
        let first = output.count
        defer { ObjectMatte.tag(&output, from: first, entity: source.id) }
        if !routes.isEmpty, let route = routes[source.id], route.agent?.plan.traveler == true {
            output.append(contentsOf: route.travelerDraws(for: source, eye: eye, in: self))
            return
        }
        let library = materialStage ?? presentedVisualMaterials
        let entity = VisualMaterial.resolve(source, library: library)
        let albedo = entity.texture.flatMap { assets.textures[$0] }
        let normal = entity.normalMap.flatMap { assets.textures[$0] }
        let orm = entity.orm.flatMap { assets.textures[$0] }
        let glow = entity.emissionMap.flatMap { assets.textures[$0] }
        if entity.smokeVolume != nil { return }
        if entity.isFluid {
            let mesh: Mesh?
            var surface = Material(color: entity.liquidColor, roughness: entity.liquidRoughness,
                                   emission: entity.emitted(.zero, mapped: false), albedo: albedo, normalMap: normal,
                                   kind: .liquid, orm: orm)
            surface.emissionLight = source.lightsFromEmission
            if let liquid = entity.liquid {
                let quality = selectedLiquidQuality(for: entity, eye: eye, fovY: fovY ?? viewCamera.fovY, override: liquidQuality)
                mesh = liquidMesh(entity.id, quality: quality)
                let resolved = effectiveLiquidSettings(liquid)
                surface.liquidFrequencies = resolved.rippleFrequencies
                surface.liquidStrength = LiquidSurface.rippleStrength(rates: surface.liquidFrequencies,
                                                                      viscosity: resolved.kinematicViscosity ?? 0)
            } else {
                mesh = basinMesh(entity.id)
                surface.liquidIsOpen = true
                surface.liquidFrequencies = LiquidSurface.rippleFrequencies(gravity: Float(physics.gravity),
                                                                            density: Float(physics.waterDensity),
                                                                            surfaceTension: Float(physics.interfaceTension))
                surface.liquidStrength = LiquidSurface.rippleStrength(rates: surface.liquidFrequencies,
                                                                      viscosity: physics.kinematicViscosity)
            }
            guard let mesh else { return }
            // The reconstructed surface already owns the flow projection.
            var volume = entity
            volume.uv = nil
            output.append(draw(volume, mesh: mesh, material: surface, part: 0, eye: eye))
            if (entity.liquid?.spray ?? 0) > 0,
               let spray = liquidStates[entity.id]?.spray?.draw(tank: entity, eye: eye) {
                output.append(spray)
            }
            return
        }
        if let model = assets.models[entity.mesh] {
            let posed = parts(of: model, for: entity, eye: eye, fovY: fovY)
            let sculpted = applyingBoundMultires(posed, modelKey: entity.mesh, forRender: forRender)
            let parts = garmentParts(sculpted, model: model, entity: entity)
            for (i, part) in parts.enumerated() {
                let material = resolvedPartMaterial(part.material, part: i, entity: entity, source: source,
                                                    albedo: albedo, normal: normal, orm: orm, glow: glow, basinFilm: basinFilm)
                output.append(draw(entity, mesh: part.mesh, material: material, part: i, eye: eye))
            }
            return
        }
        if let partMaterials = assets.resolvedPartMaterials(for: entity.mesh), !partMaterials.isEmpty,
           entity.fracture == nil, entity.fragment == nil, entity.deformable == nil, entity.cloth == nil,
           assets.dynamicGuideCount(entity.mesh) == nil,
           let pieces = resolvedPartMeshes(for: entity.mesh, forRender: forRender) {
            for piece in pieces {
                let base = partMaterials.indices.contains(piece.part) ? partMaterials[piece.part].material : Material()
                let material = resolvedPartMaterial(base, part: piece.part, entity: entity, source: source,
                                                    albedo: albedo, normal: normal, orm: orm, glow: glow, basinFilm: basinFilm)
                output.append(draw(entity, mesh: piece.mesh, material: material, part: piece.part, eye: eye))
            }
            return
        }
        let isHair = assets.dynamicGuideCount(entity.mesh) != nil
        let kind = entity.shading?.kind ?? (entity.cloth != nil ? .fabric : (isHair ? .hair : .standard))
        let cutoff = entity.alphaCutoff ?? 0
        let colorMap = cutoff > 0 ? maskCache.filtered(albedo, cutoff: cutoff) : albedo
        var material = Material(color: entity.color, metallic: entity.metallic, roughness: entity.roughness,
                                emission: entity.emitted(.zero, mapped: glow != nil), albedo: colorMap, normalMap: normal,
                                kind: kind, orm: orm, alphaCutoff: cutoff, emissionMap: glow)
        VisualMaterial.applyLayers(of: source, library: library, textures: assets.textures, to: &material)
        material.emissionLight = source.lightsFromEmission
        basinFilm?.bind(&material, entity:entity, game:self)
        if entity.cloth != nil { applyFabricMoisture(to: &material, on: entity) }
        if entity.fracture != nil || entity.fragment != nil {
            output.append(contentsOf: fractureDraws(for: entity, material: material, eye: eye))
            return
        }
        if let soft = entity.deformable {
            if let drawn = deformableDraw(entity, soft, material: material, eye: eye) { output.append(drawn) }
            return
        }
        if let surface = assets.instanceShapes[entity.mesh] {
            appendGeometry(surface, for: entity, material: material, eye: eye, to: &output)
            return
        }
        let rest = shapeMesh(for: entity.mesh, forRender: forRender) ?? assets.meshes[entity.mesh]!
        let mesh: Mesh
        if entity.cloth != nil { mesh = clothMesh(entity, rest: rest) }
        else if isHair { mesh = hairMesh(entity, rest: rest, eye: eye, fovY: fovY ?? viewCamera.fovY) }
        else { mesh = rest }
        output.append(draw(entity, mesh: mesh, material: material, part: 0, eye: eye))
    }

    private func resolvedPartMaterial(_ base: Material, part: Int, entity: Entity, source: Entity,
                                      albedo: Texture2D?, normal: Texture2D?, orm: Texture2D?, glow: Texture2D?,
                                      basinFilm: BasinFilmSource?) -> Material {
        var material = base
        material.color *= entity.color
        material.emissionMap = glow ?? material.emissionMap
        material.emission = entity.emitted(material.emission, mapped: glow != nil)
        material.emissionLight = source.lightsFromEmission
        material.albedo = albedo ?? material.albedo
        material.normalMap = normal ?? material.normalMap
        material.orm = orm ?? material.orm
        if let profile = entity.partShading?[part] ?? entity.shading { material.kind = profile.kind }
        if let cutoff = entity.alphaCutoff { material.alphaCutoff = cutoff }
        if material.alphaCutoff > 0 && (albedo != nil || entity.alphaCutoff != nil) {
            material.albedo = maskCache.filtered(material.albedo, cutoff: material.alphaCutoff)
        }
        if entity.metallic != 0 { material.metallic = entity.metallic }
        if entity.roughness != 0.7 { material.roughness = entity.roughness }
        VisualMaterial.applyLayers(of: source, library: materialStage ?? presentedVisualMaterials, textures: assets.textures, to: &material)
        basinFilm?.bind(&material, entity: entity, game: self)
        if entity.garment != nil { applyFabricMoisture(to: &material, on: entity, part: part) }
        return material
    }

    private func resolvedPartMeshes(for key: String, forRender: Bool) -> [(part: Int, mesh: Mesh)]? {
        if forRender, let rendered = shapeMesh(for: key, forRender: true), assets.shapePartMeshes[key] == nil {
            return [(0, rendered)]
        }
        return assets.resolvedPartMeshes(for: key)
    }

    /// Path tracers integrate light transport themselves and can skip the raster irradiance pass.
    public func scene(indirect: Bool = true, from override: Camera? = nil,
                      liquidQuality: LiquidSurface.Quality? = nil, showAvatar: Bool = false, aspect: Float? = nil,
                      forRender: Bool = false, soloCollection: String? = nil, pinned: Set<String> = []) -> RenderScene {
        var clock = poseClock
        // An external portrait lens can see the body even when the player's
        // own first-person or retracted camera must hide it.
        if showAvatar && clock.avatar?.hidden == true { clock.avatar = drivenActor(hide: false) }
        let ownedDriverStage = hasActiveDrivers && driverStage == nil
        if ownedDriverStage {
            driverStage = computeDriverStage(clock: clock, recordEvaluations: false)
        }
        defer { if ownedDriverStage { driverStage = nil } }
        let camera = override ?? viewCamera
        var environment = currentEnvironment
        let basinFilm = orderedBasins.isEmpty ? nil : BasinFilmSource(self, eye:camera.position)
        precondition(camera.isValid)
        let illuminate = indirect && (environment.indirect ?? 0) > 0
        materialStage = presentedVisualMaterials
        defer { materialStage = nil }
        let preparingAvatar = prepareAvatar(clock, camera: camera)
        let liquid = prepareLiquid(clock, camera: camera, quality: liquidQuality)
        let grooms = prepareGrooms(clock, camera: camera)
        let breakerWind = environment.weather?.wind ?? .zero
        let waterView = (breakerWind, clock.avatar?.hidden == true)
        if oceanView != waterView {
            invalidateOceanFrame()
            oceanView = waterView
        }
        if breakerFrame?.tick != tick || breakerFrame?.camera != camera ||
            breakerFrame?.aspect != aspect || breakerFrame?.wind != breakerWind { breakerFrame = nil }
        let breakers = breakerFrame == nil ? environment.ocean.flatMap {
            prepareBreakers($0,camera:camera,wind:breakerWind)
        } : nil
        let drainage = breakers?.water
        let beds = breakerBeds
        let collectionFilter = collectionVisibilityFilter(forRender: forRender, soloCollection: soloCollection)
        let pages = forRender || soloCollection != nil ? nil : streamedWorld(camera, aspect: aspect, pinned: pinned,
                                                                          mask: collectionFilter)
        var draws = terrain?.draws(around: camera.position) ?? []
        draws.reserveCapacity(draws.count + (pages?.direct.count ?? entities.count) + (pages?.draws.count ?? 0))
        var water: (index: Int, task: SceneGeometryTask<OceanSurface>)?
        let surfaceOcean = contactOcean
        if let ocean = surfaceOcean {
            draws.removeAll { $0.material.kind == .water }
            let projection = ShoreProjection(camera:camera,aspect:aspect,level:ocean.level)
            let needsSurvey = ocean.hasCoastalSurface &&
                (oceanSurface?.viewDirection != camera.forward || oceanSurface?.eyeHeight != camera.position.y ||
                 oceanSurface?.projection != projection)
            if oceanSurface?.tick != tick || needsSurvey || oceanSurface?.origin.x != camera.position.x ||
                oceanSurface?.origin.z != camera.position.z || oceanSurface?.settings != ocean {
                let obstacles = oceanObstacles(ocean, eye: camera.position, clock: clock,
                                               forward: camera.forward, projection: projection)
                let wind = environment.weather?.wind ?? .zero
                let rings = oceanSurface?.settings.sameSpectrum(as:ocean) == true ? oceanSurface?.rings : nil
                if Self.geometryCPUs >= 8 {
                    water = (draws.count, SceneGeometryTask { [tick, oceanSpray] in
                        OceanSurface(ocean, eye: camera.position, tick: tick, impacts: oceanSpray, obstacles: obstacles,
                                     viewDirection: camera.forward, wind: wind, projection: projection,
                                     reuse: rings, concurrent: true, drainage: drainage, beds: beds)
                    })
                } else {
                    oceanSurface = OceanSurface(ocean, eye: camera.position, tick: tick, impacts: oceanSpray,
                                                obstacles: obstacles, viewDirection: camera.forward, wind: wind,
                                                projection: projection, reuse: rings, drainage: drainage, beds: beds)
                }
            }
            if water == nil, let oceanSurface { draws.append(oceanSurface.draw(eye: camera.position)) }
        }
        let visualScenery = illuminate ? terrain?.stableLightingGeometry(&draws) ?? [] : []
        let destination = playback.flatMap { current -> Camera? in
            guard let shot = cutscenes[current.name], !current.paused else { return nil }
            let future = current.tick + 48
            return future < shot.duration ? sequenceCamera(shot, at: future) : self.camera
        }
        if let terrain {
            terrain.anticipate(camera.position, destination: destination?.position)
            draws.append(contentsOf: Atmosphere.draws(camera: camera, time: seconds, player: player, field: terrain))
        }
        var flexible: [Draw] = []
        var avatarSlot: (index: Int, entity: Entity)?
        // First-person play can hide the actor until a cut. Prepare the
        // same coverage mips and maps the cut will need during initial
        // scene preparation. Never pin a full rig over an explicit budget.
        let cinematic = player != nil && !cutscenes.isEmpty && environment.textureBudgetMiB == nil
            ? avatar?.entity : nil
        var actorMaps = [Texture2D]()
        var knownMaps = Set<ObjectIdentifier>()
        var areaLights = [SceneAreaLight]()
        func keep(_ map: Texture2D?) {
            if let map, knownMaps.insert(ObjectIdentifier(map)).inserted { actorMaps.append(map) }
        }
        let cracks = crackedMembers()
        if let pages { draws.append(contentsOf: pages.draws) }
        for id in pages?.direct ?? orderedIDs {
            guard var entity = entities[id] else { continue }
            if let cinematic, entity.hidden != true {
                if id == cinematic, let model = assets.models[entity.mesh] {
                    for part in model.parts {
                        keep(part.material.albedo)
                        keep(part.material.normalMap)
                        keep(part.material.orm)
                        keep(part.material.emissionMap)
                        keep(part.material.clearcoatMap)
                        keep(part.material.sheenMap)
                        keep(part.material.transmissionMap)
                        keep(part.material.opacityMap)
                    }
                } else if entity.parent == cinematic, entity.cloth != nil || assets.grooms[entity.mesh] != nil {
                    let entity = appearance(of: entity)
                    let map = entity.texture.flatMap { assets.textures[$0] }
                    let cutoff = entity.alphaCutoff ?? 0
                    keep(cutoff > 0 ? maskCache.filtered(map, cutoff: cutoff) : map)
                    keep(entity.normalMap.flatMap { assets.textures[$0] })
                    keep(entity.orm.flatMap { assets.textures[$0] })
                }
            }
            if entity.parent == nil {
                clock.place(&entity)
            } else {
                guard let resolved = entity.resolved(in: entities, models: assets.models, clock: clock) else { continue }
                entity = resolved
            }
            if areaLightCount > 0, collectionFilter?.isHidden(id) != true, let area = entity.areaLight, area.isEnabled,
               let resolved = SceneAreaLight(id: id, light: area, entity: entity) {
                areaLights.append(resolved)
            }
            guard entity.hidden != true, entity.camera == nil, collectionFilter?.isHidden(id) != true else { continue }
            if let liquid, entity.liquid != nil, liquid.id == id {
                liquidMeshes[id, default: [:]][liquid.quality] = liquid.task.finish()
            }
            if entity.joint != nil, let work = grooms[id] { variants[id, default: [:]][0] = work.finish() }
            if let light = entity.light { environment.lights.append(light.attached(to: entity)) }
            // Flexible meshes would invalidate the indirect lighting acceleration
            // structure every tick. Direct shadows and path tracing use the posed mesh.
            if illuminate && (entity.isFluid || entity.cloth != nil || entity.garment != nil || entity.deformable != nil || assets.dynamicGuideCount(entity.mesh) != nil) {
                appendDraws(for: entity, eye: camera.position, fovY: camera.fovY,
                            liquidQuality: liquidQuality, forRender: forRender, to: &flexible)
                continue
            }
            // Keep the avatar's sorted position without waiting mid-traversal
            // for the pose. Joint attachments use the same sampled clock.
            if id == preparingAvatar {
                avatarSlot = (draws.count, entity)
                continue
            }
            appendDraws(for: entity, eye: camera.position, fovY: camera.fovY,
                        liquidQuality: liquidQuality, basinFilm: basinFilm, forRender: forRender, to: &draws)
            if let names = cracks[id] {
                appendBondCracks(names, on: entity, eye: camera.position, to: &draws)
            }
        }
        if let slot = avatarSlot {
            let actor = self.draws(for: slot.entity, eye: camera.position, fovY: camera.fovY,
                                   liquidQuality: liquidQuality, forRender: forRender)
            draws.insert(contentsOf: actor, at: slot.index)
        }
        if let water {
            let surface = water.task.finish()
            oceanSurface = surface
            draws.insert(surface.draw(eye: camera.position), at: water.index)
        }
        if illuminate {
            if irradiance == nil { irradiance = IrradianceCache() }
            let anchor = playback != nil && player != nil ? self.camera.position : nil
            irradiance?.illuminate(&draws, camera: camera, environment: environment, anchor: anchor)
            for (i, var original) in visualScenery {
                original.irradiance = draws[i].irradiance
                draws[i] = original
            }
            draws.append(contentsOf: flexible)
        } else if (environment.indirect ?? 0) == 0 { irradiance = nil }
        if let breakers {
            var pass = breakers.visuals.finish()
            if let oceanSurface { pass.anchorImpacts(on:oceanSurface,camera:camera) }
            breakerStates = pass.states
            let wake = pass.wash.flatMap { oceanSurface?.draw(eye:camera.position,wash:$0) }
            let film = pass.wetChart(over:oceanSurface?.contact?.texture,eye:camera.position)
            breakerFrame = BreakerFrame(tick:tick,camera:camera,aspect:aspect,wind:breakerWind,
                                        wake:wake,film:film,sheets:pass.draws)
        }
        if let breakerFrame {
            if let wake = breakerFrame.wake, let index = draws.firstIndex(where: { $0.material.kind == .water }) {
                draws[index] = wake
            }
            draws.append(contentsOf:breakerFrame.sheets)
        }
        if let foam = oceanSurface?.contact?.waterlineFoam { draws.append(foam) }
        if let spray = oceanSprayDraw(camera: camera) { draws.append(spray) }
        for id in orderedBasins {
            if let spray = basinSprayDraw(id, camera: camera) { draws.append(spray) }
        }
        for event in fractureEvents { event.append(to: &draws, tick: tick, camera: camera) }
        if !joints.isEmpty { appendJointDraws(to: &draws, eye: camera.position) }
        if let system = environment.weatherSystem, let bolt = system.lightning?.latest(at: tick, seed: system.seed),
           let discharge = bolt.draw(camera: camera, at: tick) { draws.append(discharge) }
        if let player, avatar == nil {
            draws.append(contentsOf: player.draws(camera: camera, cinematic: playback != nil, ground: self))
        }
        if let rain = rainDraw(camera: camera, weather: environment.weather) { draws.append(rain) }
        var particleBatches: [ParticleBatch] = []
        if particleSystemCount > 0 {
            particleBatches = buildParticleBatches(eye: camera.position, forward: camera.forward,
                                                   collectionFilter: collectionFilter)
            if !indirect {
                for batch in particleBatches { draws.append(contentsOf: batch.mergedDraws(camera: camera)) }
                particleBatches = []
            }
        }
        let activeAreas = areaLights.isEmpty ? [SceneAreaLight]() : SceneAreaLight.active(areaLights, to: camera.position)
        let volumes = smokeVolumeCount > 0 ? buildRenderVolumes(eye: camera.position, collectionFilter: collectionFilter) : []
        let authoredLights = PointLight.active(environment.lights, to: camera.position)
        let activeLights = addingFireLights(to: authoredLights, volumes: volumes, eye: camera.position)
        let resolvedLinks: (pointBits: [UInt32], areaBits: [UInt32])
        if !particleBatches.isEmpty {
            let baseCount = draws.count
            let probeMesh = Mesh(vertices: [], indices: [])
            let probeMat = Material()
            for batch in particleBatches {
                var probe = Draw(mesh: probeMesh, material: probeMat, offset: .zero)
                probe.object = ObjectMatte.id(batch.id)
                draws.append(probe)
            }
            resolvedLinks = LightLinking.resolve(draws: &draws, lights: activeLights, areaLights: activeAreas, collections: collections)
            for i in particleBatches.indices {
                particleBatches[i].lightMask = draws[baseCount + i].lightMask
            }
            draws.removeLast(particleBatches.count)
        } else {
            resolvedLinks = LightLinking.resolve(draws: &draws, lights: activeLights, areaLights: activeAreas, collections: collections)
        }
        var frame = RenderScene(camera: camera, draws: draws, sunDirection: normalized(environment.sunDirection),
                                sunColor: environment.sunColor, fogDensity: environment.fogDensity,
                                time: seconds, lights: activeLights, waterLevel: waterLevel,
                                weather: environment.weather, cloudOffset: V2(cloudPhase))
        frame.shadowRadius = camera.lens?.shadowRadius ?? environment.shadowRadius
        if !activeAreas.isEmpty { frame.areaLights = activeAreas }
        if !resolvedLinks.pointBits.isEmpty { frame.pointLightLinkBits = resolvedLinks.pointBits }
        if !resolvedLinks.areaBits.isEmpty { frame.areaLightLinkBits = resolvedLinks.areaBits }
        frame.geometryError = environment.geometryError ?? 1
        frame.emitterBudget = environment.emitterBudget ?? EmitterLights.most
        frame.textureBudgetMiB = environment.textureBudgetMiB
        frame.worldFrame = pages?.frame
        if override == nil && environment.textureBudgetMiB == nil {
            frame.upcomingCamera = playback == nil ? approachingCamera() : destination
            if let playback, !playback.paused, let shot = cutscenes[playback.name],
               (49...96).contains(shot.duration - playback.tick) {
                frame.returnCamera = self.camera
            }
        }
        frame.terrainWaterRate = Float((physics.gravity / WorldPhysics.standardGravity).squareRoot())
        frame.ocean = surfaceOcean
        if environment.ocean != nil { frame.shoreline = oceanSurface?.shoreline(film:breakerFrame?.film) }
        frame.basinFilm = basinFilm?.pack(over:frame.shoreline?.atlas)
        frame.skin = environment.skin
        if environment.ocean != nil || (environment.weather?.wetness ?? 0) > 0 {
            frame.shelters = surfaceShelters(around: camera.position)
        }
        frame.effects = environment.effects
        if let system = environment.weatherSystem {
            frame.cloudCover = system.cover(rain: environment.weather?.rain ?? 0)
            frame.flash = system.lightning?.latest(at: tick, seed: system.seed)?.brightness(at: tick) ?? 0
        }
        if let sky = environment.skyLight, let probe = assets.probes[sky.map] {
            frame.imageLighting = ImageLighting(probe: probe, sky: sky)
        }
        if player != nil && avatar == nil && !cutscenes.isEmpty { frame.residentTextures = Traveler.cinematicTextures }
        else { frame.residentTextures = actorMaps }
        frame.volumes = volumes
        if !particleBatches.isEmpty { frame.particles = particleBatches }
        return frame
    }

    struct Snapshot: Codable {
        let version: Int
        let seed: UInt64
        let terrain: Bool
        let camera: Camera
        var entities: [Entity]
        let tick: Int
        var remainder: Double
        var meridianAssets: [String: SceneAsset]
        let physics: WorldPhysics?
        var physicalMaterials: [String: PhysicalMaterial]?
        let footwear: String?
        let usesRecordedAudio: Bool?
        let environment: SceneEnvironment?
        let environmentPresets: [String: SceneEnvironment]?
        let player: CharacterController?
        let avatar: PlayerAvatar?
        var locomotion: LocomotionCursor?
        var shapes: [String: ShapeRecipe]?
        let mission: Mission?
        let hud: HUDLayout?
        let terrainEdits: [TerrainEdit]?
        let fractures: [FractureEvent]?
        let oceanSpray: [HullSplash]?
        let waterDragWork: [String: WaterDragWork]?
        let oceanVolumeState: OceanGridState?
        let groomMotion: [String: HairMotion]?
        let clothMotion: [String: ClothMotion]?
        let garmentMotion: [String: GarmentMotion]?
        let liquidStates: [String: LiquidState]?
        let basinStates: [String: BasinState]?
        var cutscenes: [String: Cutscene]?
        let playback: CutscenePlayback?
        let footstepSounds: [String: [String]]?
        let soundEvents: [SoundEvent]?
        let rainPhase: D3?
        let surfaceWater: Double?
        let cloudPhase: SIMD2<Double>?
        var joints: [String: DistanceJoint]?
        var physicsRest: PhysicsRest?
        var physicsCache: PhysicsCache?
        let replay: ReplayState?
        let routes: [String: ActorRoute]?
        let triggers: [String: TriggerBinding]?
        let logic: [String: LogicComponent]?
        let slides: [String: SlidePlayback]?
        var deformableStates: [String: DeformableState]? = nil
        var animations: [String: SceneLoop]? = nil
        var drivers: [PropertyDriver]? = nil
        var collections: [SceneCollection]? = nil
        var visualMaterials: [String: VisualMaterial]? = nil
        var poseClips: [String: PoseClip]? = nil
        var edits: [String: Edit]? = nil
        var bodyJoints: [String: Joint]? = nil
        var couplings: [String: JointCoupling]? = nil
        var ragdolls: [String: Ragdoll]? = nil
        var skeletons: [String: Skeleton]? = nil
        var bindings: [String: SkinBinding]? = nil
        /// The content key of each sculpt; the surfaces are in their files.
        var sculpts: [String: String]? = nil
        /// Landmarks and stroke counts of sculpts that have any.
        var sculptNotes: [String: SculptNotes]? = nil
        var sculptCheckpoints: [String: [String: SavedSculptCheckpoint]]? = nil
        /// Material references inherited by sculpts (and shapes exported from them).
        var sculptMaterials: [String: [SculptPartMaterial]]? = nil
        /// Compact half-float smoke grids populated only by `SimulationCache` (`nil` in `save()`).
        var smokeStates: [String: CachedSmokeGrid]? = nil
        var assetLinks: [String: AssetLink]? = nil
        var worldStreaming: WorldStreaming? = nil
        /// Per-tick events for sequential gameplay only. Never part of a scene save.
        var gameplay: BakedTick? = nil
    }

    public func save() throws -> Data { try save(startingWith: playback) }

    /// Author a launch sequence without moving the editor camera or playhead.
    public func save(startingWith playback: CutscenePlayback?) throws -> Data {
        try preparedSave(startingWith: playback)()
    }

    /// Capture the authored values on the game's owner, then encode them off that actor.
    package func preparedSave(startingWith playback: CutscenePlayback?) throws -> @Sendable () throws -> Data {
        let snapshot = try snapshot(startingWith: playback)
        return { try Self.encode(snapshot) }
    }

    static func encode(_ snapshot: Snapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(snapshot)
    }

    func snapshot(startingWith playback: CutscenePlayback?) throws -> Snapshot {
        if let playback {
            guard let shot = cutscenes[playback.name], (0..<shot.duration).contains(playback.tick) else {
                throw SceneError.invalidSnapshot(reason: "Cutscene \(playback.name) does not exist or is shorter than tick \(playback.tick)")
            }
        }
        guard camera.isValid, environment.isValid, player?.isValid != false else {
            throw SceneError.invalidSnapshot(reason: "The camera, environment or player has a setting out of range, so the scene cannot be saved")
        }
        if let sky = environment.skyLight, assets.probes[sky.map] == nil { throw SceneError.missingAsset(sky.map) }
        return Snapshot(version: 1, seed: seed, terrain: terrain != nil, camera: camera,
                                entities: orderedIDs.map { entities[$0]! }, tick: tick, remainder: remainder,
                                meridianAssets: meridianAssets, physics: physics == WorldPhysics() ? nil : physics,
                                physicalMaterials: physicalMaterials.isEmpty ? nil : physicalMaterials,
                                footwear: footwear, usesRecordedAudio: usesRecordedAudio ? nil : false,
                                environment: environment,
                                environmentPresets: environmentPresets.isEmpty ? nil : environmentPresets,
                                player: player, avatar: avatar, locomotion: locomotionPlayer?.cursor, shapes: shapes,
                                mission: mission, hud: hud, terrainEdits: terrainEdits.isEmpty ? nil : terrainEdits,
                                fractures: fractureEvents.isEmpty ? nil : fractureEvents,
                                oceanSpray: oceanSpray.isEmpty ? nil : oceanSpray,
                                waterDragWork: dragWork.isEmpty ? nil : dragWork,
                                oceanVolumeState: oceanState?.report.steps == 0 && oceanState?.edited != true ? nil : oceanState,
                                groomMotion: groomMotion.isEmpty ? nil : groomMotion,
                                clothMotion: clothMotion.isEmpty ? nil : clothMotion,
                                garmentMotion: garments.motion.isEmpty ? nil : garments.motion,
                                liquidStates: liquidStates.isEmpty ? nil : liquidStates,
                                basinStates: basinStates.isEmpty ? nil : basinStates,
                                cutscenes: cutscenes.isEmpty ? nil : cutscenes, playback: playback,
                                footstepSounds: footstepSounds.isEmpty ? nil : footstepSounds,
                                soundEvents: soundEvents.isEmpty ? nil : soundEvents,
                                rainPhase: rainPhase == .zero ? nil : rainPhase,
                                surfaceWater: surfaceWater == 0 ? nil : surfaceWater,
                                cloudPhase: tick == 0 ? nil : cloudPhase,
                                joints: joints.isEmpty ? nil : joints, physicsRest: physicsRest.isEmpty ? nil : physicsRest,
                                physicsCache: physicsWorld.saved(for: joints, mechanisms: mechanisms),
                                replay: replay, routes: routes.isEmpty ? nil : routes,
                                triggers: triggers.isEmpty ? nil : triggers, logic: logic.isEmpty ? nil : logic,
                                slides: slides.isEmpty ? nil : slides,
                                deformableStates: deformables.states.isEmpty ? nil : deformables.states,
                                animations: animations.isEmpty ? nil : animations,
                                drivers: drivers?.isEmpty == false ? drivers : nil,
                                collections: collections?.isEmpty == false ? collections : nil,
                                visualMaterials: assets.materials.isEmpty ? nil : assets.materials,
                                poseClips: assets.poseClips.isEmpty ? nil : assets.poseClips,
                                edits: edits.isEmpty ? nil : edits,
                                bodyJoints: mechanisms.joints.isEmpty ? nil : mechanisms.joints,
                                couplings: mechanisms.couplings.isEmpty ? nil : mechanisms.couplings,
                                ragdolls: ragdolls.isEmpty ? nil : ragdolls,
                                skeletons: assets.rigging.skeletons.isEmpty ? nil : assets.rigging.skeletons,
                                bindings: assets.rigging.bindings.isEmpty ? nil : assets.rigging.bindings,
                                sculpts: assets.sculptKeys(),
                                sculptNotes: assets.sculptNotes.isEmpty ? nil : assets.sculptNotes,
                                sculptCheckpoints: assets.sculptCheckpoints.isEmpty ? nil : assets.sculptCheckpoints,
                                sculptMaterials: assets.sculptMaterials.isEmpty ? nil : assets.sculptMaterials,
                                assetLinks: assetLinks.isEmpty ? nil : assetLinks, worldStreaming: worldStreaming)
    }

    public func load(_ data: Data, asProgress: Bool = false) throws {
        try restore(data, root: nil)
        if !asProgress { levelStart = nil }
    }

    /// A draft can overlay newly authored files without copying the project's
    /// immutable assets or publishing edits before the scene has been validated.
    public func load(_ data: Data, assetRoot: URL, overlay: URL? = nil) throws {
        try restore(data, root: assetRoot, overlay: overlay)
        levelStart = nil
    }

    /// Mark a host's play session after the authored level is ready. The
    /// checkpoint shares immutable resources and never nests inside save files.
    public func markLevelStart() throws {
        levelStart = (try snapshot(startingWith: playback), assets, locomotionPlayer)
    }

    /// Replay the opening, restore destructible geometry, physics and all
    /// other level state. Hosts without a start marker retain mission restart.
    @discardableResult public func playAgain() -> Bool {
        guard playback == nil, replay == nil else { return false }
        guard let levelStart else { return restartMission() }
        let state = levelStart.state
        let restored = Dictionary(uniqueKeysWithValues: state.entities.map { ($0.id, $0) })
        install(state, library: levelStart.library, restored: restored, motion: levelStart.motion)
        return true
    }

    /// An independent simulation with shared immutable model, texture and
    /// sample buffers. Host callbacks and renderer caches are intentionally local.
    public func fork(suspendingGameplay: Bool = false) throws -> sending Game {
        let copy = Game(seed: seed, terrain: false)
        copy.terrain = terrain?.fork()
        copy.install(try snapshot(startingWith: playback), library: assets, restored: entities,
                     motion: locomotionPlayer, prewarmParticles: false)
        copy.physicsWorld.changes = physicsWorld.changes
        if suspendingGameplay {
            // Stop driving the pose, but keep the exact visibility and
            // transforms at the inspection point, even mid-mission.
            copy.replay = nil
            copy.mission = nil
            copy.hud = nil
            copy.stopCutscene()
        } else { copy.levelStart = levelStart }
        copy.lastFootfall = lastFootfall
        copy.recentFootfalls = recentFootfalls
        copy.recentContactSounds = recentContactSounds
        copy.fluidSoundHistory = fluidSoundHistory
        copy.oceanFrame = oceanFrame
        if let grid=oceanGrid, let sea=environment.ocean { copy.oceanGrid=OceanGrid(grid.bed,sea:sea) }
        if !smokeStates.isEmpty { copy.smokeStates = smokeStates }
        if !particleStates.isEmpty { copy.particleStates = particleStates }
        copy.contacts = contacts
        return copy
    }

    private func restore(_ data: Data, root: URL?, overlay: URL? = nil) throws {
        try restore(JSONDecoder().decode(Snapshot.self, from: data), root: root, overlay: overlay)
    }

    /// A simulation cache restores decoded state; `sharedShapes` keeps the
    /// built shape library when the snapshot's recipes are the live ones.
    func restore(_ snapshot: Snapshot, root: URL?, overlay: URL? = nil, sharedShapes: Bool = false,
                 reuseUnchangedFiles: Bool = false, continuing sequence: BakedTick? = nil) throws {
        // Timed movie samples restore scenes on a worker stack. Keep the large
        // validation temporaries in separate frames, especially in debug builds.
        var library = try restoredLibrary(snapshot, root: root, overlay: overlay, sharedShapes: sharedShapes,
                                          reuseUnchangedFiles: reuseUnchangedFiles)
        let restored = try restoredEntities(snapshot, library: library)
        try validateRestoredState(snapshot, in: restored, library: library)
        let validatedCollections = try Self.validateCollections(snapshot.collections, in: restored)
        try library.prepareVibrations(in: restored, materials: snapshot.physicalMaterials ?? [:], loading: true)
        // Only commit after decoding, loading every file and checking all references.
        var canonical = snapshot
        canonical.collections = validatedCollections
        let motion = try Self.makeLocomotion(canonical.avatar, in: restored, assets: library, saved: canonical.locomotion)
        install(canonical, library: library, restored: restored, motion: motion, continuing: sequence)
    }

    private func corrupt(_ reason: String) -> SceneError {
        .invalidSnapshot(reason: "The saved scene is invalid: \(reason)")
    }

    private func restoredLibrary(_ snapshot: Snapshot, root: URL?, overlay: URL?, sharedShapes: Bool,
                                 reuseUnchangedFiles: Bool) throws -> Assets {
        guard snapshot.version == 1, snapshot.camera.isValid, (0..<Int.max / 2).contains(snapshot.tick),
              snapshot.replay?.isValid != false, snapshot.physics?.isValid != false,
              (snapshot.rainPhase ?? .zero).absolute.max() <= RainField.side * 0.5,
              (0...1).contains(snapshot.surfaceWater ?? 0),
              snapshot.surfaceWater == nil || snapshot.environment?.weatherSystem != nil,
              snapshot.cloudPhase.map({ abs($0.x) <= 1e15 && abs($0.y) <= 1e15 }) != false,
              (0..<1).contains(snapshot.remainder) else {
            throw corrupt("its version, camera, tick, replay, physics, rain, surface water, clouds or remainder is out of range")
        }
        let edits = snapshot.terrainEdits ?? []
        let events = snapshot.fractures ?? []
        let spray = snapshot.oceanSpray ?? []
        if let state=snapshot.oceanVolumeState {
            guard let box=snapshot.environment?.ocean?.volume, box.isValid, state.valid(box,at:snapshot.tick)
            else { throw corrupt("oceanVolumeState does not match the ocean volume") }
        }
        guard spray.isEmpty || ((snapshot.environment?.ocean?.spray ?? 0) > 0 &&
            spray.count <= HullSplash.capacity && spray.allSatisfy({ $0.valid(at: snapshot.tick) }))
        else { throw corrupt("oceanSpray needs ocean spray above 0 and at most \(HullSplash.capacity) live splashes") }
        guard (snapshot.terrain || edits.isEmpty), TerrainEdit.count(in: edits) <= TerrainEdit.maximumCount,
              edits.allSatisfy(\.isValid), events.count <= FractureEvent.capacity,
              events.allSatisfy({ $0.valid(at: snapshot.tick) }),
              zip(events, events.dropFirst()).allSatisfy({ $0.tick <= $1.tick })
        else { throw corrupt("terrainEdits or fractures are out of range, out of order, or edit a scene without terrain") }
        var library = assets
        guard snapshot.environment?.isValid != false else { throw corrupt("its environment has a setting out of range") }
        guard snapshot.player?.isValid != false, snapshot.player?.mode != .fly else {
            throw corrupt("its player must be valid and in firstPerson or thirdPerson mode")
        }
        let keepShapes = sharedShapes && root == nil && (snapshot.shapes ?? [:]) == library.shapes
        if !keepShapes { library.clearShapes() }
        if let root {
            // Library refresh stages changed files under new immutable paths.
            // Retain other in-memory edits, including unsaved sculpt surfaces.
            library.clearFiles(keeping: reuseUnchangedFiles ? snapshot.meridianAssets : [:])
            for (key, asset) in snapshot.meridianAssets where library.files[key] == nil {
                try Task.checkCancellation()
                let draft = try overlay.flatMap { dir -> URL? in
                    let path = try SceneAsset.resolve(asset.path, root: dir)
                    return FileManager.default.fileExists(atPath: path.path) ? dir : nil
                }
                try library.register(asset, as: key, root: draft ?? root)
            }
        } else if snapshot.meridianAssets != library.files {
            throw corrupt("its assets differ from the ones loaded, and no asset folder was given to load them from")
        }
        try library.restoreSculpts(snapshot.sculpts ?? [:], fromFiles: root != nil)
        try library.restoreSculptNotes(snapshot.sculptNotes ?? [:])
        try library.restoreSculptCheckpoints(snapshot.sculptCheckpoints ?? [:])
        if let sky = snapshot.environment?.skyLight, library.probes[sky.map] == nil { throw SceneError.missingAsset(sky.map) }
        if let presets = snapshot.environmentPresets {
            guard presets.count <= 128 else { throw corrupt("it has \(presets.count) environment presets; at most 128") }
            for (name, preset) in presets {
                guard preset.isValid, name.count <= 160, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { throw corrupt("environment preset \(name) is out of range, or its name is blank or over 160 characters") }
                if let sky = preset.skyLight, library.probes[sky.map] == nil { throw SceneError.missingAsset(sky.map) }
            }
        }
        let shapes = keepShapes ? [:] : snapshot.shapes ?? [:]
        for key in try ShapeDependencies.order(shapes) {
            try Task.checkCancellation()
            try library.build(shapes[key]!, as: key)
        }
        try library.restoreSculptMaterials(snapshot.sculptMaterials ?? [:])
        try library.installRigging(skeletons: snapshot.skeletons ?? [:], bindings: snapshot.bindings ?? [:], keeping: keepShapes)
        try library.installPoseClips(snapshot.poseClips ?? [:])
        let materials = snapshot.physicalMaterials ?? [:]
        guard materials.count <= 4096, materials.allSatisfy({ Self.validMaterialName($0.key) && $0.value.isValid }),
              snapshot.footwear.map({ Self.material($0, library: materials) != nil }) != false else {
            throw corrupt("physical materials need valid names and values, at most 4096, and footwear must name one")
        }
        for asset in library.files.values {
            if let key = asset.physicalMaterial, Self.material(key, library: materials) == nil {
                throw SceneError.missingAsset(key)
            }
        }
        library.materials = snapshot.visualMaterials ?? [:]
        guard library.materials.count <= 4096 else { throw corrupt("it has more than 4096 visual materials") }
        for (name, look) in library.materials {
            guard VisualMaterial.validName(name) else { throw corrupt("visual material name \(name) is blank or reserved") }
            try library.validate(look, named: name, physical: materials)
        }
        return library
    }

    private func restoredEntities(_ snapshot: Snapshot, library: Assets) throws -> [String: Entity] {
        let materials = snapshot.physicalMaterials ?? [:]
        var restored: [String: Entity] = [:]
        for saved in snapshot.entities {
            let entity = try resolvingMaterial(on: saved, library: materials, files: library.files, looks: library.materials)
            try library.validate(entity)
            guard restored.updateValue(entity, forKey: entity.id) == nil else {
                throw SceneError.invalidEntity(entity.id, reason: "appears twice in the saved scene")
            }
        }
        try library.checkGeometryBudget(restored)
        if let links = snapshot.assetLinks {
            var members = Set<String>()
            guard Set(links.values.map(\.id)).count == links.count,
                  links.allSatisfy({ name, link in
                      restored[name] != nil && link.validateIdentity(named: name, owned: &members)
                  }) else { throw corrupt("a library instance is missing or has duplicate or inconsistent identity") }
        }
        for entity in restored.values where entity.resolved(in: restored, models: library.models) == nil {
            throw SceneError.invalidEntity(entity.id, reason: entity.hierarchyFault(in: restored, models: library.models))
        }
        for id in restored.keys.sorted() { try library.validatePoseReferences(restored[id]!, in: restored) }
        for id in restored.keys.sorted() { try restored[id]!.camera?.validate(on: restored[id]!, in: restored) }
        var smokeBudget = SmokeVolume.SceneBudget()
        for id in restored.keys.sorted() {
            let entity = restored[id]!
            try entity.forceField?.validate(for: id)
            if let volume = entity.smokeVolume {
                try volume.validate(for: id)
                try smokeBudget.include(volume, for: id)
            }
            try entity.smokeEmitter?.validate(for: id)
            try entity.particles?.validate(for: id)
            try entity.particles?.validateAssets(for: id, in: library)
            try entity.areaLight?.validate(for: id)
            if let reason = entity.light?.linkFault {
                throw SceneError.invalidEntity(id, reason: "light \(reason)")
            }
            try entity.cellFracture?.validate(for: id)
            if let interiorMat = entity.cellFracture?.options.interiorMaterial?.trimmingCharacters(in: .whitespacesAndNewlines),
               !interiorMat.isEmpty, VisualMaterial.named(interiorMat, library: library.materials) == nil {
                throw SceneError.missingAsset(interiorMat)
            }
        }
        if let env = snapshot.environment {
            try validateLightLinks(replacingEnvironment: env, in: restored)
        } else {
            try validateLightLinks(replacingEnvironment: SceneEnvironment(), in: restored)
        }
        return restored
    }

    private func validateRestoredState(_ snapshot: Snapshot, in restored: [String: Entity], library: Assets) throws {
        try snapshot.worldStreaming?.validate()
        for (id, work) in snapshot.waterDragWork ?? [:] {
            guard restored[id]?.body?.displacesWater == true, work.isValid else {
                throw corrupt("waterDragWork for \(id) needs a body that displaces water")
            }
        }
        let grooms = snapshot.groomMotion ?? [:]
        for (id, motion) in grooms {
            guard let entity = restored[id], let count = library.dynamicGuideCount(entity.mesh),
                  count > 0, motion.valid(guideCount: count)
            else { throw corrupt("groomMotion for \(id) does not match its hair") }
        }
        for (id, motion) in snapshot.clothMotion ?? [:] {
            guard let entity = restored[id], entity.cloth != nil, let recipe = library.shapes[entity.mesh],
                  motion.valid(for: recipe) else { throw corrupt("clothMotion for \(id) does not match its cloth") }
        }
        let shots = snapshot.cutscenes ?? [:]
        for (id, motion) in snapshot.garmentMotion ?? [:] {
            guard let settings = restored[id]?.garment, motion.valid(for: settings) else {
                throw corrupt("garmentMotion for \(id) does not match its garment")
            }
        }
        for (id, state) in snapshot.liquidStates ?? [:] {
            guard let settings = restored[id]?.liquid, state.valid(for: settings) else {
                throw corrupt("liquidStates for \(id) does not match its liquid")
            }
        }
        for (id, state) in snapshot.basinStates ?? [:] {
            guard let settings = restored[id]?.basin, state.valid(for: settings),
                  state.hullMarks?.keys.allSatisfy({ restored[$0] != nil }) != false
            else { throw corrupt("basinStates for \(id) does not match its basin") }
        }
        let routes = snapshot.routes ?? [:]
        guard routes.values.lazy.filter({ $0.agent != nil }).count <= Self.agentLimit else {
            throw corrupt("the scene has more than \(Self.agentLimit) autonomous actors")
        }
        if let avatar = snapshot.avatar {
            try avatar.validateHierarchy(restored, assets: library)
            guard routes[avatar.entity] == nil else {
                throw SceneError.invalidEntity(avatar.entity, reason: "is both the avatar and navigating; a saved scene can hold only one")
            }
        }
        for (id, route) in routes { try route.validate(id, in: restored, assets: library) }
        if !routes.isEmpty {
            for child in restored.values where child.collides && child.hasNavigatingParent(in: restored, routes: routes) {
                throw SceneError.invalidEntity(child.id, reason: Self.carriedCollider("an ancestor that is navigating"))
            }
        }
        for entity in restored.values { try validateCollider(entity, in: restored, assets: library) }
        try Self.validateDeformables(snapshot.deformableStates, in: restored, assets: library)
        let links = snapshot.joints ?? [:]
        guard links.count <= 4096 else { throw corrupt("it has more than 4096 distance joints") }
        for (name, joint) in links { try joint.validate(name, in: restored) }
        let machinery = try Mechanisms(joints: snapshot.bodyJoints ?? [:], couplings: snapshot.couplings ?? [:],
                                       ragdolls: snapshot.ragdolls ?? [:], beside: links, in: restored, assets: library)
        guard snapshot.physicsRest?.valid(in: restored, joints: links, mechanisms: machinery, terrain: snapshot.terrain) != false,
              snapshot.physicsCache?.valid(in: restored, joints: links, mechanisms: machinery,
                                           terrain: snapshot.terrain) != false
        else { throw corrupt("its saved rest or physics cache does not match its bodies and joints") }
        try library.validateFootsteps(snapshot.footstepSounds ?? [:])
        let sounds = snapshot.soundEvents ?? []
        guard sounds.count <= 64, Set(sounds.map(\.id)).count == sounds.count else {
            throw corrupt("soundEvents holds at most 64 sounds with distinct ids")
        }
        for event in sounds {
            guard let clip = library.sounds[event.emitter.clip], event.point.inWorld, event.emitter.isValid,
                  !event.emitter.loop, event.playing(at: snapshot.tick, clip: clip) else {
                throw corrupt("sound event \(event.id) is not a one-shot sound still playing")
            }
        }
        guard shots.count <= 256 else { throw corrupt("it has more than 256 cutscenes") }
        for (name, shot) in shots {
            try shot.validate(name: name, entities: restored, assets: library)
            try Self.validateColliderControls(shot.tracks ?? [], ragdolls: snapshot.ragdolls ?? [:])
        }
        guard (snapshot.animations?.count ?? 0) <= SceneLoop.maximumCount else {
            throw corrupt("it has more than \(SceneLoop.maximumCount) animation loops")
        }
        for (name, loop) in snapshot.animations ?? [:] {
            try loop.validate(name: name, entities: restored, lights: snapshot.environment?.lights.count ?? 0,
                              materials: library.materials)
            try Self.validateColliderControls(loop.tracks, ragdolls: snapshot.ragdolls ?? [:])
        }
        if let savedDrivers = snapshot.drivers, !savedDrivers.isEmpty {
            _ = try validateDrivers(savedDrivers, entities: restored, assets: library,
                                    lights: snapshot.environment?.lights.count ?? 0, cutscenes: shots)
        }
        let cuts = snapshot.edits ?? [:]
        guard cuts.count <= 256 else { throw TrackError("At most 256 edits") }
        for (name, edit) in cuts.sorted(by: { $0.key < $1.key }) {
            try edit.validate(name: name, sequences: shots, assets: library, edits: cuts)
        }
        for (id, binding) in snapshot.triggers ?? [:] {
            try binding.validate(id, in: restored, shots: shots, assets: library)
        }
        try validateLogic(snapshot.logic, in: restored, shots: shots, assets: library)
        for (id, slide) in snapshot.slides ?? [:] { try slide.validate(id, in: restored) }
        if let current = snapshot.playback {
            guard let shot = shots[current.name], (0..<shot.duration).contains(current.tick)
            else { throw corrupt("its playback names cutscene \(current.name), which is missing or shorter than tick \(current.tick)") }
        }
        try snapshot.mission?.validate(in: restored, cutscenes: shots)
        try snapshot.hud?.validate(textures: library.textures)
    }

    func install(_ snapshot: Snapshot, library: Assets, restored: [String: Entity],
                 motion: LocomotionPlayer?, prewarmParticles: Bool = true,
                 continuing sequence: BakedTick? = nil) {
        assets = library
        worldStreaming = snapshot.worldStreaming
        worldPager = nil
        assetLinks = snapshot.assetLinks ?? [:]
        entities = restored
        moving = Set(snapshot.entities.lazy.filter(\.moves).map(\.id))
        renderOrder = nil
        smokeIDs = nil
        smokeEmitterIDs = nil
        particleIDs = nil
        colliderIDs = nil
        spatialIndex = nil
        emitterIDs = nil
        roomIDs = nil
        if sequence == nil {
            soundGeneration = UUID()
            soundRevision &+= 1
            lastFootfall = nil
            recentFootfalls.removeAll()
            recentContactSounds.removeAll()
            fluidSoundHistory = nil
        }
        dragWork = snapshot.waterDragWork ?? [:]
        footstepSounds = snapshot.footstepSounds ?? [:]
        physicalMaterials = snapshot.physicalMaterials ?? [:]
        footwear = snapshot.footwear
        usesRecordedAudio = snapshot.usesRecordedAudio ?? true
        soundEvents = snapshot.soundEvents ?? []
        rainPhase = snapshot.rainPhase ?? .zero
        rainField = nil
        colliderMaterials = nil
        variants.removeAll()
        maskCache = MaskedTextures()
        poses.removeAll()
        wallCount = snapshot.entities.lazy.filter { $0.fracture != nil }.count
        cellFractureCount = snapshot.entities.lazy.filter { $0.cellFracture != nil }.count
        forceFieldCount = snapshot.entities.lazy.filter { $0.forceField != nil }.count
        areaLightCount = snapshot.entities.lazy.filter { $0.areaLight != nil }.count
        fractureCache = FractureCache()
        queryCache = RayCache()
        irradiance = nil
        fractureEvents = snapshot.fractures ?? []
        groomMotion = snapshot.groomMotion ?? [:]
        groomIDs = nil
        groomMeshes.removeAll()
        groomRigs.removeAll()
        groomLevels.removeAll()
        clothMotion = snapshot.clothMotion ?? [:]
        garments = GarmentRuntime(motion: snapshot.garmentMotion ?? [:])
        wearableReports.removeAll()
        liquidIDs = nil
        liquidStates = snapshot.liquidStates ?? [:]
        liquidMeshes.removeAll()
        basinIDs = nil
        basinStates = snapshot.basinStates ?? [:]
        basinMeshes.removeAll()
        smokeVolumeCount = snapshot.entities.lazy.filter { $0.smokeVolume != nil }.count
        if sequence == nil { smokeStates.removeAll() }
        particleSystemCount = snapshot.entities.lazy.filter { $0.particles != nil }.count
        if sequence == nil { particleStates.removeAll() }
        deformables = DeformableRuntime(states: snapshot.deformableStates ?? [:])
        clothIDs = nil
        clothMeshes.removeAll()
        clothGrids.removeAll()
        mission = snapshot.mission
        hud = snapshot.hud
        hudFocus = HUDFocus()
        cutscenes = snapshot.cutscenes ?? [:]
        animations = snapshot.animations ?? [:]
        drivers = snapshot.drivers?.isEmpty == false ? snapshot.drivers : nil
        collections = snapshot.collections?.isEmpty == false ? snapshot.collections : nil
        driverStage = nil
        evaluatingDrivers = false
        edits = snapshot.edits ?? [:]
        playback = snapshot.playback
        replay = snapshot.replay
        routes = snapshot.routes ?? [:]
        triggers = snapshot.triggers ?? [:]
        logic = snapshot.logic ?? [:]
        logicTrace.removeAll()
        slides = snapshot.slides ?? [:]
        joints = snapshot.joints ?? [:]
        mechanisms = Mechanisms(joints: snapshot.bodyJoints ?? [:], couplings: snapshot.couplings ?? [:],
                                ragdolls: snapshot.ragdolls ?? [:])
        ragdolls = snapshot.ragdolls ?? [:]
        jointMeshes.removeAll()
        player = snapshot.player
        avatar = snapshot.avatar
        locomotionPlayer = motion
        physics = snapshot.physics ?? WorldPhysics()
        environment = snapshot.environment ?? SceneEnvironment()
        oceanState = snapshot.oceanVolumeState
        oceanSpray = snapshot.oceanSpray ?? []
        environmentPresets = (snapshot.environmentPresets ?? [:]).mapValues(physics.binding)
        physicsRest = snapshot.physicsRest ?? PhysicsRest()
        restoreSolverOutputs(sequence)
        let corrections = physicsWorld.changes
        physicsWorld = PhysicsWorld()
        physicsWorld.changes = corrections
        physicsWorld.pending = snapshot.physicsCache
        invalidateOcean()
        surfaceWater = snapshot.surfaceWater ?? 0
        camera = snapshot.camera
        tick = snapshot.tick
        cloudPhase = snapshot.cloudPhase ?? SIMD2(0.012, 0.004) * (Double(tick) * Game.timeStep)
        rebuildDriverPlan()
        recordMissionStart()
        if sequence == nil { remainder = snapshot.remainder }
        if seed != snapshot.seed || snapshot.terrain != (terrain != nil) {
            seed = snapshot.seed
            terrain = snapshot.terrain ? TerrainStream(seed: seed) : nil
        }
        let edits = snapshot.terrainEdits ?? []
        if let terrain, terrain.edits != edits { terrain.replaceEdits(edits) }
        if let sequence { sequence.apply(to: self) }
        else if prewarmParticles && particleSystemCount > 0 { prewarmParticleSystems() }
    }

    // A sleeping solver keeps its final contacts while it skips integration.
    // Resuming a bake needs those too, without publishing the old tick's sound.
    func restoreSolverOutputs(_ frame: BakedTick?) {
        contacts = frame?.contacts ?? []
        brokenJoints = frame?.brokenJoints ?? []
        physicsSleeping = frame?.sleeping ?? false
    }
}
