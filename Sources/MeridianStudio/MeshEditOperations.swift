#if os(macOS)
import Foundation
import Meridian

extension MeshEdit {
    /// The selection in the form that best outlives changes earlier in the stack; nil when empty.
    var selector: PolySelector? { selection.isEmpty ? nil : mesh.selector(for: selection) }

    /// What stays selected after an edit: the same elements when the topology is unchanged,
    /// otherwise the geometry the edit created, as extruding or insetting leaves it in other tools.
    static func settled(_ before: PolySelection, from base: PolyMesh, to result: PolyMesh, as element: PolyElement) -> PolySelection {
        let count = result.count(of: element)
        if before.element == element, before.mask.count == count, result.vertexCount == base.vertexCount,
           result.edgeCount == base.edgeCount, result.faceCount == base.faceCount { return before }
        func bits(_ p: V3) -> SIMD3<UInt32> { SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern) }
        var old = Set<SIMD3<UInt32>>(minimumCapacity: base.vertexCount)
        for p in base.positions { old.insert(bits(p)) }
        let fresh = result.positions.map { !old.contains(bits($0)) }
        guard fresh.contains(true), fresh.contains(false) else { return PolySelection(element, [Bool](repeating: false, count: count)) }
        return result.converting(PolySelection(.vertex, fresh), to: element)
    }
}

extension Editor {
    /// The shape's recipe with `edit` inserted at `index`, or replacing the edit there.
    func meshRecipe(_ session: MeshEdit, placing edit: PolyEdit, at index: Int, replace: Bool = false) -> ShapeRecipe {
        var recipe = session.recipe, edits = session.edits
        if replace { edits[index] = edit } else { edits.insert(edit, at: min(index, edits.count)) }
        recipe.edits = edits
        return recipe
    }

    /// Whether the newest undo step is the edit the adjust panel shows, so changing its
    /// values can rewrite that step in place.
    var meshAdjustable: MeshAdjustment? {
        guard let session = meshEdit, session.operation == nil, let last = session.last, last.token == token,
              history.undo.last?.after.token == token, session.shown == last.index + 1,
              session.edits.indices.contains(last.index), session.edits[last.index] == last.edit else { return nil }
        return last
    }

    /// Insert one edit after the shown ones as one undo step. On failure the core's message is
    /// reported and neither the scene nor the session changes.
    @discardableResult func applyMeshEdit(_ edit: PolyEdit, label: String? = nil) -> Bool {
        guard let session = meshSession, session.operation == nil else { return false }
        finishGesture()
        if !session.peers.isEmpty {
            return applyMeshGroup(edit, in: session, label: label ?? edit.label)
        }
        guard session.edits.count < PolyEdit.maximumStack else {
            message = "This shape already has \(PolyEdit.maximumStack) edits. Apply the stack to keep editing."
            return false
        }
        let base = session.mesh, before = session.selection, index = session.shown
        do {
            let recipe = meshRecipe(session, placing: edit, at: index), name = label ?? edit.label
            let prefix = "Edit \(index) (\(edit.kind)): "
            if !session.problems.isEmpty {
                let result = try base.applying(edit, inputs: game.modifierInputs(of: recipe))
                guard editShape(session.key, to: recipe, label: name, stripPrefix: prefix),
                      game.shapes[session.key] == recipe else { return false }
                session.show(result, recipe: recipe, rollback: session.rollback.map { $0 + 1 }, token: token,
                             keep: MeshEdit.settled(before, from: base, to: result, as: session.element))
            } else {
                guard editShape(session.key, to: recipe, label: name, stripPrefix: prefix),
                      game.shapes[session.key] == recipe else { return false }
                let result = try game.shapePolygons(session.key, upTo: index + 1)
                session.show(result, recipe: recipe, rollback: session.rollback.map { $0 + 1 }, token: token,
                             keep: MeshEdit.settled(before, from: base, to: result, as: session.element))
            }
            session.last = MeshAdjustment(label: name, index: index, base: base, before: before, edit: edit, token: token)
            meshChanged()
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Run the last edit again with different values, as the same undo step.
    @discardableResult func adjustMeshEdit(_ change: (inout PolyEdit) -> Void) -> Bool {
        guard let session = meshSession, var last = meshAdjustable else { return false }
        var edit = last.edit
        change(&edit)
        guard edit != last.edit else { return true }
        do {
            let recipe = meshRecipe(session, placing: edit, at: last.index, replace: true)
            let prefix = "Edit \(last.index) (\(edit.kind)): "
            let result: PolyMesh
            if !session.problems.isEmpty {
                result = try last.base.applying(edit, inputs: game.modifierInputs(of: recipe))
                guard amendShape(session.key, to: recipe, label: edit.label, stripPrefix: prefix) else { return false }
            } else {
                guard amendShape(session.key, to: recipe, label: edit.label, stripPrefix: prefix) else { return false }
                result = try game.shapePolygons(session.key, upTo: last.index + 1)
            }
            last.edit = edit
            last.label = edit.label
            last.token = token
            session.show(result, recipe: recipe, rollback: session.rollback, token: token,
                         keep: MeshEdit.settled(last.before, from: last.base, to: result, as: session.element))
            session.last = last
            meshChanged()
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// One edit of `kind` on the current selection. `needs` is said when nothing is selected;
    /// nil lets the edit fall back to the whole mesh.
    func runMeshEdit(_ kind: String, needs: String? = "Select part of the mesh first.", _ configure: (inout PolyEdit, MeshEdit) -> Void = { _, _ in }) {
        guard let session = meshSession, session.operation == nil else { return }
        let select = PolyEdit.whole.contains(kind) ? nil : session.selector
        if select == nil, !PolyEdit.whole.contains(kind), let needs { message = needs; return }
        var edit = PolyEdit(kind: kind, select: select)
        configure(&edit, session)
        applyMeshEdit(edit)
    }

    /// The autosmooth angle the shape renders with. It belongs to the recipe, not to an edit.
    func setMeshSmoothing(_ angle: Float?) {
        guard let session = meshSession, session.operation == nil, session.recipe.smoothing != angle else { return }
        var recipe = session.recipe
        recipe.smoothing = angle
        if recipe.edits == nil { recipe.edits = [] }
        editShape(session.key, to: recipe, label: "Smooth \(session.key)")
        _ = meshSession
    }
}
#endif
