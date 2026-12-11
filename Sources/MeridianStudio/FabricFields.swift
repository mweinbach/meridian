#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    func setClosedHem(_ enabled: Bool) {
        modify { $0.cloth?.closedHem = enabled ? true : nil }
    }

    /// Presets replace material properties without changing solver quality or pinning.
    func setFabric(_ preset: FabricSettings.Preset?) {
        modify { item in
            let prior = item.cloth?.fabric
            item.cloth?.fabric = preset.map {
                FabricSettings(preset: $0, substeps: prior?.substeps ?? 2, selfCollision: prior?.selfCollision ?? false)
            }
        }
    }

    func updateFabric(_ change: (inout FabricSettings) -> Void) {
        guard var fabric = entity?.cloth?.fabric else { return }
        change(&fabric)
        guard fabric.isValid else {
            message = "Use 10–5,000 g/m², 0.1–50 mm and folds within ±180°. Compliance ranges from 0 to 1, or 0 to 1,000 for bending."
            return
        }
        modify { $0.cloth?.fabric = fabric }
    }

    func setFoldCount(_ count: Int, for field: WritableKeyPath<FabricSettings, [Float]?> = \.foldProfile) {
        updateFabric { fabric in
            var turns = Array((fabric[keyPath: field] ?? []).prefix(count))
            while turns.count < count { turns.append(-(turns.last ?? 1)) }
            fabric[keyPath: field] = turns.isEmpty ? nil : turns
        }
    }

    func setFoldTurn(_ index: Int, degrees: Double, for field: WritableKeyPath<FabricSettings, [Float]?> = \.foldProfile) {
        // A row can resign focus after the stepper has removed its band.
        guard entity?.cloth?.fabric?[keyPath: field]?.indices.contains(index) == true else { return }
        updateFabric { $0[keyPath: field]?[index] = Float(degrees * .pi / 180) }
    }
}

extension Inspector {
    @ViewBuilder func fabricFields(_ fabric: FabricSettings, id: String) -> some View {
        let game = editor.game
        let wetness = fabric.absorbency == 0 ? 0 : (game.clothSaturation(id)
            ?? game.presentedEntity(id).flatMap { game.weather(at: $0.position)?.wetness } ?? 0)
        let density = fabric.arealDensity(at: wetness) * 1_000
        Text("\(density, specifier: "%.1f") g/m²  ·  \(wetness, format: .percent.precision(.fractionLength(0))) saturated")
            .font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
        Stepper("Substeps  \(fabric.substeps)", value: Binding(get: { fabric.substeps }, set: { v in
            editor.updateFabric { $0.substeps = v }
        }), in: 1...4).controlSize(.small)
        Toggle("Self-collision", isOn: Binding(get: { fabric.selfCollision }, set: { on in
            editor.updateFabric { $0.selfCollision = on }
        })).controlSize(.small)
        DisclosureGroup("Shape at rest") {
            foldFields("Across", fabric, \.foldProfile)
            foldFields("Along", fabric, \.dropProfile)
        }.controlSize(.small)
        DisclosureGroup("Material overrides") {
            fabricNumber("Dry mass · g/m²", fabric, \.arealDensity, scale: 1_000)
            fabricNumber("Fibre · kg/m³", fabric, \.fiberDensity)
                .help("Density of the solid fibres. Pores fill with water when submerged.")
            fabricNumber("Thickness · mm", fabric, \.thickness, scale: 1_000)
            slider("Drag", fabric.drag, maximum: 3) { v in editor.updateFabric { $0.drag = v } }
            slider("Absorbency", fabric.absorbency, maximum: 3) { v in editor.updateFabric { $0.absorbency = v } }
                .help("Kilograms of water retained per kilogram of dry fabric.")
            slider("Friction", fabric.friction, maximum: 2) { v in editor.updateFabric { $0.friction = v } }
            Text("Compliance").panelHeading()
            fabricNumber("Warp · m/N", fabric, \.warpCompliance)
            fabricNumber("Weft · m/N", fabric, \.weftCompliance)
            fabricNumber("Shear · m/N", fabric, \.shearCompliance)
            fabricNumber("Bend · m/N", fabric, \.bendCompliance)
            Button("Reset to \(fabric.preset.rawValue)") { editor.setFabric(fabric.preset) }
        }.controlSize(.small)
    }

    @ViewBuilder private func foldFields(_ label: String, _ fabric: FabricSettings,
                                         _ field: WritableKeyPath<FabricSettings, [Float]?>) -> some View {
        let profile = fabric[keyPath: field] ?? []
        Stepper("\(label)  \(profile.count)", value: Binding(get: { profile.count }, set: { count in
            editor.setFoldCount(count, for: field)
        }), in: 0...4)
            .help("Each band bends through its signed angle at rest. Zero bands leaves this direction flat.")
        ForEach(profile.indices, id: \.self) { index in
            number("Turn \(index + 1) · °", Double(profile[index]) * 180 / .pi) { degrees in
                editor.setFoldTurn(index, degrees: degrees, for: field)
            }
        }
    }

    private func fabricNumber(_ label: String, _ fabric: FabricSettings, _ key: WritableKeyPath<FabricSettings, Float>,
                              scale: Float = 1) -> some View {
        number(label, Double(fabric[keyPath: key] * scale)) { v in
            editor.updateFabric { $0[keyPath: key] = Float(v) / scale }
        }
    }
}
#endif
