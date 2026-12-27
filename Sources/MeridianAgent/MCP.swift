import Foundation
import Meridian

/// Sequential stdio MCP adapter. The JSONL runner and tools share a single validator,
/// simulation, workspace and SwiftPM permission gate.
public final class MCPServer {
    private let session: AgentSession
    private let listing: ToolListing
    private let encoder = JSONEncoder()
    private var protocolVersion: String?
    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let mediaTools: Set<String> = Catalog.sculptMedia.union(["render", "previewAsset", "reviewWork", "sound", "movieReport", "uvLayout",
                                                                            "paintSurface", "paintStrokes", "flattenPaint",
                                                                            "growGroom", "groomStrokes", "groomPreview", "compositeFrame"])

    public init(session: AgentSession, listing: ToolListing = .all) {
        self.session = session
        self.listing = listing
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    }

    private func vector(_ count: Int, normalized: Bool = false) -> [String: JSON] {
        var item = ["type": JSON.string("number")]
        if normalized {
            item["minimum"] = .integer(0)
            item["maximum"] = .integer(1)
        }
        return ["type": .string("array"), "items": .object(item), "minItems": .integer(count), "maxItems": .integer(count)]
    }

    private func parameter(_ name: String, _ description: String, operation: String) -> JSON {
        if let tool = Catalog.meshToolParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.paintParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.retopologyParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.uvParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.colliderParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.deformableParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.cellFractureParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.smokeParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.particleParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.areaLightParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.textureGraphParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.geometryParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.generatorParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.formParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.splineParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.bakeParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.modelingPreviewParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.remeshParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.sculptParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.groomParameter(name, description, operation: operation) { return tool }
        if let tool = Catalog.compositeParameter(name, description, operation: operation) { return tool }
        var shape: [String: JSON] = [:]
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func choices(_ values: [String]) -> [String: JSON] {
            ["type": .string("string"), "enum": .array(values.map(JSON.string))]
        }
        func track(_ definition: Operation, _ label: String, max: Int = 4096) -> [String: JSON] {
            ["type": .string("array"), "items": schema(definition, name: label), "maxItems": .integer(max)]
        }
        let brush = operation == "sculpt" || operation == "terrainEdit"
        if brush && name == "biome" { return schema(Catalog.biome, name: "terrainBiome", description: description) }
        if brush && name == "knots" {
            return .object(["type": .string("array"), "items": .object(vector(3)), "minItems": .integer(1),
                            "maxItems": .integer(64), "description": .string(description)])
        }
        if operation == "terrainBiome" || operation == "placeStreet" {
            switch name {
            case "kind": shape = choices(TerrainBiome.Kind.allCases.map(\.rawValue))
            case "seed": shape = number(0, 2147483647, integer: true)
            case "altitude", "moisture":
                shape = vector(2)
                shape["items"] = .object(name == "moisture" ? number(0, 1) : number(-1024, 1024))
            case "maxSlope": shape = number(0, 90)
            case "density": shape = number(0, 1)
            case "route": shape = number(0, 4095, integer: true)
            case "side": shape = choices(TerrainStreet.Side.allCases.map(\.rawValue))
            case "spacing": shape = number(6, 128)
            case "setback": shape = number(0, 64)
            default: shape = ["type": .string("string")]
            }
            shape["description"] = .string(description)
            return .object(shape)
        }
        if let shot = shotParameter(name, operation: operation) {
            shape = shot
            shape["description"] = .string(description)
            return .object(shape)
        }
        if let film = filmParameter(name, operation: operation) ?? poseParameter(name, operation: operation)
            ?? locomotionParameter(name, operation: operation)
            ?? motionPathParameter(name, operation: operation)
            ?? driverParameter(name, operation: operation)
            ?? collectionParameter(name, operation: operation)
            ?? usdParameter(name, operation: operation) ?? jointParameter(name, operation: operation)
            ?? rigParameter(name, operation: operation) ?? environmentParameter(name, operation: operation) {
            shape = film
            shape["description"] = .string(description)
            return .object(shape)
        }
        switch name {
        case "graph" where operation == "logic":
            return schema(Catalog.logicGraph, name: "logicGraph", nullable: true, description: description)
        case "nodes" where operation == "logicGraph":
            shape = track(Catalog.logicNode, "logicNode", max: LogicGraph.maximumNodes)
            shape["minItems"] = .integer(1)
        case "parameters" where operation == "logicGraph", "locals" where operation == "logicGraph":
            shape = ["type": .string("object"), "maxProperties": .integer(32),
                     "additionalProperties": .object(["type": .array([.string("integer"), .string("boolean"), .string("string")])])]
        case "kind" where operation == "logicNode": shape = choices(LogicNode.Kind.allCases.map(\.rawValue))
        case "comparison" where operation == "logicNode": shape = choices(LogicNode.Comparison.allCases.map(\.rawValue))
        case "value" where operation == "logicNode": shape["type"] = .array([.string("integer"), .string("boolean"), .string("string")])
        case "position" where operation == "logicNode":
            shape = vector(2)
            shape["items"] = .object(number(0, Double(LogicGraph.canvasLimit)))
        case "action" where operation == "logicNode":
            return schema(Catalog.triggerAction, name: "triggerAction", description: description)
        case _ where operation == "logicNode" || operation == "logicGraph": shape["type"] = .string("string")
        case "uv" where operation == "material": return schema(Catalog.mapping, name: "uvMapping", nullable: true, description: description)
        case _ where Self.interchangeOperations.contains(operation): shape = interchangeShape(name, operation: operation)
        case "objects" where operation == "editMeshes":
            shape = ["type": .string("array"), "minItems": .integer(1), "uniqueItems": .bool(true),
                     "items": .object(["type": .string("string")])]
        case "part" where operation == "editMeshes": shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "singleUser" where operation == "editMeshes", "preserveModel" where operation == "shape":
            shape["type"] = .string("boolean")
        case "edits" where operation == "shape" || operation == "shapeEdits" || operation == "editMeshes":
            shape = ["type": .string("array"), "maxItems": .integer(PolyEdit.maximumStack), "items": .object([
                "type": .string("object"), "required": .array([.string("kind")]),
                "properties": .object(["kind": .object(choices(PolyEdit.kinds)),
                                       "select": .object(["type": .string("object")]),
                                       "disabled": .object(["type": .string("boolean")])])])]
        case "select" where operation == "shapeTopology": shape["type"] = .string("object")
        case "source" where operation == "shape": shape = ["type": .string("string"), "pattern": .string(#"\S"#)]
        case "sourcePart" where operation == "shape": shape = ["type": .array([.string("integer"), .string("string")]), "minimum": .integer(0)]
        case "part" where operation == "shape": shape = ["type": .array([.string("integer"), .string("string")]), "minimum": .integer(0)]
        case "action" where operation == "shapeEdits": shape = choices(Catalog.stackActions)
        case "index" where operation == "shapeEdits", "count" where operation == "shapeEdits",
             "upTo" where operation == "shapeTopology" || operation == "shapeEdits":
            shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "limit" where operation == "shapeTopology": shape = number(0, 4096, integer: true)
        case "polygons" where operation == "exportOBJ": shape["type"] = .string("boolean")
        case "retopology" where operation == "shape": shape["type"] = .string("object")
        case "smoothing" where operation == "shape": shape = number(0, Double.pi)
        case "skin" where operation == "shape":
            let point: JSON = .object(["type": .string("array"), "items": .object(["type": .string("number")]), "minItems": .integer(3), "maxItems": .integer(3)])
            shape = ["type": .string("object"), "required": .array([.string("points"), .string("radii"), .string("links")]), "properties": .object([
                "points": .object(["type": .string("array"), "minItems": .integer(1), "maxItems": .integer(SkinGraph.maximumPoints), "items": point]),
                "radii": .object(["type": .string("array"), "items": .object(number(0.0001, 1e6))]),
                "links": .object(["type": .string("array"), "items": .object(["type": .string("array"), "items": .object(["type": .string("integer"), "minimum": .integer(0)]),
                                                                            "minItems": .integer(2), "maxItems": .integer(2)])]),
                "names": .object(["type": .string("array"), "items": .object(["type": .string("string"), "minLength": .integer(1), "maxLength": .integer(160)])]),
                "flatEnds": .object(["type": .string("array"), "items": .object(["type": .string("integer"), "minimum": .integer(0)])]),
                "secondRadii": .object(["type": .string("array"), "items": .object(["type": .array([.string("number"), .string("null")]),
                                                                                    "minimum": .real(0.0001), "maximum": .real(1e6)])])])]
        case "volume" where operation == "ocean":
            return schema(Catalog.oceanVolume,name:"oceanVolume",nullable:true,description:description)
        case "cells" where operation == "oceanVolume":
            shape=vector(3); shape["items"] = .object(number(6,512,integer:true))
        case "cellSize" where operation == "oceanVolume": shape=number(0.04,4)
        case "waterLayers" where operation == "oceanVolume": shape=number(2,125,integer:true)
        case "iterations" where operation == "oceanVolume": shape=number(2,80,integer:true)
        case "boundaryCells": shape=number(0,254,integer:true)
        case "windFetch": shape=number(0,1e6)
        case "windDirection": shape=vector(2)
        case "bed" where operation == "oceanVolume": return schema(Catalog.soundings,name:"soundings",description:description)
        case "bedMeshes": shape=["type":.string("array"),"maxItems":.integer(2048),"items":.object(["type":.string("string")])]
        case "startAtRest": shape["type"] = .string("boolean")
        case "columns" where operation == "soundings", "rows" where operation == "soundings":
            shape=number(2,1024,integer:true)
        case "depths" where operation == "soundings":
            shape=["type":.string("array"),"items":.object(number(-512,512)),"maxItems":.integer(1048576)]
        case "physicalMaterial", "footwear", "visualMaterial":
            shape["type"] = .array([.string("string"), .string("null")])
        case "vibration": return schema(Catalog.vibration, name: name, nullable: true, description: description)
        case "order" where operation == "vibration": shape = number(2, Double(MeshModes.maximumOrder), integer: true)
        case "modes" where operation == "vibration": shape = number(1, Double(MeshModes.maximumModes), integer: true)
        case "mesh" where operation == "vibration": shape["type"] = .array([.string("string"), .string("null")])
        case "shell" where operation == "vibration": shape["type"] = .array([.string("boolean"), .string("null")])
        case "solidFraction":
            shape = ["type": .array([.string("number"), .string("null")]),
                     "exclusiveMinimum": .integer(0), "maximum": .integer(1)]
        case "wallThickness":
            shape = ["type": .array([.string("number"), .string("null")]), "exclusiveMinimum": .integer(0)]
        case "density" where operation == "physicalMaterial": shape = number(0.01, 50_000)
        case "roughness" where operation == "physicalMaterial": shape = number(0, 0.1)
        case "youngModulus": shape = number(100, 2e12)
        case "poissonRatio": shape = number(-0.99, 0.5)
        case "lossFactor", "porosity": shape = number(0, 1)
        case "rolling", "spin" where operation == "physicalMaterial": shape = ["type": .array([.string("number"), .string("null")]), "minimum": .integer(0), "maximum": .integer(1)]
        case "usesRecordedAudio", "remove": shape["type"] = .string("boolean")
        case "textureBudgetMiB":
            shape = number(1, 16384, integer: true)
            shape["type"] = .array([.string("integer"), .string("null")])
        case "basin": return schema(Catalog.basin, name: name, nullable: true, description: description)
        case "columns" where operation == "basin", "rows" where operation == "basin":
            shape = number(2, 512, integer: true)
        case "cellSize" where operation == "basin": shape = number(0.05, 100)
        case "level" where operation == "basin", "height" where operation == "basinPatch":
            shape = number(-1000, 1000)
        case "patches" where operation == "basin": shape = track(Catalog.basinPatch, "basinPatch", max: 256)
        case "bed" where operation == "basin":
            shape = ["type": .array([.string("array"), .string("null")]),
                     "items": .object(number(-1000, 1000)), "maxItems": .integer(65536)]
        case "fillMin" where operation == "basin", "fillMax" where operation == "basin":
            shape = vector(2, normalized: true)
        case "initialVelocity" where operation == "basin", "size" where operation == "basinPatch",
             "velocity" where operation == "adjustBasin":
            shape = vector(2)
        case "volume" where operation == "adjustBasin": shape = number(-1e12, 1e12)
        case "radius" where operation == "adjustBasin" || operation == "fluidImpulse":
            shape = ["type": .string("number"), "exclusiveMinimum": .integer(0), "maximum": .integer(1_000_000)]
        case "sources" where operation == "bakeBasinBed":
            shape = ["type": .string("array"), "items": .object(["type": .string("string")])]
        case "oceanContacts" where operation == "sound":
            shape = ["type": .string("array"), "minItems": .integer(1), "items": .object(["type": .string("string")])]
        case "turbulence" where operation == "jet": shape = number(0, 0.25)
        case "gravity" where operation == "physics": shape = number(0, 100)
        case "waterDensity": shape = number(1, 20_000)
        case "airTemperature": shape = number(-90, 100)
        case "airPressure": shape = number(1000, 500_000)
        case "reflectionPaths": shape = number(0, 4, integer: true)
        case "characterGravityScale": shape = number(0, 10)
        case "substeps" where operation == "physics" || operation == "physicsBenchmark": shape = number(1, 16, integer: true)
        case "velocityIterations": shape = number(1, 64, integer: true)
        case "threads" where operation == "physicsBenchmark" || operation == "physicsThreads": shape = number(1, 64, integer: true)
        case "islands" where operation == "physicsBenchmark": shape = choices(["split", "together", "before"])
        case "limbs" where operation == "physicsBenchmark": shape = choices(["box", "capsule"])
        case "sweeps" where operation == "physicsBenchmark": shape = choices(["turning", "travel"])
        case "positionIterations": shape = number(1, 48, integer: true)
        case "reset", "previewOnly", "twoWay", "highResolution": shape["type"] = .string("boolean")
        case "dynamicViscosity":
            shape = number(0, 1000)
            shape["type"] = .array([.string("number"), .string("null")])
        case "surfaceTension":
            shape = number(0, 1)
            shape["type"] = .array([.string("number"), .string("null")])
        case "heightMap" where operation == "generateMaterial": shape["type"] = .string("boolean")
        case "emitterBudget":
            shape = number(0, 32, integer: true)
            shape["type"] = .array([.string("integer"), .string("null")])
        case "geometryError":
            shape = number(0, 16)
            shape["type"] = .array([.string("number"), .string("null")])
        case "form" where operation == "generateMesh": shape = choices(["plane", "sphere", "torus", "lathe", "refine"])
        case "levels" where operation == "generateMesh": shape = number(0, 11, integer: true)
        case "segments" where operation == "generateMesh", "rings" where operation == "generateMesh":
            shape = number(1, 16384, integer: true)
        case "span" where operation == "generateMesh":
            shape = vector(2)
            shape["items"] = .object(number(0.0001, 1e6))
        case "uvScale" where operation == "generateMesh":
            shape = vector(2)
            shape["items"] = .object(["type": .string("number"), "exclusiveMinimum": .integer(0), "maximum": .integer(16384)])
        case "radius" where operation == "generateMesh", "tubeRadius" where operation == "generateMesh":
            shape = number(0.0001, 1e6)
        case "profile" where operation == "generateMesh":
            shape = ["type": .string("array"), "items": .object(vector(2)),
                     "minItems": .integer(2), "maxItems": .integer(256)]
        case "channel" where operation == "generateMesh": shape = choices(["red", "green", "blue", "alpha", "luminance"])
        case "displacement" where operation == "generateMesh": shape = number(-1e6, 1e6)
        case "midpoint": shape = number(0, 1)
        case "triangleBudget": shape = number(1, 8_388_608, integer: true)
        case "action" where operation == "environmentPreset": shape = choices(["store", "apply", "remove"])
        case "liquids": shape["type"] = .string("boolean")
        case "layers": shape = track(Catalog.paintLayer, "paintLayer", max: 2048)
        case "shape" where operation == "paintLayer": shape = choices(TexturePainting.Layer.Shape.allCases.map(\.rawValue))
        case "points" where operation == "paintLayer":
            shape = ["type": .string("array"), "items": .object(vector(2)), "minItems": .integer(2)]
        case "width" where operation == "paintTexture", "height" where operation == "paintTexture":
            shape = number(1, 8192, integer: true)
        case "width" where operation == "paintLayer": shape = number(0.00001, 4)
        case "erase": shape["type"] = .string("boolean")
        case "background" where operation == "paintTexture": shape = vector(3)
        case "opacity": shape = number(0, 1)
        case "viewpoint": return schema(Catalog.viewpoint, name: name, description: description)
        case "reach": return schema(Catalog.reach, name: name, description: description)
        case "target" where operation == "reach" || operation == "reachTrack", "pole", "lookAt": shape = vector(3)
        case "joint" where operation == "reach" || operation == "reachTrack",
             "end" where operation == "reach" || operation == "reachTrack": shape["type"] = .string("string")
        case "shutter" where operation == "renderMovie": shape = number(0, 360)
        case "mute": shape["type"] = .string("boolean")
        case "tasks":
            shape = ["type": .string("array"), "minItems": .integer(1), "items": schema(Catalog.workSpec, name: "workSpec")]
        case "scopes", "dependsOn":
            shape = ["type": .string("array"), "items": .object(["type": .string("string")])]
            if name == "scopes" { shape["minItems"] = .integer(1) }
        case "parent" where operation == "workSpec": shape = ["type": .string("string")]
        case "revision": shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "leaseSeconds": shape = number(30, 86400, integer: true)
        case "maxTexture": shape = number(1, 16384, integer: true)
        case "append", "submit", "preview", "details", "cancel": shape["type"] = .string("boolean")
        case "folders":
            shape = ["type": .string("object"), "additionalProperties": .bool(false),
                     "properties": .object(GameProject.defaults.mapValues { path in
                        .object(["type": .string("string"), "description": .string("Relative directory, default \(path)")])
                     })]
        case "folder": shape = choices(GameProject.defaults.keys.sorted())
        case "skyLight": return schema(Catalog.skyLight, name: name, nullable: true, description: description)
        case "oilZones": shape = track(Catalog.surfaceZone, "surfaceZone", max: 64)
        case "replaceImages":
            shape = ["type": .string("array"), "items": schema(Catalog.embeddedMap, name: "embeddedMap")]
        case "index" where operation == "embeddedMap":
            shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "oilBase": shape = number(0, 1)
        case "cellSize" where operation == "exportModel": shape = number(0.00001, 1e6)
        case "spread" where operation == "surfaceZone": shape = vector(2)
        case "weight" where operation == "surfaceZone": shape = number(-1, 1)
        case "skin": return schema(Catalog.skin, name: name, nullable: true, description: description)
        case "liquid": return schema(Catalog.liquid, name: name, nullable: true, description: description)
        case "jet": return schema(Catalog.liquidJet, name: name, nullable: true, description: description)
        case "gravity" where operation == "liquid":
            shape = vector(3)
            shape["type"] = .array([.string("array"), .string("null")])
        case "density" where operation == "liquid":
            shape = number(1, 20_000)
            shape["type"] = .array([.string("number"), .string("null")])
        case "size" where operation == "liquid",
             "center" where operation == "jet", "initialVelocity": shape = vector(3)
        case "fillMin", "fillMax": shape = vector(3, normalized: true)
        case "viscosity", "aeration": shape = number(0, 1)
        case "foamHalfLife": shape = number(0.01, 60)
        case "nozzleRadius": shape = number(0, 2.4)
        case "iterations": shape = number(1, 8, integer: true)
        case "spacing" where operation == "liquid": shape = number(0.002, 4)
        case "budget" where operation == "liquid": shape = choices(LiquidBudget.allCases.map(\.rawValue))
        case "backend" where operation == "liquid": shape = choices(LiquidBackend.allCases.map(\.rawValue))
        case "refineSurface" where operation == "liquid": shape["type"] = .string("boolean")
        case "substeps" where operation == "liquid": shape = number(1, 6, integer: true)
        case "radius" where operation == "garment" || operation == "stirLiquid": shape = number(0.0001, 1e6)
        case "initialOil", "oil", "warpCompliance", "weftCompliance", "shearCompliance": shape = number(0, 1)
        case "halfTime", "maxDisplacement":
            shape = ["type": .string("number"), "exclusiveMinimum": .integer(0)]
        case "shelter" where operation == "breaker": shape = number(0, 1)
        case "oilMap", "selfCollision", "closedHem", "groundFeet", "shelter": shape["type"] = .string("boolean")
        case "garment": return schema(Catalog.garment, name: name, nullable: true, description: description)
        case "clothCollisions": shape["type"] = .string("boolean")
        case "contactLayer": shape = number(0, 15, integer: true)
        case "contactResponse": return schema(Catalog.contactResponse, name: name, nullable: true, description: description)
        case "clearance" where operation == "contactResponse": shape = number(0, 0.02)
        case "friction" where operation == "contactResponse": shape = number(0, 2)
        case "impulseLimit" where operation == "contactResponse": shape = number(0, 0.25)
        case "openSeam": shape = number(-Double(Float.pi), Double(Float.pi))
        case "parts", "rigidParts":
            shape = ["type": .string("array"), "minItems": .integer(name == "parts" ? 1 : 0), "uniqueItems": .bool(true),
                     "items": .object(["type": .string("integer"), "minimum": .integer(0)])]
        case "joint" where operation == "garmentCapsule": shape["type"] = .string("string")
        case "capsules" where operation == "garment": shape = track(Catalog.garmentCapsule, "garmentCapsule", max: 16)
        case "pinY", "hemY": shape = number(-1e6, 1e6)
        case "fabric" where operation == "cloth": return schema(Catalog.fabric, name: name, description: description)
        case "fabric", "preset": shape = choices(FabricSettings.Preset.allCases.map(\.rawValue))
        case "substeps" where operation == "fabric": shape = number(1, 4, integer: true)
        case "arealDensity": shape = number(0.01, 5)
        case "fiberDensity": shape = number(100, 20_000)
        case "bendCompliance": shape = number(0, 1000)
        case "foldProfile", "dropProfile":
            shape = ["type": .string("array"), "minItems": .integer(1), "maxItems": .integer(4),
                     "items": .object(number(-Double(Float.pi), Double(Float.pi)))]
        case "drag", "absorbency": shape = number(0, 3)
        case "thickness" where operation == "fabric": shape = number(0.0001, 0.05)
        case "friction" where operation == "fabric": shape = number(0, 2)
        case "ocean": return schema(Catalog.ocean, name: name, nullable: true, description: description)
        case "shoals": shape = track(Catalog.shoal, "shoal", max: 64)
        case "breakers": shape = track(Catalog.breaker, "breaker", max: 8)
        case "direction" where operation == "breaker": shape = vector(2)
        case "height" where operation == "breaker": shape = number(0.1, 3.5)
        case "width" where operation == "breaker": shape = number(0.4, 8)
        case "duration" where operation == "breaker": shape = number(0.25, 1.8)
        case "formation" where operation == "breaker": shape = number(0.25, 2.25)
        case "interval" where operation == "breaker":
            shape = ["anyOf": .array([.object(["const": .integer(0)]), .object(number(480, 5184000, integer: true))])]
        case "seed" where operation == "breaker": shape = number(0, 4294967295, integer: true)
        case "radius" where operation == "shoal": shape = number(0.1, 5000)
        case "direction" where operation == "ocean": shape = vector(2)
        case "height" where operation == "ocean": shape = number(0, 16)
        case "level" where operation == "ocean": shape = number(-1e12, 1e12)
        case "wavelength": shape = number(1, 200)
        case "chop", "foam", "spray": shape = number(0, 1)
        case "windSpeed" where operation == "ocean": shape = number(0, 40)
        case "reflections", "includeContact": shape["type"] = .string("boolean")
        case "probes" where operation == "oceanSurvey":
            shape = track(Catalog.oceanPoint,"oceanSample",max:Catalog.maximumOceanProbes)
            shape["minItems"] = .integer(1)
        case "buoyancy", "ballast", "displacement", "waterDrag", "waveDamping":
            shape = number(0, name == "buoyancy" ? 20 : name == "waterDrag" ? 10 : name == "waveDamping" ? 4 : 1)
            shape["type"] = .array([.string("number"), .string("null")])
        case "effects" where operation == "environment": return schema(Catalog.effects, name: name, nullable: true, description: description)
        case "ambientOcclusion" where operation == "effects": return schema(Catalog.ambientOcclusion, name: name, nullable: true, description: description)
        case "enabled" where operation == "ambientOcclusion", "bilateral" where operation == "ambientOcclusion":
            shape["type"] = .string("boolean")
        case "radius" where operation == "ambientOcclusion": shape = number(0.05, 20.0)
        case "strength" where operation == "ambientOcclusion": shape = number(0, 4.0)
        case "bias" where operation == "ambientOcclusion": shape = number(0, 0.5)
        case "directions" where operation == "ambientOcclusion": shape = number(1, 8, integer: true)
        case "steps" where operation == "ambientOcclusion": shape = number(2, 12, integer: true)
        case "falloff" where operation == "ambientOcclusion": shape = number(0.1, 100.0)
        case "sunAngle": shape = number(0, 0.62)
        case "occlusion" where operation == "effects", "saturation": shape = number(0, 2)
        case "vignette": shape = number(0, 1)
        case "bloom": shape["type"] = .string("boolean")
        case "tint": shape = vector(3)
        case "background": shape = number(0, 16)
        case "blur": shape = number(0, 12)
        case "horizon": shape = number(0, 1.35)
        case "farShadowRadius": shape = number(0.1, 5000)
        case "intensity" where operation == "skyLight": shape = number(0, 10000)
        case "shadowRadius":
            shape = number(0.1, 1000)
            shape["type"] = .array([.string("number"), .string("null")])
        case "discardChanges", "overwrite", "remember", "descendants": shape["type"] = .string("boolean")
        case "commands":
            shape = ["type": .string("array"), "minItems": .integer(1), "items": .object([
                "type": .string("object"), "required": .array([.string("op")]),
                "properties": .object(["op": .object(["type": .string("string")])])
            ])]
        case "component" where operation == "sceneGraph": shape = choices(SceneGraphPage.Component.allCases.map(\.rawValue))
        case "offset" where ["projectFiles", "sceneGraph", "reviewWork", "readScript"].contains(operation):
            shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "limit": shape = number(1, 500, integer: true)
        case "pattern": shape = choices(MaterialRecipe.Pattern.allCases.map(\.rawValue))
        case "guides":
            shape = track(Catalog.guide, "guide")
            shape["minItems"] = .integer(1)
        case "points":
            shape = ["type": .string("array"), "items": .object(vector(3)), "minItems": .integer(2), "maxItems": .integer(96)]
        case "origin": shape = vector(3)
        case "column": shape = number(0, 7, integer: true)
        case "pinned", "response", "taper": shape = number(0, 1)
        case "twist": shape = number(-1e4, 1e4)
        case "width" where operation == "guide": shape = number(0.00001, 100)
        case "size" where operation == "generateHairAtlas":
            shape = ["type": .string("integer"), "enum": .array([.integer(512), .integer(1024), .integer(2048)])]
        case "size": shape = number(64, operation == "generateMaterial" || operation == "bakeORM" ? 8192 : 2048, integer: true)
        case "rays": shape = number(1, 512, integer: true)
        case "distance" where operation == "bakeORM": shape = number(0.00001, 1e6)
        case "amount" where operation == "bakeORM", "floorRoughness": shape = number(0, 1)
        case "wear": shape = number(0, 1)
        case "relief": shape = number(0, 4)
        case "seed" where operation == "generateMaterial" || operation == "generateHairAtlas": shape = number(0, 4294967295, integer: true)
        case "smoothing": shape = choices(["flat", "smooth", "perVertex"])
        case "positions", "normals", "uvs", "indices":
            let item = name == "indices" ? number(0, 4294967295, integer: true) : vector(name == "uvs" ? 2 : 3)
            shape = ["type": .string("array"), "items": .object(item), "minItems": .integer(3)]
        case "equals": break
        case "path" where operation == "replay": shape["type"] = .array([.string("string"), .string("null")])
        case "binding": return schema(Catalog.triggerInput, name: name, nullable: true, description: description)
        case "enter", "exit": return schema(Catalog.triggerAction, name: "triggerAction", description: description)
        case "slide": return schema(Catalog.slideInput, name: "slideInput", description: description)
        case "hide" where operation == "triggerAction": shape["type"] = .string("string")
        case "once", "requiresSight": shape["type"] = .string("boolean")
        case "exists", "terrain", "hidden", "solid", "automatic", "checkpoint", "hide", "rootMotion", "onlyWhenVisible",
             "loop", "occlusion", "doppler", "spatial", "waterline", "skippable", "simulate", "waterOnly", "receiverOnly", "hud", "includeTriggers", "collideConnected", "collisions":
            shape["type"] = .string("boolean")
        case "link": return schema(Catalog.distanceJoint, name: name, nullable: true, description: description)
        case "mode" where operation == "link": shape = choices(DistanceJoint.Mode.allCases.map(\.rawValue))
        case "length": shape = number(0.0001, 1e9)
        case "frequency": shape = number(0.01, 60)
        case "dampingRatio": shape = number(0, 4)
        case "swingDamping": shape = number(0, 1e9)
        case "radiusOfGyration":
            shape = vector(3)
            shape["type"] = .array([.string("array"), .string("null")])
        case "breakForce": shape = number(0.0001, 1e15)
        case "wireRadius": shape = number(0.0001, 1000)
        case "wireColor": shape = vector(3)
        case "anchorA", "anchorB": shape = vector(3)
        case "timeline": return schema(Catalog.timeline, name: name, nullable: true, description: description)
        case "tracks": shape = track(Catalog.propertyTrack, "propertyTrack", max: PropertyTrack.maximumPerTimeline)
        case "channels":
            shape = track(Catalog.curve, "curve", max: 3)
            if operation == "track" { shape["type"] = .array([.string("array"), .string("null")]) }
        case "keys" where operation == "curve": shape = track(Catalog.curveKey, "curveKey", max: Curve.maximumKeys)
        case "before", "after": shape = choices(Extrapolation.allCases.map(\.rawValue))
        case "interpolation" where operation == "curveKey" || operation == "trackKey":
            shape = choices(CurveInterpolation.allCases.map(\.rawValue))
        case "easing": shape = choices(CurveEasing.allCases.map(\.rawValue))
        case "handleMode": shape = choices(HandleMode.allCases.map(\.rawValue))
        case "inHandle", "outHandle": shape = vector(2)
        case "loop" where operation == "sceneLoop": return schema(Catalog.sceneLoop, name: "sceneLoop", nullable: true, description: description)
        case "value" where operation == "curveKey": shape["type"] = .string("number")
        case "value" where operation == "trackKey":
            shape = ["type": .array([.string("number"), .string("array")]), "items": .object(["type": .string("number")]),
                     "maxItems": .integer(3)]
        case "tick" where operation == "curveKey" || operation == "trackKey" || operation == "sampleTrack",
             "from" where Catalog.curveCommands[operation] != nil, "to" where Catalog.curveCommands[operation] != nil,
             "pivot", "step" where Catalog.curveCommands[operation] != nil, "offset" where Catalog.curveCommands[operation] != nil:
            shape["type"] = .string(name == "step" && operation == "convertTrack" ? "integer" : "number")
        case "offset" where operation == "sceneLoop": shape = number(-5184000, 5184000, integer: true)
        case "duration" where operation == "sceneLoop" || operation == "track" || operation == "trackKey":
            shape = number(1, 5184000, integer: true)
        case "scale" where operation == "retimeTrack": shape = ["type": .string("number"), "exclusiveMinimum": .integer(0)]
        case "camera" where operation == "convertTrack", "delete" where operation == "trackKey": shape["type"] = .string("boolean")
        case "lens": return schema(Catalog.lens, name: name, nullable: operation == "camera", description: description)
        case "fStop": shape = number(0.7, 64)
        case "focusDistance": shape = number(0.01, 1e9)
        case "sensorHeightMM": shape = number(1, 70)
        case "audio": return schema(Catalog.emitter, name: name, nullable: true, description: description)
        case "reverb": return schema(Catalog.room, name: name, nullable: true, description: description)
        case "soundMix": return schema(Catalog.soundMix, name: name, nullable: true, description: description)
        case "master", "ambience", "effects", "dialogue", "music", "interface": shape = number(0, 2)
        case "bus": shape = choices(SoundBus.allCases.map(\.rawValue))
        case "wet", "outdoorGain": shape = number(0, 1)
        case "decay": shape = number(0.1, 8)
        case "blend" where operation == "uvMapping":
            shape = number(Double(UVMapping.blendRange.lowerBound), Double(UVMapping.blendRange.upperBound))
        case "blend": shape = number(0, 1000)
        case "priority": shape = number(-1000, 1000, integer: true)
        case "hair": return schema(Catalog.hairInput, name: name, nullable: true, description: description)
        case "cloth": return schema(Catalog.clothInput, name: name, nullable: true, description: description)
        case "pins": shape = choices(ClothSettings.Pins.allCases.map(\.rawValue))
        case "cycle": return schema(Catalog.cycleInput, name: name, nullable: true, description: description)
        case "weather": return schema(Catalog.weatherInput, name: name, nullable: operation == "environment", description: description)
        case "weatherSystem": return schema(Catalog.weatherSystem, name: name, nullable: true, description: description)
        case "lightning": return schema(Catalog.lightning, name: name, description: description)
        case "gustSpeed": shape = number(0, 60)
        case "gustPeriod": shape = number(0.1, 3600)
        case "soakSeconds", "drySeconds": shape = number(0.1, 86400)
        case "mist", "cloudCover": shape = number(0, 1)
        case "firstTick": shape = number(0, 5184000, integer: true)
        case "interval": shape = number(360, 5184000, integer: true)
        case "spread": shape = number(0, 450)
        case "intensity" where operation == "lightning": shape = number(0, 4)
        case "cameras": shape = track(Catalog.cameraKey, "cameraKey")
        case "cues": shape = track(Catalog.cue, "cue", max: 1024)
        case "keys" where operation == "reachTrack":
            shape = track(Catalog.reachKey, "reachKey")
            shape["minItems"] = .integer(1)
        case "reaches":
            var tracks = track(Catalog.reachTrack, "reachTrack", max: ReachTrack.maximumPerActor)
            tracks["minItems"] = .integer(1)
            shape = ["type": .string("object"), "maxProperties": .integer(256), "additionalProperties": .object(tracks)]
        case "sky", "keys": shape = track(Catalog.skyKey, "skyKey")
        case "capsules": shape = track(Catalog.capsule, "capsule", max: 16)
        case "clips" where operation == "put":
            shape = track(Catalog.animationKey, "animationKey")
            shape["type"] = .array([.string("array"), .string("null")])
            shape["minItems"] = .integer(1)
        case "actors", "clips":
            let keys = name == "actors" ? track(Catalog.actorKey, "actorKey") : track(Catalog.animationKey, "animationKey")
            shape = ["type": .string("object"), "maxProperties": .integer(256),
                     "additionalProperties": .object(keys)]
        case "fadeTicks": shape = number(0, 216000, integer: true)
        case "speed": shape = operation == "navigate" ? number(0.05, 12) : number(-16, 16)
        case "yawOffset": shape = ["type": .string("number")]
        case "cellSize": shape = number(0.2, 1.5)
        case "maxExpanded": shape = number(1, 32768, integer: true)
        case "to" where operation == "navigate" || operation == "slide":
            shape = vector(3)
            shape["type"] = .array([.string("array"), .string("null")])
        case "offset" where operation == "animationKey" || operation == "animate": shape = number(-1e6, 1e6)
        case "interpolation": shape = choices(Interpolation.allCases.map(\.rawValue))
        case "action": shape = choices(["play", "pause", "resume", "seek", "skip", "stop"])
        case "duration": shape = number(1, operation == "cycle" ? 5184000 : 216000, integer: true)
        case "tick", "startTick": shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "surface", "shading":
            let values = name == "surface" ? FootstepSurface.allCases.map(\.rawValue) : ShadingModel.allCases.map(\.rawValue)
            shape = ["type": .array([.string("string"), .string("null")]), "enum": .array(values.map(JSON.string) + [.null])]
        case "partShading":
            shape = ["type": .array([.string("object"), .string("null")]),
                     "propertyNames": .object(["pattern": .string("^[0-9]+$")]),
                     "additionalProperties": .object(choices(ShadingModel.allCases.map(\.rawValue)))]
        case "bank":
            shape = ["type": .string("object"), "propertyNames": .object(choices(FootstepSurface.allCases.map(\.rawValue))),
                     "additionalProperties": .object(["type": .string("array"), "minItems": .integer(1), "maxItems": .integer(32),
                                                      "items": .object(["type": .string("string")])])]
        case "alphaCutoff":
            shape = number(0, 1)
            shape["type"] = .array([.string("number"), .string("null")])
        case "rain", "wetness", "stiffness", "damping", "bend": shape = number(0, 1)
        case "gravity" where operation == "hair" || operation == "cloth", "windResponse", "gain": shape = number(0, 4)
        case "radius" where operation == "capsule" || operation == "garmentCapsule": shape = number(0.00001, 1e6)
        case "referenceDistance", "maxDistance": shape = number(0.01, 1e6)
        case "pitch" where operation == "audio" || operation == "playSound": shape = number(0.25, 4)
        case "start", "end", "from", "to", "aimOffset", "wind": shape = vector(3)
        case "fracture": return schema(Catalog.fractureInput, name: name, nullable: true, description: description)
        case "retarget": return schema(Catalog.retargetInput, name: name, nullable: operation == "put", description: description)
        case "uv" where operation == "put": return schema(Catalog.mapping, name: "uvMapping", nullable: true, description: description)
        case "columns", "rows": shape = number(1, 32, integer: true)
        case "strength", "density": shape = number(0.001, 1e6)
        case "scope" where operation == "linkAsset" || operation == "libraryEntities":
            shape = choices(LibraryScope.allCases.map(\.rawValue))
        case "discardRemoved" where operation == "refreshAsset":
            shape = ["type": .string("array"), "items": .object(["type": .string("string")])]
        case "bindings" where operation == "linkAsset" || operation == "relinkAsset",
             "bones":
            shape = ["type": .string("object"), "propertyNames": .object(["pattern": .string(#"\S"#)]),
                     "additionalProperties": .object(["type": .string("string"), "pattern": .string(#"\S"#)])]
        case "source" where operation == "retarget", "clip": shape = ["type": .string("string"), "pattern": .string(#"\S"#)]
        case "collider": shape = choices(Body.Shape.allCases.map(\.rawValue))
        case "projection": shape = choices(UVMapping.Projection.allCases.map(\.rawValue))
        case "rotation": shape = number(-1e6, 1e6)
        case "scale" where operation == "uvMapping", "offset" where operation == "uvMapping":
            shape = vector(2)
            var component = number(-1e6, 1e6)
            if name == "scale" { component["not"] = .object(["const": .integer(0)]) }
            shape["items"] = .object(component)
        case "edits": shape = ["type": .string("array"), "items": schema(Catalog.edit, name: "terrainEdit"),
                               "maxItems": .integer(TerrainEdit.maximumCount)]
        case "value": shape = number(-1024, 1024)
        case "radius" where brush: shape = number(0.5, 256)
        case "radius" where operation == "damage" || operation == "impact", "energy":
            shape = ["type": .string("number"), "exclusiveMinimum": .integer(0), "maximum": .real(name == "radius" ? 1e9 : 1e6)]
        case "samples", "bounces":
            let bounds = name == "samples" ? RayRenderer.sampleRange : RayRenderer.bounceRange
            shape = number(Double(bounds.lowerBound), Double(bounds.upperBound), integer: true)
        case "indirect":
            shape = number(0, 4)
            shape["type"] = .array([.string("number"), .string("null")])
        case "title" where operation == "missionStep":
            shape = ["type": .string("string"), "pattern": .string(#"\S"#), "maxLength": .integer(Mission.maximumTitleLength)]
        case "radius" where operation == "missionStep": shape = number(Mission.radii.lowerBound, Mission.radii.upperBound)
        case "seconds" where operation == "renderMovie": shape = number(1.0 / 60, 3600)
        case "seconds": shape = number(Catalog.soundDuration.lowerBound, Catalog.soundDuration.upperBound)
        case "width" where operation == "movieReport": shape = number(64, 1920, integer: true)
        case "height", "width":
            if operation == "previewAsset" { shape = number(1, 4096, integer: true) }
            else { shape = ["render", "reviewWork", "renderMovie", "profile"].contains(operation) ? number(1, 16384, integer: true) : number(0.0001, 1e6) }
        case "frames": shape = number(1, operation == "movieReport" ? 24 : 3600, integer: true)
        case "at" where operation == "movieReport": shape = number(0, 86400)
        case "warmup": shape = number(0, 600, integer: true)
        case "radius", "thickness", "mass": shape = number(operation == "shape" ? 0.0001 : 0.001, 1e6)
        case "backend": shape = choices(["software", "metal"])
        case "denoise": shape["type"] = .string("boolean")
        case "ticks":
            let preview = ["render", "reviewWork", "weatherReport", "jointPosition", "oceanSample", "oceanHit",
                           "oceanVolumeReport", "oceanVolumeSample", "smokeReport", "smokeSample", "particleReport",
                           "liquidReport", "clothReport", "bodyReport", "basinReport", "basinSample",
                           "fluidContact", "acoustics", "acousticPath", "vibrationReport"]
            shape = preview.contains(operation) ? number(0, 216000, integer: true) : number(1, 3600, integer: true)
        case "entity" where operation == "avatar": shape["type"] = .array([.string("string"), .string("null")])
        case "walkStride", "runStride": shape = number(0.1, 20)
        case "joint" where operation == "jointPosition": shape["type"] = .string("string")
        case "segments": shape = number(3, 512, integer: true)
        case "seed", "part": shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "mode": shape = choices(brush ? TerrainEdit.Mode.allCases.map(\.rawValue) : ["fly", "firstPerson", "thirdPerson"])
        case "kind":
            let kinds = operation == "shape" ? ShapeRecipe.kinds + ["mesh", "geometry"] : ["mesh", "model", "groom", "environment", "texture", "normal", "orm", "height", "audio", "video", "font"]
            shape = choices(kinds)
        case "body":
            shape = ["type": .array([.string("string"), .string("null")]),
                     "enum": .array([.string("dynamic"), .string("kinematic"), .string("trigger"), .null])]
        case "animation" where operation == "exportOBJ": shape["type"] = .string("string")
        case "texture", "normalMap", "orm", "emissionMap", "animation", "parent", "joint", "reveal", "cutscene": shape["type"] = .array([.string("string"), .string("null")])
        case "emissionLight": shape["type"] = .array([.string("boolean"), .string("null")])
        case "emissionStrength": shape = ["type": .array([.string("number"), .string("null")]), "minimum": .integer(0), "maximum": .integer(65504)]
        case "yaw", "pitch", "roll", "near", "far", "fovY", "spin", "min", "max": shape["type"] = .string("number")
        case "exposure": shape = number(-24, 24)
        case "scale" where ["render","reviewWork","renderMovie"].contains(operation): shape = number(0.1, 4)
        case "metallic", "roughness", "friction", "restitution", "weight", "falloff": shape = number(0, 1)
        case "gravity": shape = number(-10, 10)
        case "intensity": shape = number(0, 1e9)
        case "fogDensity": shape = number(0, 10)
        case "time": shape = ["type": .string("number"), "minimum": .integer(0)]
        case "aspect": shape = ["type": .string("number"), "exclusiveMinimum": .integer(0)]
        case "color", "emission", "position", "scale", "velocity", "move", "feet", "offset", "sunDirection", "sunColor",
             "angularVelocity", "impulse", "point":
            shape = vector(3)
        case "orientation":
            shape = vector(4)
            shape["type"] = .array([.string("array"), .string("null")])
        case "center", "xz":
            shape = vector(2)
            if brush || operation == "oceanSample" { shape["items"] = .object(number(-1e13, 1e13)) }
        case "look", "uv": shape = vector(2, normalized: name == "uv")
        case "profile": shape = ["type": .string("array"), "items": .object(vector(2)), "maxItems": .integer(1024)]
        case "spine", "radii":
            shape = ["type": .string("array"), "minItems": .integer(2), "maxItems": .integer(1024),
                     "items": .object(name == "spine" ? vector(3) : number(0.0001, 1e6))]
        case "lights": shape = ["type": .string("array"), "items": schema(Catalog.light, name: "pointLight")]
        case "light": return schema(Catalog.light, name: name, nullable: true, description: description)
        case "cone": return schema(Catalog.cone, name: name, description: description)
        case "direction": shape = vector(3)
        case "inner", "outer": shape = number(0, .pi / 2)
        case "scattering": shape = number(0, 8)
        case "castsShadow": shape = ["type": .string("boolean")]
        case "steps" where operation == "quest":
            shape = ["type": .string("array"), "items": schema(Catalog.questStep, name: "missionStep"),
                     "minItems": .integer(1), "maxItems": .integer(Mission.maximumSteps)]
        case "version" where operation == "quest": shape = ["type": .string("integer"), "minimum": .integer(1)]
        case "items" where operation == "quest":
            shape = ["type": .string("array"), "items": .object(["type": .string("string")]), "maxItems": .integer(64)]
        case "state" where operation == "missionStep": return schema(Catalog.questState, name: "questState")
        case "choices" where operation == "questState":
            shape = ["type": .string("array"), "items": schema(Catalog.questChoice, name: "questChoice"),
                     "minItems": .integer(1), "maxItems": .integer(8)]
        case "items" where operation == "questState" || operation == "questChoice":
            return schema(Catalog.questItems, name: "questItems")
        case _ where operation == "questItems":
            shape = ["type": .string("object"), "additionalProperties": .object(number(1, 999, integer: true))]
        case "layout" where operation == "setHUD": shape = hudSchema
        case "command" where operation == "hudInput": shape = choices(HUDInput.allCases.map(\.rawValue))
        case "steps": shape = ["type": .string("array"), "items": schema(Catalog.step, name: "missionStep"),
                              "maxItems": .integer(Mission.maximumSteps)]
        default: shape["type"] = .string("string")
        }
        shape["description"] = .string(description)
        return .object(shape)
    }

    func filmSchema(_ action: Operation, name: String) -> JSON { schema(action, name: name) }

    private func schema(_ action: Operation, name: String, nullable: Bool = false, description: String? = nil) -> JSON {
        var properties: [String: JSON] = [:]
        for (key, value) in action.fields { properties[key] = parameter(key, value, operation: name) }
        if Self.mediaTools.contains(name) {
            properties["includeMedia"] = .object([
                "type": .string("boolean"), "default": .bool(true),
                "description": .string("Set false for batch work. Return metadata and write requested files without an inline preview.")
            ])
        }
        var shape: [String: JSON] = ["type": .string("object"), "properties": .object(properties),
                                     "required": .array(action.required.map(JSON.string)), "additionalProperties": .bool(false)]
        if nullable { shape["type"] = .array([.string("object"), .string("null")]) }
        if let description { shape["description"] = .string(description) }
        if name == "reachTrack" {
            shape["anyOf"] = .array(["anchor", "target"].map { .object(["required": .array([.string($0)])]) })
        } else if name == "mission" {
            shape["if"] = .object(["properties": .object(["steps": .object(["minItems": .integer(1)])])])
            shape["then"] = .object(["required": .array([.string("title")]), "properties": .object([
                "title": .object(["pattern": .string(#"\S"#), "maxLength": .integer(Mission.maximumTitleLength)])
            ])])
        } else if name == "render" || name == "previewAsset" {
            shape["if"] = .object(["required": .array([.string("bounces")])])
            shape["then"] = .object(["required": .array([.string("samples")])])
        } else if name == "shape" {
            shape["if"] = .object(["properties": .object(["kind": .object(["const": .string("hair")])])])
            shape["then"] = .object(["properties": .object(["profile": .object(["minItems": .integer(1), "maxItems": .integer(8)])])])
        } else if name == "sculpt" || name == "terrainEdit" {
            func limits(_ mode: String, _ low: Int, _ high: Int) -> JSON {
                .object([
                    "if": .object(["properties": .object(["mode": .object(["const": .string(mode)])])]),
                    "then": .object(["properties": .object(["value": .object(["minimum": .integer(low), "maximum": .integer(high)])])])
                ])
            }
            shape["allOf"] = .array([limits("raise", -100, 100), limits("smooth", 0, 1), limits("clear", 0, 1),
                                     limits("paint", 0, 1), limits("exclude", 0, 1)])
        }
        return .object(shape)
    }

    private var operations: [String: Operation] {
        session.catalog.operations.filter { session.catalog.swiftPMEnabled || ($0.key != "test" && $0.key != "build") }
    }

    private var tools: JSON {
        let operations = operations
        func tool(_ name: String, _ schema: JSON, _ note: String = "") -> JSON {
            .object(["name": .string(name), "description": .string(operations[name]!.description + note), "inputSchema": schema,
                     "annotations": ToolIndex.annotations(name)])
        }
        if listing == .all {
            return .object(["tools": .array(operations.keys.sorted().map { tool($0, schema(operations[$0]!, name: $0)) })])
        }
        let common = ToolIndex.common.map { name in
            let full = schema(operations[name]!, name: name), short = ToolIndex.shallow(full)
            return tool(name, short, short == full ? "" : " \(ToolIndex.find) describes a nested object when you name it, such as \(name).\(ToolIndex.trimmed(full, short)).")
        }
        return .object(["tools": .array(ToolIndex(operations: operations).tools + common)])
    }

    /// Answers `findTools`: exact schemas for named operations, or matches for a query.
    private func find(_ args: [String: JSON]) throws -> JSON {
        for key in args.keys where !["query", "names", "limit"].contains(key) { throw Fault("Unexpected field: \(key)") }
        let index = ToolIndex(operations: operations)
        if let names = args["names"] {
            guard case .array(let values) = names, (1...ToolIndex.mostNames).contains(values.count) else {
                throw Fault("names must be an array of 1...\(ToolIndex.mostNames) operation names")
            }
            return try describe(values, index)
        }
        guard case .string(let query) = args["query"], !query.allSatisfy(\.isWhitespace) else { throw Fault("Pass query or names") }
        var limit = ToolIndex.defaultLimit
        if let value = args["limit"] {
            guard case .integer(let n) = value, (1...50).contains(n) else { throw Fault("limit must be an integer in 1...50") }
            limit = Int(n)
        }
        return index.listing(query: query, limit: limit)
    }

    /// The named operations' schemas. The smallest are given in full until the
    /// reply is long enough. The rest name the fields to ask for next.
    private func describe(_ names: [JSON], _ index: ToolIndex) throws -> JSON {
        var found: [(name: String, description: String, schema: JSON)] = [], unknown: [String] = []
        for value in names {
            guard case .string(let name) = value else { throw Fault("names must be operation names") }
            let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
            guard let root = parts.first, let action = index.operations[root] else {
                unknown.append("Unknown operation\(describe(value, index))")
                continue
            }
            let whole = schema(action, name: root)
            guard parts.count == 2 else { found.append((name, action.description, whole)); continue }
            guard let field = try? whole.at("/properties/" + parts[1].replacingOccurrences(of: ".", with: "/properties/")) else {
                unknown.append("\(root) has no field \(parts[1]). It takes \(action.fields.keys.sorted().joined(separator: ", "))")
                continue
            }
            found.append((name, action.fields[parts[1]] ?? "", field))
        }
        guard !found.isEmpty else { throw Fault(unknown.joined(separator: " ")) }
        // Start with every schema shortened, then complete the ones that cost least.
        let shorts = found.map { ToolIndex.shallow($0.schema) }
        var left = ToolIndex.replyBytes - shorts.reduce(0) { $0 + ToolIndex.size($1) }, whole = Set<Int>()
        let extra = found.indices.map { ($0, ToolIndex.size(found[$0].schema) - ToolIndex.size(shorts[$0])) }
        for (i, size) in extra.sorted(by: { $0.1 < $1.1 }) where size <= left {
            left -= size
            whole.insert(i)
        }
        var reply: [String: JSON] = ["tools": .array(found.enumerated().map { i, tool in
            var entry: [String: JSON] = ["name": .string(tool.name), "description": .string(tool.description)]
            let short = whole.contains(i) ? tool.schema : shorts[i]
            entry["inputSchema"] = short
            if short != tool.schema {
                entry["note"] = .string("Shortened. Name a field for its contents, such as \(tool.name).\(ToolIndex.trimmed(tool.schema, short))")
            }
            return .object(entry)
        })]
        if !unknown.isEmpty { reply["unknown"] = .array(unknown.map(JSON.string)) }
        return .object(reply)
    }

    private func describe(_ value: JSON, _ index: ToolIndex) -> String {
        guard case .string(let name) = value else { return "" }
        let near = index.suggestions(name)
        return " \(name)." + (near.isEmpty ? " Search with \(ToolIndex.find)." : " Did you mean \(near.joined(separator: ", "))?")
    }

    private static let resources = [
        "meridian://project/overview": ("Project overview", "projectOverview"),
        "meridian://project/files": ("Project file index", "projectFiles"),
        "meridian://project/work": ("Shared agent work board", "workBoard"),
        "meridian://scene/state": ("Current scene and simulation state", "inspect"),
        "meridian://engine/schema": ("Meridian command catalog", "schema")
    ]

    /// Returns nil for JSON-RPC notifications. All tool calls take place on the calling thread.
    public func execute(_ line: Data) throws -> Data? {
        var id = JSON.null
        func reply(_ value: JSON, key: String = "result") throws -> Data {
            try encoder.encode(JSON.object(["jsonrpc": .string("2.0"), "id": id, key: value]))
        }
        func failure(_ code: Int, _ message: String) throws -> Data {
            try reply(.object(["code": .integer(code), "message": .string(message)]), key: "error")
        }
        guard line.count <= AgentSession.maximumRequestBytes,
              let json = try? JSONDecoder().decode(JSON.self, from: line) else { return try failure(-32700, "Parse error or oversized request") }
        guard case .object(let fields) = json, fields["jsonrpc"] == .string("2.0"),
              case .string(let method) = fields["method"] else { return try failure(-32600, "Invalid request") }
        guard let requestID = fields["id"] else { return nil }
        switch requestID {
        case .integer, .unsigned, .string: id = requestID
        default: return try failure(-32600, "Invalid request ID")
        }
        guard case .object(let params) = fields["params"] ?? .object([:]) else { return try failure(-32602, "Expected object params") }
        if method == "initialize" {
            guard case .string(let requested) = params["protocolVersion"] else { return try failure(-32602, "Missing protocolVersion") }
            let version = Self.versions.contains(requested) ? requested : Self.versions[0]
            protocolVersion = version
            return try reply(.object([
                "protocolVersion": .string(version), "capabilities": .object(["tools": .object([:]), "resources": .object([:])]),
                "serverInfo": .object(["name": .string("meridian"), "version": .string(EngineVersion.current)]),
                "instructions": .string(session.catalog.coordinates + " " + session.catalog.files
                    + " The workspace folder is \(session.workspace.path)."
                    + (listing == .compact ? " " + ToolIndex(operations: operations).instructions : ""))
            ]))
        }
        if method == "ping" { return try reply(.object([:])) }
        guard let protocolVersion else { return try failure(-32002, "Initialize first") }
        if method == "tools/list" { return try reply(tools) }
        if method == "resources/list" {
            let items = Self.resources.keys.sorted().map { key in
                JSON.object(["uri": .string(key), "name": .string(Self.resources[key]!.0), "mimeType": .string("application/json")])
            }
            return try reply(.object(["resources": .array(items)]))
        }
        if method == "resources/templates/list" { return try reply(.object(["resourceTemplates": .array([])])) }
        if method == "resources/read" {
            guard case .string(let uri) = params["uri"], let (_, op) = Self.resources[uri]
            else { return try failure(-32002, "Unknown Meridian resource") }
            let result = try session.execute(encoder.encode(["op": op]))
            let decoded = try JSONDecoder().decode([String: JSON].self, from: result.response)
            guard let value = decoded["result"] else { return try failure(-32002, "Resource unavailable. Check projectOverview.") }
            let body = String(decoding: try encoder.encode(value), as: UTF8.self)
            return try reply(.object(["contents": .array([.object([
                "uri": .string(uri), "mimeType": .string("application/json"), "text": .string(body)
            ])])]))
        }
        guard method == "tools/call" else { return try failure(-32601, "Method not found") }
        guard case .string(var op) = params["name"], case .object(var args) = params["arguments"] ?? .object([:])
        else { return try failure(-32602, "Invalid tool name or arguments") }
        func problem(_ message: String) throws -> Data {
            try reply(.object(["content": .array([.object(["type": .string("text"), "text": .string(message)])]), "isError": .bool(true)]))
        }
        if listing == .compact && op == ToolIndex.find {
            do {
                let text = String(decoding: try encoder.encode(find(args)), as: UTF8.self)
                return try reply(.object(["content": .array([.object(["type": .string("text"), "text": .string(text)])]), "isError": .bool(false)]))
            } catch let fault as Fault { return try problem(fault.message) }
        }
        if listing == .compact && op == ToolIndex.run {
            for key in args.keys where key != "name" && key != "arguments" {
                return try problem("Unexpected field: \(key). Put the operation's fields inside arguments.")
            }
            let index = ToolIndex(operations: operations)
            guard let name = args["name"], case .string(let target) = name, index.operations[target] != nil else {
                return try problem("Unknown operation\(args["name"].map { describe($0, index) } ?? ". Pass name.")")
            }
            guard case .object(let inner) = args["arguments"] ?? .object([:]) else { return try problem("arguments must be an object") }
            guard inner["op"] == nil, inner["id"] == nil else { return try problem("Leave op and id out of arguments. The name field selects the operation.") }
            (op, args) = (target, inner)
        }
        guard session.catalog.operations[op] != nil, args["op"] == nil, args["id"] == nil
        else { return try failure(-32602, "Invalid tool name or arguments") }
        args["op"] = .string(op)
        var attachment: JSON?
        var includeMedia = Self.mediaTools.contains(op)
        if includeMedia, let supplied = args.removeValue(forKey: "includeMedia") {
            guard case .bool(let enabled) = supplied else { return try failure(-32602, "includeMedia must be a boolean") }
            includeMedia = enabled
        }
        if includeMedia && (op == "movieReport" || op == "uvLayout" || op == "compositeFrame") {
            session.onPicture = { png in
                attachment = .object(["type": .string("image"), "mimeType": .string("image/png"), "data": .string(png.base64EncodedString())])
            }
        } else if includeMedia && op != "sound" {
            session.onRender = { frame, settings, hud in
                let factor = min(1.0, (Catalog.sculptMedia.contains(op) ? 1024.0 : 640.0) / Double(max(settings.width, settings.height)))
                let preview = try RenderSettings(width: max(1, Int((Double(settings.width) * factor).rounded())),
                                                 height: max(1, Int((Double(settings.height) * factor).rounded())),
                                                 exposure: settings.exposure)
                let data = hud.map { PortableHUD.capture($0, frame: frame, settings: preview) } ?? frame.png(settings: preview)
                attachment = .object(["type": .string("image"), "mimeType": .string("image/png"),
                                      "data": .string(data.base64EncodedString())])
            }
        } else if includeMedia && protocolVersion != "2024-11-05" {
            session.onSound = { wave in
                attachment = .object(["type": .string("audio"), "mimeType": .string("audio/wav"),
                                      "data": .string(wave.base64EncodedString())])
            }
        }
        defer { session.onRender = nil; session.onSound = nil; session.onPicture = nil }
        let replyData = try session.execute(encoder.encode(args))
        var content: [JSON] = [.object(["type": .string("text"), "text": .string(String(decoding: replyData.response, as: UTF8.self))])]
        if let attachment { content.append(attachment) }
        return try reply(.object(["content": .array(content), "isError": .bool(!replyData.ok)]))
    }
}
