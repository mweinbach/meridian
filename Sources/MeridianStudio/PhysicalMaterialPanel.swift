#if os(macOS)
import Meridian
import SwiftUI

extension Editor {
    var physicalMaterialKeys: [String] {
        FootstepSurface.allCases.map(\.rawValue) + game.physicalMaterials.keys.sorted()
    }

    func bindPhysicalMaterial(_ name: String?) {
        modify { item in
            item.physicalMaterial = name
            // A material on the color map can still supply its density.
            if game.physicalMaterialName(of: item) == nil { item.body?.solidFraction = nil }
        }
    }

    /// Copy a preset or the selected object's resolved properties and assign
    /// the new material in one document revision. Presets are never modified.
    @discardableResult
    func copyPhysicalMaterial(named name: String, from libraryKey: String? = nil) -> String? {
        guard !playing else { return nil }
        focusViewport()
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.count <= 160, game.physicalMaterial(named: key) == nil else {
            message = "Choose an unused material name of 1 to 160 characters."
            return nil
        }
        let selected = libraryKey == nil ? entity : nil
        let source = selected.map { game.physicalMaterial(of: $0) } ?? libraryKey.flatMap(game.physicalMaterial(named:))
        guard let source else { return nil }
        edit { game in
            try game.setPhysicalMaterial(source, named: key)
            if var selected {
                selected.physicalMaterial = key
                try game.upsert(selected)
            }
        }
        return game.physicalMaterials[key] == nil ? nil : key
    }

    func updatePhysicalMaterial(_ key: String, change: (inout PhysicalMaterial) -> Void) {
        guard var material = game.physicalMaterials[key] else { return }
        change(&material)
        guard material != game.physicalMaterials[key] else { return }
        guard material.isValid else { message = "Check the physical material values and their units."; return }
        edit { game in
            do { try game.setPhysicalMaterial(material, named: key) }
            catch SceneError.invalidEntity(let id, let reason) {
                throw StudioError.message(reason.map { "“\(id)”: \($0)." }
                    ?? "The new density would put the mass of \(id) outside 0.001–1,000,000 kg.")
            }
        }
    }

    func setSolidPercent(_ percent: Double?) {
        guard var item = entity, item.body?.kind == .dynamic, game.physicalMaterialName(of: item) != nil else { return }
        if let percent {
            guard percent > 0, percent <= 100 else { message = "Use a solid volume greater than 0% and at most 100%."; return }
        }
        let fraction = percent.map { Float($0 / 100) }
        guard item.body?.solidFraction != fraction else { return }
        item.body?.solidFraction = fraction
        edit { game in
            do { try game.upsert(item) }
            catch SceneError.invalidEntity(let id, let reason) {
                throw StudioError.message(reason.map { "“\(id)”: \($0)." }
                    ?? "Choose a solid volume that gives a mass between 0.001 and 1,000,000 kg.")
            }
        }
    }

    func setRecordedAudio(_ enabled: Bool) {
        guard enabled != game.usesRecordedAudio else { return }
        if testingPhysics {
            game.usesRecordedAudio = enabled
            objectWillChange.send()
        } else { edit { $0.usesRecordedAudio = enabled } }
    }

    func setFootwear(_ key: String?) {
        guard key != game.footwear else { return }
        edit { try $0.setFootwear(key) }
    }
}

struct PhysicalMaterialPanel: View {
    @ObservedObject var editor: Editor
    let item: Entity?
    @State private var libraryKey = FootstepSurface.wood.rawValue
    @State private var name = ""

