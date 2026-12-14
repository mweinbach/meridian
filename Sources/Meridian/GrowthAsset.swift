import Foundation

extension Game {
    /// Grow a recipe and register it as a static model with a bark part and a
    /// leaf part, and each lighter copy the recipe asks for as "<key> LOD1",
    /// "<key> LOD2" and so on. `publish` is given each model's bytes and its
    /// key, the full model first.
    package func generateGrowth(_ recipe: GrowthRecipe, as key: String, path: (String) -> String, assetRoot: URL,
                                threads: Int = ProcessInfo.processInfo.activeProcessorCount,
                                publish: (Data, String) throws -> Void) throws -> [(key: String, bytes: Int, build: GrowthBuild)] {
        let shares = [Float(1)] + (recipe.lod ?? [])
        guard shares.count <= 5, shares.dropFirst().allSatisfy({ $0.isFinite && $0 > 0 && $0 < 1 }) else {
            throw ModelingError("lod is up to four fractions, each between 0 and 1, such as [0.3, 0.1]")
        }
        var results: [(key: String, bytes: Int, build: GrowthBuild)] = []
        for (i, share) in shares.enumerated() {
            let name = i == 0 ? key : "\(key) LOD\(i)"
            let build = try recipe.build(share: share, texture: { [self] in texture($0) }, threads: threads)
            let output = try registerMeshParts(build.parts.map { (mesh: $0.mesh, material: $0.material) }, as: name, path: path(name),
                                               assetRoot: assetRoot) { try publish($0, name) }
            results.append((name, output.bytes, build))
        }
        return results
    }
}
