import Foundation
import Meridian

extension Catalog {
    static let projectCommands: [String: Operation] = [
        "libraryEntities": Operation("List source entity IDs or collection names in a Meridian library.", required: ["source"], [
            "source": "project-relative .scene.json, project directory or manifest",
            "scope": "hierarchy (default) or entity lists IDs, collection lists collection names"
        ]),
        "linkAsset": Operation("Link a reusable hierarchy, collection or single entity from a Meridian library. Save to persist.", required: ["source", "entity", "name"], [
            "source": "project-relative library scene or nested project",
            "entity": "source entity ID or collection name", "name": "new local instance name",
            "scope": "hierarchy (default), collection or entity",
            "bindings": "map external source IDs to existing local entity IDs"
        ]),
        "assetLinks": Operation("Inspect source revisions, member IDs, bindings, dependencies, local overrides and removedOverrides. Detect missing sources, cycles and conflicts without changing the scene.", [
            "name": "local instance name, omit for every link"
        ]),
        "refreshAsset": Operation("Refresh one instance and its nested libraries, keeping local overrides.", required: ["name"], [
            "name": "linked local instance",
            "discardRemoved": "array of removed source IDs whose local overrides may be discarded, default none"
        ]),
        "relinkAsset": Operation("Point an instance at a replacement source and refresh it without changing its identity.", required: ["name", "source"], [
            "name": "linked local instance", "source": "project-relative replacement library scene or nested project",
            "entity": "new source object or collection, defaults to the previous one",
            "bindings": "replacement map of external source IDs to existing local entity IDs"
        ]),
        "makeAssetUnique": Operation("Detach a linked instance, keeping its private files, scene assets and overrides. Works offline.", required: ["name"], [
            "name": "linked local instance"
        ]),
        "createProject": Operation("Create a portable project and blank entry scene in the workspace. Link this session to it.", required: ["path"], [
            "path": "workspace-relative directory or .", "name": "display name, defaults to directory name",
            "remember": "make this the default project for future MCP connections in this workspace",
            "entryScene": "scene path, default @scenes/main.scene.json", "terrain": "procedural terrain, default false",
            "folders": "override the standard project folders", "discardChanges": "allow switching away from unsaved edits"
        ]),
        "linkProject": Operation("Open a project directory or manifest. To adopt a folder without a manifest, supply an existing scene relative to the folder.", required: ["path"], [
            "path": "workspace-relative directory or Meridian.project.json", "scene": "optional project-relative scene to open",
            "remember": "make this the default project for future MCP connections in this workspace",
            "discardChanges": "allow switching away from unsaved edits"
        ]),
        "configureProject": Operation("Update the linked manifest and create selected folders. Previously saved asset paths are retained.", [
            "name": "project display name", "folders": "only the directory aliases that should change",
            "entryScene": "existing scene to open on the next connection"
        ]),
        "projectOverview": Operation("Start here. Read the project, folder map, active scene, unsaved and external changes, camera, hierarchy (first 128), sequences, asset links and missing files. Use sceneGraph for the full hierarchy. Lists nearby projects when disconnected."),
        "sceneGraph": Operation("Find entities in the current scene. Returns scene and match counts, then posed world positions, inherited visibility, child counts and asset keys in breadth-first order with siblings sorted by ID.", [
            "root": "optional exact entity ID to search that node and its descendants",
            "query": "case-insensitive substring of entity ID or mesh key",
            "material": "exact physical material name after resolving direct assignments and texture bindings",
            "component": SceneGraphPage.Component.allCases.map(\.rawValue).joined(separator: " | "),
            "offset": "zero-based offset among matches, default 0", "limit": "page size 1...500, default 40"
        ]),
        "projectFiles": Operation("List files under the linked project with byte sizes and registered asset names. Results are sorted and paginated.", [
            "folder": "folder role, omit for the entire project", "query": "case-insensitive path fragment",
            "offset": "zero-based starting row", "limit": "1...500, default 80"
        ]),
        "readScript": Operation("Read native JSONL commands with line numbers from a script or a worker's retained recipe.", [
            "path": "project-relative .jsonl file, or use task", "task": "task ID instead of a path",
            "offset": "first command, zero based", "limit": "1...500, default 40"
        ]),
        "assetInfo": Operation("Inspect an asset by key. Includes material slots, geometry, maps, rig, clips, audio duration and users.", required: ["name"], [
            "name": "asset or shape name"
        ]),
        "importAsset": Operation("Copy a workspace file and its local glTF dependencies into the project, then register it. Identical files can be reused.", required: ["source", "kind", "name"], [
            "source": "workspace-relative source file", "kind": "model, mesh, groom, environment, texture, normal, orm, height, audio or video",
            "name": "asset library key", "path": "optional project destination, e.g. @models/actors/pilot.glb"
        ]),
        "packageScene": Operation("Package the live scene and its resources in a new, self-contained directory.", [
            "path": "project-relative destination, default @builds/<project name>",
            "maxTexture": "optional texture long-edge pixel limit for smaller devices. Panoramas use twice this width."
        ]),
        "editScene": Operation("Apply a list of scene commands on a private copy and commit only if all succeed. File writes and project switches are excluded.", required: ["commands"], [
            "commands": "array of command objects with op and its fields, e.g. put followed by assert"
        ]),
        "runScript": Operation("Run native JSONL in the current session. Scripts can call other project scripts up to eight levels deep. Stops at the first error and reports the file and line. Earlier changes and files remain.", required: ["path"], [
            "path": "project-relative .jsonl, e.g. @scripts/blockout.jsonl"
        ])
    ]
}

