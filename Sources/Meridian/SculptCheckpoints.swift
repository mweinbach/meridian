import Foundation

/// Only named states are serialized. Reuse the checked sculpt file codecs, including
/// the full displacement hierarchy, without embedding undo logs or external paths.
struct SavedSculptCheckpoint: Codable, Sendable {
    /// A serialized checkpoint also appears in in-memory scene images held for undo.
    static let byteBudget = 256 << 20

    let surface: Data
    let notes: SculptNotes
}

/// An editable state for restore and undo. The active surface shares pages with the scene.
package struct SculptState {
    package let sculpt: Sculpt
    package let multires: MultiresSculpt?
    package let notes: SculptNotes
}

extension Assets {
    mutating func restoreSculptCheckpoints(_ saved: [String: [String: SavedSculptCheckpoint]]) throws {
        for (name, items) in saved {
            guard sculpts[name] != nil else { throw SceneError.invalidSnapshot(reason: "No sculpt named \(name) for checkpoints") }
            var remaining = SavedSculptCheckpoint.byteBudget
            for (label, item) in items {
                remaining -= item.surface.count
                guard remaining >= 0 else { throw SceneError.invalidSnapshot(reason: "Sculpt \(name) has over 256 MiB of checkpoints") }
                try Sculpt.validateCheckpointName(label)
                guard Sculpt.fileKey(item.surface) != nil || MultiresSculpt.fileKey(item.surface) != nil else {
                    throw SceneError.invalidSnapshot(reason: "Invalid sculpt checkpoint \(label) on \(name)")
                }
            }
        }
        sculptCheckpoints = saved
    }
}

extension Game {
    public func sculptCheckpointNames(_ name: String) -> [String] {
        assets.sculptCheckpoints[name]?.keys.sorted() ?? []
    }

    package func sculptState(_ name: String) throws -> SculptState {
        guard let value = sculpt(name) else { throw ModelingError("No sculpt named \(name)") }
        return SculptState(sculpt: value, multires: multires(name), notes: sculptNotes(name))
    }

    /// Explicit replacement of an existing name is allowed here. Topology edits
    /// require a fresh name so an earlier hierarchy is never overwritten silently.
    public func saveSculptCheckpoint(_ label: String, for name: String) throws {
        try Sculpt.validateCheckpointName(label)
        let state = try sculptState(name)
        let fixed = try state.sculpt.compacted()
        let notes = state.sculpt.isDynamicTopology ? state.notes.moved(from: state.sculpt, to: fixed) : state.notes
        let bytes = state.multires?.fileByteCount ?? fixed.fileByteCount
        let saved = assets.sculptCheckpoints[name] ?? [:]
        let kept = saved.reduce(0) { $0 + ($1.key == label ? 0 : $1.value.surface.count) }
        guard bytes <= SavedSculptCheckpoint.byteBudget - kept else {
            throw ModelingError("Sculpt \(name) would exceed 256 MiB of checkpoints. Remove a checkpoint or export a separate sculpt first.")
        }
        let file = state.multires?.fileData() ?? fixed.fileData()
        assets.sculptCheckpoints[name, default: [:]][label] = SavedSculptCheckpoint(surface: file, notes: notes)
    }

    public func removeSculptCheckpoint(_ label: String, for name: String) {
        assets.sculptCheckpoints[name]?[label] = nil
        if assets.sculptCheckpoints[name]?.isEmpty == true { assets.sculptCheckpoints[name] = nil }
    }

    /// Decode only the requested snapshot. A damaged snapshot cannot replace a working surface.
    package func sculptCheckpoint(_ label: String, for name: String) throws -> SculptState {
        guard let saved = assets.sculptCheckpoints[name]?[label] else {
            throw ModelingError("No checkpoint named \(label) on sculpt \(name)")
        }
        let hierarchy = MultiresSculpt.isMultiresFile(saved.surface) ? try MultiresSculpt(file: saved.surface) : nil
        let surface = try hierarchy?.sculpt() ?? Sculpt(file: saved.surface)
        try saved.notes.validate(on: surface)
        return SculptState(sculpt: surface, multires: hierarchy, notes: saved.notes)
    }

    package func restoreSculpt(_ state: SculptState, named name: String) throws {
        try state.notes.validate(on: state.sculpt)
        if let hierarchy = state.multires { try setMultires(hierarchy, named: name) }
        else { try setPlainSculpt(state.sculpt, named: name) }
        try setSculptNotes(state.notes, for: name)
    }

    public func restoreSculptCheckpoint(_ label: String, for name: String) throws {
        try restoreSculpt(sculptCheckpoint(label, for: name), named: name)
    }

    /// Replace the active level with a fixed or dynamic surface. Keep all levels in
    /// a new checkpoint. No data is published if the replacement cannot be installed.
    public func setTopologyEdit(_ surface: Sculpt, named name: String, checkpoint: String) throws {
        guard multires(name) != nil else { throw ModelingError("Sculpt \(name) has no subdivision levels") }
        guard assets.sculptCheckpoints[name]?[checkpoint] == nil else {
            throw ModelingError("Checkpoint \(checkpoint) already exists. Choose a new name to keep the subdivision levels.")
        }
        try saveSculptCheckpoint(checkpoint, for: name)
        do { try setPlainSculpt(surface, named: name) }
        catch {
            removeSculptCheckpoint(checkpoint, for: name)
            throw error
        }
    }
}
