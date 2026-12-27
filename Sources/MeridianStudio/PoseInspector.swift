#if os(macOS)
import Meridian
import SwiftUI

/// The right column in pose mode: where keys go, the active bone, and the
/// clip, layer and constraint panels.
struct PoseInspector: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let mode = editor.posed
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "figure.stand").foregroundStyle(Ink.mint)
                Text(mode?.entity ?? "").font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                GlyphButton("doc.on.doc", "Copy pose  ⌘C", action: editor.copyPose)
                GlyphButton("doc.on.clipboard", "Paste pose  ⌘V") { editor.pastePose() }.disabled(mode?.clipboard == nil)
                GlyphButton("arrow.left.and.right.square", "Paste mirrored  ⇧⌘V") { editor.pastePose(mirrored: true) }
                    .disabled(mode?.clipboard == nil)
            }.padding(.horizontal, 12).frame(height: 42)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    GroupPanel("Keys", "key") { keys(mode) }
                    if let mode, editor.poseTimelineClip == nil {
                        GroupPanel("Character controls", "figure.stand") { CharacterPicker(editor: editor, actor: mode.entity) }
                    }
                    if let name = mode?.active, let bone = editor.presentedRig()?[name],
                       editor.activeControls?.group(containing: name)?.sample(at: editor.stackTick)?.mode != .ik {
                        GroupPanel("Bone", "line.diagonal") { boneFields(bone.info) }.id("bone:\(name)")
                    }
                    GroupPanel("Clips", "film") { PoseClipPanel(editor: editor) }
                    GroupPanel("Layers", "square.3.layers.3d") { PoseLayerPanel(editor: editor) }
                    GroupPanel("Constraints", "link") { PoseConstraintPanel(editor: editor) }
                }.padding(.bottom, 14)
            }.id(mode.map { "\($0.entity)·\(targetTitle($0.target))" } ?? "none")
        }
    }

    private func targetTitle(_ target: PoseKeyTarget) -> String {
        switch target {
        case .entity: "Stored pose"
        case .sequence: "Sequence \(editor.sequenceName)"
        case .clip(let name): "Clip \(name)"
        }
    }

    @ViewBuilder private func keys(_ mode: PoseMode?) -> some View {
        let targets: [PoseKeyTarget] = [.entity] + (editor.sequence != nil ? [.sequence] : []) + editor.modelClips.map { .clip($0) }
        choice("Key into", value: mode.map { targetTitle($0.target) }, options: targets.map(targetTitle), optional: false) { title in
            if let target = targets.first(where: { targetTitle($0) == title }) { editor.setPoseTarget(target) }
        }.help("Stored pose: the entity's own keys under every sequence. Sequence: the open sequence's keys. Clip: an authored clip.")
        if case .clip(let name) = mode?.target, let clip = editor.game.poseClips[name] {
            HStack(spacing: 6) {
                GlyphButton(mode?.playing == true ? "pause.fill" : "play.fill", "Play the clip in the viewport", action: editor.togglePosePlayback)
                Slider(value: Binding(get: { Double(mode?.clipTick ?? 0) }, set: { editor.setClipTick(Int($0.rounded())) }),
                       in: 0...max(1, clip.duration)).controlSize(.small).accessibilityLabel("Clip time")
                Text("\(mode?.clipTick ?? 0)").font(.system(size: 11, design: .monospaced)).frame(width: 40, height: 22).well()
            }
        }
        HStack(spacing: 6) {
            Button("Key  I") { editor.keyBones() }.help("Key the selected bones' pose with the keying set")
            Button("Unkey") { editor.unkeyBones() }.help("Remove the selected bones' keys at the playhead  ⌥I")
            Spacer()
            Toggle("Auto-key", isOn: Binding(get: { editor.timeline.autoKey }, set: { editor.timeline.autoKey = $0 }))
                .toggleStyle(.checkbox).controlSize(.small)
        }.controlSize(.small).disabled(editor.editedBones.isEmpty)
        HStack(spacing: 6) {
            Button("Rest selection") { editor.resetPose() }.help("Clear rotation, location and scale of the selected bones  ⌥G ⌥R ⌥S")
                .disabled(editor.editedBones.isEmpty)
            Button("Rest all") { editor.resetPose(all: true) }.help("Put every bone back at rest")
        }.controlSize(.small)
    }

    @ViewBuilder private func boneFields(_ info: JointInfo) -> some View {
        HStack {
            Text(info.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            Spacer()
            if let parent = info.parent {
                Button(PoseLane.short(parent)) { editor.clickBone(parent, mode: .replace) }
                    .buttonStyle(.plain).foregroundStyle(Ink.mint).help("Select the parent bone")
            }
        }
        Text("Pose · offset from rest").font(.system(size: 11)).foregroundStyle(Ink.muted)
        triple("Rotation °", info.offset.rotation.map { $0 * 180 / .pi }, ["Y", "P", "R"]) { i, v in
            var r = info.offset.rotation; r[i] = v * .pi / 180
            editor.setBoneOffset(info.name, .rotation, r)
        }
        triple("Location", info.offset.translation, ["X", "Y", "Z"]) { i, v in
            var t = info.offset.translation; t[i] = v
            editor.setBoneOffset(info.name, .translation, t)
        }
        triple("Scale", info.offset.scale, ["X", "Y", "Z"]) { i, v in
            var s = info.offset.scale; s[i] = v
            editor.setBoneOffset(info.name, .scale, s)
        }
        Text("Rest · parent space").font(.system(size: 11)).foregroundStyle(Ink.muted).padding(.top, 4)
        readout("Location", info.rest.translation)
        readout("Rotation °", info.rest.rotation.map { $0 * 180 / .pi })
        readout("Scale", info.rest.scale)
        Text("Current · model space").font(.system(size: 11)).foregroundStyle(Ink.muted).padding(.top, 4)
        readout("Location", info.model.translation)
        readout("Rotation °", info.model.rotation.map { $0 * 180 / .pi })
    }

    private func triple(_ title: String, _ values: [Double], _ labels: [String], change: @escaping (Int, Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(Ink.muted)
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    NumberField(value: (values[i] * 1e4).rounded() / 1e4 + 0, axis: i, labels: labels, fieldLabel: title) { change(i, $0) }
                }
            }
        }
    }

    private func readout(_ title: String, _ values: [Double]) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
            Text(values.map { String(format: "%.3f", $0) }.joined(separator: "  ")).font(.system(size: 11, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.8).textSelection(.enabled)
        }.font(.system(size: 11))
    }
}
#endif
