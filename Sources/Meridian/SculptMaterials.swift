import Foundation

/// A saved reference to the material of one face part on a sculpt (or a shape
/// exported from it). While the source model stays in the scene, its live
/// `Material` (including embedded textures) is reused directly; `fallback`
/// preserves scalar appearance if the source model is later removed.
public struct SculptPartMaterial: Codable, Sendable, Equatable {
    public var model: String?
    public var part: Int?
    public var name: String?
    public var fallback: VisualMaterial?

    public init(model: String? = nil, part: Int? = nil, name: String? = nil, fallback: VisualMaterial? = nil) {
        self.model = model
        self.part = part
        self.name = name
        self.fallback = fallback
    }

    static func capture(_ entry: Model.Part, model: String, index: Int) -> SculptPartMaterial {
        let m = entry.material
        let shading = ShadingModel.allCases.first { $0.kind == m.kind }
        var fallback = VisualMaterial(
            color: m.color,
            emission: m.emission,
            metallic: m.metallic,
            roughness: m.roughness,
            shading: shading == .standard ? nil : shading,
            alphaCutoff: m.alphaCutoff > 0 ? m.alphaCutoff : nil
        )
        fallback.copyLayers(from: m)
        return SculptPartMaterial(model: model, part: index, name: entry.materialName, fallback: fallback)
    }

    func resolved(in assets: Assets) -> (material: Material, name: String?) {
        if let modelKey = model, let partIndex = part,
           let loaded = assets.models[modelKey], loaded.parts.indices.contains(partIndex) {
            let entry = loaded.parts[partIndex]
            return (entry.material, name ?? entry.materialName)
        }
        guard let fallback else { return (Material(), name) }
        var m = Material(
            color: fallback.color,
            metallic: fallback.metallic,
            roughness: fallback.roughness,
            emission: fallback.emission * (fallback.emissionStrength ?? 1),
            albedo: fallback.texture.flatMap { assets.textures[$0] },
            normalMap: fallback.normalMap.flatMap { assets.textures[$0] },
            kind: fallback.shading?.kind ?? .standard,
            orm: fallback.orm.flatMap { assets.textures[$0] },
            alphaCutoff: fallback.alphaCutoff ?? 0,
            emissionMap: fallback.emissionMap.flatMap { assets.textures[$0] }
        )
        if m.emissionMap != nil, fallback.emission == .zero { m.emission = V3(repeating: fallback.emissionStrength ?? 1) }
        m.applyLayers(from: fallback, textures: assets.textures)
        return (m, name)
    }
}

extension Sculpt {
    /// Distinct face material part numbers present on live faces, ascending.
    public var partIndices: [Int] {
        if let d = dynamic {
            guard d.parts.count > 0 else { return [0] }
            var seen: Set<Int> = []
            for f in 0..<d.faceSlotCount where d.isFaceAlive(f) { seen.insert(Int(d.parts[f])) }
            return seen.isEmpty ? [0] : seen.sorted()
        }
        guard topology.parts.count > 0 else { return [0] }
        var seen: Set<Int> = []
        for f in 0..<faceCount { seen.insert(Int(topology.parts[f])) }
        return seen.isEmpty ? [0] : seen.sorted()
    }

    /// The triangles of `mesh()` in `range` keeping only faces whose part equals
    /// `onlyPart` and whose group is not in `hiding`. Other triangles collapse
    /// to a single vertex so they draw nothing.
    public func meshTriangles(_ range: Range<Int>, hiding: Set<Int32> = [], onlyPart: Int) -> (indices: [UInt32], polygonEdges: [UInt8]) {
        if let d = dynamic {
            var indices = [UInt32](repeating: 0, count: 3 * range.count)
            let sides = [UInt8](repeating: 7, count: range.count)
            guard !range.isEmpty else { return (indices, sides) }
            let ft = d.faces.table
            let hasParts = d.parts.count > 0
            for i in 0..<range.count {
                let f = range.lowerBound + i
                let t = ft[f >> 8][f & 255]
                guard t.x >= 0 else { continue }
                let at = 3 * i
                let fPart = hasParts ? Int(d.parts[f]) : 0
                if fPart != onlyPart || (!hiding.isEmpty && hiding.contains(groups[f])) {
                    let a = UInt32(t.x)
                    indices[at] = a; indices[at + 1] = a; indices[at + 2] = a
                } else {
                    indices[at] = UInt32(t.x); indices[at + 1] = UInt32(t.y); indices[at + 2] = UInt32(t.z)
                }
            }
            return (indices, sides)
        }
        let layout = topology.layout
        var indices = Array(layout.indices[(3 * range.lowerBound)..<(3 * range.upperBound)])
        let sides = Array(layout.sides[range])
        guard !range.isEmpty else { return (indices, sides) }
        let hasParts = topology.parts.count > 0
        var f = meshFace(ofTriangle: range.lowerBound)
        while f < faceCount, Int(layout.faceTriangles[f]) < range.upperBound {
            let fPart = hasParts ? Int(topology.parts[f]) : 0
            if fPart != onlyPart || (!hiding.isEmpty && hiding.contains(groups[f])) {
                for t in max(range.lowerBound, Int(layout.faceTriangles[f]))..<min(range.upperBound, Int(layout.faceTriangles[f + 1])) {
                    let at = 3 * (t - range.lowerBound)
                    indices[at + 1] = indices[at]
                    indices[at + 2] = indices[at]
                }
            }
            f += 1
        }
        return (indices, sides)
    }

