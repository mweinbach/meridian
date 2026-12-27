#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    /// Fit the lower band only. A coat and its outstretched sleeves can share a part.
    func bindGarment(to driver: Int) {
        guard let item = entity, let model = game.model(item.mesh),
              model.skinnedPartIndices.contains(driver) else { return }
        let vertices = model.parts[driver].mesh.vertices
        guard let first = vertices.first else { return }
        var hem = first.position.y, top = hem
        for vertex in vertices {
            hem = min(hem, vertex.position.y)
            top = max(top, vertex.position.y)
        }
        let pin = hem + (top - hem) * 0.3
        // Measure below the pin line to leave the cuffs of long sleeves out.
        let band = hem + (top - hem) * 0.2
        var low = V2(repeating: Float.infinity), high = -low
        for vertex in vertices where vertex.position.y <= band {
            let p = vertex.position
            low = V2(min(low.x, p.x), min(low.y, p.z))
            high = V2(max(high.x, p.x), max(high.y, p.z))
        }
        let radius = max(0.0001, 0.54 * hypot(high.x - low.x, high.y - low.y))
        var garment = item.garment ?? GarmentSettings(parts: [driver], pinY: pin, hemY: hem)
        garment.parts = [driver] + garment.parts.dropFirst().filter { $0 != driver }
        garment.rigidParts.removeAll { $0 == driver }
        garment.pinY = pin
        garment.hemY = hem
        garment.center = (low + high) * 0.5
        garment.radius = radius
        garment.maxDisplacement = min(garment.maxDisplacement, radius, pin - hem)
        guard garment.valid(for: model) else {
            message = "Choose a skinned part with a hanging edge and some vertical height."
            return
        }
        modify { $0.garment = garment }
    }

    func updateGarment(_ change: (inout GarmentSettings) -> Void) {
        guard let item = entity, var garment = item.garment else { return }
        change(&garment)
        guard garment.valid(for: game.model(item.mesh)) else {
            message = "Keep the pin above the hem and include some driver vertices. Travel must fit within the radius and band height."
            return
        }
        modify { $0.garment = garment }
    }

    func addGarmentCapsule(at joint: String) {
        guard let item = entity, let garment = item.garment, garment.capsules.count < 16,
              let start = game.model(item.mesh)?.restJointPosition(joint) else { return }
        let end = start - V3(0, min(garment.pinY - garment.hemY, garment.radius), 0)
        let cap = GarmentCapsule(joint: joint, start: start, end: end, radius: garment.radius * 0.3)
        updateGarment { $0.capsules.append(cap) }
    }
}

private func partName(_ part: Int, in model: Model) -> String {
    guard let name = model.parts[part].materialName, !name.isEmpty else { return "Part \(part + 1)" }
    return "\(part + 1)  ·  \(name)"
}

