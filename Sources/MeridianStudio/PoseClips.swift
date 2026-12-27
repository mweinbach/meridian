#if os(macOS)
import AppKit
import Meridian
import UniformTypeIdentifiers

/// Authored clips of the posed model: the editor side of the clip panel.
extension Editor {
    /// Authored clips that play on the posed model.
    var modelClips: [String] {
        guard let model = posedModel else { return [] }
        return game.poseClips.filter { $0.value.model == model }.keys.sorted()
    }

    /// The model's imported glTF clips, which convert to authored ones.
    var importedClips: [String] {
        guard let model = posedModel else { return [] }
        let authored = Set(game.poseClips.keys)
        return (game.model(model)?.animations ?? []).filter { !authored.contains($0) }
    }

    var editedClip: String? { if case .clip(let name) = posed?.target { name } else { nil } }

    func freeClipName(_ base: String) -> String {
        let taken = Set(game.poseClips.keys).union(posedModel.flatMap { game.model($0)?.animations } ?? [])
        if !taken.contains(base) { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0) }!
    }

    /// Run a clip change as one undo step and show the clip it leaves.
    private func clipEdit(_ label: String, open name: String? = nil, _ change: (Game) throws -> Void) {
        guard posed != nil else { return }
        edit(label) { game in try change(game) }
        if let name, game.poseClips[name] != nil { setPoseTarget(.clip(name)) }
    }

    func newPoseClip() {
        guard let model = posedModel else { return }
        let name = freeClipName("Clip")
        clipEdit("New clip \(name)", open: name) { try $0.setPoseClip(PoseClip(model: model, duration: 60, loop: true), named: name) }
    }

    func duplicatePoseClip(_ source: String) {
        guard let clip = game.poseClips[source] else { return }
        let name = freeClipName(source + " copy")
        clipEdit("Duplicate \(source)", open: name) { try $0.setPoseClip(clip, named: name) }
    }

    /// Rename a clip and every layer that plays it.
    func renamePoseClip(_ old: String, to new: String) {
        let new = new.trimmingCharacters(in: .whitespaces)
        guard let clip = game.poseClips[old], !new.isEmpty, new != old else { return }
        guard freeClipName(new) == new else { message = "A clip named \(new) already exists."; return }
        let wasOpen = editedClip == old
        clipEdit("Rename \(old)", open: wasOpen ? new : nil) { game in
            try game.setPoseClip(clip, named: new)
            func moved(_ stack: PoseStack?) -> PoseStack? {
                guard var stack, stack.layers?.contains(where: { $0.clip == old }) == true else { return nil }
                stack.layers = stack.layers?.map { var l = $0; if l.clip == old { l.clip = new }; return l }
                return stack
            }
            for id in game.entities.keys.sorted() { if let s = moved(game.entities[id]?.poseStack) { try game.setPoseStack(s, on: id) } }
            for name in game.cutscenes.keys.sorted() {
                for (id, stack) in (game.cutscenes[name]?.poses ?? [:]).sorted(by: { $0.key < $1.key }) {
                    if let s = moved(stack) { try game.setPoseStack(s, on: id, in: name) }
                }
            }
            try game.setPoseClip(nil, named: old)
        }
    }

    func deletePoseClip(_ name: String) {
        guard game.poseClips[name] != nil else { return }
        if editedClip == name { setPoseTarget(.entity) }
        clipEdit("Delete clip \(name)") { try $0.setPoseClip(nil, named: name) }
    }

    func updatePoseClip(_ name: String, _ label: String, _ change: (inout PoseClip) throws -> Void) {
        guard var clip = game.poseClips[name] else { return }
        do { try change(&clip) } catch { report(error); return }
        guard clip != game.poseClips[name] else { return }
        clipEdit(label) { try $0.setPoseClip(clip, named: name) }
        if editedClip == name, var mode = poseMode { mode.clipTick = min(mode.clipTick, Int(clip.duration)); poseMode = mode }
    }

    /// Length in ticks; keys past the end are dropped.
    func setClipLength(_ name: String, ticks: Double) {
        let ticks = max(1, ticks.rounded())
        updatePoseClip(name, "Length of \(name)") { clip in
            clip = ticks < clip.duration ? try clip.trimmed(from: 0, through: ticks) : clip
            clip.duration = ticks
        }
    }

    func setClipRootMotion(_ name: String, joint: String?, mode: PoseRootMotion.Mode = .inPlace) {
        updatePoseClip(name, "Root motion of \(name)") { clip in
            clip.rootMotion = joint.map { PoseRootMotion(joint: $0, mode: mode) }
            // Root motion reads the joint's travel, so it needs location curves; start them at rest.
            guard let joint, !clip.joints.contains(where: { $0.joint == joint && $0.translation != nil }) else { return }
            let still = (0..<3).map { _ in Curve(keys: [CurveKey(tick: 0, value: 0)]) }
            if let i = clip.joints.firstIndex(where: { $0.joint == joint }) { clip.joints[i].translation = still }
            else { clip.joints.append(JointCurves(joint: joint, translation: still)) }
        }
    }

    func convertImportedClip(_ source: String) {
        guard let model = posedModel else { return }
        let name = freeClipName(source + " edit")
        clipEdit("Convert \(source)", open: name) { _ = try $0.convertClip(source, model: model, as: name) }
    }

    func mirrorPoseClip(_ source: String) {
        let name = freeClipName(source + " mirrored")
        clipEdit("Mirror \(source)", open: name) { _ = try $0.mirrorClip(source, as: name) }
    }

    var poseBakeEnd: Int { poseStackTarget == .sequence ? sequence?.duration ?? 0 : game.tick }

    func bakePoseConstraints(from start: Int = 0, through end: Int? = nil, name: String? = nil,
                             joints: [String]? = nil, replace: Bool = false) {
        guard let mode = posed else { return }
        let shot = poseStackTarget == .sequence ? sequenceName : nil
        edit("Bake constraints of \(mode.entity)") { game in
            _ = try game.bakePose(of: mode.entity, sequence: shot, from: start, through: end,
                                  name: name, joints: joints, replace: replace)
        }
    }

    func removePoseBake(named name: String? = nil) {
        editPoseStack("Remove baked keys") { stack in
            let index = try stack.bakeIndex(named: name)
            stack.bakes.remove(at: index)
        }
    }

    func mutePoseBake(_ name: String, muted: Bool) {
        editPoseStack(muted ? "Mute take" : "Unmute take") { stack in
            let index = try stack.bakeIndex(named: name)
            stack.bakes[index].muted = muted ? true : nil
        }
    }

    func selectPoseBake(_ bake: PoseBake) {
        guard let mode = posed else { return }
        setPoseTarget(poseStackTarget)
        selectBones(bake.joints.map(\.joint), mode: .replace)
        guard poseStackTarget == .sequence else { return }
        setPlayhead(bake.from)
        guard let doc = timelineDocument else { return }
        let paths = Set(Cutscene.tracks(of: PoseStack(bake: bake), on: mode.entity).map(\.path))
        var selection = Set<KeyRef>()
        for lane in doc.lanes {
            guard let track = lane.track, track.target == .entity(mode.entity), paths.contains(track.path) else { continue }
            for tick in doc.ticks(in: lane) { selection.insert(KeyRef(lane: lane, tick: tick)) }
        }
        timeline.selection = selection
    }

    func animatedGLB() throws -> Data {
        guard let model = posedModel else { throw KeyEditError("Enter pose mode on a rigged object first") }
        return try game.exportAnimatedModel(model, assetRoot: root)
    }

    func exportAnimatedGLB() {
        guard let model = posedModel else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "glb") ?? .data]
        panel.nameFieldStringValue = model.replacingOccurrences(of: "/", with: "-") + ".glb"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try animatedGLB().write(to: url) } catch { report(error) }
    }
}
#endif
