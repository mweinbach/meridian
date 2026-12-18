import Foundation

// MARK: - Scene library integration

extension Assets {
    /// Install a multiresolution sculpt under `key`: stores the hierarchy in `multires`,
    /// its active-level `Sculpt` in `sculpts`, and its drawable `Mesh` in `meshes`.
    mutating func install(_ value: MultiresSculpt, as key: String) throws {
        var kept = value
        let digest = kept.contentKey()
        MultiresShelf.shared.keep(kept, key: digest)
        var active = try kept.sculpt()
        SculptShelf.shared.keep(active, key: active.contentKey())
        multires[key] = kept
        sculpts[key] = active
        meshes[key] = active.mesh()
        if sculptPartMaterials[key] != nil { refreshPartMeshes(for: key) }
    }

    mutating func loadMultires(_ data: Data, as key: String, path: String) throws {
        do { try install(MultiresSculpt(file: data), as: key) }
        catch let error as ModelingError { throw ModelingError("Multires sculpt \(key) (\(path)): \(error)") }
    }
}

extension Game {
    /// Multiresolution sculpts by name. Copies share pages until mutated.
    public var multiresSculpts: [String: MultiresSculpt] { assets.multires }

    public func multires(_ name: String) -> MultiresSculpt? { assets.multires[name] }

    /// Keep multires states findable by scenes restored from memory (matching `Game.keep(sculpts:)`).
    public static func keep(multires: [String: MultiresSculpt]) {
        for var item in multires.values { MultiresShelf.shared.keep(item, key: item.contentKey()) }
    }

    /// Resolve a `SculptSource` into a `PolyMesh` preserving quads, n-gons, UVs and creases.
    package func sculptSourcePolygons(_ source: SculptSource) throws -> PolyMesh {
        switch source {
        case .polygons(let mesh): return mesh
        case .shape(let name):
            guard let recipe = assets.shapes[name] else { throw ModelingError("No shape named \(name)") }
            guard recipe.kind != "hair" else { throw ModelingError("Shape \(name) is hair and has no surface to sculpt") }
            return try shapePolygons(name)
        case .mesh(let name):
            guard assets.grooms[name] == nil, let mesh = assets.meshes[name] else { throw ModelingError("No mesh named \(name)") }
            return try PolyMesh(mesh)
        case .model(let name, let part):
            guard let model = assets.models[name] else { throw ModelingError("No model named \(name)") }
            if let part {
                let index = try part.resolve(in: model, named: name)
                return try PolyMesh(model.parts[index].mesh)
            }
            if model.parts.count == 1 { return try PolyMesh(model.parts[0].mesh) }
            return try Sculpt.build(model.parts.enumerated().map { ($0.element.mesh, $0.offset) }).polyMesh()
        case .sculpt(let name):
            if let m = assets.multires[name] { return m.cage }
            guard let sculpt = assets.sculpts[name] else { throw ModelingError("No sculpt named \(name)") }
            return try sculpt.polyMesh()
        }
    }

    /// Add a multiresolution sculpt from a shape, mesh, model or sculpt, subdivided `levels` times (`0...8`).
    /// Stored in the scene's sculpt library under `path` (ending in `.sculpt`). Nothing changes on failure.
    @discardableResult
    public func createMultires(_ name: String, from source: SculptSource, levels: Int = 0, path: String) throws -> MultiresSculpt {
        let built: MultiresSculpt
        if case .sculpt(let from) = source, let existing = assets.multires[from] {
            var copy = existing
            if levels > copy.maxLevel { try copy.subdivide(levels: levels - copy.maxLevel) }
            built = copy
        } else {
            let cage = try sculptSourcePolygons(source)
            built = try MultiresSculpt(cage: cage, levels: levels)
        }
        let result = try createMultires(name, multires: built, path: path)
        attachSculptMaterials(from: source, to: name)
        return result
    }

