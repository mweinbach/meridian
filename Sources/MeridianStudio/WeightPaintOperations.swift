#if os(macOS)
import Foundation
import Meridian

/// Weight painting is a second client of `Game.editWeights`: the brush, the
/// numeric fields and the clean-up buttons all send the same edits an agent would.
extension Editor {
    /// Weight paint, or nil once its object or binding is gone, another mode took over or Play began.
    var weightPainting: WeightPaint? {
        guard let mode = weightPaint, !playing, meshEdit == nil, poseMode == nil,
              game.entities[mode.entity]?.mesh == mode.binding, game.bindings[mode.binding] != nil else { return nil }
        return mode
    }

    /// The binding the selected object draws.
    var selectedBinding: String? {
        entity.flatMap { game.bindings[$0.mesh] == nil ? nil : $0.mesh }
    }

    func weightJoints(_ binding: String) -> [String] {
        game.bindings[binding].flatMap { game.skeletons[$0.skeleton] }?.joints.map(\.name) ?? []
    }

    func enterWeightPaint() {
        guard !playing, let item = entity, let binding = selectedBinding, let joint = weightJoints(binding).first else { return }
        focusViewport()
        finishGesture()
        leaveMeshEdit()
        if poseMode != nil { exitPoseMode() }
        if tool == .sculpt { tool = .move }
        weightPaint = WeightPaint(entity: item.id, binding: binding, joint: joint)
    }

    func leaveWeightPaint() {
        endWeightStroke()
        weightPaint = nil
    }

    func toggleWeightPaint() { if weightPainting == nil { enterWeightPaint() } else { leaveWeightPaint() } }

    // MARK: Brush

    /// Start a stroke with a dab at a point in the shape's rest space. The
    /// whole stroke is one undo step.
    func beginWeightStroke(at point: V3) {
        guard var mode = weightPainting, mode.mode != .select, pending == nil else { return }
        beginGesture()
        guard pending != nil else { return }
        mode.last = nil
        weightPaint = mode
        weightDab([point])
    }

    /// Dab at every quarter radius along the path, so a stroke's result depends
    /// on where the brush went and not on how often the pointer reported. The
    /// dabs of one report are one weight edit, so one rebuild of the bound model.
    func continueWeightStroke(to point: V3) {
        guard let mode = weightPainting, var last = mode.last, pending != nil else { return }
        let spacing = max(mode.radius * 0.25, 1e-4)
        var dabs: [V3] = []
        while length(point - last) >= spacing {
            last += (point - last) / length(point - last) * spacing
            dabs.append(last)
        }
        if !dabs.isEmpty { weightDab(dabs) }
    }

    func endWeightStroke() {
        guard var mode = weightPaint, mode.last != nil else { return }
        mode.last = nil
        weightPaint = mode
        finishGesture(label: "Paint weights")
    }

    private func weightDab(_ points: [V3]) {
        guard var mode = weightPaint, let last = points.last else { return }
        let joints = weightJoints(mode.binding), edits = points.flatMap { mode.dab(at: $0, joints: joints) }
        edit { try $0.editWeights(mode.binding, edits) }
        // A failed dab cancels the gesture; the stroke ends with it.
        mode.last = pending == nil ? nil : last
        weightPaint = mode
    }

    // MARK: Whole edits

    /// Apply edits as one undo step: to the picked vertices when there are any, else to every vertex.
    func applyWeightEdits(_ edits: [WeightEdit], label: String) {
        guard let mode = weightPainting else { return }
        let picked = mode.selected.isEmpty ? nil : PolySelector(kind: "index", element: .vertex, indices: mode.selected)
        let scoped = edits.map { edit -> WeightEdit in
            var copy = edit
            if copy.select == nil, copy.kind != "mirror" { copy.select = picked }
            return copy
        }
        edit(label) { try $0.editWeights(mode.binding, scoped) }
    }

    /// Numeric entry: give the picked vertices one weight for a joint.
    func setPickedWeight(_ value: Float, joint: String) {
        guard let mode = weightPainting, !mode.selected.isEmpty else { return }
        applyWeightEdits([WeightEdit(kind: "set", joint: joint, amount: min(max(value, 0), 1))], label: "Set \(joint) weight")
    }

    /// Mean weight per joint over the picked vertices, strongest first.
    var pickedWeights: [(joint: String, weight: Float)] {
        guard let mode = weightPainting, !mode.selected.isEmpty,
              let rows = try? game.weights(of: mode.binding, select: PolySelector(kind: "index", element: .vertex, indices: mode.selected)) else { return [] }
        var sums: [String: Float] = [:]
        for row in rows { for (joint, weight) in zip(row.joints, row.weights) { sums[joint, default: 0] += weight } }
        return sums.map { (joint: $0.key, weight: $0.value / Float(rows.count)) }
            .sorted { $0.weight > $1.weight || ($0.weight == $1.weight && $0.joint < $1.joint) }
    }

    /// Replace the binding's weights with automatic ones.
    func autoWeights(_ method: AutoWeights.Method, binding: String) {
        guard let current = game.bindings[binding] else { return }
        edit("Automatic weights") { try $0.bind(shape: current.shape, to: current.skeleton, as: binding, weights: AutoWeights(method: method)) }
    }

    func pickWeightVertex(_ vertex: Int, extend: Bool) {
        guard var mode = weightPainting else { return }
        var picked = Set(extend ? mode.selected : [])
        if extend, picked.contains(vertex) { picked.remove(vertex) } else { picked.insert(vertex) }
        mode.selected = picked.sorted()
        weightPaint = mode
    }
}
#endif
