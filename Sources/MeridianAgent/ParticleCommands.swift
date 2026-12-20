import Foundation
import Meridian

extension Catalog {
    static let particleCommands: [String: Operation] = [
        "setParticleSystem": Operation(
            "Attach or update a deterministic instanced ParticleSystem on an entity. Live particle state is transient (copied on fork, omitted from saved JSON, rebuilt via prewarmTicks on load/reset).",
            required: ["name"],
            [
                "name": "entity ID",
                "enabled": "enable emission and rendering, default true",
                "maxParticles": "maximum simultaneous live particles (1...65536), default 1024",
                "shape": "emitter shape: \"point\" | \"surfaceMesh\" | {\"kind\":\"sphere\",\"radius\":r} | {\"kind\":\"box\",\"extents\":[x,y,z]} | {\"kind\":\"cone\",\"angle\":rad,\"radius\":r}",
                "rate": "continuous emission rate in particles/sec (0...100000), default 40",
                "bursts": "array of scheduled bursts [{\"tick\":>=0,\"count\":1...65536,\"cycles\":>=1,\"intervalTicks\":>=1}]",
                "lifetimeMin": "minimum particle lifetime in seconds (0.01...600, <= lifetimeMax), default 0.8",
                "lifetimeMax": "maximum particle lifetime in seconds (0.01...600, >= lifetimeMin), default 1.6",
                "speedMin": "minimum initial launch speed in m/s (0...1000, <= speedMax), default 2.0",
                "speedMax": "maximum initial launch speed in m/s (0...1000, >= speedMin), default 5.0",
                "sizeRamp": "1...64 stops [{\"t\":0...1,\"value\":0...100}] evaluated over normalized age",
                "colorRamp": "1...64 stops [{\"t\":0...1,\"color\":[r,g,b,a]}] (linear RGB 0...100 for HDR, alpha 0...1)",
                "rotationSpeedMin": "minimum spin speed in rad/s (-100...100, <= rotationSpeedMax), default 0",
                "rotationSpeedMax": "maximum spin speed in rad/s (-100...100, >= rotationSpeedMin), default 0",
                "drag": "exponential velocity damping per second (0...100), default 0.2",
                "gravityScale": "multiplier on scene world gravity (-10...10), default 1.0",
                "space": "world (default) | local",
                "collision": "collision response: \"none\" | \"kill\" | {\"kind\":\"bounce\",\"restitution\":0...1,\"friction\":0...1}",
                "renderMode": "geometry mode: \"billboard\" | {\"kind\":\"stretchedBillboard\",\"speedScale\":0...10,\"lengthScale\":0.01...100} | {\"kind\":\"mesh\",\"shape\":\"name\"}",
                "blend": "alpha (default) | additive",
                "texture": "optional registered 2D texture name; null clears to built-in soft radial disc",
                "seed": "deterministic SplitMix64 RNG seed (non-negative integer), default 1",
                "prewarmTicks": "simulation ticks executed on install/reset (0...6000), default 0",
            ]
        ),
        "clearParticleSystem": Operation(
            "Remove an entity's ParticleSystem component and drop its live particles.",
            required: ["name"],
            ["name": "entity ID"]
        ),
        "burstParticles": Operation(
            "Immediately spawn a burst of particles on an entity with a ParticleSystem, clamped to maxParticles.",
            required: ["name", "count"],
            [
                "name": "entity ID with a ParticleSystem",
                "count": "number of particles to spawn (1...65536)",
            ]
        ),
        "particleReport": Operation(
            "Return live count, maxParticles, spawned/killed totals, stepTick, bounds, centroid, maxSpeed, meanAge, renderMode, blend, and space for one particle system (or all particle systems when name is omitted).",
            required: [],
            [
                "name": "optional entity ID; omit to return reports for all particle systems",
                "ticks": "optional preview ticks to advance a fork before measuring (0...216000)",
            ]
        ),
    ]

