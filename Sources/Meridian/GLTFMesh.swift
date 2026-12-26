import Foundation

struct GLTFSkin: Sendable {
    let joints: [Int]
    let inverseBind: [GLTFAffine]?
    let dualQuaternion: Bool

    init(_ skin: GLTFDocument.Skin, active: Set<Int>, source: GLTFSource) throws {
        joints = skin.joints
        dualQuaternion = skin.extras?.dualQuaternion == true
        guard !joints.isEmpty, joints.count <= 65536, Set(joints).count == joints.count,
              joints.allSatisfy(active.contains) else { throw GLTFError("Invalid joints in skin") }
        if let bind = skin.inverseBindMatrices {
            let accessor = try source.accessor(bind)
            guard accessor.componentType == 5126, accessor.count >= joints.count
            else { throw GLTFError("Invalid inverse bind matrix accessor") }
            inverseBind = try source.values(bind, "MAT4", zero: GLTFAffine.zero) { e in
                guard try e.scalar(3) == 0, try e.scalar(7) == 0, try e.scalar(11) == 0, try e.scalar(15) == 1
                else { throw GLTFError("Non-affine inverse bind matrix") }
                return try GLTFAffine(x: e.vector(), y: e.vector(4), z: e.vector(8), t: e.vector(12))
            }
        } else {
            inverseBind = nil
        }
    }

    // Bake directly into model space. The skinned mesh node transform is not
    // multiplied again: global joint transforms already include its ancestors.
    func palette(_ world: [GLTFAffine]) -> GLTFPalette {
        let matrices = joints.indices.map { i in
            let pose = world[joints[i]]
            return inverseBind.map { pose.applied(to: $0[i]) } ?? pose
        }
        return GLTFPalette(matrices, dualQuaternion: dualQuaternion)
    }
}

struct GLTFPalette: Sendable {
    let matrices: [GLTFAffine]
    let rigid: [GLTFDualQuaternion]?

    init(_ matrices: [GLTFAffine], dualQuaternion: Bool) {
        self.matrices = matrices
        guard dualQuaternion else { rigid = nil; return }
        // Decide once for the whole skin so material boundaries stay joined.
        var transforms: [GLTFDualQuaternion] = []
        transforms.reserveCapacity(matrices.count)
        for matrix in matrices {
            guard let motion = GLTFDualQuaternion(matrix) else { rigid = nil; return }
            transforms.append(motion)
        }
        rigid = transforms
    }
}

struct GLTFPrimitive: Sendable {
    private struct Influence: Sendable {
        var joints: [SIMD4<UInt16>]
        var weights: [V4]
    }
    private struct Target: Sendable {
        let positions, normals: [V3]?
    }
    private(set) var vertexCount: Int
    private(set) var indexCount: Int
    let refinement: RigRefinement?
    private var vertices: [Vertex]
    private var indices: [UInt32]
    private let material: Material
    private let materialName: String?
    private var targets: [Target]
    private var influences: [Influence]
    private var orderedWeights: Bool
    private let weightedJoints: [UInt16]
    private let largestJoint: UInt16
    private var flat: Bool
    /// Per triangle, which sides are polygon sides, when the file says.
    private var polygonEdges: [UInt8]?

