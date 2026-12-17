import Foundation

/// A rigged model as UsdSkel. The entity's prim becomes the `SkelRoot`; its
/// model space is the entity's frame, so the skeleton and meshes need no
/// transform of their own. Joints are every rig link, named by path. Skinned
/// parts are written in bind pose with their glTF joint palette as
/// `skel:joints`, so `jointIndices` are the file's own, and morph targets
/// become blend shapes. Each capture samples the actor's evaluated local
/// pose, after clips, layers, keys, reaches and constraints, into one
/// `SkelAnimation`. Parts without a skin keep the plain mesh export.
struct USDSkelTrack {
    struct Skinned {
        let part: Int
        let joints: [String]
        let points: [V3]
        let normals: [V3]?
        let uvs: [V2]
        let indices: [UInt32]
        let jointIndices: [Int]
        let jointWeights: [Float]
        let elementSize: Int
        let shapes: [String]
        let offsets: [[V3]]
        let normalOffsets: [[V3]?]
    }
    let paths: [String]
    let nodes: [Int]
    let rest: [USDAffine]
    let bind: [USDAffine]
    let skinned: [Skinned]
    /// Morph-weight channels in animation order: node and its shape names.
    let channels: [(node: Int, names: [String])]
    var translations, rotations, scales, weights: USDCurve
    private var previous: [V4] = []

    /// Nil unless the entity draws a model with a joint skin.
    init?(_ e: Entity, in game: Game, tolerance: Double?) throws {
        guard let model = game.model(e.mesh), let scene = model.scene, let rig = scene.rig else { return nil }
        let parts = scene.exportParts
        guard parts.count == model.parts.count, parts.contains(where: { $0.skin != nil }) else { return nil }
        var paths: [String] = [], siblings: [Int: USDNames] = [:]
        for link in rig.links {
            let raw = link.name ?? scene.nodeNames[link.node] ?? "Node\(link.node)"
            var names = siblings[link.parent] ?? USDNames()
            let name = names.unique(raw)
            siblings[link.parent] = names
            paths.append(link.parent < 0 ? name : paths[link.parent] + "/" + name)
        }
        self.paths = paths
        nodes = rig.links.map(\.node)
        rest = rig.links.map { Self.affine(scene.poses[$0.node].transform) }
        var bind = rig.links.map { Self.affine($0.world) }
        var linkOf: [Int: Int] = [:]
        for (i, link) in rig.links.enumerated() { linkOf[link.node] = i }
        var channels: [(node: Int, names: [String])] = [], shapeNames = USDNames()
        var skinned: [Skinned] = []
        for (part, entry) in parts.enumerated() {
            guard let skin = entry.skin else { continue }
            for (i, node) in skin.joints.enumerated() {
                guard let link = linkOf[node] else { continue }
                // Without inverse bind matrices glTF binds every joint at identity.
                bind[link] = skin.inverseBind.flatMap { Self.affine($0[i]).inverse } ?? .identity
            }
            let data = entry.primitive.bindData
            let size = max(1, data.joints.count) * 4
            var indices: [Int] = [], weights: [Float] = []
            indices.reserveCapacity(data.vertices.count * size)
            weights.reserveCapacity(data.vertices.count * size)
            for v in data.vertices.indices {
                for set in data.joints.indices {
                    let j = data.joints[set][v], w = data.weights[set][v]
                    for k in 0..<4 {
                        indices.append(w[k] > 0 ? Int(j[k]) : 0)
                        weights.append(w[k])
                    }
                }
            }
            if !data.targets.isEmpty, !channels.contains(where: { $0.node == entry.node }) {
                let stem = scene.nodeNames[entry.node] ?? "Node\(entry.node)"
                channels.append((entry.node, data.targets.indices.map { shapeNames.unique("\(stem)_\($0)") }))
            }
            let names = channels.first { $0.node == entry.node }?.names ?? []
            skinned.append(Skinned(part: part, joints: skin.joints.map { linkOf[$0].map { paths[$0] } ?? "" },
                                   points: data.vertices.map(\.position), normals: data.normals ? data.vertices.map(\.normal) : nil,
                                   uvs: data.vertices.map { V2($0.uv.x, 1 - $0.uv.y) }, indices: data.indices,
                                   jointIndices: indices, jointWeights: weights, elementSize: size, shapes: names,
                                   offsets: data.targets.map { $0.positions ?? [] }, normalOffsets: data.targets.map(\.normals)))
        }
        self.bind = bind
        self.skinned = skinned
        self.channels = channels
        let curve = USDCurve(tolerance: tolerance ?? USDExportOptions.defaultTolerance)
        translations = curve; rotations = curve; scales = curve; weights = curve
    }

    static func affine(_ g: GLTFAffine) -> USDAffine { USDAffine(x: D3(g.x), y: D3(g.y), z: D3(g.z), t: D3(g.t)) }

    var skinnedParts: Set<Int> { Set(skinned.map(\.part)) }
    var rootSchemas: String { "\n    prepend apiSchemas = [\"SkelBindingAPI\"]" }

    mutating func capture(_ world: Entity, in game: Game, time: Int) throws {
        let local = try game.evaluatedPose(world.id, clock: game.evaluationClock(sequence: nil, tick: nil)).local
        var t: [Double] = [], r: [Double] = [], s: [Double] = [], quaternions: [V4] = []
        for (i, node) in nodes.enumerated() {
            let pose = local[node]
            var (position, rotation, scale) = pose.matrix.map { $0.decomposed } ?? (pose.translation, pose.rotation, pose.scale)
            // Keep each joint's quaternion on the previous sample's hemisphere so samples interpolate the short way.
            if i < previous.count, (rotation * previous[i]).sum() < 0 { rotation = -rotation }
            quaternions.append(rotation)
            t += [position.x, position.y, position.z].map(Double.init)
            r += [rotation.w, rotation.x, rotation.y, rotation.z].map(Double.init)
            s += [scale.x, scale.y, scale.z].map(Double.init)
        }
        previous = quaternions
        translations.add(time, t)
        rotations.add(time, r)
        scales.add(time, s)
        if !channels.isEmpty { weights.add(time, channels.flatMap { local[$0.node].weights.map(Double.init) }) }
    }

