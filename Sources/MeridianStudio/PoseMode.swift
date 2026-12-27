#if os(macOS)
import Foundation
import Meridian

/// Where bone edits and inserted keys go.
enum PoseKeyTarget: Hashable {
    /// The entity's own stack on the world clock: its stored pose.
    case entity
    /// The open sequence's stack for the entity, on the sequence clock.
    case sequence
    /// An authored clip of the entity's model, on the clip's own clock.
    case clip(String)
}

enum IKPole: Hashable { case none, bend, entity(String) }
enum IKOutput: String, CaseIterable { case keys = "FK keys", constraint = "IK constraint" }

struct IKTool: Equatable {
    var enabled = false
    /// Bones in the chain, tip included.
    var chain = 2
    var pole = IKPole.bend
    var output = IKOutput.keys
}

/// What the pointer is doing in pose mode between down and up.
enum PosePress: Equatable {
    case goal(CharacterPart, pole: Bool, from: V3, start: V2)
    case marquee(start: V2, end: V2)
    /// Pressed on a bone; a drag past a few pixels starts the tool on it.
    case bone(String, start: V2)
}

/// Session state of pose mode. Nothing here is saved; bone edits go to the
/// scene through `Editor.edit` like every other change.
struct PoseMode: Equatable {
    var entity: String
    var target: PoseKeyTarget
    var bones = Set<String>()
    var active: String?
    var hover: String?
    var inFront = true
    var space = PoseSpace.local
    var ik = IKTool()
    var clipTick = 0
    var onion = false
    var clipboard: [String: JointOffset]?
    var session: BoneSession?
    var press: PosePress?
    var playing = false
}

extension Editor {
    /// The model key of an entity whose model has a skin.
    func rigModel(_ id: String) -> String? {
        guard let mesh = game.entities[id]?.mesh, (try? game.jointNames(model: mesh))?.isEmpty == false else { return nil }
        return mesh
    }

    var canPose: Bool { !playing && entity.map { rigModel($0.id) != nil } == true }

    /// Pose mode, or nil once its entity left the scene, lost its rig or Play began.
    var posed: PoseMode? {
        guard var mode = poseMode, !playing, rigModel(mode.entity) != nil else { return nil }
        if let controls = poseStack(mode.target, of: mode.entity)?.controlRig {
            mode.bones = mode.bones.filter { controls.group(containing: $0)?.canPick != false }
            if let name = mode.active, !mode.bones.contains(name) { mode.active = mode.bones.sorted().first }
            if let name = mode.hover, controls.group(containing: name)?.canPick == false { mode.hover = nil }
        }
        return mode
    }

    var posedModel: String? { posed.flatMap { rigModel($0.entity) } }

    func enterPoseMode() {
        guard canPose, let item = entity else { return }
        focusViewport()
        finishGesture()
        if tool == .sculpt { tool = .move }
        let target: PoseKeyTarget = showingTimeline && timeline.loop == nil && sequence != nil ? .sequence : .entity
        poseMode = PoseMode(entity: item.id, target: target)
    }

    func exitPoseMode() {
        cancelBoneSession()
        poseMode = nil
        posePreview = nil
        focusViewport()
    }

    func togglePoseMode() { if poseMode != nil { exitPoseMode() } else { enterPoseMode() } }

    func setPoseTarget(_ target: PoseKeyTarget) {
        guard var mode = poseMode, mode.target != target else { return }
        cancelBoneSession()
        if case .clip(let name) = target {
            guard let clip = game.poseClips[name] else { return }
            mode.clipTick = min(mode.clipTick, Int(clip.duration))
        }
        mode.target = target
        mode.playing = false
        poseMode = mode
        timeline.selection = []
        timeline.rows = []
    }

    /// The tick keys land on for the current target.
    var poseTick: Double {
        switch poseMode?.target {
        case .clip(let name): min(Double(poseMode?.clipTick ?? 0), game.poseClips[name]?.duration ?? 0)
        case .sequence: Double(max(0, min(sequence?.duration ?? 0, sequenceTick)))
        default: Double(game.tick)
        }
    }

    /// The clip the timeline shows instead of the sequence while one is being edited.
    var poseTimelineClip: String? {
        guard let mode = posed, timeline.loop == nil, case .clip(let name) = mode.target, game.poseClips[name] != nil else { return nil }
        return name
    }

    /// Every joint of the posed entity as the viewport shows it.
    func presentedRig() -> BoneRig? {
        guard let mode = posed, let joints = try? presented.game.joints(of: mode.entity), !joints.isEmpty else { return nil }
        var rig = BoneRig(joints)
        rig.groups = activeControls
        return rig
    }

