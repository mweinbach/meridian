import Foundation

public struct InterchangeReport: Codable, Sendable {
    public let entity, model, path: String
    public let parts, triangles: Int
    public let materials, joints, clips: [String]
    public let durations: [String: Float]
    public let warnings: [String]
}

public extension Game {
    /// One entity per file keeps the local hierarchy, skin palette and takes
    /// together. The entity's own transform remains free for scene placement.
    func importFBX(from url: URL, assetRoot: URL, name: String, modelFolder: String = "models",
                   parent: String? = nil, clip: String? = nil) throws -> InterchangeReport {
        try importInterchange(url, format: "fbx", root: assetRoot, name: name, folder: modelFolder, parent: parent, clip: clip)
    }

    func importAlembic(from url: URL, assetRoot: URL, name: String, modelFolder: String = "models",
                       parent: String? = nil) throws -> InterchangeReport {
        try importInterchange(url, format: "abc", root: assetRoot, name: name, folder: modelFolder, parent: parent, clip: nil)
    }

    private func importInterchange(_ url: URL, format: String, root: URL, name: String,
                                   folder: String, parent: String?, clip: String?) throws -> InterchangeReport {
        guard VisualMaterial.validKey(name), !name.contains("/"), entities[name] == nil,
              !meridianAssets.keys.contains(where: { $0.hasPrefix(name + "/") }) else {
            throw ModelingError("Choose an unused entity and asset name without slashes")
        }
        if let parent, entities[parent] == nil { throw ModelingError("Unknown import parent \(parent)") }
        guard url.pathExtension.lowercased() == format else { throw ModelingError("Expected a .\(format) file") }
        let suffix = format == "fbx" ? "glb" : "abc"
        let key = name + "/Model", path = "\(folder)/\(name)/Model.\(suffix)"
        let target = try SceneAsset.resolve(path, root: root)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: target.path) else { throw ModelingError("\(path) already exists") }
        let input = try Data(contentsOf: url, options: .mappedIfSafe)
        guard input.count <= 512 << 20 else { throw ModelingError("Import files up to 512 MiB") }
        let data: Data, warnings: [String]
        if format == "fbx" {
            (data, warnings) = try FBXImport.convert(input)
        } else {
            guard input.starts(with: "Ogawa".utf8) else { throw ModelingError("Expected Alembic Ogawa. Legacy HDF5 caches need conversion first.") }
            data = input
            warnings = ["PolyMesh geometry only. Materials, visibility and non-mesh objects are omitted. Coordinates are Y-up metres."]
        }
        let model: Model
        do { model = try Model(data: data, baseURL: root) }
        catch let error as GLTFError { throw ModelingError("FBX model: \(error.reason)") }
        if let clip, !model.animations.contains(clip) { throw ModelingError("Unknown FBX take \(clip). Available: \(model.animations.joined(separator: ", "))") }
        var entity = Entity(id: name, mesh: key, position: .zero, parent: parent)
        if let selected = clip ?? model.animations.first {
            entity.clips = [AnimationKey(tick: tick, clip: selected, loop: format == "fbx")]
        }
        let asset = SceneAsset(kind: "model", path: path)
        func install(_ game: Game, publish: () throws -> Void) throws {
            try game.register(asset, as: key, assetRoot: root, mesh: nil, model: model, publish: publish)
            try game.upsert(entity)
        }
        try install(fork(), publish: {})
        try Task.checkCancellation()
        var written = false
        do {
            try install(self) {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .withoutOverwriting)
                written = true
            }
        } catch {
            if written { try? fm.removeItem(at: target) }
            throw error
        }
        let parts = model.parts
        return InterchangeReport(entity: name, model: key, path: path, parts: parts.count,
                                 triangles: parts.reduce(0) { $0 + $1.mesh.indexCount / 3 },
                                 materials: Set(parts.compactMap(\.materialName)).sorted(), joints: model.jointNames,
                                 clips: model.animations, durations: model.animationDurations, warnings: warnings + (model.alembic?.warnings ?? []))
    }
}
