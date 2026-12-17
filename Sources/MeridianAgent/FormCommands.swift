import Foundation
import Meridian

extension Catalog {
    /// Every operation that generates models from a recipe: forms, sweeps, scatters and growths.
    static let formCommands: [String: Operation] = solidCommands.merging(sweepCommands) { a, _ in a }.merging(scatterCommands) { a, _ in a }
        .merging(growthCommands) { a, _ in a }

    /// Building a model from a recipe of solids, and the reference for the recipe's nodes.
    static let solidCommands: [String: Operation] = [
        "generateForm": Operation("Build a dense model from a recipe: a tree of solids (sphere, box, tube, revolve, extrude ...), combinations (union, intersect, subtract, each with a blend radius) and modifiers (round, shell, twist, bend, taper, mirror, repeat, radial, displace by noise or a height map). The mesh is closed, wound outward, keeps sharp edges sharp, and is the same for a given recipe on every run. Lengths are metres, angles radians, Y is up. Give detail, resolution, or only triangleBudget to have the detail chosen. Use formNodes for every node's fields and previewOnly to see the cost first.", required: ["name", "form"], [
            "name": "new model key for put.mesh",
            "form": "the root node: {\"kind\": ..., fields, \"children\": [nodes]}. Solids: sphere{radius}, ellipsoid{radii}, box{size,round}, wedge{size}, capsule{from,to,radius,radius2}, cylinder{radius,height|from,to}, cone{radius,radius2,height}, torus{radius,tubeRadius}, plane{normal,offset}, prism{sides,radius,height}, tube{points,radius|radii,blend}, revolve{profile}, extrude{outline,height}. Combinations with children and blend: union, intersect, subtract (first child minus the rest). Modifiers with children: round{radius}, shell{thickness}, elongate{size}, twist{angle,axis}, bend{angle,axis,toward}, taper{start,end,axis}, mirror{axis,blend}, repeat{count,spacing,centered,blend}, radial{count,axis,angle,blend}, displace{amplitude,noise,frequency,seed,octaves | map,channel,projection,axis,size,midpoint}, strata{thickness,amplitude,angle,axis,seed} (bedding layers), fracture{count,amplitude,seed,blend} (flat broken faces). Any node also takes position, yaw, pitch, roll, scale, and part, color, metallic, roughness to give its surface a material slot",
            "detail": "cell size in metres: the smallest feature the mesh holds. Triangles grow fourfold when it halves",
            "resolution": "or cells across the longest side, 4...16384, instead of detail",
            "triangleBudget": "most triangles, 1...8388608. With no detail or resolution the mesh is made as fine as this allows, default 100000. With one, exceeding it is an error",
            "lower": "low corner [x,y,z] of a box to cut the form to. Required with upper when the form has no end, such as a plane",
            "upper": "high corner [x,y,z] of that box",
            "sharpAngle": "faces meeting at more than this many degrees shade as a hard edge, 0...180, default 40. 180 smooths everything",
            "seed": "whole number mixed into every displace seed, to reshuffle the whole recipe at once, default 0",
            "minimumShell": "leave out separate pieces with fewer triangles than this: crumbs broken off by noise and bubbles in gaps thinner than a cell. Default 0 keeps all; the result reports shells and droppedShells",
            "tidy": "fold and turn away the needle-thin triangles meshing leaves along slanting or wandering creases, keeping the mesh closed, manifold and its creases in place, default true. false gives the mesh exactly as first meshed",
            "thin": "hold features thinner than two cells: halve the cells, up to three times, wherever a plate, wall, wire or slot is too thin for them, so features down to a quarter of detail come out closed, whole and at their true thickness. The reply's thin says how far it went and lists what was thinner still. Default true; false meshes everything at the one cell size, as before",
            "unwrap": "give each part its own texture layout with the defaults of unwrapMesh, default false. UVs are zero otherwise; use put.uv box mapping or unwrapMesh later",
            "threads": "worker threads, 1...64, default every core. The result does not depend on it",
            "previewOnly": "report the detail, cell counts and predicted triangles, vertices and bytes without building, writing or registering",
            "path": "output .glb, default @models/<name>.glb", "overwrite": "replace a differing generated file"
        ]),
        "formNodes": Operation("List every form node kind with its fields, defaults and units, and the fields all nodes share.", [
            "kind": "optional node kind to describe alone"
        ]),
    ]
}

private struct FormReport: Encodable {
    struct Part: Encodable {
        let index: Int
        let name, material: String
        var vertices, triangles: Int?
    }
    let name, path: String
    let previewOnly: Bool
    let detail: Float
    let cells: [Int]
    /// False when `triangles` is a prediction from a coarser mesh.
    let exact: Bool
    let vertices, triangles, meshBytes: Int
    var surfaceCells: Int?
    var fileBytes: Int?
    /// Separate closed pieces in the mesh, and the small ones left out.
    var shells, droppedShells: Int?
    /// Shape of the worst triangle, 1 when equilateral and 0 for a needle.
    var minimumQuality: Float?
    /// What was done about features thinner than two cells, and what was too thin to hold.
    var thin: FormThinReport?
    let lower, upper: V3
    let parts: [Part]
    var unwrapped: Bool?
}

