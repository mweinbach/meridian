#if os(macOS)
import Foundation
import Meridian

/// Pose mode's pointer and keyboard grammar. The viewport forwards events
/// here first; a false return lets it handle them as usual (camera flight,
/// orbit, menus). Each gesture is one undo step.
extension Editor {
    // MARK: Sessions

    /// Start rotating, moving or scaling the selected bones from a pointer position.
    @discardableResult
    func beginBoneSession(_ kind: TransformKind, at pointer: V2, constraint: Constraint = .free, dragging: Bool = false) -> Bool {
        guard var mode = posed, mode.session == nil, let rig = presentedRig() else { return false }
        let bones = editedBones.filter { rig[$0] != nil }
        if let controls = activeControls, let group = controls.groups.first(where: {
            $0.sample(at: stackTick)?.mode == .ik && !mode.bones.isDisjoint(with: $0.joints)
        }) {
            message = "Drag the \(group.controller) target or pole, or match to FK to pose bones."
            return false
        }
        guard let active = mode.active.flatMap({ bones.contains($0) ? $0 : nil }) ?? bones.first else { return false }
        finishGesture()
        beginGesture()
        guard pending != nil else { return false }
        mode.session = BoneSession(kind: kind, constraint: constraint, space: mode.space, base: mode.space,
                                   start: Dictionary(uniqueKeysWithValues: bones.map { ($0, rig[$0]!.info) }), active: active,
                                   model: poseModelFrame, anchor: pointer, pointer: pointer, dragging: dragging)
        mode.press = nil
        poseMode = mode
        return true
    }

    /// Start an IK drag of the active bone's chain.
    @discardableResult
    func beginIKDrag(at pointer: V2) -> Bool {
        guard var mode = posed, mode.session == nil, let rig = presentedRig(), let tip = mode.active else { return false }
        let names = rig.chain(to: tip, length: max(2, mode.ik.chain))
        guard names.count >= 2 else { message = "The IK tool needs a bone with a parent."; return false }
        let joints = names.compactMap { rig[$0]?.info }
        let pole: D3? = switch mode.ik.pole {
        case .none: nil
        case .bend: Self.bendPole(names.compactMap { rig[$0] })
        case .entity(let id): presented.game.worldEntity(id)?.position
        }
        finishGesture()
        beginGesture()
        guard pending != nil else { return false }
        var session = BoneSession(kind: .move, space: .world, base: .world, start: Dictionary(uniqueKeysWithValues: joints.map { ($0.name, $0) }),
                                  active: tip, model: poseModelFrame, anchor: pointer, pointer: pointer, dragging: true)
        session.chain = BoneSession.Chain(joints: joints, pole: pole, output: mode.ik.output)
        mode.session = session
        mode.press = nil
        poseMode = mode
        return true
    }

    /// A point that keeps the chain bending the way it bends now.
    static func bendPole(_ chain: [BoneRig.Bone]) -> D3? {
        guard chain.count > 2, let root = chain.first?.head, let tip = chain.last?.head else { return nil }
        let axis = BoneMath.unit(tip - root)
        let middle = chain.dropFirst().dropLast().reduce(D3.zero) { $0 + $1.head } / Double(chain.count - 2)
        let side = (middle - root) - axis * ((middle - root) * axis).sum()
        guard (side * side).sum() > 1e-10 else { return nil }
        return middle + BoneMath.unit(side) * max(0.1, chain.first!.length)
    }

    /// Apply the session at a pointer position.
    func driveBoneSession(to pointer: V2, view: ViewRays) {
        guard var mode = posed, var session = mode.session else { return }
        session.pointer = pointer
        mode.session = session
        poseMode = mode
        applyBoneSession(view: view)
    }

    func applyBoneSession(view: ViewRays) {
        guard var mode = posed, var session = mode.session, pending != nil else { return }
        if let chain = session.chain, chain.output == .constraint {
            let goal = session.target(view: view)
            session.goal = goal
            mode.session = session
            poseMode = mode
            edit { _ in try placeChainConstraint(chain, target: goal) }
            return
        }
        let offsets = session.offsets(view: view)
        edit { _ in try writePose(offsets, channels: session.channels) }
    }

