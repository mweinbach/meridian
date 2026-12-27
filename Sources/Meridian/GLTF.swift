import Foundation

/// A model-space collection of triangle meshes with their own PBR materials.
public struct Model: Sendable {
    public struct Part: Sendable {
        public let mesh: Mesh
        public let material: Material
        public let materialName: String?
        /// glTF node name that produced this part, when imported from a glTF/GLB model.
        public let nodeName: String?

        public init(mesh: Mesh, material: Material, materialName: String? = nil, nodeName: String? = nil) {
            self.mesh = mesh
            self.material = material
            self.materialName = materialName
            self.nodeName = nodeName
        }
    }

    public let parts: [Part]
    let control: ControlPose?
    let scene: GLTFScene?
    // Static parts are baked into model space. Keep just the source node
    // frames and part ranges for hierarchy export, not a second vertex set.
    var staticNodes: [StaticNode] = []
    struct StaticNode: Sendable {
        let id, parent: Int
        let name: String?
        let local: GLTFPose
        let parts: Range<Int>
    }
    package var hasAnimationData: Bool { scene != nil || alembic != nil }
    var alembic: AlembicCache?
    public var animations: [String] { scene?.clips.map(\.name) ?? ((alembic?.duration ?? 0) > 0 ? [AlembicCache.clip] : []) }
    /// Indices into `parts` that have a joint skin and can drive attachments.
    public var skinnedPartIndices: [Int] { scene?.skinnedPartIndices ?? [] }

    public init(parts: [Part]) {
        self.parts = Self.preparingDetail(parts)
        control = nil
        scene = nil
    }

    init(editing source: Model, changes: [Int: ModelPartChange]) throws {
        staticNodes = source.staticNodes
        var edited = source.parts, updated = source.scene
        for index in changes.keys.sorted() {
            let part = source.parts[index], change = changes[index]!
            try updated?.replacePart(index, with: change)
            edited[index] = Part(mesh: change.mesh, material: part.material,
                                 materialName: part.materialName, nodeName: part.nodeName)
        }
        scene = updated
        parts = edited
        control = updated.flatMap { ControlPose(edited, refinements: $0.refinements) }
    }

    /// Decode a glTF 2.0 JSON or binary container. `baseURL` is the trusted
    /// directory for external resources. PNG works everywhere; JPEG needs ImageIO.
    /// The default scene is baked into right-handed, Y-up model coordinates.
    ///
    /// Maps with different UV sets or transforms are baked into a shared
    /// layout using each map's own repeat coordinates. Tangent frames are
    /// reconstructed from the surface. Vertex colors are not used. BLEND uses a 50% cutout.
    /// MASK materials retain their specified alpha test.
    /// Skins opt in to dual-quaternion blending with
    /// `extras.meridianSkinning = "dualQuaternion"`. The default is linear
    /// blending, also used for any pose whose palette includes scale or shear.
    public init(data: Data, baseURL: URL) throws {
        if data.starts(with: "Ogawa".utf8) {
            let cache = try AlembicCache(data)
            parts = cache.sample(0, loop: false)
            scene = nil
            control = nil
            alembic = cache
            return
        }
        let loaded = try GLTFScene(GLTFSource(data, root: baseURL))
        let baked = try loaded.bake()
        let isStatic = loaded.clips.isEmpty && loaded.rig == nil && loaded.poses.allSatisfy { $0.weights.isEmpty }
        parts = isStatic ? Self.preparingDetail(baked) : baked
        control = isStatic ? nil : ControlPose(baked, refinements: loaded.refinements)
        scene = isStatic ? nil : loaded
        if isStatic { staticNodes = loaded.staticNodes }
    }

    /// Sample a looping clip in seconds. Unknown clips and non-finite sample
    /// times return the rest pose. Static parts retain their original meshes.
    public func parts(animation: String, time: Float) -> [Part] {
        if let alembic, time.isFinite, animation == AlembicCache.clip { return alembic.sample(time, loop: true) }
        guard time.isFinite, let scene, let clip = scene.clips.first(where: { $0.name == animation })
        else { return parts }
        // A degenerate interpolated quaternion or overflow in an animated
        // transform must not send NaN positions to the rasterizer.
        return (try? scene.bake(clip: clip, time: time, rest: parts)) ?? parts
    }
}

