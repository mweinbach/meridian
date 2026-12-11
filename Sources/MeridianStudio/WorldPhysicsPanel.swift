#if os(macOS)
import Meridian
import SwiftUI

enum GravityPreset: String, CaseIterable {
    case earth = "Earth", moon = "Moon", mars = "Mars", zero = "Zero gravity"

    var magnitude: Double {
        switch self {
        case .earth: WorldPhysics.standardGravity
        case .moon: 1.62
        case .mars: 3.71
        case .zero: 0
        }
    }
}

extension Editor {
    func updatePhysics(_ change: (inout WorldPhysics) -> Void) {
        var settings = game.physics
        change(&settings)
        guard settings != game.physics else { return }
        guard settings.isValid else {
            message = "Check gravity, density, viscosity, air temperature, pressure, surface tension and solver ranges."
            return
        }
        if testingPhysics {
            game.physics = settings
            objectWillChange.send()
            invalidate()
        } else {
            edit { $0.physics = settings }
        }
    }
}

struct WorldPhysicsPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let settings = editor.game.physics
        let preset = GravityPreset.allCases.first { $0.magnitude == settings.gravity }
        GroupPanel("World physics", "arrow.down.to.line") {
            choice("Gravity", value: preset?.rawValue ?? "Custom", options: GravityPreset.allCases.map(\.rawValue),
                   optional: false) { name in
                if let name, let preset = GravityPreset(rawValue: name) {
                    editor.updatePhysics { $0.gravity = preset.magnitude }
                }
            }.help("Change only the downward acceleration. Local gravity overrides stay in place.")
            number("Gravity · m/s²", settings.gravity) { value in
                editor.updatePhysics { $0.gravity = value }
            }.help("Acceleration along negative Y, from 0 to 100 m/s².")
            number("Water density · kg/m³", settings.waterDensity) { value in
                editor.updatePhysics { $0.waterDensity = value }
            }.help("Use 1,000 for fresh water or about 1,025 for seawater.")
            DisclosureGroup("Air and liquid properties") {
                number("Air · °C", settings.airTemperature) { value in
                    editor.updatePhysics { $0.airTemperature = value }
                }
                number("Air · kPa", settings.airPressure / 1000) { value in
                    editor.updatePhysics { $0.airPressure = value * 1000 }
                }
                LabeledContent("Sound in air · m/s", value: String(format: "%.2f", settings.soundSpeed))
                LabeledContent("Sound in liquid · m/s", value: String(format: "%.2f", settings.liquidSoundSpeed))
                LabeledContent("Air · kg/m³", value: String(format: "%.3f", settings.airDensity))
                Toggle("Physical viscosity", isOn: Binding(get: { settings.dynamicViscosity != nil }, set: { use in
                    editor.updatePhysics { $0.dynamicViscosity = use ? WorldPhysics.standardDynamicViscosity : nil }
                }))
                if let viscosity = settings.dynamicViscosity {
                    number("Viscosity · Pa·s", viscosity) { value in
                        editor.updatePhysics { $0.dynamicViscosity = value }
                    }
                    LabeledContent("Diffusion · m²/s", value: String(format: "%.4g", settings.kinematicViscosity))
                }
                count("Reflected paths", \.reflectionPaths, 0...4)
                    .help("Trace early reflections of contact sounds from up to four physical faces. Zero disables these reflections.")
                Toggle("Override surface tension", isOn: Binding(get: { settings.surfaceTension != nil }, set: { use in
                    editor.updatePhysics { $0.surfaceTension = use ? WorldPhysics.standardTension : nil }
                }))
                if let value = settings.surfaceTension {
                    number("Tension · N/m", value) { next in editor.updatePhysics { $0.surfaceTension = next } }
                }
            }
            number("Player gravity scale", settings.characterGravityScale) { value in
                editor.updatePhysics { $0.characterGravityScale = value }
            }.help("A scale of 1 gives the player the same acceleration as a freely falling body.")
            HStack {
                Text("Player fall · \(settings.gravity * settings.characterGravityScale, specifier: "%.3g") m/s²")
                    .font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
                Spacer()
                Button("Use 1×") { editor.updatePhysics { $0.characterGravityScale = 1 } }
                    .disabled(settings.characterGravityScale == 1)
                    .help("Match player gravity to world gravity.")
            }
            DisclosureGroup("Rigid body solver") {
                VStack(alignment: .leading, spacing: 8) {
                    count("Substeps", \.substeps, 1...16)
                    count("Velocity iterations", \.velocityIterations, 1...64)
                    count("Position iterations", \.positionIterations, 1...48)
                    Text("\(settings.substeps * 60) substeps per second at 60 Hz")
                        .font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
                }.padding(.top, 5)
            }.help("Smaller steps and more contact iterations can stabilize fast collisions and stacks at a higher CPU cost.")
            HStack {
                if !editor.testingPhysics {
                    Button("Test physics", action: editor.testPhysics)
                        .disabled(editor.loadingScene != nil)
                        .help("Run a temporary simulation and tune world settings without starting the mission.")
                    Spacer()
                }
                Button("Reset defaults") { editor.updatePhysics { $0 = WorldPhysics() } }
                    .disabled(settings == WorldPhysics())
                    .help("Restore this panel’s defaults. Object and tank overrides stay in place.")
            }
        }.controlSize(.small)
    }

    private func count(_ title: String, _ key: WritableKeyPath<WorldPhysics, Int>, _ bounds: ClosedRange<Int>) -> some View {
        Stepper("\(title)  \(editor.game.physics[keyPath: key])", value: Binding(get: {
            editor.game.physics[keyPath: key]
        }, set: { value in
            editor.updatePhysics { $0[keyPath: key] = value }
        }), in: bounds)
    }
}

