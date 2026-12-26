#if os(macOS)
import Foundation
import Meridian

/// What the stack panel reports about the mesh on show.
struct MeshTopology: Equatable {
    var vertices, edges, faces, triangles, shells, open, sharp: Int
    var closed: Bool
    var volume: Float
    /// Conditions worth a second look. None of them stops the shape from rendering.
    var notes: [String]

    init(_ mesh: PolyMesh) {
        vertices = mesh.vertexCount
        edges = mesh.edgeCount
        faces = mesh.faceCount
        triangles = mesh.triangleCount
        shells = Set(mesh.shells()).count
        open = (0..<mesh.edgeCount).reduce(0) { $0 + (mesh.isBoundary(edge: $1) ? 1 : 0) }
        sharp = mesh.sharp.reduce(0) { $0 + ($1 ? 1 : 0) }
        closed = mesh.isClosed
        volume = closed ? mesh.volume : 0
        notes = []
        if faces == 0 { notes.append("The mesh has no faces.") }
        if open > 0 { notes.append("\(open) open edge\(open == 1 ? "" : "s"): the surface is not watertight.") }
        if closed, volume < 0 { notes.append("Faces point inward. Recalculate normals to turn them out.") }
        if shells > 1 { notes.append("\(shells) separate shells.") }
        let ngons = (0..<faces).reduce(0) { $0 + (mesh.face($1).count > 4 ? 1 : 0) }
        if ngons > 0 { notes.append("\(ngons) face\(ngons == 1 ? " has" : "s have") more than four sides.") }
        if triangles > PolyMesh.maximumTriangles * 3 / 4 { notes.append("Close to the \(PolyMesh.maximumTriangles) triangle limit.") }
    }
}

extension Editor {
    /// Replace the edit stack as one undo step. The new stack is built first, so a stack the
    /// core rejects reports its message and leaves the scene and the session alone.
    @discardableResult func setMeshStack(_ edits: [PolyEdit], label: String, rollback: Int? = nil, inspect: Int? = nil) -> Bool {
        guard let session = meshSession, session.operation == nil else { return false }
        finishGesture()
        var recipe = session.recipe
        recipe.edits = edits
        let count = rollback.flatMap { $0 < edits.count ? $0 : nil }
        do {
            let full = try game.polygons(of: recipe)
            let mesh = try count.map { try game.polygons(of: recipe, upTo: $0) } ?? full
            guard editShape(session.key, to: recipe, label: label), game.shapes[session.key] == recipe else { return false }
            session.show(mesh, recipe: recipe, rollback: count, token: token)
            session.inspected = inspect.flatMap { edits.indices.contains($0) ? $0 : nil }
            session.last = nil
            meshChanged()
            return true
        } catch {
            report(error)
            return false
        }
    }

    func moveMeshEdit(from source: Int, to target: Int) {
        guard let session = meshSession, session.edits.indices.contains(source), session.edits.indices.contains(target), source != target else { return }
        var edits = session.edits
        let moved = edits.remove(at: source)
        edits.insert(moved, at: target)
        setMeshStack(edits, label: "Reorder \(moved.title.lowercased())", rollback: session.rollback, inspect: target)
    }

    func deleteMeshEdit(_ index: Int) {
        guard let session = meshSession, session.edits.indices.contains(index) else { return }
        var edits = session.edits
        let removed = edits.remove(at: index)
        let rollback = session.rollback.map { index < $0 ? $0 - 1 : $0 }
        setMeshStack(edits, label: "Remove \(removed.title.lowercased())", rollback: rollback,
                     inspect: session.inspected.flatMap { $0 == index ? nil : $0 > index ? $0 - 1 : $0 })
    }

    /// Change the values of any edit in the stack. The newest edit goes through the adjust
    /// path so repeated changes stay one undo step. A change the core refuses leaves the stack
    /// as it was and keeps the core's message on that entry's row.
    func changeMeshEdit(_ index: Int, _ change: (inout PolyEdit) -> Void) {
        guard let session = meshSession, session.edits.indices.contains(index) else { return }
        message = nil
        let applied: Bool
        if let last = meshAdjustable, last.index == index { applied = adjustMeshEdit(change) }
        else {
            var edits = session.edits
            change(&edits[index])
            guard edits[index] != session.edits[index] else { return }
            applied = setMeshStack(edits, label: "Change \(edits[index].title.lowercased())", rollback: session.rollback, inspect: index)
        }
        if !applied, let message { session.refused = (index, message) }
    }

    /// Remove every edit. A parametric shape returns to its plain recipe.
    func clearMeshStack() {
        guard let session = meshSession, !session.edits.isEmpty else { return }
        setMeshStack([], label: "Clear \(session.key) edits")
    }

    /// Apply the stack, or its first `count` entries: their result becomes the shape's base
    /// polygons with every n-gon, crease, sharp edge, part and UV kept, and they leave the
    /// stack. The shape looks exactly as before; undo brings the entries back.
    @discardableResult func collapseMeshStack(upTo count: Int? = nil) -> Bool {
        guard let session = meshSession, session.operation == nil else { return false }
        finishGesture()
        let key = session.key, stamp = token, applied = count ?? session.edits.count
        if session.recipe.preserveModel == true {
            message = "Keep the model stack live to retain the other parts and animation."
            return false
        }
        let label = "Apply \(applied == session.edits.count ? "" : "\(applied) ")\(key) edit\(applied == 1 ? "" : "s")"
        if let recipe = game.shapes[key], recipe.kind != "hair", recipe.isPolygonal,
           let baked = try? game.shapePolygons(key, upTo: applied) {
            editShape(key, to: recipe.applying(baked, through: applied), label: label)
        } else {
            edit(label) { try $0.applyShapeEdits(key, upTo: applied) }
        }
        guard token != stamp, game.shapes[key]?.kind == "polygons" else { return false }
        session.last = nil
        session.inspected = nil
        refreshMesh(session, rollback: session.rollback.flatMap { $0 > applied ? $0 - applied : nil })
        return true
    }

    /// Turn an entry off or back on as one undo step; it keeps its place and values. When a later
    /// entry no longer builds without it, nothing changes and that entry's row shows why.
    func setMeshEditEnabled(_ index: Int, _ enabled: Bool) {
        guard let session = meshSession, session.edits.indices.contains(index), session.edits[index].disabled == enabled else { return }
        var edits = session.edits
        edits[index].disabled = !enabled
        message = nil
        let label = (enabled ? "Turn on " : "Turn off ") + edits[index].title.lowercased()
        guard !setMeshStack(edits, label: label, rollback: session.rollback, inspect: session.inspected), let message else { return }
        let failing = message.range(of: #"^Edit \d+"#, options: .regularExpression).flatMap { Int(message[$0].dropFirst(5)) }
        session.refused = (failing ?? index, Self.entryMessage(message))
    }
}
#endif