struct GLTFScene: Sendable {
    private struct Instance: Sendable {
        let node: Int
        var primitives: [GLTFPrimitive]
        let skin: Int?
    }
    var clips: [GLTFClip]
    /// glTF node names, for morph curves on mesh nodes that are not joints.
    let nodeNames: [String?]
    /// Morph target names of each node's mesh, empty where the file names none.
    let morphNames: [[String]]
    /// Rotation limits the joints carry themselves; constraints apply them
    /// to every joint they do not limit explicitly.
    let jointLimits: [JointLimit]
    private var instances: [Instance]
    private let skins: [Int: GLTFSkin]
    private let dualAtRest: Set<Int>
    private let poseWorkerLimit: Int
    let poses: [GLTFPose]
    let rig: GLTFRig?
    private let order, parent: [Int]

    fileprivate var refinements: [RigRefinement?] {
        instances.flatMap { instance in
            instance.primitives.map { instance.skin == nil ? nil : $0.refinement }
        }
    }

    fileprivate var skinnedPartIndices: [Int] {
        var indices: [Int] = [], start = 0
        for instance in instances {
            let end = start + instance.primitives.count
            if instance.skin != nil { indices.append(contentsOf: start..<end) }
            start = end
        }
        return indices
    }

    init(_ source: GLTFSource) throws {
        let document = source.document
        let nodes = document.nodes ?? []
        let meshes = document.meshes ?? []
        var parents = Array(repeating: -1, count: nodes.count)
        for (i, node) in nodes.enumerated() {
            for j in node.children ?? [] {
                guard nodes.indices.contains(j), parents[j] == -1 else { throw GLTFError("Invalid or shared child node") }
                parents[j] = i
            }
        }
        // Walk iteratively: deep authored hierarchies need not consume the stack.
        let roots = nodes.indices.filter { parents[$0] == -1 }
        func traverse(_ roots: [Int]) -> [Int] {
            var stack = Array(roots.reversed()), result: [Int] = []
            while let id = stack.popLast() {
                result.append(id)
                if let children = nodes[id].children { stack.append(contentsOf: children.reversed()) }
            }
            return result
        }
        let all = traverse(roots)
        guard all.count == nodes.count else { throw GLTFError("Cycle in node hierarchy") }
        let active: [Int]
        if let scenes = document.scenes {
            let scene = try scenes.gltf(document.scene ?? 0, "scene")
            let selected = scene.nodes ?? []
            guard Set(selected).count == selected.count,
                  selected.allSatisfy({ nodes.indices.contains($0) && parents[$0] == -1 })
            else { throw GLTFError("Invalid scene root") }
            active = selected == roots ? all : traverse(selected)
        } else {
            guard document.scene == nil else { throw GLTFError("Missing scenes") }
            active = all
        }
        order = active
        parent = parents
        nodeNames = nodes.map(\.name)
        let base = try nodes.map { node in
            let mesh = try node.mesh.map { try meshes.gltf($0, "mesh") }
            return try GLTFPose(node, mesh: mesh)
        }
        poses = base
        jointLimits = nodes.compactMap { node in
            guard let name = node.name, let limit = node.extras?.limit else { return nil }
            let own = JointLimit(joint: name, min: limit.min, max: limit.max)
            return own.isValid ? own : nil
        }
        morphNames = nodes.indices.map { i in
            let names = nodes[i].mesh.flatMap { meshes[$0].extras?.targetNames } ?? []
            return names.count == base[i].weights.count ? names : []
        }

        let materials = GLTFMaterials(source)
        var cache: [Int: [GLTFPrimitive]] = [:]
        var skinCache: [Int: GLTFSkin] = [:]
        let activeSet = Set(active)
        var instances: [Instance] = []
        let vertexBudget = 8_388_608
        var remainingVertices = vertexBudget, remainingIndices = 25_165_824
        for i in active {
            guard let index = nodes[i].mesh else {
                guard nodes[i].skin == nil else { throw GLTFError("Skin on node without mesh") }
                continue
            }
            let primitives: [GLTFPrimitive]
            if let cached = cache[index] {
                primitives = cached
            } else {
                primitives = try meshes[index].primitives.map {
                    try GLTFPrimitive($0, morphCount: base[i].weights.count, source: source, materials: materials)
                }
                guard !primitives.isEmpty else { throw GLTFError("Empty mesh") }
                cache[index] = primitives
            }
            var skin: GLTFSkin?
            if let index = nodes[i].skin {
                if let cached = skinCache[index] {
                    skin = cached
                } else {
                    let record = try (document.skins ?? []).gltf(index, "skin")
                    skin = try GLTFSkin(record, active: activeSet, source: source)
                    skinCache[index] = skin
                }
            }
            for p in primitives {
                remainingVertices -= p.vertexCount
                remainingIndices -= p.indexCount
                guard remainingVertices >= 0, remainingIndices >= 0 else { throw GLTFError("Scene exceeds geometry limits") }
                try p.validate(skin: skin)
            }
            instances.append(Instance(node: i, primitives: primitives, skin: nodes[i].skin))
        }
        guard !instances.isEmpty else { throw GLTFError("No meshes in the selected scene") }
        self.instances = instances
        poseWorkerLimit = GLTFPoseJob.workerLimit(vertices: vertexBudget - remainingVertices,
                                                  processors: ProcessInfo.processInfo.activeProcessorCount)
        skins = skinCache
        rig = skinCache.isEmpty ? nil : GLTFRig(nodes: nodes, order: active, parent: parents, poses: base,
                                                joints: Set(skinCache.values.lazy.flatMap(\.joints)))
        if let rig, skinCache.values.contains(where: \.dualQuaternion) {
            var bind = Array(repeating: GLTFAffine.identity, count: nodes.count)
            for link in rig.links { bind[link.node] = link.world }
            dualAtRest = Set(skinCache.compactMap { id, skin in
                skin.dualQuaternion && skin.palette(bind).rigid != nil ? id : nil
            })
        } else {
            dualAtRest = []
        }
        var used = Set<String>()
        clips = try (document.animations ?? []).enumerated().map { i, animation in
            let original = animation.name ?? ""
            let stem = original.isEmpty ? "Animation \(i + 1)" : original
            var name = stem, suffix = 2
            while !used.insert(name).inserted {
                name = "\(stem) \(suffix)"
                suffix += 1
            }
            return try GLTFClip(animation, name: name, poses: base, source: source)
        }
    }