    /// Register an already-constructed `MultiresSculpt` in the scene's sculpt library under `name`.
    @discardableResult
    public func createMultires(_ name: String, multires value: MultiresSculpt, path: String) throws -> MultiresSculpt {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 160 else {
            throw ModelingError("A sculpt needs a name of 1...160 characters")
        }
        guard assets.meshes[name] == nil, assets.models[name] == nil, assets.textures[name] == nil, assets.sounds[name] == nil,
              assets.files[name] == nil, assets.shapes[name] == nil, assets.grooms[name] == nil, assets.probes[name] == nil else {
            throw ModelingError("An asset named \(name) already exists")
        }
        if let fault = sculptPathFault(path, for: name) { throw ModelingError(fault) }
        var updated = assets
        try updated.install(value, as: name)
        updated.files[name] = SceneAsset(kind: "sculpt", path: path)
        assets = updated
        return value
    }

    /// Replace a multiresolution sculpt in the scene (or upgrade an existing plain sculpt of the same name).
    /// Rebuilds dependent shapes, bindings, colliders and deformables atomically.
    public func setMultires(_ value: MultiresSculpt, named name: String) throws {
        guard let oldSculpt = assets.sculpts[name] else { throw ModelingError("No sculpt named \(name)") }
        var next = value
        if var oldM = assets.multires[name], next.contentKey() == oldM.contentKey() {
            assets.multires[name] = next
            return
        }
        var updated = assets
        try updated.install(next, as: name)
        let newSculpt = updated.sculpts[name]!
        if oldSculpt.topology !== newSculpt.topology, let notes = updated.sculptNotes[name] {
            updated.sculptNotes[name] = notes.moved(from: oldSculpt, to: newSculpt)
        }
        try updated.rebuildDependants(of: name)
        try updated.prepareVibrations(in: entities, materials: physicalMaterials)
        let rebuilt = [name] + ShapeDependencies.dependants(of: name, in: updated.shapes)
        for id in entities.keys.sorted() where rebuilt.contains(entities[id]!.mesh) {
            try validateCollider(entities[id]!, in: entities, assets: updated)
        }
        try validateDeformables(using: rebuilt, assets: updated)
        try installShapes(updated, changed: name)
        for key in rebuilt {
            invalidateDeformations(using: key)
            refreshColliders(using: key)
        }
        assets.renderMeshes.removeAll(keepingCapacity: true)
    }

    /// Mutate a multiresolution sculpt in place. Nothing changes if `body` throws.
    @discardableResult
    public func editMultires<Result>(_ name: String, _ body: (inout MultiresSculpt) throws -> Result) throws -> Result {
        guard var item = assets.multires[name] else {
            throw ModelingError(assets.sculpts[name] != nil
                ? "Sculpt \(name) is a plain sculpt, not multiresolution"
                : "No multires sculpt named \(name)")
        }
        let result = try body(&item)
        try setMultires(item, named: name)
        return result
    }

    /// Content key of a sculpt's file on disk (`MRDNMRES` for multires, `MRDNSCLP` for plain sculpt).
    package func sculptFileKey(_ name: String) -> String? {
        if var m = assets.multires[name] { return m.contentKey() }
        if var s = assets.sculpts[name] { return s.savedFileKey() }
        return nil
    }

    /// Encoded file bytes of a sculpt (`MRDNMRES` for multires, `MRDNSCLP` for plain sculpt).
    package func sculptFileData(_ name: String) -> Data? {
        if var m = assets.multires[name] { return m.encodeFile() }
        if var s = assets.sculpts[name] { return s.encodeFile() }
        return nil
    }

    /// Encoded file byte count without allocating the buffer.
    package func sculptFileByteCount(_ name: String) -> Int? {
        if let m = assets.multires[name] { return m.fileByteCount }
        if let s = assets.sculpts[name] { return s.fileByteCount }
        return nil
    }

    /// The content key read from a 48-byte header of either a plain `.sculpt` or a multires `.sculpt`.
    static func anySculptFileKey(_ header: Data) -> String? {
        MultiresSculpt.fileKey(header) ?? Sculpt.fileKey(header)
    }

    /// Resolve a shape's render-level mesh when `forRender` is true and the shape carries a `multires`
    /// entry with a distinct `renderLevel`.
    func shapeMesh(for key: String, forRender: Bool) -> Mesh? {
        if forRender, let recipe = assets.shapes[key], recipe.hasDistinctMultiresRenderLevel {
            if let cached = assets.renderMeshes[key] { return cached }
            if var inputs = try? assets.shapeInputs(recipe) {
                inputs.forRender = true
                if let built = try? recipe.buildWithMultires(start: assets.shapeStart(recipe), inputs: inputs) {
                    assets.renderMeshes[key] = built
                    return built
                }
            }
        }
        return assets.meshes[key]
    }
}

