#if os(macOS)
import AppKit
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

/// A slider from `minimum` (default 0) to `maximum` (default 1), in the Inspector's style.
/// A drag is one gesture and so one undo step.
@MainActor func factorSlider(_ editor: Editor, _ title: String, _ value: Float, minimum: Float = 0, maximum: Float = 1,
                             label: String? = nil, update: @escaping (Float) -> Void) -> some View {
    HStack(spacing: 7) {
        Text(title).lineLimit(1).minimumScaleFactor(0.8).frame(width: 66, alignment: .leading).foregroundStyle(Ink.muted)
        Slider(value: Binding(get: { min(maximum, max(minimum, value)) }, set: { update($0) }),
               in: minimum...maximum, step: 0.01) { changing in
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
    @State private var graphWindow: NSPanel?

    var body: some View {
        if let look = editor.shownMaterial(name) {
            let target = AnimationTarget.material(name)
            GroupPanel("Surface", "circle.lefthalf.filled") {
                Button {
                    if let graphWindow { graphWindow.makeKeyAndOrderFront(nil) }
                    else { graphWindow = ShaderGraphPanel.open(editor, name: name) }
                } label: {
                    Label(look.shaderGraph == nil ? "Add Live Shader Graph…" : "Edit Live Shader Graph…",
                          systemImage: "point.3.connected.trianglepath.dotted")
                }
                .help("Edit connected nodes on every object that uses this material")
                .onChange(of: name) { _, _ in graphWindow?.close(); graphWindow = nil }
                .onDisappear { graphWindow?.close(); graphWindow = nil }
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
            GroupPanel("Specular & IOR", "sparkle",
                       expanded: look.specular != nil || look.specularTint != nil || look.ior != nil || look.energyCompensation == true) {
                factorSlider(editor, "Specular", look.specular ?? 1, maximum: 2, label: "Edit \(name) specular") { v in
                    change("specular") { $0.specular = abs(v - 1) < 1e-4 ? nil : v }
                }.keyable(editor, target, "specular")
                    .help("Scales dielectric F0. One leaves it at the IOR value; zero removes dielectric reflection.")
                colorWell("Tint", look.specularTint ?? V3(repeating: 1)) { c in
                    let clamped = V3(min(1, c.x), min(1, c.y), min(1, c.z))
                    change("specular tint") { $0.specularTint = clamped == V3(repeating: 1) ? nil : clamped }
                }.keyable(editor, target, "specularTint")
                factorSlider(editor, "IOR", look.ior ?? 1.5, minimum: 1, maximum: 3, label: "Edit \(name) IOR") { v in
                    change("IOR") { $0.ior = abs(v - 1.5) < 1e-4 ? nil : v }
                }.keyable(editor, target, "ior")
                    .help("Dielectric index of refraction (default 1.5, F0 = 0.04).")
                Toggle("Energy compensation", isOn: Binding(get: { look.energyCompensation == true }, set: { on in
                    change("energy compensation") { $0.energyCompensation = on ? true : nil }
                })).controlSize(.small)
                    .help("Turquin multiple-scattering GGX compensation to avoid darkening rough metals.")
                resetRow(disabled: look.specular == nil && look.specularTint == nil && look.ior == nil && look.energyCompensation == nil) {
                    change("specular & IOR") { $0.specular = nil; $0.specularTint = nil; $0.ior = nil; $0.energyCompensation = nil }
                }
            }
            GroupPanel("Anisotropy", "lines.measurement.horizontal",
                       expanded: look.anisotropy != nil || look.anisotropyRotation != nil) {
                factorSlider(editor, "Strength", look.anisotropy ?? 0, label: "Edit \(name) anisotropy") { v in
                    change("anisotropy") { $0.anisotropy = v > 0 ? v : nil }
                }.keyable(editor, target, "anisotropy")
                    .help("Stretches the GGX specular highlight along the tangent frame.")
                factorSlider(editor, "Rotation", look.anisotropyRotation ?? 0, label: "Edit \(name) anisotropy rotation") { v in
                    change("anisotropy rotation") { $0.anisotropyRotation = v > 0 ? v : nil }
                }.keyable(editor, target, "anisotropyRotation")
                    .help("Turns the tangent frame in 0 to 1 full turns (0 to 360 degrees).")
                resetRow(disabled: look.anisotropy == nil && look.anisotropyRotation == nil) {
                    change("anisotropy") { $0.anisotropy = nil; $0.anisotropyRotation = nil }
                }
            }
            GroupPanel("Clearcoat", "drop.halffull",
                       expanded: look.clearcoat != nil || look.clearcoatRoughness != nil) {
                factorSlider(editor, "Weight", look.clearcoat ?? 0, label: "Edit \(name) clearcoat") { v in
                    change("clearcoat") { $0.clearcoat = v > 0 ? v : nil }
                }.keyable(editor, target, "clearcoat")
                    .help("IOR 1.5 dielectric GGX coat over the base layer.")
                factorSlider(editor, "Roughness", look.clearcoatRoughness ?? 0.03, label: "Edit \(name) clearcoat roughness") { v in
                    change("clearcoat roughness") { $0.clearcoatRoughness = abs(v - 0.03) < 1e-4 ? nil : v }
                }.keyable(editor, target, "clearcoatRoughness")
                resetRow(disabled: look.clearcoat == nil && look.clearcoatRoughness == nil) {
                    change("clearcoat") { $0.clearcoat = nil; $0.clearcoatRoughness = nil }
                }
            }
            GroupPanel("Sheen", "wind",
                       expanded: look.sheen != nil || look.sheenRoughness != nil || look.sheenTint != nil) {
                factorSlider(editor, "Weight", look.sheen ?? 0, label: "Edit \(name) sheen") { v in
                    change("sheen") { $0.sheen = v > 0 ? v : nil }
                }.keyable(editor, target, "sheen")
                    .help("Grazing microfiber retro-reflection over the base layer.")
                factorSlider(editor, "Roughness", look.sheenRoughness ?? 0.5, label: "Edit \(name) sheen roughness") { v in
                    change("sheen roughness") { $0.sheenRoughness = abs(v - 0.5) < 1e-4 ? nil : v }
                }.keyable(editor, target, "sheenRoughness")
                colorWell("Tint", look.sheenTint ?? V3(repeating: 1)) { c in
                    let clamped = V3(min(1, c.x), min(1, c.y), min(1, c.z))
                    change("sheen tint") { $0.sheenTint = clamped == V3(repeating: 1) ? nil : clamped }
                }.keyable(editor, target, "sheenTint")
                resetRow(disabled: look.sheen == nil && look.sheenRoughness == nil && look.sheenTint == nil) {
                    change("sheen") { $0.sheen = nil; $0.sheenRoughness = nil; $0.sheenTint = nil }
                }
            }
            GroupPanel("Transmission", "cube.transparent",
                       expanded: look.transmission != nil || look.attenuationColor != nil || look.attenuationDistance != nil || look.thinWalled != nil) {
                factorSlider(editor, "Weight", look.transmission ?? 0, label: "Edit \(name) transmission") { v in
                    change("transmission") { $0.transmission = v > 0 ? v : nil }
                }.keyable(editor, target, "transmission")
                    .help("Dielectric refraction through the surface. In path tracers uses Snell's law and Beer-Lambert absorption.")
                Toggle("Thin-walled", isOn: Binding(get: { look.thinWalled == true }, set: { on in
                    change("thin-walled") { $0.thinWalled = on ? true : nil }
                })).controlSize(.small)
                    .help("Skip refraction bending and volume absorption for thin sheets.")
                colorWell("Attenuation", look.attenuationColor ?? V3(repeating: 1)) { c in
                    let clamped = V3(min(1, c.x), min(1, c.y), min(1, c.z))
                    change("attenuation color") { $0.attenuationColor = clamped == V3(repeating: 1) ? nil : clamped }
                }.keyable(editor, target, "attenuationColor")
                Toggle("Volume absorption", isOn: Binding(get: { look.attenuationDistance != nil }, set: { on in
                    change("attenuation distance") { $0.attenuationDistance = on ? 1 : nil }
                })).controlSize(.small)
                if let dist = look.attenuationDistance {
                    number("Distance · m", Double(dist)) { v in
                        let clamped = Float(min(1e6, max(0.0001, v)))
                        change("attenuation distance") { $0.attenuationDistance = clamped }
                    }.keyable(editor, target, "attenuationDistance")
                }
                resetRow(disabled: look.transmission == nil && look.attenuationColor == nil && look.attenuationDistance == nil && look.thinWalled == nil) {
                    change("transmission") {
                        $0.transmission = nil; $0.attenuationColor = nil; $0.attenuationDistance = nil; $0.thinWalled = nil
                    }
                }
            }
            GroupPanel("Subsurface", "sun.max",
                       expanded: look.subsurface != nil || look.subsurfaceRadius != nil || look.subsurfaceScale != nil) {
                factorSlider(editor, "Weight", look.subsurface ?? 0, label: "Edit \(name) subsurface") { v in
                    change("subsurface") { $0.subsurface = v > 0 ? v : nil }
                }.keyable(editor, target, "subsurface")
                    .help("Subsurface scattering (random-walk in path tracers, wrap/translucency in rasterizers).")
                number("Scale · m", Double(look.subsurfaceScale ?? 0.02)) { v in
                    let clamped = Float(min(10, max(0, v)))
                    change("subsurface scale") { $0.subsurfaceScale = abs(clamped - 0.02) < 1e-5 ? nil : clamped }
                }.keyable(editor, target, "subsurfaceScale")
                vector("Radius · m", D3(look.subsurfaceRadius ?? VisualMaterial.defaultSubsurfaceRadius), ["R", "G", "B"]) { axis, value in
                    let clamped = Float(min(10, max(0.0001, value)))
                    change("subsurface radius") {
                        var r = $0.subsurfaceRadius ?? VisualMaterial.defaultSubsurfaceRadius
                        r[axis] = clamped
                        $0.subsurfaceRadius = r == VisualMaterial.defaultSubsurfaceRadius ? nil : r
                    }
                }.keyable(editor, target, "subsurfaceRadius")
                resetRow(disabled: look.subsurface == nil && look.subsurfaceRadius == nil && look.subsurfaceScale == nil) {
                    change("subsurface") { $0.subsurface = nil; $0.subsurfaceRadius = nil; $0.subsurfaceScale = nil }
                }
            }
            GroupPanel("Opacity", "circle.dotted", expanded: look.opacity != nil) {
                factorSlider(editor, "Opacity", look.opacity ?? 1, label: "Edit \(name) opacity") { v in
                    change("opacity") { $0.opacity = v < 0.9999 ? v : nil }
                }.keyable(editor, target, "opacity")
                    .help("Smooth geometric opacity, distinct from alpha cutout.")
                resetRow(disabled: look.opacity == nil) { change("opacity") { $0.opacity = nil } }
            }
            GroupPanel("Maps", "photo.on.rectangle") {
                map("Albedo", look.texture, kind: "texture") { key in change("albedo map") { $0.texture = key } }
                map("Normal", look.normalMap, kind: "normal") { key in change("normal map") { $0.normalMap = key } }
                map("ORM", look.orm, kind: "orm") { key in change("ORM map") { $0.orm = key } }
                map("Emission", look.emissionMap, kind: "texture") { key in change("emission map") { $0.emissionMap = key } }
                map("Clearcoat", look.clearcoatMap, kind: "texture") { key in change("clearcoat map") { $0.clearcoatMap = key } }
                map("Sheen", look.sheenMap, kind: "texture") { key in change("sheen map") { $0.sheenMap = key } }
                map("Transmission", look.transmissionMap, kind: "texture") { key in change("transmission map") { $0.transmissionMap = key } }
                map("Opacity", look.opacityMap, kind: "texture") { key in change("opacity map") { $0.opacityMap = key } }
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

    private func resetRow(disabled: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            Button("Reset", action: action).controlSize(.small).disabled(disabled)
        }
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