    var body: some View {
        let game = editor.game
        let library = game.physicalMaterial(named: libraryKey) == nil ? FootstepSurface.wood.rawValue : libraryKey
        let key = item == nil ? library : item.flatMap(game.physicalMaterialName(of:))
        let material = item.map { game.physicalMaterial(of: $0) } ?? game.physicalMaterial(named: library)
        let auto = item.map { e in
            if let name = e.texture.flatMap({ game.meridianAssets[$0]?.physicalMaterial }) { return "Texture · " + name }
            return "Auto · " + game.surfaceMaterial(of: e).rawValue
        } ?? "Automatic"
        GroupPanel(item == nil ? "Physical materials" : "Physical material", "cube.transparent",
                   expanded: item != nil && key != nil) {
            choice("Material", value: item == nil ? library : item?.physicalMaterial, options: editor.physicalMaterialKeys,
                   optional: item != nil, fallback: auto) { value in
                if item != nil { editor.bindPhysicalMaterial(value) }
                else if let value { libraryKey = value }
            }
            if let material {
                if let e = item {
                    number("Wall thickness · mm", 1000 * Double(e.wallThickness ?? 0)) { value in
                        editor.modify { $0.wallThickness = value == 0 ? nil : Float(value / 1000) }
                    }.help("Zero for a solid. A hollow wall changes inertia, derived mass and vibration.")
                    if !e.isFluid {
                        DisclosureGroup("Vibration") { vibrationFields(e) }
                    }
                }
                let shared = key.flatMap { game.physicalMaterials[$0] == nil ? nil : $0 }
                properties(material)
                if let body = item?.body, body.kind == .dynamic, key != nil {
                    number("Solid volume · %", Double(body.solidFraction ?? 0) * 100) { value in
                        editor.setSolidPercent(value == 0 ? nil : value)
                    }.help("Use 100 for a solid collider, a smaller percentage for a shell or 0 for manual mass.")
                    if body.solidFraction != nil {
                        Text("Derived mass · \(body.mass, specifier: "%.6g") kg")
                            .font(.caption.monospacedDigit()).foregroundStyle(Ink.mint)
                    } else {
                        Text("0% keeps manual mass. Use 100% for a solid body.")
                            .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let shared {
                    let count = game.entities.values.lazy.filter { game.physicalMaterialName(of: $0) == shared }.count
                    let boundAsset = game.meridianAssets.values.contains { $0.physicalMaterial == shared }
                    let footwear = game.footwear == shared
                    Text("Bound objects · \(count)\(footwear ? "    Also used by footwear" : "")")
                        .font(.caption).foregroundStyle(Ink.muted)
                    if item == nil && count == 0 && !footwear && !boundAsset {
                        Button("Remove unused material") { editor.edit { try $0.setPhysicalMaterial(nil, named: shared) } }
                    }
                }
                DisclosureGroup(shared == nil ? "Properties" : "Edit shared properties") {
                    PhysicalMaterialFields(editor: editor, key: shared, material: material)
                }
                HStack {
                    TextField("New material name", text: $name)
                    Button(item == nil ? "Make copy" : "Copy and bind") {
                        if let copy = editor.copyPhysicalMaterial(named: name, from: item == nil ? key : nil) {
                            libraryKey = copy
                            name = ""
                        }
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }.controlSize(.small)
    }

    private func properties(_ material: PhysicalMaterial) -> some View {
        let sole = editor.game.footwearMaterial
        let dry = ContactMaterial(sole, material), wet = ContactMaterial(sole, material, wetness: 1)
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(material.density, specifier: "%.5g") kg/m³   ·   Wave \(material.waveSpeed, specifier: "%.4g") m/s")
                .help("Density and estimated longitudinal wave speed.")
            Text("Sole friction · \(dry.friction, specifier: "%.2f") dry · \(wet.friction, specifier: "%.2f") wet")
            Text("Contact transmission · \(dry.transmission * 100, specifier: "%.1f")%")
                .help("Estimated energy transfer at the interface with the selected footwear.")
        }.font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
    }
}

extension PhysicalMaterialPanel {
    @ViewBuilder private func vibrationFields(_ item: Entity) -> some View {
        let solid = "Closed solid", sheet = "Thin sheet"
        let current = item.vibration.map { ($0.shell ?? (item.wallThickness != nil)) ? sheet : solid }
        choice("Method", value: current, options: item.wallThickness == nil ? [solid] : [solid, sheet],
               fallback: "Analytic") { selected in
            editor.modify { e in
                e.vibration = selected.map { name in
                    var setting = e.vibration ?? Vibration()
                    setting.shell = name == sheet
                    return setting
                }
            }
        }.help("A closed solid needs watertight geometry. For a midsurface, set wall thickness first.")
        if let request = item.vibration {
            choice("Shape", value: request.mesh, options: editor.game.meshNames, fallback: "Object mesh") { key in
                editor.modify { $0.vibration?.mesh = key }
            }.help("A simpler connected proxy must share this object's pivot and units.")
            Stepper("Order  \(request.order)", value: Binding(get: { request.order }, set: { order in
                editor.modify { $0.vibration?.order = order }
            }), in: 2...MeshModes.maximumOrder)
            Stepper("Modes  \(request.modes ?? 8)", value: Binding(get: { request.modes ?? 8 }, set: { count in
                editor.modify { $0.vibration?.modes = count == 8 ? nil : count }
            }), in: 1...MeshModes.maximumModes)
                .help("Repeated frequencies share one playback band. Solve more modes to hear higher partials.")
            if let response = editor.game.vibrationReport(item.id) {
                let modes = response.frequenciesHz.prefix(4).map { String(format: "%.1f", $0) }.joined(separator: " · ")
                Text("\(modes) Hz").foregroundStyle(Ink.mint).fixedSize(horizontal: false, vertical: true)
                if let check = response.refinement, let change = check.relativeFrequencyChanges.first {
                    Text("First mode \(change, format: .percent.precision(.fractionLength(2))) vs order \(check.referenceOrder)")
                        .foregroundStyle(Ink.muted)
                        .help("Change in the lowest frequency on the same mesh. Large changes indicate the shape needs more bending detail.")
                }
                Text("\(response.triangles) faces · \(response.mass, specifier: "%.4g") kg")
                    .help("Mass of the vibrating geometry. Rigid motion uses the body mass above.")
            }
        }
    }
}

struct PreviewImpactReadout: View {
    let event: ContactSoundEvent?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let event {
                let hit = event.excitation
                let peak = hit.peakForce >= 1000 ? String(format: "%.4g kN", hit.peakForce / 1000)
                                                 : String(format: "%.4g N", hit.peakForce)
                Text("Hit at tick \(event.tick) · \(event.a.isEmpty ? "Terrain" : event.a) / \(event.b.isEmpty ? "Terrain" : event.b)")
                    .foregroundStyle(Ink.mint).truncationMode(.middle)
                Text("Impact \(hit.impactEnergy, specifier: "%.3g") J  ·  Friction \(hit.frictionWork, specifier: "%.3g") J")
                Text("Peak \(peak)  ·  \(hit.duration * 1000, specifier: "%.3g") ms")
            } else { Text("Waiting for an impact") }
        }.lineLimit(1).minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48, alignment: .topLeading)
            .help("Latest impact energy and friction work from the contact solver, with the estimated peak force and pulse duration used for sound.")
    }
}

struct PhysicalMaterialFields: View {
    let editor: Editor
    let key: String?
    let material: PhysicalMaterial

