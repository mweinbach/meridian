import Foundation

public extension ShapeRecipe {
    /// A stack that replaces one part while keeping its siblings and animation.
    static func modelPart(_ source: String, part: ModelPartReference = .index(0)) -> ShapeRecipe {
        var recipe = ShapeRecipe(kind: "mesh", edits: [], source: source)
        recipe.sourcePart = part
        recipe.preserveModel = true
        return recipe
    }

    static func unwrappedModel(_ source: String, parts: [Int], options: MeshUnwrapOptions = .init()) throws -> ShapeRecipe {
        guard let first = parts.first else { throw ModelingError("Choose at least one part to unwrap") }
        var recipe = modelPart(source, part: .index(first))
        recipe.unwrapParts = parts
        recipe.unwrapOptions = options
        return recipe
    }

    func modelPart(in model: Model) throws -> Int {
        guard let sourcePart else {
            guard model.parts.count == 1 else { throw ModelingError("Choose a model part with sourcePart") }
            return 0
        }
        return try sourcePart.resolve(in: model, named: source ?? "")
    }
}

extension Assets {
    mutating func buildSurface(_ recipe: ShapeRecipe, as key: String) throws {
        instanceShapes[key] = nil
        guard recipe.preserveModel == true else {
            guard recipe.unwrapParts == nil, recipe.unwrapOptions == nil else {
                throw ModelingError("A model UV layout needs preserveModel")
            }
            if let graph = recipe.geometry, recipe.edits?.isEmpty != false, recipe.retopology == nil {
                try recipe.validatePolygonStack()
                let inputs = try shapeInputs(recipe)
                _ = try recipe.generatedPolygons(inputs)
                switch try graph.evaluateOutput() {
                case .instances(let batches):
                    instanceShapes[key] = try GeometrySurface(batches, smoothing: recipe.smoothing)
                    meshes[key] = nil
                case .mesh(let mesh):
                    let final = try recipe.modeled(.polygons(mesh), inputs: inputs, upTo: 0)
                    meshes[key] = try final.mesh(smoothingAngle: recipe.smoothing ?? .pi / 6)
                }
            } else {
                meshes[key] = try recipe.buildWithMultires(start: shapeStart(recipe), inputs: shapeInputs(recipe))
            }
            return
        }
        guard recipe.kind == "mesh", let name = recipe.source, let model = models[name],
              recipe.base == nil, recipe.skin == nil else {
            throw ModelingError("preserveModel requires a mesh recipe with a loaded model source")
        }
        guard (model.alembic?.duration ?? 0) == 0 else {
            throw ModelingError("Edit the source of the animated Alembic cache or export a static snapshot first")
        }
        if let binding = rigging.bindings[name] {
            throw ModelingError("Edit the original bound shape \(binding.shape) to keep its authored skeleton")
        }
        guard recipe.unwrapOptions == nil || recipe.unwrapParts != nil else {
            throw ModelingError("Choose the parts for this model UV layout")
        }
        guard !(recipe.edits ?? []).contains(where: { !$0.disabled && $0.kind == "multires" }) else {
            throw ModelingError("A model-part stack cannot replace a multiresolution control cage")
        }
        let part = try recipe.modelPart(in: model)
        var changes: [Int: ModelPartChange] = [:]
        if let parts = recipe.unwrapParts {
            guard !parts.isEmpty, parts.count <= model.parts.count, Set(parts).count == parts.count,
                  parts.allSatisfy(model.parts.indices.contains) else { throw ModelingError("Invalid unwrap part list") }
            for index in parts {
                let mesh = model.parts[index].mesh
                changes[index] = try ModelPartChange(layout: mesh.uvUnwrapped(recipe.unwrapOptions ?? .init()).mesh, from: mesh)
            }
        }
        let input = changes.isEmpty ? model : try Model(editing: model, changes: changes)
        var output = input
        if recipe.edits?.isEmpty == false || recipe.smoothing != nil || recipe.retopology != nil {
            let base = input.parts[part].mesh
            let inputs = try shapeInputs(recipe)
            let start = ShapeStart.mesh(base)
            let edited = try recipe.polygons(start: start, inputs: inputs)
            let original = try recipe.polygons(start: start, inputs: inputs, upTo: 0)
            if edited != original || recipe.smoothing != nil {
                let change = try ModelPartChange(edited, from: base, original: original, smoothing: recipe.smoothing)
                output = try Model(editing: input, changes: [part: change])
            }
        }
        models[key] = output
        meshes[key] = nil
    }
}

