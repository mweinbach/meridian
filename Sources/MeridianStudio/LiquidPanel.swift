#if os(macOS)
import Meridian
import SwiftUI

extension LiquidSettings {
    static var fountain: Self {
        var tank = Self(fillMax: V3(1, 0.35, 1))
        tank.jet = tank.submergedJet
        return tank
    }

    /// Place the inlet inside the authored fill, even in an offset reservoir.
    var submergedJet: LiquidJet {
        let point = fillMin + (fillMax - fillMin) * V3(0.2, 0.58, 0.5)
        return LiquidJet(center: (point - 0.5) * size, radius: min(2.6 * spacing, size.min()),
                         velocity: V3(1.9, 3.9, 0) * sqrt(size.y / 1.44), nozzleRadius: jet?.nozzleRadius,
                         turbulence: jet?.turbulence)
    }
}

extension Editor {
    func addLiquid() { addFluid("Liquid tank") { $0.liquid = .fountain } }

    func addBasin() { addFluid("Shallow basin") { $0.basin = .damBreak } }

    private func addFluid(_ label: String, setup: (inout Entity) -> Void) {
        focusViewport()
        edit { game in
            try insert(mesh: "cube", label: label)
            guard var tank = entity else { return }
            tank.yaw = -game.camera.yaw
            setup(&tank)
            try game.upsert(tank)
            showingMission = false
            if tank.basin != nil { focus() }
        }
    }

    func liquidRestriction(_ item: Entity) -> String? {
        if item.mesh != "cube" || item.fracture != nil { return "Choose a cube without a fracture pattern." }
        if item.solid == true || item.body != nil { return "Remove the body and turn off Solid box first." }
        if item.parent != nil { return "Set Parent to None to keep the tank stationary." }
        if item.velocity != .zero || item.spin != 0 || game.routes[item.id] != nil {
            return "Clear navigation, velocity and spin to keep the tank stationary."
        }
        if item.scale != V3(repeating: 1) || (item.pitch ?? 0) != 0 || (item.roll ?? 0) != 0 {
            return "Set scale to 1 on every axis and clear pitch and roll. Tank size is set in metres."
        }
        return nil
    }

    func updateLiquid(_ change: (inout LiquidSettings) -> Void) {
        guard var tank = entity?.liquid else { return }
        change(&tank)
        guard tank.isValid else {
            if !(1...tank.budget.particles).contains(tank.particleCount) {
                message = "Fit 1–\(tank.budget.particles) particles within \(tank.budget.axis) cells per side and \(tank.budget.cells) cells in total. Adjust spacing, fill or budget."
            } else if let jet = tank.jet, let radius = jet.nozzleRadius,
                      radius <= 0 || radius > min(jet.radius, tank.spacing * 0.6) {
                message = "Use a positive outlet radius up to the smaller of the intake radius and 60% of particle spacing."
            } else if let density = tank.density, !(1...20_000).contains(density) {
                message = "Liquid density must be between 1 and 20,000 kg/m³."
            } else if let tension = tank.surfaceTension, !(0...1).contains(tension) {
                message = "Surface tension must be between 0 and 1 N/m."
            } else if let mu = tank.dynamicViscosity, !(0...1000).contains(mu) {
                message = "Use dynamic viscosity from 0 to 1,000 Pa·s."
            } else if let turbulence = tank.jet?.turbulence, !(0...0.25).contains(turbulence) {
                message = "Use nozzle turbulence between 0 and 25%."
            } else if let gravity = tank.gravityOverride, !(Meridian.length(gravity) <= 100) {
                message = "The length of the local gravity vector must be at most 100 m/s²."
            } else {
                message = "Keep the jet inside the tank with a radius of at least half the spacing. Limit speed and gravity to 100."
            }
            return
        }
        modify { $0.liquid = tank }
    }

    func setLocalGravity(_ enabled: Bool) {
        updateLiquid { tank in
            tank.gravityOverride = enabled ? tank.gravityOverride ?? V3(0, -Float(game.physics.gravity), 0) : nil
        }
    }

    func setLocalDensity(_ enabled: Bool) {
        updateLiquid { tank in
            tank.density = enabled ? tank.density ?? Float(game.physics.waterDensity) : nil
        }
    }
}