struct PhysicsPreviewPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                GroupPanel("Physics preview", "waveform.path.ecg") {
                    Text("Apply keeps only world physics. Stop or Esc discards all preview changes.")
                        .font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Restart", action: editor.restartPhysicsPreview)
                            .help("Replay from the original scene with the current physics settings.")
                        Spacer()
                        Button("Discard") { editor.stopPhysicsPreview(apply: false) }
                        Button("Apply and stop") { editor.stopPhysicsPreview(apply: true) }
                    }.controlSize(.small)
                    Toggle("Play recordings in preview", isOn: Binding(get: {
                        editor.game.usesRecordedAudio && editor.physicsMonitor == .mix && editor.monitoredSource == nil
                    }, set: { editor.setRecordedAudio($0) })).controlSize(.small)
                        .disabled(editor.monitoredSource != nil || editor.physicsMonitor != .mix)
                        .help("Turn off to hear only the simulation. This switch is temporary.")
                    Picker("Monitor", selection: $editor.physicsMonitor) {
                        ForEach(PhysicsMonitor.allCases, id: \.self) { mode in
                            if mode != .shore || editor.game.environment.ocean != nil {
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                    }
                    .pickerStyle(.segmented).controlSize(.small).labelsHidden()
                    .help("Water plays flow and waves. Surface plays pressure-driven vibration. Shore plays both at ocean contacts, without free surf or mechanical strikes.")
                    if editor.entity != nil {
                        Toggle("Solo selected object", isOn: $editor.soloSelected)
                            .controlSize(.small)
                            .help("Hear physical contacts and flow involving this object. Other objects still move and exert forces.")
                    }
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Tick \(editor.game.tick) · Rigid contacts \(editor.game.contacts.count)")
                            if let item = editor.entity {
                                Text(item.id).lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.mint)
                                if let report = editor.game.liquidReport(item.id) {
                                    LiquidReadout(report: report)
                                    if item.liquid?.gravityOverride != nil || item.liquid?.density != nil ||
                                        item.liquid?.dynamicViscosity != nil || item.liquid?.surfaceTension != nil {
                                        Text("Tank overrides remain active.").foregroundStyle(Ink.gold)
                                    }
                                } else if let basin = item.basin, let state = editor.game.basinState(item.id) {
                                    BasinPreview(editor: editor, settings: basin, state: state)
                                } else if item.body?.kind == .dynamic {
                                    Text("Height · \(item.position.y, specifier: "%.3f") m")
                                    Text("Speed · \(Meridian.length(V3(item.velocity)), specifier: "%.3f") m/s")
                                }
                            }
                            let water = editor.previewLoad
                            if let event = water {
                                let load = event.load
                                Group {
                                    Text("\(load.tank) → \(load.input.collider) · Tick \(event.tick)")
                                        .foregroundStyle(Ink.mint).truncationMode(.middle)
                                    Text("Load \(load.input.energy, specifier: "%.3g") J · \(load.input.impulse, specifier: "%.3g") N·s")
                                    Text("Splash \(load.splashWork, specifier: "%.3g") J · Solid \(load.structuralWork, specifier: "%.3g") J")
                                        .help("Shares of the measured contact work before conversion to sound.")
                                    if let mode = load.modes.first {
                                        Text("First mode \(mode.frequencyHz, specifier: "%.1f") Hz · T60 \(mode.decay60Seconds, specifier: "%.2f") s")
                                            .help("Lowest modeled audible mode and its estimated time to decay by 60 dB.")
                                    }
                                }.lineLimit(1).minimumScaleFactor(0.85)
                            }
                            if editor.entity?.isFluid != true && (editor.previewImpact != nil || water == nil) {
                                PreviewImpactReadout(event: editor.previewImpact)
                            }
                        }.font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
                    }
                }
                WorldPhysicsPanel(editor: editor)
            }
        }
    }
}

