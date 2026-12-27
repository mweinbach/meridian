import Foundation
import Meridian

extension Catalog {
    static let smokeCommands: [String: Operation] = [
        "setSmokeVolume": Operation(
            "Attach or update a 3D Eulerian smoke/fire domain or static heterogeneous fog box on an entity. The entity's world transform and scale define the bounding box [-0.5, 0.5]^3 * scale.",
            required: ["name"],
            [
                "name": "entity ID",
                "resolution": "grid resolution [nx, ny, nz], each \(SmokeVolume.axisRange), product <= \(SmokeVolume.maximumCells), high-resolution scene <= \(SmokeVolume.maximumSceneCells) cells, cells x pressureIterations <= \(SmokeVolume.maximumPressureUpdates) per domain (bake large grids offline), default [32,32,32]",
                "kind": "smoke (default) | fire | fireAndSmoke",
                "buoyancy": "upward buoyancy acceleration per unit temperature (-50...50), default 2.5",
                "smokeWeight": "downward weight per unit smoke density (-50...50), default 0.15",
                "vorticity": "vorticity confinement strength (0...20), default 1.5",
                "dissolve": "exponential density decay per second (0...20; 0 never dissolves), default 0.25",
                "cooling": "exponential temperature decay per second toward 0 (0...20), default 1.8",
                "burnRate": "fuel consumption rate per second (0...20), default 4.0",
                "heatRelease": "temperature released per unit burned fuel (0...20), default 2.5",
                "sootYield": "smoke density added per unit burned fuel for fireAndSmoke (0...10), default 1.2",
                "viscosity": "velocity viscosity (0...5), default 0",
                "diffusion": "scalar density diffusion (0...5), default 0",
                "pressureIterations": "pressure projection iterations per tick (8...120, at most \(SmokeVolume.maximumPressureUpdates) / cell count), default 32",
                "openBounds": "true for zero-pressure outflow walls, false for closed walls, default true",
                "closedFloor": "when openBounds is true, keep the -Y floor closed; null clears to default false",
                "color": "linear RGB smoke scattering albedo [r,g,b] in 0...1, default [0.75,0.75,0.78]",
                "densityScale": "extinction multiplier in 1/m (0.01...100), default 4.0",
                "anisotropy": "Henyey-Greenstein phase g (-0.9...0.9), default 0.35",
                "emissionStrength": "blackbody fire emission multiplier (0...500), default 12.0",
                "blackbodyTint": "optional linear RGB tint [r,g,b] in 0...10; null clears to white",
                "temperatureRange": "optional [minK, maxK] Kelvin mapping for normalized temperature 0...1; null clears to [800,3200]",
                "stepSize": "optional raymarch step in voxels (0.25...4.0); null clears to 0.75",
                "ambientDensity": "optional static local fog density added everywhere in the box (0...10); null clears to 0",
                "noiseAmount": "optional 3D fBM breakup fraction for ambientDensity (0...1); null clears to 0",
                "noiseScale": "optional spatial frequency of ambientDensity noise in cycles per domain (0.05...64); null clears to 3.0",
                "dragStrength": "optional aerodynamic drag pushing dynamic rigid bodies and deformables toward local smoke velocity (0...100); null clears to 0 (off)",
                "fireLighting": "surface lighting from hot voxels: off (default), live (1 point), offline (up to 4 points)",
                "enabled": "enable simulation and rendering, default true"
            ]
        ),
        "clearSmokeVolume": Operation(
            "Remove an entity's smokeVolume component and drop its live voxel grid.",
            required: ["name"],
            ["name": "entity ID"]
        ),
        "setSmokeEmitter": Operation(
            "Attach or update a smoke/fire emitter on an entity. Uses the entity's world position, rotation, and scale.",
            required: ["name"],
            [
                "name": "entity ID",
                "shape": "sphere (default) | box | cylinder",
                "density": "target injected smoke density (0...50), default 1.5",
                "temperature": "target injected temperature (0...20), default 2.0",
                "fuel": "target injected fuel (0...20), default 0",
                "velocity": "injection velocity [x,y,z] in m/s (rotated by emitter orientation), default [0,1.5,0]",
                "noise": "deterministic 3D value-noise breakup fraction (0...1); null clears to 0.25",
                "rate": "injection blend rate per second (0...60), default 10",
                "enabled": "enable injection, default true"
            ]
        ),
        "clearSmokeEmitter": Operation(
            "Remove an entity's smokeEmitter component.",
            required: ["name"],
            ["name": "entity ID"]
        ),
        "smokeReport": Operation(
            "Report smokeVolume resolution, density/mass/fuel, peaks, cell counts, divergence and step tick. scalarWork includes occupied and transport bricks, cells and scratch bytes after advection. Large domains also report estimatedSolverBytes and maximumPressureIterations. Omit ticks to inspect the budget without simulating.",
            required: ["name"],
            [
                "name": "entity ID with a smokeVolume",
                "ticks": "optional preview ticks (0...216000). Large domains share \(SmokeVolume.maximumPressureUpdates) pressure updates per fork. Omit for a live report."
            ]
        ),
        "smokeSample": Operation(
            "Sample trilinear (density, temperature, fuel, velocity) at one or more world-space points.",
            required: ["points"],
            [
                "points": "1...1024 world-space points [[x,y,z], ...]",
                "name": "optional single smokeVolume entity ID; omit to sum all active smoke domains",
                "ticks": "optional preview ticks (0...216000). Large domains share \(SmokeVolume.maximumPressureUpdates) pressure updates per fork. Omit for live samples."
            ]
        ),
        "exportSmokeVDBSequence": Operation(
            "Export an inclusive tick range of a smoke domain as numbered world-space .vdb files and manifest.json. Supply a checked .mcache bake or a sequence to simulate on a fork. The live game is unchanged.",
            required: ["name", "path", "firstTick", "lastTick"],
            [
                "name": "entity ID with a smokeVolume",
                "path": "new workspace-relative or @folder output directory",
                "cache": "workspace-relative or @folder .mcache path; stale or short bakes fail",
                "sequence": "authored sequence name; required without cache, checked against the source if both are given",
                "firstTick": "first source frame, 0...216000 at 60 Hz",
                "lastTick": "last source tick (inclusive), firstTick...216000",
                "every": "positive interval between exports in ticks, default 1"
            ]
        ),
        "exportSmokeVDB": Operation(
            "Export a smokeVolume entity's active voxel grids (density, temperature, and fuel when active) to an uncompressed OpenVDB v224 .vdb file with its world-space AffineMap transform.",
            required: ["name", "path"],
            [
                "name": "entity ID with a smokeVolume",
                "path": "workspace-relative or @folder output .vdb path, e.g. @builds/smoke.vdb"
            ]
        )
    ]

