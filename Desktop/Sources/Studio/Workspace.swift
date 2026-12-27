import Foundation
import Meridian

enum Command: Equatable {
    case new, project, open, save, saveAs, undo, redo, play, quit
    case select(String), add(String), duplicate, delete, parent, visibility, frame, camera, importModel
    case material, value(String, Int), key(String), unkey, seek, timeline, choose, sequence, preview, duration
    case confirm, cancel
    case toggle(String), panel(Panel), tool(ToolAction)
}

struct Prompt {
    let command: Command
    let title: String
    var value: String
    var replace = true

    mutating func type(_ text: String) {
        if replace { value = ""; replace = false }
        value += text.filter { !$0.isNewline }
    }
}

struct Viewport {
    let x, y, width, height: Float
    var aspect: Float { width / height }
    var origin: V2 { V2(x, y) }
    var size: V2 { V2(width, height) }
    func contains(_ point: V2) -> Bool {
        point.x >= x && point.y >= y && point.x < x + width && point.y < y + height
    }
}

/// Commands shared by clicks, shortcuts, file drops and the headless check.
final class Workspace {
    var doc: StudioDocument
    var prompt: Prompt?
    var status = "RMB look   Middle pan   Wheel zoom   F frame   Ctrl O open   Ctrl S save"
    var failure = false
    var quitting = false
    var property = "position"
    var tools = Authoring()
    var export: (worker: Task<Void, Never>, progress: FilmProgress)?
    var reviewing: Bool { tools.panel == .film && tools.review && doc.shot != nil }
    var camera: Camera { reviewing ? doc.displayed.viewCamera : doc.camera }
    var scroll = 0
    var focus = 5.0
    var viewport = Viewport(x: 0, y: 0, width: 1, height: 1)
    var tree: [(id: String, depth: Int)] = []
    var rows = 1
    private var treeVersion: UUID?
    private var afterDiscard: Command?
    private var pendingFile: URL?

    init(_ document: StudioDocument) { doc = document }

    func report(_ error: Error) {
        status = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        failure = true
    }

    func refreshTree() {
        guard treeVersion != doc.version else { return }
        treeVersion = doc.version
        let groups = Dictionary(grouping: doc.game.entities.values, by: \.parent)
        tree.removeAll(keepingCapacity: true)
        func add(_ parent: String?, _ depth: Int) {
            guard let children = groups[parent] else { return }
            for child in children.sorted(by: { $0.id < $1.id }) {
                tree.append((child.id, depth))
                add(child.id, depth + 1)
            }
        }
        add(nil, 0)
        reveal()
    }

    func reveal() {
        if let index = tree.firstIndex(where: { $0.id == doc.selection }) {
            if index < scroll { scroll = index }
            if index >= scroll + rows { scroll = index - rows + 1 }
        }
        scroll = max(0, min(scroll, tree.count - rows))
    }

    func focusSelection() throws {
        try doc.frame(aspect: viewport.aspect)
        if let id = doc.selection, let pose = doc.displayed.presentedEntity(id) {
            let delta = doc.eye.position - pose.position
            focus = max(0.1, (delta.x * delta.x + delta.y * delta.y + delta.z * delta.z).squareRoot())
        }
    }

    func navigate(look: V2 = .zero, pan: V2 = .zero, zoom: Float = 0) {
        guard !doc.playing && !doc.previewing && !reviewing else { return }
        var eye = doc.eye
        eye.yaw += look.x * 0.005
        eye.pitch = max(-1.56, min(1.56, eye.pitch - look.y * 0.005))
        let step = 2 * tan(Double(eye.fovY / 2)) * focus / Double(viewport.height)
        let next = min(1e8, max(0.02, focus * exp(-Double(zoom) * 0.16)))
        eye.position += D3(eye.up * pan.y - eye.right * pan.x) * step + D3(eye.forward) * (focus - next)
        if eye.isValid { doc.eye = eye; focus = next }
    }

    func text(_ command: Command, _ title: String, _ value: String = "") {
        prompt = Prompt(command: command, title: title, value: value)
    }

    func cancel() {
        prompt = nil
        afterDiscard = nil
        pendingFile = nil
    }

    private func replace(_ next: StudioDocument) {
        doc = next
        tools = Authoring()
        property = "position"
        scroll = 0
        treeVersion = nil
        focus = 5
        status = next.file?.path ?? "New document"
    }

    func request(_ command: Command, file: URL? = nil) throws {
        guard !doc.playing || command == .play || command == .quit else { return }
        failure = false
        if doc.previewing && command != .preview { doc.stop() }
        if doc.dirty && [.new, .project, .open, .quit].contains(command) {
            afterDiscard = command
            pendingFile = file
            text(.confirm, "Unsaved edits. Type DISCARD to continue, Esc to return and save.")
            return
        }
        try perform(command, file: file)
    }

