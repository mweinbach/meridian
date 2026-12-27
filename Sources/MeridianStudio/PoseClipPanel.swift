#if os(macOS)
import Meridian
import SwiftUI

/// Authored clips of the posed model: pick one to edit on the timeline,
/// change its settings, run the core's clip tools, export.
struct PoseClipPanel: View {
    @ObservedObject var editor: Editor
    @State private var trim = (from: 0.0, through: 60.0)
    @State private var factor = 1.0
    @State private var blend = 6.0

    var body: some View {
        let clips = editor.modelClips, open = editor.editedClip
        if clips.isEmpty { Text("No authored clips for this model yet.").foregroundStyle(Ink.muted).font(.system(size: 11)) }
        VStack(spacing: 1) {
            ForEach(clips, id: \.self) { name in
                let clip = editor.game.poseClips[name]!
                HStack(spacing: 6) {
                    Image(systemName: "film").foregroundStyle(name == open ? Ink.gold : Ink.muted)
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("\(Int(clip.duration))t\(clip.loops ? " ⟲" : "")").font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted)
                }.padding(.horizontal, 7).frame(height: 24)
                    .background(name == open ? Ink.mint.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
                    .onTapGesture { editor.setPoseTarget(name == open ? .entity : .clip(name)) }
                    .help(name == open ? "Stop editing \(name)" : "Edit \(name) on the timeline")
            }
        }
        HStack(spacing: 6) {
            Button("New", action: editor.newPoseClip)
            Menu("Convert") {
                ForEach(editor.importedClips, id: \.self) { name in Button(name) { editor.convertImportedClip(name) } }
            }.fixedSize().disabled(editor.importedClips.isEmpty).help("Sample an imported glTF clip into an editable authored clip")
            Spacer()
            Button("Export GLB…", action: editor.exportAnimatedGLB).help("Write the model with its authored clips as glTF animations")
        }.controlSize(.small)
        BVHImportButton(editor: editor)
        if let name = open, let clip = editor.game.poseClips[name] {
            if let actor = editor.posed?.entity {
                FaceClipPanel(editor: editor, actor: actor, name: name).id([actor, name])
            }
            settings(name, clip)
        }
    }

    @ViewBuilder private func settings(_ name: String, _ clip: PoseClip) -> some View {
        Divider().padding(.vertical, 2)
        HStack(spacing: 6) {
            Text("Name").foregroundStyle(Ink.muted).frame(width: 60, alignment: .leading)
            Entry(value: name, numeric: false, fieldLabel: "Clip name") { editor.renamePoseClip(name, to: $0) }
                .padding(.horizontal, 7).frame(height: 25).well()
        }
        number("Length · ticks", clip.duration) { editor.setClipLength(name, ticks: $0) }
        Toggle("Loop", isOn: Binding(get: { clip.loops }, set: { on in editor.updatePoseClip(name, "Loop \(name)") { $0.loops = on } }))
        let joints = (try? editor.game.jointNames(model: clip.model)) ?? []
        choice("Root", value: clip.rootMotion?.joint, options: joints, fallback: "No root motion") {
            editor.setClipRootMotion(name, joint: $0, mode: clip.rootMotion?.mode ?? .inPlace)
        }.help("The joint whose travel becomes root motion")
        if let root = clip.rootMotion {
            Picker("Motion", selection: Binding(get: { root.mode }, set: { editor.setClipRootMotion(name, joint: root.joint, mode: $0) })) {
                Text("In place").tag(PoseRootMotion.Mode.inPlace)
                Text("Accumulate").tag(PoseRootMotion.Mode.accumulate)
            }.pickerStyle(.segmented).labelsHidden()
        }
        HStack(spacing: 5) {
            Button("Trim") { editor.updatePoseClip(name, "Trim \(name)") { $0 = try $0.trimmed(from: trim.from, through: trim.through) } }
                .frame(width: 66, alignment: .leading)
            NumberField(value: trim.from, fieldLabel: "Trim from") { trim.from = $0 }
            NumberField(value: trim.through, fieldLabel: "Trim through") { trim.through = $0 }
        }.help("Keep ticks from…through and move them to the start")
        HStack(spacing: 5) {
            Button("Retime") { editor.updatePoseClip(name, "Retime \(name)") { $0 = try $0.retimed(by: factor) } }.frame(width: 66, alignment: .leading)
            NumberField(value: factor, fieldLabel: "Retime factor") { factor = $0 }
        }.help("Stretch the clip by a factor: 2 plays half as fast")
        HStack(spacing: 5) {
            Button("Loop-match") { editor.updatePoseClip(name, "Loop-match \(name)") { $0 = try $0.loopMatched(blend: blend) } }
                .frame(width: 66, alignment: .leading)
            NumberField(value: blend, fieldLabel: "Loop blend ticks") { blend = $0 }
        }.help("Make the last frame meet the first, blending over this many ticks")
        HStack(spacing: 6) {
            Button("Duplicate") { editor.duplicatePoseClip(name) }
            Button("Mirror") { editor.mirrorPoseClip(name) }.help("Store a left/right mirror as a new clip")
            Spacer()
            Button(role: .destructive) { editor.deletePoseClip(name) } label: { Text("Delete") }
        }.controlSize(.small)
    }
}
#endif
