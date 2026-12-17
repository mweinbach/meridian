import Foundation
import Meridian

extension Catalog {
    /// Growing branching models: trees, shrubs, roots, coral.
    static let growthCommands: [String: Operation] = [
        "generateGrowth": Operation("Grow a branching model from a seed: a tree, shrub, root mass, coral or vine. A trunk grows first, then each level sprouts children along every branch of the level before, bending toward light and under gravity and cut back to an envelope. The wood is one closed mesh with smooth junctions and bark texture coordinates that run along each branch; leaves sit on the last twigs in a part of their own. The same recipe and seed give the same model on every run and for any thread count. Lengths are metres, angles radians, Y is up.", required: ["name"], [
            "name": "new model key for put.mesh. Lighter copies are registered as \"<name> LOD1\" and so on",
            "seed": "whole number that reshuffles every random choice, default 0",
            "trunk": "{length 3, radius 0.15, taper 0.3 (tip over base radius), segments 10, direction [0,1,0], randomness 0.05 (0...2), gravity 0, phototropism 0 (each 0...4), flare 0 (widening at the foot), count 1 (stems from one foot, 1...16), spread 0.3 (radians between stems), points (a path to follow instead of growing)}",
            "levels": "up to 6 generations of branches, first to last: each {count 6 (children on each parent), start 0.3, end 1 (where along the parent, 0...1), length 0.5 (of the parent's), falloff 0.4 (children near the tip that much shorter), radius 0.6 (of the parent's at the fork), taper 0.4, angle 0.8 (radians from the parent), arrangement spiral|alternate|opposite|whorl, whorl 3, segments 6, randomness 0.2, gravity 0, phototropism 0.3, chance 1 (that each child grows)}",
            "roots": "a level grown from the foot of the trunk, same fields; defaults count 6, start 0, end 0.03, length 0.3, angle 1.9, arrangement whorl, gravity 0.6, taper 0.15",
            "envelope": "{kind ellipsoid|cone|dome|box, center (default [0, height/2, 0]), size [width, height, depth]}: no branch grows or sprouts outside it",
            "leaves": "{count 12 (on each last twig), size [0.12, 0.06] (length, width), start 0.3, scatter 0.25, droop 0.3, bend 0.6 (normals bent outward from the crown), shape leaf|card|needle, part \"leaves\", color, roughness 0.6, material (a texture set), alphaCutoff (0.4 with a material)}",
            "bark": "{part \"bark\", color, roughness 0.85, material (a texture set, such as one from generateTexture), tile [0.3, 0.6] (metres one repeat covers around and along a branch), blend 2.5 (radii over which a branch's bark eases out of its parent's at a fork; 0 leaves a hard seam)}",
            "detail": "cell size of the wood in metres; no branch is thinner than 0.8 of it. Default: chosen from triangleBudget",
            "triangleBudget": "most wood triangles, 1000...8388608, default 150000",
            "junction": "fillet at each fork as a fraction of the child's radius, 0...3, default 0.6",
            "lod": "up to four fractions for lighter copies, such as [0.3, 0.1]: that share of the wood triangles, about its square root of the leaves (each larger). In every copy, branches thinner than 0.4 of a cell are left out of the wood and reported as hiddenBranches; their leaves stay",
            "threads": "worker threads, 1...64, default every core. The result does not depend on it",
            "path": "output .glb, default @models/<name>.glb; lighter copies are written beside it", "overwrite": "replace a differing generated file"
        ]),
    ]

