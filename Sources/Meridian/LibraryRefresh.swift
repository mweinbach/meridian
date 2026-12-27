import Foundation

extension AssetLink {
    func verifyInstalled(in state: Game.Snapshot, root: URL) throws {
        let current = LibraryResources(state, prefix: prefix)
        guard try current.digest(root: root) == installed else {
            throw LibraryIssue(.conflict, "Linked geometry or files were edited locally. Make Unique to keep your edits.")
        }
        let owned = Set((state.visualMaterials ?? [:]).keys.filter { $0.hasPrefix(prefix) })
        guard owned == Set(looks.keys) else {
            throw LibraryIssue(.conflict, "The local material library changed names. Make Unique to keep that change.")
        }
    }
}

extension LibrarySelection {
    /// Shared by Check Source, install, and recursive reads. Stage changes on a
    /// private snapshot, keeping the unmodified incoming baseline for next time.
    mutating func stage(over previous: AssetLink?, in scene: inout Game.Snapshot,
                        discardRemoved: Set<String> = []) throws {
        let prior = previous?.baselines ?? [:]
        let oldIDs = Set(prior.values.map(\.id))
        let incomingIDs = Set(instances.values.map(\.id))
        var locals = [String: Entity]()
        for item in scene.entities {
            guard locals.updateValue(item, forKey: item.id) == nil else { throw SceneError.invalidSnapshot }
            if !oldIDs.contains(item.id), incomingIDs.contains(item.id) {
                throw LibraryIssue(.conflict, "Instance member \(item.id) would replace an existing scene object.")
            }
        }
        for (key, target) in prefab?.bindings ?? [:] {
            guard locals[target] != nil, !oldIDs.contains(target), !incomingIDs.contains(target) else {
                throw LibraryIssue(.conflict, "Binding \(key) needs an existing external target. Relink to replace \(target).")
            }
        }

        // Relinking to a different source root retains the handle and its
        // placement. A removed child must never inherit another child's edits.
        let root = prefab?.root ?? instances.keys.first
        for key in prior.keys.sorted() {
            guard let baseline = prior[key] else { continue }
            let isRoot = baseline.id == previous?.base.id
            let incomingKey = isRoot ? root ?? key : key
            let local = locals[baseline.id]
            guard let incoming = instances[incomingKey], incoming.id == baseline.id else {
                guard local == baseline || discardRemoved.contains(key) else {
                    throw LibraryIssue(.conflict, "The source removed edited member \(key). Make Unique to keep it or explicitly discard its overrides.")
                }
                continue
            }
            guard let local, local.mesh == baseline.mesh else {
                throw LibraryIssue(.conflict, "Member \(key) was deleted or reassigned locally. Undo that change or Make Unique.")
            }
            instances[incomingKey] = try LibraryMerge(baseline, local).apply(to: incoming)
        }
        for (key, prior) in (previous?.looks ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let current = scene.visualMaterials?[key], current != prior else { continue }
            guard let incoming = resources.looks[key] else {
                throw LibraryIssue(.conflict, "The source removed locally edited material \(key). Make Unique first.")
            }
            resources.looks[key] = try LibraryMerge(prior, current).apply(to: incoming)
        }
        let old = previous?.prefab?.relations ?? LibraryRelations()
        let new = prefab?.relations ?? LibraryRelations()
        try new.replace(old, in: &scene)
        scene.entities.removeAll { oldIDs.contains($0.id) }
        scene.entities += instances.values.sorted { $0.id < $1.id }
        let removed = oldIDs.subtracting(incomingIDs)
        if !removed.isEmpty {
            for var item in scene.entities {
                let owner = item.id
                try item.mapLibraryReferences { ref in
                    guard !removed.contains(ref) else {
                        throw LibraryIssue(.conflict, "Local object \(owner) still uses removed member \(ref). Update that reference before refreshing.")
                    }
                    return ref
                }
            }
        }
        if old.joints != new.joints || old.bodyJoints != new.bodyJoints || old.ragdolls != new.ragdolls ||
            old.couplings != new.couplings {
            scene.physicsRest = nil
            scene.physicsCache = nil
        }
    }
}
