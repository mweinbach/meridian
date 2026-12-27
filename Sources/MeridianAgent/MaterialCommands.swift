import Foundation
import Meridian

extension Catalog {
    static let materialCommands: [String: Operation] = [
        "material": Operation("Manage the scene's named surface materials. Bind with put.visualMaterial; an entity's inline color tints, emission adds (its map and strength override), nonzero metallic, roughness other than 0.7 and any map, shading, alphaCutoff, uv or physicalMaterial override the material.", required: ["action"], [
            "action": "list | get | set | rename | remove | assign | users | extract | shaderInfo (backend diagnostics)",
            "name": "material key; built-in presets: \(VisualMaterial.presets.keys.sorted().joined(separator: ", "))",
            "base": "set: copy a material or preset before applying fields",
            "color": "base color linear RGB", "emission": "emitted radiance linear RGB",
            "emissionMap": "color texture key whose texels scale emission, or null; with no emission color the map glows at its own values",
            "emissionStrength": "multiplier on emitted radiance, 0...65504, or null for 1",
            "metallic": "0...1", "roughness": "0...1",
            "shaderInputs": "set: patch {nodeID:{input:value,...},...} on the stored live graph without resending it. Use null on an input to disconnect or reset it.",
            "shaderGraph": "{nodes:{id:{kind,...inputs}},outputs:{\(ShaderGraph.surface.map { $0.name + " " + $0.type.rawValue }.joined(separator: ", "))},bakeSize?} or null. Link by node ID. Up to \(ShaderGraph.maxNodes) nodes and \(ShaderGraph.maxImages) images. Layer outputs and large networks use UV maps. Keep facing on color, roughness or metallic within \(ShaderGraph.liveNodes) nodes and \(ShaderGraph.maxTextures) textures. Kinds: \(ShaderGraph.Kind.allCases.map(\.rawValue).joined(separator: ", ")). See Docs/ShaderGraphs.md",
            "texture": "sRGB color texture key or null", "normalMap": "normal key or null", "orm": "ORM key or null",
            "height": "height texture key or null; exported as USD displacement",
            "shading": "standard | foliage | skin | hair | fabric | eye | glass or null",
            "alphaCutoff": "alpha test in 0...1 or null", "uv": "uvMapping object or null",
            "physicalMaterial": "physical material for contact mechanics or null",
            "specular": "dielectric F0 scale in 0...2, or null for 1 (0...1 matches glTF specularFactor)",
            "specularTint": "linear RGB tint in 0...1 on dielectric F0, or null for white",
            "ior": "dielectric index of refraction in 1...3, or null for 1.5",
            "clearcoat": "IOR 1.5 clearcoat lobe weight in 0...1, or null for 0",
            "clearcoatRoughness": "clearcoat GGX roughness in 0...1, or null for 0.03",
            "sheen": "Charlie microfiber sheen weight in 0...1, or null for 0",
            "sheenRoughness": "sheen roughness in 0...1, or null for 0.5",
            "sheenTint": "linear RGB sheen tint in 0...1, or null for white",
            "transmission": "dielectric transmission weight in 0...1, or null for 0",
            "attenuationColor": "linear RGB volume transmittance color in 0...1, or null for white",
            "attenuationDistance": "Beer-Lambert attenuation distance in meters (0.0001...1000000), or null for no absorption",
            "thinWalled": "skip refraction bend and volume absorption (bool or null for false)",
            "subsurface": "subsurface scattering weight in 0...1, or null for 0",
            "subsurfaceRadius": "per-channel mean free path in meters (0.0001...10), or null for [1, 0.2, 0.1]",
            "subsurfaceScale": "multiplier on subsurfaceRadius in meters (0...10), or null for 0.02",
            "opacity": "smooth geometric opacity in 0...1, or null for 1",
            "anisotropy": "anisotropic GGX strength in 0...1, or null for 0 (isotropic)",
            "anisotropyRotation": "anisotropic tangent frame rotation in 0...1 turns (0...2*pi radians), or null for 0",
            "energyCompensation": "enable Turquin multiple-scattering GGX energy compensation (bool or null for false)",
            "clearcoatMap": "single-channel (red) texture key multiplying clearcoat, or null",
            "sheenMap": "single-channel (red) texture key multiplying sheen, or null",
            "transmissionMap": "single-channel (red) texture key multiplying transmission, or null",
            "opacityMap": "single-channel (red) texture key multiplying opacity, or null",
            "to": "rename: new key", "entities": "assign: entity IDs", "entity": "extract: entity whose inline look becomes the material",
            "keepOverrides": "assign: keep each entity's inline look as overrides, default true; false resets it to neutral"
        ])
    ]
}