    init(_ primitive: GLTFDocument.Primitive, morphCount: Int, source: GLTFSource,
         materials: GLTFMaterials) throws {
        let attributes = primitive.attributes
        guard let position = attributes["POSITION"] else { throw GLTFError("Primitive has no POSITION") }
        let count = try source.accessor(position).count
        guard (1...8_388_608).contains(count) else { throw GLTFError("Invalid vertex count") }
        // Stream each column into the final layout. A four-million-vertex
        // surface would otherwise keep another 160 MB of decoded arrays.
        var packed: [Vertex] = []
        let empty = Vertex(position: .zero, normal: .zero, uv: .zero)
        try source.readValues(position, "VEC3", as: V3.self) { size, dense in
            if dense { packed.reserveCapacity(size) }
            else { packed = Array(repeating: empty, count: size) }
        } write: { i, e in
            let p = try e.vector()
            if i == packed.count { packed.append(Vertex(position: p, normal: .zero, uv: .zero)) }
            else { packed[i].position = p }
        }
        flat = attributes["NORMAL"] == nil
        if let normal = attributes["NORMAL"] {
            // An identity node can then share these vertices with the baked
            // mesh. Morph targets and joint skins need the raw normals.
            let unit = morphCount == 0 && attributes["JOINTS_0"] == nil
            try source.readValues(normal, "VEC3", count: count, as: V3.self) { i, e in
                let n = try e.vector()
                packed[i].normal = unit ? normalized(n) : n
            }
        }
        let original = try Self.triangles(primitive, count: count, source: source)
        let surface = try materials.surface(primitive.material, attributes: attributes, vertices: packed, indices: original)
        materialName = primitive.material.flatMap { source.document.materials?[$0].name }
        if let atlas = surface.atlas {
            packed = atlas.mesh.vertices
        } else if let index = attributes["TEXCOORD_\(surface.mapping?.set ?? 0)"] {
            try source.readValues(index, "VEC2", count: count, as: V2.self) { i, e in
                let value = try V2(e.scalar(), e.scalar(1))
                let mapped = surface.mapping?.apply(value) ?? value
                guard mapped.x.isFinite, mapped.y.isFinite else { throw GLTFError("Non-finite texture coordinates") }
                packed[i].uv = mapped
            }
        } else {
            guard surface.mapping == nil else { throw GLTFError("Missing texture coordinates for material") }
        }
        var material = surface.material
        if let fork = attributes["_FORK"], surface.atlas == nil, surface.mapping?.isIdentity ?? true, attributes["TEXCOORD_0"] != nil {
            // Forked bark's second set; see `Vertex.Fork`.
            guard try source.accessor(fork).componentType == 5122 else { throw GLTFError("_FORK must hold shorts") }
            try source.readValues(fork, "VEC4", count: count, as: SIMD4<Int16>.self) { i, e in
                packed[i].liquid = SIMD4(Int16(truncatingIfNeeded: e.unsigned()), Int16(truncatingIfNeeded: e.unsigned(1)),
                                         Int16(truncatingIfNeeded: e.unsigned(2)), Int16(truncatingIfNeeded: e.unsigned(3)))
            }
            material.forked = true
        }
        self.material = material
        vertices = packed
        let topology = surface.atlas?.mesh.indices ?? original
        indices = topology
        polygonEdges = primitive.extras?.polygonEdges.flatMap { $0.count * 3 == topology.count && $0.allSatisfy { $0 < 8 } ? $0 : nil }
        vertexCount = flat ? topology.count : packed.count
        indexCount = topology.count
        if !flat, surface.atlas == nil, attributes["JOINTS_0"] != nil, let controls = primitive.extras?.controlVertices {
            refinement = try RigRefinement(recovering: topology, controls: controls, vertices: count)
        } else {
            refinement = nil
        }

        // An atlas can split a vertex at a seam. Every copy still follows
        // exactly the same joint influences and morph deltas.
        func remap<T>(_ values: [T]) -> [T] {
            guard let atlas = surface.atlas else { return values }
            return atlas.origins.map { values[$0] }
        }
        func vectors(_ id: Int?) throws -> [V3]? {
            guard let id else { return nil }
            return try remap(source.values(id, "VEC3", count: count, zero: V3.zero) { try $0.vector() })
        }
        let morphs = primitive.targets ?? []
        guard morphs.count == morphCount else { throw GLTFError("Inconsistent morph target count") }
        targets = try morphs.map { target in
            try Target(positions: vectors(target["POSITION"]), normals: vectors(target["NORMAL"]))
        }
        var groups: [Influence] = []
        let sets = attributes.keys.filter { $0.hasPrefix("JOINTS_") }.count
        guard sets == attributes.keys.filter({ $0.hasPrefix("WEIGHTS_") }).count else {
            throw GLTFError("JOINTS and WEIGHTS must be paired")
        }
        for i in 0..<sets {
            guard let j = attributes["JOINTS_\(i)"], let w = attributes["WEIGHTS_\(i)"]
            else { throw GLTFError("Missing joint or weight set \(i)") }
            let ja = try source.accessor(j), wa = try source.accessor(w)
            guard [5121, 5123].contains(ja.componentType), ja.normalized != true,
                  wa.componentType == 5126 || ([5121, 5123].contains(wa.componentType) && wa.normalized == true)
            else { throw GLTFError("Invalid joint or weight format") }
            let joints = try source.values(j, "VEC4", count: count, zero: SIMD4<UInt16>.zero) { e in
                SIMD4(UInt16(e.unsigned()), UInt16(e.unsigned(1)), UInt16(e.unsigned(2)), UInt16(e.unsigned(3)))
            }
            let weights = try source.values(w, "VEC4", count: count, zero: V4.zero) { try $0.vector4() }
            groups.append(Influence(joints: remap(joints), weights: remap(weights)))
        }
        var ordered = groups.count == 1
        var used = Set<UInt16>(), largest: UInt16 = 0
        if !groups.isEmpty {
            for i in packed.indices {
                var total: Float = 0
                for group in groups {
                    let v = group.weights[i], joints = group.joints[i]
                    guard v.x >= 0, v.y >= 0, v.z >= 0, v.w >= 0 else { throw GLTFError("Negative skin weight") }
                    largest = max(largest, joints.max())
                    for j in 0..<4 where v[j] > 0 { used.insert(joints[j]) }
                    ordered = ordered && v.x >= v.y && v.y >= v.z && v.z >= v.w
                    total += v.x + v.y + v.z + v.w
                }
                guard total > 0, total.isFinite else { throw GLTFError("Invalid total skin weight") }
                if total != 1 {
                    for j in groups.indices { groups[j].weights[i] /= total }
                }
            }
        }
        largestJoint = largest
        weightedJoints = Array(used)
        orderedWeights = ordered
        influences = groups
    }