    func bake(clip: GLTFClip? = nil, time: Float = 0, rest: [Model.Part] = []) throws -> [Model.Part] {
        var local = poses
        try clip?.apply(time: time, to: &local)
        return try bake(local: local, rest: rest)
    }

    private func transforms(_ local: [GLTFPose], trackMotion: Bool) -> (world: [GLTFAffine], moved: [Bool]) {
        var world = Array(repeating: GLTFAffine.identity, count: local.count)
        var moved = Array(repeating: false, count: trackMotion ? local.count : 0)
        for i in order {
            let p = parent[i], transform = local[i].transform
            world[i] = p == -1 ? transform : world[p].applied(to: transform)
            if trackMotion { moved[i] = (p != -1 && moved[p]) || transform != poses[i].transform }
        }
        return (world, moved)
    }

    /// Sample attachment points in the same part and vertex order as a full
    /// bake, without deforming or allocating a whole mesh for a simulation tick.
    func samplePositions(part: Int, indices: [Int], local: [GLTFPose]) throws -> [V3] {
        guard part >= 0, local.count == poses.count else { throw GLTFError("Invalid part or pose") }
        var offset = part
        for instance in instances {
            if offset < instance.primitives.count {
                let i = instance.node
                let world = transforms(local, trackMotion: false).world
                let palette = instance.skin.flatMap { skins[$0]?.palette(world) }
                return try instance.primitives[offset].samplePositions(indices, transform: world[i],
                                                                      weights: local[i].weights, palette: palette)
            }
            offset -= instance.primitives.count
        }
        throw GLTFError("Invalid mesh part")
    }

    /// Every skinned vertex at rest in model space with the node of the joint
    /// that weighs most on it, in part and vertex order.
    func skinPoints() throws -> [(node: Int, point: V3)] {
        let world = transforms(poses, trackMotion: false).world
        var result: [(node: Int, point: V3)] = []
        for instance in instances {
            guard let skin = instance.skin.flatMap({ skins[$0] }) else { continue }
            let palette = skin.palette(world), i = instance.node
            for primitive in instance.primitives {
                for (joint, point) in try primitive.skinPoints(transform: world[i], weights: poses[i].weights, palette: palette) {
                    result.append((skin.joints[joint], point))
                }
            }
        }
        return result
    }

