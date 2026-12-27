import Foundation

struct FBXShape {
    let channel, node, index: Int
}

extension FBXWriter {
    /// Cluster Transform is the mesh-to-bone matrix. TransformLink is the
    /// joint's world frame at bind, independent of its current animation.
    func skin(_ skin: GLTFSkin, primitive: GLTFPrimitive, geometry: Int, model: Int,
              nodes: [Int: Int], origin: GLTFAffine, title: String) throws {
        let data = primitive.bindData
        if skin.dualQuaternion { warnings.insert("Dual quaternion skins use linear blending in FBX.") }
        let deformer = allocate("Deformer")
        objects += """
            Deformer: \(deformer), "Deformer::\(title)", "Skin" {
                Version: 101
                SkinningType: "Linear"
                Link_DeformAcuracy: 50
            }

        """
        connect(deformer, geometry)
        var indices = [[Int]](repeating: [], count: skin.joints.count)
        var weights = [[Float]](repeating: [], count: skin.joints.count)
        for v in data.vertices.indices {
            for set in data.joints.indices {
                let w = data.weights[set][v]
                for slot in 0..<4 where w[slot] > 0 {
                    let joint = Int(data.joints[set][v][slot])
                    indices[joint].append(v)
                    weights[joint].append(w[slot])
                }
            }
        }
        var bind = [(model, origin)]
        for (i, node) in skin.joints.enumerated() {
            guard let joint = nodes[node] else { throw ModelingError("FBX \(title) has an inactive joint") }
            let inverse = skin.inverseBind?[i] ?? .identity
            let world = try origin.applied(to: inverse.inverted())
            let cluster = allocate("Deformer")
            objects += """
                Deformer: \(cluster), "SubDeformer::\(title)_\(i)", "Cluster" {
                    Version: 100
                    UserData: "", ""
                    Indexes: \(array(indices[i]))
                    Weights: \(array(weights[i]))
                    Transform: \(matrix(inverse))
                    TransformLink: \(matrix(world))
                }

            """
            connect(cluster, deformer)
            connect(joint, cluster)
            bind.append((joint, world))
        }
        let pose = allocate("Pose")
        objects += "    Pose: \(pose), \"Pose::\(title)\", \"BindPose\" {\n        Type: \"BindPose\"\n        Version: 100\n        NbPoseNodes: \(bind.count)\n"
        for (id, frame) in bind {
            objects += "        PoseNode: {\n            Node: \(id)\n            Matrix: \(matrix(frame))\n        }\n"
        }
        objects += "    }\n"
    }

    private func matrix(_ m: GLTFAffine) -> String {
        let values: [Float] = [m.x.x, m.x.y, m.x.z, 0, m.y.x, m.y.y, m.y.z, 0,
                               m.z.x, m.z.y, m.z.z, 0, m.t.x, m.t.y, m.t.z, 1]
        return array(values)
    }

    func shapes(_ primitive: GLTFPrimitive, geometry: Int, scene: GLTFScene, node: Int) throws -> [FBXShape] {
        let targets = primitive.bindData.targets
        guard !targets.isEmpty else { return [] }
        let names = scene.morphNames[node], rest = scene.poses[node].weights
        let blend = allocate("Deformer")
        objects += "    Deformer: \(blend), \"Deformer::Shapes\", \"BlendShape\" { Version: 100 }\n"
        connect(blend, geometry)
        var shapes: [FBXShape] = []
        for (i, target) in targets.enumerated() {
            try Task.checkCancellation()
            let count = target.positions?.count ?? target.normals?.count ?? 0
            guard count > 0 else { throw ModelingError("FBX morph \(i) has no position or normal deltas") }
            let cost = max(primitive.indexCount, count)
            guard cost <= shapeBudget else { throw ModelingError("FBX exceeds 8M morph corner offsets. Select a smaller subtree.") }
            shapeBudget -= cost
            let name = fbxName(names.indices.contains(i) ? names[i] : "Shape \(i + 1)")
            let channel = allocate("Deformer"), shape = allocate("Geometry")
            let weight = rest[i] * 100
            let deltas = target.positions ?? [V3](repeating: .zero, count: count)
            objects += """
                Deformer: \(channel), "SubDeformer::\(name)", "BlendShapeChannel" {
                    Version: 100
                    Properties70: {
                        P: "DeformPercent", "Number", "", "A",\(weight)
                    }
                    DeformPercent: \(weight)
                    FullWeights: *1 { a: 100 }
                }
                Geometry: \(shape), "Geometry::\(name)", "Shape" {
                    Version: 100
                    Indexes: \(array(Array(0..<count)))
                    Vertices: \(array(deltas.flatMap { [$0.x, $0.y, $0.z] }))

            """
            if let normals = target.normals {
                objects += "        Normals: \(array(normals.flatMap { [$0.x, $0.y, $0.z] }))\n"
            }
            objects += "    }\n"
            connect(channel, blend)
            connect(shape, channel)
            shapes.append(FBXShape(channel: channel, node: node, index: i))
        }
        return shapes
    }

    /// A relative file reference for DCC tools plus its embedded PNG so a
    /// portable import never needs to follow an untrusted source path.
    func texture(_ look: Material, material: Int) throws {
        if look.normalMap != nil || look.orm != nil || look.emissionMap != nil {
            warnings.insert("Only the base color image is embedded. Other maps and layered shaders are omitted.")
        }
        guard let albedo = look.albedo else { return }
        let identity = ObjectIdentifier(albedo)
        if let existing = textures[identity] {
            connect(existing, material, "DiffuseColor")
            return
        }
        let video = allocate("Video"), texture = allocate("Texture")
        textures[identity] = texture
        let file = "Meridian_\(video).png"
        let bytes = albedo.png()
        guard bytes.count <= 64 << 20 else { throw ModelingError("FBX base color PNG exceeds 64 MiB. Reduce the texture size.") }
        objects += """
            Video: \(video), "Video::\(file)", "Clip" {
                Type: "Clip"
                Filename: "\(file)"
                RelativeFilename: "\(file)"
                Content: , "\(bytes.base64EncodedString())"
            }
            Texture: \(texture), "Texture::\(file)", "" {
                Type: "TextureVideoClip"
                Version: 202
                TextureName: "Texture::\(file)"
                Media: "Video::\(file)"
                FileName: "\(file)"
                RelativeFilename: "\(file)"
                Properties70: {
                    P: "UVSet", "KString", "", "", "UVMap"
                }
            }

        """
        connect(video, texture)
        connect(texture, material, "DiffuseColor")
    }
}
