import Foundation

extension SceneAsset {
    /// External buffers and images named by a glTF file, relative to that file.
    public static func dependencies(of source: URL) throws -> [String] {
        guard ["gltf", "glb"].contains(source.pathExtension.lowercased()) else { return [] }
        let (json, _) = try GLTFSource.chunks(Data(contentsOf: source, options: .mappedIfSafe))
        let descriptor = try JSONDecoder().decode(GLTFDocument.self, from: json)
        let buffers = descriptor.buffers?.compactMap(\.uri) ?? []
        let images = descriptor.images?.compactMap(\.uri) ?? []
        var result = Set<String>()
        for uri in buffers + images where !uri.hasPrefix("data:") {
            guard let path = uri.removingPercentEncoding else { throw SceneError.invalidAsset(source.path) }
            _ = try resolve(path, root: source.deletingLastPathComponent())
            result.insert(path)
        }
        return result.sorted()
    }

    /// Copies an asset and local glTF dependencies, never siblings that are not
    /// referenced by the model. Existing assets must be identical (Save As).
    public static func copy(from source: URL, to destination: URL) throws {
        let files = FileManager.default
        func transfer(_ from: URL, _ to: URL) throws {
            guard try from.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw SceneError.invalidAsset(from.path)
            }
            if files.fileExists(atPath: to.path) {
                guard files.contentsEqual(atPath: from.path, andPath: to.path) else {
                    throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: to.path])
                }
                return
            }
            try files.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: from, to: to)
        }
        let folder = source.deletingLastPathComponent()
        _ = try resolve(source.lastPathComponent, root: folder)
        for path in try dependencies(of: source) {
            let input = try resolve(path, root: folder)
            let output = try resolve(path, root: destination.deletingLastPathComponent())
            try transfer(input, output)
        }
        try transfer(source, destination)
    }
}

extension Game {
    /// Build a self-contained project directory for desktop or APK deployment. Stage
    /// beside the destination and publish only if every named resource was copied.
    public static func bundle(scene: URL, to destination: URL, maxTexture: Int? = nil) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else {
            throw ModelingError("\(destination.path) already exists. Choose a new folder for the package")
        }
        let game = Game(terrain: false)
        let root = try game.openScene(at: scene)
        try game.bundle(assetRoot: root, to: destination, maxTexture: maxTexture)
    }

    /// Package the current simulation, including pending agent or editor edits.
    /// A positive maxTexture selects the largest fitting mip for each surface
    /// and limits 2:1 panoramas by height. Omit it to copy assets byte for byte.
    public func bundle(assetRoot root: URL, to destination: URL, maxTexture: Int? = nil) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else {
            throw ModelingError("\(destination.path) already exists. Choose a new folder for the package")
        }
        if let maxTexture, maxTexture <= 0 { throw ModelingError("maxTexture must be a positive pixel count") }
        let stage = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: stage) }
        for asset in meridianAssets.values where asset.kind != "sculpt" {
            try SceneAsset.copy(from: SceneAsset.resolve(asset.path, root: root),
                                to: SceneAsset.resolve(asset.path, root: stage))
        }
        try writeSculpts(assetRoot: stage)
        if let maxTexture {
            var cook = SurfaceCook(limit: maxTexture)
            try cook.run(game: self, stage: stage)
        }
        // Capture the closed set of files so Android can unpack only these assets
        // without depending on AAssetDir (which omits nested directories).
        guard let entries = manager.enumerator(atPath: stage.path) else { throw CocoaError(.fileReadUnknown) }
        var files: [String] = []
        for case let path as String in entries {
            let url = stage.appendingPathComponent(path)
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { files.append(path) }
        }
        try JSONEncoder().encode(files.sorted()).write(to: stage.appendingPathComponent("resources.json"), options: .withoutOverwriting)
        // Deployment uses the resolved meshes, materials and cached files.
        // A runtime package never needs or consults authoring sources.
        var entry = try snapshot(startingWith: playback)
        entry.assetLinks = nil
        try Self.encode(entry).write(to: stage.appendingPathComponent("main.scene.json"), options: .withoutOverwriting)
        try manager.moveItem(at: stage, to: destination)
    }
}
