import Foundation

public struct USDImportOptions: Sendable, Equatable {
    /// Asset key prefix and the subfolder for written meshes and textures.
    public var name: String
    /// Project-relative folders; files go to `<folder>/<name>/`.
    public var modelFolder = "models"
    public var textureFolder = "textures"
    /// Attach imported roots under this entity, keeping their world placement.
    public var parent: String?
    public var camera = true
    public var lights = true
    /// Every `Camera` prim also becomes a camera entity with its lens.
    public var cameras = false
    /// A `DomeLight` with a lat-long EXR or Radiance texture becomes the sky light.
    public var dome = false
    /// Time-sampled transforms of imported meshes and camera entities become
    /// property tracks of a new sequence with this name.
    public var sequence: String?
    /// Samples read per animated prim before the import is refused.
    public var maxSamples = 100_000
    /// Meshes with n-gons, creases or subdivision become polygon-modelled shapes.
    public var polygons = false

    public static let maximumSamples = 1_000_000

    public init(name: String, modelFolder: String = "models", textureFolder: String = "textures",
                parent: String? = nil, camera: Bool = true, lights: Bool = true) {
        self.name = name
        self.modelFolder = modelFolder
        self.textureFolder = textureFolder
        self.parent = parent
        self.camera = camera
        self.lights = lights
    }
}

public struct USDImportReport: Codable, Sendable, Equatable {
    public var entities: [String] = []
    public var materials: [String] = []
    public var assets: [String] = []
    public var lights = 0
    public var camera = false
    public var sun = false
    public var warnings: [String] = []
    /// Set only by the options that add them.
    public var sky: Bool?
    public var sequence: String?
    public var tracks: Int?
    public var shapes: [String]?
}

extension Game {
    /// Read a `.usda`, or a `.usdz` with a text root layer, into the scene.
    /// Meshes and textures become project files under `assetRoot`, materials
    /// join the library, and the whole import commits only if every step succeeds.
    public func importUSD(from url: URL, assetRoot: URL, options: USDImportOptions) throws -> USDImportReport {
        guard VisualMaterial.validKey(options.name), !options.name.contains("/"),
              !assets.files.keys.contains(where: { $0.hasPrefix(options.name + "/") }) else {
            throw USDError("Choose an unused import name without slashes")
        }
        if let parent = options.parent, entities[parent] == nil { throw USDError("No entity named \(parent)") }
        if let name = options.sequence {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 160 else {
                throw USDError("A sequence needs a nonblank name of up to 160 characters")
            }
            guard cutscenes[name] == nil else { throw USDError("Sequence \(name) already exists") }
        }
        guard (1...USDImportOptions.maximumSamples).contains(options.maxSamples) else {
            throw USDError("maxSamples must be 1...\(USDImportOptions.maximumSamples)")
        }
        let source = try USDSource(url: url)
        var plan = try USDImportPlan(source: source, game: self, options: options)
        var written: [URL] = []
        func write(_ data: Data, _ path: String) throws {
            let target = try SceneAsset.resolve(path, root: assetRoot)
            guard !FileManager.default.fileExists(atPath: target.path) else { throw USDError("\(path) already exists") }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: .withoutOverwriting)
            written.append(target)
        }
        do {
            for mesh in plan.meshes { try write(Data(mesh.obj.utf8), mesh.path) }
            for file in plan.environments { try write(file.data, file.path) }
            for file in plan.textures.files {
                try write(file.data, "\(options.textureFolder)/\(options.name)/\(file.key.dropFirst(options.name.count + 1)).\(file.ext)")
            }
            // Rehearse on a copy so a late validation failure leaves this scene untouched.
            try plan.apply(to: fork(), root: assetRoot)
            try plan.apply(to: self, root: assetRoot)
        } catch {
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        return plan.report
    }
}

/// Everything an import adds, computed before any file or scene change.
struct USDImportPlan {
    struct MeshFile {
        let key, path, obj: String
    }
    let options: USDImportOptions
    var entities: [Entity] = []
    var meshes: [MeshFile] = []
    var textures: USDTextureTable
    var materials: [(name: String, material: VisualMaterial)] = []
    var worldLights: [PointLight] = []
    var sun: (direction: V3, color: V3)?
    var camera: Camera?
    var report = USDImportReport()
    var environments: [(key: String, path: String, data: Data)] = []
    var sky: SkyLight?
    var shapes: [(key: String, recipe: ShapeRecipe)] = []
    var cameraIDs: [String] = []
    var sequence: Cutscene?
    /// The prim whose world transform is each imported entity's frame.
    var frames: [String: String] = [:]
    let source: USDSource
    var worlds: [String: USDAffine] = [:]
    var placed: [String: (position: D3, basis: Basis, scale: D3)] = [:]
    var lookNames: [String: String?] = [:]
    var meshKeys: [String: String] = [:]
    var meshNames = USDNames()
    var ids: Set<String>
    var library: [String: VisualMaterial]