extension AgentSession {
    func scriptCommand(_ command: JSON, line: Int, script: Bool) throws -> (String, Arguments) {
        guard case .object(let fields) = command else {
            throw Fault("Command \(line) must be an object such as {\"op\":\"put\",\"name\":\"Box\"}, not text or a list")
        }
        guard case .string(let name) = fields["op"] else { throw Fault("Command \(line) has no op") }
        guard let definition = catalog.operations[name] else { throw Fault("Unknown op \(name) at \(line)") }
        let controls = ["build", "test", "createProject", "linkProject", "configureProject", "editScene", "writeScript"]
        let external = ["linkAsset", "refreshAsset", "relinkAsset", "runScript", "importAsset", "packageScene", "save", "load", "render", "previewAsset", "sound", "exportOBJ", "exportSTL", "exportSmokeVDB", "exportSmokeVDBSequence", "renderMovie", "movieReport",
                        "renderJob", "exportUSD", "importUSD", "importFBX", "exportFBX", "importAlembic", "exportAlembic", "generateEnvironment", "captureEnvironment"]
        guard Catalog.workCommands[name] == nil, !controls.contains(name),
              script || (!external.contains(name) && Catalog.authoringCommands[name] == nil) else {
            throw Fault("\(name) is unavailable in this command group")
        }
        let arguments = Arguments(fields: fields)
        try definition.validate(arguments)
        return (name, arguments)
    }

    func readScript(_ url: URL) throws -> [(line: Int, command: JSON)] {
        var commands: [(line: Int, command: JSON)] = []
        let source = try String(contentsOf: url, encoding: .utf8)
        // Swift reads a Windows line ending as one character.
        for (i, line) in source.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).enumerated() {
            let trimmed = line.drop(while: \.isWhitespace)
            if trimmed.isEmpty || trimmed.first == "#" { continue }
            guard line.utf8.count <= Self.maximumRequestBytes,
                  let command = try? JSONDecoder().decode(JSON.self, from: Data(line.utf8)) else {
                throw Fault("Invalid or oversized command on line \(i + 1)", code: "invalidJSON")
            }
            commands.append((i + 1, command))
        }
        return commands
    }

    func runEdits(_ args: Arguments, script: Bool) throws -> ProjectOverview {
        if script {
            try runFile(args.string("path"), parents: [])
        } else {
            let commands = try args.array("commands").enumerated().map { ($0.offset + 1, $0.element) }
            let original = game, priorFrame = frame, priorDamage = lastDamage
            game = try original.fork()
            do { try executeGroup(commands, stack: []) }
            catch {
                game = original
                frame = priorFrame
                lastDamage = priorDamage
                throw error
            }
        }
        return try projectOverview()
    }

    private func runFile(_ path: String, parents: [URL]) throws {
        let url = try scriptURL(path).standardizedFileURL
        guard !parents.contains(url) else { throw Fault("Recursive script reference to \(path)") }
        guard parents.count < 8 else { throw Fault("Scripts may be nested up to eight levels") }
        try executeGroup(readScript(url), stack: parents + [url])
    }

    private func executeGroup(_ commands: [(line: Int, command: JSON)], stack: [URL]) throws {
        guard !commands.isEmpty else { throw Fault("Expected at least one command") }
        for (line, command) in commands {
            do {
                let (name, arguments) = try scriptCommand(command, line: line, script: !stack.isEmpty)
                if name == "runScript" { try runFile(arguments.string("path"), parents: stack) }
                else { _ = try perform(name, arguments) }
            } catch {
                let reason = (error as? Fault)?.message ?? String(describing: error)
                let place = stack.last.map { "\($0.lastPathComponent) line \(line)" } ?? "Edit \(line)"
                throw Fault("\(place) failed. \(reason)", code: "commandFailed")
            }
        }
    }
}
