import Foundation

extension Game {
    /// Edit a skeleton in place. Bindings that use it are rebuilt; if a clip,
    /// entity or sequence no longer fits, nothing changes.
    public func editSkeleton(_ key: String, _ edit: (inout Skeleton) throws -> Void) throws {
        guard var skeleton = assets.rigging.skeletons[key] else { throw ModelingError("No skeleton named \(key)") }
        try edit(&skeleton)
        try setSkeleton(skeleton, named: key)
    }

    /// Rename a joint, with its weights and the curves of pose clips authored
    /// for the bound models. When `rewriteReferences` is true (default), pose
    /// stacks, cutscene reach tracks, entity joint attachments and ragdolls
    /// naming the joint are rewritten atomically. When false, the rename fails
    /// and names the entity or sequence that still references it.
    public func renameJoint(_ joint: String, to new: String, in key: String, rewriteReferences: Bool = true) throws {
        try rewriteRenameJoint(joint, to: new, in: key, rewriteReferences: rewriteReferences)
    }

    /// Remove a joint. Its children move to its parent and stay where they
    /// are; its weights go to its parent. A root that carries weights cannot
    /// be removed.
    public func removeJoint(_ joint: String, from key: String) throws {
        guard var skeleton = assets.rigging.skeletons[key] else { throw ModelingError("No skeleton named \(key)") }
        let heir = try skeleton.remove(joint)
        try setSkeleton(skeleton, named: key) { updated, users in
            for name in users {
                var binding = updated.rigging.bindings[name]!
                guard let index = binding.weights.firstIndex(where: { $0.joint == joint }) else { continue }
                guard let heir else { throw ModelingError("Joint '\(joint)' is a root that carries weights in binding \(name)") }
                let orphan = binding.weights.remove(at: index)
                var merged: [Int: Float] = [:]
                for group in [orphan] + binding.weights.filter({ $0.joint == heir }) {
                    for (v, w) in zip(group.vertices, group.weights) { merged[v, default: 0] += w }
                }
                binding.weights.removeAll { $0.joint == heir }
                let vertices = merged.keys.sorted()
                binding.weights.append(JointWeights(joint: heir, vertices: vertices, weights: vertices.map { merged[$0]! }))
                binding.weights.sort { $0.joint < $1.joint }
                updated.rigging.bindings[name] = binding
            }
            return [:]
        }
    }
}
