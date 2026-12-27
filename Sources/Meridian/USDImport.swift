import Foundation

extension Game {
    /// Read a `.usda`, `.usdc` (auto-converted via `usdcat` on macOS when `convertBinary` is true),
    /// or `.usdz` into the scene. Meshes, skinned models and textures become project files under
    /// `assetRoot`, materials join the library, and the whole import commits only if every step succeeds.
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
        let source = try USDSource(url: url, convertBinary: options.convertBinary,
                                   animatePoints: options.sequence != nil, maxSamples: options.maxSamples)
        let plan = try USDImportPlan(source: source, game: self, options: options)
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
            for model in plan.modelFiles { try write(model.data, model.path) }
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
    var modelFiles: [(key: String, path: String, data: Data)] = []
    var skeletons: [(key: String, skeleton: Skeleton)] = []
    var poseClips: [(name: String, clip: PoseClip)] = []
    var areaLightPrims: [String: String] = [:]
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
    /// The mesh prim of each entity that stands for a transform and the mesh under it.
    var folded: [String: String] = [:]
    let source: USDSource
    var worlds: [String: USDAffine] = [:]
    var placed: [String: (position: D3, basis: Basis, scale: D3)] = [:]
    var lookNames: [String: String?] = [:]
    var meshKeys: [String: String] = [:]
    private struct PrototypeBake: Hashable {
        let path: String
        let matrix: [Double]
        let uv: SIMD2<Double>
    }
    private var sharedMeshes: [PrototypeBake: String] = [:]
    private var nextSuffix: [String: Int] = [:]
    var meshNames = USDNames()
    var ids: Set<String>
    var skelKeys: Set<String>
    var clipNames: Set<String>
    var library: [String: VisualMaterial]

    init(source: USDSource, game: Game, options: USDImportOptions) throws {
        self.source = source
        self.options = options
        textures = USDTextureTable(prefix: options.name)
        ids = Set(game.entities.keys)
        skelKeys = Set(game.skeletons.keys)
        clipNames = Set(game.poseClips.keys)
        library = game.visualMaterials
        report.warnings = source.layer.warnings
        var parent: (id: String, placement: (position: D3, basis: Basis, scale: D3))?
        if let id = options.parent, let e = game.presentedEntity(id) {
            parent = (id, (e.position, Basis(e), D3(e.scale)))
        }
        if let parent { placed[parent.id] = parent.placement }
        for prim in source.layer.prims {
            try visit(prim, parentWorld: source.stage, entity: parent?.id, game: game)
        }
        if options.sequence != nil { try animate(game: game) }
        if entities.isEmpty && worldLights.isEmpty && camera == nil && sun == nil && sky == nil {
            let details = report.warnings.prefix(5).joined(separator: ". ")
            throw USDError("The stage has no meshes, cameras or lights to import" + (details.isEmpty ? "" : ". " + details))
        }
        report.entities = entities.map(\.id)
        report.materials = materials.map(\.name)
        report.assets = meshes.map(\.key) + modelFiles.map(\.key) + textures.files.map(\.key) + environments.map(\.key)
        report.lights = worldLights.count + entities.filter { $0.light != nil }.count
        report.camera = camera != nil
        report.sun = sun != nil
        if options.dome { report.sky = sky != nil }
        if options.polygons { report.shapes = shapes.map(\.key) }
        if !skeletons.isEmpty { report.skeletons = skeletons.map(\.key) }
        if !poseClips.isEmpty { report.poseClips = poseClips.map(\.name) }
        if let name = options.sequence, let sequence {
            report.sequence = name
            report.tracks = sequence.tracks?.count ?? 0
        }
    }

    mutating func visitChild(_ prim: USDPrim, parentWorld: USDAffine, entity parent: String?, game: Game) throws {
        try visit(prim, parentWorld: parentWorld, entity: parent, game: game)
    }

