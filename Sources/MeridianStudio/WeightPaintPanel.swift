#if os(macOS)
import Meridian
import SwiftUI

/// The right column in weight paint: the brush, the joint it paints, numeric
/// entry for picked vertices and whole-mesh clean-up.
struct WeightPaintPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let mode = editor.weightPainting
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "paintbrush.pointed").foregroundStyle(Ink.mint)
                Text(mode?.entity ?? "").font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Done") { editor.leaveWeightPaint() }.controlSize(.small)
            }.padding(.horizontal, 12).frame(height: 42)
            if let mode {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        GroupPanel("Brush", "paintbrush") { brush(mode) }
                        GroupPanel("Joint", "line.diagonal") { joints(mode) }
                        if !mode.selected.isEmpty { GroupPanel("Picked vertices", "smallcircle.filled.circle") { picked(mode) } }
                        GroupPanel("Clean up", "wand.and.stars") { cleanUp(mode) }
                    }.padding(.bottom, 14)
                }
            }
        }
    }

    private func change(_ update: (inout WeightPaint) -> Void) {
        guard var mode = editor.weightPaint else { return }
        update(&mode)
        editor.weightPaint = mode
    }

    private func slider(_ title: String, _ value: Float, _ range: ClosedRange<Float>, update: @escaping (Float) -> Void) -> some View {
        HStack(spacing: 7) {
            Text(title).lineLimit(1).frame(width: 66, alignment: .leading).foregroundStyle(Ink.muted)
            Slider(value: Binding(get: { value }, set: update), in: range).controlSize(.small).accessibilityLabel(title)
            NumberField(value: Double(value), fieldLabel: title) { update(min(max(Float($0), range.lowerBound), range.upperBound)) }
                .frame(width: NumberField.sliderWidth(for: Double(value), min: 56))
        }
    }

    @ViewBuilder private func brush(_ mode: WeightPaint) -> some View {
        Picker("Mode", selection: Binding(get: { mode.mode }, set: { picked in change { $0.mode = picked } })) {
            ForEach(WeightPaint.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
        if mode.mode == .select {
            Text("Click a vertex to pick it; Shift adds or removes. Picked vertices take numbers below and scope the clean-up buttons.")
                .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        } else {
            slider("Radius · m", mode.radius, 0.005...2) { v in change { $0.radius = v } }
            slider(mode.mode == .replace ? "Weight" : "Strength", mode.strength, 0...1) { v in change { $0.strength = v } }
            choice("Falloff", value: mode.falloff, options: WeightEdit.falloffs, optional: false) { picked in
                change { $0.falloff = picked ?? "smooth" }
            }
            Toggle("Mirror across X", isOn: Binding(get: { mode.mirror }, set: { on in change { $0.mirror = on } }))
                .toggleStyle(.checkbox).controlSize(.small)
                .help("Repeat each dab on the other side, on the joint's left/right counterpart")
        }
    }

    @ViewBuilder private func joints(_ mode: WeightPaint) -> some View {
        ForEach(editor.weightJoints(mode.binding), id: \.self) { joint in
            Button { change { $0.joint = joint } } label: {
                HStack {
                    Text(joint).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }.padding(.horizontal, 8).frame(height: 22)
                    .background(joint == mode.joint ? Ink.mint.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(joint == mode.joint ? .isSelected : [])
        }
    }

    @ViewBuilder private func picked(_ mode: WeightPaint) -> some View {
        let rows = editor.pickedWeights
        Text("\(mode.selected.count) \(mode.selected.count == 1 ? "vertex" : "vertices") · mean weight per joint")
            .font(.system(size: 11)).foregroundStyle(Ink.muted)
        let listed = rows.contains(where: { $0.joint == mode.joint }) ? rows : rows + [(joint: mode.joint, weight: Float(0))]
        ForEach(listed, id: \.joint) { row in
            number(row.joint, Double(row.weight)) { editor.setPickedWeight(Float($0), joint: row.joint) }
        }
        Button("Clear picks") { change { $0.selected = [] } }.controlSize(.small)
    }

    @ViewBuilder private func cleanUp(_ mode: WeightPaint) -> some View {
        Text(mode.selected.isEmpty ? "Applies to every vertex." : "Applies to the picked vertices.")
            .font(.system(size: 11)).foregroundStyle(Ink.muted)
        HStack(spacing: 6) {
            Button("Normalize") { editor.applyWeightEdits([WeightEdit(kind: "normalize")], label: "Normalize weights") }
            Button("Smooth") { editor.applyWeightEdits([WeightEdit(kind: "smooth", amount: 0.5, count: 1)], label: "Smooth weights") }
            Button("Prune") { editor.applyWeightEdits([WeightEdit(kind: "prune", amount: 0.01)], label: "Prune weights") }
                .help("Drop influences below 0.01")
        }.controlSize(.small)
        HStack(spacing: 6) {
            Button("Mirror +X → −X") { editor.applyWeightEdits([WeightEdit(kind: "mirror", axis: "x", side: "positive")], label: "Mirror weights") }
            Button("−X → +X") { editor.applyWeightEdits([WeightEdit(kind: "mirror", axis: "x", side: "negative")], label: "Mirror weights") }
        }.controlSize(.small).help("Copy one side's weights to the other, swapping left and right joints")
    }
}
#endif
