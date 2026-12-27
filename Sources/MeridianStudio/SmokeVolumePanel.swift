#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import UniformTypeIdentifiers

extension Editor {
    /// Attach, update, or remove `smokeVolume` on the selected entity as one undo step.
    @discardableResult func setSmokeVolume(_ volume: SmokeVolume?, coalesce: String? = nil) -> String? {
        guard let item = entity, item.smokeVolume != volume else { return nil }
        var next = item
        next.smokeVolume = volume
        let shown = message
        message = nil
        let label = volume == nil ? "Remove smoke volume on \(item.id)" : "Edit smoke volume on \(item.id)"
        edit(label, coalesce: coalesce.map { "smokeVolume:\(item.id):\($0)" }) { try $0.upsert(next) }
        defer { message = shown }
        return message
    }

    /// Attach, update, or remove `smokeEmitter` on the selected entity as one undo step.
    @discardableResult func setSmokeEmitter(_ emitter: SmokeEmitter?, coalesce: String? = nil) -> String? {
        guard let item = entity, item.smokeEmitter != emitter else { return nil }
        var next = item
        next.smokeEmitter = emitter
        let shown = message
        message = nil
        let label = emitter == nil ? "Remove smoke emitter on \(item.id)" : "Edit smoke emitter on \(item.id)"
        edit(label, coalesce: coalesce.map { "smokeEmitter:\(item.id):\($0)" }) { try $0.upsert(next) }
        defer { message = shown }
        return message
    }

    /// Clear transient voxel buffers for the selected smoke domain.
    func resetSelectedSmokeVolume() {
        guard let id = entity?.id, entity?.smokeVolume != nil else { return }
        game.resetSmokeVolume(id)
        objectWillChange.send()
    }

    /// Open a save panel and export the selected smoke domain to an OpenVDB `.vdb` file.
    func exportSelectedSmokeVDBPanel() {
        guard let id = entity?.id, entity?.smokeVolume != nil else { return }
        focusViewport()
        finishGesture()
        let panel = NSSavePanel()
        panel.title = "Export Smoke Domain as OpenVDB"
        if let vdbType = UTType(filenameExtension: "vdb") {
            panel.allowedContentTypes = [vdbType]
        }
        panel.allowsOtherFileTypes = false
        panel.nameFieldStringValue = id + ".vdb"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let target = url.pathExtension.lowercased() == "vdb" ? url : url.appendingPathExtension("vdb")
        do {
            let report = try game.exportSmokeVDB(entity: id, to: target)
            message = "Exported \(target.lastPathComponent) · \(report.grids.count) grid\(report.grids.count == 1 ? "" : "s"), \(report.leafNodes) leaf node\(report.leafNodes == 1 ? "" : "s")."
        } catch {
            report(error)
        }
    }

    /// Create a new smoke domain entity (4x4x4 box) and select it.
    func addSmokeDomain() {
        focusViewport()
        var entity = Entity(id: name("Smoke domain"), mesh: "cube", position: D3(0, 2, 0), scale: V3(4, 4, 4))
        entity.smokeVolume = SmokeVolume()
        edit("Add smoke domain") { game in
            try game.upsert(entity)
            showingMission = false
            choose(.entity(entity.id))
            tool = .select
        }
    }

    /// Create a new hidden smoke emitter entity (sphere) and select it.
    func addSmokeEmitter() {
        focusViewport()
        var entity = Entity(id: name("Smoke emitter"), mesh: "sphere", position: D3(0, 0.6, 0),
                            scale: V3(0.8, 0.8, 0.8), hidden: true)
        entity.smokeEmitter = SmokeEmitter()
        edit("Add smoke emitter") { game in
            try game.upsert(entity)
            showingMission = false
            choose(.entity(entity.id))
            tool = .select
        }
    }
}