    /// One compacted triangle mesh per distinct material part, ascending by part
    /// number. When the sculpt has only part 0, returns a single entry using
    /// `mesh(tints:hiding:)`.
    public func partMeshes(hiding: Set<Int32> = [], tints: [VertexTint]? = nil) throws -> [(part: Int, mesh: Mesh)] {
        let parts = partIndices
        if parts.count <= 1 {
            let mesh: Mesh
            if dynamic != nil, let tints {
                let all = self.mesh()
                var live = try LiveMesh(all)
                let count = live.vertexCount
                guard tints.count == count else {
                    throw ModelingError("A tinted sculpt takes one tint per vertex: \(count), not \(tints.count)")
                }
                try live.tint([0..<count], with: tints)
                if !hiding.isEmpty {
                    let tris = meshTriangles(0..<live.triangleCount, hiding: hiding)
                    try live.updateTriangles([0..<live.triangleCount], with: tris.indices, polygonEdges: tris.polygonEdges)
                }
                mesh = live.mesh
            } else {
                mesh = try self.mesh(tints: tints, hiding: hiding)
            }
            return [(parts[0], mesh)]
        }
        if let tints {
            let expected = dynamic != nil ? vertexSlotCount : vertexCount
            guard tints.count == expected else {
                throw ModelingError("A tinted sculpt takes one tint per vertex: \(expected), not \(tints.count)")
            }
        }
        let full = mesh()
        let fullVertices = full.vertices
        let fullIndices = full.indices
        let fullSides = full.topology.polygonEdges ?? []
        let triCount = fullIndices.count / 3
        let extras = dynamic == nil ? topology.layout.extras : []
        let baseCount = dynamic == nil ? vertexCount : vertexSlotCount
        var result: [(part: Int, mesh: Mesh)] = []
        result.reserveCapacity(parts.count)
        for p in parts {
            var remap = [Int32](repeating: -1, count: fullVertices.count)
            var outVerts: [Vertex] = []
            var outTints: [VertexTint] = []
            var outIndices: [UInt32] = []
            var outSides: [UInt8] = []
            for t in 0..<triCount {
                let f = meshFace(ofTriangle: t)
                if let d = dynamic, !d.isFaceAlive(f) { continue }
                guard part(f) == p else { continue }
                if !hiding.isEmpty, hiding.contains(groups[f]) { continue }
                let at = 3 * t
                for k in 0..<3 {
                    let orig = Int(fullIndices[at + k])
                    var mapped = remap[orig]
                    if mapped < 0 {
                        mapped = Int32(outVerts.count)
                        remap[orig] = mapped
                        outVerts.append(fullVertices[orig])
                        if let tints {
                            let sv = orig < baseCount ? orig : Int(extras[orig - baseCount])
                            outTints.append(tints[sv])
                        }
                    }
                    outIndices.append(UInt32(mapped))
                }
                outSides.append(t < fullSides.count ? fullSides[t] : 7)
            }
            guard !outIndices.isEmpty else { continue }
            var piece = Mesh(vertices: outVerts, indices: outIndices, strandColumns: 0, polygonEdges: outSides)
            if tints != nil {
                var live = try LiveMesh(piece)
                try live.tint([0..<outVerts.count], with: outTints)
                piece = live.mesh
            }
            result.append((p, piece))
        }
        return result.isEmpty ? [(parts[0], try mesh(tints: tints, hiding: hiding))] : result
    }
}

