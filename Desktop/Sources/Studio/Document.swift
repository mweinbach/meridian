import Foundation
import Meridian

struct StudioIssue: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

/// The document owns the authored world. Seeking and running a level use separate
/// worlds, so neither the player's camera nor preview simulation leaks into a save.
final class StudioDocument {
    private struct Revision {
        let id: UUID
        let game: Game
        let members: [String]
        let sequence: String?
        let tick: Int
    }

    private(set) var game: Game
    private(set) var file: URL?
    private(set) var root: URL?
    private var disk: Data?
    private(set) var version = UUID()
    private var saved: UUID?
    private var past = [Revision](), future = [Revision]()
    private(set) var dragging = false
    private(set) var opening: CutscenePlayback?
    private(set) var members: [String] = []
    var selection: String? {
        get { members.last }
        set { members = newValue.map { [$0] } ?? [] }
    }

    func toggle(_ id: String) {
        if let index = members.firstIndex(of: id) { members.remove(at: index) }
        else if game.entities[id] != nil { members.append(id) }
    }

    func selectAll(_ ids: [String]) { members = ids }
    var eye: Camera
    private(set) var sequence: String?
    private(set) var tick = 0
    private var stage: Game?
    private var preview: Game?
    private(set) var session: Game?

    var dirty: Bool { saved != version }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var playing: Bool { session != nil }
    var previewing: Bool { preview != nil }
    var displayed: Game { session ?? preview ?? stage ?? game }
    var camera: Camera { playing || previewing ? displayed.viewCamera : eye }
    var shot: Cutscene? { sequence.flatMap { game.cutscenes[$0] } }
    var selected: Entity? { selection.flatMap { game.entities[$0] } }
    var shown: Entity? {
        guard let selected else { return nil }
        return shot?.staging(selected, at: Double(tick)) ?? selected
    }

    init(opening url: URL? = nil) throws {
        let next = Game(terrain: false)
        if let url {
            let scene = try GameProject.locate(url).scene
            let bytes = try Data(contentsOf: scene)
            root = try next.openScene(at: scene)
            guard try Data(contentsOf: scene) == bytes else { throw StudioIssue("Scene changed while opening. Retry.") }
            file = scene
            disk = bytes
        } else {
            next.camera = Camera(position: D3(0, 2, 6), pitch: -0.25)
        }
        game = next
        opening = next.playback
        next.stopCutscene()
        eye = next.camera
        selection = next.entities.keys.min()
        saved = version
    }

    /// Save As never silently replaces another scene, the manifest or an asset.
    func save(to destination: URL? = nil) throws {
        guard !playing, let url = destination?.standardizedFileURL ?? file,
              url.pathExtension.lowercased() == "json", url.lastPathComponent.lowercased() != GameProject.filename.lowercased(),
              !url.hasDirectoryPath else { throw StudioIssue("Choose a scene filename ending in .json.") }
        let project = try GameProject.locate(url).project
        func commit() throws {
            if file == url {
                guard let disk, (try? Data(contentsOf: url)) == disk else {
                    throw StudioIssue("Scene changed on disk. Reopen or save to a new filename.")
                }
            } else if FileManager.default.fileExists(atPath: url.path) {
                throw StudioIssue("File already exists. Choose a new scene filename.")
            }
            let folder = project?.root ?? (file == url ? root : nil) ?? url.deletingLastPathComponent()
            let data = try game.save(startingWith: opening)
            if let root, root != folder {
                for asset in game.meridianAssets.values {
                    try SceneAsset.copy(from: SceneAsset.resolve(asset.path, root: root),
                                        to: SceneAsset.resolve(asset.path, root: folder))
                }
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: file == url ? .atomic : .withoutOverwriting)
            file = url
            root = folder
            disk = data
            saved = version
        }
        if let project { try project.withExclusiveAccess(commit) } else { try commit() }
    }

    private var revision: Revision { Revision(id: version, game: game, members: members, sequence: sequence, tick: tick) }

    /// Copy-on-write game forks share decoded resources. Publish after the whole
    /// operation validates, including the new pose if the timeline is active.
    func edit(select id: String? = nil, sequence name: String? = nil, at destination: Int? = nil, continuing: Bool = false,
              _ change: (Game) throws -> Void) throws {
        guard !playing else { throw StudioIssue("Stop play before editing.") }
        let next = try game.fork()
        try change(next)
        let before = revision
        try install(Revision(id: UUID(), game: next, members: id.map { [$0] } ?? members, sequence: name ?? sequence,
                             tick: destination ?? (name == nil ? tick : 0)))
        if !continuing || !dragging { past.append(before) }
        dragging = continuing
        if past.count > 16 { past.removeFirst() }
        future.removeAll()
    }

    func finishDrag() { dragging = false }

    private func install(_ state: Revision) throws {
        let pose = try Self.pose(state.game, state.sequence, at: state.tick)
        version = state.id
        game = state.game
        members = state.members.filter { game.entities[$0] != nil }
        sequence = state.sequence
        tick = state.tick
        stage = pose
        preview = nil
    }

    func undo(redo: Bool = false) throws {
        finishDrag()
        guard !playing, let target = redo ? future.last : past.last else { return }
        let before = revision
        try install(target)
        if redo { future.removeLast(); past.append(before) }
        else { past.removeLast(); future.append(before) }
    }

    func editableSelection() throws -> Entity {
        guard members.count <= 1 else { throw StudioIssue("Select just one object for this operation.") }
        return try editableActiveObject()
    }

    func editableActiveObject() throws -> Entity {
        guard let selected else { throw StudioIssue("Select an object first.") }
        try checkUnlocked(selected.id)
        return selected
    }

