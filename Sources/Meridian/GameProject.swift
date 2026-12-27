import Foundation

/// The manifest and every asset reference travel with the project. Folder
/// aliases are resolved on authoring, before they enter a saved scene.
public struct GameProject: Sendable {
    public static let filename = "Meridian.project.json"
    public static let linkFilename = ".meridian-link.json"

    /// The agent server, CLI and Studio share one workspace-relative selection.
    public static func linkedPath(in workspace: URL) throws -> String? {
        let url = try SceneAsset.resolve(linkFilename, root: workspace)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))["project"]
    }

    public static func linked(in workspace: URL) throws -> Self? {
        guard let path = try linkedPath(in: workspace) else { return nil }
        let root = try path == "." ? workspace : SceneAsset.resolve(path, root: workspace)
        return try Self(opening: root)
    }

    public static let defaults = [
        "scenes": "Scenes", "models": "Models", "textures": "Textures", "audio": "Audio", "video": "Video",
        "environments": "Environments", "scripts": "Scripts", "renders": "Renders", "builds": "Builds"
    ]

    public struct Manifest: Codable, Equatable, Sendable {
        public let version: Int
        public var name: String
        public var folders: [String: String]
        public var entryScene: String

        public init(name: String, folders: [String: String] = [:], entryScene: String? = nil) {
            version = 1
            self.name = name
            self.folders = GameProject.defaults.merging(folders) { _, next in next }
            self.entryScene = entryScene ?? self.folders["scenes"]! + "/main.scene.json"
        }

        public func expand(_ path: String) throws -> String {
            guard path.hasPrefix("@") else { return path }
            let parts = path.dropFirst().split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard let base = folders[String(parts[0])] else { throw SceneError.invalidAsset(path) }
            return parts.count == 1 ? base : base + "/" + parts[1]
        }
    }

    public let root: URL
    public private(set) var manifest: Manifest
    public var manifestURL: URL { root.appendingPathComponent(Self.filename) }
    public var sceneURL: URL { root.appendingPathComponent(manifest.entryScene) }

    private init(at root: URL, manifest: Manifest) throws {
        self.root = root.standardizedFileURL
        self.manifest = manifest
        // Version-one manifests written before movie import have no video folder.
        if self.manifest.folders["video"] == nil { self.manifest.folders["video"] = Self.defaults["video"] }
        self.manifest.entryScene = try manifest.expand(manifest.entryScene)
        guard manifest.version == 1, !manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              Set(self.manifest.folders.keys) == Set(Self.defaults.keys),
              self.manifest.entryScene.lowercased().hasSuffix(".scene.json") else {
            throw SceneError.invalidSnapshot(reason: "The project manifest needs version 1, a nonblank name, the standard folders and an entry scene ending in .scene.json")
        }
        _ = try SceneAsset.resolve(self.manifest.entryScene, root: root)
        for folder in manifest.folders.values {
            guard !folder.hasPrefix("@") else { throw SceneError.invalidAsset(folder) }
            let url = try SceneAsset.resolve(folder, root: root)
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), !directory.boolValue {
                throw SceneError.invalidAsset(folder)
            }
        }
    }

    public init(opening url: URL) throws {
        let directory = url.lastPathComponent == Self.filename ? url.deletingLastPathComponent() : url
        let file = try SceneAsset.resolve(Self.filename, root: directory)
        try self.init(at: directory, manifest: JSONDecoder().decode(Manifest.self, from: Data(contentsOf: file)))
    }

    public func resolve(_ path: String) throws -> URL {
        try SceneAsset.resolve(manifest.expand(path), root: root)
    }

    private func write(new: Bool) throws {
        let files = FileManager.default
        for folder in manifest.folders.values.sorted() {
            try files.createDirectory(at: resolve(folder), withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(manifest).write(to: manifestURL, options: new ? .withoutOverwriting : .atomic)
    }

    /// Create a new level, or adopt an existing one after validating every
    /// dependency. A manifest or scene already on disk is never overwritten.
    public static func create(at directory: URL, manifest: Manifest, initial: Game?) throws -> GameProject {
        let project = try Self(at: directory, manifest: manifest)
        let file = try project.resolve(Self.filename)
        guard !FileManager.default.fileExists(atPath: file.path) else { throw CocoaError(.fileWriteFileExists) }
        let entry = project.sceneURL
        if let initial {
            let data = try initial.save()
            try FileManager.default.createDirectory(at: entry.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: entry, options: .withoutOverwriting)
        } else {
            try Game(terrain: false).load(Data(contentsOf: entry), assetRoot: project.root)
        }
        do { try project.write(new: true) }
        catch {
            if initial != nil { try? FileManager.default.removeItem(at: entry) }
            throw error
        }
        return project
    }

    /// Updating an alias routes future writes. Existing file references stay
    /// relative to the project root, so a folder change cannot strand a level.
    public mutating func configure(name: String? = nil, folders: [String: String] = [:], entryScene: String? = nil) throws {
        var settings = manifest
        if let name { settings.name = name }
        settings.folders.merge(folders) { _, new in new }
        if let entryScene { settings.entryScene = entryScene }
        let next = try Self(at: root, manifest: settings)
        if next.manifest.entryScene != manifest.entryScene {
            try Game(terrain: false).load(Data(contentsOf: next.sceneURL), assetRoot: root)
        }
        if next.manifest != manifest { try next.write(new: false) }
        self = next
    }

    /// Resolve a directory, the manifest itself or a nested scene. Arbitrary
    /// standalone scene files continue to use the legacy beside-file resolver.
    public static func locate(_ input: URL) throws -> (scene: URL, project: Self?) {
        let url = input.standardizedFileURL
        var directory: ObjCBool = false
        if url.lastPathComponent == filename ||
            (FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue) {
            let project = try Self(opening: url)
            return (project.sceneURL, project)
        }
        var folder = url.deletingLastPathComponent()
        if url.lastPathComponent == "main.scene.json",
           FileManager.default.fileExists(atPath: folder.appendingPathComponent("resources.json").path) {
            return (url, nil)
        }
        while !folder.path.isEmpty && folder.path != "/" {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(filename).path) {
                let project = try Self(opening: folder)
                let relative = url.pathComponents.dropFirst(folder.pathComponents.count).joined(separator: "/")
                _ = try project.resolve(relative)
                return (url, project)
            }
            // Windows drive roots can round-trip back to the same URL.
            // Only ascend if Foundation actually removed a path component.
            let parent = folder.deletingLastPathComponent()
            guard parent.pathComponents.count < folder.pathComponents.count else { break }
            folder = parent
        }
        return (url, nil)
    }
}