extension Inspector {
    func garmentPanel(_ item: Entity, model: Model) -> some View {
        let skinned = model.skinnedPartIndices
        let driver = item.garment?.parts.first
        return GroupPanel("Garment dynamics", "tshirt", expanded: item.garment != nil) {
            if !skinned.isEmpty {
                Picker("Driver", selection: Binding(get: { driver }, set: { part in
                    if let part { editor.bindGarment(to: part) } else { editor.modify { $0.garment = nil } }
                })) {
                    Text("None").tag(nil as Int?)
                    if let driver, !skinned.contains(driver) {
                        Text(partName(driver, in: model)).tag(Optional(driver))
                    }
                    ForEach(skinned, id: \.self) { part in
                        Text(partName(part, in: model)).tag(Optional(part))
                    }
                }.lineLimit(1)
            }
            if let garment = item.garment, let driver {
                garmentLayers(garment, model: model, driver: driver)
                garmentCollisionSettings(garment)
                choice("Fabric", value: garment.fabric.rawValue, options: FabricSettings.Preset.allCases.map(\.rawValue),
                       optional: false) { name in
                    if let name, let preset = FabricSettings.Preset(rawValue: name) {
                        editor.modify { $0.garment?.fabric = preset }
                    }
                }
                slider("Stiffness", garment.stiffness) { v in editor.modify { $0.garment?.stiffness = v } }
                slider("Damping", garment.damping) { v in editor.modify { $0.garment?.damping = v } }
                slider("Wind", garment.windResponse, maximum: 4) { v in editor.modify { $0.garment?.windResponse = v } }
                garmentFit(garment, driver: driver, canRefit: skinned.contains(driver))
                if !model.jointNames.isEmpty {
                    GarmentContacts(editor: editor, garment: garment, joints: model.jointNames)
                }
                Button("Unbind garment") { editor.modify { $0.garment = nil } }
            } else {
                Text("Choose a skinned coat or skirt. The lower edge sets the initial pin line and hem.")
                    .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
        }.controlSize(.small)
    }

    private func garmentCollisionSettings(_ garment: GarmentSettings) -> some View {
        DisclosureGroup("Cage and contacts") {
            Toggle("World collisions", isOn: Binding(get: { garment.collisions }, set: { on in
                editor.updateGarment { $0.collisions = on }
            }))
            Toggle("Self contact", isOn: Binding(get: { garment.selfCollision }, set: { on in
                editor.updateGarment { $0.selfCollision = on }
            }))
            Stepper("Contact layer  \(garment.contactLayer)", value: Binding(get: { garment.contactLayer }, set: { layer in
                editor.updateGarment { $0.contactLayer = layer }
            }), in: 0...15).help("Higher layers move around lower layers on other garments.")
            wearableResponse(garment.contactResponse, solids: garment.collisions) { response in
                editor.updateGarment { $0.contactResponse = response }
            }
            Toggle("Open panel", isOn: Binding(get: { garment.openSeam != nil }, set: { on in
                editor.updateGarment { $0.openSeam = on ? 0 : nil }
            }))
            if let angle = garment.openSeam {
                number("Cut angle · rad", Double(angle)) { v in editor.updateGarment { $0.openSeam = Float(v) } }
            }
        }
    }

    private func garmentLayers(_ garment: GarmentSettings, model: Model, driver: Int) -> some View {
        let available = model.parts.indices.filter { !garment.parts.contains($0) }
        return DisclosureGroup("Layers  ·  \(garment.parts.count)") {
            ForEach(garment.parts, id: \.self) { part in
                HStack {
                    Text(partName(part, in: model)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if part == driver {
                        Text("Driver").foregroundStyle(Ink.muted)
                    } else {
                        GlyphButton("minus.circle", "Remove layer \(part + 1)") {
                            editor.updateGarment {
                                $0.parts.removeAll { $0 == part }
                                $0.rigidParts.removeAll { $0 == part }
                            }
                        }
                    }
                }
            }
            ForEach(Array(garment.parts.dropFirst()), id: \.self) { part in
                Toggle("Rigid · \(partName(part, in: model))", isOn: Binding(get: {
                    garment.rigidParts.contains(part)
                }, set: { on in
                    editor.updateGarment { settings in
                        settings.rigidParts.removeAll { $0 == part }
                        if on { settings.rigidParts.append(part) }
                    }
                }))
            }
            Menu("Add layer") {
                ForEach(available, id: \.self) { part in
                    Button(partName(part, in: model)) { editor.updateGarment { $0.parts.append(part) } }
                }
            }.disabled(available.isEmpty).help("Move trim and lining with the driver.")
        }
    }

    private func garmentFit(_ garment: GarmentSettings, driver: Int, canRefit: Bool) -> some View {
        DisclosureGroup("Fit in rest pose") {
            number("Pin height · m", Double(garment.pinY)) { v in editor.updateGarment { $0.pinY = Float(v) } }
            number("Hem height · m", Double(garment.hemY)) { v in editor.updateGarment { $0.hemY = Float(v) } }
            Text("Center · m").foregroundStyle(Ink.muted)
            HStack(spacing: 5) {
                ForEach(0..<2, id: \.self) { axis in
                    NumberField(value: Double(garment.center[axis]), axis: axis, labels: ["X", "Z"], fieldLabel: "Center · m") { v in
                        editor.updateGarment { $0.center[axis] = Float(v) }
                    }
                }
            }
            number("Radius · m", Double(garment.radius)) { v in editor.updateGarment { $0.radius = Float(v) } }
            number("Max travel · m", Double(garment.maxDisplacement)) { v in
                editor.updateGarment { $0.maxDisplacement = Float(v) }
            }
            if canRefit {
                Button("Refit lower edge") { editor.bindGarment(to: driver) }
            }
        }
    }
}

private struct GarmentContacts: View {
    @ObservedObject var editor: Editor
    let garment: GarmentSettings
    let joints: [String]
    @State private var selected = 0

    var body: some View {
        let count = garment.capsules.count
        DisclosureGroup("Body contacts  ·  \(count)") {
            if count > 0 {
                let i = min(selected, count - 1)
                let capsule = garment.capsules[i]
                HStack {
                    Stepper("Capsule \(i + 1) of \(count)", value: Binding(get: { i }, set: { selected = $0 }), in: 0...(count - 1))
                    GlyphButton("minus.circle", "Remove capsule") {
                        editor.updateGarment { $0.capsules.remove(at: i) }
                    }
                }
                choice("Joint", value: capsule.joint, options: joints, optional: false) { joint in
                    if let joint { editor.updateGarment { $0.capsules[i].joint = joint } }
                }
                vector("Start · m", D3(capsule.start)) { axis, v in editor.updateGarment { $0.capsules[i].start[axis] = Float(v) } }
                vector("End · m", D3(capsule.end)) { axis, v in editor.updateGarment { $0.capsules[i].end[axis] = Float(v) } }
                number("Radius · m", Double(capsule.radius)) { v in editor.updateGarment { $0.capsules[i].radius = Float(v) } }
            }
            Menu("Add joint capsule") {
                ForEach(joints, id: \.self) { joint in
                    Button(joint) {
                        editor.addGarmentCapsule(at: joint)
                        selected = count
                    }
                }
            }.disabled(count >= 16)
        }
    }
}
#endif
