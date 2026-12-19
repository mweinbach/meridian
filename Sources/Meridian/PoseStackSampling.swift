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
    var scale: V3 = V3(1, 1, 1)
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
    let scaleChannel: Bool
    let limits: [JointLimit]
    let iterations: Int
    let influence: Float
    let inverse: ConstraintTransform?
    let axes: [Bool]?
    let min, max: [Double]?
    let floorOffset: Double?
    let followCurve: Bool
    let pathPoint: V3?
    let pathRotation: V4?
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
    func stacks(for id: String, entity: Entity) -> [(stack: PoseStack, tick: Int, sequence: String?)] {
        guard posing else { return [] }
        var list: [(PoseStack, Int, String?)] = []
        if let stack = entity.poseStack { list.append((stack, worldTick, nil)) }
        if let stack = shot?.poses?[id], let playback { list.append((stack, playback.tick, playback.name)) }
        return list
    }

    private func isSkipped(_ entityID: String, sequence: String?, index: Int) -> Bool {
        !skippedConstraints.isEmpty && skippedConstraints.contains(SkippedConstraint(entity: entityID, sequence: sequence, index: index))
    }

    /// Add layers, joint keys and constraints to a base sample.
    func stacked(_ base: PoseSample?, _ entity: Entity) -> PoseSample? {
        let stacks = stacks(for: entity.id, entity: entity), keys = ShapeKeySample.list(entity.shapeKeys)
        guard !stacks.isEmpty || !keys.isEmpty else { return base }
        var sample = base ?? PoseSample(current: ClipSample(clip: nil, time: 0, loop: false))
        sample.shapeKeys = keys
        var changed = !keys.isEmpty
        for (stack, tick, sequenceName) in stacks {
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
            for (index, constraint) in (stack.constraints ?? []).enumerated() where !constraint.isWholeEntityConstraint {
                if isSkipped(entity.id, sequence: sequenceName, index: index) { continue }
                let influence = constraint.influence?.weight(at: tick) ?? 1
                guard influence > 0 else { continue }
                var resolvedTarget = constraint.target.flatMap { resolve($0, for: entity) }
                var deferredInverse: ConstraintTransform?
                var pathPoint: V3?
                var pathRotation: V4?
                switch constraint.kind {
                case .limitRotation, .limitLocation, .limitScale:
                    break
                case .floor:
                    if constraint.target == nil {
                        let basis = Basis(entity)
                        let invScale = D3(
                            abs(Double(entity.scale.x)) > 1e-12 ? 1 / Double(entity.scale.x) : 0,
                            abs(Double(entity.scale.y)) > 1e-12 ? 1 / Double(entity.scale.y) : 0,
                            abs(Double(entity.scale.z)) > 1e-12 ? 1 / Double(entity.scale.z) : 0
                        )
                        let worldNormal = D3(normalized(constraint.axis ?? V3(0, 1, 0)))
                        let offset = constraint.floorOffset ?? 0
                        let shifted = basis.inverse(worldNormal * offset - entity.position) * invScale
                        let rot = entity.rotation.conjugate
                        let q = V4(Float(rot.x), Float(rot.y), Float(rot.z), Float(rot.w))
                        resolvedTarget = ResolvedTarget(point: V3(shifted), rotation: q, scale: V3(1, 1, 1))
                    } else if resolvedTarget == nil {
                        continue
                    } else if let rt = resolvedTarget, rt.joint == nil, let worldTarget = constraint.target.flatMap({ worldTransform($0, for: entity) }) {
                        let worldNormal = worldTarget.quaternion.rotate(D3(normalized(constraint.axis ?? V3(0, 1, 0))))
                        let worldPoint = worldTarget.translation + worldNormal * (constraint.floorOffset ?? 0)
                        let basis = Basis(entity)
                        let localPoint = V3(basis.inverse(worldPoint - entity.position) / D3(entity.scale))
                        let localRot = (entity.rotation.conjugate * worldTarget.quaternion).normalized ?? .identity
                        let q = V4(Float(localRot.x), Float(localRot.y), Float(localRot.z), Float(localRot.w))
                        resolvedTarget = ResolvedTarget(point: localPoint, rotation: q, scale: rt.scale)
                    }
                case .childOf:
                    guard let rawTarget = constraint.target else { continue }
                    if rawTarget.entity == nil && rawTarget.camera != true && rawTarget.joint != nil {
                        guard resolvedTarget != nil else { continue }
                        deferredInverse = constraint.inverse
                    } else {
                        guard let parentWorld = worldTransform(rawTarget, for: entity) else { continue }
                        let goalWorld = parentWorld.applied(to: constraint.inverse ?? .identity)
                        resolvedTarget = worldToModel(goalWorld, actor: entity)
                        deferredInverse = nil
                    }
                case .followPath:
                    guard let curveName = constraint.curve,
                          let spline = game?.assets.shapes[curveName]?.curve?.splines.first else { continue }
                    let rawOffset = constraint.offset?.value(at: Double(tick)) ?? 0
                    let sampled = PoseConstraint.sampleSpline(spline, offset: rawOffset, loop: constraint.loop == true)
                    let localAxis = D3(constraint.axis ?? V3(0, 0, 1))
                    let localUp = D3(constraint.up ?? V3(0, 1, 0))
                    if let rawTarget = constraint.target, rawTarget.entity == nil && rawTarget.camera != true && rawTarget.joint != nil {
                        guard resolvedTarget != nil else { continue }
                        let rot = PoseConstraint.tangentOrientation(forward: sampled.tangent, localAxis: localAxis, localUp: localUp)
                        pathPoint = V3(sampled.point)
                        pathRotation = V4(Float(rot.x), Float(rot.y), Float(rot.z), Float(rot.w))
                    } else {
                        let worldPos: D3
                        let worldTan: D3
                        if let rawTarget = constraint.target {
                            guard let anchor = worldTransform(rawTarget, for: entity) else { continue }
                            let scaledPt = D3(sampled.point.x * anchor.factors.x,
                                              sampled.point.y * anchor.factors.y,
                                              sampled.point.z * anchor.factors.z)
                            worldPos = anchor.translation + anchor.quaternion.rotate(scaledPt)
                            worldTan = anchor.quaternion.rotate(sampled.tangent)
                        } else {
                            worldPos = sampled.point
                            worldTan = sampled.tangent
                        }
                        let worldRot = PoseConstraint.tangentOrientation(forward: worldTan, localAxis: localAxis, localUp: localUp)
                        let modelGoal = worldToModel(ConstraintTransform(translation: worldPos, quaternion: worldRot), actor: entity)
                        pathPoint = modelGoal.point
                        pathRotation = modelGoal.rotation
                        resolvedTarget = nil
                    }
                case .chain, .aim, .copyTransform, .copyScale:
                    guard resolvedTarget != nil else { continue }
                }
                let effectiveFloorOffset: Double? = (constraint.kind == .floor && resolvedTarget?.joint == nil) ? 0 : constraint.floorOffset
                sample.constraints.append(ConstraintSample(
                    kind: constraint.kind, joint: constraint.joint, root: constraint.root, target: resolvedTarget,
                    pole: constraint.pole.flatMap { resolve($0, for: entity) }, axis: constraint.axis, up: constraint.up,
                    position: constraint.position ?? true, rotation: constraint.rotation ?? true,
                    scaleChannel: constraint.scale ?? true, limits: constraint.limits ?? [],
                    iterations: constraint.iterations ?? 16, influence: influence, inverse: deferredInverse,
                    axes: constraint.axes, min: constraint.min, max: constraint.max,
                    floorOffset: effectiveFloorOffset, followCurve: constraint.followCurve ?? true,
                    pathPoint: pathPoint, pathRotation: pathRotation))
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

    /// Full world transform (position, double-precision rotation, scale) of a target.
    func worldTransform(_ target: PoseTarget, for actor: Entity) -> ConstraintTransform? {
        let offset = target.offset ?? .zero
        if target.camera != true && target.entity == nil {
            return target.joint == nil ? ConstraintTransform(translation: offset, quaternion: target.quaternion) : nil
        }
        // A camera or entity can depend on this very actor's pose. Targets
        // are resolved one level deep: a nested request is unavailable, so a
        // cycle such as a hand holding a cup that follows the hand terminates.
        guard let game, !game.resolvingPoseTargets else { return nil }
        game.resolvingPoseTargets = true
        defer { game.resolvingPoseTargets = false }
        if target.camera == true {
            let eye: Camera
            if let shot, let playback, game.playback != playback {
                eye = game.sequenceCamera(shot, at: playback.tick, pinned: playback.shot, fraction: fraction)
            } else {
                eye = game.viewCamera
            }
            let camRot = Quaternion(pitch: Double(eye.pitch), yaw: Double(eye.yaw), roll: Double(eye.roll ?? 0)).normalized ?? .identity
            let pos = eye.position + camRot.rotate(offset)
            let rot = (camRot * target.quaternion).normalized ?? camRot
            return ConstraintTransform(translation: pos, quaternion: rot)
        }
        guard let id = target.entity, let source = game.entities[id],
              let entity = id == actor.id ? actor : source.resolved(in: game.entities, models: game.assets.models, clock: self)
        else { return nil }
        var pos = entity.position
        var rot = entity.rotation
        var scale = D3(entity.scale)
        if let joint = target.joint {
            guard let model = game.assets.models[entity.mesh], let rig = model.scene?.rig, let i = rig.byName[joint] else { return nil }
            let sourceModel = entity.retarget.flatMap { game.assets.models[$0.source] }
            guard let delta = model.jointDelta(joint, animation: entity.animation, retarget: entity.retarget, source: sourceModel,
                                               time: Float(worldTick) / 60, sample: sample(entity)) else { return nil }
            let posed = delta.applied(to: rig.links[i].world)
            let parts = posed.decomposed
            let scaledT = D3(parts.translation) * D3(entity.scale)
            pos = entity.position + Basis(entity).rotate(scaledT)
            let jRot = Quaternion(x: Double(parts.rotation.x), y: Double(parts.rotation.y),
                                  z: Double(parts.rotation.z), w: Double(parts.rotation.w)).normalized ?? .identity
            rot = (rot * jRot).normalized ?? rot
            scale = D3(Double(parts.scale.x * entity.scale.x),
                       Double(parts.scale.y * entity.scale.y),
                       Double(parts.scale.z * entity.scale.z))
        }
        let outPos = pos + rot.rotate(offset)
        let outRot = (rot * target.quaternion).normalized ?? rot
        return ConstraintTransform(translation: outPos, quaternion: outRot, scale: scale)
    }

    /// World position and orientation of a target, before this actor's stacks.
    func world(_ target: PoseTarget, for actor: Entity) -> (point: D3, rotation: TrackRotation)? {
        guard let transform = worldTransform(target, for: actor) else { return nil }
        let q = transform.quaternion
        return (transform.translation, TrackRotation(w: q.w, x: q.x, y: q.y, z: q.z).normalized)
    }

    func worldToModel(_ world: ConstraintTransform, actor: Entity) -> ResolvedTarget {
        let basis = Basis(actor)
        // Subtract the two world origins first, as reaches do, to keep detail far from the origin.
        let s = D3(actor.scale)
        let invS = D3(abs(s.x) > 1e-12 ? 1 / s.x : 0, abs(s.y) > 1e-12 ? 1 / s.y : 0, abs(s.z) > 1e-12 ? 1 / s.z : 0)
        let local = V3(basis.inverse(world.translation - actor.position) * invS)
        let localRot = (actor.rotation.conjugate * world.quaternion).normalized ?? .identity
        let localScale = V3(world.factors * invS)
        return ResolvedTarget(point: local,
                              rotation: V4(Float(localRot.x), Float(localRot.y), Float(localRot.z), Float(localRot.w)),
                              scale: localScale)
    }

    /// Express a target in the actor's model space.
    func resolve(_ target: PoseTarget, for actor: Entity) -> ResolvedTarget? {
        if target.entity == nil, target.camera != true, let joint = target.joint {
            return ResolvedTarget(point: .zero, joint: joint, offset: V3(target.offset ?? .zero), turn: target.rotation.gltf)
        }
        guard let transform = worldTransform(target, for: actor) else { return nil }
        return worldToModel(transform, actor: actor)
    }

    /// Whole-entity constraints, such as a prop following a hand, `childOf`,
    /// `copyScale`, `limitLocation`, `limitScale`, `floor`, and `followPath`.
    func follow(_ entity: inout Entity) {
        guard entity.parent == nil else { return }
        for (stack, tick, sequenceName) in stacks(for: entity.id, entity: entity) {
            for (index, c) in (stack.constraints ?? []).enumerated() where c.isWholeEntityConstraint {
                if isSkipped(entity.id, sequence: sequenceName, index: index) { continue }
                let influence = Double(c.influence?.weight(at: tick) ?? 1)
                guard influence > 0 else { continue }
                switch c.kind {
                case .copyTransform:
                    guard let target = c.target, let (point, rotation) = world(target, for: entity) else { continue }
                    if c.position != false { entity.position += (point - entity.position) * influence }
                    if c.rotation != false {
                        let own = TrackRotation(yaw: Double(entity.yaw), pitch: Double(entity.pitch ?? 0), roll: Double(entity.roll ?? 0))
                        let angles = own.slerp(rotation, influence).angles
                        entity.yaw = Float(angles[0])
                        entity.pitch = angles[1] == 0 ? nil : Float(angles[1])
                        entity.roll = angles[2] == 0 ? nil : Float(angles[2])
                    }
                case .childOf:
                    guard let target = c.target, let parentWorld = worldTransform(target, for: entity) else { continue }
                    let goal = parentWorld.applied(to: c.inverse ?? .identity)
                    if c.position != false {
                        entity.position = influence >= 1 ? goal.translation
                            : entity.position + (goal.translation - entity.position) * influence
                    }
                    if c.rotation != false {
                        let own = entity.rotation
                        entity.orientation = influence >= 1 ? goal.quaternion : own.slerp(to: goal.quaternion, influence)
                    }
                    if c.scale != false {
                        let own = D3(entity.scale)
                        let next = influence >= 1 ? goal.factors : own + (goal.factors - own) * influence
                        entity.scale = Self.clampedEntityScale(next)
                    }
                case .copyScale:
                    guard let target = c.target, let goal = worldTransform(target, for: entity) else { continue }
                    let mask = c.axes ?? [true, true, true]
                    var next = D3(entity.scale)
                    let want = goal.factors
                    for k in 0..<3 where mask[k] {
                        next[k] = next[k] + (want[k] - next[k]) * influence
                    }
                    entity.scale = Self.clampedEntityScale(next)
                case .limitLocation:
                    var clamped = entity.position
                    if let lo = c.min {
                        for k in 0..<3 { clamped[k] = Swift.max(clamped[k], lo[k]) }
                    }
                    if let hi = c.max {
                        for k in 0..<3 { clamped[k] = Swift.min(clamped[k], hi[k]) }
                    }
                    entity.position = entity.position + (clamped - entity.position) * influence
                case .limitScale:
                    var clamped = D3(entity.scale)
                    if let lo = c.min {
                        for k in 0..<3 { clamped[k] = Swift.max(clamped[k], lo[k]) }
                    }
                    if let hi = c.max {
                        for k in 0..<3 { clamped[k] = Swift.min(clamped[k], hi[k]) }
                    }
                    let next = D3(entity.scale) + (clamped - D3(entity.scale)) * influence
                    entity.scale = Self.clampedEntityScale(next)
                case .floor:
                    let localNormal = D3(normalized(c.axis ?? V3(0, 1, 0)))
                    let origin: D3
                    let normal: D3
                    if let target = c.target {
                        guard let plane = worldTransform(target, for: entity) else { continue }
                        origin = plane.translation
                        normal = plane.quaternion.rotate(localNormal)
                    } else {
                        origin = .zero
                        normal = localNormal
                    }
                    let offset = c.floorOffset ?? 0
                    let signed = ((entity.position - origin) * normal).sum()
                    if signed < offset {
                        let pushed = entity.position + normal * (offset - signed)
                        entity.position = entity.position + (pushed - entity.position) * influence
                    }
                case .followPath:
                    guard let curveName = c.curve,
                          let spline = game?.assets.shapes[curveName]?.curve?.splines.first else { continue }
                    let rawOffset = c.offset?.value(at: Double(tick) + fraction) ?? 0
                    let sampled = PoseConstraint.sampleSpline(spline, offset: rawOffset, loop: c.loop == true)
                    let goalPos: D3
                    let goalTan: D3
                    if let target = c.target {
                        guard let anchor = worldTransform(target, for: entity) else { continue }
                        let scaledPt = D3(sampled.point.x * anchor.factors.x,
                                          sampled.point.y * anchor.factors.y,
                                          sampled.point.z * anchor.factors.z)
                        goalPos = anchor.translation + anchor.quaternion.rotate(scaledPt)
                        goalTan = anchor.quaternion.rotate(sampled.tangent)
                    } else {
                        goalPos = sampled.point
                        goalTan = sampled.tangent
                    }
                    entity.position = entity.position + (goalPos - entity.position) * influence
                    if c.followCurve != false {
                        let localAxis = D3(c.axis ?? V3(0, 0, 1))
                        let localUp = D3(c.up ?? V3(0, 1, 0))
                        let goalRot = PoseConstraint.tangentOrientation(forward: goalTan, localAxis: localAxis, localUp: localUp)
                        let own = entity.rotation
                        entity.orientation = influence >= 1 ? goalRot : own.slerp(to: goalRot, influence)
                    }
                case .chain, .aim, .limitRotation:
                    break
                }
            }
        }
    }

    private static func clampedEntityScale(_ v: D3) -> V3 {
        let x = Swift.min(1e9, Swift.max(0.000001, v.x.isFinite ? v.x : 1))
        let y = Swift.min(1e9, Swift.max(0.000001, v.y.isFinite ? v.y : 1))
        let z = Swift.min(1e9, Swift.max(0.000001, v.z.isFinite ? v.z : 1))
        return V3(Float(x), Float(y), Float(z))
    }
}