    private static func triangles(_ primitive: GLTFDocument.Primitive, count: Int,
                                  source: GLTFSource) throws -> [UInt32] {
        let mode = primitive.mode ?? 4
        guard (4...6).contains(mode) else { throw GLTFError("Only triangles, strips and fans are supported") }
        let list: [UInt32]
        if let index = primitive.indices {
            let a = try source.accessor(index)
            guard [5121, 5123, 5125].contains(a.componentType), a.normalized != true, a.count <= 25_165_824
            else { throw GLTFError("Invalid index accessor") }
            list = try source.values(index, "SCALAR", zero: UInt32.zero) { element in
                let i = element.unsigned()
                guard i < UInt32(count) else { throw GLTFError("Vertex index outside POSITION accessor") }
                return i
            }
        } else {
            list = (0..<UInt32(count)).map { $0 }
        }
        guard list.count >= 3 else { throw GLTFError("Incomplete triangle") }
        if mode == 4 {
            guard list.count.isMultiple(of: 3) else { throw GLTFError("Incomplete triangle list") }
            return list
        }
        guard list.count <= 8_388_608 else { throw GLTFError("Excessive strip or fan length") }
        var result: [UInt32] = []
        result.reserveCapacity(3 * (list.count - 2))
        for i in 2..<list.count {
            let flip = mode == 5 && i % 2 != 0
            result.append(mode == 6 ? list[0] : list[flip ? i - 1 : i - 2])
            result.append(list[flip ? i - 2 : i - 1])
            result.append(list[i])
        }
        return result
    }

    func validate(skin: GLTFSkin?) throws {
        guard let skin else { return }
        guard !influences.isEmpty else { throw GLTFError("Missing skin attributes") }
        guard Int(largestJoint) < skin.joints.count else { throw GLTFError("Joint outside skin") }
    }

    func affected(by moved: [Bool], skin: GLTFSkin) -> Bool {
        weightedJoints.contains { moved[skin.joints[Int($0)]] }
    }

    /// Every skinned source vertex in a pose with the skin joint that weighs
    /// most on it, for fitting bodies to bones.
    func skinPoints(transform: GLTFAffine, weights: [Float], palette: GLTFPalette) throws -> [(joint: Int, point: V3)] {
        let vertex = deformer(transform, weights: weights, palette: palette)
        return try vertices.indices.map { i in
            var best = UInt16(0), most = Float(-1)
            for group in influences {
                for j in 0..<4 where group.weights[i][j] > most { (best, most) = (group.joints[i][j], group.weights[i][j]) }
            }
            return (Int(best), try vertex(i).position)
        }
    }

