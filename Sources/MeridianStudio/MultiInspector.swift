#if os(macOS)
import Meridian
import SwiftUI

/// A number that may differ across the selection. A dash marks a mixed field;
/// typing a value sets it on every selected object.
struct MixedField: View {
    let value: Double?
    var axis: Int?
    var labels = ["X", "Y", "Z"]
    var fieldLabel: String?
    let update: (Double) -> Void

    var body: some View {
        HStack(spacing: 4) {
            if let axis { Text(labels[axis]).font(.system(size: 10, weight: .bold)).foregroundStyle(Ink.axes[axis]) }
            Entry(value: value.map { String(format: "%.6g", $0) } ?? "—", fieldLabel: fieldLabel) { text in
                if let parsed = Double(text), parsed.isFinite { update(parsed) } else { NSSound.beep() }
            }
        }.padding(.horizontal, 7).frame(height: 25).well().help(value.map { String($0) } ?? "Mixed values")
    }
}

/// Shared fields of several selected objects. Each edit is one undo step for all of them.
struct MultiInspector: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let ids = editor.selectedIDs
        HStack(spacing: 9) {
            Image(systemName: "square.on.square").foregroundStyle(Ink.mint)
            Text("\(ids.count) objects").font(.system(size: 13, weight: .medium))
            if !editor.selectedLights.isEmpty {
                Text("+ \(editor.selectedLights.count) light\(editor.selectedLights.count == 1 ? "" : "s")").foregroundStyle(Ink.muted)
            }
            Spacer()
            if let id = editor.selection.entityID { Text(id).lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.muted) }
        }.padding(.horizontal, 10).frame(height: 30).well().padding(.horizontal, 14).padding(.bottom, 10)
        HStack(spacing: 4) {
            GlyphButton("folder.badge.plus", "Group under a new parent  ⌘G", action: editor.groupSelection)
            GlyphButton("arrow.up.left.and.arrow.down.right.square", "Unparent, keep world transform  ⌥P", action: editor.unparentSelection)
            GlyphButton("scope", "3D cursor to selection", action: editor.cursorToSelection)
            Spacer()
            Menu {
                ForEach(0..<3, id: \.self) { axis in
                    Section("Align \(["X", "Y", "Z"][axis])") {
                        ForEach(AlignEdge.allCases, id: \.self) { edge in
                            Button(edge.rawValue) { editor.align(axis: axis, to: edge) }
                        }
                    }
                }
                Section("Distribute evenly") {
                    ForEach(0..<3, id: \.self) { axis in Button("Along \(["X", "Y", "Z"][axis])") { editor.distribute(axis: axis) } }
                }
            } label: { Label("Arrange", systemImage: "align.horizontal.center") }
                .menuStyle(.borderlessButton).fixedSize().help("Align or distribute origins along a world axis")
        }.padding(.horizontal, 12).padding(.bottom, 8)
        GroupPanel("Transform · local", "move.3d") {
            triple("Position · m", { $0.position }) { axis, v in editor.modifyAll("Set position") { $0.position[axis] = v } }
            triple("Rotation · °", { D3(Double($0.pitch ?? 0), Double($0.yaw), Double($0.roll ?? 0)) * (180 / .pi) }) { axis, v in
                let angle = Float(v * .pi / 180)
                editor.modifyAll("Set rotation") {
                    if axis == 1 { $0.yaw = angle }
                    else if $0.fracture == nil && !$0.isFluid {
                        if axis == 0 { $0.pitch = angle == 0 ? nil : angle } else { $0.roll = angle == 0 ? nil : angle }
                    }
                }
            }
            triple("Scale", { D3($0.scale) }) { axis, v in
                editor.modifyAll("Set scale") { if !$0.isFluid { $0.scale[axis] = Float(max(0.001, v)) } }
            }
        }
        MultiMaterialPanel(editor: editor)
        GroupPanel("Material", "circle.lefthalf.filled") {
            color()
            level("Metallic", { $0.metallic }) { v in editor.modifyAll("Set metallic") { $0.metallic = v } }
            level("Roughness", { $0.roughness }) { v in editor.modifyAll("Set roughness") { $0.roughness = v } }
        }
        GroupPanel("Visibility & collision", "eye") {
            flag("Hidden", { $0.hidden == true }) { on in editor.modifyAll(on ? "Hide objects" : "Show objects") { $0.hidden = on ? true : nil } }
            flag("Solid", { $0.solid == true }) { on in editor.modifyAll("Set solid") { if $0.body == nil { $0.solid = on ? true : nil } } }
                .help("Static collision for objects without a rigid body.")
        }
    }

    private func triple(_ title: String, _ read: @escaping (Entity) -> D3, change: @escaping (Int, Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11)).foregroundStyle(Ink.muted)
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    MixedField(value: editor.shared { read($0)[i] }, axis: i, fieldLabel: title) { change(i, $0) }
                }
            }
        }
    }

    private func level(_ title: String, _ read: @escaping (Entity) -> Float, update: @escaping (Float) -> Void) -> some View {
        let common = editor.shared(read)
        let shown = common ?? editor.entity.map(read) ?? 0
        return HStack(spacing: 7) {
            Text(title).frame(width: 66, alignment: .leading).foregroundStyle(Ink.muted)
            Slider(value: Binding(get: { shown }, set: { update($0) }), in: 0...1, step: 0.01) { changing in
                if changing { editor.beginGesture() } else { editor.finishGesture(label: "Set \(title.lowercased())") }
            }.controlSize(.small).accessibilityLabel(title)
            Text(common.map { String(format: "%.2f", $0) } ?? "—").font(.system(size: 11, design: .monospaced))
                .frame(width: 40, height: 22).well()
        }
    }

    private func color() -> some View {
        let common = editor.shared(\.color)
        let value = common ?? editor.entity?.color ?? V3(repeating: 1)
        let swatch = Color(.sRGBLinear, red: Double(value.x), green: Double(value.y), blue: Double(value.z))
        return HStack {
            Text("Base color").foregroundStyle(Ink.muted)
            Spacer()
            if common == nil { Text("Mixed").font(.system(size: 11)).foregroundStyle(Ink.muted) }
            ColorPicker("Base color", selection: Binding(get: { swatch }, set: { picked in
                let rgb = picked.resolve(in: EnvironmentValues())
                let next = V3(max(0, rgb.linearRed), max(0, rgb.linearGreen), max(0, rgb.linearBlue))
                editor.modifyAll("Set color") { $0.color = next }
            }), supportsOpacity: false).labelsHidden()
        }
    }

    private func flag(_ title: String, _ read: @escaping (Entity) -> Bool, update: @escaping (Bool) -> Void) -> some View {
        let common = editor.shared(read)
        return Toggle(isOn: Binding(get: { common ?? false }, set: update)) {
            HStack {
                Text(title)
                if common == nil { Text("Mixed").font(.system(size: 11)).foregroundStyle(Ink.muted) }
            }
        }.controlSize(.small).toggleStyle(.checkbox)
    }
}
#endif