private struct MaterialListing: Encodable {
    let materials: [String: VisualMaterial]
    let presets: [String]
    let users: [String: [String]]
}

extension AgentSession {
    func material(_ a: Arguments) throws -> any Encodable {
        let action = try a.string("action")
        let allowed: Set<String>
        switch action {
        case "list": allowed = []
        case "get", "users", "remove", "shaderInfo": allowed = ["name"]
        case "set": allowed = ["name", "base", "color", "emission", "metallic", "roughness", "texture", "normalMap", "orm",
                               "height", "shading", "alphaCutoff", "uv", "physicalMaterial", "emissionMap", "emissionStrength",
                               "specular", "specularTint", "ior", "clearcoat", "clearcoatRoughness",
                               "sheen", "sheenRoughness", "sheenTint",
                               "transmission", "attenuationColor", "attenuationDistance", "thinWalled",
                               "subsurface", "subsurfaceRadius", "subsurfaceScale", "opacity",
                               "anisotropy", "anisotropyRotation", "energyCompensation",
                               "clearcoatMap", "sheenMap", "transmissionMap", "opacityMap", "shaderGraph", "shaderInputs"]
        case "rename": allowed = ["name", "to"]
        case "assign": allowed = ["name", "entities", "keepOverrides"]
        case "extract": allowed = ["name", "entity"]
        default: throw Fault("Unknown material action \(action)")
        }
        for key in a.fields.keys where !["op", "id", "action"].contains(key) && !allowed.contains(key) {
            throw Fault("\(key) does not apply to material \(action)")
        }
        do {
            return try materialAction(action, a)
        } catch let error as SceneError {
            throw Fault(Self.describe(error))
        }
    }

    private static func describe(_ error: SceneError) -> String {
        switch error {
        case .missingAsset(let key): "Unknown material, texture or physical material \(key)"
        case .invalidAsset(let key): "Invalid or reserved material \(key)"
        case .invalidEntity(let id, let reason?): "Material rejected by entity \(id): \(reason)"
        case .invalidEntity(let id, nil): "Material is in use or rejected by entity \(id)"
        case .invalidSnapshot(let reason): reason ?? "Invalid scene"
        }
    }

    func uvMapping(_ value: JSON) throws -> UVMapping {
        try Catalog.mapping.decode(value, at: "uv") { args in
            guard let projection = try UVMapping.Projection(rawValue: args.string("projection", default: "original")) else {
                throw Fault("Unknown UV projection")
            }
            let mapping = try UVMapping(projection: projection, scale: args.vector("scale", default: V2(repeating: 1)),
                                        offset: args.vector("offset", default: .zero), rotation: args.float("rotation", default: 0),
                                        blend: args.float("blend", default: 0))
            guard mapping.blend == 0 || projection == .box else { throw Fault("blend needs the box projection") }
            guard UVMapping.blendRange.contains(mapping.blend) else { throw Fault("blend must be in 0...0.5") }
            guard mapping.isValid else { throw Fault("Invalid UV transform") }
            return mapping
        }
    }

