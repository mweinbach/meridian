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
        var transfer = SceneFileTransfer()
        try transfer.includeAsset(from: source, to: destination)
        try transfer.copy()
    }
}

/// Preflight every named input before publishing a scene. Multiple materials,
/// glTFs and grades can name the very same file.
package struct SceneFileTransfer {
    package enum Purpose {
        case saveAs(paintMaps: [String: String])
        case deployment
        case render(RenderJobPlan)
    }

    private var files: [(source: URL, target: URL)] = []
    private var sources: [URL: URL] = [:]

    package init() {}

    package mutating func include(_ source: URL, to target: URL) throws {
        guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw SceneError.invalidAsset(source.path)
        }
        let existing = sources[target] ?? target
        if sources[target] != nil || FileManager.default.fileExists(atPath: target.path) {
            guard source == existing || FileManager.default.contentsEqual(atPath: source.path, andPath: existing.path) else {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: target.path])
            }
            return
        }
        sources[target] = source
        files.append((source, target))
    }

    fileprivate mutating func includeAsset(from source: URL, to destination: URL) throws {
        let folder = source.deletingLastPathComponent()
        _ = try SceneAsset.resolve(source.lastPathComponent, root: folder)
        for path in try SceneAsset.dependencies(of: source) {
            let input = try SceneAsset.resolve(path, root: folder)
            let output = try SceneAsset.resolve(path, root: destination.deletingLastPathComponent())
            try include(input, to: output)
        }
        try include(source, to: destination)
    }

    /// Sculpts are written from memory. Paint documents may already have
    /// scheduled their registered maps under a different texture folder.
    package mutating func include(_ game: Game, from root: URL, to destination: URL, for purpose: Purpose) throws {
        var paths: Set<String>
        var remapped = [String: String]()
        switch purpose {
        case .saveAs(let maps):
            remapped = maps
            paths = game.compositePaths()
            // Carry editable drafts when available. A long-disconnected,
            // missing plate must not prevent a copy of a working project.
            for path in game.compositePaths(includeDisabled: true).subtracting(paths).sorted() {
                let source = try SceneAsset.resolve(path, root: root)
                if FileManager.default.fileExists(atPath: source.path) { paths.insert(path) }
            }
        case .deployment:
            paths = game.compositePaths()
        case .render(let plan):
            paths = try game.compositePaths(for: plan)
        }
        for (key, asset) in game.meridianAssets where asset.kind != "sculpt" && remapped[key] == nil {
            paths.insert(asset.path)
        }
        for path in paths.sorted() {
            try includeAsset(from: SceneAsset.resolve(path, root: root),
                             to: SceneAsset.resolve(path, root: destination))
        }
    }

    /// Keep pre-existing files on failure, including identical inputs.
    package func copy(_ save: () throws -> Void = {}) throws {
        var copied: [URL] = []
        do {
            for (source, target) in files {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: source, to: target)
                copied.append(target)
            }
            try save()
        } catch {
            for file in copied.reversed() { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }
}

extension Game {
    /// After a successful Save As the live decoded library still belongs to
    /// this Game, but subsequent render receipts must read the new files.
    package func relocateAssetRoots(to root: URL) {
        for key in meridianAssets.keys { assets.fileRoots[key] = root }
        relocateCopiedVideos(to: root)
    }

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
        var transfer = SceneFileTransfer()
        try transfer.include(self, from: root, to: stage, for: .deployment)
        try transfer.copy()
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
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                // Directory enumeration uses native separators. The resource index travels with the bundle.
                files.append(path.replacingOccurrences(of: "\\", with: "/"))
            }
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
