#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    /// Attach, update, or remove `areaLight` on the selected entity as one undo step.
    @discardableResult func setAreaLight(_ light: AreaLight?, coalesce: String? = nil) -> String? {
        guard let item = entity, item.areaLight != light else { return nil }
        var next = item
        next.areaLight = light
        let shown = message
        message = nil
        let label = light == nil ? "Remove area light on \(item.id)" : "Edit area light on \(item.id)"
        edit(label, coalesce: coalesce.map { "areaLight:\(item.id):\($0)" }) { try $0.upsert(next) }
        defer { message = shown }
        if let refused = message { return refused }
        return nil
    }

    /// Create a new hidden area light entity in front of the camera and select it.
    func addAreaLight(_ shape: AreaLightShape = .rectangle) {
        focusViewport()
        let camera = game.camera
        let position = camera.position + D3(camera.forward * 4) + D3(0, 1.5, 0)
        var entity = Entity(id: name("Area light"), mesh: "cube", position: position, hidden: true)
        entity.yaw = camera.yaw
        entity.pitch = -0.35
        entity.areaLight = AreaLight(shape: shape, intensity: 15, width: 1.5, height: 1.0, radius: 0.5)
        edit("Add area light") { game in
            try game.upsert(entity)
            showingMission = false
            choose(.entity(entity.id))
            tool = .select
        }
    }
}

/// Inspector section to add, edit, and remove an `AreaLight` on any entity.
struct AreaLightPanel: View {
    @ObservedObject var editor: Editor
    let item: Entity
    @State private var refused: String?

    private func update(_ coalesce: String? = nil, _ mutate: (inout AreaLight) -> Void) {
        guard var light = item.areaLight else { return }
        mutate(&light)
        refused = editor.setAreaLight(light, coalesce: coalesce)
    }

    private func colorRow(_ value: V3) -> some View {
        let color = Color(.sRGBLinear, red: Double(value.x), green: Double(value.y), blue: Double(value.z))
        return HStack {
            Text("Color").foregroundStyle(Ink.muted)
            Spacer()
            RoundedRectangle(cornerRadius: 4).fill(color).frame(width: 89, height: 16)
            ColorPicker("Color", selection: Binding(get: { color }, set: { picked in
                let rgb = picked.resolve(in: EnvironmentValues())
                update("color") {
                    $0.color = V3(max(0, rgb.linearRed), max(0, rgb.linearGreen), max(0, rgb.linearBlue))
                }
            }), supportsOpacity: false).labelsHidden()
        }
    }

    private func shadowMode(_ casts: Bool?) -> String {
        switch casts {
        case nil: return "default"
        case true: return "on"
        case false: return "off"
        }
    }