    init(source: USDSource, game: Game, options: USDImportOptions) throws {
        self.source = source
        self.options = options
        textures = USDTextureTable(prefix: options.name)
        ids = Set(game.entities.keys)
        library = game.visualMaterials
        report.warnings = source.layer.warnings
        var parent: (id: String, placement: (position: D3, basis: Basis, scale: D3))?
        if let id = options.parent, let e = game.presentedEntity(id) {
            parent = (id, (e.position, Basis(e), D3(e.scale)))
        }
        if let parent { placed[parent.id] = parent.placement }
        for prim in source.layer.prims {
            try visit(prim, parentWorld: source.stage, entity: parent?.id, invisible: false, game: game)
        }
        if options.sequence != nil { try animate(game: game) }
        if entities.isEmpty && worldLights.isEmpty && camera == nil && sun == nil && sky == nil {
            throw USDError("The stage has no meshes, cameras or lights to import")
        }
        report.entities = entities.map(\.id)
        report.materials = materials.map(\.name)
        report.assets = meshes.map(\.key) + textures.files.map(\.key) + environments.map(\.key)
        report.lights = worldLights.count + entities.filter { $0.light != nil }.count
        report.camera = camera != nil
        report.sun = sun != nil
        if options.dome { report.sky = sky != nil }
        if options.polygons { report.shapes = shapes.map(\.key) }
        if let name = options.sequence, let sequence {
            report.sequence = name
            report.tracks = sequence.tracks?.count ?? 0
        }
    }

    private mutating func visit(_ prim: USDPrim, parentWorld: USDAffine, entity parent: String?, invisible: Bool, game: Game) throws {
        guard prim.specifier == "def", prim.metadata["active"]?.number != 0 else { return }
        if ["Material", "Shader", "NodeGraph", "GeomSubset"].contains(prim.type) { return }
        let local = try source.local(prim)
        let reset = source.value(prim, "xformOpOrder")?.items.first?.text == "!resetXformStack!"
        let world = local.then(reset ? source.stage : parentWorld)
        worlds[prim.path] = world
        let hidden = invisible || source.value(prim, "visibility")?.text == "invisible"
        switch prim.type {
        case "Mesh":
            try entity(for: prim, mesh: prim, world: world, parent: parent, hidden: hidden, game: game)
        case "Xform", "", "Scope", "SkelRoot":
            let meshes = prim.children.filter { $0.type == "Mesh" && $0.specifier == "def" && $0.metadata["active"]?.number != 0 }
            var owner = parent
            if meshes.count == 1, prim.type != "Scope" {
                worlds[meshes[0].path] = try source.local(meshes[0]).then(world)
                owner = try entity(for: prim, mesh: meshes[0], world: world, parent: parent, hidden: hidden, game: game)
            }
            for child in prim.children where !(meshes.count == 1 && child === meshes[0] && prim.type != "Scope") {
                try visit(child, parentWorld: world, entity: owner, invisible: hidden, game: game)
            }
            return
        case "Camera":
            try importCamera(prim, world: world)
            if options.cameras {
                let owner = try cameraEntity(prim, world: world, parent: parent, hidden: hidden) ?? parent
                for child in prim.children { try visit(child, parentWorld: world, entity: owner, invisible: hidden, game: game) }
                return
            }
        case "DistantLight":
            guard options.lights else { break }
            if sun != nil { report.warnings.append("\(prim.path): only the first distant light becomes the sun"); break }
            let (color, intensity) = lightColor(prim)
            let direction = world.z / max(1e-12, (world.z * world.z).sum().squareRoot())
            sun = (V3(direction), color * intensity)
        case "SphereLight", "DiskLight", "RectLight", "CylinderLight":
            guard options.lights else { break }
            if prim.type != "SphereLight" { report.warnings.append("\(prim.path): \(prim.type) approximated as a point light") }
            try importLight(prim, world: world, owner: parent)
        case "DomeLight" where options.dome && options.lights:
            try importDome(prim, world: world)
        case "DomeLight":
            report.warnings.append("\(prim.path): dome lights are not imported; set an environment map instead")
        default:
            report.warnings.append("\(prim.path): \(prim.type) prims are not imported")
        }
        for child in prim.children { try visit(child, parentWorld: world, entity: parent, invisible: hidden, game: game) }
    }