    private func blended(_ i: Int, _ palette: [GLTFAffine]) -> GLTFAffine {
        var m = GLTFAffine.zero
        if orderedWeights {
            let joints = influences[0].joints[i], w = influences[0].weights[i]
            if w.y == 0 { return palette[Int(joints.x)] }
            m.add(palette[Int(joints.x)], weight: w.x)
            m.add(palette[Int(joints.y)], weight: w.y)
            if w.z > 0 { m.add(palette[Int(joints.z)], weight: w.z) }
            if w.w > 0 { m.add(palette[Int(joints.w)], weight: w.w) }
            return m
        }
        for group in influences {
            let joints = group.joints[i], weights = group.weights[i]
            for j in 0..<4 where weights[j] > 0 {
                m.add(palette[Int(joints[j])], weight: weights[j])
            }
        }
        return m
    }

    private func deformRigid(_ vertex: inout Vertex, _ i: Int, _ palette: GLTFPalette, _ motions: [GLTFDualQuaternion]) {
        var blend: GLTFDualQuaternion
        if orderedWeights {
            // Most production meshes use one descending JOINTS_0/WEIGHTS_0
            // group. A rigid attachment needs no quaternion blending at all.
            let joints = influences[0].joints[i], w = influences[0].weights[i]
            if w.y == 0 {
                let joint = palette.matrices[Int(joints.x)]
                vertex.position = joint.point(vertex.position)
                if !flat { vertex.normal = normalized(joint.direction(vertex.normal)) }
                return
            }
            blend = motions[Int(joints.x)]
            let reference = blend.real
            blend.scale(by: w.x)
            blend.add(motions[Int(joints.y)], weight: w.y, alignedTo: reference)
            if w.z > 0 { blend.add(motions[Int(joints.z)], weight: w.z, alignedTo: reference) }
            if w.w > 0 { blend.add(motions[Int(joints.w)], weight: w.w, alignedTo: reference) }
        } else {
            // Unordered and multi-set weights can have zeroes before their
            // first contributor. Align every set to the same strongest joint.
            var largest: Float = 0, joint = 0
            for group in influences {
                let weights = group.weights[i]
                for j in 0..<4 where weights[j] > largest {
                    largest = weights[j]
                    joint = Int(group.joints[i][j])
                }
            }
            blend = motions[joint]
            let reference = blend.real
            blend.scale(by: 0)
            for group in influences {
                let joints = group.joints[i], weights = group.weights[i]
                for j in 0..<4 where weights[j] > 0 {
                    blend.add(motions[Int(joints[j])], weight: weights[j], alignedTo: reference)
                }
            }
        }
        blend.normalize()
        vertex.position = blend.point(vertex.position)
        if !flat { vertex.normal = normalized(blend.direction(vertex.normal)) }
    }

    @inline(__always)
    private func deformer(_ transform: GLTFAffine, weights: [Float], palette: GLTFPalette?) -> (Int) throws -> Vertex {
        let normals = transform.normals
        let active = targets.indices.compactMap { weights[$0] == 0 ? nil : (targets[$0], weights[$0]) }
        return { [self] i in
            var vertex = vertices[i]
            for (target, weight) in active {
                if let p = target.positions { vertex.position += p[i] * weight }
                if let n = target.normals { vertex.normal += n[i] * weight }
            }
            if let palette, let motions = palette.rigid {
                deformRigid(&vertex, i, palette, motions)
            } else if let palette {
                let skin = blended(i, palette.matrices)
                vertex.position = skin.point(vertex.position)
                if !flat { vertex.normal = normalized(skin.normals.matrix.direction(vertex.normal)) }
            } else {
                vertex.position = transform.point(vertex.position)
                if !flat { vertex.normal = normalized(normals.matrix.direction(vertex.normal)) }
            }
            guard dot(vertex.position, vertex.position).isFinite, dot(vertex.normal, vertex.normal).isFinite
            else { throw GLTFError("Non-finite transformed vertex") }
            return vertex
        }
    }

    func samplePositions(_ requested: [Int], transform: GLTFAffine, weights: [Float], palette: GLTFPalette?) throws -> [V3] {
        let vertex = deformer(transform, weights: weights, palette: palette)
        let reversed = flat && palette == nil && transform.normals.reversed
        return try requested.map { index in
            guard (0..<vertexCount).contains(index) else { throw GLTFError("Vertex outside mesh part") }
            if let refinement, index >= refinement.baseCount {
                let edge = refinement.edges[index - refinement.baseCount]
                return try edge.bounded(vertex(index).position) { try vertex($0).position }
            }
            var i = index
            if reversed && index % 3 != 0 { i += index % 3 == 1 ? 1 : -1 }
            return try vertex(flat ? Int(indices[i]) : i).position
        }
    }

