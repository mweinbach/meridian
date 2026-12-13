import Foundation

extension Game {
    /// Authored skeletons by name.
    public var skeletons: [String: Skeleton] { assets.rigging.skeletons }
    /// Shapes bound to skeletons, by the name of the model each one builds.
    public var bindings: [String: SkinBinding] { assets.rigging.bindings }

    /// The cage a binding's weights and shape keys index.
    public func bindingCage(_ key: String) throws -> PolyMesh {
        guard let built = assets.rigging.built[key] else { throw ModelingError("No binding named \(key)") }
        return built.cage
    }

    /// The cage a binding of `shape` would index: its polygons before the
    /// subdivision entries that end its stack.
    public func cage(ofShape shape: String) throws -> PolyMesh { try assets.cage(of: shape).cage }

    /// Publish assets in which the bound models `names` were rebuilt. Every
    /// entity, sequence and route that uses one is checked first; on a
    /// failure nothing changes. Their clips were checked when they were built.
    func installBound(_ updated: Assets, models names: [String]) throws {
        let saved = assets
        do {
            for name in names { try installModel(updated, as: name) }
            if names.isEmpty { assets = updated }
        } catch {
            assets = saved
            throw error
        }
    }

    /// Publish assets after shape `key` and the shapes that read it were rebuilt.
    func installShapes(_ updated: Assets, changed key: String) throws {
        let shapes = [key] + ShapeDependencies.dependants(of: key, in: updated.shapes)
        try installBound(updated, models: shapes.flatMap(updated.bindings(of:)))
    }

    /// Add, replace or remove (nil) a skeleton. Bindings that use it are
    /// rebuilt with the new rest pose: the surface stays where it is and
    /// follows the moved joints from then on. Removing one in use fails.
    public func setSkeleton(_ skeleton: Skeleton?, named key: String) throws {
        try setSkeleton(skeleton, named: key) { _, _ in [:] }
    }

    /// Replace a skeleton and adjust what depends on it in the same step.
    /// `adjusting` sees the bindings that use the skeleton and may take pose
    /// clips out of the library; the clips it returns are put back once the
    /// models are rebuilt, so a clip and its model change together.
    func setSkeleton(_ skeleton: Skeleton?, named key: String,
                     adjusting: (inout Assets, [String]) throws -> [String: PoseClip]) throws {
        var updated = assets
        let users = updated.rigging.bindings.keys.filter { updated.rigging.bindings[$0]!.skeleton == key }.sorted()
        if let skeleton {
            guard !key.isEmpty, key.count <= 160 else { throw ModelingError("A skeleton needs a name of at most 160 characters") }
            guard updated.rigging.skeletons.count < SkinBinding.maximumCount || updated.rigging.skeletons[key] != nil else {
                throw ModelingError("At most \(SkinBinding.maximumCount) skeletons")
            }
            updated.rigging.skeletons[key] = try skeleton.validated()
        } else {
            guard updated.rigging.skeletons[key] != nil else { throw ModelingError("No skeleton named \(key)") }
            guard users.isEmpty else { throw ModelingError("Skeleton \(key) is still used by bindings \(users.joined(separator: ", "))") }
            updated.rigging.skeletons[key] = nil
        }
        let clips = try adjusting(&updated, users)
        for name in users { try updated.bind(updated.rigging.bindings[name]!, as: name) }
        for name in clips.keys.sorted() {
            try clips[name]!.validate(name: name, model: updated.models[clips[name]!.model])
            updated.poseClips[name] = clips[name]
        }
        try installBound(updated, models: users)
    }

    /// Add, replace or remove (nil) a binding. Removing one that entities
    /// draw or clips animate fails and names them.
    public func setBinding(_ binding: SkinBinding?, named key: String) throws {
        var updated = assets
        guard let binding else {
            guard updated.rigging.bindings[key] != nil else { throw ModelingError("No binding named \(key)") }
            let users = entities.values.filter { $0.mesh == key || $0.retarget?.source == key }.map(\.id).sorted()
            let clips = updated.poseClips.keys.filter { updated.poseClips[$0]!.model == key }.sorted()
            guard users.isEmpty, clips.isEmpty else {
                throw ModelingError("Binding \(key) is still used by "
                    + [users.isEmpty ? nil : "entities " + users.joined(separator: ", "),
                       clips.isEmpty ? nil : "clips " + clips.joined(separator: ", ")].compactMap { $0 }.joined(separator: " and "))
            }
            updated.unbind(key)
            assets = updated
            return
        }
        try updated.bind(binding, as: key)
        try installBound(updated, models: [key])
    }

    /// The skeleton of a skinned model's rig, rest pose only, so an imported
    /// rig can be edited and bound to a modelled shape.
    public func skeleton(ofModel key: String) throws -> Skeleton {
        guard let scene = assets.models[key]?.scene else { throw ModelingError("Model \(key) has no skin") }
        return try Skeleton(scene)
    }

    /// The glTF bytes of a bound shape's model, as an exporter's source file.
    func boundSource(_ key: String) -> Data? { assets.rigging.built[key]?.data }
}

extension Game {
    /// Bind `shape` to `skeleton` as model `key` with automatic weights. A
    /// binding already under `key` keeps its shape keys and skinning mode when
    /// it skins the same shape; its weights are replaced.
    @discardableResult
    public func bind(shape: String, to skeleton: String, as key: String, weights auto: AutoWeights = AutoWeights(),
                     skinning: SkinBinding.Skinning? = nil) throws -> AutoWeights.Report {
        guard let rig = assets.rigging.skeletons[skeleton] else { throw ModelingError("No skeleton named \(skeleton)") }
        let cage = try assets.cage(of: shape).cage
        let (table, report) = try auto.weights(cage: cage, skeleton: rig)
        var binding = assets.rigging.bindings[key].flatMap { $0.shape == shape ? $0 : nil }
            ?? SkinBinding(shape: shape, skeleton: skeleton, vertices: cage.vertexCount)
        binding.skeleton = skeleton
        binding.vertices = cage.vertexCount
        binding.weights = table.groups
        if let skinning { binding.skinning = skinning == .linear ? nil : skinning }
        try setBinding(binding, named: key)
        return report
    }
}
