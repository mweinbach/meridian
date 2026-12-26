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
        let insert = key || timeline.autoKey
        guard var curve else {
            return insert ? Curve(keys: [CurveKey(tick: stackTick, value: value)]) : Curve(constant: value)
        }
        if !insert, curve.keys.count == 1 {
            curve.keys[0].value = value
            return curve
        }
        let i = curve.insertKey(at: stackTick)
        curve.keys[i].value = value
        return curve
    }

    func hasStackKey(_ curve: Curve?) -> Bool { curve?.keys.contains { $0.tick == stackTick } == true }

    // MARK: Layers

    func addPoseLayer(_ clip: String) {
        editPoseStack("Add layer \(clip)") { stack in
            guard (stack.layers ?? []).count < PoseStack.maximumLayers else { throw KeyEditError("At most \(PoseStack.maximumLayers) layers") }
            stack.layers = (stack.layers ?? []) + [newStrip(clip, at: Int(stackTick))]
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
        case .childOf:
            let other = game.entities.keys.sorted().first { $0 != mode.entity }
            c.target = other.map { PoseTarget(entity: $0) } ?? bone.parent.map { PoseTarget(joint: $0) } ?? PoseTarget(offset: .zero)
            if (editedStack.constraints ?? []).contains(where: { $0.kind == .childOf && $0.joint == joint }) {
                c.influence = Curve(constant: 0)
            }
        case .copyScale:
            let other = mirrorBone(joint)
            c.target = PoseTarget(joint: other == joint ? (bone.parent ?? joint) : other)
        case .limitLocation:
            c.min = [-1, -1, -1]
            c.max = [1, 1, 1]
        case .limitScale:
            c.min = [0.5, 0.5, 0.5]
            c.max = [2, 2, 2]
        case .floor:
            break
        case .followPath:
            var createdCurve: (String, ShapeRecipe)?
            if let existing = game.shapes.keys.sorted().first(where: { game.shapes[$0]?.curve?.splines.isEmpty == false }) {
                c.curve = existing
            } else {
                var idx = 1
                while game.shapes["path_\(idx)"] != nil { idx += 1 }
                let name = "path_\(idx)"
                var recipe = ShapeRecipe(kind: "curve")
                let start = V3(bone.head)
                let end = V3(bone.head + D3(0, 0, 1))
                recipe.curve = CurveShape(splines: [Spline(.poly, points: [SplinePoint(start), SplinePoint(end)])],
                                          bevel: CurveBevel(radius: 0.015))
                c.curve = name
                createdCurve = (name, recipe)
            }
            if let (name, recipe) = createdCurve {
                let owner = poseStackTarget
                var stack = editedStack
                guard (stack.constraints ?? []).count < PoseStack.maximumConstraints else {
                    report(KeyEditError("At most \(PoseStack.maximumConstraints) constraints")); return
                }
                stack.constraints = (stack.constraints ?? []) + [c]
                edit("Add \(kind.title) on \(PoseLane.short(joint))") { g in
                    try g.modelShape(recipe, as: name)
                    if owner == .sequence { try g.setPoseStack(stack, on: mode.entity, in: sequenceName) }
                    else { try g.setPoseStack(stack, on: mode.entity) }
                }
                return
            }
        case .copyLocation, .copyRotation:
            let other = mirrorBone(joint)
            c.target = PoseTarget(joint: other == joint ? (bone.parent ?? joint) : other)
        case .limitDistance:
            c.target = PoseTarget(offset: bone.head)
            c.distance = 1.0
        case .dampedTrack:
            c.target = PoseTarget(offset: bone.head + poseModelFrame.z)
            c.trackAxis = "+Y"
        case .stretchTo:
            c.target = PoseTarget(offset: bone.tail)
        case .splineIK:
            let chain = rig.chain(to: joint, length: max(2, mode.ik.chain))
            c.chainLength = Swift.min(PoseConstraint.maximumSplineChain, Swift.max(1, chain.count))
            var createdCurve: (String, ShapeRecipe)?
            if let existing = game.shapes.keys.sorted().first(where: { game.shapes[$0]?.curve?.splines.isEmpty == false }) {
                c.curve = existing
            } else {
                var idx = 1
                while game.shapes["spline_\(idx)"] != nil { idx += 1 }
                let name = "spline_\(idx)"
                var recipe = ShapeRecipe(kind: "curve")
                let startHead = chain.first.flatMap { rig[$0]?.head } ?? bone.head
                let mid = (startHead + bone.tail) * 0.5 + D3(0.25, 0, 0)
                recipe.curve = CurveShape(
                    splines: [Spline(.poly, points: [SplinePoint(V3(startHead)), SplinePoint(V3(mid)), SplinePoint(V3(bone.tail))])],
                    bevel: CurveBevel(radius: 0.015)
                )
                c.curve = name
                createdCurve = (name, recipe)
            }
            if let (name, recipe) = createdCurve {
                let owner = poseStackTarget
                var stack = editedStack
                guard (stack.constraints ?? []).count < PoseStack.maximumConstraints else {
                    report(KeyEditError("At most \(PoseStack.maximumConstraints) constraints")); return
                }
                stack.constraints = (stack.constraints ?? []) + [c]
                edit("Add \(kind.title) on \(PoseLane.short(joint))") { g in
                    try g.modelShape(recipe, as: name)
                    if owner == .sequence { try g.setPoseStack(stack, on: mode.entity, in: sequenceName) }
                    else { try g.setPoseStack(stack, on: mode.entity) }
                }
                return
            }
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

    func setConstraintOffset(_ i: Int, _ value: Double, key: Bool = false) {
        updatePoseConstraint(i, key ? "Key path offset" : "Path offset") {
            let clamped = $0.loop == true ? value : min(1, max(0, value))
            $0.offset = keyed($0.offset, clamped, key: key)
        }
    }

    /// Compute and store the exact `childOf` inverse via the shared engine function.
    func setConstraintInverse(_ i: Int, entity explicitEntity: String? = nil, sequence explicitSequence: String?? = nil,
                              tick explicitTick: Int? = nil, keyInfluence: Bool = false) {
        guard let id = explicitEntity ?? posed?.entity ?? entity?.id else { return }
        let seq = explicitSequence ?? (poseStackTarget == .sequence ? sequenceName : nil)
        let at = explicitTick ?? Int(stackTick.rounded())
        edit("Set constraint inverse") {
            try $0.setConstraintInverse(on: id, sequence: seq, index: i, tick: at, keyInfluence: keyInfluence)
        }
    }

    /// Switch the active `childOf` space at the playhead via the shared engine function.
    func switchConstraintSpace(_ i: Int?, entity explicitEntity: String? = nil, sequence explicitSequence: String?? = nil,
                               tick explicitTick: Int? = nil, keyInfluence: Bool = true) {
        guard let id = explicitEntity ?? posed?.entity ?? entity?.id else { return }
        let seq = explicitSequence ?? (poseStackTarget == .sequence ? sequenceName : nil)
        let at = explicitTick ?? Int(stackTick.rounded())
        edit("Switch space") {
            try $0.switchSpace(on: id, sequence: seq, to: i, tick: at, keyInfluence: keyInfluence)
        }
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
