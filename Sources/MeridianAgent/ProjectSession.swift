import Foundation
import Meridian

/// Keep canonical state separate from the original bytes. Pretty-printed
/// scenes should open clean, and an editor save must be detectable on disk.
struct ProjectLink {
    var project: GameProject
    let scene: String
    let disk, saved: Data

    init(_ project: GameProject, scene: String, disk: Data, game: Game) throws {
        self.project = project
        self.scene = scene
        self.disk = disk
        saved = try game.save()
    }

    func changedOnDisk() throws -> Bool {
        let url = try project.resolve(scene)
        return (try? Data(contentsOf: url)) != disk
    }
}

extension AgentSession {
    public static func linkedProject(in workspace: URL) throws -> String? {
        try GameProject.linkedPath(in: workspace)
    }

    private func remember(_ path: String) throws {
        let url = try SceneAsset.resolve(GameProject.linkFilename, root: workspace)
        try JSONEncoder().encode(["project": path]).write(to: url, options: .atomic)
    }

    public func scriptURL(_ path: String) throws -> URL {
        try file(path, suffix: ".jsonl")
    }

    func expanded(_ path: String) throws -> String {
        guard let project = link?.project ?? pendingProject?.project else {
            guard !path.hasPrefix("@") else {
                throw Fault("\(path) is in a project folder, and no project is open. Use linkProject, or start meridian with --linked or --project PATH.", code: "noProject")
            }
            return path
        }
        return try project.manifest.expand(path)
    }

    func workspaceURL(_ path: String) throws -> URL {
        if path == "." { return workspace }
        do { return try SceneAsset.resolve(path, root: workspace) } catch is SceneError {
            throw Fault("\(path) is not a folder inside the workspace \(workspace.path). Give a path relative to it, such as Demo, or . for the workspace itself.")
        }
    }

    func project() throws -> GameProject {
        guard let link else {
            throw Fault("Create or link a project first, or launch with --project PATH.", code: "noProject")
        }
        return link.project
    }

    func openProject(_ path: String, scene: String? = nil) throws {
        let project = try GameProject(opening: workspaceURL(path))
        let active = try project.manifest.expand(scene ?? project.manifest.entryScene)
        guard active.lowercased().hasSuffix(".scene.json") else { throw Fault("Expected a .scene.json file") }
        let data = try Data(contentsOf: project.resolve(active))
        let next = Game(terrain: false)
        try next.load(data, assetRoot: project.root)
        link = try ProjectLink(project, scene: active, disk: data, game: next)
        game = next
        clearSceneHistory()
    }

    private func checkSwitch(_ a: Arguments) throws {
        if let link, try game.save() != link.saved, try !a.bool("discardChanges", default: false) {
            throw Fault("The linked scene has unsaved changes. Save it or set discardChanges to switch.", code: "unsavedChanges")
        }
    }

    func saveScene(_ a: Arguments) throws -> [String: String] {
        if let link { return try link.project.withExclusiveAccess { try commitScene(a) } }
        return try commitScene(a)
    }

    private func commitScene(_ a: Arguments) throws -> [String: String] {
        let path = try expanded(a.string("path", default: link?.scene))
        let url = try file(path, suffix: ".scene.json")
        if let link, path == link.scene, try link.changedOnDisk(), try !a.bool("overwrite", default: false) {
            throw Fault("The scene changed on disk. Reload, save to another path, or request overwrite.", code: "sceneConflict")
        }
        let bytes = try game.save()
        try bytes.write(to: url, options: .atomic)
        if let link { self.link = try ProjectLink(link.project, scene: path, disk: bytes, game: game) }
        return ["path": path]
    }

