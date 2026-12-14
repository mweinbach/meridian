import Foundation

public struct SceneAsset: Codable, Sendable, Equatable {
    public let kind: String
    public let path: String
    /// Color maps can carry the contact material from their authoring recipe.
    public let surface: FootstepSurface?
    /// The assigned substance is resolved through the scene library. This
    /// lets every instance of a visual material share the same mechanics.
    public let physicalMaterial: String?
    /// How a generated environment was made, so it can be made again at another size.
    public let recipe: EnvironmentRecipe?

    public init(kind: String, path: String, surface: FootstepSurface? = nil, physicalMaterial: String? = nil,
                recipe: EnvironmentRecipe? = nil) {
        self.kind = kind
        self.path = path
        self.surface = surface
        self.physicalMaterial = physicalMaterial
        self.recipe = recipe
    }

    /// Paths are portable, relative to the caller's trusted project directory. Missing
    /// components are allowed so the same rules apply to new captures and saved scenes.
    public static func resolve(_ path: String, root: URL) throws -> URL {
        guard root.isFileURL, !path.isEmpty, !path.contains(":"), !path.contains("\\"), !path.utf8.contains(0)
        else { throw SceneError.invalidAsset(path) }
        var url = root
        for part in path.split(separator: "/", omittingEmptySubsequences: false) {
            guard !part.isEmpty, part != ".", part != "..", !part.hasSuffix(" "), !part.hasSuffix(".")
            else { throw SceneError.invalidAsset(path) }
            url.appendPathComponent(String(part), isDirectory: false)
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard let type = attributes[.type] as? FileAttributeType, type == .typeRegular || type == .typeDirectory
                else { throw SceneError.invalidAsset(path) }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                continue
            }
        }
        return url
    }
}

struct Assets {
    private static let primitives = ["cube": Mesh.cube(), "sphere": Mesh.sphere()]
    var meshes = Assets.primitives
    var models: [String: Model] = [:] { didSet { attachPoseClips() } }
    /// Authored skeletal clips by name, compiled into their models' clip lists.
    var poseClips: [String: PoseClip] = [:] {
        didSet { attachPoseClips(forcing: Set(oldValue.values.map(\.model) + poseClips.values.map(\.model))) }
    }
    var grooms: [String: BoundGroom] = [:]
    var shapes: [String: ShapeRecipe] = [:]
    /// Authored skeletons and the shapes bound to them; each binding owns a model.
    var rigging = Rigging()
    var textures: [String: Texture2D] = [:]
    var probes: [String: EnvironmentProbe] = [:]
    var sounds: [String: AudioClip] = [:]
    var files: [String: SceneAsset] = [:]
    var vibrations: [String: PreparedVibration] = [:]
    var materials: [String: VisualMaterial] = [:]

    func dynamicGuideCount(_ key: String) -> Int? {
        if let groom = grooms[key] { return groom.binding.points.count / GroomRig.knots }
        return shapes[key]?.kind == "hair" ? shapes[key]?.segments : nil
    }

    mutating func clearFiles() {
        for key in files.keys {
            meshes[key] = nil
            grooms[key] = nil
            models[key] = nil
            textures[key] = nil
            probes[key] = nil
            sounds[key] = nil
        }
        files.removeAll()
    }

    mutating func build(_ recipe: ShapeRecipe, as key: String) throws {
        guard !key.isEmpty, Self.primitives[key] == nil, files[key] == nil,
              models[key] == nil, textures[key] == nil, sounds[key] == nil else { throw SceneError.invalidAsset(key) }
        // Sources and boolean operands may be shapes; scenes build them first, in dependency order.
        try buildModeled(recipe, as: key)
    }

    mutating func clearShapes() {
        for key in shapes.keys { meshes[key] = nil }
        shapes.removeAll()
        // Bindings are installed again once their shapes are rebuilt.
        rigging.bindings.removeAll()
    }

    mutating func register(_ asset: SceneAsset, as key: String, root: URL, preparedModel: Model? = nil,
                           preparedMesh: Mesh? = nil) throws {
        guard !key.isEmpty, Self.primitives[key] == nil, shapes[key] == nil,
              asset.surface == nil || asset.kind == "texture",
              asset.physicalMaterial == nil || asset.kind == "texture",
              asset.recipe == nil || (asset.kind == "environment" && (try? asset.recipe?.validate()) != nil),
              sounds[key] == nil || asset.kind == "audio",
              files[key] == nil || files[key]?.kind == asset.kind
        else { throw SceneError.invalidAsset(key) }
        let url = try SceneAsset.resolve(asset.path, root: root)
        switch asset.kind {
        case "environment":
            guard textures[key] == nil, models[key] == nil, meshes[key] == nil else { throw SceneError.invalidAsset(key) }
            probes[key] = try EnvironmentProbe(file: Data(contentsOf: url, options: .mappedIfSafe))
        case "groom":
            guard textures[key] == nil, models[key] == nil else { throw SceneError.invalidAsset(key) }
            let source = try JSONDecoder().decode(HairGroom.self, from: Data(contentsOf: url))
            let groom = try BoundGroom(source)
            grooms[key] = groom
            meshes[key] = groom.full.mesh
        case "audio":
            guard meshes[key] == nil, models[key] == nil, textures[key] == nil else { throw SceneError.invalidAsset(key) }
            sounds[key] = try AudioClip(wave: Data(contentsOf: url, options: .mappedIfSafe))
        case "mesh":
            guard textures[key] == nil, models[key] == nil else { throw SceneError.invalidAsset(key) }
            meshes[key] = try (preparedMesh ?? Mesh(obj: String(contentsOf: url, encoding: .utf8))).preparingDetail()
        case "model":
            guard textures[key] == nil, meshes[key] == nil else { throw SceneError.invalidAsset(key) }
            models[key] = try preparedModel ?? Model(data: Data(contentsOf: url, options: .mappedIfSafe),
                                                    baseURL: url.deletingLastPathComponent())
        case "texture", "normal", "orm", "height":
            guard meshes[key] == nil, models[key] == nil else { throw SceneError.invalidAsset(key) }
            textures[key] = try Texture2D(data: Data(contentsOf: url, options: .mappedIfSafe), sRGB: asset.kind == "texture")
        default:
            throw SceneError.invalidAsset(key)
        }
        files[key] = asset
        try rebuildDependants(of: key)
    }

