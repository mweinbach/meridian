import Foundation

extension GLTFPose {
    /// Move towards another pose of the same node by a factor in 0...1.
    mutating func blend(towards other: GLTFPose, _ f: Float) throws {
        guard f > 0 else { return }
        if f >= 1 {
            translation = other.translation
            rotation = other.rotation
            scale = other.scale
            for j in weights.indices { weights[j] = other.weights[j] }
            return
        }
        translation = mix(translation, other.translation, f)
        scale = mix(scale, other.scale, f)
        rotation = try gltfSlerp(rotation, other.rotation, f)
        for j in weights.indices { weights[j] += (other.weights[j] - weights[j]) * f }
    }

    /// Add another pose's offset from rest, scaled by a factor.
    mutating func add(_ other: GLTFPose, over rest: GLTFPose, _ f: Float) {
        guard f > 0 else { return }
        let turn = TrackRotation(rest.rotation).conjugate * TrackRotation(other.rotation)
        rotation = (TrackRotation(rotation) * turn.scaled(Double(f))).normalized.gltf
        translation += (other.translation - rest.translation) * f
        for i in 0..<3 where rest.scale[i] != 0 && other.scale[i] > 0 && rest.scale[i] > 0 {
            scale[i] *= powf(other.scale[i] / rest.scale[i], f)
        }
        for j in weights.indices { weights[j] += (other.weights[j] - rest.weights[j]) * f }
    }
}

extension GLTFScene {
    /// Apply layers, then joint keys, in authored order. Nodes driven by a
    /// fixed matrix are left alone.
    func layer(_ sample: PoseSample, onto local: inout [GLTFPose]) throws {
        guard !sample.layers.isEmpty || !sample.keys.isEmpty else { return }
        guard let rig else { throw GLTFError("Pose layers need a skin") }
        for layer in sample.layers {
            let clip = try sampled(PoseSample(current: layer.clip))
            let factors = layer.mask?.factors(rig, nodes: local.count)
            for n in local.indices where local[n].matrix == nil && clip[n].matrix == nil {
                let f = layer.weight * (factors?[n] ?? 1)
                switch layer.blend {
                case .override: try local[n].blend(towards: clip[n], f)
                case .additive: local[n].add(clip[n], over: poses[n], f)
                }
            }
        }
        for key in sample.keys {
            guard let index = rig.byName[key.joint] else { throw GLTFError("Unknown joint \(key.joint)") }
            let node = rig.links[index].node, rest = poses[node]
            guard local[node].matrix == nil else { continue }
            var keyed = key.blend == .override ? local[node] : rest
            if let q = key.rotation { keyed.rotation = (TrackRotation(rest.rotation) * TrackRotation(q)).normalized.gltf }
            if let t = key.translation { keyed.translation = rest.translation + t }
            if let s = key.scale { keyed.scale = rest.scale * s }
            switch key.blend {
            case .override: try local[node].blend(towards: keyed, key.weight)
            case .additive: local[node].add(keyed, over: rest, key.weight)
            }
        }
    }
}