/// Inspector sections to add, edit, reset, and remove `SmokeVolume` and `SmokeEmitter` on any entity.
struct SmokeVolumePanel: View {
    @ObservedObject var editor: Editor
    let item: Entity
    @State private var volumeRefused: String?
    @State private var emitterRefused: String?

    private func updateVolume(_ coalesce: String? = nil, _ mutate: (inout SmokeVolume) -> Void) {
        guard var vol = item.smokeVolume else { return }
        mutate(&vol)
        volumeRefused = editor.setSmokeVolume(vol, coalesce: coalesce)
    }

    private func updateEmitter(_ coalesce: String? = nil, _ mutate: (inout SmokeEmitter) -> Void) {
        guard var em = item.smokeEmitter else { return }
        mutate(&em)
        emitterRefused = editor.setSmokeEmitter(em, coalesce: coalesce)
    }

    private func linearColorPicker(_ title: String, value: V3, set: @escaping (V3) -> Void) -> some View {
        let swatch = Color(.sRGBLinear, red: Double(value.x), green: Double(value.y), blue: Double(value.z), opacity: 1)
        return ColorPicker(title, selection: Binding(
            get: { swatch },
            set: { picked in
                if let rgb = NSColor(picked).usingColorSpace(.genericRGB) {
                    set(V3(Float(pow(max(0, rgb.redComponent), 2.2)),
                           Float(pow(max(0, rgb.greenComponent), 2.2)),
                           Float(pow(max(0, rgb.blueComponent), 2.2))))
                }
            }
        ), supportsOpacity: false)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.muted).padding(.top, 4)
    }

    var body: some View {
        VStack(spacing: 8) {
            GroupPanel("Smoke domain", "cloud.fill", expanded: item.smokeVolume != nil) {
                if let vol = item.smokeVolume {
                    Toggle("Enabled", isOn: Binding(
                        get: { vol.isEnabled },
                        set: { on in updateVolume("enabled") { $0.enabled = on ? nil : false } }
                    ))
                    choice("Kind", value: vol.kind.rawValue,
                           options: SmokeVolumeKind.allCases.map(\.rawValue),
                           optional: false, labelWidth: 68) { picked in
                        guard let picked, let next = SmokeVolumeKind(rawValue: picked) else { return }
                        updateVolume("kind") { $0.kind = next }
                    }
                    vector("Resolution", D3(Double(vol.nx), Double(vol.ny), Double(vol.nz)), ["X", "Y", "Z"]) { axis, v in
                        let range = SmokeVolume.axisRange
                        let clamped = Int(max(Double(range.lowerBound), min(Double(range.upperBound), v.rounded())))
                        updateVolume("resolution") {
                            if $0.resolution.count != 3 { $0.resolution = [32, 32, 32] }
                            $0.resolution[axis] = clamped
                        }
                    }

                    Text("\(vol.cellCount) cells · \((vol.solverBytes + 1_048_575) / 1_048_576) MiB solver · up to \(vol.maximumPressureIterations) pressure iters")
                        .font(.caption).foregroundStyle(Ink.muted)
                    if vol.isHighResolution {
                        Text("Large grid. Bake offline for smooth playback.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if let work = editor.game.smokeBrickReport(item.id) {
                        Text("8³ bricks · \(work.occupiedBricks) occupied · \(work.transportBricks)/\(work.totalBricks) advected · \((work.scalarScratchBytes + 1023) / 1024) KiB correction")
                            .font(.caption).foregroundStyle(.secondary)
                    }

                    sectionLabel("Simulation")
                    number("Buoyancy", Double(vol.buoyancy)) { v in updateVolume("buoyancy") { $0.buoyancy = Float(v) } }
                    number("Smoke weight", Double(vol.smokeWeight)) { v in updateVolume("smokeWeight") { $0.smokeWeight = Float(v) } }
                    number("Vorticity", Double(vol.vorticity)) { v in updateVolume("vorticity") { $0.vorticity = Float(v) } }
                    number("Dissolve · 1/s", Double(vol.dissolve)) { v in updateVolume("dissolve") { $0.dissolve = Float(v) } }
                    number("Cooling · 1/s", Double(vol.cooling)) { v in updateVolume("cooling") { $0.cooling = Float(v) } }
                    number("Viscosity", Double(vol.viscosity)) { v in updateVolume("viscosity") { $0.viscosity = Float(v) } }
                    number("Diffusion", Double(vol.diffusion)) { v in updateVolume("diffusion") { $0.diffusion = Float(v) } }
                    number("Pressure iters", Double(vol.pressureIterations)) { v in
                        updateVolume("pressureIterations") { $0.pressureIterations = Int(v.rounded()) }
                    }
                    number("Drag strength", Double(vol.resolvedDragStrength)) { v in
                        updateVolume("dragStrength") { $0.dragStrength = v <= 0 ? nil : Float(v) }
                    }
                    Toggle("Open bounds", isOn: Binding(
                        get: { vol.openBounds },
                        set: { on in updateVolume("openBounds") { $0.openBounds = on } }
                    ))
                    if vol.openBounds {
                        Toggle("Closed floor", isOn: Binding(
                            get: { vol.closedFloor == true },
                            set: { on in updateVolume("closedFloor") { $0.closedFloor = on ? true : nil } }
                        ))
                    }

                    sectionLabel("Combustion")
                    number("Burn rate · 1/s", Double(vol.burnRate)) { v in updateVolume("burnRate") { $0.burnRate = Float(v) } }
                    number("Heat release", Double(vol.heatRelease)) { v in updateVolume("heatRelease") { $0.heatRelease = Float(v) } }
                    number("Soot yield", Double(vol.sootYield)) { v in updateVolume("sootYield") { $0.sootYield = Float(v) } }

                    sectionLabel("Shading")
                    linearColorPicker("Smoke color", value: vol.color) { c in
                        updateVolume("color") { $0.color = c.clamped(lowerBound: .zero, upperBound: V3(repeating: 1)) }
                    }
                    number("Density scale", Double(vol.densityScale)) { v in updateVolume("densityScale") { $0.densityScale = Float(v) } }
                    number("Anisotropy · g", Double(vol.anisotropy)) { v in updateVolume("anisotropy") { $0.anisotropy = Float(v) } }
                    number("Emission", Double(vol.emissionStrength)) { v in updateVolume("emissionStrength") { $0.emissionStrength = Float(v) } }
                    Picker("Fire lighting", selection: Binding(
                        get: { vol.fireLighting ?? .off },
                        set: { mode in updateVolume("fireLighting") { $0.fireLighting = mode == .off ? nil : mode } }
                    )) {
                        Text("Off").tag(SmokeFireLighting.off)
                        Text("Live · 1 light").tag(SmokeFireLighting.live)
                        Text("Offline · up to 4 lights").tag(SmokeFireLighting.offline)
                    }
                    linearColorPicker("Blackbody tint", value: vol.resolvedBlackbodyTint.clamped(lowerBound: .zero, upperBound: V3(repeating: 1))) { c in
                        updateVolume("blackbodyTint") { $0.blackbodyTint = c }
                    }
                    number("Min temp · K", Double(vol.resolvedMinKelvin)) { v in
                        updateVolume("tempMin") { $0.temperatureRange = [Float(v), max(Float(v) + 1, $0.resolvedMaxKelvin)] }
                    }
                    number("Max temp · K", Double(vol.resolvedMaxKelvin)) { v in
                        updateVolume("tempMax") { $0.temperatureRange = [$0.resolvedMinKelvin, max($0.resolvedMinKelvin + 1, Float(v))] }
                    }
                    number("Step size · vox", Double(vol.resolvedStepSize)) { v in
                        updateVolume("stepSize") { $0.stepSize = Float(v) }
                    }
                    number("Ambient fog", Double(vol.resolvedAmbientDensity)) { v in
                        updateVolume("ambientDensity") { $0.ambientDensity = v <= 0 ? nil : Float(v) }
                    }
                    if vol.resolvedAmbientDensity > 0 {
                        number("Fog noise", Double(vol.resolvedNoiseAmount)) { v in
                            updateVolume("noiseAmount") { $0.noiseAmount = v <= 0 ? nil : Float(v) }
                        }
                        number("Fog scale", Double(vol.resolvedNoiseScale)) { v in
                            updateVolume("noiseScale") { $0.noiseScale = Float(v) }
                        }
                    }

                    if let volumeRefused {
                        Label(volumeRefused, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 11)).foregroundStyle(Ink.gold)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        editor.resetSelectedSmokeVolume()
                    } label: {
                        Text("Reset Simulation").frame(maxWidth: .infinity)
                    }
                    Button {
                        editor.exportSelectedSmokeVDBPanel()
                    } label: {
                        Text("Export .vdb...").frame(maxWidth: .infinity)
                    }.disabled(editor.playing)
                    SmokeSequenceExport(editor: editor, domain: item.id).id(item.id)
                    Button(role: .destructive) {
                        volumeRefused = editor.setSmokeVolume(nil)
                    } label: {
                        Text("Remove Smoke Domain").frame(maxWidth: .infinity)
                    }.disabled(editor.playing)
                } else {
                    Button {
                        volumeRefused = editor.setSmokeVolume(SmokeVolume())
                    } label: {
                        Text("Add Smoke Domain").frame(maxWidth: .infinity)
                    }.disabled(editor.playing)
                }
            }

            GroupPanel("Smoke emitter", "flame.fill", expanded: item.smokeEmitter != nil) {
                if let em = item.smokeEmitter {
                    Toggle("Enabled", isOn: Binding(
                        get: { em.isEnabled },
                        set: { on in updateEmitter("enabled") { $0.enabled = on ? nil : false } }
                    ))
                    choice("Shape", value: em.shape.rawValue,
                           options: SmokeEmitterShape.allCases.map(\.rawValue),
                           optional: false, labelWidth: 68) { picked in
                        guard let picked, let next = SmokeEmitterShape(rawValue: picked) else { return }
                        updateEmitter("shape") { $0.shape = next }
                    }
                    number("Density", Double(em.density)) { v in updateEmitter("density") { $0.density = Float(v) } }
                    number("Temperature", Double(em.temperature)) { v in updateEmitter("temperature") { $0.temperature = Float(v) } }
                    number("Fuel", Double(em.fuel)) { v in updateEmitter("fuel") { $0.fuel = Float(v) } }
                    vector("Velocity · m/s", D3(em.velocity)) { axis, v in
                        updateEmitter("velocity") { $0.velocity[axis] = Float(v) }
                    }
                    number("Noise", Double(em.resolvedNoise)) { v in updateEmitter("noise") { $0.noise = Float(v) } }
                    number("Rate · 1/s", Double(em.rate)) { v in updateEmitter("rate") { $0.rate = Float(v) } }

                    if let emitterRefused {
                        Label(emitterRefused, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 11)).foregroundStyle(Ink.gold)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button(role: .destructive) {
                        emitterRefused = editor.setSmokeEmitter(nil)
                    } label: {
                        Text("Remove Smoke Emitter").frame(maxWidth: .infinity)
                    }.disabled(editor.playing)
                } else {
                    Button {
                        emitterRefused = editor.setSmokeEmitter(SmokeEmitter())
                    } label: {
                        Text("Add Smoke Emitter").frame(maxWidth: .infinity)
                    }.disabled(editor.playing)
                }
            }
        }
        .controlSize(.small)
        .onChange(of: item.id) {
            volumeRefused = nil
            emitterRefused = nil
        }
    }
}
#endif
