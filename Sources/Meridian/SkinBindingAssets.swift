import Foundation

/// A binding as last built: the inputs it was built from, the cage its
/// weights index and the glTF bytes of its model.
struct BoundShape {
    let binding: SkinBinding
    let skeleton: Skeleton
    let cage: PolyMesh
    let trailing: [PolyEdit]
    let smoothing: Float
    let data: Data
    /// A render vertex of the built model for each cage vertex, or -1 for a
    /// vertex no face uses.
    let shown: [Int]
    let multires: BoundMultires?
    /// When `subdivide` precedes `multires`, a render vertex for each subdivided cage vertex.
    let multiresShown: [Int]
}

/// Authored skeletons and shape bindings. `built` is derived, never saved.
struct Rigging {
    var skeletons: [String: Skeleton] = [:]
    var bindings: [String: SkinBinding] = [:]
    var built: [String: BoundShape] = [:]
}

extension Assets {
    /// A shape's cage, the subdivision entries after it and its smoothing angle.
    func cage(of shape: String) throws -> (cage: PolyMesh, trailing: [PolyEdit], smoothing: Float) {
        guard let recipe = shapes[shape] else { throw ModelingError("No shape named \(shape)") }
        let count = recipe.cageEditCount
        return (try shapePolygons(shape, upTo: count), Array((recipe.edits ?? []).dropFirst(count)), recipe.smoothing ?? .pi / 6)
    }

    /// Build a binding's model under `key`. With `transferring`, a binding
    /// whose cage changed topology since it was last built is re-indexed
    /// from the old cage first; otherwise a mismatch is an error.
    mutating func bind(_ proposed: SkinBinding, as key: String, transferring: Bool = false) throws {
        guard !key.isEmpty, meshes[key] == nil, shapes[key] == nil, files[key] == nil, textures[key] == nil,
              sounds[key] == nil, grooms[key] == nil, probes[key] == nil,
              models[key] == nil || rigging.built[key] != nil else {
            throw ModelingError("An asset named \(key) already exists")
        }
        guard rigging.bindings.count < SkinBinding.maximumCount || rigging.bindings[key] != nil else {
            throw ModelingError("At most \(SkinBinding.maximumCount) bindings")
        }
        guard let skeleton = rigging.skeletons[proposed.skeleton] else { throw ModelingError("No skeleton named \(proposed.skeleton)") }
        let (cage, trailing, smoothing) = try cage(of: proposed.shape)
        var binding = proposed
        if transferring, let old = rigging.built[key]?.cage, old.faceStart != cage.faceStart || old.corners != cage.corners {
            binding = binding.transferred(from: old, to: cage, skeleton: skeleton)
        }
        try binding.validate(name: key, skeleton: skeleton, cage: cage)
        rigging.bindings[key] = binding
        var skinTrailing = trailing
        var boundMultires: BoundMultires?
        if let lastIndex = trailing.lastIndex(where: { !$0.disabled }), trailing[lastIndex].kind == "multires" {
            let edit = trailing[lastIndex]
            try edit.validate()
            let name = edit.modifier.sculpt ?? ""
            guard let mr = multires[name] else { throw ModelingError("Binding \(key): no multires sculpt named \(name)") }
            skinTrailing.removeSubrange(lastIndex...)
            boundMultires = BoundMultires(sculpt: name, viewportLevel: edit.modifier.level,
                                          renderLevel: edit.modifier.renderLevel, multiresKey: mr.key)
        }
        skinTrailing.removeAll { $0.kind == "multires" && $0.disabled }
        if skinTrailing.contains(where: { $0.kind == "multires" }) {
            throw ModelingError("Binding \(key): multires must be the last enabled edit on a bound shape")
        }
        if let built = rigging.built[key], built.binding == binding, built.skeleton == skeleton, built.cage == cage,
           built.trailing == trailing, built.smoothing == smoothing,
           built.multires?.sculpt == boundMultires?.sculpt,
           built.multires?.multiresKey == boundMultires?.multiresKey,
           built.multires?.viewportLevel == boundMultires?.viewportLevel,
           built.multires?.renderLevel == boundMultires?.renderLevel,
           models[key] != nil { return }
        let surface = try SkinnedSurface(binding, cage: cage, trailing: skinTrailing, smoothing: smoothing, skeleton: skeleton)
        let data = try SkinnedGLB.data(surface, skeleton: skeleton, name: key, skinning: binding.skinning ?? .linear)
        let model = try Model(data: data, baseURL: URL(fileURLWithPath: "/"))
        // A model must fit its authored clips before it is published:
        // attaching drops a clip that does not fit and then never settles.
        for name in poseClips.keys.sorted() where poseClips[name]!.model == key {
            try poseClips[name]!.validate(name: name, model: model)
        }
        models[key] = model
        var shown = [Int](repeating: -1, count: cage.vertexCount)
        // Subdivision keeps the cage vertices first, so a surface index below the cage count is that vertex.
        for (r, s) in surface.source.enumerated().reversed() where s < shown.count { shown[s] = r }
        var multiresShown: [Int] = []
        if boundMultires != nil, !skinTrailing.isEmpty {
            multiresShown = [Int](repeating: -1, count: surface.surface.vertexCount)
            for (r, s) in surface.source.enumerated().reversed() where s >= 0 && s < multiresShown.count { multiresShown[s] = r }
        }
        rigging.built[key] = BoundShape(binding: binding, skeleton: skeleton, cage: cage, trailing: trailing,
                                        smoothing: smoothing, data: data, shown: shown,
                                        multires: boundMultires, multiresShown: multiresShown)
    }