    /// JSON schema of a generateGrowth parameter.
    static func growthParameter(_ name: String, _ description: String) -> JSON {
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> JSON {
            .object(["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)])
        }
        func vector(_ count: Int) -> JSON {
            .object(["type": .string("array"), "items": .object(["type": .string("number")]), "minItems": .integer(count), "maxItems": .integer(count)])
        }
        func object(_ fields: [String: JSON]) -> JSON { .object(["type": .string("object"), "properties": .object(fields), "additionalProperties": .bool(false)]) }
        let level = object([
            "count": number(0, 1000, integer: true), "start": number(0, 1), "end": number(0, 1), "length": number(0, 4), "falloff": number(0, 1),
            "radius": number(0, 0.9), "taper": number(0.01, 1), "angle": number(0, Double.pi), "whorl": number(1, 32, integer: true),
            "arrangement": .object(["type": .string("string"), "enum": .array(["spiral", "alternate", "opposite", "whorl"].map(JSON.string))]),
            "segments": number(1, 64, integer: true), "randomness": number(0, 2), "gravity": number(0, 4), "phototropism": number(0, 4), "chance": number(0, 1),
        ])
        var shape: [String: JSON]
        switch name {
        case "seed": shape = ["type": .string("integer"), "minimum": .integer(0), "maximum": .real(Double(UInt32.max))]
        case "trunk":
            guard case .object(let s) = object([
                "length": number(0.001, 1000), "radius": number(0.0005, 100), "taper": number(0.01, 1), "segments": number(1, 256, integer: true),
                "direction": vector(3), "randomness": number(0, 2), "gravity": number(0, 4), "phototropism": number(0, 4), "flare": number(0, 4),
                "count": number(1, 16, integer: true), "spread": number(0, Double.pi / 2),
                "points": .object(["type": .string("array"), "items": vector(3), "minItems": .integer(2)]),
            ]) else { fatalError() }
            shape = s
        case "levels": shape = ["type": .string("array"), "items": level, "maxItems": .integer(GrowthRecipe.maximumLevels)]
        case "roots": guard case .object(let s) = level else { fatalError() }; shape = s
        case "envelope":
            guard case .object(let s) = object(["kind": .object(["type": .string("string"), "enum": .array(["ellipsoid", "cone", "dome", "box"].map(JSON.string))]),
                                               "center": vector(3), "size": vector(3)]) else { fatalError() }
            shape = s
        case "leaves":
            guard case .object(let s) = object([
                "count": number(1, 200, integer: true), "size": vector(2), "start": number(0, 1), "scatter": number(0, 1), "droop": number(0, 1),
                "bend": number(0, 1), "shape": .object(["type": .string("string"), "enum": .array(["leaf", "card", "needle"].map(JSON.string))]),
                "part": .object(["type": .string("string")]), "color": vector(3), "roughness": number(0, 1),
                "material": .object(["type": .string("string")]), "alphaCutoff": number(0, 1),
            ]) else { fatalError() }
            shape = s
        case "bark":
            guard case .object(let s) = object(["part": .object(["type": .string("string")]), "color": vector(3), "roughness": number(0, 1),
                                               "material": .object(["type": .string("string")]), "tile": vector(2), "blend": number(0, 20)]) else { fatalError() }
            shape = s
        case "detail": shape = ["type": .string("number"), "exclusiveMinimum": .integer(0)]
        case "triangleBudget": shape = ["type": .string("integer"), "minimum": .integer(1000), "maximum": .integer(FormRecipe.maximumTriangles)]
        case "junction": shape = ["type": .string("number"), "minimum": .integer(0), "maximum": .integer(3)]
        case "lod": shape = ["type": .string("array"), "items": .object(["type": .string("number"), "exclusiveMinimum": .integer(0), "exclusiveMaximum": .integer(1)]),
                             "maxItems": .integer(4)]
        case "threads": shape = ["type": .string("integer"), "minimum": .integer(1), "maximum": .integer(64)]
        case "overwrite": shape = ["type": .string("boolean")]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

private struct GrowthReport: Encodable {
    struct Part: Encodable {
        let name, material: String
        let vertices, triangles: Int
    }
    struct Copy: Encodable {
        let name, path: String
        let detail: Float
        let woodTriangles, leafTriangles, leaves, vertices, fileBytes: Int
        let branches: [Int]
        let roots, hiddenBranches, droppedShells: Int
        let minimumQuality: Float
        let lower, upper: V3
        let parts: [Part]
    }
    let name: String
    let models: [Copy]
}

extension AgentSession {
    func generateGrowth(_ a: Arguments) throws -> any Encodable {
        let (key, path, overwrite) = try generatedModelDestination(a)
        let threads = try a.integer("threads", default: ProcessInfo.processInfo.activeProcessorCount)
        guard (1...64).contains(threads) || a.fields["threads"] == nil else { throw Fault("threads must be within 1...64") }
        var fields: [String: JSON] = [:]
        for key in ["seed", "trunk", "levels", "roots", "envelope", "leaves", "bark", "detail", "triangleBudget", "junction", "lod"] { fields[key] = a.fields[key] }
        let data = try JSONEncoder().encode(fields)
        let recipe: GrowthRecipe
        do {
            if let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] { try GrowthRecipe.check(raw) }
            recipe = try JSONDecoder().decode(GrowthRecipe.self, from: data)
        } catch let error as DecodingError {
            throw Fault("The recipe has a value of the wrong type: \(Self.explain(error))")
        }
        let stem = String(path.dropLast(4))
        func place(_ name: String) -> String { name == key ? path : stem + name.dropFirst(key.count).replacingOccurrences(of: " ", with: "-") + ".glb" }
        let built = try game.generateGrowth(recipe, as: key, path: place, assetRoot: root, threads: threads) { data, name in
            try writeOutputs([place(name): data], overwrite: overwrite)
        }
        return changed(GrowthReport(name: key, models: built.map { model in
            let b = model.build
            return GrowthReport.Copy(
                name: model.key, path: place(model.key), detail: b.detail, woodTriangles: b.woodTriangles, leafTriangles: b.leafTriangles,
                leaves: b.leaves, vertices: b.vertices, fileBytes: model.bytes, branches: b.branches, roots: b.roots, hiddenBranches: b.hiddenBranches,
                droppedShells: b.droppedShells, minimumQuality: b.minimumQuality, lower: b.lower, upper: b.upper,
                parts: b.parts.enumerated().map { .init(name: $0.element.name, material: "\(model.key) \($0.offset + 1)",
                                                        vertices: $0.element.mesh.vertices.count, triangles: $0.element.mesh.indices.count / 3) })
        }))
    }
}