extension AgentSession {
    func formOperation(_ operation: String, _ a: Arguments) throws -> any Encodable {
        do {
            switch operation {
            case "generateForm": return try generateForm(a)
            case "sweepMesh": return try sweepMesh(a)
            case "scatter": return try scatter(a)
            case "generateGrowth": return try generateGrowth(a)
            default: return try formNodes(a)
            }
        } catch let error as ModelingError { throw Fault(error.description) }
    }

    private func formNodes(_ a: Arguments) throws -> any Encodable {
        struct Reference: Encodable {
            let units: String
            let common: [String: String]
            let kinds: [FormNodeKind]
        }
        var kinds = FormNode.reference
        if a.fields["kind"] != nil {
            let kind = try a.string("kind")
            kinds = kinds.filter { $0.kind == kind }
            guard !kinds.isEmpty else { throw Fault("Unknown form kind \(kind). Use one of: \(FormNode.kinds.joined(separator: ", "))") }
        }
        return Reference(units: "Lengths are metres and angles radians. Every solid is centred on its own origin with Y up; position, yaw, pitch, roll and scale then place the finished node in its parent. A modifier with several children works on their union.",
                         common: FormNode.commonReference, kinds: kinds)
    }

    /// The recipe fields of a request, decoded and checked as the engine will read them.
    func formRecipe(_ a: Arguments) throws -> FormRecipe {
        var fields: [String: JSON] = [:]
        for key in ["form", "detail", "resolution", "triangleBudget", "lower", "upper", "sharpAngle", "seed", "minimumShell", "tidy", "thin"] { fields[key] = a.fields[key] }
        guard case .object = fields["form"] else { throw Fault("form must be a node object with a kind") }
        do {
            return try JSONDecoder().decode(FormRecipe.self, from: JSONEncoder().encode(fields))
        } catch let error as ModelingError {
            throw Fault(error.description)
        } catch let error as DecodingError {
            throw Fault("The recipe has a value of the wrong type: \(Self.explain(error))")
        }
    }

    static func explain(_ error: DecodingError) -> String {
        func place(_ context: DecodingError.Context) -> String {
            let path = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
            return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
        }
        switch error {
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context): return place(context)
        case .keyNotFound(let key, let context): return "\(place(context)) (missing \(key.stringValue))"
        @unknown default: return "\(error)"
        }
    }

    private func generateForm(_ a: Arguments) throws -> any Encodable {
        let (key, path, overwrite) = try generatedModelDestination(a), unwrap = try a.bool("unwrap", default: false)
        let threads = try a.integer("threads", default: ProcessInfo.processInfo.activeProcessorCount)
        guard (1...64).contains(threads) || a.fields["threads"] == nil else { throw Fault("threads must be within 1...64") }
        let recipe = try formRecipe(a)
        if try a.bool("previewOnly", default: false) {
            let plan = try game.planForm(recipe, threads: threads)
            // A closed surface has about half as many points as triangles; creases add a few more.
            // `exact` speaks for the triangle count: vertices and bytes are always estimates here.
            let vertices = plan.triangles / 2 + plan.triangles / 16 + 8
            return FormReport(name: key, path: path, previewOnly: true, detail: plan.detail, cells: plan.cells, exact: plan.exact,
                              vertices: vertices, triangles: plan.triangles,
                              meshBytes: vertices * MemoryLayout<Vertex>.stride + plan.triangles * 12,
                              lower: plan.lower, upper: plan.upper,
                              parts: plan.parts.enumerated().map { .init(index: $0.offset, name: $0.element, material: "\(key) \($0.offset + 1)") })
        }
        let output = try game.generateForm(recipe, as: key, path: path, assetRoot: root, unwrap: unwrap, threads: threads) { data in
            try writeOutputs([path: data], overwrite: overwrite)
        }
        let build = output.build
        return changed(FormReport(
            name: key, path: path, previewOnly: false, detail: build.detail, cells: build.cells, exact: true,
            vertices: build.vertices, triangles: build.triangles,
            meshBytes: build.vertices * MemoryLayout<Vertex>.stride + build.triangles * 12,
            surfaceCells: build.surfaceCells, fileBytes: output.bytes, shells: build.shells, droppedShells: build.droppedShells,
            minimumQuality: build.minimumQuality, thin: build.thin, lower: build.lower, upper: build.upper,
            parts: build.parts.enumerated().map {
                .init(index: $0.offset, name: $0.element.name, material: "\(key) \($0.offset + 1)",
                      vertices: $0.element.mesh.vertices.count, triangles: $0.element.mesh.indices.count / 3)
            }, unwrapped: unwrap))
    }
}
