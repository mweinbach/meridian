#if os(macOS)
import Foundation
import Meridian

extension Editor {
    private func placement(_ target: MeshEdit, edit: PolyEdit, select: PolySelector?,
                           transform: TransformSession?) throws -> PolyEdit {
        guard let transform else {
            var next = edit
            if edit.select != nil { next.select = select }
            return next
        }
        guard let pose = Pose.world(target.entity, in: transformEntities),
              let local = ElementTransform.edit(transform.delta, pivot: transform.pivot, pose: pose, select: select) else {
            throw StudioError.message("Could not transform \(target.entity)")
        }
        return local
    }

    /// Validate the entire preview before replacing any overlay. The history
    /// transaction remains idle until confirmation, just as for a large shape.
    func previewMeshPeers(_ op: MeshOperation, proposal: PolyEdit?) throws {
        let previews = try op.companions.map { peer -> PolyMesh in
            guard let proposal else { return peer.base }
            let edit = try placement(peer.mode, edit: proposal, select: peer.base.selector(for: peer.before),
                                     transform: op.transform)
            return try peer.base.applying(edit)
        }
        for (peer, result) in zip(op.companions, previews) {
            peer.mode.preview(result, keep: MeshEdit.settled(peer.before, from: peer.base, to: result, as: peer.mode.element))
        }
    }

    /// Each stack receives its own selector. World-space moves and rotations go
    /// through each object's inverse pose, including parent transforms and scale.
    @discardableResult func applyMeshGroup(_ edit: PolyEdit, in session: MeshEdit, label: String,
                                           transform: TransformSession? = nil) -> Bool {
        let group = session.targets
        // Explicit geometric selectors are meaningful on every mesh. Only a
        // selector captured from one viewport mask needs translating to its peers.
        let selectionBased = edit.select != nil && (transform != nil || edit.select == session.selector)
        let targets = selectionBased ? group.filter { !$0.selection.isEmpty } : group
        guard !targets.isEmpty else { message = "Select part of a mesh first."; return false }
        do {
            var previews: [(MeshEdit, ShapeRecipe, PolyMesh, PolySelection)] = []
            for target in targets {
                let next: PolyEdit
                if target === session || !selectionBased { next = edit }
                else { next = try placement(target, edit: edit, select: target.selector, transform: transform) }
                let recipe = meshRecipe(target, placing: next, at: target.shown)
                let result = try game.polygons(of: recipe, upTo: target.shown + 1)
                let keep = MeshEdit.settled(target.selection, from: target.mesh, to: result, as: target.element)
                previews.append((target, recipe, result, keep))
            }
            // A scene step covers all stacks. Editor.edit restores the baseline if
            // rebuilding even the last object's dependants or collider fails.
            let stamp = token
            self.edit(label) { game in
                for (target, recipe, _, _) in previews { try game.modelShape(recipe, as: target.key) }
            }
            guard token != stamp else { return false }
            for (target, recipe, mesh, keep) in previews {
                // A selected shape may read another stack changed in this step.
                if previews.contains(where: { recipe.source == $0.0.key }) {
                    refreshMesh(target, rollback: target.rollback.map { $0 + 1 })
                    continue
                }
                target.last = nil
                target.show(mesh, recipe: recipe, rollback: target.rollback.map { $0 + 1 }, token: token, keep: keep)
            }
            meshChanged()
            return true
        } catch {
            report(error)
            return false
        }
    }
}
#endif