// MARK: - Shape stack entry ("multires")

extension PolyModifierFields {
    static let multiresAccepted: [String: Set<CodingKeys>] = [
        "multires": [.sculpt, .level, .renderLevel],
    ]
}

extension PolyEdit {
    static let multiresParameters: [String: [String: String]] = [
        "multires": [
            "sculpt": "name of a multires sculpt asset holding the displacements for this cage",
            "level": "subdivision level drawn in the viewport (0...\(MultiresSculpt.maximumLevel), default the sculpt's active level)",
            "renderLevel": "subdivision level drawn for final renders (0...\(MultiresSculpt.maximumLevel), default level)",
        ],
    ]

    func validateMultires() throws {
        guard let name = modifier.sculpt, !name.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ModelingError("multires needs a sculpt asset name")
        }
        if let l = modifier.level, !(0...MultiresSculpt.maximumLevel).contains(l) {
            throw ModelingError("multires level must be 0...\(MultiresSculpt.maximumLevel), not \(l)")
        }
        if let r = modifier.renderLevel, !(0...MultiresSculpt.maximumLevel).contains(r) {
            throw ModelingError("multires renderLevel must be 0...\(MultiresSculpt.maximumLevel), not \(r)")
        }
    }

    func resolvedMultiresLevel(for multires: MultiresSculpt, forRender: Bool) -> Int {
        forRender ? (modifier.renderLevel ?? modifier.level ?? multires.activeLevel)
                  : (modifier.level ?? multires.activeLevel)
    }
}

extension PolyMesh {
    func applyingMultires(_ edit: PolyEdit, inputs: PolyModifierInputs) throws -> PolyMesh {
        let name = edit.modifier.sculpt ?? ""
        guard var multires = inputs.multires[name] else {
            throw ModelingError("Multires sculpt \(name) is not resolved; build the shape through Game, or pass it in PolyModifierInputs")
        }
        let target = edit.resolvedMultiresLevel(for: multires, forRender: inputs.forRender)
        guard (0...multires.maxLevel).contains(target) else {
            throw ModelingError("multires level \(target) exceeds the \(multires.maxLevel) levels of \(name)")
        }
        try multires.setCage(self)
        return try multires.polyMesh(at: target)
    }
}

extension ShapeRecipe {
    /// Whether the recipe has an enabled `multires` entry whose `renderLevel` can differ from `level`.
    var hasDistinctMultiresRenderLevel: Bool {
        (edits ?? []).contains { edit in
            !edit.disabled && edit.kind == "multires" && edit.modifier.renderLevel != nil
                && edit.modifier.renderLevel != edit.modifier.level
        }
    }

    /// Build a render `Mesh`, bypassing `PolyMesh.maximumTriangles` when the last enabled edit is `multires`.
    func buildWithMultires(start: ShapeStart?, inputs: PolyModifierInputs) throws -> Mesh {
        if let stack = edits, let lastIndex = stack.lastIndex(where: { !$0.disabled }), stack[lastIndex].kind == "multires" {
            for i in (lastIndex + 1)..<stack.count {
                do { try stack[i].validate() } catch { throw ModelingError("Edit \(i) (\(stack[i].kind)): \(error)") }
            }
            let edit = stack[lastIndex]
            do { try edit.validate() } catch { throw ModelingError("Edit \(lastIndex) (multires): \(error)") }
            let name = edit.modifier.sculpt ?? ""
            guard var multires = inputs.multires[name] else {
                throw ModelingError("Edit \(lastIndex) (multires): no multires sculpt named \(name)")
            }
            let target = edit.resolvedMultiresLevel(for: multires, forRender: inputs.forRender)
            guard (0...multires.maxLevel).contains(target) else {
                throw ModelingError("Edit \(lastIndex) (multires): level \(target) exceeds the \(multires.maxLevel) levels of \(name)")
            }
            let cage = try polygons(start: start, inputs: inputs, upTo: lastIndex)
            do {
                try multires.setCage(cage)
                return try multires.mesh(at: target)
            } catch {
                throw ModelingError("Edit \(lastIndex) (multires): \(error)")
            }
        }
        return try build(start: start, inputs: inputs)
    }
}

