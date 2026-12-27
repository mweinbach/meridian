import Foundation

/// Resolve the requested scene, never the session's current project or an
/// absolute path from a saved file. Nested projects have their own asset root.
struct LibraryScene {
    let snapshot: Game.Snapshot
    let root: URL
    let url: URL
    let consumer: URL?

    init(_ source: String, root: URL, excluding scene: URL? = nil) throws {
        let input = try SceneAsset.resolve(source, root: root)
        let location = try GameProject.locate(input)
        url = location.scene
        consumer = scene?.standardizedFileURL
        guard url.standardizedFileURL != consumer else {
            throw LibraryIssue(.cycle, "A scene cannot link to itself (\(source)).")
        }
        let folder = location.project?.root ?? input.deletingLastPathComponent()
        // A standalone library beside its consumer uses the caller's asset
        // root. A nested manifest can only narrow that root.
        self.root = folder.pathComponents.starts(with: root.pathComponents) && location.project != nil ? folder : root
        let path = url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
        guard url.pathComponents.starts(with: root.pathComponents),
              try SceneAsset.resolve(path, root: root).standardizedFileURL == url.standardizedFileURL else {
            throw SceneError.invalidAsset(source)
        }
        snapshot = try JSONDecoder().decode(Game.Snapshot.self, from: Data(contentsOf: url))
        guard snapshot.version == 1 else { throw SceneError.invalidSnapshot }
    }

    /// Follow only the selected instance's provenance. An unrelated object
    /// with a missing source does not break the entire library.
    func validateChain(_ original: String, visited: Set<String> = []) throws {
        guard let upstream = snapshot.assetLinks?[original] else { return }
        guard !visited.contains(url.path), visited.count < 64 else {
            throw LibraryIssue(.cycle, "Asset library cycle or chain longer than 64 scenes at \(url.lastPathComponent).")
        }
        let next = try LibraryScene(upstream.source, root: root, excluding: consumer)
        try next.validateChain(upstream.original, visited: visited.union([url.path]))
        let current = try LibrarySelection(next, entity: upstream.original, name: original, id: upstream.id, checkChain: false)
        guard current.revision == upstream.revision else {
            throw LibraryIssue(.changed, "Refresh \(original) in \(url.lastPathComponent) before refreshing its consumers.")
        }
    }
}

/// Only the dependency closure of the selected object enters the consumer.
/// Names are private to the instance. Paths retain glTF's directory structure.
struct LibraryResources: Codable {
    var files: [String: SceneAsset] = [:]
    var shapes: [String: ShapeRecipe] = [:]
    var looks: [String: VisualMaterial] = [:]
    var physical: [String: PhysicalMaterial] = [:]
    var clips: [String: PoseClip] = [:]
    var bindings: [String: SkinBinding] = [:]
    var skeletons: [String: Skeleton] = [:]
    var sculpts: [String: String] = [:]
    var notes: [String: SculptNotes] = [:]
    var parts: [String: [SculptPartMaterial]] = [:]

    init() {}

    /// With a selection, read the original, unprefixed source definitions.
    /// Otherwise inspect this instance's installed resources for conflicts.
    init(_ scene: Game.Snapshot, prefix: String, selected: LibraryResources? = nil) {
        func owned<T>(_ values: [String: T]?, _ keys: [String: T]?) -> [String: T] {
            if let keys {
                var result = [String: T]()
                for key in keys.keys {
                    let name = String(key.dropFirst(prefix.count))
                    result[name] = values?[name]
                }
                return result
            }
            return (values ?? [:]).filter { $0.key.hasPrefix(prefix) }
        }
        files = owned(scene.meridianAssets, selected?.files)
        shapes = owned(scene.shapes, selected?.shapes)
        physical = owned(scene.physicalMaterials, selected?.physical)
        clips = owned(scene.poseClips, selected?.clips)
        bindings = owned(scene.bindings, selected?.bindings)
        skeletons = owned(scene.skeletons, selected?.skeletons)
        sculpts = owned(scene.sculpts, selected?.sculpts)
        notes = owned(scene.sculptNotes, selected?.notes)
        parts = owned(scene.sculptMaterials, selected?.parts)
        // Installed looks are editable. AssetLink.looks tracks their baseline.
        if let selected { looks = owned(scene.visualMaterials, selected.looks) }
    }