    /// The root's binding to its skeleton and animation, by relative path.
    func binding(_ skeleton: String, out: inout USDText) {
        out.line("rel skel:animationSource = <\(skeleton)/Motion>")
        out.line("rel skel:skeleton = <\(skeleton)>")
    }

    /// The skeleton, its animation and the skinned meshes; other parts as plain meshes.
    func write(_ skeleton: String, parts: [[(Int, USDMeshSample)]], names: [String], out: inout USDText) {
        out.open("def Skeleton \(USDNumber.quoted(skeleton))")
        out.line("uniform matrix4d[] bindTransforms = \(USDMeshText.list(bind.map(\.text)))")
        out.line("uniform token[] joints = \(USDMeshText.list(paths.map(USDNumber.quoted)))")
        out.line("uniform matrix4d[] restTransforms = \(USDMeshText.list(rest.map(\.text)))")
        out.open("def SkelAnimation \"Motion\"")
        if !channels.isEmpty {
            out.line("uniform token[] blendShapes = \(USDMeshText.list(channels.flatMap(\.names).map(USDNumber.quoted)))")
            out.curve("float[] blendShapeWeights", weights) { v in USDMeshText.list(v.map { USDNumber.text(Float($0)) }) }
        }
        out.line("uniform token[] joints = \(USDMeshText.list(paths.map(USDNumber.quoted)))")
        out.curve("quatf[] rotations", rotations) { Self.groups($0, 4) }
        out.curve("half3[] scales", scales) { Self.groups($0, 3) }
        out.curve("float3[] translations", translations) { Self.groups($0, 3) }
        out.close()
        out.close()
        let byPart = Dictionary(uniqueKeysWithValues: skinned.map { ($0.part, $0) })
        for (i, part) in parts.enumerated() {
            guard let mesh = byPart[i] else { USDMeshText.write(part, name: names[i], out: &out); continue }
            write(mesh, name: names[i], material: part.first?.1.material ?? "", out: &out)
        }
    }

    private func write(_ m: Skinned, name: String, material: String, out: inout USDText) {
        out.open("def Mesh \(USDNumber.quoted(name)) (\n    prepend apiSchemas = [\"SkelBindingAPI\", \"MaterialBindingAPI\"]\n)")
        out.line("uniform bool doubleSided = 1")
        out.line("float3[] extent = \(USDMeshText.extent(m.points))")
        out.line("int[] faceVertexCounts = [\(repeatElement("3", count: m.indices.count / 3).joined(separator: ", "))]")
        out.line("int[] faceVertexIndices = [\(m.indices.map(String.init).joined(separator: ", "))]")
        if !material.isEmpty { out.line("rel material:binding = </World/Materials/\(material)>") }
        if let normals = m.normals { out.line("normal3f[] normals = \(USDMeshText.list(normals.map(USDNumber.tuple))) (interpolation = \"vertex\")") }
        out.line("point3f[] points = \(USDMeshText.list(m.points.map(USDNumber.tuple)))")
        out.line("matrix4d primvars:skel:geomBindTransform = \(USDAffine.identity.text)")
        func influence(_ declaration: String, _ values: String) {
            out.line("\(declaration) = [\(values)] (")
            out.indent += 1
            out.line("elementSize = \(m.elementSize)")
            out.line("interpolation = \"vertex\"")
            out.indent -= 1
            out.line(")")
        }
        influence("int[] primvars:skel:jointIndices", m.jointIndices.map(String.init).joined(separator: ", "))
        influence("float[] primvars:skel:jointWeights", m.jointWeights.map { USDNumber.text($0) }.joined(separator: ", "))
        out.line("texCoord2f[] primvars:st = \(USDMeshText.list(m.uvs.map(USDNumber.tuple))) (interpolation = \"vertex\")")
        if !m.shapes.isEmpty {
            out.line("uniform token[] skel:blendShapes = \(USDMeshText.list(m.shapes.map(USDNumber.quoted)))")
            out.line("rel skel:blendShapeTargets = \(USDMeshText.list(m.shapes.map { "<\($0)>" }))")
        }
        out.line("uniform token[] skel:joints = \(USDMeshText.list(m.joints.map(USDNumber.quoted)))")
        out.line("uniform token subdivisionScheme = \"none\"")
        for (k, shape) in m.shapes.enumerated() {
            out.open("def BlendShape \(USDNumber.quoted(shape))")
            if let normals = m.normalOffsets[k] { out.line("uniform vector3f[] normalOffsets = \(USDMeshText.list(normals.map(USDNumber.tuple)))") }
            let offsets = m.offsets[k].isEmpty ? Array(repeating: V3.zero, count: m.points.count) : m.offsets[k]
            out.line("uniform vector3f[] offsets = \(USDMeshText.list(offsets.map(USDNumber.tuple)))")
            out.close()
        }
        out.close()
    }

    static func groups(_ v: [Double], _ width: Int) -> String {
        var items: [String] = []
        items.reserveCapacity(v.count / width)
        var i = 0
        while i + width <= v.count {
            items.append("(" + (i..<(i + width)).map { USDNumber.text(Float(v[$0])) }.joined(separator: ", ") + ")")
            i += width
        }
        return USDMeshText.list(items)
    }
}
