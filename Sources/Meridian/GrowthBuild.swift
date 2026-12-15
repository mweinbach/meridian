import Foundation

/// A built growth: the wood and the leaves as separate parts, and what went into them.
public struct GrowthBuild: Sendable {
    public var parts: [FormBuild.Part]
    /// Cell size the wood was meshed at.
    public var detail: Float
    /// Branches at each level: the trunks first, then each level in order.
    public var branches: [Int]
    public var roots: Int
    public var leaves: Int
    public var woodTriangles, leafTriangles: Int
    public var vertices: Int
    public var lower, upper: V3
    /// Branches left out of the wood as thinner than 0.4 of a cell. Their leaves are kept.
    public var hiddenBranches: Int
    /// Pieces of wood left out because they did not touch the trunk, such as a twig cut off by the envelope.
    public var droppedShells: Int
    /// Shape of the worst wood triangle, 1 when equilateral.
    public var minimumQuality: Float
}

extension GrowthRecipe {
    /// Grow and mesh the recipe. `share` builds a lighter copy: that fraction
    /// of the wood triangles and about its square root of the leaves, each
    /// larger. Twigs too thin for the cell are left out of the wood either way.
    /// `texture` finds the texture sets the bark and leaves name.
    public func build(share: Float = 1, texture: (String) -> Texture2D? = { _ in nil },
                      threads: Int = ProcessInfo.processInfo.activeProcessorCount) throws -> GrowthBuild {
        let threads = max(1, min(64, threads))
        guard share.isFinite, share > 0, share <= 1 else { throw ModelingError("A level of detail is a fraction within 0...1, above zero") }
        let junction = self.junction ?? 0.6
        guard junction.isFinite, (0...3).contains(junction) else { throw ModelingError("junction must be within 0...3") }
        let foliage = try leaves.map(GrowthFoliage.init)
        let budget = Int((Float(triangleBudget ?? 150_000) * share).rounded())
        guard (1_000...FormRecipe.maximumTriangles).contains(triangleBudget ?? 150_000) else {
            throw ModelingError("triangleBudget must be within 1000...\(FormRecipe.maximumTriangles)")
        }
        let barkTint = bark?.color ?? (bark?.material == nil ? V3(0.3, 0.25, 0.2) : V3(repeating: 1))
        var barkLook = try GrowthRecipe.material(barkTint, bark?.roughness ?? 0.85, bark?.material, cutoff: 0, foliage: false, texture)
        let tint = leaves?.color ?? (leaves?.material == nil ? V3(0.2, 0.36, 0.12) : V3(repeating: 1))
        let cutoff = leaves?.alphaCutoff ?? (leaves?.material == nil ? 0 : 0.4)
        let look = try GrowthRecipe.material(tint, leaves?.roughness ?? 0.6, leaves?.material, cutoff: cutoff, foliage: true, texture)
        let all = try skeleton()
        var detail: Float
        if let fixed = self.detail {
            guard fixed.isFinite, fixed >= 0.0002, fixed <= 100 else { throw ModelingError("detail must be within 0.0002...100 metres") }
            detail = fixed / share.squareRoot()
        } else {
            // About two triangles for each square cell of surface; the thinnest wood is 0.8 of a cell, so settle the two together.
            // Twigs under 0.4 of a cell are left out of the wood, so settle those too.
            detail = (GrowthWood.area(all, floor: 0) * 2.2 / Float(budget)).squareRoot()
            for _ in 0..<6 {
                let wood = GrowthRecipe.thinned(all, under: detail * GrowthRecipe.hidden)
                detail = (GrowthWood.area(wood, floor: detail * 0.8) * 2.2 / Float(budget)).squareRoot()
            }
        }
        var wood = FormSurface(), dropped = 0, kept: [GrowthBranch] = []
        for attempt in 0..<8 {
            kept = GrowthRecipe.thinned(all, under: detail * GrowthRecipe.hidden)
            let field = GrowthWood.field(kept, floor: detail * 0.8, junction: junction)
            (wood, dropped) = try GrowthWood.surface(field, detail: detail, threads: threads)
            let triangles = wood.indices.count / 3
            if triangles <= budget { break }
            guard self.detail == nil || triangles <= budget * 3 / 2, attempt < 7 else {
                throw ModelingError("The wood has \(triangles) triangles at a detail of \(detail) m, over the budget of \(budget). Use a coarser detail or a larger triangleBudget")
            }
            if self.detail != nil { break }
            detail *= (Float(triangles) / Float(budget)).squareRoot() * 1.03
        }
        let shaded = FormShading.shade(wood, sharpAngle: 60, threads: threads)
        let floor = detail * 0.8
        let blend = bark?.blend ?? 2.5
        guard blend.isFinite, (0...20).contains(blend) else { throw ModelingError("bark.blend is a number of radii within 0...20") }
        let layout = GrowthBarkLayout(kept, floor: floor, junction: junction, tile: try barkTile(), blend: blend)
        let barked = layout.apply(shaded.vertices, shaded.indices, threads: threads)
        barkLook.forked = barked.vertices.contains { $0.liquid != .zero }
        var parts = [FormBuild.Part(name: bark?.part ?? "bark", mesh: Mesh(vertices: barked.vertices, indices: barked.indices), material: barkLook)]
        var leafCount = 0, leafTriangles = 0
        if let foliage {
            let top = all.map(\.level).max() ?? 0
            let twigs = all.filter { $0.level == top }
            let built = foliage.build(on: twigs, floor: floor, share: share.squareRoot(), seed: seed ?? 0)
            leafCount = built.indices.count / 3 / foliage.trianglesPerLeaf
            leafTriangles = built.indices.count / 3
            guard leafCount <= GrowthRecipe.maximumLeaves else {
                throw ModelingError("The growth has \(leafCount) leaves, over the limit of \(GrowthRecipe.maximumLeaves). Use fewer leaves on each twig")
            }
            if !built.indices.isEmpty {
                parts.append(FormBuild.Part(name: leaves?.part ?? "leaves", mesh: Mesh(vertices: built.vertices, indices: built.indices), material: look))
            }
        }
        var low = V3(repeating: .infinity), high = -low
        for part in parts { for v in part.mesh.vertices { low = pointwiseMin(low, v.position); high = pointwiseMax(high, v.position) } }
        var counts = [Int](repeating: 0, count: (all.map(\.level).max() ?? 0) + 1)
        for b in all where b.level >= 0 { counts[b.level] += 1 }
        return GrowthBuild(parts: parts, detail: detail, branches: counts, roots: all.filter { $0.level < 0 }.count,
                           leaves: leafCount, woodTriangles: wood.indices.count / 3, leafTriangles: leafTriangles,
                           vertices: parts.reduce(0) { $0 + $1.mesh.vertices.count }, lower: low, upper: high,
                           hiddenBranches: all.count - kept.count, droppedShells: dropped, minimumQuality: FormTidy.worst(wood, threads: threads))
    }

