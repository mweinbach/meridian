import Foundation

extension SimulationCacheManifest {
    func matches(_ current: Self) -> Bool {
        key == current.key && (continuationKey == nil || continuationKey == current.continuationKey)
    }

    func inputsMatch(_ game: Game) throws -> Bool {
        guard let continuationKey else { return true }
        return try continuationKey == game.simulationInputs()
    }
}

extension Game {
    /// Snapshot columns pin the actual bodies, anchors, parent chains, forces,
    /// bindings and solver settings, but an imported mesh is saved by path.
    /// Include the live geometry as well as its backing files. No directory
    /// timestamps, cache neighbours, render receipts or absolute paths.
    func simulationInputs() throws -> String {
        var hash = SHA256Digest()
        hash.update("meridian-continuation-1")
        hash.update(gameplayStart())
        var geometry = StackDigest()
        for key in Set(entities.values.map(\.mesh)).sorted() {
            hash.update(key)
            if let mesh = assets.meshes[key] { geometry.mix(StackDigest(mesh)) }
            if let model = assets.models[key] {
                for part in model.parts { geometry.mix(StackDigest(part.mesh)) }
            }
        }
        hash.update(values: [geometry.a, geometry.b])
        for key in assets.files.keys.sorted() {
            guard let root = assets.fileRoots[key], let asset = assets.files[key] else { continue }
            try Task.checkCancellation()
            hash.update(key)
            if let sculpt = sculptFileKey(key) {
                hash.update(sculpt)
                continue
            }
            let file = try SceneAsset.resolve(asset.path, root: root)
            hash.update(try RenderDigest.file(file))
            for path in try SceneAsset.dependencies(of: file) {
                hash.update(path)
                hash.update(try RenderDigest.file(SceneAsset.resolve(path, root: file.deletingLastPathComponent())))
            }
        }
        return hash.finish()
    }
}