    func bake(_ transform: GLTFAffine, weights: [Float], palette: GLTFPalette?, rest: Mesh? = nil) throws -> Model.Part {
        let vertex = deformer(transform, weights: weights, palette: palette)
        let control = rest.flatMap { $0.vertices.count == refinement?.baseCount ? $0 : nil }
        var triangles = control?.indices ?? indices
        if palette == nil && transform.normals.reversed {
            for i in stride(from: 0, to: triangles.count, by: 3) { triangles.swapAt(i + 1, i + 2) }
        }
        var result: [Vertex]
        if flat {
            // glTF requires flat, not averaged, normals when NORMAL is absent.
            var expanded: [Vertex] = []
            expanded.reserveCapacity(triangles.count)
            for i in stride(from: 0, to: triangles.count, by: 3) {
                var a = try vertex(Int(triangles[i])), b = try vertex(Int(triangles[i + 1]))
                var c = try vertex(Int(triangles[i + 2]))
                let n = normalized(cross(b.position - a.position, c.position - a.position))
                a.normal = n
                b.normal = n
                c.normal = n
                expanded.append(a)
                expanded.append(b)
                expanded.append(c)
            }
            result = expanded
            if let rest { return Model.Part(mesh: Mesh(deforming: rest, vertices: result), material: material, materialName: materialName) }
            triangles = (0..<UInt32(expanded.count)).map { $0 }
        } else if transform == .identity, palette == nil, targets.isEmpty, influences.isEmpty {
            guard vertices.allSatisfy({ dot($0.position, $0.position).isFinite && dot($0.normal, $0.normal).isFinite })
            else { throw GLTFError("Non-finite transformed vertex") }
            result = vertices
        } else {
            let n = control?.vertices.count ?? vertices.count
            result = try (0..<n).map(vertex)
            if control == nil { refinement?.constrain(&result) }
        }
        if let rest, rest.indices == triangles {
            return Model.Part(mesh: Mesh(deforming: rest, vertices: result), material: material, materialName: materialName)
        }
        let ribbons = material.kind == .hair && material.alphaCutoff == 0 && Mesh.isStrandStrip(result, triangles)
        // Turned triangles swap their second and third corners, and with them which side is which.
        let turned = palette == nil && transform.normals.reversed
        let sides = control == nil ? polygonEdges.map { $0.map { turned ? ($0 & 2) | ($0 & 1) << 2 | ($0 & 4) >> 2 : $0 } } : nil
        let mesh = Mesh(vertices: result, indices: triangles, strandColumns: ribbons ? 2 : 0, polygonEdges: ribbons ? nil : sides)
        return Model.Part(mesh: mesh, material: material, materialName: materialName)
    }
}

