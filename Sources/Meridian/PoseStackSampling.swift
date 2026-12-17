import Foundation

/// Evaluated layer: clip time and weight on this tick. Part of the pose key.
struct LayerSample: Hashable, Sendable {
    let clip: ClipSample
    let blend: PoseBlend
    let mask: PoseMask?
    let weight: Float
}

/// Evaluated joint keys as offsets from rest.
struct JointSample: Hashable, Sendable {
    let joint: String
    let blend: PoseBlend
    let rotation: V4?
    let translation, scale: V3?
    let weight: Float
}

/// A target in model space, or a joint of the posed actor resolved at bake time.
struct ResolvedTarget: Hashable, Sendable {
    var point: V3
    var rotation: V4?
    var joint: String?
    var offset: V3 = .zero
    var turn: V4 = V4(0, 0, 0, 1)
}

struct ConstraintSample: Hashable, Sendable {
    let kind: PoseConstraintKind
    let joint, root: String?
    let target: ResolvedTarget?
    let pole: ResolvedTarget?
    let axis, up: V3?
    let position, rotation: Bool
    let limits: [JointLimit]
    let iterations: Int
    let influence: Float
}

extension Curve {
    func weight(at tick: Int) -> Float { Float(min(1, max(0, value(at: Double(tick))))) }
}

extension Game {
    /// Stacks that follow other entities or the camera, or that play on a
    /// sequence clock, need the presented scene rather than the gameplay clock.
    var posesNeedPresentation: Bool {
        activeCutscene?.poses?.isEmpty == false || entities.values.contains { $0.poseStack?.needsScene == true || $0.poseStack?.follows.isEmpty == false }
    }
}

extension PoseClock {
    /// The entity's own world-clock stack, then the active sequence's.
    func stacks(for id: String, entity: Entity) -> [(stack: PoseStack, tick: Int)] {
        guard posing else { return [] }
        var list: [(PoseStack, Int)] = []
        if let stack = entity.poseStack { list.append((stack, worldTick)) }
        if let stack = shot?.poses?[id], let tick = playback?.tick { list.append((stack, tick)) }
        return list
    }

    /// Add layers, joint keys and constraints to a base sample.
    func stacked(_ base: PoseSample?, _ entity: Entity) -> PoseSample? {
        let stacks = stacks(for: entity.id, entity: entity), keys = ShapeKeySample.list(entity.shapeKeys)
        guard !stacks.isEmpty || !keys.isEmpty else { return base }
        var sample = base ?? PoseSample(current: ClipSample(clip: nil, time: 0, loop: false))
        sample.shapeKeys = keys
        var changed = !keys.isEmpty
        for (stack, tick) in stacks {
            for layer in stack.layers ?? [] {
                let weight = layer.weight?.weight(at: tick) ?? 1
                guard weight > 0 else { continue }
                let seconds = Float(Double(tick - (layer.start ?? 0)) / 60)
                let time = (layer.offset ?? 0) + seconds * (layer.speed ?? 1)
                sample.layers.append(LayerSample(clip: ClipSample(clip: layer.clip, time: time, loop: layer.loop ?? true),
                                                 blend: layer.blend ?? .override, mask: layer.mask, weight: weight))
                changed = true
            }
            for track in stack.joints ?? [] {
                let weight = track.weight?.weight(at: tick) ?? 1
                guard weight > 0 else { continue }
                let t = Double(tick)
                func vector(_ curves: [Curve]?) -> V3? { curves.map { c in V3(c.map { Float($0.value(at: t)) }) } }
                sample.keys.append(JointSample(joint: track.joint, blend: track.blend ?? .override,
                                               rotation: track.rotation.map { RotationSpline($0).value(at: t).gltf },
                                               translation: vector(track.translation), scale: vector(track.scale), weight: weight))
                changed = true
            }
            for constraint in stack.constraints ?? [] where constraint.joint != nil || constraint.kind == .limitRotation {
                let influence = constraint.influence?.weight(at: tick) ?? 1
                let target = constraint.target.flatMap { resolve($0, for: entity) }
                guard influence > 0, target != nil || constraint.kind == .limitRotation else { continue }
                sample.constraints.append(ConstraintSample(
                    kind: constraint.kind, joint: constraint.joint, root: constraint.root, target: target,
                    pole: constraint.pole.flatMap { resolve($0, for: entity) }, axis: constraint.axis, up: constraint.up,
                    position: constraint.position ?? true, rotation: constraint.rotation ?? true, limits: constraint.limits ?? [],
                    iterations: constraint.iterations ?? 16, influence: influence))
                changed = true
            }
        }
        return changed || base != nil ? sample : nil
    }