extension Assets {
    /// Resolve the material records for a sculpt source, if it carries any.
    func capturedMaterials(for source: SculptSource) throws -> (saved: [SculptPartMaterial], live: [(material: Material, name: String?)])? {
        switch source {
        case .model(let modelKey, let partRef):
            guard let model = models[modelKey] else { return nil }
            if let partRef {
                let index = try partRef.resolve(in: model, named: modelKey)
                let entry = model.parts[index]
                return ([SculptPartMaterial.capture(entry, model: modelKey, index: index)], [(entry.material, entry.materialName)])
            }
            let saved = model.parts.enumerated().map { SculptPartMaterial.capture($0.element, model: modelKey, index: $0.offset) }
            let live = model.parts.map { ($0.material, $0.materialName) }
            return (saved, live)
        case .sculpt(let from):
            guard let saved = sculptMaterials[from], let live = sculptPartMaterials[from] else { return nil }
            return (saved, live)
        case .shape(let from):
            if let saved = sculptMaterials[from], let live = sculptPartMaterials[from] { return (saved, live) }
            if let origin = sculptMaterialOrigin(for: from),
               let saved = sculptMaterials[origin], let live = sculptPartMaterials[origin] {
                return (saved, live)
            }
            return nil
        case .mesh, .polygons:
            return nil
        }
    }

    mutating func setSculptMaterials(_ saved: [SculptPartMaterial], live: [(material: Material, name: String?)], for key: String) {
        guard !saved.isEmpty else {
            sculptMaterials[key] = nil
            sculptPartMaterials[key] = nil
            sculptPartMeshes[key] = nil
            shapePartMeshes[key] = nil
            return
        }
        sculptMaterials[key] = saved
        sculptPartMaterials[key] = live
        refreshPartMeshes(for: key)
    }

    mutating func clearSculptMaterials(for key: String) {
        sculptMaterials[key] = nil
        sculptPartMaterials[key] = nil
        sculptPartMeshes[key] = nil
        shapePartMeshes[key] = nil
    }

    mutating func refreshPartMeshes(for key: String) {
        if let sculpt = sculpts[key] {
            if let mats = sculptPartMaterials[key], !mats.isEmpty, sculpt.partIndices.count > 1 {
                sculptPartMeshes[key] = (try? sculpt.partMeshes()) ?? meshes[key].map { [(0, $0)] }
            } else {
                sculptPartMeshes[key] = nil
            }
        } else if shapes[key] != nil {
            if let mats = resolvedPartMaterials(for: key), mats.count > 1,
               let poly = try? shapePolygons(key), poly.parts.contains(where: { $0 != 0 }) {
                shapePartMeshes[key] = try? poly.partMeshes()
            } else {
                shapePartMeshes[key] = nil
            }
        }
    }

    /// Follow `kind == "mesh"` shapes (without `sourcePart`) back to the sculpt or shape carrying materials.
    func sculptMaterialOrigin(for key: String) -> String? {
        if sculptPartMaterials[key] != nil { return key }
        var current = key
        var visited: Set<String> = [current]
        while let recipe = shapes[current], recipe.kind == "mesh", recipe.sourcePart == nil, let next = recipe.source {
            guard visited.insert(next).inserted else { break }
            if sculptPartMaterials[next] != nil { return next }
            current = next
        }
        return nil
    }

    func resolvedPartMaterials(for key: String) -> [(material: Material, name: String?)]? {
        guard let origin = sculptMaterialOrigin(for: key) else { return nil }
        return sculptPartMaterials[origin]
    }

    func resolvedPartMeshes(for key: String) -> [(part: Int, mesh: Mesh)]? {
        if sculpts[key] != nil {
            if let cached = sculptPartMeshes[key] { return cached }
            return meshes[key].map { [(0, $0)] }
        }
        if shapes[key] != nil {
            if let cached = shapePartMeshes[key] { return cached }
            return meshes[key].map { [(0, $0)] }
        }
        return nil
    }