    func bake(local: [GLTFPose], rest: [Model.Part]) throws -> [Model.Part] {
        let (world, moved) = transforms(local, trackMotion: !rest.isEmpty)
        var palettes: [Int: GLTFPalette] = [:]
        var result = rest
        var jobs: [GLTFPoseJob] = []
        var start = 0
        for instance in instances {
            defer { start += instance.primitives.count }
            let i = instance.node
            let skin = instance.skin.flatMap { skins[$0] }
            let unchangedMorphs = !rest.isEmpty && local[i].weights == poses[i].weights
            if unchangedMorphs, !(skin?.joints.contains(where: { moved[$0] }) ?? moved[i]) { continue }
            let palette: GLTFPalette?
            var reuseStatic = false
            if let id = instance.skin, let skin {
                if palettes[id] == nil { palettes[id] = skin.palette(world) }
                palette = palettes[id]
                // A scale on one joint can switch the entire skin to linear.
                // Even a stationary primitive must then use the new method.
                reuseStatic = unchangedMorphs && (palette?.rigid != nil) == dualAtRest.contains(id)
            } else {
                palette = nil
            }
            for (offset, primitive) in instance.primitives.enumerated() {
                if reuseStatic, let skin, !primitive.affected(by: moved, skin: skin) { continue }
                let part = start + offset
                let nodeName = nodeNames[i]
                if rest.isEmpty {
                    let baked = try primitive.bake(world[i], weights: local[i].weights, palette: palette)
                    result.append(Model.Part(mesh: baked.mesh, material: baked.material,
                                             materialName: baked.materialName, nodeName: nodeName))
                } else if poseWorkerLimit > 1 {
                    jobs.append(GLTFPoseJob(part: part, primitive: primitive, transform: world[i],
                                            weights: local[i].weights, palette: palette, rest: rest[part].mesh))
                } else {
                    let baked = try primitive.bake(world[i], weights: local[i].weights,
                                                   palette: palette, rest: rest[part].mesh)
                    result[part] = Model.Part(mesh: baked.mesh, material: baked.material,
                                              materialName: baked.materialName, nodeName: nodeName)
                }
            }
        }
        if !jobs.isEmpty {
            try GLTFPoseJob.bake(jobs, limit: poseWorkerLimit, into: &result)
            for job in jobs {
                let p = result[job.part]
                if p.nodeName == nil, rest.indices.contains(job.part), let name = rest[job.part].nodeName {
                    result[job.part] = Model.Part(mesh: p.mesh, material: p.material,
                                                  materialName: p.materialName, nodeName: name)
                }
            }
        }
        return result
    }
}

extension GLTFScene {
    /// Work on the instance, since two nodes can share the same imported primitive.
    mutating func replacePart(_ part: Int, with change: ModelPartChange) throws {
        var offset = part
        for index in instances.indices {
            if offset < instances[index].primitives.count {
                let node = instances[index].node
                let world = transforms(poses, trackMotion: false).world
                let palette = instances[index].skin.flatMap { skins[$0]?.palette(world) }
                try instances[index].primitives[offset].remap(change, transform: world[node],
                                                             weights: poses[node].weights, palette: palette)
                return
            }
            offset -= instances[index].primitives.count
        }
        throw ModelingError("Invalid model part \(part)")
    }

    /// Active nodes in parent-first order, including non-joint helpers.
    var exportNodes: [(node: Int, parent: Int)] { order.map { ($0, parent[$0]) } }

    fileprivate var staticNodes: [Model.StaticNode] {
        var ranges: [Int: Range<Int>] = [:], start = 0
        for instance in instances {
            let end = start + instance.primitives.count
            ranges[instance.node] = start..<end
            start = end
        }
        return order.map { node in
            Model.StaticNode(id: node, parent: parent[node], name: nodeNames[node],
                             local: poses[node], parts: ranges[node] ?? (0..<0))
        }
    }

    /// Each baked part's node, skin and primitive, in bake order, for exporters.
    var exportParts: [(node: Int, skin: GLTFSkin?, primitive: GLTFPrimitive)] {
        instances.flatMap { instance in instance.primitives.map { (instance.node, instance.skin.flatMap { skins[$0] }, $0) } }
    }
}
