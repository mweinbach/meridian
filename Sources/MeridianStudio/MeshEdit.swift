#if os(macOS)
import Foundation
import Meridian

/// The last committed edit, kept so its values can be changed in place as the same undo step.
struct MeshAdjustment {
    var label: String
    /// Position in the shape's edit stack.
    let index: Int
    /// The mesh and the selection the edit was made from.
    let base: PolyMesh
    let before: PolySelection
    var edit: PolyEdit
    /// The history state this edit produced. Undo past it and there is nothing to adjust.
    var token: UUID
}

/// Polygon edit mode for one shape. The edit stack lives in the scene's `ShapeRecipe`; this
/// holds only what the session shows and picks: the polygon mesh after the shown edits, the
/// element selection, and the edit in progress. It is never saved.
@MainActor final class MeshEdit {
    /// The object being edited, and the shape it and any other instances draw.
    let entity: String
    let key: String
    private(set) var recipe: ShapeRecipe
    private(set) var geometry: MeshGeometry
    var element = PolyElement.vertex
    var xray = false
    /// Edits applied to the mesh on show, when rolled back; nil shows the whole stack.
    private(set) var rollback: Int?
    private(set) var selection: PolySelection
    private(set) var active: Int?
    var hover: Int?
    var operation: MeshOperation?
    /// The texture layout panel's window, colours, pins and drag.
    var uv = UVEditorState()
    /// The retopology draw tool, while it is on.
    var retopology: RetopologyDraw?
    var last: MeshAdjustment?
    /// The edit whose values the stack panel shows.
    var inspected: Int?
    /// Stack entries the shown mesh skips because they fail, with the core's message.
    private(set) var problems: [Int: String] = [:]
    /// The last change to an entry that the core refused, shown on that entry's row.
    var refused: (index: Int, message: String)?
    /// Overlay caches compare these to know when to redraw.
    private(set) var revision = 0
    private(set) var selectionRevision = 0
    private var remembered: [UUID: (PolySelection, Int?)] = [:]
    private var counted: (revision: Int, value: MeshTopology)?

    var mesh: PolyMesh { geometry.mesh }
    var edits: [PolyEdit] { recipe.edits ?? [] }
    /// Edits behind the mesh on show. A new edit goes in right after them.
    var shown: Int { min(rollback ?? edits.count, edits.count) }

    init(entity: String, key: String, recipe: ShapeRecipe, mesh: PolyMesh) {
        self.entity = entity
        self.key = key
        self.recipe = recipe
        geometry = MeshGeometry(mesh)
        selection = PolySelection(.vertex, [Bool](repeating: false, count: mesh.vertexCount))
    }

    /// Replace the element selection. A mask of the wrong size or kind is dropped.
    func select(_ next: PolySelection, active: Int? = nil, at token: UUID? = nil) {
        if next.element == element, next.mask.count == mesh.count(of: element) { selection = next }
        else { selection = PolySelection(element, [Bool](repeating: false, count: mesh.count(of: element))) }
        self.active = active.flatMap { selection.mask.indices.contains($0) && selection.mask[$0] ? $0 : nil }
        hover = nil
        selectionRevision += 1
        if let token { remember(token) }
    }

    /// Selections are not undoable; each history state keeps the one it last had.
    func remember(_ token: UUID) {
        if remembered.count > 512 { remembered.removeAll() }
        remembered[token] = (selection, active)
    }

    /// Show another mesh for the same shape: after an edit, an undo or a roll back.
    func show(_ mesh: PolyMesh, recipe: ShapeRecipe, rollback: Int?, token: UUID, keep: PolySelection? = nil, active: Int? = nil,
              problems: [Int: String] = [:]) {
        self.recipe = recipe
        self.problems = problems
        refused = nil
        self.rollback = rollback.flatMap { $0 < (recipe.edits?.count ?? 0) ? $0 : nil }
        geometry = MeshGeometry(mesh)
        revision += 1
        if let inspected, inspected >= edits.count { self.inspected = nil }
        if let keep { select(keep, active: active) }
        else if let (saved, lead) = remembered[token], saved.element == element { select(saved, active: lead) }
        else { select(PolySelection(element, [])) }
        remember(token)
    }

    /// Draw and pick a preview without touching the recipe; `settle` or `show` ends it.
    func preview(_ mesh: PolyMesh, keep: PolySelection) {
        geometry = MeshGeometry(mesh)
        revision += 1
        select(keep)
    }

    /// Counts and warnings for the mesh on show. A preview keeps the last committed counts,
    /// so a drag never pays for them.
    var topology: MeshTopology {
        if let counted, counted.revision == revision || operation != nil { return counted.value }
        let value = MeshTopology(mesh)
        counted = (revision, value)
        return value
    }