    @discardableResult
    private mutating func entity(for prim: USDPrim, mesh: USDPrim, world: USDAffine, parent: String?, hidden: Bool, game: Game) throws -> String? {
        guard let (position, basis, rawScale) = world.decomposed() else {
            report.warnings.append("\(prim.path): degenerate transform skipped")
            return nil
        }
        // Units and shear live in the baked mesh; the entity keeps rotation and stretch.
        let scale = rawScale / source.metersPerUnit
        let frame = USDAffine(x: basis.x * scale.x, y: basis.y * scale.y, z: basis.z * scale.z, t: position)
        guard position.inWorld, scale.max() <= 1e9, scale.min() >= 1e-6, let inverse = frame.inverse,
              let meshWorld = worlds[mesh.path] else {
            report.warnings.append("\(prim.path): transform outside the world limits skipped")
            return nil
        }
        let bake = meshWorld.then(inverse)
        let geometry = try USDImportMesh.obj(mesh, source: source, bake: bake)
        if geometry.skipped > 0 { report.warnings.append("\(mesh.path): skipped \(geometry.skipped) degenerate faces") }
        let key: String
        if let existing = meshKeys[geometry.obj] { key = existing } else {
            let stem = meshNames.unique(prim.name)
            key = options.name + "/" + stem
            meshKeys[geometry.obj] = key
            meshes.append(MeshFile(key: key, path: "\(options.modelFolder)/\(options.name)/\(stem).obj", obj: geometry.obj))
        }
        let id = uniqueID(prim)
        var e = Entity(id: id, mesh: try polygonShape(mesh, key: key, geometry: geometry.obj, bake: bake), position: position, scale: V3(scale))
        e.parent = parent
        // Meridian children inherit a hidden parent, so only mark where visibility starts.
        if hidden && parent.flatMap({ p in entities.first { $0.id == p } })?.hidden != true { e.hidden = true }
        place(&e, position: position, basis: basis, scale: scale)
        frames[id] = prim.path
        if let path = binding(mesh) {
            e.visualMaterial = look(path, game: game)
        } else if let tint = source.value(mesh, "primvars:displayColor").flatMap({ $0.items.first?.v3 ?? $0.v3 }) {
            e.color = V3(pointwiseMax(tint, .zero))
        }
        entities.append(e)
        return id
    }

    /// The saved Meridian ID, or the prim name, made unique in the scene.
    mutating func uniqueID(_ prim: USDPrim) -> String {
        var id = (prim.metadata["customData"].flatMap { if case .dictionary(let d) = $0 { d["meridianId"]?.text } else { nil } }) ?? prim.name
        if id.isEmpty || id.count > 160 { id = prim.name }
        var n = 2
        let base = id
        while ids.contains(id) { id = "\(base)_\(n)"; n += 1 }
        ids.insert(id)
        return id
    }

    /// Set an entity's transform from a world placement, relative to its parent's.
    mutating func place(_ e: inout Entity, position: D3, basis: Basis, scale: D3, record: Bool = true) {
        e.position = position
        e.scale = V3(scale)
        basis.apply(to: &e)
        if let parent = e.parent, let p = placed[parent] {
            e.position = p.basis.inverse(position - p.position) / p.scale
            e.scale = V3(scale / p.scale)
            p.basis.compose(&e, relative: true)
        }
        if record { placed[e.id] = (position, basis, scale) }
    }

    /// The nearest bound material path, walking up from the mesh.
    private func binding(_ prim: USDPrim) -> String? {
        var node: USDPrim? = prim
        while let p = node {
            if let target = p.relationships["material:binding"]?.first, source.layer.index[target] != nil { return target }
            node = p.parent
        }
        return nil
    }

    private mutating func look(_ path: String, game: Game) -> String? {
        if let name = lookNames[path] { return name }
        guard let prim = source.layer.index[path] else { return nil }
        var material = USDImportMaterial.material(prim, source: source, textures: &textures, warnings: &report.warnings)
        if let link = material.physicalMaterial, game.physicalMaterial(named: link) == nil {
            report.warnings.append("\(path): unknown physical material \(link) dropped")
            material.physicalMaterial = nil
        }
        let preferred = source.value(prim, "meridian:visualMaterial")?.text ?? prim.name
        var name: String
        if VisualMaterial.named(preferred, library: library) == material {
            name = preferred
        } else {
            name = VisualMaterial.validKey(preferred) ? preferred : USDNames.identifier(prim.name)
            var n = 2
            let base = name
            while !VisualMaterial.validName(name) || library[name] != nil { name = "\(base)_\(n)"; n += 1 }
            library[name] = material
            materials.append((name, material))
        }
        lookNames[path] = name
        return name
    }