    private func materialAction(_ action: String, _ a: Arguments) throws -> any Encodable {
        switch action {
        case "list":
            let names = Set(game.entities.values.compactMap(\.visualMaterial))
            return MaterialListing(materials: game.visualMaterials, presets: VisualMaterial.presets.keys.sorted(),
                                   users: Dictionary(uniqueKeysWithValues: names.map { ($0, game.visualMaterialUsers($0)) }))
        case "get", "shaderInfo":
            let name = try a.string("name")
            guard let value = game.visualMaterial(named: name) else { throw Fault("Unknown material \(name)", code: "notFound") }
            if action == "shaderInfo" {
                return value.shaderGraph?.diagnostics(alphaCutoff: value.alphaCutoff ?? 0) ?? ["No shader graph"]
            }
            return value
        case "users": return game.visualMaterialUsers(try a.string("name"))
        case "remove":
            let name = try a.string("name")
            guard game.visualMaterials[name] != nil else { throw Fault("Unknown material \(name)", code: "notFound") }
            let users = game.visualMaterialUsers(name)
            guard users.isEmpty else { throw Fault("Material \(name) is used by \(users.joined(separator: ", "))") }
            try game.setVisualMaterial(nil, named: name)
            return changed(["removed": name])
        case "rename":
            let name = try a.string("name"), to = try a.string("to")
            try game.renameVisualMaterial(name, to: to)
            return changed(["name": to])
        case "assign":
            let name = try a.mapName("name", keeping: nil)
            let ids = try a.array("entities").map { value -> String in
                guard case .string(let id) = value else { throw Fault("entities must be strings") }
                return id
            }
            try game.assignVisualMaterial(name, to: ids, keepOverrides: a.bool("keepOverrides", default: true))
            return changed(ids.compactMap { game.entities[$0] })
        case "extract":
            return changed(try game.extractVisualMaterial(from: a.string("entity"), as: a.string("name")))
        default:
            let name = try a.string("name")
            var m: VisualMaterial
            if let base = try a.optionalString("base") {
                guard let source = game.visualMaterial(named: base) else { throw Fault("Unknown base material \(base)") }
                m = source
            } else { m = game.visualMaterials[name] ?? VisualMaterial() }
            m.color = try a.vector("color", default: m.color)
            m.emission = try a.vector("emission", default: m.emission)
            m.metallic = try a.float("metallic", default: m.metallic)
            m.roughness = try a.float("roughness", default: m.roughness)
            m.texture = try a.mapName("texture", keeping: m.texture)
            m.normalMap = try a.mapName("normalMap", keeping: m.normalMap)
            m.orm = try a.mapName("orm", keeping: m.orm)
            m.height = try a.mapName("height", keeping: m.height)
            m.emissionMap = try a.mapName("emissionMap", keeping: m.emissionMap)
            m.emissionStrength = try a.patch("emissionStrength", m.emissionStrength)
            m.shading = try a.patch("shading", m.shading)
            m.alphaCutoff = try a.patch("alphaCutoff", m.alphaCutoff)
            if let value = a.fields["uv"] { m.uv = value == .null ? nil : try uvMapping(value) }
            m.physicalMaterial = try a.mapName("physicalMaterial", keeping: m.physicalMaterial)
            m.specular = try a.patch("specular", m.specular)
            m.specularTint = try a.patch("specularTint", m.specularTint)
            m.ior = try a.patch("ior", m.ior)
            m.clearcoat = try a.patch("clearcoat", m.clearcoat)
            m.clearcoatRoughness = try a.patch("clearcoatRoughness", m.clearcoatRoughness)
            m.sheen = try a.patch("sheen", m.sheen)
            m.sheenRoughness = try a.patch("sheenRoughness", m.sheenRoughness)
            m.sheenTint = try a.patch("sheenTint", m.sheenTint)
            m.transmission = try a.patch("transmission", m.transmission)
            m.attenuationColor = try a.patch("attenuationColor", m.attenuationColor)
            m.attenuationDistance = try a.patch("attenuationDistance", m.attenuationDistance)
            m.thinWalled = try a.patch("thinWalled", m.thinWalled)
            m.subsurface = try a.patch("subsurface", m.subsurface)
            m.subsurfaceRadius = try a.patch("subsurfaceRadius", m.subsurfaceRadius)
            m.subsurfaceScale = try a.patch("subsurfaceScale", m.subsurfaceScale)
            m.opacity = try a.patch("opacity", m.opacity)
            m.anisotropy = try a.patch("anisotropy", m.anisotropy)
            m.anisotropyRotation = try a.patch("anisotropyRotation", m.anisotropyRotation)
            m.energyCompensation = try a.patch("energyCompensation", m.energyCompensation)
            m.clearcoatMap = try a.mapName("clearcoatMap", keeping: m.clearcoatMap)
            m.sheenMap = try a.mapName("sheenMap", keeping: m.sheenMap)
            m.transmissionMap = try a.mapName("transmissionMap", keeping: m.transmissionMap)
            m.opacityMap = try a.mapName("opacityMap", keeping: m.opacityMap)
            try applyShaderEdit(a, to: &m)
            if let reason = m.validationError { throw Fault(reason) }
            try game.setVisualMaterial(m, named: name)
            return changed(m)
        }
    }
}