    static func particleParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard particleCommands[operation] != nil else { return nil }
        func num(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            [
                "type": .string(integer ? "integer" : "number"),
                "minimum": .real(low),
                "maximum": .real(high),
            ]
        }
        func choices(_ values: [String]) -> [String: JSON] {
            ["type": .string("string"), "enum": .array(values.map(JSON.string))]
        }
        var shape: [String: JSON]
        switch name {
        case "name":
            shape = ["type": .string("string")]
        case "enabled":
            shape = ["type": .string("boolean")]
        case "maxParticles", "count":
            shape = num(1, 65_536, integer: true)
        case "rate":
            shape = num(0, 100_000)
        case "lifetimeMin", "lifetimeMax":
            shape = num(0.01, 600)
        case "speedMin", "speedMax":
            shape = num(0, 1_000)
        case "rotationSpeedMin", "rotationSpeedMax":
            shape = num(-100, 100)
        case "drag":
            shape = num(0, 100)
        case "gravityScale":
            shape = num(-10, 10)
        case "space":
            shape = choices(ParticleSpace.allCases.map(\.rawValue))
        case "blend":
            shape = choices(ParticleBlend.allCases.map(\.rawValue))
        case "texture":
            shape = ["type": .array([.string("string"), .string("null")])]
        case "seed":
            shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "prewarmTicks":
            shape = num(0, 6_000, integer: true)
        case "ticks":
            shape = num(0, 216_000, integer: true)
        case "shape":
            let str: JSON = .object(["type": .string("string"), "enum": .array([.string("point"), .string("surfaceMesh")])])
            let obj: JSON = .object([
                "type": .string("object"),
                "required": .array([.string("kind")]),
                "properties": .object([
                    "kind": .object(choices(ParticleEmitterShape.Kind.allCases.map(\.rawValue))),
                    "radius": .object(num(0, 10_000)),
                    "angle": .object(num(0, Double(Float.pi))),
                    "extents": .object([
                        "type": .string("array"),
                        "items": .object(num(0, 10_000)),
                        "minItems": .integer(3),
                        "maxItems": .integer(3),
                    ]),
                ]),
            ])
            shape = ["anyOf": .array([str, obj])]
        case "collision":
            let str: JSON = .object(["type": .string("string"), "enum": .array([.string("none"), .string("kill")])])
            let obj: JSON = .object([
                "type": .string("object"),
                "required": .array([.string("kind")]),
                "properties": .object([
                    "kind": .object(choices(ParticleCollision.Kind.allCases.map(\.rawValue))),
                    "restitution": .object(num(0, 1)),
                    "friction": .object(num(0, 1)),
                ]),
            ])
            shape = ["anyOf": .array([str, obj])]
        case "renderMode":
            let str: JSON = .object(["type": .string("string"), "enum": .array([.string("billboard")])])
            let obj: JSON = .object([
                "type": .string("object"),
                "required": .array([.string("kind")]),
                "properties": .object([
                    "kind": .object(choices(ParticleRenderMode.Kind.allCases.map(\.rawValue))),
                    "speedScale": .object(num(0, 10)),
                    "lengthScale": .object(num(0.01, 100)),
                    "shape": .object(["type": .string("string")]),
                ]),
            ])
            shape = ["anyOf": .array([str, obj])]
        case "bursts":
            shape = [
                "type": .string("array"),
                "maxItems": .integer(ParticleSystem.maximumBursts),
                "items": .object([
                    "type": .string("object"),
                    "required": .array([.string("tick"), .string("count")]),
                    "properties": .object([
                        "tick": .object(["type": .string("integer"), "minimum": .integer(0)]),
                        "count": .object(num(1, 65_536, integer: true)),
                        "cycles": .object(["type": .string("integer"), "minimum": .integer(1)]),
                        "intervalTicks": .object(["type": .string("integer"), "minimum": .integer(1)]),
                    ]),
                ]),
            ]
        case "sizeRamp":
            shape = [
                "type": .string("array"),
                "minItems": .integer(1),
                "maxItems": .integer(ParticleSystem.maximumRampStops),
                "items": .object([
                    "type": .string("object"),
                    "required": .array([.string("t"), .string("value")]),
                    "properties": .object([
                        "t": .object(num(0, 1)),
                        "value": .object(num(0, 100)),
                    ]),
                ]),
            ]
        case "colorRamp":
            shape = [
                "type": .string("array"),
                "minItems": .integer(1),
                "maxItems": .integer(ParticleSystem.maximumRampStops),
                "items": .object([
                    "type": .string("object"),
                    "required": .array([.string("t"), .string("color")]),
                    "properties": .object([
                        "t": .object(num(0, 1)),
                        "color": .object([
                            "type": .string("array"),
                            "items": .object(["type": .string("number")]),
                            "minItems": .integer(4),
                            "maxItems": .integer(4),
                        ]),
                    ]),
                ]),
            ]
        default:
            return nil
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

extension AgentSession {
    func particleOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        switch op {
        case "setParticleSystem":
            return try runSetParticleSystem(a)
        case "clearParticleSystem":
            let name = try a.string("name")
            guard game.entities[name] != nil else { throw Fault("No entity named \(name)", code: "notFound") }
            try game.clearParticleSystem(for: name)
            return changed(game.entities[name])
        case "burstParticles":
            let name = try a.string("name")
            guard game.entities[name] != nil else { throw Fault("No entity named \(name)", code: "notFound") }
            guard let rawCount = a.fields["count"] else { throw Fault("count is required") }
            let count = try jsonInt(rawCount, field: "count")
            try game.burstParticles(for: name, count: count)
            return try game.particleReport(for: name)
        case "particleReport":
            let name = try a.optionalString("name")
            let target = try a.fields["ticks"] != nil ? previewGame(a) : game
            if let name {
                return try target.particleReport(for: name)
            }
            return target.particleReports()
        default:
            throw Fault("Unknown particle operation \(op)")
        }
    }

    private func jsonFloat(_ value: JSON, field: String) throws -> Float {
        switch value {
        case .real(let d): return Float(d)
        case .integer(let i): return Float(i)
        default: throw Fault("\(field) must be a number")
        }
    }

    private func jsonInt(_ value: JSON, field: String) throws -> Int {
        switch value {
        case .integer(let i): return i
        default: throw Fault("\(field) must be an integer")
        }
    }

    private func runSetParticleSystem(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        guard let entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
        var ps = entity.particles ?? ParticleSystem()

        if a.fields["enabled"] != nil { ps.enabled = try a.bool("enabled", default: ps.enabled) }
        if let raw = a.fields["maxParticles"] { ps.maxParticles = try jsonInt(raw, field: "maxParticles") }
        if a.fields["rate"] != nil { ps.rate = try a.float("rate", default: ps.rate) }
        if a.fields["lifetimeMin"] != nil { ps.lifetimeMin = try a.float("lifetimeMin", default: ps.lifetimeMin) }
        if a.fields["lifetimeMax"] != nil { ps.lifetimeMax = try a.float("lifetimeMax", default: ps.lifetimeMax) }
        if a.fields["speedMin"] != nil { ps.speedMin = try a.float("speedMin", default: ps.speedMin) }
        if a.fields["speedMax"] != nil { ps.speedMax = try a.float("speedMax", default: ps.speedMax) }
        if a.fields["rotationSpeedMin"] != nil { ps.rotationSpeedMin = try a.float("rotationSpeedMin", default: ps.rotationSpeedMin) }
        if a.fields["rotationSpeedMax"] != nil { ps.rotationSpeedMax = try a.float("rotationSpeedMax", default: ps.rotationSpeedMax) }
        if a.fields["drag"] != nil { ps.drag = try a.float("drag", default: ps.drag) }
        if a.fields["gravityScale"] != nil { ps.gravityScale = try a.float("gravityScale", default: ps.gravityScale) }
        if a.fields["space"] != nil {
            let raw = try a.string("space")
            guard let space = ParticleSpace(rawValue: raw) else {
                throw Fault("space must be one of " + ParticleSpace.allCases.map(\.rawValue).joined(separator: ", "))
            }
            ps.space = space
        }
        if a.fields["blend"] != nil {
            let raw = try a.string("blend")
            guard let blend = ParticleBlend(rawValue: raw) else {
                throw Fault("blend must be one of " + ParticleBlend.allCases.map(\.rawValue).joined(separator: ", "))
            }
            ps.blend = blend
        }
        if let raw = a.fields["texture"] {
            if raw == .null {
                ps.texture = nil
            } else if case .string(let s) = raw {
                ps.texture = s
            } else {
                throw Fault("texture must be a string or null")
            }
        }
        if let raw = a.fields["seed"] {
            switch raw {
            case .integer(let i) where i >= 0:
                ps.seed = UInt64(i)
            case .string(let s):
                guard let parsed = UInt64(s) else { throw Fault("seed must be a non-negative integer") }
                ps.seed = parsed
            default:
                throw Fault("seed must be a non-negative integer")
            }
        }
        if let raw = a.fields["prewarmTicks"] { ps.prewarmTicks = try jsonInt(raw, field: "prewarmTicks") }

        if let raw = a.fields["shape"] {
            ps.shape = try parseParticleShape(raw)
        }
        if let raw = a.fields["collision"] {
            ps.collision = try parseParticleCollision(raw)
        }
        if let raw = a.fields["renderMode"] {
            ps.renderMode = try parseParticleRenderMode(raw)
        }
        if let raw = a.fields["bursts"] {
            ps.bursts = try parseParticleBursts(raw)
        }
        if let raw = a.fields["sizeRamp"] {
            ps.sizeRamp = try parseSizeRamp(raw)
        }
        if let raw = a.fields["colorRamp"] {
            ps.colorRamp = try parseColorRamp(raw)
        }

        try game.setParticleSystem(ps, for: name)
        return changed(game.entities[name])
    }

    private func parseParticleShape(_ raw: JSON) throws -> ParticleEmitterShape {
        if case .string(let s) = raw {
            switch s {
            case "point": return .point
            case "surfaceMesh": return .surfaceMesh
            default: throw Fault("shape string must be point or surfaceMesh; use an object with kind for sphere, box, or cone")
            }
        }
        guard case .object(let obj) = raw, case .string(let kindStr) = obj["kind"] else {
            throw Fault("shape must be point, surfaceMesh, or an object with kind")
        }
        switch kindStr {
        case "point":
            return .point
        case "surfaceMesh":
            return .surfaceMesh
        case "sphere":
            let r = try obj["radius"].map { try jsonFloat($0, field: "shape.radius") } ?? 0.5
            return .sphere(radius: r)
        case "box":
            if let ext = obj["extents"] {
                guard case .array(let arr) = ext, arr.count == 3 else {
                    throw Fault("shape.extents must be [x, y, z]")
                }
                let x = try jsonFloat(arr[0], field: "shape.extents[0]")
                let y = try jsonFloat(arr[1], field: "shape.extents[1]")
                let z = try jsonFloat(arr[2], field: "shape.extents[2]")
                return .box(extents: V3(x, y, z))
            }
            return .box(extents: V3(repeating: 1))
        case "cone":
            let angle = try obj["angle"].map { try jsonFloat($0, field: "shape.angle") } ?? 0.35
            let radius = try obj["radius"].map { try jsonFloat($0, field: "shape.radius") } ?? 0.1
            return .cone(angle: angle, radius: radius)
        default:
            throw Fault("shape.kind must be one of " + ParticleEmitterShape.Kind.allCases.map(\.rawValue).joined(separator: ", "))
        }
    }

    private func parseParticleCollision(_ raw: JSON) throws -> ParticleCollision {
        if case .string(let s) = raw {
            switch s {
            case "none": return .none
            case "kill": return .kill
            case "bounce": return .bounce(restitution: 0.5, friction: 0.2)
            default: throw Fault("collision must be none, kill, or bounce")
            }
        }
        guard case .object(let obj) = raw, case .string(let kindStr) = obj["kind"] else {
            throw Fault("collision must be none, kill, or an object with kind")
        }
        switch kindStr {
        case "none": return .none
        case "kill": return .kill
        case "bounce":
            let rest = try obj["restitution"].map { try jsonFloat($0, field: "collision.restitution") } ?? 0.5
            let fric = try obj["friction"].map { try jsonFloat($0, field: "collision.friction") } ?? 0.2
            return .bounce(restitution: rest, friction: fric)
        default:
            throw Fault("collision.kind must be one of none, bounce, kill")
        }
    }

    private func parseParticleRenderMode(_ raw: JSON) throws -> ParticleRenderMode {
        if case .string(let s) = raw {
            if s == "billboard" { return .billboard }
            throw Fault("renderMode string must be billboard; use an object with kind for stretchedBillboard or mesh")
        }
        guard case .object(let obj) = raw, case .string(let kindStr) = obj["kind"] else {
            throw Fault("renderMode must be billboard or an object with kind")
        }
        switch kindStr {
        case "billboard":
            return .billboard
        case "stretchedBillboard":
            let ss = try obj["speedScale"].map { try jsonFloat($0, field: "renderMode.speedScale") } ?? 0.08
            let ls = try obj["lengthScale"].map { try jsonFloat($0, field: "renderMode.lengthScale") } ?? 1.0
            return .stretchedBillboard(speedScale: ss, lengthScale: ls)
        case "mesh":
            guard case .string(let shape) = obj["shape"] else {
                throw Fault("renderMode.shape must be a string when kind is mesh")
            }
            return .mesh(shape: shape)
        default:
            throw Fault("renderMode.kind must be one of billboard, stretchedBillboard, mesh")
        }
    }

    private func parseParticleBursts(_ raw: JSON) throws -> [ParticleBurst] {
        guard case .array(let items) = raw else { throw Fault("bursts must be an array") }
        var out: [ParticleBurst] = []
        out.reserveCapacity(items.count)
        for (i, item) in items.enumerated() {
            guard case .object(let obj) = item,
                  let tRaw = obj["tick"], let cRaw = obj["count"] else {
                throw Fault("bursts[\(i)] must be an object with tick and count")
            }
            let tick = try jsonInt(tRaw, field: "bursts[\(i)].tick")
            let count = try jsonInt(cRaw, field: "bursts[\(i)].count")
            let cycles = try obj["cycles"].map { try jsonInt($0, field: "bursts[\(i)].cycles") }
            let interval = try obj["intervalTicks"].map { try jsonInt($0, field: "bursts[\(i)].intervalTicks") }
            out.append(ParticleBurst(tick: tick, count: count, cycles: cycles, intervalTicks: interval))
        }
        return out
    }

    private func parseSizeRamp(_ raw: JSON) throws -> [ParticleScalarStop] {
        guard case .array(let items) = raw else { throw Fault("sizeRamp must be an array") }
        var out: [ParticleScalarStop] = []
        out.reserveCapacity(items.count)
        for (i, item) in items.enumerated() {
            guard case .object(let obj) = item,
                  let tRaw = obj["t"], let vRaw = obj["value"] else {
                throw Fault("sizeRamp[\(i)] must be an object with t and value")
            }
            let t = try jsonFloat(tRaw, field: "sizeRamp[\(i)].t")
            let v = try jsonFloat(vRaw, field: "sizeRamp[\(i)].value")
            out.append(ParticleScalarStop(t: t, value: v))
        }
        return out
    }

    private func parseColorRamp(_ raw: JSON) throws -> [ParticleColorStop] {
        guard case .array(let items) = raw else { throw Fault("colorRamp must be an array") }
        var out: [ParticleColorStop] = []
        out.reserveCapacity(items.count)
        for (i, item) in items.enumerated() {
            guard case .object(let obj) = item,
                  let tRaw = obj["t"], let cRaw = obj["color"] else {
                throw Fault("colorRamp[\(i)] must be an object with t and color")
            }
            let t = try jsonFloat(tRaw, field: "colorRamp[\(i)].t")
            guard case .array(let arr) = cRaw, arr.count == 4 else {
                throw Fault("colorRamp[\(i)].color must be [r, g, b, a]")
            }
            let r = try jsonFloat(arr[0], field: "colorRamp[\(i)].color[0]")
            let g = try jsonFloat(arr[1], field: "colorRamp[\(i)].color[1]")
            let b = try jsonFloat(arr[2], field: "colorRamp[\(i)].color[2]")
            let al = try jsonFloat(arr[3], field: "colorRamp[\(i)].color[3]")
            out.append(ParticleColorStop(t: t, color: V4(r, g, b, al)))
        }
        return out
    }
}