enum HullMode: String, CaseIterable {
    case off = "Off", volume = "Hull volume", ratio = "Weight ratio"

    init(_ body: Meridian.Body) {
        if body.displacement != nil { self = .volume }
        else if (body.buoyancy ?? 0) > 0 { self = .ratio }
        else { self = .off }
    }

    func apply(to body: inout Meridian.Body) {
        if self != .volume {
            body.displacement = nil
            body.waterDrag = nil
            body.waveDamping = nil
        } else if body.displacement == nil { body.displacement = 1 }
        if self != .ratio { body.buoyancy = nil }
        else if (body.buoyancy ?? 0) == 0 { body.buoyancy = 2 }
        if self == .off { body.ballast = nil }
    }
}

extension Inspector {
    @ViewBuilder func hullFields(_ body: Meridian.Body, scale: V3) -> some View {
        let mode = HullMode(body)
        choice("Buoyancy", value: mode.rawValue, options: HullMode.allCases.map(\.rawValue), optional: false) { name in
            guard let name, let next = HullMode(rawValue: name) else { return }
            editor.modify {
                guard var changed = $0.body else { return }
                next.apply(to: &changed)
                $0.body = changed
            }
        }.help("Hull volume uses water density, collider size and mass. Weight ratio sets lift directly.")
        if let fraction = body.displacement {
            slider("Sealed", fraction) { value in
                editor.modify {
                    $0.body?.displacement = value
                    if value == 0 { $0.body?.waveDamping = nil }
                }
            }
                .help("Fraction of collider volume that displaces water. Use 1 for a sealed hull.")
            if fraction > 0 {
                number("Wave damping", Double(body.waveDamping ?? 0)) { value in
                    guard (0...4).contains(value) else { editor.message = "Use 0 to 4 times critical damping."; return }
                    editor.modify { $0.body?.waveDamping = value == 0 ? nil : Float(value) }
                }.help("Resistance to heave and roll relative to the water. One is critical heave damping.")
            }
            number("Water drag", Double(body.effectiveWaterDrag)) { value in
                guard (0...10).contains(value) else { editor.message = "Water drag must be between 0 and 10."; return }
                editor.modify { $0.body?.waterDrag = Float(value) }
            }.help("Drag coefficient from 0 to 10. Leave the shape default for an ordinary sphere or box.")
            if body.waterDrag != nil {
                Button("Use shape drag") { editor.modify { $0.body?.waterDrag = nil } }.controlSize(.small)
            }
        } else if mode == .ratio {
            number("Lift · × weight", Double(body.buoyancy ?? 0)) { value in
                guard (0...20).contains(value) else { editor.message = "Lift must be between 0 and 20 times the weight."; return }
                editor.modify {
                    $0.body?.buoyancy = value == 0 ? nil : Float(value)
                    if value == 0 { $0.body?.ballast = nil }
                }
            }.help("2 floats half submerged at a gravity scale of 1. Zero disables buoyancy.")
        }
        if mode != .off {
            let mass = body.displacedMass(scale: scale, in: editor.game.physics)
            Text("Full displacement · \(mass, specifier: "%.4g") kg")
                .font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
                .help("Mass of water displaced when fully submerged. Compare with the rigid body’s mass.")
            slider("Ballast", body.ballast ?? 0) { value in
                editor.modify { $0.body?.ballast = value == 0 ? nil : value }
            }.help("Lower the center of mass by this fraction of half the hull height while afloat.")
        }
        Button("Test physics", action: editor.testPhysics).controlSize(.small)
            .disabled(editor.loadingScene != nil)
            .help("Track this body’s height and speed in a temporary simulation.")
    }
}
#endif