    mutating func unbind(_ key: String) {
        rigging.bindings[key] = nil
        guard rigging.built.removeValue(forKey: key) != nil else { return }
        models[key] = nil
    }

    /// Bindings that skin `shape`, in name order.
    func bindings(of shape: String) -> [String] {
        rigging.bindings.keys.filter { rigging.bindings[$0]!.shape == shape }.sorted()
    }

    /// Rebuild the bindings of shapes that were just rebuilt.
    mutating func rebind(shapes changed: [String]) throws {
        for shape in changed {
            for key in bindings(of: shape) {
                do { try bind(rigging.bindings[key]!, as: key, transferring: true) }
                catch { throw ModelingError("Binding \(key) of shape \(shape) no longer builds: \(error)") }
            }
        }
    }

    /// Replace every skeleton and binding, as when loading a scene. With
    /// `keeping`, an unchanged library over unchanged shapes is left alone.
    mutating func installRigging(skeletons: [String: Skeleton], bindings: [String: SkinBinding], keeping: Bool) throws {
        if keeping, rigging.skeletons == skeletons, rigging.bindings == bindings { return }
        guard skeletons.count <= SkinBinding.maximumCount, bindings.count <= SkinBinding.maximumCount else {
            throw ModelingError("At most \(SkinBinding.maximumCount) skeletons and bindings")
        }
        // Clips of the outgoing scene must not veto the incoming bindings;
        // the caller installs the new scene's clips next.
        for name in poseClips.keys.sorted() where rigging.built[poseClips[name]!.model] != nil || bindings[poseClips[name]!.model] != nil {
            poseClips[name] = nil
        }
        for key in rigging.built.keys.sorted() where bindings[key] == nil { unbind(key) }
        // Rebuilt below; a binding that was not built again must not linger.
        rigging.bindings = [:]
        rigging.skeletons = [:]
        for name in skeletons.keys.sorted() {
            guard !name.isEmpty, try skeletons[name]!.validated() == skeletons[name]! else {
                throw ModelingError("Skeleton \(name) must list parents before children")
            }
            rigging.skeletons[name] = skeletons[name]
        }
        for key in bindings.keys.sorted() { try bind(bindings[key]!, as: key) }
    }
}