    var body: some View {
        VStack(spacing: 7) {
            field("Density · kg/m³", \.density, range: 0.01...50_000)
            field("Young’s modulus · MPa", \.youngModulus, scale: 1e-6, range: 0.0001...2e6)
            field("Poisson’s ratio", \.poissonRatio, range: -0.99...0.5)
            field("Loss factor", \.lossFactor)
            field("Friction", \.friction)
            field("Restitution", \.restitution)
            field("RMS relief · µm", \.roughness, scale: 1e6, range: 0...100_000)
                .help("Physical surface height variation. Shader roughness is controlled separately.")
            field("Porosity · %", \.porosity, scale: 100, range: 0...100)
        }.padding(.top, 5)
    }

    @ViewBuilder private func field(_ title: String, _ property: WritableKeyPath<PhysicalMaterial, Double>,
                                    scale: Double = 1, range: ClosedRange<Double> = 0...1) -> some View {
        let displayed = material[keyPath: property] * scale
        if let key {
            number(title, displayed) { v in
                guard range.contains(v) else {
                    editor.message = "\(title) accepts values from \(range.lowerBound) to \(range.upperBound)."
                    return
                }
                editor.updatePhysicalMaterial(key) { $0[keyPath: property] = v / scale }
            }
        } else {
            LabeledContent(title, value: String(format: "%.6g", displayed)).monospacedDigit()
        }
    }
}
#endif