    private func perform(_ command: Command, file: URL?) throws {
        switch command {
        case .new: replace(try StudioDocument())
        case .open:
            if let file { replace(try StudioDocument(opening: file)) }
            else { text(.open, "Open scene, project folder or manifest - paste or drop path", doc.file?.path ?? "") }
        case .project: text(.project, "New project folder")
        case .save where doc.file != nil:
            try doc.save()
            status = "Saved \(doc.file?.path ?? "")"
        case .save, .saveAs: text(.saveAs, "Save scene to a new .json path", doc.file?.path ?? "untitled.scene.json")
        case .undo, .redo: try doc.undo(redo: command == .redo)
        case .play:
            if doc.playing { doc.stop() } else { try doc.play() }
        case .quit: quitting = true
        case .select(let id):
            doc.selection = id
            reveal()
        case .toggle(let id):
            doc.toggle(id)
            reveal()
        case .panel(let panel):
            tools.panel = panel
            tools.refresh(doc)
            if panel == .film { status = FilmJob.capabilities }
        case .tool(let action): try author(action)
        case .add(let mesh):
            try doc.add(mesh: mesh, name: doc.unique(mesh.capitalized))
        case .duplicate:
            let original = try doc.editableSelection()
            text(.duplicate, "Name the copy", doc.unique(original.id + " copy"))
        case .delete:
            let item = try doc.editableSelection()
            text(.delete, "Delete \(item.id) and children? Type DELETE.")
        case .parent:
            text(.parent, "Parent ID or blank for world", try doc.editableSelection().parent ?? "")
        case .visibility: try doc.update { $0.hidden = $0.hidden == true ? nil : true }
        case .frame: try focusSelection()
        case .camera: try doc.storeCamera(); status = "Editor view stored as scene camera"
        case .importModel: text(.importModel, "Project-relative OBJ, GLB or glTF path")
        case .material:
            let item = try doc.editableSelection()
            text(.material, "Library or preset name, blank to bake locally", item.visualMaterial ?? "")
            status = (doc.game.visualMaterials.keys.sorted() + VisualMaterial.presets.keys.sorted()).joined(separator: "   ")
        case let .value(path, channel):
            guard let entity = doc.shown, let values = AnimationRegistry.value(path, of: entity) else { return }
            property = path
            tools.channel = channel
            let label = AnimationRegistry.property(path, on: .entity(entity.id))?.summary ?? path
            text(command, path + " / " + label, String(values[channel]))
        case .key(let path):
            if doc.members.count > 1 && tools.panel != .curve { try author(.group(.key)) }
            else { property = path; try doc.key(path) }
        case .unkey: try doc.key(property, remove: true)
        case .seek: text(.seek, "Tick (60 / second)", String(doc.tick))
        case .timeline: break
        case .choose:
            let names = doc.game.cutscenes.keys.sorted()
            if let current = doc.sequence, let i = names.firstIndex(of: current) {
                try doc.choose(i + 1 < names.count ? names[i + 1] : nil)
            } else { try doc.choose(names.first) }
        case .sequence: text(.sequence, "New sequence", "Take \(doc.game.cutscenes.count + 1)")
        case .preview:
            try doc.togglePreview()
            if tools.panel == .film { tools.review = true }
        case .duration: text(.duration, "Duration in ticks", String(doc.shot?.duration ?? 360))
        case .confirm, .cancel: break
        }
    }

    func submit() throws {
        guard let prompt else { return }
        let value = prompt.value.trimmingCharacters(in: .whitespacesAndNewlines)
        func path() throws -> URL {
            guard !value.isEmpty else { throw StudioIssue("Enter a path.") }
            return URL(fileURLWithPath: value).standardizedFileURL
        }
        switch prompt.command {
        case .tool(let action): try author(action, value: value)
        case .confirm:
            guard value.uppercased() == "DISCARD", let command = afterDiscard else { throw StudioIssue("Type DISCARD or press Esc.") }
            let url = pendingFile
            cancel()
            return try perform(command, file: url)
        case .project:
            let directory = try path()
            let project = try GameProject.create(at: directory, manifest: .init(name: directory.lastPathComponent),
                                                 initial: Game(terrain: false))
            replace(try StudioDocument(opening: project.root))
        case .open: replace(try StudioDocument(opening: path()))
        case .saveAs:
            try doc.save(to: path())
            status = "Saved \(value)"
        case .duplicate: try doc.duplicate(as: value)
        case .delete:
            guard value.uppercased() == "DELETE" else { throw StudioIssue("Type DELETE or press Esc.") }
            try doc.delete()
        case .parent: try doc.reparent(to: value.isEmpty ? nil : value)
        case .material: try doc.assign(material: value.isEmpty ? nil : value)
        case .importModel:
            let relative: String
            if let root = doc.root, let project = try? GameProject(opening: root) {
                relative = try project.manifest.expand(value)
            } else { relative = value }
            try doc.insertAsset(relative)
        case .sequence: try doc.newSequence(value)
        case .duration:
            guard let name = doc.sequence, var shot = doc.shot, let ticks = Int(value), ticks > doc.tick else {
                throw StudioIssue("Duration must extend beyond the current playhead.")
            }
            shot.duration = ticks
            try doc.edit { try $0.setCutscene(shot, named: name) }
        case .seek:
            guard let tick = Int(value) else { throw StudioIssue("Enter a whole tick.") }
            try doc.seek(tick)
        case let .value(path, channel):
            guard let entity = doc.shown, var values = AnimationRegistry.value(path, of: entity),
                  let number = Double(value) else { throw StudioIssue("Enter a number.") }
            values[channel] = number
            try doc.set(path, values: values)
        default: break
        }
        failure = false
        cancel()
    }
}