    func replace(in scene: inout Game.Snapshot, prefix: String) {
        func replacing<T>(_ old: [String: T]?, with incoming: [String: T]) -> [String: T]? {
            var result = (old ?? [:]).filter { !$0.key.hasPrefix(prefix) }
            result.merge(incoming) { _, new in new }
            return result.isEmpty ? nil : result
        }
        scene.meridianAssets = replacing(scene.meridianAssets, with: files) ?? [:]
        scene.shapes = replacing(scene.shapes, with: shapes)
        scene.visualMaterials = replacing(scene.visualMaterials, with: looks)
        scene.physicalMaterials = replacing(scene.physicalMaterials, with: physical)
        scene.poseClips = replacing(scene.poseClips, with: clips)
        scene.bindings = replacing(scene.bindings, with: bindings)
        scene.skeletons = replacing(scene.skeletons, with: skeletons)
        scene.sculpts = replacing(scene.sculpts, with: sculpts)
        scene.sculptNotes = replacing(scene.sculptNotes, with: notes)
        scene.sculptMaterials = replacing(scene.sculptMaterials, with: parts)
    }

    mutating func cache(from source: URL, to folder: URL, prefix: String) throws {
        for (name, item) in files {
            try Task.checkCancellation()
            try SceneAsset.copy(from: SceneAsset.resolve(item.path, root: source),
                                to: SceneAsset.resolve(item.path, root: folder))
            files[name] = item.linked(path: prefix + "/" + item.path, physical: item.physicalMaterial)
        }
    }

    func paths(root: URL) throws -> [String] {
        var paths = Set<String>()
        for item in files.values {
            paths.insert(item.path)
            let file = try SceneAsset.resolve(item.path, root: root)
            let parent = String(item.path.dropLast(file.lastPathComponent.count))
            for relative in try SceneAsset.dependencies(of: file) { paths.insert(parent + relative) }
        }
        return paths.sorted()
    }

    func digest(root: URL, instance: Entity? = nil, fileRevision: String? = nil) throws -> String {
        var digest = SHA256Digest()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var input = self
        if instance == nil { input.looks = [:] }
        digest.update(try encoder.encode(input))
        if let instance { digest.update(try encoder.encode(instance)) }
        digest.update(try fileRevision ?? Self.fileDigest(paths: paths(root: root), root: root))
        return digest.finish()
    }

    static func fileDigest(paths: [String], root: URL) throws -> String {
        var digest = SHA256Digest()
        for path in paths {
            try Task.checkCancellation()
            let file = try SceneAsset.resolve(path, root: root)
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var content = SHA256Digest()
            while let block = try handle.read(upToCount: 128 * 1024), !block.isEmpty {
                try Task.checkCancellation()
                content.update(block)
            }
            digest.update(path)
            digest.update(content.finish())
        }
        return digest.finish()
    }
}

private extension SceneAsset {
    func linked(path: String, physical: String?) -> SceneAsset {
        SceneAsset(kind: kind, path: path, surface: surface, physicalMaterial: physical, recipe: recipe)
    }
}

struct LibrarySelection {
    var instance: Entity
    var resources = LibraryResources()
    let revision: String
    let fileRevision: String
    let dependencies: [String]

