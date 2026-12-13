#if os(macOS)
import Foundation
import Meridian

/// Layers and constraints of the stack pose mode edits: the open sequence's
/// stack for the entity, or the entity's own one.
extension Editor {
    var editedStack: PoseStack { posed.flatMap { poseStack(poseStackTarget, of: $0.entity) } ?? PoseStack() }

    /// The owner clock's tick that weight and influence keys land on.
    var stackTick: Double { poseStackTarget == .sequence ? Double(max(0, min(sequence?.duration ?? 0, sequenceTick))) : Double(game.tick) }

    func editPoseStack(_ label: String, _ change: (inout PoseStack) throws -> Void) {
        var stack = editedStack
        do { try change(&stack) } catch { report(error); return }
        guard stack != editedStack else { return }
        let owner = poseStackTarget
        edit(label) { _ in try setPoseStack(stack, owner) }
    }

    /// A constant, or a key at the owner's tick once the curve is animated,
    /// auto-key is on or the key button asked for one.
    func keyed(_ curve: Curve?, _ value: Double, key: Bool = false) -> Curve {
        guard var curve, key || timeline.autoKey || curve.keys.count > 1 else { return Curve(keys: [CurveKey(tick: 0, value: value)]) }
        let i = curve.insertKey(at: stackTick)
        curve.keys[i].value = value
        return curve
    }

    // MARK: Layers

    func addPoseLayer(_ clip: String) {
        editPoseStack("Add layer \(clip)") { stack in
            guard (stack.layers ?? []).count < PoseStack.maximumLayers else { throw KeyEditError("At most \(PoseStack.maximumLayers) layers") }
            stack.layers = (stack.layers ?? []) + [PoseLayer(clip: clip, start: poseStackTarget == .sequence ? Int(stackTick) : nil, loop: game.poseClips[clip]?.loop)]
        }
    }

    func removePoseLayer(_ i: Int) {
        editPoseStack("Remove layer") { stack in
            guard var layers = stack.layers, layers.indices.contains(i) else { return }
            layers.remove(at: i)
            stack.layers = layers.isEmpty ? nil : layers
        }
    }

    /// Later layers apply over earlier ones; moving changes the order.
    func movePoseLayer(_ i: Int, by step: Int) {
        editPoseStack("Reorder layers") { stack in
            guard var layers = stack.layers, layers.indices.contains(i), layers.indices.contains(i + step) else { return }
            layers.swapAt(i, i + step)
            stack.layers = layers
        }
    }

    func updatePoseLayer(_ i: Int, _ label: String, _ change: (inout PoseLayer) -> Void) {
        editPoseStack(label) { stack in
            guard var layers = stack.layers, layers.indices.contains(i) else { return }
            change(&layers[i])
            stack.layers = layers
        }
    }

    func setLayerWeight(_ i: Int, _ value: Double, key: Bool = false) {
        updatePoseLayer(i, key ? "Key layer weight" : "Layer weight") { $0.weight = keyed($0.weight, min(1, max(0, value)), key: key) }
    }

    /// Restrict a layer to the selected bones and everything below them.
    func maskLayerToSelection(_ i: Int) {
        guard let rig = presentedRig() else { return }
        let bones = editedBones
        let roots = bones.filter { name in !rig.ancestors(of: name).contains { bones.contains($0) } }
        updatePoseLayer(i, "Mask layer") { $0.mask = roots.isEmpty ? nil : PoseMask(include: roots) }
    }

    // MARK: Constraints

    func addPoseConstraint(_ kind: PoseConstraintKind) {
        guard let mode = posed, let rig = presentedRig() else { return }
        guard let joint = mode.active ?? editedBones.first, let bone = rig[joint] else { message = "Select a bone to constrain."; return }
        var c = PoseConstraint(kind: kind, joint: joint)
        switch kind {
        case .chain:
            let chain = rig.chain(to: joint, length: max(2, mode.ik.chain))
            guard chain.count > 1 else { message = "\(PoseLane.short(joint)) has no parent to bend."; return }
            c.root = chain.first
            c.target = PoseTarget(offset: bone.tail)
            if let pole = Self.bendPole(chain.compactMap { rig[$0] }) { c.pole = PoseTarget(offset: pole) }
        case .aim:
            c.target = PoseTarget(offset: bone.head + poseModelFrame.z)
        case .copyTransform:
            let other = mirrorBone(joint)
            c.target = PoseTarget(joint: other == joint ? bone.parent ?? joint : other)
            c.position = false
        case .limitRotation:
            let limit = JointLimit(joint: joint, min: [-.pi / 4, -.pi / 4, -.pi / 4], max: [.pi / 4, .pi / 4, .pi / 4])
            c.joint = nil
            c.limits = editedBones.map { JointLimit(joint: $0, min: limit.min, max: limit.max) }
        }
        editPoseStack("Add \(kind.title) on \(PoseLane.short(joint))") { stack in
            guard (stack.constraints ?? []).count < PoseStack.maximumConstraints else {
                throw KeyEditError("At most \(PoseStack.maximumConstraints) constraints")
            }
            stack.constraints = (stack.constraints ?? []) + [c]
        }
    }

    func removePoseConstraint(_ i: Int) {
        editPoseStack("Remove constraint") { stack in
            guard var list = stack.constraints, list.indices.contains(i) else { return }
            list.remove(at: i)
            stack.constraints = list.isEmpty ? nil : list
        }
    }

    func updatePoseConstraint(_ i: Int, _ label: String, _ change: (inout PoseConstraint) -> Void) {
        editPoseStack(label) { stack in
            guard var list = stack.constraints, list.indices.contains(i) else { return }
            change(&list[i])
            stack.constraints = list
        }
    }

    func setConstraintInfluence(_ i: Int, _ value: Double, key: Bool = false) {
        updatePoseConstraint(i, key ? "Key influence" : "Influence") { $0.influence = keyed($0.influence, min(1, max(0, value)), key: key) }
    }

    /// Move a constraint's point target to where the active bone's tip is now.
    func snapConstraintTarget(_ i: Int) {
        guard let rig = presentedRig(), let c = editedStack.constraints?[safe: i], let joint = c.joint, let bone = rig[joint] else { return }
        updatePoseConstraint(i, "Move target") { $0.target = PoseTarget(offset: c.kind == .aim ? bone.head + (bone.tail - bone.head) * 4 : bone.tail) }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
#endif