    /// Meshes above this many faces preview an operation in the overlay only: rebuilding the
    /// whole stack and its render mesh on every pointer move would stall the drag.
    static let liveFaces = 20_000
}

extension Editor {
    /// The edit session, refreshed if undo, redo or another panel changed its shape. Play, the
    /// sculpt brush and selecting something else end it.
    var meshSession: MeshEdit? {
        guard let session = meshEdit else { return nil }
        guard !playing, tool != .sculpt, selection == .entity(session.entity), game.entities[session.entity]?.mesh == session.key,
              let recipe = game.shapes[session.key] else {
            meshEdit = nil
            return nil
        }
        if session.operation != nil, pending == nil { abandonMeshOperation(session) }
        if session.operation == nil, recipe != session.recipe { refreshMesh(session, rollback: session.rollback) }
        return meshEdit
    }

    /// Rebuild the shown mesh from the scene. Entries that fail are skipped and keep their
    /// message; only a base shape that cannot build ends the session with the core's message.
    func refreshMesh(_ session: MeshEdit, rollback: Int?) {
        guard let recipe = game.shapes[session.key] else { meshEdit = nil; return }
        let count = rollback.flatMap { $0 < (recipe.edits?.count ?? 0) ? $0 : nil }
        do {
            let shown = try meshPreview(recipe, upTo: count)
            session.show(shown.mesh, recipe: recipe, rollback: count, token: token, problems: shown.problems)
            objectWillChange.send()
            invalidate()
        } catch {
            meshEdit = nil
            report(error)
        }
    }

    /// Where the edited mesh stands in the world, as the viewport shows it.
    var meshPose: Pose? { meshEdit.flatMap { Pose.world($0.entity, in: transformEntities) } }

    /// Other objects that draw the same shape and so change with every edit.
    func meshInstances(of key: String) -> Int { game.entities.values.filter { $0.mesh == key }.count }

    /// Why an object's geometry cannot be edited, or nil when it can.
    func meshEditObstacle(_ item: Entity) -> String? {
        if let recipe = game.shapes[item.mesh] {
            return recipe.kind == "hair" ? "Hair is groomed with its curve controls, not polygon edits." : nil
        }
        if game.model(item.mesh) != nil { return "\(item.id) is an imported model. Only shapes and single meshes can be edited." }
        if game.groom(item.mesh) != nil { return "\(item.id) is a groom. Only shapes and single meshes can be edited." }
        if item.fracture != nil || item.isFluid { return "Breakable walls, liquids and basins build their own geometry." }
        if item.cloth != nil { return "Cloth needs its plane grid. Remove the cloth simulation to edit the mesh." }
        return game.mesh(item.mesh) == nil ? "\(item.id) has no mesh." : nil
    }

    var canEnterMeshEdit: Bool {
        guard !playing, picked.count <= 1, let item = entity else { return false }
        return meshEditObstacle(item) == nil
    }

    /// Tab: edit the selected object's shape. A plain mesh first becomes a shape that starts
    /// from it, as one undo step; a parametric shape gains its stack with the first edit.
    func enterMeshEdit() {
        guard !playing, meshEdit == nil else { return }
        guard picked.count <= 1, let item = entity else { message = "Select one object to edit its mesh."; return }
        if let obstacle = meshEditObstacle(item) { message = obstacle; return }
        finishGesture()
        var key = item.mesh
        if game.shapes[key] == nil {
            let copy = name("\(key) edit", asset: true)
            edit("Make \(item.id) editable") { game in
                try game.modelShape(ShapeRecipe(kind: "mesh", edits: [], source: key), as: copy)
                var next = item
                next.mesh = copy
                try game.upsert(next)
            }
            guard game.entities[item.id]?.mesh == copy else { return }
            key = copy
        }
        guard let recipe = game.shapes[key] else { return }
        do {
            let shown = try meshPreview(recipe)
            let session = MeshEdit(entity: item.id, key: key, recipe: recipe, mesh: shown.mesh)
            session.show(shown.mesh, recipe: recipe, rollback: nil, token: token, problems: shown.problems)
            if tool == .sculpt { tool = .move }
            showingMission = false
            meshEdit = session
            focusViewport()
        } catch { report(error) }
    }

    func leaveMeshEdit() {
        guard let session = meshEdit else { return }
        if session.operation != nil { cancelMeshOperation() }
        meshEdit = nil
        snapIndicator = nil
    }

    func toggleMeshEdit() { if meshEdit == nil { enterMeshEdit() } else { leaveMeshEdit() } }

    /// Show the mesh after the first `count` edits; nil returns to the whole stack.
    func rollBackMesh(to count: Int?) {
        guard let session = meshSession, session.operation == nil else { return }
        refreshMesh(session, rollback: count)
    }

    /// Republish after a change that SwiftUI cannot see inside the session.
    func meshChanged() {
        objectWillChange.send()
        invalidate()
    }
}
#endif