    func checkUnlocked(_ object: String) throws {
        var cursor: String? = object
        while let id = cursor {
            guard !game.isLockedByCollection(id) else { throw StudioIssue("A collection locks \(id).") }
            cursor = game.entities[id]?.parent
        }
    }

    func add(mesh: String, name: String) throws {
        guard game.entities[name] == nil else { throw StudioIssue("That object name is in use.") }
        let center = eye.position + D3(eye.forward) * 5
        try edit(select: name) { try $0.upsert(Entity(id: name, mesh: mesh, position: center)) }
    }

    func duplicate(as name: String) throws {
        let item = try editableSelection()
        try edit(select: name) { try $0.clone(item.id, as: name, offset: D3(1, 0, 0)) }
    }

    func update(_ change: (inout Entity) -> Void) throws {
        var item = try editableSelection()
        change(&item)
        if item != selected { try edit { try $0.upsert(item) } }
    }

    func delete() throws {
        let item = try editableSelection()
        let affected = Set(game.entities.keys.filter { id in
            var cursor: String? = id
            while let key = cursor {
                if key == item.id { return true }
                cursor = game.entities[key]?.parent
            }
            return false
        })
        guard !affected.contains(where: game.isLockedByCollection) else { throw StudioIssue("A descendant is locked.") }
        try edit { game in
            guard game.remove(item.id) else { throw StudioIssue("Another object or track still uses \(item.id).") }
        }
    }

    func reparent(to parent: String?) throws {
        let item = try editableSelection()
        try edit { try $0.reparent(item.id, to: parent) }
    }

    func assign(material: String?) throws {
        let item = try editableSelection()
        try edit { game in
            if let material { try game.assignVisualMaterial(material, to: [item.id], keepOverrides: false) }
            else {
                var baked = game.appearance(of: item)
                baked.visualMaterial = nil
                baked.materialOverrides = nil
                try game.upsert(baked)
            }
        }
    }

    func storeCamera() throws {
        try edit { $0.camera = eye }
    }

    func insertAsset(_ path: String) throws {
        guard let root else { throw StudioIssue("Save the project before adding external assets.") }
        let model = try SceneAsset.resolve(path, root: root)
        let kind: String
        switch model.pathExtension.lowercased() {
        case "obj": kind = "mesh"
        case "gltf", "glb": kind = "model"
        default: throw StudioIssue("Use a project-relative OBJ, glTF or GLB path.")
        }
        let name = unique(model.deletingPathExtension().lastPathComponent)
        let center = eye.position + D3(eye.forward) * 5
        try edit(select: name) { next in
            try next.register(SceneAsset(kind: kind, path: path), as: name, assetRoot: root)
            try next.upsert(Entity(id: name, mesh: name, position: center))
        }
    }

    func unique(_ stem: String) -> String {
        var name = stem, count = 1
        let usedMeshes = Set(game.meshNames)
        while game.entities[name] != nil || game.meridianAssets[name] != nil || usedMeshes.contains(name) {
            count += 1
            name = "\(stem) \(count)"
        }
        return name
    }

    func frame(aspect: Float) throws {
        guard !members.isEmpty else { throw StudioIssue("Select an object first.") }
        let framed = try displayed.framing(members, fill: 0.66, from: eye, aspect: Double(aspect))
        guard framed.isValid else { throw StudioIssue("The framed view falls outside the world.") }
        eye = framed
    }

    func pick(_ uv: V2, aspect: Float, additive: Bool = false) {
        guard !playing else { return }
        let scene = displayed
        let hit = scene.pick(uv: uv, aspect: aspect, from: camera) { id in
            var cursor: String? = id
            while let key = cursor {
                if scene.isLockedByCollection(key) { return false }
                cursor = scene.entities[key]?.parent
            }
            return true
        }
        if additive {
            if let hit { toggle(hit) }
        } else { selection = hit }
    }

    private static func pose(_ game: Game, _ name: String?, at tick: Int) throws -> Game? {
        guard let name else { return nil }
        let copy = try game.fork(suspendingGameplay: true)
        try copy.playCutscene(name, at: tick)
        copy.pauseCutscene()
        return copy
    }

    func choose(_ name: String?) throws {
        guard !playing else { throw StudioIssue("Stop play to change the timeline.") }
        stage = try Self.pose(game, name, at: 0)
        sequence = name
        tick = 0
        preview = nil
    }

    func seek(_ time: Int) throws {
        guard let stage, !playing else { throw StudioIssue("Choose a sequence first.") }
        let next = min(lastTick, max(0, time))
        try stage.seekCutscene(to: next)
        tick = next
        preview = nil
    }

    func togglePreview() throws {
        if sequence == nil { try choose(game.cutscenes.keys.min()) }
        guard let sequence, !playing else { throw StudioIssue("Create a sequence to preview.") }
        if previewing { stop(); return }
        if tick == lastTick { try seek(0) }
        // The paused stage is a visual scrub. Run simulation on a fresh fork
        // and discard it when preview stops, even when stopped mid-shot.
        let copy = try game.fork(suspendingGameplay: true)
        try copy.playCutscene(sequence, at: tick)
        preview = copy
    }

    func play() throws {
        let copy = try game.fork()
        if let opening {
            try copy.playCutscene(opening.name, at: opening.tick)
            if let shot = opening.shot { try copy.pinShot(shot) }
            copy.pauseCutscene(opening.paused)
        }
        if copy.mission != nil { try copy.markLevelStart() }
        preview = nil
        session = copy
    }

    func stop() {
        session = nil
        preview = nil
    }

    func step(_ input: Input, ticks: Int) throws {
        if let preview {
            let delta = min(ticks, lastTick - tick)
            preview.step(ticks: delta)
            tick += delta
            try stage?.seekCutscene(to: tick)
            if tick == lastTick { stop() }
        } else { session?.step(input, ticks: ticks) }
    }
}