    func validate(_ source: Entity) throws {
        if let key = source.visualMaterial, VisualMaterial.named(key, library: materials) == nil {
            throw SceneError.missingAsset(key)
        }
        guard source.color.validRadiance, source.emission.validRadiance,
              VisualMaterial.validStrength(source.emissionStrength),
              source.materialOverrides.map(Entity.validOverrides) != false else { throw SceneError.invalidEntity(source.id) }
        let entity = appearance(source)
        guard !entity.id.isEmpty, entity.position.inWorld, entity.velocity.inWorld,
              entity.yaw.isFinite, entity.spin.isFinite, (entity.pitch ?? 0).isFinite, (entity.roll ?? 0).isFinite,
              entity.orientation?.isValid != false,
              entity.body?.isValid != false, entity.body?.kind != .dynamic || entity.parent == nil,
              entity.uv?.isValid != false, entity.fragment?.isValid != false,
              (0...1).contains(entity.alphaCutoff ?? 0),
              entity.reverb?.isValid != false,
              entity.light?.isValid != false,
              entity.fragment == nil || (entity.mesh == "cube" && entity.fracture == nil),
              (0...1).contains(entity.metallic), (0...1).contains(entity.roughness),
              entity.color.validRadiance, entity.emission.validRadiance else { throw SceneError.invalidEntity(entity.id) }
        for i in 0..<3 where !(0.000001...1e9).contains(entity.scale[i]) { throw SceneError.invalidEntity(entity.id) }
        if let thickness = entity.wallThickness {
            guard thickness > 0, thickness.isFinite, !entity.isFluid,
                  entity.body?.kind != .dynamic || thickness < entity.scale.min() * 0.5 else {
                throw SceneError.invalidEntity(entity.id)
            }
        }
        guard meshes[entity.mesh] != nil || models[entity.mesh] != nil else { throw SceneError.missingAsset(entity.mesh) }
        if let emitter = entity.audio {
            guard emitter.isValid else { throw SceneError.invalidEntity(entity.id) }
            guard sounds[emitter.clip] != nil else { throw SceneError.missingAsset(emitter.clip) }
        }
        if let overrides = entity.partShading {
            guard let model = models[entity.mesh], overrides.keys.allSatisfy(model.parts.indices.contains)
            else { throw SceneError.invalidEntity(entity.id) }
        }
        if let settings = entity.hair, !settings.isValid || dynamicGuideCount(entity.mesh) == nil {
            throw SceneError.invalidEntity(entity.id)
        }
        if let cloth = entity.cloth, entity.collides || !cloth.valid(for: shapes[entity.mesh]) {
            throw SceneError.invalidEntity(entity.id)
        }
        if let garment = entity.garment, !garment.valid(for: models[entity.mesh]) {
            throw SceneError.invalidEntity(entity.id)
        }
        if entity.isFluid {
            guard entity.liquid == nil || entity.basin == nil, entity.liquid?.isValid != false,
                  entity.basin?.isValid != false, entity.mesh == "cube", !entity.collides, entity.parent == nil,
                  entity.scale == V3(repeating: 1), (entity.pitch ?? 0) == 0, (entity.roll ?? 0) == 0,
                  !entity.moves else { throw SceneError.invalidEntity(entity.id) }
        }
        if let wall = entity.fracture {
            guard wall.isValid, entity.mesh == "cube", entity.solid == true, entity.body == nil,
                  entity.parent == nil, !entity.moves, (entity.pitch ?? 0) == 0, (entity.roll ?? 0) == 0
            else { throw SceneError.invalidEntity(entity.id) }
        }
        if let binding = entity.retarget {
            guard binding.isValid, entity.animation == nil, let model = models[entity.mesh] else {
                throw SceneError.invalidEntity(entity.id)
            }
            guard let source = models[binding.source] else { throw SceneError.missingAsset(binding.source) }
            try model.validateRetarget(binding, from: source)
        }
        if let clip = entity.animation, models[entity.mesh]?.animations.contains(clip) != true {
            throw SceneError.missingAsset(clip)
        }
        if let keys = entity.clips { try validateClips(keys, on: entity) }
        if let stack = entity.poseStack { try validatePoseStack(stack, on: entity) }
        if let keys = entity.shapeKeys { try validateShapeKeys(keys, on: entity) }
        let height = entity.visualMaterial.flatMap { VisualMaterial.named($0, library: materials) }?.height
        for (name, kind) in [(entity.texture,"texture"), (entity.normalMap,"normal"), (entity.orm,"orm"), (height,"height"),
                             (entity.emissionMap,"texture")] {
            guard let key = name else { continue }
            if textures[key] == nil || (files[key] != nil && files[key]?.kind != kind) {
                throw SceneError.missingAsset(key)
            }
        }
    }
}
