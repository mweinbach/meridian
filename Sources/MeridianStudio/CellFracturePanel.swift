#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    /// Fracture the selected entity in one undoable step. Returns an error message on refusal.
    @discardableResult func fractureSelected(
        options: CellFractureOptions,
        density: Float? = nil,
        bondStrength: Double? = nil,
        bondTorque: Double? = nil,
        bondMaterial: BondMaterial? = nil,
        keepSource: Bool = false,
        dynamic: Bool = true
    ) -> (result: CellFractureEntityResult?, error: String?) {
        guard let item = entity else { return (nil, "No entity selected") }
        let shown = message
        message = nil
        var outcome: CellFractureEntityResult?
        edit("Cell fracture \(item.id)") { game in
            let res = try game.fractureEntity(
                item.id,
                options: options,
                density: density,
                bondStrength: bondStrength,
                bondTorque: bondTorque,
                bondMaterial: bondMaterial,
                keepSource: keepSource,
                dynamic: dynamic
            )
            outcome = res
            if !keepSource, let first = res.shards.first {
                choose(.entity(first))
            }
        }
        defer { message = shown }
        if let refused = message { return (nil, refused) }
        return (outcome, nil)
    }

    /// Attach, update, or clear `cellFracture` on the selected entity as one undo step.
    @discardableResult func setCellFracture(_ trigger: CellFractureTrigger?, coalesce: String? = nil) -> String? {
        guard let item = entity, item.cellFracture != trigger else { return nil }
        var next = item
        next.cellFracture = trigger
        let shown = message
        message = nil
        let label = trigger == nil ? "Clear break on impact on \(item.id)" : "Edit cell fracture on \(item.id)"
        edit(label, coalesce: coalesce.map { "cellFracture:\(item.id):\($0)" }) { try $0.upsert(next) }
        defer { message = shown }
        if let refused = message { return refused }
        return nil
    }
}

/// Inspector section for Voronoi cell fracture and impact-triggered shattering on mesh/shape entities.
struct CellFracturePanel: View {
    @ObservedObject var editor: Editor
    let item: Entity

    @State private var count: Int = 16
    @State private var seed: Int = 1
    @State private var distribution: CellFractureOptions.Distribution = .uniform
    @State private var relaxIterations: Int = 0
    @State private var margin: Double = 0
    @State private var interiorMaterial: String? = nil
    @State private var density: Double = 1000
    @State private var bondStrength: Double = 0
    @State private var bondTorque: Double = 0
    @State private var bondMaterial: BondMaterial?
    @State private var dynamicShards: Bool = true
    @State private var keepSource: Bool = false
    @State private var threshold: Double = 10
    @State private var status: String? = nil
    @State private var isError: Bool = false
    @State private var syncedID: String = ""

    static func shows(_ item: Entity) -> Bool {
        !item.isFluid && item.fracture == nil && item.deformable == nil &&
            item.cloth == nil && item.hair == nil && item.camera == nil
    }

    private var materialOptions: [String] {
        Set(editor.game.visualMaterials.keys).union(VisualMaterial.presets.keys).sorted()
    }

    private func currentOptions() -> CellFractureOptions {
        CellFractureOptions(
            count: count,
            seed: UInt32(max(0, min(Int(UInt32.max), seed))),
            distribution: distribution,
            relaxIterations: relaxIterations > 0 ? relaxIterations : nil,
            margin: margin > 0 ? margin : nil,
            interiorMaterial: interiorMaterial
        )
    }

    private func syncFromEntity() {
        syncedID = item.id
        status = nil
        isError = false
        bondMaterial = item.cellFracture?.bondMaterial
        guard let trigger = item.cellFracture else { return }
        count = trigger.options.count
        seed = Int(trigger.options.seed)
        distribution = trigger.options.distribution
        relaxIterations = trigger.options.resolvedRelaxIterations
        margin = trigger.options.resolvedMargin
        interiorMaterial = trigger.options.interiorMaterial
        density = Double(trigger.density ?? 1000)
        bondStrength = trigger.bondStrength ?? 0
        bondTorque = trigger.bondTorque ?? 0
        threshold = trigger.threshold
    }

    private func pushTriggerIfEnabled(coalesce: String? = nil) {
        guard item.cellFracture != nil else { return }
        let trigger = CellFractureTrigger(
            options: currentOptions(),
            threshold: max(1e-6, threshold),
            density: Float(density),
            bondStrength: bondStrength > 0 ? bondStrength : nil,
            bondTorque: bondTorque > 0 ? bondTorque : nil,
            bondMaterial: bondMaterial,
            prefix: item.cellFracture?.prefix
        )
        if let err = editor.setCellFracture(trigger, coalesce: coalesce) {
            status = err
            isError = true
        } else {
            status = nil
            isError = false
        }
    }