extension GLTFPrimitive {
    /// The editor works in baked model space. Keep the animation in bind space,
    /// including the node's initial morph weights, under every new render vertex.
    mutating func remap(_ change: ModelPartChange, transform: GLTFAffine,
                        weights: [Float], palette: GLTFPalette?) throws {
        guard refinement == nil else {
            throw ModelingError("This rig has a subdivision control cage. Edit its source cage instead.")
        }
        let reversed = palette == nil && transform.normals.reversed
        let samples = change.samples.map { sample in
            sample.mapIndices { index in
                guard flat else { return index }
                var corner = index
                if reversed && corner % 3 != 0 { corner += corner % 3 == 1 ? 1 : -1 }
                return Int(indices[corner])
            }
        }
        let mesh = change.mesh
        let old = vertices
        vertices = samples.enumerated().map { i, sample in
            var vertex = old[sample.indices.x]
            vertex.uv = mesh.vertices[i].uv
            return vertex
        }
        for index in targets.indices {
            let source = targets[index]
            targets[index] = Target(positions: source.positions.map { values in samples.map { $0.interpolate(values) } },
                                    normals: source.normals.map { values in samples.map { $0.interpolate(values) } })
        }
        if samples.allSatisfy({ $0.weights == V3(1, 0, 0) }) {
            // Copy exact parents verbatim, including all JOINTS_n sets and
            // equal-weight joint order (the dual-quaternion sign reference).
            influences = influences.map { group in
                Influence(joints: samples.map { group.joints[$0.indices.x] },
                          weights: samples.map { group.weights[$0.indices.x] })
            }
        } else if !influences.isEmpty {
            // Each triangle can contribute up to three disjoint sets. Never truncate a joint.
            let groups = influences
            var remapped = [Influence]()
            for (i, sample) in samples.enumerated() {
                var sums = [UInt16: Float]()
                for k in 0..<3 where sample.weights[k] > 0 {
                    let from = sample.indices[k]
                    for group in groups {
                        for j in 0..<4 where group.weights[from][j] > 0 {
                            sums[group.joints[from][j], default: 0] += sample.weights[k] * group.weights[from][j]
                        }
                    }
                }
                let sorted = sums.sorted { a, b in
                    if a.value == b.value { return a.key < b.key }
                    return a.value > b.value
                }
                let sum = sorted.reduce(Float.zero) { $0 + $1.value }
                guard sum.isFinite, sum > 0 else { throw ModelingError("Cannot transfer skin weights to vertex \(i)") }
                while remapped.count * 4 < sorted.count {
                    remapped.append(Influence(joints: .init(repeating: .zero, count: samples.count),
                                              weights: .init(repeating: .zero, count: samples.count)))
                }
                for (slot, entry) in sorted.enumerated() {
                    remapped[slot / 4].joints[i][slot % 4] = entry.key
                    remapped[slot / 4].weights[i][slot % 4] = entry.value / sum
                }
            }
            influences = remapped
            orderedWeights = remapped.count == 1
        }
        indices = mesh.indices
        if reversed {
            for i in stride(from: 0, to: indices.count, by: 3) { indices.swapAt(i + 1, i + 2) }
        }
        indexCount = indices.count
        vertexCount = vertices.count
        polygonEdges = mesh.topology.polygonEdges
        if change.layoutOnly { return }
        flat = false
        for i in vertices.indices {
            let skin: GLTFAffine
            if let palette, let motions = palette.rigid {
                // Use the same dual-quaternion blend as the renderer.
                func point(_ p: V3) -> V3 {
                    var vertex = Vertex(position: p, normal: .zero, uv: .zero)
                    deformRigid(&vertex, i, palette, motions)
                    return vertex.position
                }
                let origin = point(.zero)
                skin = GLTFAffine(x: point(V3(1, 0, 0)) - origin, y: point(V3(0, 1, 0)) - origin,
                                  z: point(V3(0, 0, 1)) - origin, t: origin)
            } else if let palette {
                skin = blended(i, palette.matrices)
            } else {
                skin = transform
            }
            let world = mesh.vertices[i], p = world.position - skin.t
            let determinant = dot(skin.x, cross(skin.y, skin.z))
            guard determinant.isFinite, abs(determinant) > 1e-12 else { throw ModelingError("Cannot edit a singular skin or node transform") }
            var position = V3(dot(p, cross(skin.y, skin.z)), dot(p, cross(skin.z, skin.x)), dot(p, cross(skin.x, skin.y))) / determinant
            let n = world.normal
            var normal = normalized(V3(dot(n, skin.x), dot(n, skin.y), dot(n, skin.z)))
            if palette != nil && determinant < 0 { normal = -normal }
            for t in targets.indices where weights[t] != 0 {
                if let delta = targets[t].positions { position -= delta[i] * weights[t] }
                if let delta = targets[t].normals { normal -= delta[i] * weights[t] }
            }
            vertices[i].position = position
            vertices[i].normal = normal
            guard position.x.isFinite, position.y.isFinite, position.z.isFinite,
                  normal.x.isFinite, normal.y.isFinite, normal.z.isFinite else {
                throw ModelingError("Cannot represent vertex \(i) in the model's bind pose")
            }
        }
    }

    /// Bind-pose geometry, joint influences and morph offsets, for exporters
    /// that skin elsewhere. `normals` is false when the source had none.
    var bindData: (vertices: [Vertex], indices: [UInt32], normals: Bool, joints: [[SIMD4<UInt16>]], weights: [[V4]],
                   targets: [(positions: [V3]?, normals: [V3]?)], material: Material) {
        (vertices, indices, !flat, influences.map(\.joints), influences.map(\.weights),
         targets.map { ($0.positions, $0.normals) }, material)
    }
}