    func projectOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        let manager = FileManager.default
        switch op {
        case "createProject":
            try checkSwitch(a)
            let path = try a.string("path"), directory = try workspaceURL(path)
            let persist = try a.bool("remember", default: false)
            let manifest = try GameProject.Manifest(name: a.string("name", default: directory.lastPathComponent),
                                                    folders: a.folderMap(), entryScene: a.optionalString("entryScene"))
            let initial = try Game(terrain: a.bool("terrain", default: false))
            let project = try GameProject.create(at: directory, manifest: manifest, initial: initial)
            link = try ProjectLink(project, scene: project.manifest.entryScene, disk: initial.save(), game: initial)
            game = initial
            clearSceneHistory()
            if persist { try remember(path) }
            return try projectOverview()
        case "linkProject":
            try checkSwitch(a)
            let path = try a.string("path"), url = try workspaceURL(path)
            let scene = try a.optionalString("scene")
            let persist = try a.bool("remember", default: false)
            if let scene, url.lastPathComponent != GameProject.filename,
               !manager.fileExists(atPath: url.appendingPathComponent(GameProject.filename).path) {
                // Adopt a standalone scene in place. The existing level is only read.
                let settings = GameProject.Manifest(name: url.lastPathComponent, entryScene: scene)
                _ = try GameProject.create(at: url, manifest: settings, initial: nil)
            }
            try openProject(path, scene: scene)
            if persist { try remember(path) }
            return try projectOverview()
        case "configureProject":
            var project = try project()
            try project.withExclusiveAccess {
                guard try GameProject(opening: project.root).manifest == project.manifest else {
                    throw Fault("Project settings changed on disk. Relink before changing folders.", code: "projectConflict")
                }
                try project.configure(name: a.optionalString("name"), folders: a.folderMap(), entryScene: a.optionalString("entryScene"))
            }
            link?.project = project
            return try projectOverview()
        case "projectOverview": return try projectOverview()
        case "sceneGraph": return try sceneGraph(a)
        case "projectFiles": return try projectFiles(a)
        case "readScript":
            let offset = try a.integer("offset", default: 0), limit = try a.integer("limit", default: 40)
            guard offset >= 0, (1...500).contains(limit), (a.fields["task"] != nil) != (a.fields["path"] != nil) else {
                throw Fault("Choose path or task, a nonnegative offset and a limit of 1...500")
            }
            let entries: [(line: Int, command: JSON)]
            if a.fields["task"] != nil {
                guard let project = link?.project ?? pendingProject?.project else { throw Fault("Link the project before inspecting a task") }
                let board = WorkStore(project: project, scene: link?.scene ?? project.manifest.entryScene)
                entries = try project.withExclusiveAccess {
                    guard let id = try board.item(a).draft else { throw Fault("No recipe for this task") }
                    return try readScript(board.path(id, "commands.jsonl"))
                }
            } else { entries = try readScript(scriptURL(a.string("path"))) }
            let page = entries.dropFirst(offset).prefix(limit).map { JSON.object(["line": .integer($0.line), "command": $0.command]) }
            return JSON.object(["total": .integer(entries.count), "offset": .integer(offset), "lines": .array(page)])
        case "assetInfo": return try assetInfo(a.string("name"))
        case "importAsset":
            _ = try project()
            let source = try workspaceURL(a.string("source"))
            let kind = try a.string("kind"), name = try a.string("name")
            let folder: String
            switch kind {
            case "model", "mesh", "groom": folder = "models"
            case "texture", "normal", "orm", "height": folder = "textures"
            case "audio": folder = "audio"
            case "environment": folder = "environments"
            default: throw Fault("Unknown asset kind \(kind)")
            }
            let relative = try expanded(a.string("path", default: "@\(folder)/" + source.lastPathComponent))
            let target = try SceneAsset.resolve(relative, root: root)
            guard source.pathExtension.lowercased() == target.pathExtension.lowercased() else {
                throw Fault("Keep the source file extension when importing")
            }
            let asset = SceneAsset(kind: kind, path: relative)
            if source.standardizedFileURL != target.standardizedFileURL {
                try SceneAsset.copy(from: source, to: target)
            }
            try game.register(asset, as: name, assetRoot: root)
            return changed(asset)
        case "packageScene":
            let project = try project()
            let path = try expanded(a.string("path", default: "@builds/" + project.manifest.name))
            let cap = try a.fields["maxTexture"] == nil ? nil : a.integer("maxTexture", default: 0)
            try game.bundle(assetRoot: project.root, to: project.resolve(path), maxTexture: cap)
            return ["entry": path + "/main.scene.json", "manifest": path + "/resources.json"]
        case "runScript", "editScene": return try runEdits(a, script: op == "runScript")
        default: throw Fault("Unsupported operation: \(op)")
        }
    }
}

extension Arguments {
    func optionalString(_ key: String) throws -> String? {
        fields[key] == nil ? nil : try string(key)
    }

    func folderMap() throws -> [String: String] {
        guard let value = fields["folders"] else { return [:] }
        guard case .object(let updates) = value else { throw Fault("folders must be an object") }
        var result = [String: String]()
        for (key, path) in updates {
            guard GameProject.defaults[key] != nil else {
                throw Fault("Unknown project folder \(key). Choose \(GameProject.defaults.keys.sorted().joined(separator: ", ")).")
            }
            guard case .string(let path) = path else { throw Fault("folders.\(key) must be a relative path") }
            result[key] = path
        }
        return result
    }
}