    private func barkTile() throws -> V2 {
        let tile = bark?.tile ?? V2(0.3, 0.6)
        guard tile.x > 0, tile.y > 0, tile.x <= 1000, tile.y <= 1000 else { throw ModelingError("bark.tile is [around, along] in metres, each above zero") }
        return tile
    }

    /// Branches thinner than this many cells at their base are left out of the
    /// wood, as meshing them would make them a cell thick. Their leaves stay.
    static let hidden: Float = 0.4

    /// Branches with every one thinner than `radius` at its base left out, with all that grows from it.
    static func thinned(_ branches: [GrowthBranch], under radius: Float) -> [GrowthBranch] {
        var place = [Int](repeating: -1, count: branches.count), kept: [GrowthBranch] = []
        for (i, b) in branches.enumerated() {
            let trunk = b.parent < 0
            guard trunk || (place[b.parent] >= 0 && b.radii[0] >= radius) else { continue }
            var copy = b
            copy.parent = trunk ? -1 : place[b.parent]
            place[i] = kept.count
            kept.append(copy)
        }
        return kept
    }

    /// A part's material: a plain colour, or a texture set's colour, normal and finish maps tinted by it.
    static func material(_ color: V3, _ roughness: Float, _ set: String?, cutoff: Float, foliage: Bool,
                         _ texture: (String) -> Texture2D?) throws -> Material {
        guard (0...1).contains(roughness) else { throw ModelingError("roughness must be within 0...1") }
        var material = Material(color: color, roughness: roughness, kind: foliage ? .foliage : .standard, alphaCutoff: cutoff)
        if let set {
            guard let albedo = texture(set + "/color") else {
                throw ModelingError("No texture set named \(set). Make one with generateTexture or generateMaterial first")
            }
            material.albedo = albedo
            material.normalMap = texture(set + "/normal")
            if let orm = texture(set + "/orm") {
                material.orm = orm
                material.roughness = 1
                material.metallic = 1
            }
        }
        return material
    }
}