    func lightColor(_ prim: USDPrim) -> (V3, Float) {
        let color = source.value(prim, "inputs:color")?.v3.map { V3(pointwiseMax($0, .zero)) } ?? V3(repeating: 1)
        let exposure = source.number(prim, "inputs:exposure") ?? 0
        let intensity = Float((source.number(prim, "inputs:intensity") ?? 1) * pow(2, exposure))
        return (color, max(0, intensity))
    }

    private mutating func importLight(_ prim: USDPrim, world: USDAffine, owner: String?) throws {
        let (color, intensity) = lightColor(prim)
        var frame = world
        let attach = owner.flatMap { id in entities.firstIndex { $0.id == id && $0.light == nil } }
        if let i = attach, let p = placed[entities[i].id] {
            let entityFrame = USDAffine(x: p.basis.x * p.scale.x, y: p.basis.y * p.scale.y, z: p.basis.z * p.scale.z, t: p.position)
            guard let inverse = entityFrame.inverse else { return }
            frame = world.then(inverse)
        }
        var light = PointLight(position: frame.t, color: color, intensity: intensity,
                               radius: Float(source.number(prim, "meridian:range") ?? 10))
        if let angle = source.number(prim, "inputs:shaping:cone:angle"), angle < 90 {
            let outer = Float(min(angle, 89.9) * .pi / 180)
            let softness = Float(source.number(prim, "inputs:shaping:cone:softness") ?? 0)
            let inner = Float(source.number(prim, "meridian:innerAngle") ?? Double(outer * (1 - min(1, max(0, softness)))))
            let axis = -frame.z
            let length = (axis * axis).sum().squareRoot()
            if length > 0 { light.cone = SpotCone(direction: V3(axis / length), inner: min(inner, outer - 0.001), outer: outer) }
        }
        guard light.isValid else { report.warnings.append("\(prim.path): light outside the supported range skipped"); return }
        if let i = attach { entities[i].light = light } else { worldLights.append(light) }
    }

    private mutating func importCamera(_ prim: USDPrim, world: USDAffine) throws {
        guard options.camera else { return }
        guard camera == nil else { report.warnings.append("\(prim.path): only the first camera is imported"); return }
        if source.value(prim, "projection")?.text == "orthographic" { report.warnings.append("\(prim.path): orthographic projection imported as perspective") }
        let back = world.z / max(1e-12, (world.z * world.z).sum().squareRoot())
        let forward = -back
        let focal = source.number(prim, "focalLength") ?? 50
        let aperture = source.number(prim, "verticalAperture") ?? 15.2908
        var eye = Camera(position: world.t, yaw: Float(atan2(forward.x, -forward.z)),
                         pitch: Float(asin(max(-1, min(1, forward.y)))), fovY: Float(2 * atan(aperture * 0.5 / max(focal, 1e-6))))
        if let range = source.value(prim, "clippingRange")?.numbers, range.count == 2 {
            eye.near = Float(max(0.0001, range[0] * source.metersPerUnit))
            eye.far = Float(min(1e9, range[1] * source.metersPerUnit))
        }
        if let stop = source.number(prim, "fStop"), stop > 0 {
            eye.lens = CameraLens(fStop: Float(stop), focusDistance: source.number(prim, "focusDistance").map { Float($0 * source.metersPerUnit) })
        }
        eye.fovY = min(3.13, max(0.01, eye.fovY))
        guard eye.isValid else { report.warnings.append("\(prim.path): camera outside the supported range skipped"); return }
        camera = eye
    }

    func apply(to game: Game, root: URL) throws {
        for mesh in meshes { try game.register(SceneAsset(kind: "mesh", path: mesh.path), as: mesh.key, assetRoot: root) }
        for file in environments { try game.register(SceneAsset(kind: "environment", path: file.path), as: file.key, assetRoot: root) }
        for (key, recipe) in shapes { try game.modelShape(recipe, as: key) }
        for file in textures.files {
            let path = "\(options.textureFolder)/\(options.name)/\(file.key.dropFirst(options.name.count + 1)).\(file.ext)"
            try game.register(SceneAsset(kind: file.kind, path: path), as: file.key, assetRoot: root)
        }
        for (name, material) in materials { try game.setVisualMaterial(material, named: name) }
        for e in entities { try game.upsert(e) }
        var environment = game.environment
        environment.lights += worldLights
        if let sun {
            environment.sunDirection = sun.direction
            environment.sunColor = sun.color
        }
        if let sky { environment.skyLight = sky }
        if environment != game.environment {
            guard environment.isValid else { throw USDError("The imported lights are outside the supported range") }
            game.environment = environment
        }
        if let camera { game.camera = camera }
        if let name = options.sequence, let sequence { try game.setCutscene(sequence, named: name) }
    }
}
