import Foundation
import Meridian

extension Catalog {
    /// Strewing copies of registered models over a surface or through a box.
    static let scatterCommands: [String: Operation] = [
        "scatter": Operation("Place many copies of registered models over a surface or through a box, from a seed: the same request always gives the same placements. Limit them by slope, height, a texture mask and a least spacing; give each a random turn, lean and size; stand them upright or along the surface. The copies become scene entities named \"<name> 1\", \"<name> 2\" ..., or one merged model. Lengths are metres.", required: ["name", "sources"], [
            "name": "prefix of the entities made, or the key of the merged model",
            "sources": "keys of the models or meshes to copy; each copy picks one at random",
            "surface": "what to scatter on: the name of an entity, used where it stands in the scene, or a model or mesh key at the origin. Leave out to fill the box between lower and upper instead",
            "count": "how many to place, 1...65536. Fewer are placed when the limits leave no room; the report says how many",
            "density": "instead of count: copies per square metre of surface, or per cubic metre of the box",
            "seed": "whole number that picks the arrangement, default 0",
            "lower": "low corner [x,y,z] of a box: the volume to fill, or with a surface the region to keep", "upper": "high corner [x,y,z] of that box",
            "slope": "[least, greatest] slope of the surface in degrees from level: [0,30] keeps to flat ground, [60,90] to cliffs",
            "height": "[least, greatest] world height to place within",
            "mask": "texture key read at the surface's texture coordinates: the chance of keeping a place, 0 never to 1 always",
            "maskChannel": "r | g | b | a, default r",
            "spacing": "least distance between any two copies",
            "spacingBySize": "measure spacing between copies of size 1, so two copies keep spacing times the mean of their sizes apart, default false",
            "exact": "place exactly count, or exactly the copies density asks for, or fail saying how many fit, default false",
            "yaw": "[least, greatest] turn of each copy about its own up axis in radians, default [0, 6.2831853]",
            "tilt": "greatest random lean away from its up axis in radians, default 0",
            "scale": "[least, greatest] size of each copy, default [1,1]",
            "align": "0 stands every copy upright, 1 stands it along the surface normal, default 1",
            "offset": "distance to lift each copy along its up axis; negative sinks it into the surface",
            "as": "instances (default): one scene entity per copy, at most 4096 | mesh: one merged model named name | auto: instances up to 4096 copies, one merged model beyond",
            "replace": "for instances: first remove entities left by an earlier scatter of this name, default false",
            "previewOnly": "report how many would be placed without changing anything",
            "path": "for a mesh: output .glb, default @models/<name>.glb", "overwrite": "for a mesh: replace a differing generated file"
        ]),
    ]
}

private struct ScatterReport: Encodable {
    struct Source: Encodable { let source: String; let copies: Int }
    let name, `as`: String
    let previewOnly: Bool
    /// Copies placed, and how many were asked for.
    let placed, asked, tried: Int
    var area, volume: Double?
    let sources: [Source]
    var entities: [String]?
    var path: String?
    var vertices, triangles, fileBytes: Int?
    var lower, upper: V3?
}

extension AgentSession {
    static let scatterInstanceLimit = 4096

    private func scatterSurface(_ a: Arguments) throws -> ScatterSurface? {
        guard a.fields["surface"] != nil else { return nil }
        let name = try a.string("surface")
        if let entity = game.worldEntity(name) {
            let meshes: [Mesh]
            if let model = game.model(entity.mesh) { meshes = model.parts.map(\.mesh) }
            else if let mesh = game.mesh(entity.mesh) { meshes = [mesh] }
            else { throw Fault("Entity \(name) has no mesh to scatter on; use a model, mesh or shape entity") }
            let turn = entity.orientation ?? Quaternion(pitch: Double(entity.pitch ?? 0), yaw: Double(entity.yaw), roll: Double(entity.roll ?? 0))
            return ScatterSurface(meshes, position: entity.position, orientation: turn, scale: entity.scale)
        }
        if let model = game.model(name) { return ScatterSurface(model.parts.map(\.mesh)) }
        guard let mesh = game.mesh(name) else { throw Fault("No entity, model or mesh named \(name) to scatter on", code: "notFound") }
        return ScatterSurface([mesh])
    }