    mutating func restoreSculptMaterials(_ saved: [String: [SculptPartMaterial]]) throws {
        func corrupt(_ reason: String) -> SceneError { .invalidSnapshot(reason: "The saved scene is invalid: \(reason)") }
        for name in saved.keys.sorted() {
            guard sculpts[name] != nil || shapes[name] != nil else {
                throw corrupt("it has sculptMaterials for \(name), which is not among its sculpts or shapes")
            }
            for entry in saved[name]! {
                if let fallback = entry.fallback, !fallback.isValid {
                    throw corrupt("sculptMaterials for \(name) has an invalid fallback material")
                }
            }
        }
        let previousSaved = sculptMaterials
        let previousLive = sculptPartMaterials
        sculptMaterials = saved.filter { !$0.value.isEmpty }
        var live: [String: [(material: Material, name: String?)]] = [:]
        for name in sculptMaterials.keys.sorted() {
            let entries = sculptMaterials[name]!
            if previousSaved[name] == entries, let kept = previousLive[name], kept.count == entries.count {
                // Re-resolve if the referenced model is now loaded (e.g. restored from disk),
                // otherwise keep the live material so embedded textures stay intact.
                live[name] = zip(entries, kept).map { entry, existing in
                    if let m = entry.model, let p = entry.part, let loaded = models[m], loaded.parts.indices.contains(p) {
                        return (loaded.parts[p].material, entry.name ?? loaded.parts[p].materialName)
                    }
                    return existing
                }
            } else {
                live[name] = entries.map { $0.resolved(in: self) }
            }
        }
        sculptPartMaterials = live
        sculptPartMeshes.removeAll(keepingCapacity: true)
        shapePartMeshes.removeAll(keepingCapacity: true)
        for name in sculpts.keys.sorted() where sculptPartMaterials[name] != nil {
            refreshPartMeshes(for: name)
        }
        for name in shapes.keys.sorted() where sculptMaterialOrigin(for: name) != nil {
            refreshPartMeshes(for: name)
        }
    }
}

extension Game {
    /// The resolved material of each face part carried by a sculpt or a shape
    /// sourced from one, in part-index order. Empty when none were inherited.
    public func sculptMaterials(_ name: String) -> [(material: Material, name: String?)] {
        assets.resolvedPartMaterials(for: name) ?? []
    }

    /// A `Model` made from the sculpt's per-part meshes and its carried
    /// materials (or a single default part when it has none). Nil if no sculpt
    /// has that name.
    public func sculptModel(_ name: String) -> Model? {
        guard let sculpt = assets.sculpts[name],
              let pieces = (assets.sculptPartMeshes[name] ?? (try? sculpt.partMeshes())) else { return nil }
        let mats = assets.sculptPartMaterials[name] ?? []
        let parts = pieces.map { piece -> Model.Part in
            let entry: (material: Material, name: String?) = mats.indices.contains(piece.part) ? mats[piece.part] : (Material(), nil)
            return Model.Part(mesh: piece.mesh, material: entry.material, materialName: entry.name)
        }
        return Model(parts: parts)
    }

    /// Parts of a sculpt or shape that carries sculpt materials, for previews and
    /// mesh tools. Nil when the asset carries no sculpt materials.
    package func sculptBackedParts(_ name: String) -> [Model.Part]? {
        guard let mats = assets.resolvedPartMaterials(for: name), !mats.isEmpty,
              let pieces = assets.resolvedPartMeshes(for: name) else { return nil }
        return pieces.map { piece in
            let entry: (material: Material, name: String?) = mats.indices.contains(piece.part) ? mats[piece.part] : (Material(), nil)
            return Model.Part(mesh: piece.mesh, material: entry.material, materialName: entry.name)
        }
    }

    /// Copy carried sculpt materials from one sculpt or shape to another.
    package func copySculptMaterials(from source: String, to target: String) {
        guard let origin = assets.sculptMaterialOrigin(for: source),
              let saved = assets.sculptMaterials[origin],
              let live = assets.sculptPartMaterials[origin],
              assets.sculpts[target] != nil || assets.shapes[target] != nil else { return }
        var updated = assets
        updated.setSculptMaterials(saved, live: live, for: target)
        assets = updated
    }

    /// Attach materials inherited from `source` to an already-registered sculpt.
    package func attachSculptMaterials(from source: SculptSource, to target: String) {
        guard let captured = try? assets.capturedMaterials(for: source),
              assets.sculpts[target] != nil else { return }
        var updated = assets
        updated.setSculptMaterials(captured.saved, live: captured.live, for: target)
        assets = updated
    }
}