    /// The posed entity's world orientation: the axes of model space.
    var poseModelFrame: Mat3 {
        guard let mode = posed, let item = presented.game.worldEntity(mode.entity) else { return .identity }
        return Mat3(pitch: item.pitch ?? 0, yaw: item.yaw, roll: item.roll ?? 0)
    }

    // MARK: Bone selection

    func selectBones(_ names: [String], mode select: SelectMode, active: String? = nil) {
        guard var mode = poseMode else { return }
        let controls = activeControls
        let names = names.filter { controls?.group(containing: $0)?.canPick != false }
        let chosen = Set(names)
        switch select {
        case .replace: mode.bones = chosen
        case .extend: mode.bones.formUnion(chosen)
        case .toggle: mode.bones.subtract(chosen)
        }
        if let active, mode.bones.contains(active) { mode.active = active }
        else if mode.active.map({ !mode.bones.contains($0) }) ?? true {
            mode.active = names.last(where: mode.bones.contains) ?? mode.bones.sorted().first
        }
        poseMode = mode
    }

    /// Click a bone: replace, Shift adds or makes active (or drops the active one), Command toggles.
    func clickBone(_ name: String?, mode select: SelectMode) {
        guard var mode = poseMode else { return }
        if let name, activeControls?.group(containing: name)?.canPick == false { return }
        guard let name else { if select == .replace { mode.bones = []; mode.active = nil; poseMode = mode }; return }
        switch select {
        case .replace: mode.bones = [name]; mode.active = name
        case .extend:
            if mode.active == name { mode.bones.remove(name); mode.active = mode.bones.sorted().first }
            else { mode.bones.insert(name); mode.active = name }
        case .toggle:
            if mode.bones.remove(name) == nil { mode.bones.insert(name); mode.active = mode.active ?? name }
            else if mode.active == name { mode.active = mode.bones.sorted().first }
        }
        poseMode = mode
    }

    func selectAllBones() {
        guard let rig = presentedRig() else { return }
        selectBones(rig.names, mode: .replace, active: poseMode?.active ?? rig.names.first)
    }

    func selectBoneChildren(extend: Bool, recursive: Bool = false) {
        guard let rig = presentedRig(), let mode = posed else { return }
        let picked = mode.bones.sorted().flatMap { recursive ? rig.descendants(of: $0) : rig[$0]?.children ?? [] }
        guard !picked.isEmpty else { return }
        selectBones(picked, mode: extend ? .extend : .replace, active: picked.first)
    }

    func selectBoneParent(extend: Bool) {
        guard let rig = presentedRig(), let mode = posed else { return }
        let picked = mode.bones.sorted().compactMap { rig[$0]?.parent }
        guard !picked.isEmpty else { return }
        selectBones(picked, mode: extend ? .extend : .replace, active: mode.active.flatMap { rig[$0]?.parent } ?? picked.first)
    }

    /// The bones on the other side, by the core's left and right naming rules.
    func selectBoneMirror(extend: Bool) {
        guard let mode = posed, !mode.bones.isEmpty else { return }
        let names = mode.bones.sorted().map { mirrorBone($0) }
        selectBones(names, mode: extend ? .extend : .replace, active: mode.active.map(mirrorBone))
    }

    /// The active bone and the ancestors the IK tool would move.
    func selectBoneChain() {
        guard let rig = presentedRig(), let mode = posed, let tip = mode.active else { return }
        selectBones(rig.chain(to: tip, length: max(2, mode.ik.chain)), mode: .replace, active: tip)
    }

    func mirrorBone(_ name: String) -> String {
        guard let model = posedModel, let swapped = try? game.mirroredPose([name: JointOffset()], model: model) else { return name }
        return swapped.keys.first { $0 != name } ?? name
    }

    /// Frame the selected bones, or the whole rig.
    func frameBones() {
        guard let rig = presentedRig(), let mode = posed else { return }
        let names = mode.bones.isEmpty ? rig.names : mode.bones.sorted()
        let points = names.compactMap { rig[$0] }.flatMap { [$0.head, $0.tail] }
        guard let first = points.first else { return }
        let low = points.reduce(first) { pointwiseMin($0, $1) }, high = points.reduce(first) { pointwiseMax($0, $1) }
        let center = (low + high) / 2, radius = max(0.15, Float(((high - low) * (high - low)).sum().squareRoot() / 2))
        var camera = game.camera
        if camera.isOrthographic { camera.orthographicHeight = max(0.5, radius * 2.8) }
        camera.position = center - D3(camera.forward * max(0.5, radius * 1.4 / sinf(camera.fovY * 0.5)))
        navigate(camera)
    }
}
#endif