    init(_ library: LibraryScene, entity original: String, name: String, id: UUID, checkChain: Bool = true) throws {
        let scene = library.snapshot
        guard var object = scene.entities.first(where: { $0.id == original }) else {
            throw LibraryIssue(.missing, "Library entity \(original) is missing from \(library.url.lastPathComponent). Relink it or make it unique.")
        }
        if checkChain { try library.validateChain(original) }
        let originalObject = object
        let prefix = id.uuidString + "/"
        func key(_ old: String) -> String { prefix + old }
        var selected = LibraryResources()
        func physical(_ old: String?) throws -> String? {
            guard let old else { return nil }
            guard let material = scene.physicalMaterials?[old] else {
                guard Game.material(old, library: [:]) != nil else { throw SceneError.missingAsset(old) }
                return old
            }
            selected.physical[key(old)] = material
            return key(old)
        }
        func file(_ old: String) throws -> String {
            guard let item = scene.meridianAssets[old] else { throw SceneError.missingAsset(old) }
            selected.files[key(old)] = try item.linked(path: item.path, physical: physical(item.physicalMaterial))
            selected.sculpts[key(old)] = scene.sculpts?[old]
            selected.notes[key(old)] = scene.sculptNotes?[old]
            return key(old)
        }
        func look(_ material: VisualMaterial) throws -> VisualMaterial {
            var result = material
            result.physicalMaterial = try physical(material.physicalMaterial)
            result.texture = try material.texture.map(file)
            result.normalMap = try material.normalMap.map(file)
            result.orm = try material.orm.map(file)
            result.height = try material.height.map(file)
            result.emissionMap = try material.emissionMap.map(file)
            result.clearcoatMap = try material.clearcoatMap.map(file)
            result.sheenMap = try material.sheenMap.map(file)
            result.transmissionMap = try material.transmissionMap.map(file)
            result.opacityMap = try material.opacityMap.map(file)
            if let graph = material.shaderGraph, !graph.textureKeys.isEmpty {
                var nodes = graph.nodes
                for (id, node) in graph.nodes where node.kind == "image" || node.kind == "normalImage" {
                    if case .text(let texture) = node.inputs["texture"] {
                        nodes[id]?.inputs["texture"] = .text(try file(texture))
                    }
                }
                result.shaderGraph = try ShaderGraph(nodes: nodes, outputs: graph.outputs, bakeSize: graph.bakeSize)
            }
            return result
        }
        var visiting = Set<String>()
        func geometry(_ old: String) throws -> String {
            if old == "cube" || old == "sphere" { return old }
            let new = key(old)
            guard visiting.insert(old).inserted else { throw LibraryIssue(.cycle, "Geometry cycle at \(old)") }
            defer { visiting.remove(old) }
            if selected.shapes[new] != nil || selected.bindings[new] != nil { return new }
            if var recipe = scene.shapes?[old] {
                for dependency in recipe.dependencies {
                    recipe = recipe.renamingReferences(dependency, to: try geometry(dependency))
                }
                selected.shapes[new] = recipe
            } else if var binding = scene.bindings?[old] {
                binding.shape = try geometry(binding.shape)
                selected.skeletons[key(binding.skeleton)] = scene.skeletons?[binding.skeleton]
                binding.skeleton = key(binding.skeleton)
                selected.bindings[new] = binding
            } else {
                _ = try file(old)
            }
            if let parts = scene.sculptMaterials?[old] {
                selected.parts[new] = try parts.map { part in
                    var copy = part
                    copy.model = try part.model.map(file)
                    copy.fallback = try part.fallback.map(look)
                    return copy
                }
            }
            return new
        }
        func animation(_ name: String) throws -> String {
            guard var pose = scene.poseClips?[name] else { return name }
            pose.model = try geometry(pose.model)
            selected.clips[key(name)] = pose
            return key(name)
        }

        object.id = name
        object.parent = nil
        object.joint = nil
        // A source constraint must never bind to an unrelated object that
        // happens to have the same name in the receiving scene.
        func target(_ reference: String?) throws -> String? {
            guard let reference else { return nil }
            guard reference == original else {
                throw LibraryIssue(.invalid, "\(original) references another scene object, \(reference). Choose a standalone library object.")
            }
            return name
        }
        if let focus = object.camera?.focusTarget { object.camera?.focusTarget = try target(focus) }
        if var pins = object.deformable?.pins {
            for i in pins.indices { pins[i].to = try target(pins[i].to) }
            object.deformable?.pins = pins
        }
        if var constraints = object.poseStack?.constraints {
            for i in constraints.indices {
                for aim in constraints[i].targets { _ = try target(aim.entity) }
                if let path = constraints[i].curve { constraints[i].curve = try geometry(path) }
            }
            object.poseStack?.constraints = constraints
            object.poseStack = object.poseStack?.renamingEntity(original, to: name)
        }
        object.mesh = try geometry(object.mesh)
        object.texture = try object.texture.map(file)
        object.normalMap = try object.normalMap.map(file)
        object.orm = try object.orm.map(file)
        object.emissionMap = try object.emissionMap.map(file)
        object.physicalMaterial = try physical(object.physicalMaterial)
        if let old = object.visualMaterial, let material = scene.visualMaterials?[old] {
            selected.looks[key(old)] = try look(material)
            object.visualMaterial = key(old)
        } else if let old = object.visualMaterial, VisualMaterial.named(old, library: [:]) == nil {
            throw SceneError.missingAsset(old)
        }
        if let clip = object.audio?.clip { object.audio?.clip = try file(clip) }
        if let texture = object.particles?.texture { object.particles?.texture = try file(texture) }
        object.animation = try object.animation.map(animation)
        if var keys = object.clips {
            for i in keys.indices { keys[i].clip = try keys[i].clip.map(animation) }
            object.clips = keys
        }
        if var retarget = object.retarget {
            retarget.source = try geometry(retarget.source)
            retarget.clip = try animation(retarget.clip)
            object.retarget = retarget
        }
        if var layers = object.poseStack?.layers {
            for i in layers.indices { layers[i].clip = try animation(layers[i].clip) }
            object.poseStack?.layers = layers
        }
        instance = object
        resources = selected
        // A revision belongs to the source. Two scenes with different local
        // identifiers, placements and caches agree on the upstream revision.
        let inputs = LibraryResources(scene, prefix: prefix, selected: selected)
        dependencies = try selected.paths(root: library.root)
        fileRevision = try LibraryResources.fileDigest(paths: dependencies, root: library.root)
        revision = try inputs.digest(root: library.root, instance: originalObject, fileRevision: fileRevision)
    }
}