private func applyShaderEdit(_ a: Arguments, to m: inout VisualMaterial) throws {
    guard a.fields["shaderGraph"] != nil || a.fields["shaderInputs"] != nil else { return }
    let encoder = JSONEncoder(), decoder = JSONDecoder()
    do {
        if let value = a.fields["shaderGraph"] {
            guard a.fields["shaderInputs"] == nil else { throw Fault("Supply shaderGraph or shaderInputs per edit") }
            if value == .null { m.shaderGraph = nil; return }
            guard case .object(let fields) = value, Set(fields.keys).subtracting(["bakeSize"]) == ["nodes", "outputs"] else {
                throw Fault("shaderGraph needs nodes, outputs and optional bakeSize")
            }
            m.shaderGraph = try decoder.decode(ShaderGraph.self, from: encoder.encode(value))
        } else if let delta = a.fields["shaderInputs"] {
            guard let graph = m.shaderGraph, case .object(let changes) = delta, !changes.isEmpty else {
                throw Fault("shaderInputs needs a node patch and an existing graph")
            }
            var nodes = graph.nodes
            for (id, change) in changes {
                guard var node = nodes[id], case .object(let fields) = change else { throw Fault("Invalid node edit at \(id)") }
                for (port, value) in fields {
                    guard let kind = ShaderGraph.Kind(rawValue: node.kind),
                          kind.defaults[port] != nil || kind.ports.contains(where: { $0.name == port }) else {
                        throw Fault("Unknown shader input \(id).\(port)")
                    }
                    node.inputs[port] = value == .null ? nil : try decoder.decode(TextureValue.self, from: encoder.encode(value))
                }
                nodes[id] = node
            }
            m.shaderGraph = try ShaderGraph(nodes: nodes, outputs: graph.outputs, bakeSize: graph.bakeSize)
        }
    } catch let error as TextureGraphError { throw Fault(error.message) }
    catch is DecodingError { throw Fault("Invalid shader data. Link nodes by ID and use literal parameters.") }
}

extension MCPServer {
    static let interchangeOperations: Set<String> = ["material", "exportUSD", "importUSD", "importFBX", "exportFBX", "importAlembic", "exportAlembic"]

