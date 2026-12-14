#if os(macOS)
import Meridian
import SwiftUI

/// A skinned actor's ragdoll: build it from the humanoid preset or from chosen
/// bones, blend between animation and simulation, set each bone's mode and the
/// drive's stiffness, and take it apart again.
struct RagdollPanel: View {
    @ObservedObject var editor: Editor
    let item: Entity
    /// Bones ticked for a skeleton the humanoid preset does not fit.
    @State private var chosen: Set<String>?

    var body: some View {
        if RagdollAuthoring.skinned(item, in: editor.game) {
            let ragdoll = editor.game.ragdolls[item.id]
            GroupPanel("Ragdoll", "figure.fall", expanded: ragdoll != nil) {
                if let ragdoll { built(ragdoll) } else { builder }
            }
        }
    }

    @ViewBuilder private var builder: some View {
        if let reason = RagdollAuthoring.refusal(item, in: editor.game) {
            Text(reason).font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        } else if let humanoid = RagdollAuthoring.humanoid(item, in: editor.game) {
            Text("The skeleton matches a person: \(humanoid.bones.count) bodies, capsules along the arms and legs, with hinged elbows and knees.")
                .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            Button("Build ragdoll") { editor.buildRagdoll(item.id, humanoid) }.controlSize(.small)
        } else {
            let suggested = RagdollAuthoring.suggestedBones(item, in: editor.game)
            let picked = chosen ?? Set(suggested)
            Text("Choose the bones that become bodies. Each is joined to the nearest chosen bone above it. A bone that runs to one chosen bone and is longer than it is wide becomes a capsule, any other a box.")
                .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(editor.game.model(item.mesh)?.jointNames ?? [], id: \.self) { bone in
                Toggle(bone, isOn: Binding(get: { picked.contains(bone) }, set: { on in
                    var next = picked
                    if on { next.insert(bone) } else { next.remove(bone) }
                    chosen = next
                }))
            }
            Button("Build ragdoll from \(picked.count) bones") {
                editor.buildRagdoll(item.id, RagdollAuthoring.custom(Array(picked), in: item, game: editor.game))
            }.disabled(picked.isEmpty).controlSize(.small)
        }
    }

    @ViewBuilder private func built(_ ragdoll: Ragdoll) -> some View {
        HStack {
            Button("Knock down") { editor.changeRagdoll(item.id) { $0.weight = 1 } }
                .help("Hand the whole body to the simulation. Press Play to watch it fall.")
            Button("Get up") { editor.changeRagdoll(item.id) { $0.weight = 0 } }
                .help("Return the body to its animation.")
            Spacer()
            GlyphButton("trash", "Remove the ragdoll's bodies and joints") { editor.removeRagdoll(item.id) }
        }.controlSize(.small)
        sliderRow("Simulated", ragdoll.weight) { v in editor.changeRagdoll(item.id) { $0.weight = v } }
            .help("0 shows the animation; 1 shows the simulation. In between the two are blended.")
        sliderRow("Drive power", ragdoll.power) { v in editor.changeRagdoll(item.id) { $0.power = v } }
            .help("How hard powered bones pull towards the clip's pose.")
        choice("Bones", value: RagdollAuthoring.modeTitle(ragdoll.mode),
               options: Ragdoll.Mode.allCases.map(RagdollAuthoring.modeTitle), optional: false) { title in
            guard let mode = Ragdoll.Mode.allCases.first(where: { RagdollAuthoring.modeTitle($0) == title }) else { return }
            editor.changeRagdoll(item.id) { $0.mode = mode }
        }.help("What moves each bone while the ragdoll is simulated, unless the bone says otherwise.")
        if ragdoll.drive.frequency != nil {
            number("Drive stiffness · Hz", ragdoll.drive.frequency ?? 5) { v in
                editor.changeRagdoll(item.id) { $0.drive.frequency = v }
            }.help("How quickly a powered bone returns to the clip's pose.")
            number("Drive damping ratio", ragdoll.drive.dampingRatio ?? 1) { v in
                editor.changeRagdoll(item.id) { $0.drive.dampingRatio = v }
            }
        } else {
            number("Drive stiffness · N·m/rad", ragdoll.drive.stiffness ?? 0) { v in editor.changeRagdoll(item.id) { $0.drive.stiffness = v } }
        }
        Toggle("Show bodies in the viewport", isOn: Binding(get: { editor.physicsTools.showColliders },
                                                            set: { editor.physicsTools.showColliders = $0 }))
        Text("\(ragdoll.bones.count) bodies").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.muted)
        ForEach(Array(ragdoll.bones.enumerated()), id: \.element.body) { index, bone in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(bone.joint).lineLimit(1)
                    Spacer()
                    if let link = bone.link {
                        GlyphButton("move.3d", "Show this bone's joint in the viewport", active: editor.physicsTools.joint == link) {
                            editor.physicsTools.joint = editor.physicsTools.joint == link ? nil : link
                        }
                    }
                }
                choice("Mode", value: RagdollAuthoring.modeTitle(bone.mode),
                       options: ([nil] + Ragdoll.Mode.allCases.map(Optional.some)).map(RagdollAuthoring.modeTitle), optional: false) { title in
                    let mode = Ragdoll.Mode.allCases.first { RagdollAuthoring.modeTitle($0) == title }
                    editor.changeRagdoll(item.id) { $0.bones[index].mode = mode }
                }
            }
        }
    }

    private func sliderRow(_ title: String, _ value: Double, update: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 7) {
            Text(title).lineLimit(1).frame(width: 74, alignment: .leading).foregroundStyle(Ink.muted)
            Slider(value: Binding(get: { value }, set: update), in: 0...1, step: 0.01) { changing in
                if changing { editor.beginGesture() } else { editor.finishGesture() }
            }.controlSize(.small).accessibilityLabel(title)
            Text(String(format: "%.2f", value)).font(.system(size: 11, design: .monospaced)).frame(width: 36)
        }
    }
}
#endif
