import Foundation
import Meridian

private struct Success<Payload: Encodable>: Encodable {
    let id: JSON?
    let ok = true
    let result: Payload
}

private struct Failure: Encodable {
    let id: JSON?
    let ok = false
    let error: Fault
}

private struct Progress: Encodable {
    let tick: Int
    let camera: Camera
    let viewMode: ViewMode
    let player: CharacterController?
    let contacts: [Contact]
    let playerTriggers: [String]
    let missionStatus: MissionStatus?
    let cutsceneStatus: CutsceneStatus?
    let lastFootfall: Footfall?
    let brokenJoints: [String]
}

private struct SoundPreview: Encodable {
    let path: String
    let sampleRate = SoundLevels.sampleRate
    let channels = 2
    let frames: Int
    let levels: SoundLevels
}

private struct ModelInfo: Encodable {
    let parts: Int
    let animations: [String]
    let animationDurations: [String: Float]
    let jointNames: [String]
}

private struct Snapshot: Encodable {
    let seed: UInt64
    let terrain: Bool
    let terrainEdits: [TerrainEdit]
    let lastDamage: DamageReport?
    let tick: Int
    let camera: Camera
    let viewMode: ViewMode
    let player: CharacterController?
    let avatar: PlayerAvatar?
    let contacts: [Contact]
    let playerTriggers: [String]
    let mission: Mission?
    let missionStatus: MissionStatus?
    let hud: HUDLayout?
    let focusedHUDChoice: Int?
    let physics: WorldPhysics
    let physicalMaterials: [String: PhysicalMaterial]
    let visualMaterials: [String: VisualMaterial]
    let footwear: String?
    let usesRecordedAudio: Bool
    let environment: SceneEnvironment
    let environmentPresets: [String: SceneEnvironment]
    let currentEnvironment: SceneEnvironment
    let gameplayCamera: Camera
    let cutscenes: [String: Cutscene]
    let animations: [String: SceneLoop]
    let cutsceneStatus: CutsceneStatus?
    let lastFootfall: Footfall?
    let recentFootfalls: [Footfall]
    let footstepSounds: [String: [String]]
    let replay: ReplayState?
    let routes: [String: ActorRoute]
    let triggers: [String: TriggerBinding]
    let logic: [String: LogicComponent]
    let logicTrace: [LogicVisit]
    let slides: [String: SlidePlayback]
    let sleepingBodyCount: Int
    let joints: [String: DistanceJoint]
    let bodyJoints: [String: Joint]
    let jointStates: [String: JointState]
    let couplings: [String: JointCoupling]
    let ragdolls: [String: Ragdoll]
    let brokenJoints: [String]
    let entities: [String: Entity]
    let entityCount: Int
    let assets: [String: SceneAsset]
    let meshNames: [String]
    let models: [String: ModelInfo]
    let shapes: [String: ShapeRecipe]
    let residentCount: Int
    let frame: FrameMetrics?
}

/// A single, sequential agent connection. Requests share one game until reset or load.
public final class AgentSession {
    public static let maximumRequestBytes = 1_048_576

    let workspace: URL
    var link: ProjectLink?
    /// A scheduler or idle worker only needs the manifest and the board.
    /// Load the actual scene on the first operation that needs its assets.
    var pendingProject: (path: String, project: GameProject)?
    var draftFiles: URL?
    var root: URL { draftFiles ?? link?.project.root ?? pendingProject?.project.root ?? workspace }
    let catalog: Catalog
    private let encoder = JSONEncoder()
    var game = Game()
    private var renderer = AgentRenderer()
    var sculptDesk = SculptDesk()
    var groomDesk = GroomDesk()
    var lastDamage: DamageReport?
    var frame: FrameMetrics?
    var paintCanvases: [PaintCanvasEntry] = []
    var onRender: ((HDRFrame, RenderSettings, Game?) throws -> Void)?
    var onSound: ((Data) -> Void)?
    /// A finished PNG to show, such as a movie's contact sheet.
    var onPicture: ((Data) -> Void)?

    /// Enable SwiftPM only for a trusted package: manifests, plugins and tests execute code.
    public init(workspace: URL, allowSwiftPM: Bool = false, project: String? = nil, deferScene: Bool = false) throws {
        var directory: ObjCBool = false
        guard workspace.isFileURL, FileManager.default.fileExists(atPath: workspace.path, isDirectory: &directory),
              directory.boolValue else { throw Fault("Workspace must be an existing directory") }
        self.workspace = workspace.standardizedFileURL.resolvingSymlinksInPath()
        catalog = Catalog(swiftPMEnabled: allowSwiftPM)
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let project {
            if deferScene { pendingProject = try (project, GameProject(opening: workspaceURL(project))) }
            else { try openProject(project) }
        }
    }

    /// Accepts one JSON object. Command errors are normal responses, not thrown errors.
    public func execute(_ request: Data) throws -> (ok: Bool, response: Data) {
        var id: JSON?
        do {
            guard request.count <= Self.maximumRequestBytes else { throw Fault("Request exceeds 1 MiB") }
            guard let fields = try? JSONDecoder().decode([String: JSON].self, from: request) else {
                throw Fault("Expected one JSON object", code: "invalidJSON")
            }
            switch fields["id"] {
            case .string, .integer, .unsigned, nil: id = fields["id"]
            default: throw Fault("id must be a string or integer")
            }
            let args = Arguments(fields: fields)
            let op = try args.string("op")
            guard let operation = catalog.operations[op] else { throw Fault("Unknown op: \(op); use schema") }
            try operation.validate(args)
            let result = try perform(op, args)
            return (true, try encodeSuccess(result, id: id))
        } catch {
            let fault = error as? Fault ?? Fault(String(describing: error), code: "operationFailed")
            return (false, try encoder.encode(Failure(id: id, error: fault)))
        }
    }

    private func encodeSuccess(_ payload: some Encodable, id: JSON?) throws -> Data {
        try encoder.encode(Success(id: id, result: payload))
    }

    func changed(_ result: some Encodable) -> any Encodable {
        frame = nil
        return result
    }

    private func didLoadGame(details: Bool = true) -> any Encodable {
        clearSceneHistory()
        if details { return snapshot }
        return progress
    }

    func clearSceneHistory() {
        pendingProject = nil
        frame = nil
        lastDamage = nil
        groomDesk = GroomDesk()
        sculptDesk = SculptDesk()
        renderer = AgentRenderer()
    }

    func perform(_ op: String, _ a: Arguments) throws -> any Encodable {
        if let (place, value) = JSON.object(a.fields).oversized() {
            throw Fault("\(place) is \(value), beyond the ±\(Float.greatestFiniteMagnitude) a 32-bit float holds")
        }
        // A worker may feed another session a list of scene commands. Keep
        // that outer call off the much larger stack frame for game values.
        if Catalog.workCommands[op] != nil { return try workOperation(op, a) }
        if Catalog.benchmarkCommands[op] != nil { return try solverCommand(op, a) }
        if let pendingProject, !["schema", "createProject", "linkProject", "readScript"].contains(op) {
            try openProject(pendingProject.path)
        }
        if Catalog.projectCommands[op] != nil { return try projectOperation(op, a) }
        if Catalog.questCommands[op] != nil { return try questOperation(op, a) }
        if Catalog.curveCommands[op] != nil { return try curveOperation(op, a) }
        if Catalog.driverCommands[op] != nil { return try driverOperation(op, a) }
        if Catalog.collectionCommands[op] != nil { return try collectionOperation(op, a) }
        if Catalog.autonomyCommands[op] != nil { return try autonomyOperation(op, a) }
        if Catalog.splineCommands[op] != nil { return try splineOperation(op, a) }
        if Catalog.colliderCommands[op] != nil { return try colliderOperation(op, a) }
        if Catalog.formCommands[op] != nil { return try formOperation(op, a) }
        if Catalog.remeshCommands[op] != nil { return try remeshOperation(op, a) }
        if Catalog.sculptCommands[op] != nil { return try sculptOperation(op, a, renderer: renderer) }
        if Catalog.poseCommands[op] != nil { return try poseOperation(op, a) }
        if Catalog.locomotionCommands[op] != nil { return try locomotionOperation(op, a) }
        if Catalog.motionPathCommands[op] != nil { return try motionPathOperation(op, a) }
        if Catalog.rigCommands[op] != nil { return try rigOperation(op, a) }
        if Catalog.shotCommands[op] != nil { return try shotOperation(op, a) }
        if Catalog.compositeCommands[op] != nil { return try compositeOperation(op, a, renderer: renderer) }
        if Catalog.cacheCommands[op] != nil { return try cacheOperation(op, a) }
        if Catalog.jointCommands[op] != nil { return try jointOperation(op, a) }
        if Catalog.deformableCommands[op] != nil { return try deformableOperation(op, a) }
        if Catalog.cellFractureCommands[op] != nil { return try cellFractureOperation(op, a, renderer: renderer) }
        if Catalog.smokeCommands[op] != nil { return try smokeOperation(op, a) }
        if Catalog.particleCommands[op] != nil { return try particleOperation(op, a) }
        if Catalog.areaLightCommands[op] != nil { return try areaLightOperation(op, a) }
        if Catalog.generatorCommands[op] != nil { return try generatorOperation(op, a) }
        if op == "put" { return try putEntity(a) }
        return try sceneOperation(op, a)
    }

