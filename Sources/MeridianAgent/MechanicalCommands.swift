import Foundation
import Meridian

extension Catalog {
    static let vibration = Operation("Solve free elastic modes at edit and load time. The acoustic mesh must represent a single connected body.", [
        "mesh": "static geometry key for an optional proxy sharing the entity pivot and units",
        "order": "polynomial degree 2...\(MeshModes.maximumOrder), default 4. Higher orders resolve finer bending and take longer to prepare",
        "modes": "1...\(MeshModes.maximumModes) elastic modes, default 8. Repeated eigenvalues share one of eight playback bands",
        "shell": "true integrates a midsurface using wallThickness. False integrates a closed solid. Defaults to whether a wall thickness is set"
    ])
    static let mechanicalCommands: [String: Operation] = [
        "physicalMaterial": Operation("Read a physical material or define shared properties. Bind by put.physicalMaterial. New names start from base or require density and youngModulus.", required: ["name"], [
            "name": "custom name or a built-in surface name to inspect",
            "base": "copy a material before overriding fields, e.g. metal, stone, wood, rubber, snow, water",
            "density": "bulk density in kg/m³, 0.01...50000",
            "youngModulus": "longitudinal stiffness in Pa, 100...2e12. With poissonRatio it also decides how far a ball, capsule or cylinder sinks in under its load, and so how much it resists rolling and spinning",
            "poissonRatio": "transverse contraction ratio, -0.99...0.5",
            "lossFactor": "internal mechanical damping, 0...1",
            "friction": "dry Coulomb coefficient, 0...1", "restitution": "normal coefficient of restitution, 0...1",
            "roughness": "RMS surface relief in meters, 0...0.1, independent of optical roughness",
            "porosity": "open pore fraction, 0...1",
            "rolling": "resistance to rolling for a ball, capsule or cylinder on this material, 0...1: the opposing moment over load times the radius rolled on. A ball stops in 7v²/(10·rolling·g) and stands on a slope whose tangent is less. Null returns it to the value the two materials' relief, stiffness and loss give under the load borne, about 0.001 for stone on stone and 0.013 for a quarter-metre rubber ball; bodyReport gives the one in force. The larger of two materials decides",
            "spin": "resistance to spinning in place on this material, 0...1, measured the same way. Null returns it to the value relief, stiffness, friction and the load give",
            "remove": "delete an unbound custom material"
        ]),
        "fluidContact": Operation("Sample immersion, pressure above ambient, current, local acceleration and density at a world point in a tank, basin or sea. Returns null when dry.", required: ["point"], [
            "point": "world [x,y,z] in meters", "ticks": "preview without advancing the live clock"
        ]),
        "fluidImpulse": Operation("Deliver a world impulse to a finite fluid at the contact point. A basin redirects vertical impulse into a spreading wave.", required: ["point","impulse","radius"], [
            "point": "immersed world [x,y,z] point in meters", "impulse": "world [x,y,z] in N·s",
            "radius": "coupling radius in meters"
        ]),
        "vibrationReport": Operation("Read mesh-derived frequencies in Hz, mass, volume, area and optional directional mode participation. Orders 4 and higher include relative frequency changes from two orders lower. Requires put.vibration on the entity or its structural parent.", required: ["name"], [
            "name": "entity or passive face to inspect", "ticks": "preview without advancing the live clock",
            "point": "optional world-space strike position [x,y,z], metres",
            "direction": "world-space direction of the applied force. Default is positive Y"
        ]),
        "acousticPath": Operation("Trace direct and reflected sound through occupied media. Reports liquid distance, air/liquid crossings, receiver speed, delay, early wall returns and loss in dB at 250 Hz and 4 kHz.", required: ["to"], [
            "from": "listener world [x,y,z] in meters, defaults to the preview camera",
            "to": "source world [x,y,z] in meters",
            "name": "optional source collider to exclude", "ticks": "preview without advancing the live clock"
        ]),
        "acoustics": Operation("Inspect forces, work, fluid pressure and wet structural modes on tank and ocean receivers without advancing the live clock. Omit name for the full coast, including actual returns and unresolved breakers by index.", [
            "name": "optional collider, shell, dynamic owner, actor or fluid entity ID", "ticks": "preview 0...216000 ticks into the future"
        ])
    ]
}

struct MechanicalReport: Encodable {
    struct Excitation: Encodable {
        let tick: Int
        let a, b: String
        let point: D3
        let input: ContactExcitation
        let pair: ContactMaterial
        let modesA, modesB: [ContactMode]
        let duration, peakForce, waterWork, solidWork, dissipatedWork: Double

