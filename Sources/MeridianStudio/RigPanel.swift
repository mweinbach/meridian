#if os(macOS)
import Meridian
import SwiftUI

/// The inspector group of an object that draws a bound shape: its binding,
/// the way into skeleton edit and weight paint, and its shape keys.
struct RigPanel: View {
    @ObservedObject var editor: Editor
    let item: Entity
    let binding: SkinBinding

    var body: some View {
        GroupPanel("Rig", "figure.stand") {
            Text("\(binding.shape) on \(binding.skeleton) · \(editor.weightJoints(item.mesh).count) joints · \(binding.vertices) cage vertices")
                .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button("Edit skeleton") { editor.enterBoneEdit() }.help("Edit this skeleton's joints in the viewport")
                Button("Paint weights") { editor.enterWeightPaint() }.help("Show and paint this object's joint weights")
                Spacer()
            }.controlSize(.small)
            HStack(spacing: 6) {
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

/// One slider per shape key, with the timeline's keying diamond while it is open,
/// solo/pin preview toggle, inline rename, duplicate, mirror X/Y/Z, reorder and remove.
struct ShapeKeyList: View {
    @ObservedObject var editor: Editor
    let item: Entity
    let keys: [ShapeKey]
    @State private var renaming: String?
    @State private var renameDraft = ""

    var body: some View {
        let sources = editor.shapeKeySources(for: item.mesh)
        if keys.isEmpty {
            Text("No shape keys. Create one from the mesh-edit cage, add one from a matching shape, or use the shapeKey operation.")
                .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(Array(keys.enumerated()), id: \.element.name) { index, key in row(key, index: index) }
        HStack(spacing: 6) {
            Button("New from cage") {
                editor.beginShapeKeyFromMeshEditCage(for: item.mesh, on: item.id)
            }.help("Edit a copy of the cage in mesh-edit mode to create a new shape key")
            Menu("Add from shape") {
                ForEach(sources, id: \.self) { shape in Button(shape) { editor.addShapeKey(from: shape, to: item.mesh) } }
            }.fixedSize().disabled(sources.isEmpty)
                .help(sources.isEmpty ? "No other shape has this cage's topology" : "Make a key from another shape's cage")
            Spacer()
        }.controlSize(.small)
    }

    private func row(_ key: ShapeKey, index: Int) -> some View {
        let value = editor.shapeKeyValue(key, on: item), path = AnimationRegistry.shapeKeyPath(key.name)
        let solo = editor.isShapeKeySolo(key.name, on: item.id)
        return HStack(spacing: 5) {
            if editor.keyingActive {
                Button { editor.toggleShapeKeyKey(key.name, on: item.id) } label: {
                    KeyframeButton(editor: editor, target: .entity(item.id), path: path).allowsHitTesting(false)
                }.buttonStyle(.plain)
            }
            if renaming == key.name {
                TextField("Key name", text: $renameDraft)
                    .textFieldStyle(.plain).frame(width: 70, alignment: .leading)
                    .padding(.horizontal, 4).frame(height: 20).well()
                    .onSubmit {
                        editor.renameShapeKey(key.name, to: renameDraft, in: item.mesh)
                        renaming = nil
                    }
                    .onExitCommand { renaming = nil }
            } else {
                Text(key.name).lineLimit(1).truncationMode(.middle).frame(width: 66, alignment: .leading)
                    .foregroundStyle(solo ? Ink.gold : item.shapeKeys?[key.name] == nil ? Ink.muted : Ink.text)
                    .onTapGesture(count: 2) {
                        renaming = key.name
                        renameDraft = key.name
                    }
            }
            Slider(value: Binding(get: { value }, set: { editor.setShapeKeyValue(key.name, $0, on: item.id) }), in: key.range) { changing in
                if changing { editor.beginGesture() } else { editor.finishGesture() }
            }.controlSize(.small).accessibilityLabel(key.name)
            NumberField(value: Double(value), fieldLabel: key.name) { editor.setShapeKeyValue(key.name, Float($0), on: item.id) }.frame(width: 48)
            Button { editor.toggleSoloShapeKey(key.name, on: item.id) } label: {
                Image(systemName: solo ? "pin.fill" : "pin").font(.system(size: 10))
                    .foregroundStyle(solo ? Ink.gold : Ink.muted)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }.buttonStyle(.plain).help(solo ? "End solo preview" : "Solo / pin this shape key at full strength")
        }.contextMenu {
            Button(solo ? "End solo" : "Solo / Pin") { editor.toggleSoloShapeKey(key.name, on: item.id) }
            Button("Reset to resting value") { editor.clearShapeKeyValue(key.name, on: item.id) }.disabled(item.shapeKeys?[key.name] == nil)
            Divider()
            Button("Rename…") {
                renaming = key.name
                renameDraft = key.name
            }
            Button("Duplicate") { _ = editor.duplicateShapeKey(key.name, in: item.mesh) }
            Menu("Mirror") {
                Button("Across X") { editor.mirrorShapeKey(key.name, axis: 0, in: item.mesh) }
                Button("Across Y") { editor.mirrorShapeKey(key.name, axis: 1, in: item.mesh) }
                Button("Across Z") { editor.mirrorShapeKey(key.name, axis: 2, in: item.mesh) }
            }
            Button("Move up") { editor.moveShapeKey(key.name, by: -1, in: item.mesh) }.disabled(index == 0)
            Button("Move down") { editor.moveShapeKey(key.name, by: 1, in: item.mesh) }.disabled(index == keys.count - 1)
            Divider()
            Button("Remove") { editor.removeShapeKey(key.name, from: item.mesh) }
        }
    }
}
#endif
