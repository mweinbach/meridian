import Foundation
import Meridian

extension Catalog {
    /// Carrying a profile along a path, and lofting through several profiles.
    static let sweepCommands: [String: Operation] = [
        "sweepMesh": Operation("Build a model by carrying a closed profile along a path in space, or by lofting through several profiles. The profile may twist, change size and blend into other profiles on the way; corners of the path are mitred so the section keeps its size; open ends are capped. The mesh is closed and wound outward, with texture coordinates running round the profile and along the path. Lengths are metres, angles radians.", required: ["name", "spine"], [
            "name": "new model key for put.mesh",
            "profile": "the cross-section, seen looking back along the path with x to the side and y up: a list of [x,y] corners in order, or {\"sides\": 24, \"radius\": 0.1} for a regular polygon (radii [rx,ry] for an ellipse, angle to turn it), or {\"size\": [w,h], \"round\": r} for a rectangle with rounded corners",
            "profiles": "instead of profile: 2...64 profiles to loft through. All need the same number of corners, listed in the same order; the shape blends from one to the next along the path",
            "at": "where each of the profiles sits along the path, rising from 0 at the start to 1 at the end. Default evenly spread",
            "spine": "the path: 2...4096 points [x,y,z]. End on the first point again to make a closed loop with no ends",
            "smooth": "extra rings laid on a curve through each span of the spine, 0...64. Default 0 keeps the spans straight with mitred corners",
            "fillet": "round every corner of the spine with a circular arc of this radius in metres, one ring every 11.25 degrees; shrunk where the spans beside a corner are shorter than twice its reach. Not with smooth",
            "scales": "size of the profile at each spine point, or two values for the start and the end, 0.0001...10000. Default 1",
            "twist": "turn of the profile about the path from start to end. A closed loop takes whole turns only",
            "up": "the way the profile's y axis leans at the start of the path [x,y,z]. Default world up, or -Z when the path starts vertically",
            "caps": "close the two ends of an open path, default true",
            "sharpAngle": "corners of the profile or path sharper than this many degrees shade as hard edges, 0...180, default 40",
            "color": "base colour [r,g,b], default [0.8,0.8,0.8]", "metallic": "0...1, default 0", "roughness": "0...1, default 0.7",
            "previewOnly": "report the rings, vertices, triangles and bounds without writing or registering",
            "path": "output .glb, default @models/<name>.glb", "overwrite": "replace a differing generated file"
        ]),
    ]
}

private struct SweepReport: Encodable {
    let name, path: String
    let previewOnly: Bool
    let rings, profilePoints: Int
    let closed, capped: Bool
    let length: Float
    let vertices, triangles, meshBytes: Int
    var fileBytes: Int?
    let lower, upper: V3
}

extension AgentSession {
    /// Where a generated model goes: its key, its file and whether that file may be replaced.
    func generatedModelDestination(_ a: Arguments) throws -> (key: String, path: String, overwrite: Bool) {
        let key = try a.string("name")
        try checkKey(key, kind: "model")
        let path = try expanded(a.string("path", default: "@models/" + key + ".glb"))
        guard path.lowercased().hasSuffix(".glb") else { throw Fault("Expected a .glb path") }
        _ = try SceneAsset.resolve(path, root: root)
        guard !game.meridianAssets.contains(where: { $0.key != key && $0.value.path == path }) else {
            throw Fault("Choose a path not used by another project asset")
        }
        return (key, path, try a.bool("overwrite", default: false))
    }

    /// A surface finish from the colour, metallic and roughness of a request.
    func generatedMaterial(_ a: Arguments) throws -> Material {
        let color: V3 = try a.vector("color", default: V3(repeating: 0.8))
        let metallic = try a.float("metallic", default: 0), roughness = try a.float("roughness", default: 0.7)
        guard (0..<3).allSatisfy({ (0...1).contains(color[$0]) }), (0...1).contains(metallic), (0...1).contains(roughness) else {
            throw Fault("color, metallic and roughness must be within 0...1")
        }
        return Material(color: color, metallic: metallic, roughness: roughness)
    }

    func sweepMesh(_ a: Arguments) throws -> any Encodable {
        let target = try generatedModelDestination(a), material = try generatedMaterial(a)
        guard (a.fields["profile"] == nil) != (a.fields["profiles"] == nil) else { throw Fault("Give profile, or profiles to loft through, one of them") }
        var fields: [String: JSON] = [:]
        for key in ["at", "spine", "smooth", "fillet", "scales", "twist", "up", "caps", "sharpAngle"] { fields[key] = a.fields[key] }
        fields["profiles"] = a.fields["profiles"] ?? .array([a.fields["profile"]!])
        guard case .array = fields["profiles"], case .array = fields["spine"] else { throw Fault("profiles and spine must be arrays") }
        let recipe: SweepRecipe
        do {
            recipe = try JSONDecoder().decode(SweepRecipe.self, from: JSONEncoder().encode(fields))
        } catch let error as DecodingError {
            throw Fault("The sweep has a value of the wrong type: \(Self.explain(error))")
        }
        let build = try recipe.build(), preview = try a.bool("previewOnly", default: false)
        var low = V3(repeating: .infinity), high = -low
        for vertex in build.mesh.vertices { low = pointwiseMin(low, vertex.position); high = pointwiseMax(high, vertex.position) }
        var report = SweepReport(
            name: target.key, path: target.path, previewOnly: preview, rings: build.rings, profilePoints: build.profilePoints,
            closed: build.closed, capped: build.capped, length: build.length, vertices: build.mesh.vertices.count,
            triangles: build.mesh.indices.count / 3,
            meshBytes: build.mesh.vertices.count * MemoryLayout<Vertex>.stride + build.mesh.indices.count * 4, lower: low, upper: high)
        if preview { return report }
        let output = try game.registerMeshParts([(build.mesh, material)], as: target.key, path: target.path, assetRoot: root) { data in
            try writeOutputs([target.path: data], overwrite: target.overwrite)
        }
        report.fileBytes = output.bytes
        return changed(report)
    }
}
