import Foundation

extension Game {
    /// Build a form recipe and register it as a static model, one part and
    /// material per named slot. With `unwrap`, each part gets a texture
    /// layout of its own. The registered model is decoded from the written
    /// bytes, so the session holds exactly what a reload will.
    package func generateForm(_ recipe: FormRecipe, as key: String, path: String, assetRoot: URL, unwrap: Bool = false,
                              threads: Int = ProcessInfo.processInfo.activeProcessorCount,
                              publish: (Data) throws -> Void) throws -> (bytes: Int, build: FormBuild) {
        var build = try recipe.build(texture: { [self] in texture($0) }, threads: threads)
        if unwrap {
            for i in build.parts.indices { build.parts[i].mesh = try build.parts[i].mesh.uvUnwrapped().mesh }
            build.vertices = build.parts.reduce(0) { $0 + $1.mesh.vertices.count }
        }
        let output = try registerMeshParts(build.parts.map { (mesh: $0.mesh, material: $0.material) }, as: key, path: path,
                                           assetRoot: assetRoot, publish: publish)
        return (output.bytes, build)
    }

    /// What a form recipe would cost, without building it.
    package func planForm(_ recipe: FormRecipe, threads: Int = ProcessInfo.processInfo.activeProcessorCount) throws -> FormPlan {
        try recipe.plan(texture: { [self] in texture($0) }, threads: threads)
    }
}