    private mutating func visit(_ prim: USDPrim, parentWorld: USDAffine, entity parent: String?, game: Game) throws {
        guard !source.layer.prototypes.contains(prim.path), prim.specifier == "def", prim.metadata["active"]?.number != 0 else { return }
        if ["Material", "Shader", "NodeGraph", "GeomSubset"].contains(prim.type) { return }
        let local = try source.local(prim)
        let reset = source.resets(prim)
        let world = local.then(reset ? source.stage : parentWorld)
        // Nor does it follow an entity above it that moves later.
        let parent = reset ? options.parent.flatMap { placed[$0] == nil ? nil : $0 } : parent
        worlds[prim.path] = world
        switch prim.type {
        case "Mesh":
            try entity(for: prim, mesh: prim, world: world, parent: parent, game: game)
        case "SkelRoot" where options.skeletons:
            if try importSkelRoot(prim, world: world, parent: parent, game: game) { return }
            fallthrough
        case "Xform", "", "Scope", "SkelRoot", "PointInstancer":
            let kept = prim.children.filter { !source.layer.prototypes.contains($0.path) && $0.specifier == "def" && $0.metadata["active"]?.number != 0 }
            let meshes = kept.filter { $0.type == "Mesh" }
            var owner = parent
            // An entity hides everything under it, so a mesh that is hidden on its own stays apart from its siblings.
            let folds = meshes.count == 1 && !["Scope", "PointInstancer"].contains(prim.type) && !source.resets(meshes[0])
                && !meshes[0].attributes.contains(where: { $0.key.hasPrefix("xformOp:") && !$0.value.samples.isEmpty })
                && (kept.count == 1 || meshes[0].attributes["visibility"]?.everReads("invisible") != true)
            if folds {
                worlds[meshes[0].path] = try source.local(meshes[0]).then(world)
                owner = try entity(for: prim, mesh: meshes[0], world: world, parent: parent, game: game)
            }
            for child in prim.children where !(folds && child === meshes[0]) {
                try visit(child, parentWorld: world, entity: owner, game: game)
            }
            return
        case "Camera":
            try importCamera(prim, world: world)
            if options.cameras {
                let owner = try cameraEntity(prim, world: world, parent: parent) ?? parent
                for child in prim.children { try visit(child, parentWorld: world, entity: owner, game: game) }
                return
            }
        case "DistantLight":
            guard options.lights else { break }
            if sun != nil { report.warnings.append("\(prim.path): only the first distant light becomes the sun"); break }
            let (color, intensity) = lightColor(prim)
            let direction = world.z / max(1e-12, (world.z * world.z).sum().squareRoot())
            sun = (V3(direction), color * intensity)
        case "SphereLight":
            guard options.lights else { break }
            let treatAsPoint = source.number(prim, "treatAsPoint").map { $0 != 0 }
            let hasRadius = (source.number(prim, "inputs:radius") ?? 0) > 0
                || prim.attributes["inputs:radius"]?.samples.contains { ($0.value.number ?? 0) > 0 } == true
            if treatAsPoint != true && hasRadius {
                try importAreaLight(prim, world: world, owner: parent)
            } else {
                try importLight(prim, world: world, owner: parent)
            }
        case "DiskLight", "RectLight", "CylinderLight":
            guard options.lights else { break }
            try importAreaLight(prim, world: world, owner: parent)
        case "DomeLight" where options.dome && options.lights:
            try importDome(prim, world: world)
        case "DomeLight":
            report.warnings.append("\(prim.path): dome lights are not imported; set an environment map instead")
        default:
            report.warnings.append("\(prim.path): \(prim.type) prims are not imported")
        }
        for child in prim.children { try visit(child, parentWorld: world, entity: parent, game: game) }
    }