    /// Route a key to the session. Typed values replace the pointer until cleared.
    func boneSessionKey(_ text: String, shift: Bool, view: ViewRays) -> ModalOutcome {
        guard var mode = posed, var session = mode.session else { return .ignored }
        let outcome = session.key(text, shift: shift)
        switch outcome {
        case .confirm: confirmBoneSession()
        case .cancel: cancelBoneSession()
        case .ignored: break
        case .handled:
            mode.session = session
            poseMode = mode
            applyBoneSession(view: view)
        }
        return outcome
    }

    func confirmBoneSession() {
        guard var mode = poseMode, let session = mode.session else { return }
        mode.session = nil
        poseMode = mode
        let names = session.start.keys.sorted()
        finishGesture(label: session.chain != nil ? "IK \(PoseLane.short(session.active))" : Self.label(session.kind.rawValue, names))
    }

    func cancelBoneSession() {
        guard var mode = poseMode, mode.session != nil || mode.press != nil else { return }
        var had = mode.session != nil
        if case .goal = mode.press { had = true }
        mode.session = nil
        mode.press = nil
        poseMode = mode
        if had { finishGesture(cancel: true) }
    }

    /// Add or move the chain constraint the IK drag authors, in the stack panels edit.
    func placeChainConstraint(_ chain: BoneSession.Chain, target goal: D3) throws {
        guard let mode = posed, let tip = chain.joints.last?.name, let root = chain.joints.first?.name else { return }
        let owner = poseStackTarget
        var stack = poseStack(owner, of: mode.entity) ?? PoseStack()
        var list = stack.constraints ?? []
        var constraint = PoseConstraint(kind: .chain, joint: tip, root: root, target: PoseTarget(offset: goal))
        if let pole = chain.pole { constraint.pole = PoseTarget(offset: pole) }
        if let i = list.firstIndex(where: { $0.kind == .chain && $0.joint == tip && $0.root == root }) {
            constraint.influence = list[i].influence
            constraint.limits = list[i].limits
            constraint.iterations = list[i].iterations
            if chain.pole == nil { constraint.pole = list[i].pole }
            list[i] = constraint
        } else { list.append(constraint) }
        stack.constraints = list
        try setPoseStack(stack, owner)
    }

    func setPoseStack(_ stack: PoseStack?, _ owner: PoseKeyTarget) throws {
        guard let mode = posed else { return }
        if owner == .sequence, sequence != nil { try game.setPoseStack(stack, on: mode.entity, in: sequenceName) }
        else { try game.setPoseStack(stack, on: mode.entity) }
    }

    // MARK: Pointer

    func posePointerDown(_ p: V2, view: ViewRays, shift: Bool, command: Bool, option: Bool) -> Bool {
        guard var mode = posed, !option else { return false }
        if let session = mode.session {
            if !session.dragging { confirmBoneSession() }
            return true
        }
        let select = SelectMode(shift: shift, command: command)
        if select == .replace, let handle = characterHandles.first(where: { handle in
            guard handle.selectable, let q = view.project(handle.world) else { return false }
            return ((q - p) * (q - p)).sum() <= 100
        }) {
            finishGesture()
            beginGesture()
            guard pending != nil else { return false }
            mode.press = .goal(handle.part, pole: handle.pole, from: handle.model, start: p)
            mode.active = handle.joint
            mode.bones = [handle.joint]
            poseMode = mode
            return true
        }
        if select == .replace, tool != .select, let active = mode.active, let rig = presentedRig(), let bone = rig[active],
           let axis = BoneGizmo.hit(p, kind: gizmoKind, frame: BoneMath.frame(bone.info, space: mode.space, model: poseModelFrame),
                                    pivot: bone.head, view: view) {
            beginBoneSession(gizmoKind, at: p, constraint: .axis(axis), dragging: true)
            return true
        }
        if let bone = presentedRig()?.hit(p, project: view.project) {
            if select == .replace, mode.bones.contains(bone), mode.bones.count > 1 { mode.active = bone; poseMode = mode }
            else { clickBone(bone, mode: select) }
            if select == .replace, var next = poseMode { next.press = .bone(bone, start: p); poseMode = next }
            return true
        }
        mode.press = .marquee(start: p, end: p)
        poseMode = mode
        return true
    }

    /// The gizmo follows the transform tool; Select shows rotation rings.
    var gizmoKind: TransformKind {
        switch tool { case .move: .move; case .scale: .scale; default: .rotate }
    }

