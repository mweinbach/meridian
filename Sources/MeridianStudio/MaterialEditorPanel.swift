#if os(macOS)
import Meridian
import SwiftUI

/// A linear-RGB colour well in the Inspector's style.
@MainActor func colorWell(_ title: String, _ value: V3, update: @escaping (V3) -> Void) -> some View {
    let color = Color(.sRGBLinear, red: Double(value.x), green: Double(value.y), blue: Double(value.z))
    return HStack {
        Text(title).foregroundStyle(Ink.muted).lineLimit(1)
        Spacer()
        RoundedRectangle(cornerRadius: 4).fill(color).frame(width: 89, height: 16)
        ColorPicker(title, selection: Binding(get: { color }, set: { picked in
            let rgb = picked.resolve(in: EnvironmentValues())
            update(V3(max(0, rgb.linearRed), max(0, rgb.linearGreen), max(0, rgb.linearBlue)))
        }), supportsOpacity: false).labelsHidden()
    }
}

/// A slider from 0 to 1, or to `maximum`, in the Inspector's style. A drag is one gesture and so one undo step.
@MainActor func factorSlider(_ editor: Editor, _ title: String, _ value: Float, maximum: Float = 1, label: String? = nil,
                             update: @escaping (Float) -> Void) -> some View {
    HStack(spacing: 7) {
        Text(title).lineLimit(1).minimumScaleFactor(0.8).frame(width: 66, alignment: .leading).foregroundStyle(Ink.muted)
        Slider(value: Binding(get: { value }, set: { update($0) }), in: 0...maximum, step: 0.01) { changing in
            if changing { editor.beginGesture() } else { editor.finishGesture(label: label) }
        }.controlSize(.small).accessibilityLabel(title)
        Text(String(format: "%.2f", value)).font(.system(size: 11, design: .monospaced)).frame(width: 40, height: 22).well()
    }
}

/// Every field of one library material. Edits reach every user at once; with the
/// timeline open the scalar and colour fields key at the playhead.
struct MaterialEditorPanel: View {
    @ObservedObject var editor: Editor
    let name: String

    var body: some View {
        if let look = editor.shownMaterial(name) {
            let target = AnimationTarget.material(name)
            GroupPanel("Surface", "circle.lefthalf.filled") {
                choice("Shader", value: look.shading?.rawValue, options: ShadingModel.allCases.map(\.rawValue), fallback: "Standard") { key in
                    change("shader") { $0.shading = key.flatMap(ShadingModel.init(rawValue:)) }
                }
                colorWell("Base color", look.color) { color in change("color") { $0.color = color } }
                    .keyable(editor, target, "color")
                factorSlider(editor, "Metallic", look.metallic, label: "Edit \(name) metallic") { v in change("metallic") { $0.metallic = v } }
                    .keyable(editor, target, "metallic")
                factorSlider(editor, "Roughness", look.roughness, label: "Edit \(name) roughness") { v in change("roughness") { $0.roughness = v } }
                    .keyable(editor, target, "roughness")
                vector("Emission · linear RGB", D3(look.emission), ["R", "G", "B"]) { axis, value in
                    change("emission") { $0.emission[axis] = Float(max(0, value)) }
                }.keyable(editor, target, "emission")
                factorSlider(editor, "Strength", look.emissionStrength ?? 1, maximum: 32, label: "Edit \(name) emission strength") { v in
                    change("emission strength") { $0.emissionStrength = v == 1 ? nil : v }
                }.keyable(editor, target, "emissionStrength")
                    .help("Multiplies the emission colour and map. One leaves them as they are.")
                factorSlider(editor, "Cutout", look.alphaCutoff ?? 0, label: "Edit \(name) cutout") { v in
                    change("cutout") { $0.alphaCutoff = v > 0 ? v : nil }
                }.help("Alpha test threshold for the albedo map. Zero disables it.")
            }
            GroupPanel("Maps", "photo.on.rectangle") {
                map("Albedo", look.texture, kind: "texture") { key in change("albedo map") { $0.texture = key } }
                map("Normal", look.normalMap, kind: "normal") { key in change("normal map") { $0.normalMap = key } }
                map("ORM", look.orm, kind: "orm") { key in change("ORM map") { $0.orm = key } }
                map("Emission", look.emissionMap, kind: "texture") { key in change("emission map") { $0.emissionMap = key } }
                map("Height", look.height, kind: "height") { key in change("height map") { $0.height = key } }
                    .help("Saved, validated and exported as USD displacement. Renderers do not displace with it yet.")
            }
            GroupPanel("UV mapping", "square.grid.3x3", expanded: look.uv != nil) { uvFields(look.uv ?? UVMapping()) }
            GroupPanel("Physical", "scalemass") {
                choice("Material", value: look.physicalMaterial, options: editor.physicalMaterialKeys, fallback: "None") { key in
                    change("physical material") { $0.physicalMaterial = key }
                }.help("Default contact material for users that name none. Mass, friction and sounds follow it.")
            }
        }
    }

    private func change(_ field: String, _ edit: (inout VisualMaterial) -> Void) {
        editor.updateMaterial(name, field: field, edit)
    }

    private func map(_ label: String, _ value: String?, kind: String, update: @escaping (String?) -> Void) -> some View {
        HStack(spacing: 2) {
            choice(label, value: value, options: editor.game.meridianAssets.filter { $0.value.kind == kind }.keys.sorted(), update: update)
            if let texture = value.flatMap(editor.game.texture) { TextureDimensions(texture: texture) }
            GlyphButton("plus", "Load \(label) map · PNG or PPM") { editor.importPanel(kind: kind, assign: false) }
        }
    }

    @ViewBuilder private func uvFields(_ mapping: UVMapping) -> some View {
        choice("Project", value: mapping.projection.rawValue, options: UVMapping.Projection.allCases.map(\.rawValue), optional: false) { key in
            if let key, let mode = UVMapping.Projection(rawValue: key) { uv { $0.project(mode) } }
        }
        ForEach([("Scale", 0), ("Offset", 1)], id: \.1) { title, row in
            let values = row == 0 ? mapping.scale : mapping.offset
            HStack(spacing: 6) {
                Text(title).foregroundStyle(Ink.muted).frame(width: 60, alignment: .leading)
                ForEach(0..<2, id: \.self) { axis in
                    NumberField(value: Double(values[axis]), axis: axis, labels: ["U", "V"]) { v in
                        uv { if row == 0 { $0.scale[axis] = Float(v) } else { $0.offset[axis] = Float(v) } }
                    }
                }
            }
        }
        number("Rotation · °", Double(mapping.rotation) * 180 / .pi) { v in uv { $0.rotation = Float(v * .pi / 180) } }
        if mapping.projection == .box {
            factorSlider(editor, "Blend", mapping.blend, maximum: UVMapping.blendRange.upperBound,
                         label: "Edit \(name) box projection blend") { v in uv { $0.blend = v } }
                .help(UVMapping.blendHelp)
        }
        HStack {
            Spacer()
            Button("Reset") { change("UV mapping") { $0.uv = nil } }.controlSize(.small)
                .disabled(editor.game.visualMaterials[name]?.uv == nil)
        }
    }

    private func uv(_ edit: (inout UVMapping) -> Void) {
        var next = editor.game.visualMaterials[name]?.uv ?? UVMapping()
        edit(&next)
        guard next.isValid else { editor.message = "Check the UV values. Scale must be nonzero on both axes."; return }
        change("UV mapping") { $0.uv = next == UVMapping() ? nil : next }
    }
}
#endif
