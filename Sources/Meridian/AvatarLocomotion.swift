import Foundation

extension Game {
    public var locomotionReport: LocomotionReport? { locomotionPlayer?.report }

    /// Validate and bake before touching the existing binding or its clock.
    public func setLocomotion(_ graph: LocomotionGraph?) throws {
        guard var binding = avatar else { throw TrackError("Bind a player with avatar before setting locomotion") }
        binding.locomotion = graph
        try setAvatar(binding)
    }

    static func makeLocomotion(_ binding: PlayerAvatar?, in actors: [String: Entity], assets: Assets,
                               saved: LocomotionCursor? = nil) throws -> LocomotionPlayer? {
        guard let binding, let graph = binding.locomotion else {
            if saved != nil { throw TrackError("Locomotion playback has no avatar graph") }
            return nil
        }
        guard let actor = actors[binding.entity], let model = assets.models[actor.mesh] else {
            throw TrackError("Locomotion needs a model on \(binding.entity)")
        }
        var player = try LocomotionPlayer(graph, on: model, leftFoot: binding.leftFoot, rightFoot: binding.rightFoot)
        if let saved { try player.restore(saved) }
        return player
    }

    /// A same-name curve replacement can change every feature in the index.
    /// Rebuild before publishing the new library and discard stale matches.
    func updatedLocomotion(using proposed: Assets) throws -> LocomotionPlayer? {
        guard let avatar, avatar.locomotion != nil else { return nil }
        try avatar.validate(entities[avatar.entity], assets: proposed)
        return try Self.makeLocomotion(avatar, in: entities, assets: proposed)
    }

    /// Capture the actual mixed contact once, at the simulation tick. Keep
    /// it in world space through steering and crossfades, including support
    /// motion. Sampling a view never chooses or advances a plant.
    func updateLocomotionPlant(_ motion: inout LocomotionPlayer, player: CharacterController, carry: D3) {
        let left = motion.cursor.phase >= 0.5
        let stance = motion.cursor.phase - (left ? 0.5 : 0)
        guard let avatar, avatar.groundFeet == true, player.grounded, stance < 0.34, motion.stride != nil,
              var actor = entities[avatar.entity], let scene = assets.models[actor.mesh]?.scene, let rig = scene.rig,
              let name = left ? avatar.leftFoot : avatar.rightFoot, let end = rig.byName[name] else {
            motion.cursor.plant = nil
            return
        }
        if motion.cursor.plant?.left == left {
            motion.cursor.plant?.point += carry
            return
        }
        guard let local = try? scene.sampled(motion.sample) else { motion.cursor.plant = nil; return }
        let ankle = LimbPose(rig, local: local).frames[end].t
        actor.yaw = (player.gait.heading ?? camera.yaw) + avatar.yawOffset
        let world = player.feet + Basis(actor).rotate(D3(ankle * actor.scale))
        motion.cursor.plant = .init(left: left, point: world)
    }
}

extension LocomotionPlayer {
    /// Sample an independent actor without a player controller or world
    /// clock. The host supplies placement and steps the graph at 60 Hz.
    public func parts(on model: Model) throws -> [Model.Part] {
        let scene = try sourceScene(model)
        return try scene.bake(local: scene.sampled(sample), rest: model.parts)
    }

    private func sourceScene(_ model: Model) throws -> GLTFScene {
        guard let scene = model.scene, scene.rig?.plans === library.rigIdentity else {
            throw TrackError("Rebuild the locomotion index for this rig")
        }
        return scene
    }

    /// Inspector preview through the same local-pose sampler as mesh skinning.
    /// Keep the source rig bound to the index so a stale selection cannot
    /// sample another model's node numbers.
    package func previewBones(on model: Model) throws -> [(V3, V3)] {
        let scene = try sourceScene(model)
        guard let rig = scene.rig else { throw TrackError("Preview needs a skinned actor") }
        let pose = try LimbPose(rig, local: scene.sampled(sample))
        return rig.links.indices.compactMap { i in
            let parent = rig.links[i].parent
            return parent >= 0 ? (pose.frames[parent].t, pose.frames[i].t) : nil
        }
    }

    public mutating func restart() {
        let initial = library.graph.initial
        cursor = LocomotionCursor(active: .init(state: initial))
        enter(initial, source: nil)
    }

    mutating func advance(from before: CharacterController, to after: CharacterController, carry: D3, moving: Bool) {
        let delta = after.feet - before.feet - carry
        let heading = after.gait.heading ?? 0, old = before.gait.heading ?? heading
        let turn = (heading - old).remainder(dividingBy: 2 * .pi) * 60
        let x = moving ? Float(delta.x * 60) : 0
        let z = moving ? Float(delta.z * 60) : 0
        let sine = sinf(heading), cosine = cosf(heading)
        let input = LocomotionInput(forward: x * sine - z * cosine, lateral: x * cosine + z * sine, turn: turn,
                                    grounded: after.grounded, swimming: after.swimming)
        advance(input)
    }
}