/// A seam split has one exact parent. A new surface sample can have three.
struct ModelVertexSample {
    let indices: SIMD3<Int>
    let weights: V3

    init(_ vertex: Int) {
        indices = SIMD3(repeating: vertex)
        weights = V3(1, 0, 0)
    }

    init(_ indices: SIMD3<Int>, _ weights: V3) {
        self.indices = indices
        self.weights = weights
    }

    func mapIndices(_ map: (Int) -> Int) -> Self {
        Self(SIMD3(map(indices.x), map(indices.y), map(indices.z)), weights)
    }

    func interpolate(_ values: [V3]) -> V3 {
        values[indices.x] * weights.x + values[indices.y] * weights.y + values[indices.z] * weights.z
    }
}

struct ModelPartChange {
    let mesh: Mesh
    let samples: [ModelVertexSample]
    let layoutOnly: Bool

    /// Unwrap guarantees identical triangle order. A corner is unambiguous
    /// even on a hard edge, a coincident shell or an existing texture seam.
    init(layout: Mesh, from source: Mesh) throws {
        var parents = [Int](repeating: -1, count: layout.vertices.count)
        guard layout.indices.count == source.indices.count else {
            throw ModelingError("A layout may split corners but cannot change the triangles")
        }
        for (corner, index) in layout.indices.enumerated() {
            let parent = Int(source.indices[corner])
            guard parents[Int(index)] == -1 || parents[Int(index)] == parent else {
                throw ModelingError("Unwrap joined vertices with different source attributes")
            }
            parents[Int(index)] = parent
        }
        mesh = layout
        guard !parents.contains(-1) else { throw ModelingError("Unwrap left a vertex without a source") }
        samples = parents.map(ModelVertexSample.init)
        layoutOnly = true
    }

    init(_ result: PolyMesh, from source: Mesh, original: PolyMesh, smoothing: Float?) throws {
        guard result.faceCount > 0 else { throw ModelingError("A model part needs at least one face") }
        guard Set(result.parts).count == 1 else {
            throw ModelingError("A primitive has one material slot. Choose a different model part to edit its material.")
        }
        var origins: [Int] = []
        let output = try result.renderMesh(smoothingAngle: smoothing, onVertex: { origins.append($0) })
        let stable = original.vertexCount == result.vertexCount && original.corners == result.corners && original.faceStart == result.faceStart
        let unchanged = stable && original.positions == result.positions && smoothing == nil
            && original.sharp == result.sharp && original.normalWeighting == result.normalWeighting
        var exact: [V3: [Int]] = [:]
        for (i, vertex) in source.vertices.enumerated() { exact[vertex.position, default: []].append(i) }
        var grid: TriangleGrid?
        var transfer: [ModelVertexSample] = [], vertices = output.vertices
        for i in vertices.indices {
            let vertex = vertices[i]
            let p = stable ? original.positions[origins[i]] : vertex.position
            if let candidates = exact[p] {
                // A UV boundary or sharp edge can have several render vertices with one position.
                let best = candidates.min { a, b in
                    func cost(_ index: Int) -> Float {
                        let other = source.vertices[index], uv = other.uv - vertex.uv
                        return uv.x * uv.x + uv.y * uv.y + 1 - dot(vertex.normal, other.normal)
                    }
                    return cost(a) < cost(b)
                }!
                transfer.append(ModelVertexSample(best))
                if unchanged { vertices[i].normal = source.vertices[best].normal }
            } else {
                if grid == nil {
                    // Sample the actual source triangles. Re-triangulating the welded
                    // cage can change its diagonal and loses the exact seam corner.
                    let triangles = stride(from: 0, to: source.indices.count, by: 3).map { t in
                        SIMD3(Int32(source.indices[t]), Int32(source.indices[t + 1]), Int32(source.indices[t + 2]))
                    }
                    grid = TriangleGrid(positions: source.vertices.map(\.position), triangles: triangles)
                }
                guard let hit = grid?.closest(to: p), let triangle = grid?.triangles[hit.triangle] else {
                    throw ModelingError("Cannot transfer attributes from an empty part")
                }
                let ids = SIMD3(Int(triangle.x), Int(triangle.y), Int(triangle.z))
                transfer.append(ModelVertexSample(ids, hit.weights))
            }
        }
        mesh = Mesh(deforming: output, vertices: vertices)
        samples = transfer
        layoutOnly = false
    }
}