extension Inspector {
    func liquidPanel(_ item: Entity) -> some View {
        GroupPanel(item.liquid == nil ? "Fluid simulation" : "Free-surface liquid", "water.waves", expanded: item.liquid != nil) {
            if item.liquid == nil, let reason = editor.liquidRestriction(item) {
                Text(reason).font(.caption).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            } else if item.liquid == nil {
                HStack {
                    Button("Liquid tank") { editor.modify { $0.liquid = .fountain } }
                    Button("Shallow basin") { editor.modify { $0.basin = .damBreak } }
                }
            } else {
                Toggle("Simulate liquid", isOn: Binding(get: { item.liquid != nil }, set: { enabled in
                    editor.modify { $0.liquid = enabled ? .fountain : nil }
                }))
            }
            if let tank = item.liquid {
                let litres = Float(tank.particleCount) * pow(tank.spacing, 3) * 1_000
                HStack {
                    Text("\(tank.particleCount) particles  ·  \(litres, specifier: "%.1f") L").monospacedDigit()
                    Spacer()
                    Button("Test flow", action: editor.testPhysics)
                        .help("Preview this tank in Fly mode. Esc restores the scene.")
                        .disabled(editor.loadingScene != nil)
                }
                if editor.playing {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        if let report = editor.game.liquidReport(item.id) {
                            LiquidReadout(report: report)
                        }
                    }
                }
                vector("Tank size · m", D3(tank.size)) { i, v in editor.updateLiquid { $0.size[i] = Float(v) } }
                number("Fill height · %", Double(tank.fillMax.y - tank.fillMin.y) * 100) { v in
                    editor.updateLiquid { $0.fillMax.y = $0.fillMin.y + Float(v / 100) }
                }.help("Height of the initial fill as a percentage of tank height.")
                slider("Smoothing", tank.viscosity) { v in editor.updateLiquid { $0.viscosity = v } }
                    .help("Numerical velocity smoothing per tick. Physical viscosity uses Pa·s under tank physics.")
                slider("Aeration", tank.aeration ?? 0) { v in editor.updateLiquid { $0.aeration = v } }
                    .help("Light scattering from entrained air where breaking water mixes into the pool.")
                Toggle("World collisions", isOn: Binding(get: { tank.collisions }, set: { on in
                    editor.updateLiquid { $0.collisions = on }
                })).help("Use the rigid collider, including capsules, cylinders, hulls, convex parts and triangle meshes. Triggers pass through.")
                if tank.collisions {
                    Toggle("Push dynamic bodies", isOn: Binding(get: { tank.twoWay }, set: { enabled in
                        editor.updateLiquid { $0.twoWay = enabled }
                    })).help("Transfer reaction impulses from the liquid to moving rigid bodies.")
                }
                DisclosureGroup("Liquid physics") { liquidPhysics(tank) }
                Toggle("Recirculating jet", isOn: Binding(get: { tank.jet != nil }, set: { on in
                    editor.updateLiquid { $0.jet = on ? $0.submergedJet : nil }
                }))
                if let jet = tank.jet {
                    DisclosureGroup("Jet settings") { jetSettings(jet, spacing: tank.spacing) }
                }
                liquidDetails(tank)
            }
        }.controlSize(.small)
    }

    func liquidPhysics(_ tank: LiquidSettings) -> some View {
        let world = editor.game.physics
        return VStack(alignment: .leading, spacing: 8) {
            Toggle("Override gravity", isOn: Binding(get: { tank.gravityOverride != nil }, set: { editor.setLocalGravity($0) }))
            if let local = tank.gravityOverride {
                vector("Tank gravity · m/s²", D3(local)) { i, v in
                    editor.updateLiquid { $0.gravityOverride?[i] = Float(v) }
                }.help("Local to the tank. Rotating the tank turns the horizontal components.")
            } else {
                Text("World · \(world.gravity, specifier: "%.6g") m/s² downward")
                    .font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
            }
            Toggle("Override density", isOn: Binding(get: { tank.density != nil }, set: { editor.setLocalDensity($0) }))
            if let density = tank.density {
                number("Tank density · kg/m³", Double(density)) { value in
                    editor.updateLiquid { $0.density = Float(value) }
                }
            } else {
                Text("World · \(world.waterDensity, specifier: "%.6g") kg/m³")
                    .font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
            }
            Toggle("Override viscosity", isOn: Binding(get: { tank.dynamicViscosity != nil }, set: { enabled in
                editor.updateLiquid { $0.dynamicViscosity = enabled ? (world.dynamicViscosity ?? WorldPhysics.standardDynamicViscosity) : nil }
            }))
            if let viscosity = tank.dynamicViscosity {
                number("Viscosity · Pa·s", viscosity) { value in
                    editor.updateLiquid { $0.dynamicViscosity = value }
                }
            }
            Toggle("Surface tension", isOn: Binding(get: { tank.surfaceTension != nil }, set: { enabled in
                editor.updateLiquid { $0.surfaceTension = enabled ? 0.073 : nil }
            })).help("Give neighboring particles a cohesive force. Start at 0.073 N/m for water.")
            if let tension = tank.surfaceTension {
                number("Tension · N/m", Double(tension)) { value in
                    editor.updateLiquid { $0.surfaceTension = Float(value) }
                }
            }
        }.padding(.top, 5)
    }

    func jetSettings(_ jet: LiquidJet, spacing: Float) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            vector("Center · m", D3(jet.center)) { i, v in editor.updateLiquid { $0.jet?.center[i] = Float(v) } }
            vector("Velocity · m/s", D3(jet.velocity)) { i, v in editor.updateLiquid { $0.jet?.velocity[i] = Float(v) } }
            number("Intake radius · m", Double(jet.radius)) { v in editor.updateLiquid { $0.jet?.radius = Float(v) } }
            Toggle("Metered nozzle", isOn: Binding(get: { jet.nozzleRadius != nil }, set: { enabled in
                editor.updateLiquid {
                    $0.jet?.nozzleRadius = enabled ? spacing * 0.5 : nil
                    if !enabled { $0.jet?.turbulence = nil }
                }
            })).help("Draw water from behind the outlet and discharge a narrow stream.")
            if let radius = jet.nozzleRadius {
                number("Outlet radius · m", Double(radius)) { v in editor.updateLiquid { $0.jet?.nozzleRadius = Float(v) } }
                Text("Maximum  ·  \(min(jet.radius, 0.6 * spacing), specifier: "%.4g") m")
                    .font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
                number("Turbulence · %", Double(jet.turbulence ?? 0) * 100) { v in
                    editor.updateLiquid { $0.jet?.turbulence = v == 0 ? nil : Float(v / 100) }
                }.help("Peak lateral speed as a percentage of the outlet speed. Range 0–25%.")
            }
            Button("Reset jet to fill") { editor.updateLiquid { $0.jet = $0.submergedJet } }
        }.padding(.top, 5)
    }

    @ViewBuilder private func liquidDetails(_ tank: LiquidSettings) -> some View {
        DisclosureGroup("Simulation quality") {
            Picker("Pressure", selection: Binding(get: { tank.backend }, set: { value in
                editor.updateLiquid { $0.backend = value }
            })) {
                Text("CPU").tag(LiquidBackend.cpu)
                Text("Metal").tag(LiquidBackend.metal)
            }
            Toggle("Refine free surface", isOn: Binding(get: { tank.refineSurface == true }, set: { value in
                editor.updateLiquid { $0.refineSurface = value ? true : nil }
            }))
            slider("Foam and spray", tank.spray ?? 0) { v in editor.updateLiquid { $0.spray = v } }
            Picker("Particle budget", selection: Binding(get: { tank.budget }, set: { value in
                editor.updateLiquid { $0.budget = value }
            })) {
                Text("Real time").tag(LiquidBudget.realTime)
                Text("Offline").tag(LiquidBudget.offline)
            }
            Text("\(tank.particleCount) of \(tank.budget.particles) particles")
                .font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
            if tank.budget == .offline {
                Text("Large fills can slow playback. Bake a simulation cache for review.")
                    .font(.caption).foregroundStyle(Ink.muted)
            }
            number("Spacing · m", Double(tank.spacing)) { v in editor.updateLiquid { $0.spacing = Float(v) } }
                .help("Smaller spacing adds particles. This budget allows up to \(tank.budget.axis) cells per side and \(tank.budget.cells) in total.")
            Stepper("Iterations  \(tank.iterations)", value: Binding(get: { tank.iterations }, set: { v in
                editor.updateLiquid { $0.iterations = v }
            }), in: 1...8)
            Stepper("Substeps  \(tank.substeps)", value: Binding(get: { tank.substeps }, set: { v in
                editor.updateLiquid { $0.substeps = v }
            }), in: 1...6)
        }
        DisclosureGroup("Initial conditions") {
            vector("Fill from · 0–1", D3(tank.fillMin)) { i, v in editor.updateLiquid { $0.fillMin[i] = Float(v) } }
            vector("Fill to · 0–1", D3(tank.fillMax)) { i, v in editor.updateLiquid { $0.fillMax[i] = Float(v) } }
            vector("Velocity · m/s", D3(tank.initialVelocity)) { i, v in editor.updateLiquid { $0.initialVelocity[i] = Float(v) } }
        }
    }
}

struct LiquidReadout: View {
    let report: LiquidReport

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Speed · \(report.meanSpeed, specifier: "%.2f") m/s avg · \(report.peakSpeed, specifier: "%.2f") m/s peak")
            Text("Mass · \(report.mass, specifier: "%.4g") kg    Kinetic energy · \(report.kineticEnergy, specifier: "%.4g") J")
            if let heat = report.viscousHeat {
                Text("Shear heat · \(heat, specifier: "%.4g") J this tick")
            }
            if let work = report.performance {
                Text("Pressure · \(work.cpuPasses) CPU · \(work.metalPasses) Metal · \(work.peakActiveCells) peak cells")
                if let ms = work.metalMilliseconds {
                    Text("Metal · \(ms, specifier: "%.2f") ms on device · \(work.metalBufferBytes / 1_048_576) MiB reserved")
                }
                if let reason = work.fallback { Text("CPU fallback · \(reason.rawValue)") }
            }
            if report.foamParcels + report.sprayTracers > 0 {
                Text("Foam · \(report.foamParcels) parcels · \(report.sprayTracers) spray tracers")
            }
        }.font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
    }
}
#endif