    static func smokeParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard smokeCommands[operation] != nil else { return nil }
        let number: JSON = .object(["type": .string("number")])
        func vec3(_ low: Double? = nil, _ high: Double? = nil, nullable: Bool = false) -> [String: JSON] {
            var item: [String: JSON] = ["type": .string("number")]
            if let low { item["minimum"] = .real(low) }
            if let high { item["maximum"] = .real(high) }
            let arr: [String: JSON] = [
                "type": .string("array"),
                "items": .object(item),
                "minItems": .integer(3),
                "maxItems": .integer(3)
            ]
            if nullable {
                return ["anyOf": .array([.object(arr), .object(["type": .string("null")])])]
            }
            return arr
        }
        func num(_ low: Double, _ high: Double, integer: Bool = false, nullable: Bool = false) -> [String: JSON] {
            let base: JSON = .object([
                "type": .string(integer ? "integer" : "number"),
                "minimum": .real(low),
                "maximum": .real(high)
            ])
            if nullable {
                return ["anyOf": .array([base, .object(["type": .string("null")])])]
            }
            return [
                "type": .string(integer ? "integer" : "number"),
                "minimum": .real(low),
                "maximum": .real(high)
            ]
        }
        func choices(_ values: [String]) -> [String: JSON] {
            ["type": .string("string"), "enum": .array(values.map(JSON.string))]
        }

