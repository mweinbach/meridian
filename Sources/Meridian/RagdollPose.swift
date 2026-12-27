import Foundation

/// Where the simulation holds each ragdoll bone, in the actor's model
/// space, and how far the visible skeleton goes towards it. Part of the pose
/// key, so the skinned mesh is baked once per simulated pose.
struct RagdollSample: Hashable, Sendable {
    struct Bone: Hashable, Sendable {
        let link: Int
        let position: V3
        let rotation: V4
        let weight: Float
    }
    var bones: [Bone]
    var blendLocally = false
}

extension PoseClock {
    /// The sample every consumer of a pose receives: the pose stacks over the
    /// clip, then the bodies of a ragdoll over both.
    func posed(_ base: PoseSample?, _ entity: Entity) -> PoseSample? {
        let sample = stackWithBake(base, entity)
        guard let game = simulated, let ragdoll = game.ragdolls[entity.id] else { return sample }
        let weight = ragdoll.levels(worldTick: worldTick, playback: playback).weight
        guard weight > 0, let rig = game.assets.models[entity.mesh]?.scene?.rig else { return sample }
        let turn = entity.rotation.conjugate, scale = D3(entity.scale)
        var bones: [RagdollSample.Bone] = []
        bones.reserveCapacity(ragdoll.bones.count)
        for bone in ragdoll.bones where ragdoll.mode(of: bone) != .animated {
            guard let body = game.entities[bone.body], let link = rig.byName[bone.joint],
                  let q = (turn * body.rotation * bone.offset.rotation).normalized else { continue }
            // Subtract the two world positions first, to keep detail far from the origin.
            let p = turn.rotate(body.position - entity.position + body.rotation.rotate(bone.offset.position)) / scale
            bones.append(RagdollSample.Bone(link: link, position: V3(p), rotation: V4(Float(q.x), Float(q.y), Float(q.z), Float(q.w)),
                                            weight: Float(weight)))
        }
        guard !bones.isEmpty else { return sample }
        var result = sample ?? PoseSample(current: ClipSample(clip: nil, time: 0, loop: false))
        result.ragdoll = RagdollSample(bones: bones, blendLocally: ragdoll.controller != nil && weight < 1)
        return result
    }
}

extension GLTFScene {
    /// Move the simulated joints of a pose to where their bodies are. Joints
    /// without a body keep their animated pose relative to their parent, so
    /// fingers and the like ride on the nearest simulated bone.
    func apply(_ ragdoll: RagdollSample, to local: inout [GLTFPose]) {
        guard let rig else { return }
        var held = [RagdollSample.Bone?](repeating: nil, count: rig.links.count)
        for bone in ragdoll.bones where held.indices.contains(bone.link) { held[bone.link] = bone }
        var frames: [GLTFAffine] = []
        frames.reserveCapacity(rig.links.count)
        for (i, link) in rig.links.enumerated() {
            let parent = link.parent < 0 ? GLTFAffine.identity : frames[link.parent]
            var frame = parent.applied(to: local[link.node].transform)
            if let bone = held[i], let inverse = try? parent.linearInverse() {
                var turn = (TrackRotation(bone.rotation) * TrackRotation(frame.decomposed.rotation).conjugate).normalized
                if turn.w < 0 { turn = TrackRotation(w: -turn.w, x: -turn.x, y: -turn.y, z: -turn.z) }
                // Resolve the whole physical chain before blending a keyed
                // exit. Blending each world position towards a rotated parent
                // independently shortens limbs halfway through a get-up.
                let amount: Float = ragdoll.blendLocally ? 1 : bone.weight
                var moved = frame.rotated(by: amount >= 1 ? turn : turn.scaled(Double(amount)))
                moved.t = mix(frame.t, bone.position, amount)
                let animated = local[link.node]
                var own = inverse.applied(to: moved)
                own.t = inverse.direction(moved.t - parent.t)
                local[link.node].setLocal(own)
                local[link.node].weights = animated.weights
                frame = parent.applied(to: local[link.node].transform)
                if ragdoll.blendLocally {
                    let physical = local[link.node]
                    let start = TrackRotation(animated.rotation)
                    var delta = (start.conjugate * TrackRotation(physical.rotation)).normalized
                    if delta.w < 0 { delta = TrackRotation(w: -delta.w, x: -delta.x, y: -delta.y, z: -delta.z) }
                    local[link.node].translation = mix(animated.translation, physical.translation, bone.weight)
                    local[link.node].rotation = (start * delta.scaled(Double(bone.weight))).normalized.gltf
                    local[link.node].scale = mix(animated.scale, physical.scale, bone.weight)
                }
            }
            frames.append(frame)
        }
    }
}
