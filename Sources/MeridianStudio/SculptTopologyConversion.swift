#if os(macOS)
import Foundation
import Meridian

extension SculptAction {
    var rebuildsTopology: Bool {
        switch self {
        case .remesh, .voxelRemesh, .quadRemesh, .subdivide, .form, .enableDynamicTopology, .disableDynamicTopology, .detailFlood, .trim:
            return true
        case .stroke(let stroke): return stroke.detail != nil || stroke.brush == .simplify
        default: return false
        }
    }
}

extension Editor {
    /// Validate before doing any costly work. A cancelled outline, ghost or stroke
    /// never reaches the commit and therefore never creates a backup.
    @discardableResult
    func checkSculptConversion(_ name: String) throws -> String {
        guard let mode = sculptMode, mode.name == name, let label = mode.multires.topologyCheckpoint else {
            throw StudioError.message("Choose Allow topology edit under Multiresolution first. This saves every level in a checkpoint and converts the active level to a plain sculpt.")
        }
        try Sculpt.validateCheckpointName(label)
        guard !game.sculptCheckpointNames(name).contains(label) else {
            throw StudioError.message("Checkpoint \(label) already exists. Enter a new name under Multiresolution.")
        }
        return label
    }

    func commitSculptConversion(_ result: Sculpt, name: String, label: String, action: SculptAction, before state: EditorState) throws {
        let checkpoint = try checkSculptConversion(name)
        let original = try game.sculptState(name)
        try game.setTopologyEdit(result, named: name, checkpoint: checkpoint)
        if case .stroke = action { try game.countSculptStrokes(1, on: name) }
        let updated = try game.sculptState(name)
        let step = SculptStep(name: name, edit: .restore(before: original, after: updated), action: action)
        record(label, .sculpt(step), before: state)
        changeSculptMode(store: false) { $0.multires.topologyCheckpoint = nil }
        syncSculptBench()
    }
}
#endif
