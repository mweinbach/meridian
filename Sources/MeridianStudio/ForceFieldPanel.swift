#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    /// Attach, update, or remove `forceField` on the selected entity as one undo step.
    @discardableResult func setForceField(_ field: ForceField?, coalesce: String? = nil) -> String? {
        guard let item = entity, item.forceField != field else { return nil }
        var next = item
        next.forceField = field
        let shown = message
        message = nil
        let label = field == nil ? "Remove force field on \(item.id)" : "Edit force field on \(item.id)"
        edit(label, coalesce: coalesce.map { "forceField:\(item.id):\($0)" }) { try $0.upsert(next) }
        defer { message = shown }
        if let refused = message { return refused }
        return nil
    }

    /// Create a new hidden force field entity in front of the camera and select it.
    func addForceField(_ kind: ForceFieldKind = .wind) {
        focusViewport()
        let camera = game.camera
        let position = camera.position + D3(camera.forward * 5)
        var entity = Entity(id: name("Force field"), mesh: "cube", position: position, scale: V3(repeating: 2), hidden: true)
        entity.yaw = -camera.yaw
        entity.forceField = ForceField(kind: kind, strength: kind == .drag ? 2 : 12, falloff: .none, shape: .infinite)
        edit("Add force field") { game in
            try game.upsert(entity)
            showingMission = false
            choose(.entity(entity.id))
            tool = .select
        }
    }
}

/// Inspector section to add, edit, and remove a `ForceField` on any entity.
struct ForceFieldPanel: View {
    @ObservedObject var editor: Editor
    let item: Entity
    @State private var refused: String?

    private func update(_ coalesce: String? = nil, _ mutate: (inout ForceField) -> Void) {
        guard var field = item.forceField else { return }
        mutate(&field)
        refused = editor.setForceField(field, coalesce: coalesce)
    }

    private func strengthLabel(_ field: ForceField) -> String {
        let isAccel = field.resolvedMode == .acceleration
        if field.kind == .drag { return isAccel ? "Drag · 1/s" : "Drag · N·s/m" }
        return isAccel ? "Strength · m/s²" : "Strength · N"
    }

    var body: some View {
        let field = item.forceField
        GroupPanel("Force field", "hurricane", expanded: field != nil) {
            if let field {
                Toggle("Enabled", isOn: Binding(
                    get: { field.isEnabled },
                    set: { on in update("enabled") { $0.enabled = on ? nil : false } }
                )).keyable(editor, .entity(item.id), "forceField.enabled")

                choice("Kind", value: field.kind.rawValue,
                       options: ForceFieldKind.allCases.map(\.rawValue),
                       optional: false, labelWidth: 68) { picked in
                    guard let picked, let next = ForceFieldKind(rawValue: picked) else { return }
                    update("kind") {
                        $0.kind = next
                        if next == .drag && $0.strength < 0 { $0.strength = abs($0.strength) }
                    }
                }

                number(strengthLabel(field), field.strength) { v in
                    update("strength") { $0.strength = $0.kind == .drag ? max(0, v) : v }
                }.keyable(editor, .entity(item.id), "forceField.strength")

                choice("Mode", value: field.resolvedMode.rawValue,
                       options: ForceFieldMode.allCases.map(\.rawValue),
                       optional: false, labelWidth: 68) { picked in
                    guard let picked, let next = ForceFieldMode(rawValue: picked) else { return }
                    update("mode") { $0.mode = next == .acceleration ? nil : next }
                }

                choice("Shape", value: field.shape.rawValue,
                       options: ForceFieldShape.allCases.map(\.rawValue),
                       optional: false, labelWidth: 68) { picked in
                    guard let picked, let next = ForceFieldShape(rawValue: picked) else { return }
                    update("shape") { $0.shape = next }
                }

                choice("Falloff", value: field.falloff.rawValue,
                       options: ForceFalloff.allCases.map(\.rawValue),
                       optional: false, labelWidth: 68) { picked in
                    guard let picked, let next = ForceFalloff(rawValue: picked) else { return }
                    update("falloff") { $0.falloff = next }
                }

                number("Min dist · m", field.resolvedMinDistance) { v in
                    update("minDistance") { $0.minDistance = v }
                }

                HStack(spacing: 6) {
                    Text(field.shape == .sphere ? "Radius · m" : "Max dist · m")
                        .foregroundStyle(field.maxDistance == nil ? Ink.muted : Ink.text)
                    Spacer()
                    NumberField(value: field.maxDistance ?? (field.shape == .sphere ? 5 : 0),
                                fieldLabel: "Max distance") { v in
                        update("maxDistance") { $0.maxDistance = v > 0 ? v : nil }
                    }.frame(width: 92)
                    if field.maxDistance != nil {
                        Button {
                            update("maxDistance") { $0.maxDistance = nil }
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 10)).foregroundStyle(Ink.muted)
                        }.buttonStyle(.plain).help("Clear cutoff (infinite)")
                    }
                }.help("Zero clears the cutoff to infinite (or 5 m default for sphere).")

                if field.kind == .wind || field.kind == .turbulence {
                    if field.kind == .wind {
                        number("Noise", Double(field.resolvedNoise)) { v in
                            update("noise") { $0.noise = v == 0 ? nil : Float(v) }
                        }
                    }
                    number("Frequency · 1/m", Double(field.resolvedNoiseFrequency)) { v in
                        update("noiseFrequency") { $0.noiseFrequency = Float(v) }
                    }
                    number("Speed · 1/s", Double(field.resolvedNoiseSpeed)) { v in
                        update("noiseSpeed") { $0.noiseSpeed = Float(v) }
                    }
                    number("Seed", Double(field.resolvedSeed)) { v in
                        update("seed") { $0.seed = UInt32(max(0, min(Int(UInt32.max), Int(v.rounded())))) }
                    }
                }

                if field.kind == .vortex {
                    number("Inflow", Double(field.resolvedInflow)) { v in
                        update("inflow") { $0.inflow = v == 0 ? nil : Float(v) }
                    }.help("Positive pulls inward toward local +Y; negative pushes outward (-5...5).")
                    number("Lift", Double(field.resolvedLift)) { v in
                        update("lift") { $0.lift = v == 0 ? nil : Float(v) }
                    }.help("Axial push along local +Y (-5...5).")
                }

                Toggle("Affect rigid bodies", isOn: Binding(
                    get: { field.affectsRigid },
                    set: { on in update("affectRigid") { $0.affectRigid = on ? nil : false } }
                ))
                Toggle("Affect deformables", isOn: Binding(
                    get: { field.affectsDeformable },
                    set: { on in update("affectDeformable") { $0.affectDeformable = on ? nil : false } }
                ))

                if let refused {
                    Label(refused, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11)).foregroundStyle(Ink.gold)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button(role: .destructive) {
                    refused = editor.setForceField(nil)
                } label: {
                    Text("Remove Force Field").frame(maxWidth: .infinity)
                }.disabled(editor.playing)
            } else {
                Button {
                    refused = editor.setForceField(ForceField())
                } label: {
                    Text("Add Force Field").frame(maxWidth: .infinity)
                }.disabled(editor.playing)
            }
        }
        .controlSize(.small)
        .onChange(of: item.id) { refused = nil }
    }
}
#endif
