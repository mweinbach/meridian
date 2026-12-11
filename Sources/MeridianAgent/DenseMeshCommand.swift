import Foundation
import Meridian

extension Catalog {
    static let generateMeshCommand = Operation(
        "Build and register a static indexed GLB directly from a compact recipe. Displace true geometry from a registered height map. Use previewOnly to get exact allocation counts first.",
        required: ["name", "form"], [
            "name": "new model key for put.mesh", "form": "plane, sphere, torus, lathe or refine",
            "source": "refine an existing shape, mesh or model asset at rest, preserving UV and normal splits",
            "part": "zero-based source part, required for multi-part models",
            "levels": "refine only, 0...11, each level quarters every triangle, default 1",
            "segments": "U intervals, 1...16384 (at least 3 around Y), default 256",
            "rings": "V intervals, 1...16384, at least 2 for poles, 3 for a torus, one per profile edge for lathe",
            "span": "plane width and depth [x,z] in metres, default [1,1]",
            "radius": "sphere radius or torus major radius in metres, default 0.5",
            "tubeRadius": "torus cross-section radius, smaller than radius, default 0.1",
            "profile": "lathe contour of 2...256 [radius,y] pairs in metres, bottom to top, ends capped automatically",
            "heightMap": "registered texture key, e.g. Granite/height from generateMaterial",
            "channel": "red (default), green, blue, alpha or linear luminance",
            "displacement": "offset in metres per height unit, default 0.01 with a map, may be negative",
            "midpoint": "map value at zero offset, 0...1, default 0.5",
            "uvScale": "positive [U,V] repeats up to 16384, default [1,1]. Displaced closed axes need whole repeats",
            "triangleBudget": "maximum triangles, 1...8388608, default 8388608",
            "previewOnly": "validate counts and report mesh and buffer bytes without building, writing or registering a model",
            "path": "output .glb, default @models/<name>.glb", "overwrite": "replace a differing generated file"
        ])
}

private struct MeshReport: Encodable {
    let name, path, form: String
    let previewOnly: Bool
    let segments, rings, levels: Int?
    let vertices, triangles, meshBytes, bufferBytes: Int
    let heightLOD: Float?
    var fileBytes: Int?
    var lower, upper: V3?
}

extension AgentSession {
    func generateMesh(_ a: Arguments) throws -> any Encodable {
        let key = try a.string("name"), form = try a.string("form")
        try checkKey(key, kind: "model")
        let path = try expanded(a.string("path", default: "@models/" + key + ".glb"))
        guard path.lowercased().hasSuffix(".glb") else { throw Fault("Expected a .glb path") }
        _ = try SceneAsset.resolve(path, root: root)
        guard !game.meridianAssets.contains(where: { $0.key != key && $0.value.path == path }) else {
            throw Fault("Choose a path not used by another project asset")
        }
        let overwrite = try a.bool("overwrite", default: false)
        let preview = try a.bool("previewOnly", default: false)
        let recipe = try denseRecipe(a, form: form)
        var report = MeshReport(name: key, path: path, form: form, previewOnly: preview,
                                segments: recipe.levels == nil ? recipe.segments : nil,
                                rings: recipe.levels == nil ? recipe.rings : nil, levels: recipe.levels,
                                vertices: recipe.vertices, triangles: recipe.triangles,
                                meshBytes: recipe.meshBytes, bufferBytes: recipe.bufferBytes, heightLOD: recipe.heightLOD)
        if preview { return report }
        let output = try game.generateMesh(recipe, as: key, path: path, assetRoot: root) { data in
            try writeOutputs([path: data], overwrite: overwrite)
        }
        report.fileBytes = output.bytes
        report.lower = output.lower
        report.upper = output.upper
        return changed(report)
    }

    private func denseRecipe(_ a: Arguments, form: String) throws -> DenseMeshRecipe {
        let shape: DenseMeshRecipe.Form
        let dimensions: Set<String>
        switch form {
        case "plane":
            dimensions = ["span"]
            shape = .plane(span: try a.vector("span", default: V2(repeating: 1)))
        case "sphere":
            dimensions = ["radius"]
            shape = .sphere(radius: try a.float("radius", default: 0.5))
        case "torus":
            dimensions = ["radius", "tubeRadius"]
            shape = try .torus(radius: a.float("radius", default: 0.5), tubeRadius: a.float("tubeRadius", default: 0.1))
        case "lathe":
            dimensions = ["profile"]
            shape = .lathe(profile: try a.vectors("profile"))
        case "refine":
            dimensions = ["source", "part", "levels"]
            let key = try a.string("source")
            guard key != (try a.string("name")) else { throw Fault("Use a distinct name for the refined model") }
            var fields = ["name": JSON.string(key)]
            fields["part"] = a.fields["part"]
            shape = try .refine(source: exportMesh(Arguments(fields: fields)), levels: a.integer("levels", default: 1))
        default: throw Fault("Choose plane, sphere, torus, lathe or refine")
        }
        for key in ["span", "radius", "tubeRadius", "profile", "source", "part", "levels"]
            where a.fields[key] != nil && !dimensions.contains(key) {
            throw Fault("\(key) does not apply to \(form)")
        }

        var relief: DenseMeshRecipe.Relief?
        if a.fields["heightMap"] != nil {
            let key = try a.string("heightMap")
            guard let map = game.texture(key) else { throw Fault("No texture registered as \(key)") }
            guard let channel = try DenseMeshRecipe.Channel(rawValue: a.string("channel", default: "red")) else {
                throw Fault("Choose red, green, blue, alpha or luminance")
            }
            relief = try DenseMeshRecipe.Relief(map: map, displacement: a.float("displacement", default: 0.01),
                                                midpoint: a.float("midpoint", default: 0.5), channel: channel)
        } else if a.fields["displacement"] != nil || a.fields["midpoint"] != nil || a.fields["channel"] != nil {
            throw Fault("Specify heightMap to displace a surface")
        }
        let segments = try a.fields["segments"].map { _ in try a.integer("segments", default: 0) }
        let rings = try a.fields["rings"].map { _ in try a.integer("rings", default: 0) }
        return try DenseMeshRecipe(form: shape, segments: segments, rings: rings,
                                   uvScale: a.vector("uvScale", default: V2(repeating: 1)), relief: relief,
                                   triangleBudget: a.integer("triangleBudget", default: DenseMeshRecipe.maximumTriangles))
    }
}