// MARK: - Post-skinning multires evaluation

/// Multiresolution modifier placed after skinning on a bound shape.
/// Skinning runs on the lightweight cage first, then `BoundMultires` subdivides and
/// applies tangent-space displacements onto the posed cage.
final class BoundMultires: @unchecked Sendable {
    let sculpt: String
    let viewportLevel: Int?
    let renderLevel: Int?
    let multiresKey: String

    private let lock = NSLock()
    private var cachedPose: (digest: StackDigest, level: Int, mesh: Mesh)?
    private var cachedNormalMaps: [Int: Texture2D] = [:]

    init(sculpt: String, viewportLevel: Int?, renderLevel: Int?, multiresKey: String) {
        self.sculpt = sculpt
        self.viewportLevel = viewportLevel
        self.renderLevel = renderLevel
        self.multiresKey = multiresKey
    }

    func posedMesh(cagePositions: [V3], multires: MultiresSculpt, level: Int) throws -> Mesh {
        var d = StackDigest()
        d.mix(cagePositions.count)
        for p in cagePositions { d.mix(p) }
        lock.lock()
        if let hit = cachedPose, hit.digest == d && hit.level == level {
            lock.unlock()
            return hit.mesh
        }
        lock.unlock()

        var copy = multires
        try copy.setCagePositions(cagePositions)
        let mesh = try copy.mesh(at: level)

        lock.lock()
        cachedPose = (d, level, mesh)
        lock.unlock()
        return mesh
    }

    /// Lazily bake a tangent-space normal map from `renderLevel` onto `lowLevel` when
    /// interactive viewport drawing clamps geometry below `MultiresSculpt.skinnedGeometryLimit`.
    func fallbackNormalMap(for multires: MultiresSculpt, from highLevel: Int, to lowLevel: Int) -> Texture2D? {
        guard lowLevel < highLevel, multires.cage.uvs.contains(where: { $0 != .zero }) else { return nil }
        lock.lock()
        if let hit = cachedNormalMaps[lowLevel] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let options = DetailBakeOptions(maps: [.normal], width: 1024, height: 1024, samples: 1, margin: 4)
        guard let result = try? multires.bakeMaps(from: highLevel, to: lowLevel, options: options),
              let texture = try? result.texture(.normal) else { return nil }
        lock.lock()
        cachedNormalMaps[lowLevel] = texture
        lock.unlock()
        return texture
    }
}

extension Game {
    /// Apply post-skinning multiresolution subdivision and displacement to a bound model's posed parts.
    func applyingBoundMultires(_ parts: [Model.Part], modelKey: String, forRender: Bool) -> [Model.Part] {
        guard let bound = assets.rigging.built[modelKey], let mr = bound.multires,
              let multires = assets.multires[mr.sculpt], let first = parts.first else { return parts }
        let mapping = bound.multiresShown.isEmpty ? bound.shown : bound.multiresShown
        var posed = bound.multiresShown.isEmpty ? bound.cage.positions : multires.cage.positions
        let verts = first.mesh.vertices
        guard mapping.count == multires.cage.vertexCount else { return parts }
        for (cv, rv) in mapping.enumerated() where rv >= 0 && rv < verts.count {
            posed[cv] = verts[rv].position
        }
        let wanted = min(multires.maxLevel, forRender
                         ? (mr.renderLevel ?? mr.viewportLevel ?? multires.activeLevel)
                         : (mr.viewportLevel ?? multires.activeLevel))
        var target = wanted
        if !forRender {
            while target > 0, ((try? multires.vertexCount(at: target)) ?? 0) > MultiresSculpt.skinnedGeometryLimit {
                target -= 1
            }
        }
        guard let mesh = try? mr.posedMesh(cagePositions: posed, multires: multires, level: target) else { return parts }
        var material = first.material
        if !forRender, target < wanted, material.normalMap == nil {
            let high = min(multires.maxLevel, mr.renderLevel ?? wanted)
            if let normal = mr.fallbackNormalMap(for: multires, from: high, to: target) {
                material.normalMap = normal
            }
        }
        var updated = parts
        updated[0] = Model.Part(mesh: mesh, material: material, materialName: first.materialName)
        return updated
    }
}