    func scatter(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name"), asked = try a.string("as", default: "instances")
        guard ["instances", "mesh", "auto"].contains(asked) else { throw Fault("as must be instances, mesh or auto") }
        let keys: [String] = try a.array("sources").enumerated().map {
            guard case .string(let key) = $0.element else { throw Fault("sources[\($0.offset)] must be a model or mesh key") }
            return key
        }
        guard (1...64).contains(keys.count) else { throw Fault("sources needs 1...64 model or mesh keys") }
        let parts: [[(mesh: Mesh, material: Material)]] = try keys.map { key in
            if let model = game.model(key) { return model.parts.map { ($0.mesh, $0.material) } }
            guard let mesh = game.mesh(key) else { throw Fault("No model or mesh named \(key)", code: "notFound") }
            return [(mesh, Material())]
        }
        var fields: [String: JSON] = [:]
        for key in ["count", "density", "seed", "lower", "upper", "slope", "height", "spacing", "spacingBySize", "exact", "yaw", "tilt", "scale", "align", "offset"] { fields[key] = a.fields[key] }
        let recipe: ScatterRecipe
        do {
            recipe = try JSONDecoder().decode(ScatterRecipe.self, from: JSONEncoder().encode(fields))
        } catch let error as DecodingError {
            throw Fault("The scatter has a value of the wrong type: \(Self.explain(error))")
        }
        var mask: ((V2) -> Float)?
        if a.fields["mask"] != nil {
            let key = try a.string("mask")
            guard let texture = game.texture(key) else { throw Fault("No texture registered as \(key)", code: "notFound") }
            guard let channel = ["r", "g", "b", "a"].firstIndex(of: try a.string("maskChannel", default: "r")) else { throw Fault("maskChannel must be r, g, b or a") }
            mask = { texture.sample($0, lod: 0)[channel] }
        } else if a.fields["maskChannel"] != nil { throw Fault("maskChannel needs mask") }
        let surface = try scatterSurface(a)
        let result = try recipe.place(on: surface, mask: mask, sources: keys.count)
        let kind = asked != "auto" ? asked : result.placements.count <= Self.scatterInstanceLimit ? "instances" : "mesh"
        let preview = try a.bool("previewOnly", default: false)
        var report = ScatterReport(
            name: name, as: kind, previewOnly: preview, placed: result.placements.count,
            asked: recipe.count ?? Int((Double(recipe.density ?? 0) * result.measure).rounded()), tried: result.tried,
            area: surface == nil ? nil : result.measure, volume: surface == nil ? result.measure : nil,
            sources: keys.enumerated().map { index, key in .init(source: key, copies: result.placements.count { $0.source == index }) })
        guard !result.placements.isEmpty else { throw Fault("Nothing could be placed: the slope, height, mask, box and spacing limits leave no room") }

        if kind == "mesh" {
            let target = try generatedModelDestination(a)
            guard !keys.contains(target.key) else { throw Fault("Use a name for the merged model that is not one of its sources") }
            let merged = try result.merged(parts)
            var low = V3(repeating: .infinity), high = -low
            for part in merged { for vertex in part.mesh.vertices { low = pointwiseMin(low, vertex.position); high = pointwiseMax(high, vertex.position) } }
            report.path = target.path
            report.vertices = merged.reduce(0) { $0 + $1.mesh.vertices.count }
            report.triangles = merged.reduce(0) { $0 + $1.mesh.indices.count / 3 }
            report.lower = low
            report.upper = high
            if preview { return report }
            let output = try game.registerMeshParts(merged, as: target.key, path: target.path, assetRoot: root) { data in
                try writeOutputs([target.path: data], overwrite: target.overwrite)
            }
            report.fileBytes = output.bytes
            return changed(report)
        }

        guard a.fields["path"] == nil, a.fields["overwrite"] == nil else { throw Fault("path and overwrite apply to as: mesh") }
        guard result.placements.count <= Self.scatterInstanceLimit else {
            throw Fault("\(result.placements.count) copies is more than the \(Self.scatterInstanceLimit) entities a scatter makes; place fewer or use as: mesh")
        }
        // Entities an earlier scatter of this name left: "<name> <number>".
        let earlier = game.entities.keys.filter { $0.hasPrefix(name + " ") && Int($0.dropFirst(name.count + 1)).map { $0 >= 1 } == true }
            .sorted { Int($0.dropFirst(name.count + 1))! < Int($1.dropFirst(name.count + 1))! }
        let replace = try a.bool("replace", default: false)
        guard earlier.isEmpty || replace else {
            throw Fault("Entities named \(name) 1 ... already exist (\(earlier.count)); pass replace: true to remove them first, or choose another name")
        }
        let names = result.placements.indices.map { "\(name) \($0 + 1)" }
        report.entities = names
        if preview { return report }
        for old in earlier { _ = try perform("remove", Arguments(fields: ["name": .string(old)])) }
        for (placement, id) in zip(result.placements, names) {
            let q = placement.orientation, p = placement.position, s = Double(placement.scale)
            _ = try perform("put", Arguments(fields: [
                "name": .string(id), "mesh": .string(keys[placement.source]),
                "position": .array([.real(p.x), .real(p.y), .real(p.z)]),
                "orientation": .array([.real(q.x), .real(q.y), .real(q.z), .real(q.w)]),
                "scale": .array([.real(s), .real(s), .real(s)]),
            ]))
        }
        return changed(report)
    }
}