    func posePointerDragged(_ p: V2, view: ViewRays) -> Bool {
        guard var mode = posed else { return false }
        if mode.session != nil { driveBoneSession(to: p, view: view); return true }
        switch mode.press {
        case .goal(let part, let pole, let from, let start):
            guard let pose = characterModelPose, pending != nil else { return true }
            let pivot = pose.position + pose.rotation(D3(from) * pose.scale)
            let delta = view.offset(from: start, to: p, pivot: pivot, constraint: .free, frame: .identity)
            let point = from + V3(pose.rotation.transposed(delta) / pose.scale)
            editCharacterControl(part, mode: .ik, target: pole ? nil : point, pole: pole ? point : nil)
            return true
        case .marquee(let start, _):
            mode.press = .marquee(start: start, end: p)
            poseMode = mode
            return true
        case .bone(_, let start):
            let d = p - start
            guard d.x * d.x + d.y * d.y >= 9 else { return true }
            let began = mode.ik.enabled ? beginIKDrag(at: start)
                : tool == .move || tool == .rotate || tool == .scale ? beginBoneSession(gizmoKind, at: start, dragging: true) : false
            if began { driveBoneSession(to: p, view: view) }
            else { mode.press = nil; poseMode = mode }
            return true
        case nil: return false
        }
    }

    func posePointerUp(_ p: V2, view: ViewRays, shift: Bool, command: Bool) -> Bool {
        guard var mode = posed else { return false }
        if let session = mode.session {
            if session.dragging {
                let d = p - session.anchor
                if d.x * d.x + d.y * d.y >= 9 { confirmBoneSession() } else { cancelBoneSession() }
            }
            return true
        }
        guard let press = mode.press else { return false }
        mode.press = nil
        poseMode = mode
        if case .goal(let part, _, _, _) = press {
            finishGesture(label: "Move \(part.label) control")
            return true
        }
        if case .bone(let name, _) = press, mode.bones.count > 1 { clickBone(name, mode: .replace) }
        if case .marquee(let start, _) = press {
            let select = SelectMode(shift: shift, command: command), d = p - start
            if abs(d.x) < 4 && abs(d.y) < 4 { if select == .replace { clickBone(nil, mode: .replace) } }
            else if let rig = presentedRig() { selectBones(rig.inside(start, p, project: view.project), mode: select) }
        }
        return true
    }

    /// Hover and keyboard sessions follow the pointer. Returns true when the overlay must redraw.
    func posePointerMoved(_ p: V2, view: ViewRays) -> Bool {
        guard var mode = posed else { return false }
        if let session = mode.session, !session.dragging { driveBoneSession(to: p, view: view); return true }
        let hover = presentedRig()?.hit(p, project: view.project)
        guard hover != mode.hover else { return false }
        mode.hover = hover
        poseMode = mode
        return true
    }

    // MARK: Keys

    /// Returns true when pose mode used the key. P enters and leaves pose mode on a rigged object.
    func poseKey(code: UInt16, text: String, shift: Bool, command: Bool, option: Bool, repeating: Bool,
                 cursor: V2, view: ViewRays) -> Bool {
        if code == 35, !command, !option, !repeating, !playing, poseMode != nil || canPose { togglePoseMode(); return true }
        guard let mode = posed else { return false }
        if mode.session != nil, !command {
            let key = code == 53 ? "\u{1b}" : code == 36 || code == 76 ? "\r" : code == 51 ? "\u{7f}" : text
            _ = boneSessionKey(key, shift: shift, view: view)
            return true
        }
        if command {
            switch code {
            case 8: copyPose(); return true
            case 9: pastePose(mirrored: shift); return true
            default: return false
            }
        }
        guard !repeating else { return [5, 15, 1, 34, 51, 117].contains(code) }
        switch code {
        case 53: if mode.bones.isEmpty { exitPoseMode() } else { clickBone(nil, mode: .replace) }
        case 5, 15, 1:
            let kind: TransformKind = code == 5 ? .move : code == 15 ? .rotate : .scale
            if option { resetPose(channels: [code == 5 ? .translation : code == 15 ? .rotation : .scale]); return true }
            // S flies the camera backwards when nothing is selected, as outside pose mode.
            if editedBones.isEmpty { return code != 1 }
            if !beginBoneSession(kind, at: cursor) { return code != 1 }
        case 34: if option { unkeyBones() } else { keyBones() }
        case 30: selectBoneParent(extend: shift)
        case 33: selectBoneChildren(extend: shift)
        case 46: selectBoneMirror(extend: shift)
        case 37: selectBoneChain()
        case 3: frameBones()
        case 51, 117: break
        default: return false
        }
        return true
    }
}
#endif
