#if os(macOS)
import Meridian
import SwiftUI

/// Clip layers of the edited stack, applied first to last.
struct PoseLayerPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let layers = editor.editedStack.layers ?? []
        Text(editor.poseStackTarget == .sequence ? "On \(editor.sequenceName)'s clock" : "On the world clock")
            .font(.system(size: 11)).foregroundStyle(Ink.muted)
        ForEach(layers.indices, id: \.self) { i in layer(i, layers[i], count: layers.count) }
        let clips = editor.modelClips + (editor.posedModel.flatMap { editor.game.model($0)?.animations } ?? []).filter { !editor.modelClips.contains($0) }
        Menu("Add layer") {
            ForEach(clips, id: \.self) { name in Button(name) { editor.addPoseLayer(name) } }
        }.fixedSize().controlSize(.small).disabled(clips.isEmpty)
    }

    @ViewBuilder private func layer(_ i: Int, _ layer: PoseLayer, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 2) {
                Text("\(i + 1)").font(.system(size: 10, weight: .bold)).foregroundStyle(Ink.gold).frame(width: 14)
                Menu(layer.clip) {
                    let names = editor.modelClips + (editor.posedModel.flatMap { editor.game.model($0)?.animations } ?? [])
                    ForEach(Array(Set(names)).sorted(), id: \.self) { name in Button(name) { editor.updatePoseLayer(i, "Layer clip") { $0.clip = name } } }
                }.menuStyle(.borderlessButton).fixedSize()
                Spacer()
                GlyphButton("chevron.up", "Apply earlier") { editor.movePoseLayer(i, by: -1) }.disabled(i == 0)
                GlyphButton("chevron.down", "Apply later") { editor.movePoseLayer(i, by: 1) }.disabled(i == count - 1)
                GlyphButton("trash", "Remove layer") { editor.removePoseLayer(i) }
            }
            Picker("Blend", selection: Binding(get: { layer.blend ?? .override }, set: { b in editor.updatePoseLayer(i, "Layer blend") { $0.blend = b == .override ? nil : b } })) {
                Text("Override").tag(PoseBlend.override)
                Text("Additive").tag(PoseBlend.additive)
            }.pickerStyle(.segmented).labelsHidden()
            HStack(spacing: 6) {
                Text("Weight").foregroundStyle(Ink.muted).frame(width: 60, alignment: .leading)
                let weight = layer.weight?.value(at: editor.stackTick) ?? 1
                Slider(value: Binding(get: { weight }, set: { editor.setLayerWeight(i, $0) }), in: 0...1) { changing in
                    if changing { editor.beginGesture() } else { editor.finishGesture() }
                }.controlSize(.small).accessibilityLabel("Layer weight")
                Text(String(format: "%.2f", weight)).font(.system(size: 11, design: .monospaced)).frame(width: 36)
                WeightKey(keyed: (layer.weight?.keys.count ?? 0) > 1, hint: "Key the weight at the playhead") { editor.setLayerWeight(i, weight, key: true) }
            }
            HStack(spacing: 6) {
                Text("Mask").foregroundStyle(Ink.muted).frame(width: 60, alignment: .leading)
                Text(layer.mask?.include?.map(PoseLane.short).joined(separator: ", ") ?? "Whole body").lineLimit(1).truncationMode(.tail)
                Spacer()
                Button("Selection") { editor.maskLayerToSelection(i) }.disabled(editor.editedBones.isEmpty)
                    .help("Play this layer only on the selected bones and below")
                if layer.mask != nil { GlyphButton("xmark", "Clear mask") { editor.updatePoseLayer(i, "Clear mask") { $0.mask = nil } } }
            }.controlSize(.small)
            HStack(spacing: 5) {
                field("Start", Double(layer.start ?? 0)) { v in editor.updatePoseLayer(i, "Layer start") { $0.start = v == 0 ? nil : Int(v.rounded()) } }
                field("Speed", Double(layer.speed ?? 1)) { v in editor.updatePoseLayer(i, "Layer speed") { $0.speed = v == 1 ? nil : Float(v) } }
                field("Offset s", Double(layer.offset ?? 0)) { v in editor.updatePoseLayer(i, "Layer offset") { $0.offset = v == 0 ? nil : Float(v) } }
            }
            Toggle("Loop", isOn: Binding(get: { layer.loop == true }, set: { on in editor.updatePoseLayer(i, "Layer loop") { $0.loop = on ? true : nil } }))
        }.padding(8).well()
    }

    private func field(_ title: String, _ value: Double, update: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10)).foregroundStyle(Ink.muted)
            NumberField(value: value, fieldLabel: title, update: update)
        }
    }
}

/// A small diamond that keys a weight or influence at the playhead.
struct WeightKey: View {
    let keyed: Bool
    let hint: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: keyed ? "diamond.fill" : "diamond").font(.system(size: 10)).foregroundStyle(keyed ? Ink.gold : Ink.muted)
                .frame(width: 18, height: 18).contentShape(Rectangle())
        }.buttonStyle(.plain).help(hint).accessibilityLabel(hint)
    }
}
#endif