    var body: some View {
        GroupPanel("Cell fracture", "square.grid.3x3.topleft.filled", expanded: item.cellFracture != nil) {
            number("Count", Double(count)) { v in
                count = max(2, min(256, Int(v.rounded())))
                pushTriggerIfEnabled(coalesce: "count")
            }
            number("Seed", Double(seed)) { v in
                seed = max(0, min(Int(UInt32.max), Int(v.rounded())))
                pushTriggerIfEnabled(coalesce: "seed")
            }
            choice("Pattern", value: distribution.rawValue.capitalized,
                   options: CellFractureOptions.Distribution.allCases.map { $0.rawValue.capitalized },
                   optional: false, labelWidth: 68) { picked in
                if let picked, let next = CellFractureOptions.Distribution(rawValue: picked.lowercased()) {
                    distribution = next
                    pushTriggerIfEnabled(coalesce: "distribution")
                }
            }
            number("Relax", Double(relaxIterations)) { v in
                relaxIterations = max(0, min(5, Int(v.rounded())))
                pushTriggerIfEnabled(coalesce: "relax")
            }.help("Lloyd centroid relaxation iterations (0...5).")
            number("Margin", margin) { v in
                margin = max(0, min(0.05, v))
                pushTriggerIfEnabled(coalesce: "margin")
            }.help("Cut-plane inset as a fraction of the mesh's longest extent (0...0.05).")
            choice("Interior", value: interiorMaterial, options: materialOptions,
                   optional: true, fallback: "Same as exterior", labelWidth: 68) { picked in
                interiorMaterial = picked
                pushTriggerIfEnabled(coalesce: "interior")
            }
            number("Density · kg/m³", density) { v in
                density = max(0.001, min(1e6, v))
                pushTriggerIfEnabled(coalesce: "density")
            }
            number("Bond · N/m²", bondStrength) { v in
                bondStrength = max(0, min(1e15, v))
                pushTriggerIfEnabled(coalesce: "bondStrength")
            }.help("Glue stress (0 = unglued). Multiplied by shared cut-face area for Joint.breakForce.")
            number("Torque · N·m/m²", bondTorque) { v in
                bondTorque = max(0, min(1e15, v))
                pushTriggerIfEnabled(coalesce: "bondTorque")
            }.help("Glue torque strength (0 = unlimited). Multiplied by shared cut-face area for Joint.breakTorque.")

            if bondStrength > 0 || bondTorque > 0 || bondMaterial != nil {
                BondMaterialFields(material: bondMaterial) { next in
                    bondMaterial = next
                    pushTriggerIfEnabled(coalesce: "bondMaterial")
                }
            }

            Toggle("Dynamic shards", isOn: $dynamicShards)
            Toggle("Keep source", isOn: $keepSource)

            Button {
                let (res, err) = editor.fractureSelected(
                    options: currentOptions(),
                    density: Float(density),
                    bondStrength: bondStrength > 0 ? bondStrength : nil,
                    bondTorque: bondTorque > 0 ? bondTorque : nil,
                    bondMaterial: bondMaterial,
                    keepSource: keepSource,
                    dynamic: dynamicShards
                )
                if let err {
                    status = err
                    isError = true
                } else if let res {
                    status = "Created \(res.shards.count) shards (\(res.joints.count) bonds)"
                    isError = false
                }
            } label: {
                Text("Fracture Now").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(editor.playing)

            Divider()

            Toggle("Break on impact", isOn: Binding(
                get: { item.cellFracture != nil },
                set: { on in
                    if on {
                        let trigger = CellFractureTrigger(
                            options: currentOptions(),
                            threshold: max(1e-6, threshold),
                            density: Float(density),
                            bondStrength: bondStrength > 0 ? bondStrength : nil,
                            bondTorque: bondTorque > 0 ? bondTorque : nil,
                            bondMaterial: bondMaterial
                        )
                        if let err = editor.setCellFracture(trigger) {
                            status = err; isError = true
                        } else {
                            status = nil; isError = false
                        }
                    } else {
                        _ = editor.setCellFracture(nil)
                        status = nil; isError = false
                    }
                }
            )).disabled(editor.playing)

            if item.cellFracture != nil {
                number("Threshold · N·s", threshold) { v in
                    threshold = max(1e-6, min(1e15, v))
                    pushTriggerIfEnabled(coalesce: "threshold")
                }.help("Collision impact impulse (N·s) required to shatter the entity.")
            }

            if let status {
                Label(status, systemImage: isError ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(isError ? Ink.gold : Ink.mint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
        .onAppear { syncFromEntity() }
        .onChange(of: item.id) { syncFromEntity() }
    }
}
#endif