        var shape: [String: JSON]
        switch name {
        case "name", "path", "cache", "sequence":
            shape = ["type": .string("string")]
        case "firstTick", "lastTick": shape = num(0, 216_000, integer: true)
        case "every": shape = num(1, 216_000, integer: true)
        case "resolution":
            shape = [
                "type": .string("array"),
                "items": .object(["type": .string("integer"), "minimum": .integer(SmokeVolume.axisRange.lowerBound),
                                  "maximum": .integer(SmokeVolume.axisRange.upperBound)]),
                "minItems": .integer(3),
                "maxItems": .integer(3)
            ]
        case "kind": shape = choices(SmokeVolumeKind.allCases.map(\.rawValue))
        case "fireLighting": shape = choices(SmokeFireLighting.allCases.map(\.rawValue))
        case "shape": shape = choices(SmokeEmitterShape.allCases.map(\.rawValue))
        case "buoyancy", "smokeWeight": shape = num(-50, 50)
        case "vorticity", "dissolve", "cooling", "burnRate", "heatRelease": shape = num(0, 20)
        case "sootYield": shape = num(0, 10)
        case "viscosity", "diffusion": shape = num(0, 5)
        case "pressureIterations": shape = num(8, 120, integer: true)
        case "openBounds", "enabled": shape = ["type": .string("boolean")]
        case "closedFloor": shape = ["type": .array([.string("boolean"), .string("null")])]
        case "color": shape = vec3(0, 1)
        case "densityScale": shape = num(0.01, 100)
        case "anisotropy": shape = num(-0.9, 0.9)
        case "emissionStrength": shape = num(0, 500)
        case "blackbodyTint": shape = vec3(0, 10, nullable: true)
        case "temperatureRange":
            let arr: JSON = .object([
                "type": .string("array"),
                "items": .object(["type": .string("number"), "minimum": .real(100), "maximum": .real(20_000)]),
                "minItems": .integer(2),
                "maxItems": .integer(2)
            ])
            shape = ["anyOf": .array([arr, .object(["type": .string("null")])])]
        case "stepSize": shape = num(0.25, 4.0, nullable: true)
        case "ambientDensity": shape = num(0, 10, nullable: true)
        case "noiseAmount", "noise": shape = num(0, 1, nullable: true)
        case "noiseScale": shape = num(0.05, 64, nullable: true)
        case "dragStrength": shape = num(0, 100, nullable: true)
        case "density": shape = num(0, 50)
        case "temperature", "fuel": shape = num(0, 20)
        case "velocity": shape = vec3()
        case "rate": shape = num(0, 60)
        case "ticks": shape = num(0, 216_000, integer: true)
        case "points":
            shape = [
                "type": .string("array"),
                "items": .object([
                    "type": .string("array"),
                    "items": number,
                    "minItems": .integer(3),
                    "maxItems": .integer(3)
                ]),
                "minItems": .integer(1),
                "maxItems": .integer(1024)
            ]
        default:
            return nil
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

extension AgentSession {
    func smokeOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        switch op {
        case "setSmokeVolume":
            return try runSetSmokeVolume(a)
        case "clearSmokeVolume":
            let name = try a.string("name")
            guard var entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
            entity.smokeVolume = nil
            try game.upsert(entity)
            return changed(game.entities[name])
        case "setSmokeEmitter":
            return try runSetSmokeEmitter(a)
        case "clearSmokeEmitter":
            let name = try a.string("name")
            guard var entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
            entity.smokeEmitter = nil
            try game.upsert(entity)
            return changed(game.entities[name])
        case "smokeReport":
            let name = try a.string("name")
            let target = try smokePreview(a)
            return try target.smokeReport(name)
        case "smokeSample":
            let points: [D3] = try a.vectors("points")
            guard (1...1024).contains(points.count) else {
                throw Fault("points must contain 1...1024 [x,y,z] world points")
            }
            let name = try a.optionalString("name")
            let target = try smokePreview(a)
            return try points.map { try target.smokeSample(at: $0, entity: name) }
        case "exportSmokeVDBSequence":
            let id = try a.string("name")
            let path = try a.string("path")
            let output = try workspaceURL(expanded(path))
            let cache = try a.optionalString("cache").map { try file($0, suffix: ".mcache") }
            let manifest = try game.exportSmokeVDBSequence(
                entity: id, to: output, firstTick: a.integer("firstTick", default: -1),
                lastTick: a.integer("lastTick", default: -1), every: a.integer("every", default: 1),
                cache: cache, sequence: a.optionalString("sequence")
            )
            return SmokeSequenceResult(path: path, manifest: path + "/manifest.json",
                                       frames: manifest.frames.count, bytes: manifest.frames.reduce(0) { $0 + $1.bytes })
        case "exportSmokeVDB":
            let name = try a.string("name")
            let path = try a.string("path")
            guard let entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
            guard entity.smokeVolume != nil else { throw Fault("Entity \(name) does not have a smokeVolume") }
            let url = try file(path, suffix: ".vdb")
            let report = try game.exportSmokeVDB(entity: name, to: url)
            return OpenVDBExportReport(
                path: path,
                entity: report.entity,
                resolution: report.resolution,
                grids: report.grids,
                activeVoxels: report.activeVoxels,
                leafNodes: report.leafNodes,
                bytes: report.bytes
            )
        default:
            throw Fault("Unknown smoke operation \(op)")
        }
    }

    /// A read-only preview steps the entire fork, including domains other than the target.
    private func smokePreview(_ a: Arguments) throws -> Game {
        guard a.fields["ticks"] != nil else { return game }
        let ticks = try a.integer("ticks", default: 0)
        if ticks > 0 {
            var work = 0
            for entity in game.entities.values {
                guard let grid = entity.smokeVolume, grid.isEnabled, grid.isHighResolution else { continue }
                work += grid.cellCount * grid.pressureIterations
            }
            if work > 0, ticks > SmokeVolume.maximumPressureUpdates / work {
                throw Fault("Large smoke grids allow \(SmokeVolume.maximumPressureUpdates / work) preview ticks in this scene. Omit ticks for a live query or bake a longer simulation offline.")
            }
        }
        return try previewGame(a)
    }

    private func runSetSmokeVolume(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        guard var entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
        var vol = entity.smokeVolume ?? SmokeVolume()

        if let raw = a.fields["resolution"] {
            guard case .array(let items) = raw, items.count == 3 else {
                throw Fault("resolution must be an array of 3 integers [nx, ny, nz]")
            }
            var res: [Int] = []
            for item in items {
                guard case .integer(let n) = item else {
                    throw Fault("resolution entries must be integers")
                }
                res.append(n)
            }
            vol.resolution = res
        }
        if a.fields["kind"] != nil {
            let raw = try a.string("kind")
            guard let kind = SmokeVolumeKind(rawValue: raw) else {
                throw Fault("kind must be one of " + SmokeVolumeKind.allCases.map(\.rawValue).joined(separator: ", "))
            }
            vol.kind = kind
        }
        if a.fields["buoyancy"] != nil { vol.buoyancy = try a.float("buoyancy", default: vol.buoyancy) }
        if a.fields["smokeWeight"] != nil { vol.smokeWeight = try a.float("smokeWeight", default: vol.smokeWeight) }
        if a.fields["vorticity"] != nil { vol.vorticity = try a.float("vorticity", default: vol.vorticity) }
        if a.fields["dissolve"] != nil { vol.dissolve = try a.float("dissolve", default: vol.dissolve) }
        if a.fields["cooling"] != nil { vol.cooling = try a.float("cooling", default: vol.cooling) }
        if a.fields["burnRate"] != nil { vol.burnRate = try a.float("burnRate", default: vol.burnRate) }
        if a.fields["heatRelease"] != nil { vol.heatRelease = try a.float("heatRelease", default: vol.heatRelease) }
        if a.fields["sootYield"] != nil { vol.sootYield = try a.float("sootYield", default: vol.sootYield) }
        if a.fields["viscosity"] != nil { vol.viscosity = try a.float("viscosity", default: vol.viscosity) }
        if a.fields["diffusion"] != nil { vol.diffusion = try a.float("diffusion", default: vol.diffusion) }
        if let raw = a.fields["pressureIterations"] {
            guard case .integer(let n) = raw else {
                throw Fault("pressureIterations must be an integer")
            }
            vol.pressureIterations = n
        }
        if a.fields["openBounds"] != nil { vol.openBounds = try a.bool("openBounds", default: vol.openBounds) }
        if let val = a.fields["closedFloor"] {
            vol.closedFloor = val == .null ? nil : try a.bool("closedFloor", default: false)
        }
        if a.fields["color"] != nil { vol.color = try a.vector("color", default: vol.color) }
        if a.fields["densityScale"] != nil { vol.densityScale = try a.float("densityScale", default: vol.densityScale) }
        if a.fields["anisotropy"] != nil { vol.anisotropy = try a.float("anisotropy", default: vol.anisotropy) }
        if a.fields["emissionStrength"] != nil { vol.emissionStrength = try a.float("emissionStrength", default: vol.emissionStrength) }
        if a.fields["fireLighting"] != nil {
            guard let mode = SmokeFireLighting(rawValue: try a.string("fireLighting")) else {
                throw Fault("fireLighting must be off, live or offline")
            }
            vol.fireLighting = mode == .off ? nil : mode
        }
        if let val = a.fields["blackbodyTint"] {
            vol.blackbodyTint = val == .null ? nil : try a.vector("blackbodyTint", default: V3(repeating: 1))
        }
        if let val = a.fields["temperatureRange"] {
            if val == .null {
                vol.temperatureRange = nil
            } else {
                guard case .array(let items) = val, items.count == 2 else {
                    throw Fault("temperatureRange must be [minK, maxK]")
                }
                func parseFloat(_ j: JSON) throws -> Float {
                    switch j {
                    case .real(let d): return Float(d)
                    case .integer(let i): return Float(i)
                    default: throw Fault("temperatureRange entries must be numbers")
                    }
                }
                vol.temperatureRange = [try parseFloat(items[0]), try parseFloat(items[1])]
            }
        }
        if let val = a.fields["stepSize"] {
            vol.stepSize = val == .null ? nil : try a.float("stepSize", default: 0.75)
        }
        if let val = a.fields["ambientDensity"] {
            vol.ambientDensity = val == .null ? nil : try a.float("ambientDensity", default: 0)
        }
        if let val = a.fields["noiseAmount"] {
            vol.noiseAmount = val == .null ? nil : try a.float("noiseAmount", default: 0)
        }
        if let val = a.fields["noiseScale"] {
            vol.noiseScale = val == .null ? nil : try a.float("noiseScale", default: 3.0)
        }
        if let val = a.fields["dragStrength"] {
            vol.dragStrength = val == .null ? nil : try a.float("dragStrength", default: 0)
        }
        if a.fields["enabled"] != nil { vol.enabled = try a.bool("enabled", default: true) }

        entity.smokeVolume = vol
        try game.upsert(entity)
        return changed(game.entities[name])
    }

    private func runSetSmokeEmitter(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        guard var entity = game.entities[name] else { throw Fault("No entity named \(name)", code: "notFound") }
        var em = entity.smokeEmitter ?? SmokeEmitter()

        if a.fields["shape"] != nil {
            let raw = try a.string("shape")
            guard let shape = SmokeEmitterShape(rawValue: raw) else {
                throw Fault("shape must be one of " + SmokeEmitterShape.allCases.map(\.rawValue).joined(separator: ", "))
            }
            em.shape = shape
        }
        if a.fields["density"] != nil { em.density = try a.float("density", default: em.density) }
        if a.fields["temperature"] != nil { em.temperature = try a.float("temperature", default: em.temperature) }
        if a.fields["fuel"] != nil { em.fuel = try a.float("fuel", default: em.fuel) }
        if a.fields["velocity"] != nil { em.velocity = try a.vector("velocity", default: em.velocity) }
        if let val = a.fields["noise"] {
            em.noise = val == .null ? nil : try a.float("noise", default: 0.25)
        }
        if a.fields["rate"] != nil { em.rate = try a.float("rate", default: em.rate) }
        if a.fields["enabled"] != nil { em.enabled = try a.bool("enabled", default: true) }

        entity.smokeEmitter = em
        try game.upsert(entity)
        return changed(game.entities[name])
    }
}

private struct SmokeSequenceResult: Encodable {
    let path, manifest: String
    let frames, bytes: Int
}