        init(_ input: ContactExcitation, tick: Int, a: String, b: String, at point: D3) {
            self.tick = tick
            self.a = a
            self.b = b
            self.point = point
            self.input = input
            pair = input.pair
            modesA = input.modes(of: input.a)
            modesB = input.modes(of: input.b)
            duration = input.duration
            peakForce = input.peakForce
            waterWork = input.waterWork
            solidWork = input.solidWork
            dissipatedWork = input.dissipatedWork
        }
    }
    let tick: Int
    let usesRecordedAudio: Bool
    let impacts: [Excitation]
    let steps: [Excitation]
    let fluids: [String: FluidRadiation]
    let liquidReceivers: [LiquidResonance]
    let oceanReceivers: [OceanReceiver]
    let oceanReturns: [Int: FluidRadiation]?
    let breakers: [Int: FluidRadiation]?

    init(_ game: Game, filter: String?) {
        tick = game.tick
        usesRecordedAudio = game.usesRecordedAudio
        impacts = game.contactSoundEvents.compactMap {
            if let filter, !$0.involves(filter, in: game) { return nil }
            return Excitation($0.excitation, tick: $0.tick, a: $0.a, b: $0.b, at: $0.point)
        }
        steps = game.recentFootfalls.compactMap {
            guard let impact = $0.excitation,
                  filter == nil || ($0.actor ?? "player") == filter || $0.support == filter else { return nil }
            return Excitation(impact, tick: $0.tick, a: $0.actor ?? "player", b: $0.support ?? $0.surface.rawValue, at: $0.point)
        }
        var values: [String: FluidRadiation] = [:]
        let coast = game.oceanTransfers(involving: filter)
        for (id, e) in game.entities where (e.isFluid || e.body?.kind == .dynamic) && (filter == nil || filter == id) {
            values[id] = game.fluidRadiation(id, excludingOceanWork: coast.spent[id])
        }
        fluids = values
        liquidReceivers = game.liquidResonances(involving: filter)
        oceanReceivers = coast.receivers
        oceanReturns = filter == nil ? Dictionary(uniqueKeysWithValues: coast.returns.map { ($0.slot,$0.flow) }) : nil
        breakers = filter == nil ? game.breakerRadiation() : nil
    }
}

extension AgentSession {
    func physicalMaterial(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        let edits = a.fields.keys.filter { !["op", "name", "id", "remove"].contains($0) }
        let prior = game.physicalMaterial(named: name)
        if try a.bool("remove", default: false) {
            guard edits.isEmpty, game.physicalMaterials[name] != nil else { throw Fault("Remove an existing custom material by name alone") }
            try game.setPhysicalMaterial(nil, named: name)
            return changed(JSON.null)
        }
        if edits.isEmpty {
            guard let prior else { throw Fault("Unknown material \(name)", code: "notFound") }
            return prior
        }
        var material: PhysicalMaterial
        if let key = try a.optionalString("base") {
            guard let source = game.physicalMaterial(named: key) else { throw Fault("Missing base material \(key)") }
            material = source
        } else if let prior {
            material = prior
        } else {
            guard let density = a.fields["density"]?.number, let stiffness = a.fields["youngModulus"]?.number else {
                throw Fault("Specify a base or both density and youngModulus")
            }
            material = PhysicalMaterial(density: density, youngModulus: stiffness)
        }
        material.density = try a.double("density", default: material.density, in: 0.01...50_000)
        material.youngModulus = try a.double("youngModulus", default: material.youngModulus, in: 100...2e12)
        material.poissonRatio = try a.double("poissonRatio", default: material.poissonRatio, in: -0.99...0.5)
        material.lossFactor = try a.double("lossFactor", default: material.lossFactor, in: 0...1)
        material.friction = try a.double("friction", default: material.friction, in: 0...1)
        material.restitution = try a.double("restitution", default: material.restitution, in: 0...1)
        material.roughness = try a.double("roughness", default: material.roughness, in: 0...0.1)
        material.porosity = try a.double("porosity", default: material.porosity, in: 0...1)
        for (key, path) in [("rolling", \PhysicalMaterial.rolling), ("spin", \PhysicalMaterial.spin)] where a.fields[key] != nil {
            material[keyPath: path] = a.fields[key] == .null ? nil : try a.double(key, default: 0, in: 0...1)
        }
        try game.setPhysicalMaterial(material, named: name)
        return changed(material)
    }
}
