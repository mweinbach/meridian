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
    /// Optional source identity and preview preferences for linked movies.
    public internal(set) var videoLink: VideoLink?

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
    var instanceShapes: [String: GeometrySurface] = [:]
    /// Sculpted surfaces by name; each also has a file and a mesh under the same name.
    var sculpts: [String: Sculpt] = [:]
    /// Multiresolution sculpt hierarchies by name; each active level is also in `sculpts` and `meshes`.
    var multires: [String: MultiresSculpt] = [:]
    /// Cached render-level meshes for shapes whose `multires` edit sets a distinct `renderLevel`.
    var renderMeshes: [String: Mesh] = [:]
    /// Landmarks and stroke counts of sculpts, by sculpt name.
    var sculptNotes: [String: SculptNotes] = [:]
    var sculptCheckpoints: [String: [String: SavedSculptCheckpoint]] = [:]
    /// Saved material references carried by sculpts (and shapes exported from them).
    var sculptMaterials: [String: [SculptPartMaterial]] = [:]
    /// Live resolved materials per part (preserving embedded textures while in memory).
    var sculptPartMaterials: [String: [(material: Material, name: String?)]] = [:]
    /// Cached per-part meshes for multi-part sculpts that carry materials.
    var sculptPartMeshes: [String: [(part: Int, mesh: Mesh)]] = [:]
    /// Cached per-part meshes for multi-part shapes that trace to sculpt materials.
    var shapePartMeshes: [String: [(part: Int, mesh: Mesh)]] = [:]
    /// Authored skeletons and the shapes bound to them; each binding owns a model.
    var rigging = Rigging()
    var textures: [String: Texture2D] = [:]
    var probes: [String: EnvironmentProbe] = [:]
    var sounds: [String: AudioClip] = [:]
    var videos: [String: VideoMedia] = [:]
    var fonts: [String: FontFile] = [:]
    var files: [String: SceneAsset] = [:]
    /// Source locations for offline render dependency checks. Scene files stay portable.
    var fileRoots: [String: URL] = [:]
    var vibrations: [String: PreparedVibration] = [:]
    var materials: [String: VisualMaterial] = [:]

    func dynamicGuideCount(_ key: String) -> Int? {
        if let groom = grooms[key] { return groom.binding.points.count / GroomRig.knots }
        return shapes[key]?.kind == "hair" ? shapes[key]?.segments : nil
    }

    mutating func clearFiles(keeping unchanged: [String: SceneAsset] = [:]) {
        for (key, file) in files where unchanged[key] != file {
            meshes[key] = nil
            grooms[key] = nil
            sculpts[key] = nil
            multires[key] = nil
            sculptMaterials[key] = nil
            sculptPartMaterials[key] = nil
            sculptPartMeshes[key] = nil
            models[key] = nil
            textures[key] = nil
            probes[key] = nil
            sounds[key] = nil
            videos[key] = nil
            fonts[key] = nil
            files[key] = nil
            fileRoots[key] = nil
        }
    }

    mutating func build(_ recipe: ShapeRecipe, as key: String) throws {
        if shapes[key]?.preserveModel == true, recipe.preserveModel != true {
            throw ModelingError("Replacing a model edit with base polygons would discard its other parts and animation")
        }
        guard !key.isEmpty, Self.primitives[key] == nil, files[key] == nil,
              models[key] == nil || shapes[key]?.preserveModel == true, textures[key] == nil, sounds[key] == nil else { throw SceneError.invalidAsset(key) }
        // Sources and boolean operands may be shapes; scenes build them first, in dependency order.
        try buildModeled(recipe, as: key)
    }

    mutating func clearShapes() {
        instanceShapes.removeAll()
        for key in shapes.keys {
            if shapes[key]?.preserveModel == true { models[key] = nil }
            meshes[key] = nil
            renderMeshes[key] = nil
            shapePartMeshes[key] = nil
            sculptMaterials[key] = nil
            sculptPartMaterials[key] = nil
        }
        shapes.removeAll()
        // Bindings are installed again once their shapes are rebuilt.
        rigging.bindings.removeAll()
    }

    mutating func register(_ asset: SceneAsset, as key: String, root: URL, preparedModel: Model? = nil,
                           preparedMesh: Mesh? = nil) throws {
        guard !key.isEmpty, Self.primitives[key] == nil, shapes[key] == nil,
              asset.videoLink == nil || asset.kind == "video",
              asset.surface == nil || asset.kind == "texture",
              asset.physicalMaterial == nil || asset.kind == "texture",
              asset.recipe == nil || (asset.kind == "environment" && (try? asset.recipe?.validate()) != nil),
              sounds[key] == nil || asset.kind == "audio",
              videos[key] == nil || asset.kind == "video",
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
        case "video":
            guard meshes[key] == nil, models[key] == nil, textures[key] == nil else { throw SceneError.invalidAsset(key) }
            videos[key] = try VideoMedia(url, key: key, path: asset.path, link: asset.videoLink, root: root,
                                         previous: videos[key])
        case "audio":
            guard meshes[key] == nil, models[key] == nil, textures[key] == nil else { throw SceneError.invalidAsset(key) }
            sounds[key] = try AudioClip(wave: Data(contentsOf: url, options: .mappedIfSafe))
        case "mesh":
            guard textures[key] == nil, models[key] == nil else { throw SceneError.invalidAsset(key) }
            meshes[key] = try (preparedMesh ?? Mesh(obj: String(contentsOf: url, encoding: .utf8))).preparingDetail()
        case "sculpt":
            guard textures[key] == nil, models[key] == nil, grooms[key] == nil else { throw SceneError.invalidAsset(key) }
            try loadSculpt(url, as: key, path: asset.path)
        case "model":
            guard textures[key] == nil, meshes[key] == nil else { throw SceneError.invalidAsset(key) }
            models[key] = try preparedModel ?? Model(data: Data(contentsOf: url, options: .mappedIfSafe),
                                                    baseURL: url.deletingLastPathComponent())
        case "font":
            guard meshes[key] == nil, models[key] == nil, textures[key] == nil else { throw SceneError.invalidAsset(key) }
            fonts[key] = try FontFile(data: Data(contentsOf: url, options: .mappedIfSafe))
        case "texture", "normal", "orm", "height":
            guard meshes[key] == nil, models[key] == nil else { throw SceneError.invalidAsset(key) }
            textures[key] = try Texture2D(data: Data(contentsOf: url, options: .mappedIfSafe), sRGB: asset.kind == "texture")
        default:
            throw SceneError.invalidAsset(key)
        }
        files[key] = asset
        fileRoots[key] = root
        try rebuildDependants(of: key)
    }

    func validate(_ source: Entity) throws {
        if let key = source.visualMaterial, VisualMaterial.named(key, library: materials) == nil {
            throw SceneError.missingAsset(key)
        }
        func fail(_ id: String, _ reason: String) -> SceneError { .invalidEntity(id, reason: reason) }
        guard source.color.validRadiance else { throw fail(source.id, "color must be linear RGB with each channel in 0...65504") }
        guard source.emission.validRadiance else { throw fail(source.id, "emission must be linear RGB with each channel in 0...65504") }
        guard VisualMaterial.validStrength(source.emissionStrength) else { throw fail(source.id, "emissionStrength must be 0...65504") }
        guard source.materialOverrides.map(Entity.validOverrides) != false else {
            throw fail(source.id, "materialOverrides must be a sorted list of distinct material fields, with at least one")
        }
        let entity = appearance(source), id = entity.id
        guard !id.isEmpty else { throw fail(id, "needs a nonempty name") }
        guard entity.position.inWorld else { throw fail(id, "position must lie within 1e13 m of the origin") }
        guard entity.velocity.inWorld else { throw fail(id, "velocity must be finite, within 1e13 m/s") }
        guard entity.yaw.isFinite, entity.spin.isFinite, (entity.pitch ?? 0).isFinite, (entity.roll ?? 0).isFinite else {
            throw fail(id, "yaw, pitch, roll and spin must be finite numbers")
        }
        guard entity.orientation?.isValid != false else { throw fail(id, "orientation must be a unit quaternion") }
        if let body = entity.body, let reason = body.fault { throw fail(id, reason) }
        guard entity.body?.kind != .dynamic || entity.parent == nil else {
            throw fail(id, "is a dynamic body with parent \(entity.parent ?? ""). A dynamic body moves on its own, so it stays at the root; "
                + "remove the parent. To build one body from parts, parent solid fixtures under the dynamic root")
        }
        guard entity.uv?.isValid != false else {
            throw fail(id, "uv needs a nonzero scale and scale, offset and rotation within ±1e6, with blend in \(UVMapping.blendRange)")
        }
        guard entity.fragment?.isValid != false else { throw fail(id, "fragment does not match a brick of its wall") }
        guard (0...1).contains(entity.alphaCutoff ?? 0) else { throw fail(id, "alphaCutoff must be 0...1") }
        guard entity.reverb?.isValid != false else {
            throw fail(id, "reverb needs wet, damping and outdoorGain in 0...1, decay in 0.1...8 s, blend in 0...1000 m and priority in -1000...1000")
        }
        guard entity.light?.isValid != false else {
            throw fail(id, "light needs color in 0...65504, intensity in 0...1e9, radius in 0.001...1e6 m and a valid cone")
        }
        guard entity.fragment == nil || (entity.mesh == "cube" && entity.fracture == nil) else {
            throw fail(id, "a fragment must use the cube mesh and cannot also be a fracture wall")
        }
        guard (0...1).contains(entity.metallic) else { throw fail(id, "metallic is \(entity.metallic); use 0...1") }
        guard (0...1).contains(entity.roughness) else { throw fail(id, "roughness is \(entity.roughness); use 0...1") }
        guard entity.color.validRadiance, entity.emission.validRadiance else {
            throw fail(id, "its material gives a color or emission outside 0...65504")
        }
        for i in 0..<3 where !(0.000001...1e9).contains(entity.scale[i]) {
            throw fail(id, "scale \(["x", "y", "z"][i]) is \(entity.scale[i]); each scale component must be 0.000001...1e9")
        }
        if let thickness = entity.wallThickness {
            guard thickness > 0, thickness.isFinite else { throw fail(id, "wallThickness must be above 0 m") }
            guard !entity.isFluid else { throw fail(id, "wallThickness does not apply to a liquid or a basin") }
            guard entity.body?.kind != .dynamic || thickness < entity.scale.min() * 0.5 else {
                throw fail(id, "wallThickness \(thickness) m must be less than half the smallest scale, \(entity.scale.min() * 0.5) m")
            }
        }
        if let surface = instanceShapes[entity.mesh] {
            try surface.validate(entity)
        } else if meshes[entity.mesh] == nil && models[entity.mesh] == nil {
            throw SceneError.missingAsset(entity.mesh)
        }
        if let emitter = entity.audio {
            if let reason = emitter.fault { throw fail(id, reason) }
            guard sounds[emitter.clip] != nil else { throw SceneError.missingAsset(emitter.clip) }
        }
        if let overrides = entity.partShading {
            let count: Int
            if let model = models[entity.mesh] { count = model.parts.count }
            else if let mats = resolvedPartMaterials(for: entity.mesh), !mats.isEmpty { count = mats.count }
            else { throw fail(id, "partShading needs a model mesh; \(entity.mesh) has no parts") }
            if let part = overrides.keys.sorted().first(where: { !(0..<count).contains($0) }) {
                throw fail(id, "partShading names part \(part), but \(entity.mesh) has parts 0...\(count - 1)")
            }
        }
        if let settings = entity.hair {
            guard settings.isValid else {
                throw fail(id, "hair needs stiffness and damping in 0...1, gravity and windResponse in 0...4, and at most 16 valid capsules")
            }
            guard dynamicGuideCount(entity.mesh) != nil else { throw fail(id, "hair needs a groom or a hair shape as its mesh; \(entity.mesh) is neither") }
        }
        if let cloth = entity.cloth {
            guard !entity.collides else { throw fail(id, "cloth cannot also be solid or have a body") }
            guard cloth.valid(for: shapes[entity.mesh]) else {
                throw fail(id, "cloth needs a plane shape of at most 32 segments without edits or smoothing, bend and damping in 0...1, gravity and windResponse in 0...4, and at most 16 capsules")
            }
        }
        if let garment = entity.garment, !garment.valid(for: models[entity.mesh]) {
            throw fail(id, models[entity.mesh] == nil ? "garment needs a model mesh; \(entity.mesh) is not one"
                : "garment needs distinct parts of its model, pinY above hemY, maxDisplacement within radius and the pinned span, and vertices between hemY and pinY")
        }
        if entity.isFluid {
            let kind = entity.liquid != nil ? "liquid" : "basin"
            guard entity.liquid == nil || entity.basin == nil else {
                throw fail(id, "has both liquid and basin. An entity holds one fluid; put the other on a second entity")
            }
            if let reason = entity.liquid?.fault ?? entity.basin?.fault { throw fail(id, reason) }
            guard entity.mesh == "cube" else { throw fail(id, "a \(kind) uses the cube mesh; remove mesh \(entity.mesh)") }
            guard !entity.collides else { throw fail(id, "a \(kind) cannot also be solid or have a body") }
            guard entity.parent == nil else { throw fail(id, "a \(kind) cannot have a parent") }
            guard entity.scale == V3(repeating: 1) else { throw fail(id, "a \(kind) keeps scale [1,1,1]; set its size in the \(kind) settings") }
            guard (entity.pitch ?? 0) == 0, (entity.roll ?? 0) == 0 else { throw fail(id, "a \(kind) stays level; pitch and roll must be 0") }
            guard !entity.moves else { throw fail(id, "a \(kind) cannot move; velocity and spin must be 0") }
        }
        if let wall = entity.fracture {
            guard wall.isValid else { throw fail(id, "fracture needs a grid of at most 512 cells, and strength and density in 0.001...1e6") }
            guard entity.mesh == "cube" else { throw fail(id, "a fracture wall uses the cube mesh") }
            guard entity.solid == true, entity.body == nil else { throw fail(id, "a fracture wall must be solid and have no body") }
            guard entity.parent == nil else { throw fail(id, "a fracture wall cannot have a parent") }
            guard !entity.moves else { throw fail(id, "a fracture wall cannot move; velocity and spin must be 0") }
            guard (entity.pitch ?? 0) == 0, (entity.roll ?? 0) == 0 else { throw fail(id, "a fracture wall stands upright; pitch and roll must be 0") }
        }
        if let binding = entity.retarget {
            guard binding.isValid else { throw fail(id, "retarget needs a source and a clip, weight in 0...1, and bones that map names to distinct names") }
            guard entity.animation == nil else { throw fail(id, "retarget and animation cannot both be set; play the clip through the retarget") }
            guard let model = models[entity.mesh] else { throw fail(id, "retarget needs a model mesh; \(entity.mesh) is not one") }
            guard let source = models[binding.source] else { throw SceneError.missingAsset(binding.source) }
            try model.validateRetarget(binding, from: source)
        }
        if let clip = entity.animation, models[entity.mesh]?.animations.contains(clip) != true {
            throw SceneError.missingAsset(clip)
        }
        if let keys = entity.clips { try validateClips(keys, on: entity) }
        if let stack = entity.poseStack { try validatePoseStack(stack, on: entity) }
        if let keys = entity.shapeKeys { try validateShapeKeys(keys, on: entity) }
        if let map = entity.faceMap { _ = try resolveFace(map, on: entity) }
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