    func interchangeShape(_ name: String, operation: String) -> [String: JSON] {
        func number(_ low: Double, _ high: Double, integer: Bool = false, nullable: Bool = false) -> [String: JSON] {
            let type = JSON.string(integer ? "integer" : "number")
            return ["type": nullable ? .array([type, .string("null")]) : type, "minimum": .real(low), "maximum": .real(high)]
        }
        let nullableString: [String: JSON] = ["type": .array([.string("string"), .string("null")])]
        func nullableVec3(_ low: Double, _ high: Double) -> [String: JSON] {
            ["type": .array([.string("array"), .string("null")]),
             "items": .object(["type": .string("number"), "minimum": .real(low), "maximum": .real(high)]),
             "minItems": .integer(3), "maxItems": .integer(3)]
        }
        switch name {
        case "shaderInputs":
            return ["type": .string("object"), "additionalProperties": .object(["type": .string("object")])]
        case "shaderGraph":
            let kinds = ShaderGraph.Kind.allCases.map { JSON.string($0.rawValue) }
            let sockets = Dictionary(uniqueKeysWithValues: ShaderGraph.surface.map { ($0.name, JSON.object(["type": .string("string")])) })
            let node: JSON = .object(["type": .string("object"),
                "properties": .object(["kind": .object(["enum": .array(kinds)])]),
                "required": .array([.string("kind")])])
            return ["type": .array([.string("object"), .string("null")]),
                    "properties": .object(["nodes": .object(["type": .string("object"),
                        "maxProperties": .integer(ShaderGraph.maxNodes), "additionalProperties": node]),
                        "bakeSize": .object(["type": .string("integer"), "enum": .array(ShaderGraph.resolutions.map { .integer($0) })]),
                        "outputs": .object(["type": .string("object"),
                            "properties": .object(sockets),
                            "additionalProperties": .bool(false)])]),
                    "required": .array([.string("nodes"), .string("outputs")]), "additionalProperties": .bool(false)]
        case "action":
            return ["type": .string("string"), "enum": .array(["list", "get", "set", "rename", "remove", "assign", "users", "extract", "shaderInfo"].map(JSON.string))]
        case "color", "emission":
            return ["type": .string("array"), "items": .object(["type": .string("number"), "minimum": .integer(0)]),
                    "minItems": .integer(3), "maxItems": .integer(3)]
        case "specularTint", "sheenTint", "attenuationColor": return nullableVec3(0, 1)
        case "subsurfaceRadius": return nullableVec3(0.0001, 10)
        case "metallic", "roughness": return number(0, 1)
        case "alphaCutoff", "clearcoat", "clearcoatRoughness", "sheen", "sheenRoughness",
             "transmission", "subsurface", "opacity", "anisotropy", "anisotropyRotation": return number(0, 1, nullable: true)
        case "specular": return number(0, 2, nullable: true)
        case "ior": return number(1, 3, nullable: true)
        case "attenuationDistance": return number(0.0001, 1_000_000, nullable: true)
        case "subsurfaceScale": return number(0, 10, nullable: true)
        case "thinWalled", "energyCompensation": return ["type": .array([.string("boolean"), .string("null")])]
        case "texture", "normalMap", "orm", "height", "physicalMaterial", "emissionMap",
             "clearcoatMap", "sheenMap", "transmissionMap", "opacityMap": return nullableString
        case "emissionStrength": return number(0, 65504, nullable: true)
        case "name" where operation == "material": return nullableString
        case "shading":
            return ["type": .array([.string("string"), .string("null")]),
                    "enum": .array(ShadingModel.allCases.map { JSON.string($0.rawValue) } + [.null])]
        case "entities": return ["type": .string("array"), "items": .object(["type": .string("string")])]
        case "keepOverrides", "deforming", "camera", "lights": return ["type": .string("boolean")]
        case "mode" where operation == "exportFBX":
            return ["type": .string("string"), "enum": .array([.string("snapshot"), .string("animated")])]
        case "ticks" where operation == "exportAlembic" || operation == "exportFBX": return number(0, 216000, integer: true)
        case "ticks": return number(0, Double(USDExportOptions.maximumTicks), integer: true)
        case "stride": return number(1, 600, integer: true)
        case "aspect": return number(0.1, 10)
        default: return ["type": .string("string")]
        }
    }
}