    var body: some View {
        let light = item.areaLight
        GroupPanel("Area light", "light.panel", expanded: light != nil) {
            if let light {
                Toggle("Enabled", isOn: Binding(
                    get: { light.isEnabled },
                    set: { on in update("enabled") { $0.enabled = on ? nil : false } }
                )).keyable(editor, .entity(item.id), "areaLight.enabled")

                choice("Shape", value: light.shape.rawValue,
                       options: AreaLightShape.allCases.map(\.rawValue),
                       optional: false, labelWidth: 68) { picked in
                    guard let picked, let next = AreaLightShape(rawValue: picked) else { return }
                    update("shape") { $0.shape = next }
                }

                colorRow(light.color)
                    .keyable(editor, .entity(item.id), "areaLight.color")

                number(light.isNormalized ? "Intensity · norm" : "Intensity", Double(light.intensity)) { v in
                    update("intensity") { $0.intensity = Float(v) }
                }.keyable(editor, .entity(item.id), "areaLight.intensity")
                    .help("Emitted radiance in W/(sr*m^2), or area-normalized when Normalize is enabled.")

                Toggle("Normalize", isOn: Binding(
                    get: { light.isNormalized },
                    set: { on in update("normalize") { $0.normalize = on ? true : nil } }
                )).help("Divide intensity by surface area so total flux stays constant when resizing.")

                if light.shape == .rectangle {
                    number("Width · m", Double(light.width)) { v in
                        update("width") { $0.width = Float(v) }
                    }.keyable(editor, .entity(item.id), "areaLight.width")
                    number("Height · m", Double(light.height)) { v in
                        update("height") { $0.height = Float(v) }
                    }.keyable(editor, .entity(item.id), "areaLight.height")
                } else if light.shape == .tube {
                    number("Length · m", Double(light.width)) { v in
                        update("width") { $0.width = Float(v) }
                    }.keyable(editor, .entity(item.id), "areaLight.width")
                    number("Radius · m", Double(light.radius)) { v in
                        update("radius") { $0.radius = Float(v) }
                    }.keyable(editor, .entity(item.id), "areaLight.radius")
                } else {
                    number("Radius · m", Double(light.radius)) { v in
                        update("radius") { $0.radius = Float(v) }
                    }.keyable(editor, .entity(item.id), "areaLight.radius")
                }

                if light.shape == .rectangle || light.shape == .disk {
                    HStack(spacing: 6) {
                        Text("Spread · °")
                            .foregroundStyle(light.spread == nil ? Ink.muted : Ink.text)
                        Spacer()
                        NumberField(value: Double(light.resolvedSpread) * 180 / .pi,
                                    fieldLabel: "Spread") { deg in
                            let rad = Float(deg * .pi / 180)
                            update("spread") { $0.spread = rad >= Float.pi - 1e-4 ? nil : rad }
                        }.frame(width: 92)
                        if light.spread != nil {
                            Button {
                                update("spread") { $0.spread = nil }
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 10)).foregroundStyle(Ink.muted)
                            }.buttonStyle(.plain).help("Reset to full hemisphere (180°)")
                        }
                    }.keyable(editor, .entity(item.id), "areaLight.spread")

                    Toggle("Two-sided", isOn: Binding(
                        get: { light.isTwoSided },
                        set: { on in update("twoSided") { $0.twoSided = on ? true : nil } }
                    ))
                }

                Toggle("Visible in camera", isOn: Binding(
                    get: { light.isVisibleInCamera },
                    set: { on in update("visibleInCamera") { $0.visibleInCamera = on ? true : nil } }
                )).help("Show the glowing surface to primary path-tracer rays.")

                HStack(spacing: 6) {
                    Text("Range · m")
                        .foregroundStyle(light.range == nil ? Ink.muted : Ink.text)
                    Spacer()
                    NumberField(value: Double(light.range ?? 0), fieldLabel: "Range") { v in
                        update("range") { $0.range = v > 0 ? Float(v) : nil }
                    }.frame(width: 92)
                    if light.range != nil {
                        Button {
                            update("range") { $0.range = nil }
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 10)).foregroundStyle(Ink.muted)
                        }.buttonStyle(.plain).help("Reset to auto/unclipped")
                    }
                }.help("Zero resets to unclipped in path tracers and auto-estimated in rasterizers.")

                choice("Shadows", value: shadowMode(light.castsShadow),
                       options: ["default", "on", "off"],
                       optional: false, labelWidth: 68) { picked in
                    update("castsShadow") {
                        switch picked {
                        case "on": $0.castsShadow = true
                        case "off": $0.castsShadow = false
                        default: $0.castsShadow = nil
                        }
                    }
                }.help("default: off in raster, on in path tracers. Raster local shadows support rectangle and disk (up to 4 slots).")

                if light.castsShadow == true {
                    number("Shadow bias · m", Double(light.resolvedShadowBias)) { v in
                        update("shadowBias") { $0.shadowBias = Float(v) }
                    }
                }

                LightLinkingFields(
                    collections: (editor.game.collections ?? []).map(\.name).sorted(),
                    include: light.includeCollections,
                    exclude: light.excludeCollections
                ) { inc, exc in
                    update("lightLinking") {
                        $0.includeCollections = inc
                        $0.excludeCollections = exc
                    }
                }

                if let refused {
                    Label(refused, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11)).foregroundStyle(Ink.gold)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button(role: .destructive) {
                    refused = editor.setAreaLight(nil)
                } label: {
                    Text("Remove Area Light").frame(maxWidth: .infinity)
                }.disabled(editor.playing)
            } else {
                Button {
                    refused = editor.setAreaLight(AreaLight())
                } label: {
                    Text("Add Area Light").frame(maxWidth: .infinity)
                }.disabled(editor.playing)
            }
        }
        .controlSize(.small)
        .onChange(of: item.id) { refused = nil }
    }
}

/// Compact Include / Exclude collection menus shared by `AreaLightPanel` and `Inspector.lightFields`.
struct LightLinkingFields: View {
    let collections: [String]
    let include: [String]?
    let exclude: [String]?
    let onChange: ([String]?, [String]?) -> Void

    private func label(for list: [String]?, empty: String) -> String {
        guard let list, !list.isEmpty else { return empty }
        if list.count == 1 { return list[0] }
        return "\(list.count) collections"
    }

    private func toggle(_ name: String, in target: Bool) {
        var inc = include ?? []
        var exc = exclude ?? []
        if target {
            if let idx = inc.firstIndex(of: name) {
                inc.remove(at: idx)
            } else {
                inc.append(name)
                exc.removeAll { $0 == name }
            }
        } else {
            if let idx = exc.firstIndex(of: name) {
                exc.remove(at: idx)
            } else {
                exc.append(name)
                inc.removeAll { $0 == name }
            }
        }
        onChange(inc.isEmpty ? nil : inc, exc.isEmpty ? nil : exc)
    }

    private func menuRow(_ title: String, list: [String]?, isInclude: Bool, empty: String) -> some View {
        let allNames = Array(Set(collections).union(list ?? [])).sorted()
        return HStack {
            Text(title).foregroundStyle(list == nil ? Ink.muted : Ink.text)
            Spacer()
            Menu(label(for: list, empty: empty)) {
                if allNames.isEmpty {
                    Text("No collections in scene")
                } else {
                    ForEach(allNames, id: \.self) { name in
                        let selected = list?.contains(name) == true
                        Button {
                            toggle(name, in: isInclude)
                        } label: {
                            if selected { Label(name, systemImage: "checkmark") } else { Text(name) }
                        }
                    }
                    if list != nil {
                        Divider()
                        Button("Clear") {
                            onChange(isInclude ? nil : include, isInclude ? exclude : nil)
                        }
                    }
                }
            }.menuStyle(.borderlessButton).fixedSize()
        }
    }

    var body: some View {
        if !collections.isEmpty || include != nil || exclude != nil {
            menuRow("Include", list: include, isInclude: true, empty: "All")
                .help("Only illuminate entities belonging to at least one selected collection (at most 32 linked lights per scene).")
            menuRow("Exclude", list: exclude, isInclude: false, empty: "None")
                .help("Skip illuminating entities belonging to any selected collection.")
        }
    }
}
#endif
