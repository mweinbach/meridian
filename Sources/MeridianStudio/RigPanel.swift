#if os(macOS)
import Meridian
import SwiftUI

/// The inspector group of an object that draws a bound shape: its binding,
/// the way into weight paint, and its shape keys.
struct RigPanel: View {
    @ObservedObject var editor: Editor
    let item: Entity
    let binding: SkinBinding

    var body: some View {
        GroupPanel("Rig", "figure.stand") {
            Text("\(binding.shape) on \(binding.skeleton) · \(editor.weightJoints(item.mesh).count) joints · \(binding.vertices) cage vertices")
                .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button("Paint weights") { editor.enterWeightPaint() }.help("Show and paint this object's joint weights")
                Menu("Automatic") {
                    ForEach(AutoWeights.Method.allCases, id: \.self) { method in
                        Button(method == .heat ? "Bone heat" : "Distance") { editor.autoWeights(method, binding: item.mesh) }
                    }
                }.help("Replace the weights with automatic ones").fixedSize()
                Spacer()
            }.controlSize(.small)
            choice("Skinning", value: (binding.skinning ?? .linear) == .linear ? "Linear" : "Dual quaternion",
                   options: ["Linear", "Dual quaternion"], optional: false) { picked in
                var next = binding
                next.skinning = picked == "Linear" ? nil : .dualQuaternion
                editor.edit("Set skinning") { try $0.setBinding(next, named: item.mesh) }
            }
        }
        GroupPanel("Shape keys", "slider.horizontal.3") { ShapeKeyList(editor: editor, item: item, keys: binding.keys ?? []) }
    }
}

/// One slider per shape key, with the timeline's keying diamond while it is open.
struct ShapeKeyList: View {
    @ObservedObject var editor: Editor
    let item: Entity
    let keys: [ShapeKey]

    var body: some View {
        let sources = editor.shapeKeySources(for: item.mesh)
        if keys.isEmpty {
            Text("No shape keys. Add one from a shape with the same cage, or with the shapeKey operation.")
                .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(Array(keys.enumerated()), id: \.element.name) { index, key in row(key, index: index) }
        Menu("Add from shape") {
            ForEach(sources, id: \.self) { shape in Button(shape) { editor.addShapeKey(from: shape, to: item.mesh) } }
        }.controlSize(.small).fixedSize().disabled(sources.isEmpty)
            .help(sources.isEmpty ? "No other shape has this cage's topology" : "Make a key from another shape's cage")
    }

    private func row(_ key: ShapeKey, index: Int) -> some View {
        let value = editor.shapeKeyValue(key, on: item), path = AnimationRegistry.shapeKeyPath(key.name)
        return HStack(spacing: 6) {
            if editor.keyingActive {
                Button { editor.toggleShapeKeyKey(key.name, on: item.id) } label: {
                    KeyframeButton(editor: editor, target: .entity(item.id), path: path).allowsHitTesting(false)
                }.buttonStyle(.plain)
            }
            Text(key.name).lineLimit(1).truncationMode(.middle).frame(width: 70, alignment: .leading)
                .foregroundStyle(item.shapeKeys?[key.name] == nil ? Ink.muted : Ink.text)
            Slider(value: Binding(get: { value }, set: { editor.setShapeKeyValue(key.name, $0, on: item.id) }), in: key.range) { changing in
                if changing { editor.beginGesture() } else { editor.finishGesture() }
            }.controlSize(.small).accessibilityLabel(key.name)
            NumberField(value: Double(value), fieldLabel: key.name) { editor.setShapeKeyValue(key.name, Float($0), on: item.id) }.frame(width: 52)
        }.contextMenu {
            Button("Reset to resting value") { editor.clearShapeKeyValue(key.name, on: item.id) }.disabled(item.shapeKeys?[key.name] == nil)
            Button("Mirror across X") { editor.mirrorShapeKey(key.name, in: item.mesh) }
            Button("Move up") { editor.moveShapeKey(key.name, by: -1, in: item.mesh) }.disabled(index == 0)
            Button("Move down") { editor.moveShapeKey(key.name, by: 1, in: item.mesh) }.disabled(index == keys.count - 1)
            Divider()
            Button("Remove") { editor.removeShapeKey(key.name, from: item.mesh) }
        }
    }
}
#endif