    @discardableResult
    private mutating func entity(for prim: USDPrim, mesh: USDPrim, world: USDAffine, parent: String?, game: Game) throws -> String? {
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
        var bake = meshWorld.then(inverse)
        // Eliminate round-off from cancelling the point's world pose. A
        // sheared or mirrored copy still requires its own baked geometry.
        if mesh.prototypePath != nil {
            let residual = world.then(inverse)
            let unit = source.metersPerUnit
            let uniform = USDAffine(x: D3(unit, 0, 0), y: D3(0, unit, 0), z: D3(0, 0, unit), t: .zero)
            if zip(residual.values.prefix(9), uniform.values).allSatisfy({ abs($0 - $1) < unit * 1e-10 }) {
                if mesh === prim { bake = uniform }
                else { bake = try source.local(mesh).then(uniform) }
            }
        }
        let prototype = mesh.prototypePath.map { PrototypeBake(path: $0, matrix: bake.values, uv: source.uvScale(mesh)) }
        let key: String
        if let prototype, let existing = sharedMeshes[prototype] {
            key = existing
        } else {
            let geometry = try USDImportMesh.obj(mesh, source: source, bake: bake)
            if geometry.skipped > 0 { report.warnings.append("\(mesh.path): skipped \(geometry.skipped) degenerate faces") }
            let asset: String
            if let existing = meshKeys[geometry.obj] { asset = existing } else {
                let stem = meshNames.unique(prim.name)
                asset = options.name + "/" + stem
                meshKeys[geometry.obj] = asset
                meshes.append(MeshFile(key: asset, path: "\(options.modelFolder)/\(options.name)/\(stem).obj", obj: geometry.obj))
            }
            key = try polygonShape(mesh, key: asset, geometry: geometry.obj, bake: bake)
            if let prototype { sharedMeshes[prototype] = key }
        }
        let id = uniqueID(prim)
        var e = Entity(id: id, mesh: key, position: position, scale: V3(scale))
        e.parent = parent
        frames[id] = prim.path
        if mesh !== prim { folded[id] = mesh.path }
        if hides(e) { e.hidden = true }
        place(&e, position: position, basis: basis, scale: scale)
        if let path = source.binding(mesh) {
            e.visualMaterial = look(path, game: game)
        } else if let tint = source.value(mesh, "primvars:displayColor").flatMap({ $0.items.first?.v3 ?? $0.v3 }) {
            e.color = V3(pointwiseMax(tint, .zero))
        }
        entities.append(e)
        return id
    }

    /// The prims an entity stands for: its mesh or camera and every prim up to its parent entity's.
    func prims(of e: Entity) -> [USDPrim] {
        let top = e.parent.flatMap { frames[$0] }
        var list: [USDPrim] = [], node = (folded[e.id] ?? frames[e.id]).flatMap { source.layer.index[$0] }
        while let p = node, p.path != top {
            list.append(p)
            node = p.parent
        }
        return list
    }

    /// Whether one of those prims is invisible. The entity inherits the rest from its parent.
    func hides(_ e: Entity, at time: Double? = nil) -> Bool {
        prims(of: e).contains { source.value($0, "visibility", at: time)?.text == "invisible" }
    }

    /// The saved Meridian ID, or the prim name, made unique in the scene.
    mutating func uniqueID(_ prim: USDPrim) -> String {
        var id = (prim.metadata["customData"].flatMap { if case .dictionary(let d) = $0 { d["meridianId"]?.text } else { nil } }) ?? prim.name
        if id.isEmpty || id.count > 160 { id = prim.name }
        let base = id
        var n = nextSuffix[base] ?? 2
        while ids.contains(id) {
            let suffix = "_\(n)"
            id = String(base.prefix(160 - suffix.count)) + suffix
            n += 1
        }
        nextSuffix[base] = n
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

    func materialBinding(_ prim: USDPrim) -> String? { source.binding(prim) }

    mutating func materialLook(_ path: String, game: Game) -> String? { look(path, game: game) }

    private mutating func look(_ path: String, game: Game) -> String? {
        let path = source.layer.index[path]?.prototypePath ?? path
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

    func apply(to game: Game, root: URL) throws {
        for mesh in meshes { try game.register(SceneAsset(kind: "mesh", path: mesh.path), as: mesh.key, assetRoot: root) }
        for model in modelFiles { try game.register(SceneAsset(kind: "model", path: model.path), as: model.key, assetRoot: root) }
        for file in environments { try game.register(SceneAsset(kind: "environment", path: file.path), as: file.key, assetRoot: root) }
        for (key, recipe) in shapes { try game.modelShape(recipe, as: key) }
        for entry in skeletons { try game.setSkeleton(entry.skeleton, named: entry.key) }
        for entry in poseClips { try game.setPoseClip(entry.clip, named: entry.name) }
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