    /// Entity edits are the hot path for concurrent authoring drafts.
    /// Keep nested graph validation off the general command switch's stack.
    private func putEntity(_ args: Arguments) throws -> any Encodable {
        let entity = try editedEntity(args)
        if let fault = game.colliderFault(for: entity) { throw Fault(fault.message) }
        try game.upsert(entity)
        return changed(game.entities[entity.id])
    }

    private func sceneOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        switch op {
        case "schema": return catalog
        case "physics":
            let reset = try a.bool("reset", default: false)
            var physics = reset ? WorldPhysics() : game.physics
            physics.gravity = try a.double("gravity", default: physics.gravity, in: 0...100)
            physics.waterDensity = try a.double("waterDensity", default: physics.waterDensity, in: 1...20_000)
            physics.dynamicViscosity = try a.patch("dynamicViscosity", physics.dynamicViscosity)
            guard (0...1000).contains(physics.dynamicViscosity ?? 0) else { throw Fault("Use dynamic viscosity in 0...1000 Pa·s") }
            physics.airTemperature = try a.double("airTemperature", default: physics.airTemperature, in: -90...100)
            physics.airPressure = try a.double("airPressure", default: physics.airPressure, in: 1000...500_000)
            physics.reflectionPaths = try a.integer("reflectionPaths", default: physics.reflectionPaths)
            guard (0...4).contains(physics.reflectionPaths) else { throw Fault("Use 0...4 reflected paths per impact") }
            physics.surfaceTension = try a.patch("surfaceTension", physics.surfaceTension)
            guard (0...1).contains(physics.interfaceTension) else { throw Fault("Surface tension must be in 0...1 N/m") }
            physics.characterGravityScale = try a.double("characterGravityScale", default: physics.characterGravityScale, in: 0...10)
            physics.substeps = try a.integer("substeps", default: physics.substeps)
            physics.velocityIterations = try a.integer("velocityIterations", default: physics.velocityIterations)
            physics.positionIterations = try a.integer("positionIterations", default: physics.positionIterations)
            guard physics.isValid else { throw Fault("Use 1...16 substeps, 1...64 velocity iterations and 1...48 position iterations") }
            let recordings = try a.bool("usesRecordedAudio", default: reset ? true : game.usesRecordedAudio)
            let footwear = try a.mapName("footwear", keeping: reset ? nil : game.footwear)
            if game.physics != physics || game.usesRecordedAudio != recordings || game.footwear != footwear {
                try game.setFootwear(footwear)
                game.physics = physics
                game.usesRecordedAudio = recordings
                frame = nil
            }
            var fields = try JSONDecoder().decode([String: JSON].self, from: encoder.encode(physics))
            fields["usesRecordedAudio"] = .bool(recordings)
            fields["footwear"] = footwear.map(JSON.string) ?? .null
            fields["airDensity"] = .real(physics.airDensity)
            fields["soundSpeed"] = .real(physics.soundSpeed)
            fields["liquidSoundSpeed"] = .real(physics.liquidSoundSpeed)
            fields["interfaceTension"] = .real(physics.interfaceTension)
            fields["kinematicViscosity"] = .real(physics.kinematicViscosity)
            return fields
        case "physicalMaterial": return try physicalMaterial(a)
        case "material": return try material(a)
        case "exportUSD": return try exportUSD(a)
        case "importUSD": return try importUSD(a)
        case "importFBX", "exportFBX", "importAlembic", "exportAlembic": return try geometryInterchange(op, a)
        case "acoustics":
            return try MechanicalReport(previewGame(a), filter: a.optionalString("name"))
        case "vibrationReport":
            let direction: V3 = try a.vector("direction", default: V3(0,1,0))
            guard direction != .zero else { throw Fault("Expected a nonzero strike direction") }
            guard let data = try previewGame(a).vibrationReport(a.string("name"), at: a.fields["point"]?.vector("point"),
                                                                direction: direction) else {
                throw Fault("Enable put.vibration on the structure before requesting its modes")
            }
            return data
        case "acousticPath":
            let world = try previewGame(a)
            return try world.acousticPath(from: a.vector("from", default: world.viewCamera.position),
                                          to: a.vector("to", default: .zero), excluding: a.optionalString("name"))
        case "fluidContact":
            return try previewGame(a).fluidContact(at: a.vector("point", default: .zero))
        case "fluidImpulse":
            let point: D3 = try a.vector("point", default: .zero)
            guard try game.applyFluidImpulse(at: point, momentum: a.vector("impulse", default: .zero),
                                             radius: a.float("radius", default: 0)) else {
                throw Fault("Use a nonzero impulse in a wet basin, particle liquid or 3D ocean cell.")
            }
            return changed(game.fluidContact(at: point))
        case "bodyReport":
            let preview = try previewGame(a)
            guard let owner = try preview.dynamicOwner(of: a.string("name")), let report = preview.bodyReport(owner)
            else { throw Fault("Expected a dynamic body or one of its fixtures") }
            return report
        case "weatherReport":
            return try previewGame(a).weatherReport
        case "clothReport":
            let preview = try previewGame(a)
            guard let report = try preview.clothReport(a.string("name")) else { throw Fault("No cloth on this entity") }
            return report
        case "liquidReport":
            let preview = try previewGame(a)
            guard let report = try preview.liquidReport(a.string("name")) else { throw Fault("No liquid on this entity") }
            return report
        case "basinReport":
            guard let report = try previewGame(a).basinReport(a.string("name")) else { throw Fault("No basin on this entity") }
            return report
        case "basinSample":
            let worldXZ: SIMD2<Double> = try a.vector("xz", default: .zero)
            return try previewGame(a).basinSample(a.string("name"), at: worldXZ)
        case "adjustBasin":
            let id = try a.string("name")
            let volume = try a.double("volume", default: 0, in: -1e12...1e12)
            let velocity: V2 = try a.vector("velocity", default: .zero)
            guard volume != 0 || velocity != .zero else { throw Fault("Supply a nonzero volume or XZ velocity change") }
            let actual = try game.adjustBasin(id, at: a.vector("xz", default: .zero), radius: a.float("radius", default: 0),
                                              volume: volume, velocity: velocity)
            return changed(["appliedVolume": actual])
        case "bakeBasinBed":
            let id = try a.string("name")
            let sources = try a.fields["sources"] == nil ? [] : a.strings("sources")
            try game.bakeBasinBed(id, from: sources, terrain: a.bool("terrain", default: false))
            return changed(game.basinReport(id))
        case "stirLiquid":
            let id = try a.string("name")
            try game.stirLiquid(id, at: a.vector("point", default: .zero), velocity: a.vector("velocity", default: .zero),
                                radius: a.float("radius", default: 0))
            return changed(game.liquidReport(id))
        case "oceanVolumeReport": return try previewGame(a).oceanVolumeReport()
        case "oceanVolumeSample":
            let point:D3 = try a.vector("point",default:.zero)
            return try previewGame(a).oceanVolumeSample(at:point)
        case "oceanSample":
            let (p,ahead) = try oceanPoint(a)
            let withContact=try a.bool("includeContact",default:false)
            if game.environment.ocean?.volume != nil || (withContact && game.environment.ocean?.hasCoastalSurface == true) {
                return try previewGame(a).oceanSample(x: p.x, z: p.y, includeContact: withContact)
            }
            return game.environment.ocean?.sample(x: p.x, z: p.y, seconds: Double(game.tick + ahead) * Game.timeStep)
        case "oceanSurvey": return try oceanSurvey(a)
        case "previewAsset": return try previewAsset(a, renderer: renderer)
        case "renderMovie": return try renderMovie(a)
        case "movieReport": return try movieReport(a)
        case "renderJob": return try renderJob(a)
        case "writeDeepEXR": return try writeDeepEXR(a)
        case "generateMaterial": return try generateMaterial(a)
        case "generateTexture": return try generateTexture(a)
        case "bakeDetail": return try bakeDetail(a)
        case "generateEnvironment", "captureEnvironment": return try environmentCommand(op, a)
        case "generateMesh": return try generateMesh(a)
        case "inspectMesh", "repairMesh", "decimateMesh", "unwrapMesh", "booleanMesh": return try meshTool(op, a)
        case "paintSurface", "paintStrokes", "paintInfo", "flattenPaint": return try paintCommand(op, a, renderer: renderer)
        case "retopologizeMesh": return try retopologizeMesh(a)
        case "retopologyTarget": return try retopologyTarget(a)
        case "retopologyInfo": return try retopologyInfo(a)
        case "refineModel": return try refineModel(a)
        case "paintTexture": return try paintTexture(a)
        case "generateHairAtlas": return try generateHairAtlas(a)
        case "writeGroom": return try writeGroom(a)
        case "growGroom", "groomStrokes", "groomPreview": return try groomCommand(op, a, renderer: renderer)
        case "bakeORM": return try bakeORM(a)
        case "exportModel": return try exportModel(a)
        case "writeMesh": return try writeMesh(a)
        case "writeScript": return try writeScript(a)
        case "reset":
            let seed: UInt64
            switch a.fields["seed"] {
            case nil: seed = 1
            case .unsigned(let u): seed = u
            case .integer(let i) where i >= 0: seed = UInt64(i)
            default: throw Fault("seed must be a nonnegative integer")
            }
            game = try Game(seed: seed, terrain: a.bool("terrain", default: true))
            return didLoadGame()
        case "view":
            guard let mode = try ViewMode(rawValue: a.string("mode")) else { throw Fault("Unknown view mode") }
            let feet: D3? = try a.fields["feet"]?.vector("feet")
            if let feet {
                guard mode != .fly, CharacterController(mode: mode, feet: feet).isValid else {
                    throw Fault("feet must be a valid player position in firstPerson or thirdPerson mode")
                }
            }
            game.setView(mode, at: feet)
            return changed(progress)
        case "avatar":
            if a.fields["entity"] == .null {
                try game.setAvatar(nil)
                return changed(JSON.null)
            }
            let avatar = try PlayerAvatar(entity: a.string("entity"), idle: a.string("idle"), walk: a.string("walk"),
                                          run: a.optionalString("run"), air: a.optionalString("air"),
                                          leftFoot: a.optionalString("leftFoot"), rightFoot: a.optionalString("rightFoot"),
                                          walkStride: a.float("walkStride", default: 1.36), runStride: a.float("runStride", default: 2.68),
                                          yawOffset: a.float("yawOffset", default: .pi),
                                          groundFeet: a.fields["groundFeet"] == nil ? nil : try a.bool("groundFeet", default: false))
            try game.setAvatar(avatar)
            return changed(avatar)
        case "jointPosition":
            let view = try previewGame(a)
            guard let point = try view.jointPosition(a.string("joint"), on: a.string("name")) else {
                throw Fault("No animated joint by that name", code: "notFound")
            }
            return point
        case "ground":
            let xz = try a.vector("xz", default: SIMD2<Double>.zero)
            guard Camera(position: D3(xz.x, 0, xz.y)).isValid else { throw Fault("Coordinates outside world") }
            return ["height": game.groundHeight(x: xz.x, z: xz.y)]
        case "terrainHabitat", "placeStreet": return try landscapeOperation(op, a)
        case "terrainPoint":
            let (uv, aspect) = try screenPoint(a)
            guard let point = game.terrainPoint(uv: uv, aspect: aspect) else { return JSON.null }
            return point
        case "sculpt":
            let edit = try terrainEdit(a, center: "xz")
            try game.sculpt(edit)
            return changed(edit)
        case "replaceTerrainEdits":
            let values = try a.array("edits")
            guard values.count <= TerrainEdit.maximumCount else { throw Fault("Too many terrain edits") }
            let edits = try Catalog.edit.decode(values, at: "edits") { try terrainEdit($0, center: "center") }
            try game.replaceTerrainEdits(edits)
            return changed(["count": edits.count])
        case "camera":
            guard game.viewMode == .fly else { throw Fault("Switch to fly mode to edit the camera; use step.look to turn a player") }
            var camera = game.camera
            camera.lens = try a.patch("lens", camera.lens, schema: Catalog.lens)
            camera.position = try a.vector("position", default: camera.position)
            camera.yaw = try a.float("yaw", default: camera.yaw)
            camera.pitch = try a.float("pitch", default: camera.pitch)
            camera.fovY = try a.float("fovY", default: camera.fovY)
            if let height = a.fields["orthographicHeight"] {
                if height == .null { camera.orthographicHeight = nil }
                else { camera.orthographicHeight = try a.float("orthographicHeight", default: 1) }
            }
            camera.near = try a.float("near", default: camera.near)
            camera.far = try a.float("far", default: camera.far)
            guard camera.isValid else { throw Fault("Invalid camera position, projection, angles or clipping planes") }
            game.camera = camera
            return changed(camera)
        case "environment":
            let environment = try editedEnvironment(a)
            try game.validateLightLinks(replacingEnvironment: environment)
            game.environment = environment
            return changed(environment)
        case "environmentPreset":
            let name = try a.string("name")
            switch try a.string("action") {
            case "store": try game.storeEnvironment(as: name)
            case "apply": try game.applyEnvironment(named: name)
            case "remove": game.removeEnvironment(named: name)
            default: throw Fault("Use store, apply or remove")
            }
            return changed(game.environmentPresets.keys.sorted())
        case "preRoll":
            let ticks = try a.integer("ticks", default: 90)
            try game.preRoll(ticks: ticks, liquids: a.bool("liquids", default: true))
            return changed(["settledTicks": ticks, "worldTick": game.tick])
        case "shape":
            let recipe = try shapeRecipe(a)
            try game.modelShape(recipe, as: a.string("name"))
            return changed(try noted(recipe, shape: a.string("name")))
        case "editMeshes":
            let ids = try a.strings("objects")
            let part: Int? = try a.patch("part", nil)
            let edits: [PolyEdit] = try a.patch("edits", nil) ?? []
            let privateCopies = try a.bool("singleUser", default: false)
            return changed(try game.editMeshes(ids, part: part, singleUser: privateCopies, edits: edits))
        case "shapeEdits": return try shapeEdits(a)
        case "geometryInfo": return try geometryInfo(a)
        case "geometryEdit": return try geometryEdit(a)
        case "sketchInfo", "sketchEdit", "exportSTL": return try sketchCommand(op, a)
        case "shapeTopology": return try shapeTopology(a)
        case "uvLayout": return try uvLayout(a)
        case "shapeRename", "shapeRemove", "shapeDependencies", "shapeModifiers": return try modifierCommand(op, a)
        case "exportOBJ":
            let path = try a.string("path")
            let url = try file(path, suffix: ".obj")
            let text = try a.bool("polygons", default: false) ? try polygonOBJ(a) : try exportMesh(a).exportOBJ()
            try text.write(to: url, atomically: true, encoding: .utf8)
            return ["path": path]
        case "asset":
            let key = try a.string("name")
            let asset = try SceneAsset(kind: a.string("kind"), path: expanded(a.string("path")),
                                       surface: a.patch("surface", nil),
                                       physicalMaterial: a.mapName("physicalMaterial", keeping: nil))
            let source = try SceneAsset.resolve(asset.path, root: root)
            let base = FileManager.default.fileExists(atPath: source.path) ? root : link?.project.root ?? root
            try game.register(asset, as: key, assetRoot: base)
            return changed(asset)
        case "world":
            return try WorldPose(entity: worldEntity(a.string("name")))
        case "presented":
            let name = try a.string("name")
            guard let entity = game.presentedEntity(name) else { throw Fault("No entity named \(name)", code: "notFound") }
            return entity
        case "cast":
            return try game.castSegment(from: a.vector("from", default: .zero), to: a.vector("to", default: .zero),
                                        excluding: a.mapName("excluding", keeping: nil),
                                        includeTriggers: a.bool("includeTriggers", default: false)) as ColliderHit?
        case "findPath":
            return try game.findPath(from: a.vector("from", default: .zero), to: a.vector("to", default: .zero),
                                     cellSize: a.double("cellSize", default: 0.55, in: 0.2...1.5),
                                     maxExpanded: a.integer("maxExpanded", default: 4096))
        case "navigate":
            let name = try a.string("name")
            guard game.entities[name] != nil else { throw Fault("Unknown actor \(name)", code: "notFound") }
            if a.fields["to"] == .null {
                game.stopNavigation(name)
                return changed(JSON.null)
            }
            let path = try game.navigate(name, to: a.vector("to", default: .zero),
                                         speed: a.double("speed", default: 2.2, in: 0.05...12),
                                         yawOffset: a.float("yawOffset", default: 0),
                                         walkClip: a.mapName("walkClip", keeping: nil),
                                         idleClip: a.mapName("idleClip", keeping: nil))
            return changed(path)
        case "logic":
            let owner = try a.string("name")
            try game.setLogic(a.logicGraph(), on: owner)
            return changed(game.logic[owner])
        case "trigger":
            let id = try a.string("name")
            let binding: TriggerBinding? = try a.patch("binding", nil, schema: Catalog.triggerInput)
            try game.setTrigger(binding, on: id)
            return changed(binding)
        case "slide":
            let id = try a.string("name")
            guard game.entities[id] != nil else { throw Fault("Unknown object \(id)", code: "notFound") }
            if a.fields["to"] == .null { game.stopSlide(id) }
            else {
                try game.slide(Slide(target: id, to: a.vector("to", default: .zero), duration: a.integer("duration", default: 60)))
            }
            return changed(game.slides[id])
        case "cutscene":
            let name = try a.string("name")
            var sequence: Cutscene? = try a.patch("timeline", nil, schema: Catalog.timeline)
            // Keys other operations wrote (cameraMove, curves, poses) survive a timeline that leaves them out.
            let old = game.cutscenes[name]
            let kept = sequence != nil && sequence?.tracks == nil && old?.tracks?.isEmpty == false
            if sequence?.tracks == nil { sequence?.tracks = old?.tracks }
            if sequence?.tracks?.isEmpty == true { sequence?.tracks = nil }
            if sequence != nil { sequence?.poses = old?.poses }
            if sequence != nil { sequence?.handoffs = old?.handoffs }
            do { try game.setCutscene(sequence, named: name) }
            catch let error as TrackError where kept {
                throw Fault("\(error.message). The tracks were kept from the earlier timeline; send tracks to replace them, or [] to drop them")
            }
            return changed(game.cutscenes[name])
        case "director":
            try direct(a)
            return changed(game.cutsceneStatus)
        case "replay":
            if let path = try a.mapName("path", keeping: nil) {
                let url = try file(path, suffix: ".json")
                try game.playReplay(JSONDecoder().decode(GameReplay.self, from: Data(contentsOf: url)))
            } else { game.stopReplay() }
            return changed(game.replay)
        case "animate":
            let name = try a.string("name")
            try game.playAnimation(a.mapName("clip", keeping: nil), on: name,
                                   fadeTicks: a.integer("fadeTicks", default: 0), speed: a.float("speed", default: 1),
                                   offset: a.float("offset", default: 0), loop: a.bool("loop", default: true))
            return changed(game.entities[name]?.clips)
        case "footsteps":
            guard let bank: [String: [String]] = try a.patch("bank", nil) else { throw Fault("Expected a footstep bank") }
            try game.setFootstepSounds(bank)
            return bank
        case "playSound":
            let clip = try a.string("clip")
            try game.playSound(clip, at: a.vector("position", default: .zero), gain: a.float("gain", default: 1),
                               pitch: a.float("pitch", default: 1), referenceDistance: a.float("referenceDistance", default: 1),
                               maxDistance: a.float("maxDistance", default: 50), occlusion: a.bool("occlusion", default: true))
            return ["clip": clip]
        case "pick":
            let (uv, aspect) = try screenPoint(a)
            guard let name = game.pick(uv: uv, aspect: aspect) else { return JSON.null }
            return game.presentedEntity(name) as Entity?
        case "surfaceHit":
            let (uv, aspect) = try screenPoint(a)
            return game.surfaceHit(uv: uv, aspect: aspect)
        case "oceanHit":
            struct Probe: Encodable {
                let tick: Int
                let target: OceanTarget
                let sample: OceanSample
            }
            let (uv,aspect) = try screenPoint(a)
            let preview = try previewGame(a)
            guard let target = preview.oceanTarget(uv:uv,aspect:aspect),
                  let sample = preview.oceanSample(x:target.point.x,z:target.point.z,includeContact:true)
            else { return JSON.null }
            return Probe(tick:preview.tick,target:target,sample:sample)
        case "constraint":
            let link: DistanceJoint? = try a.patch("link", nil, schema: Catalog.distanceJoint)
            try game.setJoint(link, named: a.string("name"))
            return changed(link)
        case "impulse":
            let name = try a.string("name")
            try game.applyImpulse(a.vector("impulse", default: .zero), to: name, at: a.fields["point"]?.vector("point"))
            return try changed(worldEntity(game.dynamicOwner(of: name) ?? name))
        case "damage", "impact":
            let radius = try a.double("radius", default: 1, in: 0...1e9)
            let energy = try a.float("energy", default: 2)
            guard radius > 0, energy > 0, energy <= 1e6 else { throw Fault("Expected positive radius and energy, energy ≤ 1e6") }
            let report: DamageReport
            if op == "damage" {
                report = try game.damage(at: a.vector("position", default: .zero), radius: radius, energy: energy)
            } else {
                let (uv, aspect) = try screenPoint(a)
                report = try game.impact(uv: uv, aspect: aspect, radius: radius, energy: energy)
            }
            lastDamage = report
            if !report.affected.isEmpty { frame = nil }
            return report
        case "clone":
            let name = try a.string("name")
            try game.clone(a.string("source"), as: name, offset: a.vector("offset", default: .zero))
            return try changed(worldEntity(name))
        case "reparent":
            let name = try a.string("name")
            try game.reparent(name, to: a.mapName("parent", keeping: nil))
            return try changed(worldEntity(name))
        case "remove":
            let name = try a.string("name")
            guard game.remove(name) else {
                guard game.entities[name] != nil else { throw Fault("No entity named \(name)", code: "notFound") }
                throw Fault("A mission, trigger, cutscene or joint references \(name) or one of its descendants", code: "inUse")
            }
            return changed(["removed": name])
        case "mission":
            try setMission(a)
            return changed(game.missionStatus)
        case "setHUD":
            let layout: HUDLayout? = try a.patch("layout", nil)
            try game.setHUD(layout)
            return changed(game.hud)
        case "hudInput":
            let command = try a.string("command")
            guard let input = HUDInput(rawValue: command), game.handleHUD(input) else {
                throw Fault("No active menu for \(command). Use previous, next, accept, cancel or toggle.")
            }
            return changed(game.focusedHUDChoice)
        case "interact":
            guard game.interact() else {
                if game.playback != nil { throw Fault("This cutscene cannot be skipped") }
                guard let mission = game.mission else {
                    throw Fault(game.logic.isEmpty ? "No mission to interact with" :
                        "Enter an interaction trigger in firstPerson or thirdPerson mode, then interact and step")
                }
                guard let step = mission.current else { throw Fault("Mission is finished; use restartMission") }
                guard game.player != nil else { throw Fault("Interaction requires firstPerson or thirdPerson view") }
                if let state = step.state, state.choices?.isEmpty == false {
                    throw Fault("Use choose with state \(state.id) and an enabled choice from questStatus")
                }
                guard !step.automatic else { throw Fault("Automatic objective; use step while in range of \(step.target)") }
                throw Fault("Move within \(step.radius) meters of \(step.target) to interact", code: "outOfRange")
            }
            return changed(game.missionStatus)
        case "respawn":
            guard game.respawn() else { throw Fault("Respawn requires a mission start or checkpoint; enter a player view with a mission") }
            return changed(game.missionStatus)
        case "restartMission":
            guard game.restartMission() else { throw Fault("No mission to restart") }
            return changed(game.missionStatus)
        case "step":
            let ticks = try a.integer("ticks", default: 1)
            guard (1...3600).contains(ticks), game.tick <= Int.max - ticks else { throw Fault("Invalid tick count") }
            let input = try Input(move: a.vector("move", default: .zero), look: a.vector("look", default: .zero))
            game.step(input, ticks: ticks)
            return changed(progress)
        case "inspect":
            let pointer = try a.string("path", default: "")
            if pointer.isEmpty { return snapshot }
            guard let value = try lookup(pointer) else { throw Fault("No value at \(pointer)", code: "notFound") }
            return value
        case "assert":
            try check(a)
            return ["passed": true]
        case "save":
            return try saveScene(a)
        case "load":
            let details = try a.bool("details", default: true)
            let path = try expanded(a.string("path"))
            let data = try Data(contentsOf: file(path, suffix: ".json"))
            try game.load(data, assetRoot: root)
            if let link { self.link = try ProjectLink(link.project, scene: path, disk: data, game: game) }
            return didLoadGame(details: details)
        case "sound":
            let path = try a.string("path")
            let url = try file(path, suffix: ".wav")
            let seconds = try a.double("seconds", default: 1, in: Catalog.soundDuration)
            let frames = Int((seconds * Double(SoundLevels.sampleRate)).rounded())
            let simulate = try a.bool("simulate", default: false)
            guard simulate || (a.fields["move"] == nil && a.fields["look"] == nil) else { throw Fault("move and look require simulate") }
            let input = try simulate ? Input(move: a.vector("move", default: .zero), look: a.vector("look", default: .zero)) : nil
            let water = try a.bool("waterOnly", default: false), receiver = try a.bool("receiverOnly", default: false)
            guard !water || !receiver else { throw Fault("Choose waterOnly or receiverOnly, not both") }
            let contacts = try a.fields["oceanContacts"] == nil ? nil : Set(a.strings("oceanContacts"))
            if let contacts, contacts.isEmpty || a.fields["solo"] != nil {
                throw Fault("oceanContacts needs at least one entity and cannot be combined with solo")
            }
            let wave = try GameSound.preview(game, frames: frames, simulating: input, solo: a.optionalString("solo"),
                                             waterOnly: water, receiverOnly: receiver, oceanContacts: contacts)
            try wave.write(to: url, options: .atomic)
            onSound?(wave)
            return SoundPreview(path: path, frames: frames, levels: SoundLevels(preview: wave, frames: frames))
        case "profile":
            let frames = try a.integer("frames", default: 60)
            let warmup = try a.integer("warmup", default: 8)
            let settings = try RenderSettings(width: a.integer("width", default: 320), height: a.integer("height", default: 180))
            let input = try Input(move: a.vector("move", default: .zero), look: a.vector("look", default: .zero))
            let raster = try renderer.raster(a.string("backend", default: "software"))
            return try FrameProfile.measure(game, frames: frames, warmup: warmup, settings: settings,
                                            renderer: raster.name, input: input, draw: raster.draw)
        case "render":
            let metrics = try render(a)
            frame = metrics
            return metrics
        case "build", "test":
            guard catalog.swiftPMEnabled else { throw Fault("Launch with --allow-swiftpm in a trusted package", code: "disabled") }
            return try PackageAction.run(op, args: a, root: workspace)
        default: throw Fault("Unsupported operation: \(op)")
        }
    }

    private func direct(_ a: Arguments) throws {
        let action = try a.string("action")
        guard action == "play" || a.fields["name"] == nil,
              action == "play" || action == "seek" || a.fields["tick"] == nil else {
            throw Fault("name is for play only, tick is for play or seek")
        }
        if action == "play" {
            try game.playCutscene(a.string("name"), at: a.integer("tick", default: 0))
            return
        }
        guard game.playback != nil else { throw Fault("No active cutscene") }
        switch action {
        case "seek":
            guard a.fields["tick"] != nil else { throw Fault("seek requires tick") }
            try game.seekCutscene(to: a.integer("tick", default: 0))
        case "pause", "resume": game.pauseCutscene(action == "pause")
        case "skip":
            guard game.skipCutscene() else { throw Fault("This cutscene cannot be skipped") }
        case "stop": game.stopCutscene()
        default: throw Fault("Unknown director action")
        }
    }

    private func screenPoint(_ a: Arguments) throws -> (V2, Float) {
        let uv = try a.vector("uv", default: V2(repeating: 0.5))
        let aspect = try a.float("aspect", default: frame.map { Float($0.renderWidth) / Float($0.renderHeight) } ?? 16.0 / 9)
        guard (0...1).contains(uv.x), (0...1).contains(uv.y), aspect > 0 else {
            throw Fault("Expected normalized uv and a positive aspect ratio")
        }
        return (uv, aspect)
    }

    private func terrainEdit(_ a: Arguments, center: String) throws -> TerrainEdit {
        guard let mode = try TerrainEdit.Mode(rawValue: a.string("mode")) else { throw Fault("Unknown terrain brush mode") }
        var edit = try TerrainEdit(center: a.vector(center, default: .zero), radius: a.double("radius", default: 1, in: 0.5...256),
                                   mode: mode, value: a.double("value", default: 0, in: -1024...1024),
                                   falloff: a.double("falloff", default: 0.5, in: 0...1))
        if a.fields["knots"] != nil { edit.knots = try a.vectors("knots") }
        if let input = a.fields["biome"] { edit.biome = try Catalog.biome.decode(input, at: "biome", readBiome) }
        guard edit.isValid else { throw Fault("Invalid terrain coordinates or value for \(mode.rawValue)") }
        return edit
    }

    func setMission(_ a: Arguments, quest: Quest? = nil) throws {
        func title(_ args: Arguments) throws -> String {
            let text = try args.string("title")
            guard text.count <= Mission.maximumTitleLength, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Fault("title must be nonblank and at most \(Mission.maximumTitleLength) characters")
            }
            return text
        }
        let values = try a.array("steps")
        guard values.count <= Mission.maximumSteps else { throw Fault("steps accepts at most \(Mission.maximumSteps) objectives") }
        guard values.isEmpty || a.fields["title"] != nil else { throw Fault("Missing field: title for nonempty steps") }
        let name = try values.isEmpty ? a.string("title", default: "") : title(a)
        let schema = quest == nil ? Catalog.step : Catalog.questStep
        let steps = try schema.decode(values, at: "steps") { args in
            try MissionStep(target: args.string("target"), title: title(args),
                            radius: args.double("radius", default: 2, in: Mission.radii),
                            automatic: args.bool("automatic", default: false), hide: args.bool("hide", default: false),
                            reveal: args.mapName("reveal", keeping: nil), checkpoint: args.bool("checkpoint", default: false),
                            cutscene: args.mapName("cutscene", keeping: nil),
                            requiresSight: args.fields["requiresSight"] == nil ? nil : args.bool("requiresSight", default: false),
                            state: args.fields["state"].map { try Catalog.decodeQuestState($0) })
        }
        do {
            try game.setMission(title: name, steps: steps, quest: quest)
        } catch SceneError.invalidEntity(let id, let reason) {
            if game.entities[id] == nil, let i = steps.firstIndex(where: { $0.target == id || $0.reveal == id }) {
                let key = steps[i].target == id ? "target" : "reveal"
                throw Fault("steps[\(i)].\(key): no entity named \(id)", code: "notFound")
            }
            throw Fault(reason.map { "Mission step for \(id): \($0)" } ?? "Cannot hide and reveal \(id) in the same step")
        }
    }

    private func pointLight(_ args: Arguments) throws -> PointLight {
        var light = try PointLight(position: args.vector("position", default: .zero))
        light.color = try args.vector("color", default: light.color)
        light.intensity = try args.float("intensity", default: light.intensity)
        light.radius = try args.float("radius", default: light.radius)
        light.cone = try args.patch("cone", nil, schema: Catalog.cone)
        if args.fields["castsShadow"] != nil {
            light.castsShadow = try args.bool("castsShadow", default: false)
        }
        if args.fields["includeCollections"] != nil {
            light.includeCollections = try args.optionalStringList("includeCollections")
        }
        if args.fields["excludeCollections"] != nil {
            light.excludeCollections = try args.optionalStringList("excludeCollections")
        }
        if let reason = light.linkFault { throw Fault(reason) }
        return light
    }

    private func editedEnvironment(_ a: Arguments) throws -> SceneEnvironment {
        var environment = game.environment
        environment.skyLight = try a.patch("skyLight", environment.skyLight, schema: Catalog.skyLight)
        environment.shadowRadius = try a.patch("shadowRadius", environment.shadowRadius)
        environment.geometryError = try a.patch("geometryError", environment.geometryError)
        environment.emitterBudget = try a.patch("emitterBudget", environment.emitterBudget)
        environment.textureBudgetMiB = try a.patch("textureBudgetMiB", environment.textureBudgetMiB)
        environment.effects = try a.patch("effects", environment.effects, schema: Catalog.effects)
        if let ao = environment.effects?.ambientOcclusion {
            do { try ao.validate() } catch { throw Fault(error.localizedDescription) }
        }
        environment.skin = try a.patch("skin", environment.skin, schema: Catalog.skin)
        if let sky = environment.skyLight, game.environmentProbe(sky.map) == nil {
            throw Fault("Register an environment asset named \(sky.map) first.", code: "notFound")
        }
        environment.weather = try a.patch("weather", environment.weather, schema: Catalog.weatherInput)
        environment.weatherSystem = try a.patch("weatherSystem", environment.weatherSystem, schema: Catalog.weatherSystem)
        environment.ocean = try a.patch("ocean", environment.ocean, schema: Catalog.ocean)
        if let sea=environment.ocean,let volume=sea.volume {
            guard volume.isValid, sea.breakers?.isEmpty != false else {
                throw Fault("Check 3D ocean grid dimensions and soundings. Remove scripted breakers for a volumetric ocean.")
            }
        }
        environment.soundMix = try a.patch("soundMix", environment.soundMix, schema: Catalog.soundMix)
        environment.cycle = try a.patch("cycle", environment.cycle, schema: Catalog.cycleInput)
        environment.sunDirection = try a.vector("sunDirection", default: environment.sunDirection)
        environment.sunColor = try a.vector("sunColor", default: environment.sunColor)
        environment.fogDensity = try a.float("fogDensity", default: environment.fogDensity)
        if let indirect = a.fields["indirect"] {
            environment.indirect = indirect == .null ? nil : try a.float("indirect", default: 0)
        }
        if a.fields["lights"] != nil {
            environment.lights = try Catalog.light.decode(a.array("lights"), at: "lights", pointLight)
        }
        guard environment.isValid else { throw Fault("Invalid lighting, weather or day cycle") }
        return environment
    }

    private func shapeRecipe(_ a: Arguments) throws -> ShapeRecipe {
        var recipe = try ShapeRecipe(kind: a.string("kind"))
        recipe.radius = try a.float("radius", default: recipe.radius)
        recipe.height = try a.float("height", default: recipe.height)
        recipe.thickness = try a.float("thickness", default: recipe.thickness)
        recipe.segments = try a.integer("segments", default: recipe.segments)
        if a.fields["spine"] != nil {
            recipe.spine = try a.vectors("spine")
        }
        if a.fields["radii"] != nil {
            recipe.radii = try a.array("radii").map {
                guard let n = $0.number else { throw Fault("radii must contain numbers") }
                return Float(n)
            }
        }
        if a.fields["profile"] != nil {
            recipe.profile = try a.array("profile").enumerated().map { i, point in
                try point.vector("profile[\(i)]")
            }
        }
        recipe.skin = try a.patch("skin", nil)
        recipe.geometry = try a.patch("geometry", nil)
        recipe.sketch = try a.patch("sketch", nil, schema: Catalog.sketchInput)
        recipe.edits = try a.patch("edits", nil)
        let sourceName = try a.optionalString("source")
        let modelName = try a.optionalString("model")
        guard sourceName == nil || modelName == nil else {
            throw Fault("shape takes source or model, not both")
        }
        recipe.source = sourceName ?? modelName
        let explicitPart: ModelPartReference? = try a.patch("sourcePart", nil)
        let aliasPart: ModelPartReference? = try a.patch("part", nil)
        guard explicitPart == nil || aliasPart == nil else {
            throw Fault("shape takes sourcePart or part, not both")
        }
        recipe.sourcePart = explicitPart ?? aliasPart
        let animated = recipe.source.flatMap { game.model($0) }?.hasAnimationData == true
        if animated || a.fields["preserveModel"] != nil {
            recipe.preserveModel = try a.bool("preserveModel", default: animated)
            if animated && recipe.preserveModel != true {
                throw Fault("Use preserveModel:true to keep the rig and animation while editing a part")
            }
        }
        if a.fields["smoothing"] != nil { recipe.smoothing = try a.float("smoothing", default: 0) }
        recipe.curve = try a.patch("curve", nil)
        recipe.text = try a.patch("text", nil)
        recipe.loft = try a.patch("loft", nil)
        recipe.retopology = try a.patch("retopology", nil)
        return recipe
    }

    private func oceanPoint(_ args: Arguments) throws -> (SIMD2<Double>, Int) {
        let p: SIMD2<Double> = try args.vector("xz", default: .zero)
        let ahead = try args.integer("ticks", default: 0)
        guard abs(p.x) <= 1e13, abs(p.y) <= 1e13, (0...216000).contains(ahead) else { throw Fault("Invalid ocean sample") }
        return (p,ahead)
    }

    private func oceanSurvey(_ args: Arguments) throws -> any Encodable {
        struct Reading: Encodable {
            let tick: Int
            let xz: SIMD2<Double>
            let sample: OceanSample?
        }
        let probes = try args.array("probes")
        guard (1...Catalog.maximumOceanProbes).contains(probes.count) else {
            throw Fault("Expected 1...\(Catalog.maximumOceanProbes) water probes")
        }
        // Validate the whole request before stepping. Seek forward once
        // through the sorted times, then return each sample in its input slot.
        let points = try Catalog.oceanPoint.decode(probes, at:"probes", oceanPoint)
        // With no contact layer, time and position determine the entire
        // sample. A long forecast need not simulate unrelated actors.
        let sea = game.environment.ocean
        if sea?.hasCoastalSurface != true {
            return points.map { p,offset in
                let tick = game.tick+offset
                let value = sea?.sample(x:p.x,z:p.y,seconds:Double(tick)*Game.timeStep)
                return Reading(tick:tick,xz:p,sample:value)
            }
        }
        let state = try game.fork()
        var readings = [Reading?](repeating:nil,count:points.count)
        for i in points.indices.sorted(by: { points[$0].1 < points[$1].1 }) {
            let (p,offset) = points[i]
            advancePreview(state, ticks:game.tick+offset-state.tick)
            let sample = state.oceanSample(x:p.x,z:p.y,includeContact:true)
            readings[i] = Reading(tick:state.tick,xz:p,sample:sample)
        }
        return readings
    }

    private func retarget(_ value: JSON) throws -> Retarget {
        try Catalog.retargetInput.decode(value, at: "retarget") { args in
            guard case .object(let pairs) = args.fields["bones"] ?? .object([:]) else { throw Fault("bones must be an object") }
            let bones = try pairs.mapValues { target in
                guard case .string(let name) = target else { throw Fault("bones must map source names to target names") }
                return name
            }
            let binding = try Retarget(source: args.string("source"), clip: args.string("clip"), bones: bones,
                                       weight: args.float("weight", default: 1), rootMotion: args.bool("rootMotion", default: false))
            guard binding.isValid else { throw Fault("Invalid clip, source, joint mapping or blend weight") }
            return binding
        }
    }

    func exportMesh(_ a: Arguments) throws -> Mesh {
        let name = try a.string("name")
        if let model = game.model(name) {
            let part = try a.integer("part", default: 0)
            guard model.parts.indices.contains(part), model.parts.count == 1 || a.fields["part"] != nil else {
                throw Fault("Specify a model part in 0..<\(model.parts.count)")
            }
            if let reach = try a.reach() {
                guard a.fields["retarget"] == nil else { throw Fault("Use a native clip for a limb target") }
                return try model.parts(animation: a.optionalString("animation"), time: a.float("time", default: 0), reaching: reach)[part].mesh
            }
            if a.fields["animation"] != nil || a.fields["retarget"] != nil {
                let time = try a.float("time", default: Float(Double(game.tick) * Game.timeStep))
                guard time >= 0 else { throw Fault("time must be nonnegative") }
                if let value = a.fields["retarget"] {
                    guard a.fields["animation"] == nil else { throw Fault("Specify animation or retarget, not both") }
                    let binding = try retarget(value)
                    guard let source = game.model(binding.source) else { throw Fault("No model named \(binding.source)", code: "notFound") }
                    try model.validateRetarget(binding, from: source)
                    return model.parts(retarget: binding, from: source, time: time)[part].mesh
                }
                let animation = try a.string("animation")
                guard model.animations.contains(animation) else { throw Fault("Invalid clip name") }
                return model.parts(animation: animation, time: time)[part].mesh
            }
            guard a.fields["time"] == nil else { throw Fault("time requires animation or retarget") }
            return model.parts[part].mesh
        }
        guard let mesh = game.mesh(name) else { throw Fault("No mesh named \(name)", code: "notFound") }
        guard a.fields["part"] == nil, a.fields["animation"] == nil, a.fields["retarget"] == nil, a.fields["time"] == nil, a.fields["reach"] == nil else {
            throw Fault("part, animation, retarget and time are only valid for model assets")
        }
        return mesh
    }

    private func worldEntity(_ name: String) throws -> Entity {
        guard let entity = game.worldEntity(name) else { throw Fault("No entity named \(name)", code: "notFound") }
        return entity
    }

    private func editedEntity(_ a: Arguments) throws -> Entity {
        let key = try a.string("name")
        var e = game.entities[key] ?? Entity(id: key, position: .zero)
        if let material = try a.optionalString("material") {
            guard game.texture(material + "/color") != nil else {
                throw Fault("No texture set named \(material) has a color map. Make one with generateMaterial or generateTexture. A library material goes in visualMaterial")
            }
            e.useTextureSet(material, emission: game.texture(material + "/emission") != nil)
        }
        e.mesh = try a.string("mesh", default: e.mesh)
        e.position = try a.vector("position", default: e.position)
        e.scale = try a.vector("scale", default: e.scale)
        e.yaw = try a.float("yaw", default: e.yaw)
        if a.fields["pitch"] != nil { e.pitch = try a.float("pitch", default: 0) }
        if a.fields["roll"] != nil { e.roll = try a.float("roll", default: 0) }
        if let value = a.fields["orientation"] {
            // Null returns to the angles, which already mirror the rotation.
            if value == .null { e.orientation = nil } else {
                guard a.fields["yaw"] == nil, a.fields["pitch"] == nil, a.fields["roll"] == nil else {
                    throw Fault("Give orientation or yaw, pitch and roll, not both")
                }
                let v: SIMD4<Double> = try value.vector("orientation")
                let q = Quaternion(x: v.x, y: v.y, z: v.z, w: v.w)
                guard (1e-6...1e6).contains(q.lengthSquared), let unit = q.normalized else {
                    throw Fault("orientation must be a nonzero quaternion [x,y,z,w]")
                }
                e.orientation = unit
            }
        }
        e.velocity = try a.vector("velocity", default: e.velocity)
        e.spin = try a.float("spin", default: e.spin)
        e.color = try a.vector("color", default: e.color)
        e.emission = try a.vector("emission", default: e.emission)
        e.metallic = try a.float("metallic", default: e.metallic)
        e.roughness = try a.float("roughness", default: e.roughness)
        e.texture = try a.mapName("texture", keeping: e.texture)
        e.normalMap = try a.mapName("normalMap", keeping: e.normalMap)
        e.orm = try a.mapName("orm", keeping: e.orm)
        e.emissionMap = try a.mapName("emissionMap", keeping: e.emissionMap)
        e.emissionStrength = try a.patch("emissionStrength", e.emissionStrength)
        e.emissionLight = try a.patch("emissionLight", e.emissionLight)
        e.shading = try a.patch("shading", e.shading)
        e.partShading = try a.patch("partShading", e.partShading)
        e.alphaCutoff = try a.patch("alphaCutoff", e.alphaCutoff)
        e.surface = try a.patch("surface", e.surface)
        e.physicalMaterial = try a.mapName("physicalMaterial", keeping: e.physicalMaterial)
        e.visualMaterial = try a.mapName("visualMaterial", keeping: e.visualMaterial)
        e.wallThickness = try a.patch("wallThickness", e.wallThickness)
        e.vibration = try a.patch("vibration", e.vibration, schema: Catalog.vibration)
        e.audio = try a.patch("audio", e.audio, schema: Catalog.emitter)
        e.reverb = try a.patch("reverb", e.reverb, schema: Catalog.room)
        e.hair = try a.patch("hair", e.hair, schema: Catalog.hairInput)
        e.cloth = try a.patch("cloth", e.cloth, schema: Catalog.clothInput)
        e.garment = try a.patch("garment", e.garment, schema: Catalog.garment)
        e.liquid = try a.fluidPatch("liquid", e.liquid, schema: Catalog.liquid)
        e.basin = try a.fluidPatch("basin", e.basin, schema: Catalog.basin)
        if let fixture = a.fields["light"] {
            e.light = fixture == .null ? nil : try Catalog.light.decode(fixture, at: "light", pointLight)
        }
        e.animation = try a.mapName("animation", keeping: e.animation)
        if a.fields["clips"] != nil {
            if a.fields["clips"] != .null {
                for (i, key) in try a.array("clips").enumerated() {
                    try Catalog.animationKey.decode(key, at: "clips[\(i)]") { _ in () }
                }
            }
            e.clips = try a.patch("clips", e.clips)
        }
        if let value = a.fields["retarget"] { e.retarget = value == .null ? nil : try retarget(value) }
        if let value = a.fields["fracture"] {
            e.fracture = value == .null ? nil : try Catalog.fractureInput.decode(value, at: "fracture") { args in
                let wall = try Fracture(columns: args.integer("columns", default: 8), rows: args.integer("rows", default: 5),
                                        strength: args.float("strength", default: 1), density: args.float("density", default: 500))
                guard wall.isValid else { throw Fault("Invalid strength, density or grid (maximum 512 cells)") }
                return wall
            }
        }
        if let value = a.fields["uv"] { e.uv = value == .null ? nil : try uvMapping(value) }
        e.parent = try a.mapName("parent", keeping: e.parent)
        e.joint = try a.mapName("joint", keeping: e.joint)
        e.camera = try a.patch("camera", e.camera, schema: Catalog.cameraRig)
        if a.fields["hidden"] != nil { e.hidden = try a.bool("hidden", default: false) }
        if a.fields["solid"] != nil { e.solid = try a.bool("solid", default: false) }
        if a.fields["body"] == .null {
            e.body = nil
        } else if a.fields["body"] != nil {
            guard let kind = try Body.Kind(rawValue: a.string("body")) else { throw Fault("Unknown body kind") }
            var body = e.body ?? Body()
            body.kind = kind
            // A new body on the built-in sphere rolls as a ball unless the
            // caller names a collider. Saved scenes keep their own shape.
            if e.body == nil, e.mesh == "sphere", a.fields["collider"] == nil { body.shape = .sphere }
            e.body = body
        }
        if var body = e.body {
            if game.physicalMaterialName(of: e) != nil, a.fields["friction"] != nil || a.fields["restitution"] != nil {
                throw Fault("Edit friction and restitution on the physical material, or clear the binding.")
            }
            if a.fields["mass"] != nil, let fraction = a.fields["solidFraction"], fraction != .null {
                throw Fault("Specify mass or solidFraction, not both.")
            }
            body.solidFraction = try a.patch("solidFraction", body.solidFraction)
            if a.fields["mass"] != nil || (a.fields["physicalMaterial"] == .null && game.physicalMaterialName(of: e) == nil) {
                body.solidFraction = nil
            }
            body.mass = try a.float("mass", default: body.mass)
            body.restitution = try a.float("restitution", default: body.restitution)
            body.friction = try a.float("friction", default: body.friction)
            body.gravity = try a.float("gravity", default: body.gravity)
            body.buoyancy = try a.patch("buoyancy", body.buoyancy)
            body.displacement = try a.patch("displacement", body.displacement)
            body.waterDrag = try a.patch("waterDrag", body.waterDrag)
            body.waveDamping = try a.patch("waveDamping", body.waveDamping)
            body.ballast = try a.patch("ballast", body.ballast)
            if let radii = a.fields["radiusOfGyration"] {
                body.radiusOfGyration = radii == .null ? nil : try radii.vector("radiusOfGyration")
            }
            if let velocity = a.fields["angularVelocity"] { body.angularVelocity = try velocity.vector("angularVelocity") }
            try editCollider(&body, a)
            e.body = body
        } else {
            let physical = Set(["mass", "restitution", "friction", "gravity", "angularVelocity", "collider", "buoyancy", "ballast",
                                "displacement", "waterDrag", "waveDamping", "solidFraction", "radiusOfGyration"] + Catalog.colliderFields.keys)
            let given = a.fields.keys.filter(physical.contains).sorted()
            guard given.isEmpty else {
                throw Fault("\(given.joined(separator: ", ")) \(given.count == 1 ? "needs" : "need") a body. Add \"body\":\"kinematic\" for an object that stays in place or \"dynamic\" for one that falls. solid alone is a plain box")
            }
        }
        return e
    }

    private var progress: Progress {
        Progress(tick: game.tick, camera: game.viewCamera, viewMode: game.viewMode, player: game.player,
                 contacts: game.contacts, playerTriggers: game.playerTriggers, missionStatus: game.missionStatus,
                 cutsceneStatus: game.cutsceneStatus, lastFootfall: game.lastFootfall, brokenJoints: game.brokenJoints)
    }

    private var snapshot: Snapshot {
        let names = game.meshNames
        var models: [String: ModelInfo] = [:]
        for name in names {
            if let model = game.model(name) {
                models[name] = ModelInfo(parts: model.parts.count, animations: model.animations,
                                         animationDurations: model.animationDurations, jointNames: model.jointNames)
            }
        }
        return Snapshot(seed: game.seed, terrain: game.terrainEnabled, terrainEdits: game.terrainEdits,
                        lastDamage: lastDamage, tick: game.tick, camera: game.viewCamera,
                        viewMode: game.viewMode, player: game.player, avatar: game.avatar, contacts: game.contacts,
                        playerTriggers: game.playerTriggers, mission: game.mission, missionStatus: game.missionStatus,
                        hud: game.hud, focusedHUDChoice: game.focusedHUDChoice,
                        physics: game.physics, physicalMaterials: game.physicalMaterials,
                        visualMaterials: game.visualMaterials, footwear: game.footwear,
                        usesRecordedAudio: game.usesRecordedAudio, environment: game.environment, environmentPresets: game.environmentPresets,
                        currentEnvironment: game.currentEnvironment, gameplayCamera: game.camera,
                        cutscenes: game.cutscenes, animations: game.animations, cutsceneStatus: game.cutsceneStatus,
                        lastFootfall: game.lastFootfall, recentFootfalls: game.recentFootfalls, footstepSounds: game.footstepSounds,
                        replay: game.replay,
                        routes: game.routes,
                        triggers: game.triggers, logic: game.logic, logicTrace: game.logicTrace,
                        slides: game.slides, sleepingBodyCount: game.sleepingBodyCount,
                        joints: game.joints, bodyJoints: game.bodyJoints,
                        jointStates: game.bodyJoints.keys.reduce(into: [:]) { $0[$1] = game.jointState(named: $1) },
                        couplings: game.couplings, ragdolls: game.ragdolls, brokenJoints: game.brokenJoints,
                        entities: game.entities, entityCount: game.entities.count, assets: game.meridianAssets,
                        meshNames: names, models: models, shapes: game.shapes, residentCount: game.residentCount, frame: frame)
    }

    private func lookup(_ path: String) throws -> JSON? {
        try JSONDecoder().decode(JSON.self, from: encoder.encode(snapshot)).at(path)
    }

    private func check(_ a: Arguments) throws {
        let path = try a.string("path")
        let actual = try lookup(path)
        let equals = a.fields["equals"]
        let exists = a.fields["exists"]
        let lower = a.fields["min"], upper = a.fields["max"]
        let passed: Bool
        switch (equals, exists, lower == nil && upper == nil) {
        case (.some(let expected), nil, true): passed = actual == expected
        case (nil, .bool(let expected), true): passed = (actual != nil) == expected
        case (nil, nil, false):
            guard let low = (lower ?? .real(-.infinity)).number,
                  let high = (upper ?? .real(.infinity)).number, low <= high else { throw Fault("Invalid numeric bounds") }
            passed = actual?.number.map { (low...high).contains($0) } ?? false
        default: throw Fault("Specify only equals, exists, or min and/or max")
        }
        if !passed {
            let observed = try actual.map { String(decoding: try encoder.encode($0).prefix(512), as: UTF8.self) } ?? "<missing>"
            throw Fault("Assertion failed at \(path); observed \(observed)", code: "assertionFailed")
        }
    }

    func file(_ path: String, suffix: String) throws -> URL {
        guard path.lowercased().hasSuffix(suffix) else { throw Fault("Expected a \(suffix) file") }
        let url = try SceneAsset.resolve(expanded(path), root: root)
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &directory),
              directory.boolValue else {
            // Without a project, @models is an ordinary folder name.
            if path.hasPrefix("@"), link == nil, pendingProject == nil {
                throw Fault("\(path) is in a project folder, and no project is open. Use linkProject, or start meridian with --linked or --project PATH.", code: "noProject")
            }
            throw Fault("Parent directory must exist: \(path)")
        }
        return url
    }

    /// An explicit positive lookahead resumes only the isolated clock.
    /// Ordinary step commands continue to respect a paused director.
    private func advancePreview(_ copy: Game, ticks: Int) {
        guard ticks > 0 else { return }
        copy.pauseCutscene(false)
        copy.step(ticks:ticks)
    }

    func previewGame(_ a: Arguments) throws -> Game {
        let offset = try a.integer("ticks", default: 0)
        guard (0...216000).contains(offset) else { throw Fault("Use 0...216000 preview ticks") }
        let sequence = try a.optionalString("sequence")
        let game = try offset > 0 || sequence != nil ? self.game.fork() : self.game
        if let sequence { try game.playCutscene(sequence) }
        advancePreview(game,ticks:offset)
        return game
    }

    private func render(_ a: Arguments) throws -> FrameMetrics {
        let game = try previewGame(a)
        let hud = try a.bool("hud", default: false)
        let settings = try RenderSettings(width: a.integer("width", default: 640), height: a.integer("height", default: 360),
                                          scale: a.float("scale", default: 1), exposure: a.float("exposure", default: 0))
        let trace = a.fields["samples"] != nil
        let samples = try a.integer("samples", default: 1), bounces = try a.integer("bounces", default: 2)
        guard trace || a.fields["bounces"] == nil else { throw Fault("bounces requires samples") }
        guard RayRenderer.sampleRange.contains(samples), RayRenderer.bounceRange.contains(bounces) else {
            throw Fault("Expected samples in \(RayRenderer.sampleRange) and bounces in \(RayRenderer.bounceRange)")
        }
        func destination(_ key: String) throws -> URL? {
            guard a.fields[key] != nil else { return nil }
            return try file(a.string(key), suffix: "." + key)
        }
        let ppm = try destination("ppm"), pfm = try destination("pfm"), hdr = try destination("hdr")
        let png = try destination("png"), exr = try destination("exr")
        let camera = try a.viewpoint(default: game.viewCamera)
        let scene = game.scene(indirect: !trace, from: camera, aspect: settings.renderAspect, forRender: true)
        let noiseThreshold: Float? = a.fields["noiseThreshold"] == nil ? nil : try a.float("noiseThreshold", default: 0)
        let minSamples: Int? = a.fields["minSamples"] == nil ? nil : try a.integer("minSamples", default: 0)
        let (image, label) = try renderer.render(scene, settings: settings, backend: a.string("backend", default: "software"),
                                                 samples: trace ? samples : nil, bounces: bounces, denoise: a.bool("denoise", default: false),
                                                 clamp: a.fields["clamp"] == nil ? nil : a.float("clamp", default: 0),
                                                 noiseThreshold: noiseThreshold, minSamples: minSamples)
        var metrics = try FrameMetrics(image, settings: settings, scene: scene, tick: game.tick,
                                       samples: trace ? samples : nil, bounces: trace ? bounces : nil, renderer: label,
                                       textureResidency: renderer.lastTextureResidency,
                                       emitters: trace ? nil : scene.emitterReport)
        if let stats = renderer.lastAdaptiveStats {
            metrics.averageSamples = stats.averageSamples
            metrics.convergedFraction = stats.convergedFraction
        }
        if let ppm { try image.ppm(settings: settings).write(to: ppm, options: .atomic) }
        if let pfm { try image.pfm().write(to: pfm, options: .atomic) }
        if let hdr { try image.radiance().write(to: hdr, options: .atomic) }
        if let png {
            let data: Data
            if let grade = Compositor.activeGrade(item: nil, shot: game.currentShot?.grade, environment: game.currentEnvironment.grade) {
                data = try gradedPNG(image: image, settings: settings, scene: scene, game: game, grade: grade, hud: hud)
            } else {
                data = hud ? PortableHUD.capture(game, frame: image, settings: settings) : image.png(settings: settings)
            }
            try data.write(to: png, options: .atomic)
        }
        if let exr { try image.writeEXR(to: exr) }
        try onRender?(image, settings, hud ? game : nil)
        return metrics
    }
}