    /// The same clock with layers, joint keys and constraints switched off.
    var unposed: PoseClock {
        var clock = self
        clock.posing = false
        return clock
    }

    /// World position and orientation of a target, before this actor's stacks.
    func world(_ target: PoseTarget, for actor: Entity) -> (point: D3, rotation: TrackRotation)? {
        let offset = target.offset ?? .zero
        if target.camera != true && target.entity == nil {
            return target.joint == nil ? (offset, target.rotation) : nil
        }
        // A camera or entity can depend on this very actor's pose. Targets
        // are resolved one level deep: a nested request is unavailable, so a
        // cycle such as a hand holding a cup that follows the hand terminates.
        guard let game, !game.resolvingPoseTargets else { return nil }
        game.resolvingPoseTargets = true
        defer { game.resolvingPoseTargets = false }
        if target.camera == true {
            let eye = game.viewCamera
            return (eye.position + offset, TrackRotation(yaw: Double(eye.yaw), pitch: Double(eye.pitch), roll: 0))
        }
        guard let id = target.entity, let source = game.entities[id],
              let entity = id == actor.id ? actor : source.resolved(in: game.entities, models: game.assets.models, clock: self)
        else { return nil }
        var frame = (position: entity.position, rotation: TrackRotation(yaw: Double(entity.yaw), pitch: Double(entity.pitch ?? 0),
                                                                        roll: Double(entity.roll ?? 0)))
        if let joint = target.joint {
            guard let model = game.assets.models[entity.mesh], let rig = model.scene?.rig, let i = rig.byName[joint] else { return nil }
            let clock = self
            let sourceModel = entity.retarget.flatMap { game.assets.models[$0.source] }
            guard let delta = model.jointDelta(joint, animation: entity.animation, retarget: entity.retarget, source: sourceModel,
                                               time: Float(worldTick) / 60, sample: clock.sample(entity)) else { return nil }
            let posed = delta.applied(to: rig.links[i].world)
            let parts = posed.decomposed
            frame.position = entity.position + Basis(entity).rotate(D3(parts.translation * entity.scale))
            frame.rotation = frame.rotation * TrackRotation(parts.rotation)
        }
        return (frame.position + frame.rotation.rotate(offset), frame.rotation * target.rotation)
    }

    /// Express a target in the actor's model space.
    func resolve(_ target: PoseTarget, for actor: Entity) -> ResolvedTarget? {
        if target.entity == nil, target.camera != true, let joint = target.joint {
            return ResolvedTarget(point: .zero, joint: joint, offset: V3(target.offset ?? .zero), turn: target.rotation.gltf)
        }
        guard let (point, rotation) = world(target, for: actor) else { return nil }
        let basis = Basis(actor)
        // Subtract the two world origins first, as reaches do, to keep detail far from the origin.
        let local = V3(basis.inverse(point - actor.position) / D3(actor.scale))
        let frame = TrackRotation(yaw: Double(actor.yaw), pitch: Double(actor.pitch ?? 0), roll: Double(actor.roll ?? 0))
        return ResolvedTarget(point: local, rotation: (frame.conjugate * rotation).normalized.gltf)
    }

    /// Whole-entity copies, such as a prop following a hand, blend the
    /// entity's own transform towards the target's.
    func follow(_ entity: inout Entity) {
        guard entity.parent == nil else { return }
        for (stack, tick) in stacks(for: entity.id, entity: entity) {
            for c in stack.follows {
                let influence = c.influence?.weight(at: tick) ?? 1
                guard influence > 0, let target = c.target, let (point, rotation) = world(target, for: entity) else { continue }
                if c.position != false { entity.position += (point - entity.position) * Double(influence) }
                if c.rotation != false {
                    let own = TrackRotation(yaw: Double(entity.yaw), pitch: Double(entity.pitch ?? 0), roll: Double(entity.roll ?? 0))
                    let angles = own.slerp(rotation, Double(influence)).angles
                    entity.yaw = Float(angles[0])
                    entity.pitch = angles[1] == 0 ? nil : Float(angles[1])
                    entity.roll = angles[2] == 0 ? nil : Float(angles[2])
                }
            }
        }
    }
}
