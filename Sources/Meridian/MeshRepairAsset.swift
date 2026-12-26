import Foundation

extension Game {
    /// Write tool results as one static GLB, one primitive per part, and
    /// register it as a model. The registered model is decoded from the
    /// written bytes, so the session holds exactly what a reload will.
    package func registerMeshParts(_ parts: [(mesh: Mesh, material: Material)], as key: String, path: String, assetRoot: URL,
                                   publish: (Data) throws -> Void) throws -> (bytes: Int, model: Model) {
        guard model(key)?.hasAnimationData != true else {
            throw ModelingError("Cannot replace \(key)'s animation or skin with a static mesh")
        }
        guard parts.contains(where: { !$0.mesh.indices.isEmpty }) else { throw ModelingError("The result has no triangles") }
        let writer = GLBWriter()
        try writer.append(key, draws: parts.map { Draw(mesh: $0.mesh, material: $0.material, offset: .zero) })
        let data = try writer.finish()
        let model = try Model(data: data, baseURL: assetRoot)
        try register(SceneAsset(kind: "model", path: path), as: key, assetRoot: assetRoot, mesh: nil, model: model) { try publish(data) }
        return (data.count, model)
    }
}
