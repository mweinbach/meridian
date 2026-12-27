import Foundation

/// An actor can follow another actor's origin even if their joints depend
/// on one another. Keep the two evaluations separate on the current path.
enum PoseDependency: Hashable, Sendable {
    case transform(String), joints(String), camera
}

/// Evaluated layer: clip time and weight on this tick. Part of the pose key.
struct LayerSample: Hashable, Sendable {
    let clip: String
    let sourceTick: Double
    let loop: Bool
    let trimFrom, trimTo: Double?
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
    let extended: ExtendedConstraintSample?
}

extension Curve {
    func weight(at tick: Double) -> Float { Float(min(1, max(0, value(at: tick)))) }
}

extension PoseLayer {
    func sample(at tick: Double) -> LayerSample? {
        guard muted != true else { return nil }
        var factor: Float = 1
        if let first = inTick, let last = outTick {
            let age = tick - Double(first), remaining = Double(last) - tick
            guard age >= 0, remaining >= 0 else { return nil }
            if endExclusive == true && remaining == 0 { return nil }
            if let rise = blendIn, rise > 0 { factor = min(factor, Float((tick - Double(fadeFrom ?? first)) / Double(rise))) }
            if let fall = blendOut, fall > 0 { factor = min(factor, Float((Double(fadeTo ?? last) - tick) / Double(fall))) }
        }
        factor *= weight?.weight(at: tick) ?? 1
        guard factor > 0 else { return nil }
        let local = (tick - Double(start ?? inTick ?? 0)) * Double(speed ?? 1) + Double(offset ?? 0) * 60
        return LayerSample(clip: clip, sourceTick: local, loop: loops, trimFrom: trimFrom, trimTo: trimTo,
                           blend: blend ?? .override, mask: mask, weight: factor)
    }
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
    func stacks(for id: String, entity: Entity) -> [(stack: PoseStack, tick: Double, sequence: String?)] {
        guard posing else { return [] }
        var list: [(PoseStack, Double, String?)] = []
        if let stack = entity.poseStack { list.append((stack, Double(worldTick) + fraction, nil)) }
        if let stack = shot?.poses?[id], let playback { list.append((stack, Double(playback.tick) + fraction, playback.name)) }
        return list
    }

    private func isSkipped(_ entityID: String, sequence: String?, index: Int) -> Bool {
        !skippedConstraints.isEmpty && skippedConstraints.contains(SkippedConstraint(entity: entityID, sequence: sequence, index: index))
    }

    /// Add layers, joint keys, active joint drivers and constraints to a base sample.
    func stacked(_ base: PoseSample?, _ entity: Entity) -> PoseSample? {
        let stacks = stacks(for: entity.id, entity: entity), keys = ShapeKeySample.list(entity.shapeKeys)
        let drivenMap = game?.driverStage?.joints[entity.id]
        let driverJoints: [DriverJointSample] = drivenMap.map { map in
            map.keys.sorted().map { map[$0]! }
        } ?? []
        guard !stacks.isEmpty || !keys.isEmpty || !driverJoints.isEmpty else { return base }
        let dependency = PoseDependency.joints(entity.id)
        if let game, !game.resolvingPoseTargets.insert(dependency).inserted { return base }
        defer { game?.resolvingPoseTargets.remove(dependency) }
        var sample = base ?? PoseSample(current: ClipSample(clip: nil, time: 0, loop: false))
        sample.shapeKeys = keys
        sample.driverJoints = driverJoints
        var changed = !keys.isEmpty || !driverJoints.isEmpty
        for (stack, tick, sequenceName) in stacks {
            if let rig = stack.controlRig {
                for group in rig.groups {
                    if let key = group.sample(at: tick) {
                        sample.controls.append(CharacterControlSample(part: group.part, joints: group.joints, key: key))
                        changed = true
                    }
                }
            }
            for layer in stack.layers ?? [] {
                guard let evaluated = layer.sample(at: tick) else { continue }
                sample.layers.append(evaluated)
                changed = true
            }
            for track in stack.joints ?? [] {
                let weight = track.weight?.weight(at: tick) ?? 1
                guard weight > 0 else { continue }
                func vector(_ curves: [Curve]?) -> V3? { curves.map { c in V3(c.map { Float($0.value(at: tick)) }) } }
                sample.keys.append(JointSample(joint: track.joint, blend: track.blend ?? .override,
                                               rotation: track.rotation.map { RotationSpline($0).value(at: tick).gltf },
                                               translation: vector(track.translation), scale: vector(track.scale), weight: weight))
                changed = true
            }
            for (index, constraint) in (stack.constraints ?? []).enumerated() where !constraint.isWholeEntityConstraint {
                if isSkipped(entity.id, sequence: sequenceName, index: index) { continue }
                let influence = constraint.influence?.weight(at: tick) ?? 1
                guard influence > 0 else { continue }
                // Several solvers need the same target in two spaces. Resolve
                // its dependency chain once, including any animated joint.
                let localCopy = constraint.targetSpace == .local && (constraint.kind == .copyLocation || constraint.kind == .copyRotation)
                let targetTransform = constraint.target.flatMap { target in
                    localCopy ? localTransform(target, for: entity) : worldTransform(target, for: entity)
                }
                var resolvedTarget = constraint.target.flatMap { resolve($0, world: targetTransform, for: entity) }
                var deferredInverse: ConstraintTransform?
                var pathPoint: V3?
                var pathRotation: V4?
                var extended: ExtendedConstraintSample?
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
                    } else if let rt = resolvedTarget, rt.joint == nil, let worldTarget = targetTransform {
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
                        guard let parentWorld = targetTransform else { continue }
                        let goalWorld = parentWorld.applied(to: constraint.inverse ?? .identity)
                        resolvedTarget = worldToModel(goalWorld, actor: entity)
                        deferredInverse = nil
                    }
                case .followPath:
                    guard let curveName = constraint.curve,
                          let spline = game?.assets.shapes[curveName]?.curve?.splines.first else { continue }
                    let rawOffset = constraint.offset?.value(at: tick) ?? 0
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
                        if constraint.target != nil {
                            guard let anchor = targetTransform else { continue }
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
                case .copyLocation, .copyRotation, .limitDistance, .dampedTrack, .stretchTo:
                    guard resolvedTarget != nil else { continue }
                    extended = sampleExtendedConstraint(constraint, transform: targetTransform, actor: entity)
                case .splineIK:
                    guard let ext = sampleSplineIK(constraint, actor: entity, world: targetTransform, resolvedTarget: &resolvedTarget) else { continue }
                    extended = ext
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
                    pathPoint: pathPoint, pathRotation: pathRotation, extended: extended))
                changed = true
            }
            if sequenceName == nil { sample.worldConstraintCount = sample.constraints.count }
        }
        // A planted hand on the world stack also sees torso motion authored by the shot.
        if sample.controls.count > 1 {
            let order = CharacterPart.allCases
            sample.controls.sort { order.firstIndex(of: $0.part)! < order.firstIndex(of: $1.part)! }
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
        guard let game else { return nil }
        if target.camera == true {
            guard game.resolvingPoseTargets.insert(.camera).inserted else { return nil }
            defer { game.resolvingPoseTargets.remove(.camera) }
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
        guard let id = target.entity, canResolve(id, joint: target.joint, in: game), let source = game.entities[id],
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

    /// Ignore only the edge that would reenter an active evaluation. A sibling
    /// constraint may still use the same target after that evaluation returns.
    private func canResolve(_ id: String, joint: String?, in game: Game) -> Bool {
        !game.resolvingPoseTargets.contains(.transform(id))
            && (joint == nil || !game.resolvingPoseTargets.contains(.joints(id)))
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
        resolve(target, world: worldTransform(target, for: actor), for: actor)
    }

    private func resolve(_ target: PoseTarget, world: ConstraintTransform?, for actor: Entity) -> ResolvedTarget? {
        if target.entity == nil, target.camera != true, let joint = target.joint {
            return ResolvedTarget(point: .zero, joint: joint, offset: V3(target.offset ?? .zero), turn: target.rotation.gltf)
        }
        return world.map { worldToModel($0, actor: actor) }
    }

    /// Whole-entity constraints, such as a prop following a hand, `childOf`,
    /// `copyScale`, `limitLocation`, `limitScale`, `floor`, and `followPath`.
    func follow(_ entity: inout Entity) {
        guard entity.parent == nil else { return }
        let stacks = stacks(for: entity.id, entity: entity)
        guard !stacks.isEmpty else { return }
        let dependency = PoseDependency.transform(entity.id)
        if let game, !game.resolvingPoseTargets.insert(dependency).inserted { return }
        defer { game?.resolvingPoseTargets.remove(dependency) }
        for (stack, tick, sequenceName) in stacks {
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
                    let rawOffset = c.offset?.value(at: tick) ?? 0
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
                case .copyLocation:
                    guard let target = c.target else { continue }
                    let tSpace = c.targetSpace ?? .world
                    guard let tTransform = (tSpace == .local ? localTransform(target, for: entity) : worldTransform(target, for: entity)) else { continue }
                    let goal = ExtendedConstraintMath.copyLocation(
                        owner: entity.position, target: tTransform.translation,
                        use: (c.useX ?? true, c.useY ?? true, c.useZ ?? true),
                        invert: (c.invertX ?? false, c.invertY ?? false, c.invertZ ?? false),
                        offset: c.useOffset == true
                    )
                    entity.position = entity.position + (goal - entity.position) * influence
                case .copyRotation:
                    guard let target = c.target else { continue }
                    let tSpace = c.targetSpace ?? .world
                    guard let tTransform = (tSpace == .local ? localTransform(target, for: entity) : worldTransform(target, for: entity)) else { continue }
                    let own = entity.rotation
                    let goal = ExtendedConstraintMath.copyRotation(
                        owner: own, target: tTransform.quaternion,
                        use: (c.useX ?? true, c.useY ?? true, c.useZ ?? true),
                        invert: (c.invertX ?? false, c.invertY ?? false, c.invertZ ?? false),
                        offset: c.useOffset == true
                    )
                    entity.orientation = influence >= 1 ? goal : own.slerp(to: goal, influence)
                case .limitDistance:
                    guard let target = c.target, let dist = c.distance, let tWorld = worldTransform(target, for: entity) else { continue }
                    if let clamped = ExtendedConstraintMath.limitDistance(owner: entity.position, target: tWorld.translation,
                                                                          distance: dist, mode: c.limitMode ?? .inside) {
                        entity.position = entity.position + (clamped - entity.position) * influence
                    }
                case .dampedTrack:
                    guard let target = c.target, let tWorld = worldTransform(target, for: entity) else { continue }
                    let localAxis = D3(c.trackAxis.flatMap(PoseConstraint.cardinalAxis) ?? V3(0, 1, 0))
                    let own = entity.rotation
                    let current = own.rotate(localAxis)
                    let want = tWorld.translation - entity.position
                    guard ExtendedConstraintMath.norm(want) > 1e-12 else { continue }
                    let swing = PoseConstraint.minimalSwing(from: current, to: want)
                    let goal = (swing * own).normalized ?? own
                    entity.orientation = influence >= 1 ? goal : own.slerp(to: goal, influence)
                case .stretchTo:
                    guard let target = c.target, let tWorld = worldTransform(target, for: entity) else { continue }
                    let own = entity.rotation
                    let want = tWorld.translation - entity.position
                    let dist = ExtendedConstraintMath.norm(want)
                    if dist > 1e-12 {
                        let swing = PoseConstraint.minimalSwing(from: own.rotate(D3(0, 1, 0)), to: want)
                        let goal = (swing * own).normalized ?? own
                        entity.orientation = influence >= 1 ? goal : own.slerp(to: goal, influence)
                    }
                    let restLen = c.restLength ?? 1.0
                    let factors = ExtendedConstraintMath.stretchFactors(
                        distance: dist, restLength: restLen, mode: c.volumeMode ?? .xz,
                        variation: c.volumeVariation ?? 1.0, bulgeMin: c.bulgeMin, bulgeMax: c.bulgeMax
                    )
                    let baseScale = D3(entity.scale)
                    let wantScale = D3(baseScale.x * factors.x, baseScale.y * factors.y, baseScale.z * factors.z)
                    let nextScale = influence >= 1 ? wantScale : baseScale + (wantScale - baseScale) * influence
                    entity.scale = Self.clampedEntityScale(nextScale)
                case .chain, .aim, .limitRotation, .splineIK:
                    break
                }
            }
        }
    }

    /// Local transform of a target (pre-parent transform for entities, local offset from rest for joints).
    private func localTransform(_ target: PoseTarget, for actor: Entity) -> ConstraintTransform? {
        let offset = target.offset ?? .zero
        if target.camera != true && target.entity == nil {
            return target.joint == nil ? ConstraintTransform(translation: offset, quaternion: target.quaternion) : nil
        }
        if target.camera == true { return worldTransform(target, for: actor) }
        guard let game, let id = target.entity, canResolve(id, joint: target.joint, in: game),
              var entity = game.entities[id] else { return nil }
        if id != actor.id { place(&entity) } else { entity = actor }
        if let joint = target.joint {
            guard let model = game.assets.models[entity.mesh], let scene = model.scene,
                  let rig = scene.rig, let idx = rig.byName[joint] else { return nil }
            let node = rig.links[idx].node
            let local: [GLTFPose]
            if let s = sample(entity) {
                let binding = entity.retarget
                let from = binding.flatMap { game.assets.models[$0.source] }
                local = (try? model.pose(s, binding: binding, source: from)) ?? scene.poses
            } else {
                local = scene.poses
            }
            var posed = local[node]
            if posed.matrix != nil && scene.poses[node].matrix == nil { posed.setLocal(posed.transform) }
            let trans = D3(posed.translation - scene.poses[node].translation) + offset
            let restQ = ExtendedConstraintMath.unpack(scene.poses[node].rotation)
            let posedQ = ExtendedConstraintMath.unpack(posed.rotation)
            let rot = (restQ.conjugate * posedQ * target.quaternion).normalized ?? .identity
            return ConstraintTransform(translation: trans, quaternion: rot)
        }
        return ConstraintTransform(translation: entity.position + offset,
                                   quaternion: (entity.rotation * target.quaternion).normalized ?? entity.rotation,
                                   scale: D3(entity.scale))
    }

    private func sampleExtendedConstraint(_ c: PoseConstraint, transform: ConstraintTransform?,
                                          actor: Entity) -> ExtendedConstraintSample {
        var ext = ExtendedConstraintSample()
        ext.useX = c.useX ?? true
        ext.useY = c.useY ?? true
        ext.useZ = c.useZ ?? true
        ext.invertX = c.invertX ?? false
        ext.invertY = c.invertY ?? false
        ext.invertZ = c.invertZ ?? false
        ext.useOffset = c.useOffset == true
        ext.ownerSpace = c.ownerSpace ?? .world
        ext.targetSpace = c.targetSpace ?? .world
        ext.distance = c.distance ?? 0
        ext.limitMode = c.limitMode ?? .inside
        ext.trackAxis = c.trackAxis.flatMap(PoseConstraint.cardinalAxis) ?? V3(0, 1, 0)
        ext.restLength = c.restLength
        ext.volumeMode = c.volumeMode ?? .xz
        ext.volumeVariation = c.volumeVariation ?? 1.0
        ext.bulgeMin = c.bulgeMin
        ext.bulgeMax = c.bulgeMax
        if c.kind == .copyLocation || c.kind == .copyRotation || c.kind == .limitDistance {
            ext.actorPosition = actor.position
            ext.actorRotation = ExtendedConstraintMath.pack(actor.rotation)
            ext.actorScale = D3(actor.scale)
            if let transform {
                if ext.targetSpace == .local {
                    ext.targetLocalPosition = transform.translation
                    ext.targetLocalRotation = ExtendedConstraintMath.pack(transform.quaternion)
                } else {
                    ext.targetWorldPosition = transform.translation
                    ext.targetWorldRotation = ExtendedConstraintMath.pack(transform.quaternion)
                }
            }
        }
        return ext
    }

    private func sampleSplineIK(_ c: PoseConstraint, actor: Entity, world: ConstraintTransform?,
                                resolvedTarget: inout ResolvedTarget?) -> ExtendedConstraintSample? {
        guard let curveName = c.curve,
              let spline = game?.assets.shapes[curveName]?.curve?.splines.first,
              let tipName = c.joint,
              let rig = game?.assets.models[actor.mesh]?.scene?.rig,
              let tipIdx = rig.byName[tipName] else { return nil }
        let count = c.chainLength ?? 1
        guard let chain = PoseConstraint.ancestorChain(rig: rig, tip: tipIdx, length: count) else { return nil }
        let even = c.evenDivisions == true
        let mode = c.yScaleMode ?? .fitCurve
        let curve = SplineCurve(spline)
        let table = curve.lengthTable()
        let total = table.s.last ?? 0
        let restLengths = ExtendedConstraintMath.splineRestLengths(rig: rig, chain: chain)
        let isSelfJoint = c.target.map { $0.entity == nil && $0.camera != true && $0.joint != nil } == true
        var anchor: ConstraintTransform?
        if c.target != nil, !isSelfJoint {
            guard let aw = world else { return nil }
            anchor = aw
        } else if isSelfJoint, resolvedTarget == nil {
            return nil
        }

        let actorScale = D3(actor.scale)
        let avgActorScale = (abs(actorScale.x) + abs(actorScale.y) + abs(actorScale.z)) / 3.0
        let anchorScale = anchor?.factors ?? D3(1, 1, 1)
        let avgAnchorScale = (abs(anchorScale.x) + abs(anchorScale.y) + abs(anchorScale.z)) / 3.0
        let splineToModelScale = avgActorScale > 1e-12 ? avgAnchorScale / avgActorScale : 1.0

        let distances: [Double]
        var isLookup = false
        if even {
            distances = (0...count).map { k in total * (Double(k) / Double(count)) }
        } else if mode == .boneOriginal {
            let steps = 128
            distances = (0...steps).map { k in total * (Double(k) / Double(steps)) }
            isLookup = true
        } else if mode == .fitCurve {
            let sumL = restLengths.reduce(0, +)
            var d = [0.0]
            var acc = 0.0
            for len in restLengths {
                acc += sumL > 1e-12 ? total * (len / sumL) : 0
                d.append(acc)
            }
            distances = d
        } else {
            // `.none`: walk rest bone lengths in spline units.
            let modelToSpline = splineToModelScale > 1e-12 ? 1.0 / splineToModelScale : 1.0
            var d = [0.0]
            var acc = 0.0
            for len in restLengths {
                acc = Swift.min(total, acc + len * modelToSpline)
                d.append(acc)
            }
            distances = d
        }

        let sampled = PoseConstraint.sampleSplineDistances(spline, distances: distances)
        let invScale = ExtendedConstraintMath.invScale(actorScale)
        let invRot = actor.rotation.conjugate
        var points: [SplinePointSample] = []
        points.reserveCapacity(sampled.points.count)
        for i in sampled.points.indices {
            let pt = sampled.points[i]
            let tan = sampled.tangents[i]
            if isSelfJoint {
                points.append(SplinePointSample(point: pt, tangent: tan))
            } else {
                let worldPt: D3
                let worldTan: D3
                if let aw = anchor {
                    let sp = D3(pt.x * aw.factors.x, pt.y * aw.factors.y, pt.z * aw.factors.z)
                    worldPt = aw.translation + aw.quaternion.rotate(sp)
                    worldTan = aw.quaternion.rotate(tan)
                } else {
                    worldPt = pt
                    worldTan = tan
                }
                let unrotPt = invRot.rotate(worldPt - actor.position)
                let modelPt = D3(unrotPt.x * invScale.x, unrotPt.y * invScale.y, unrotPt.z * invScale.z)
                let modelTan = invRot.rotate(worldTan)
                let tLen = ExtendedConstraintMath.norm(modelTan)
                let unitTan = tLen > 1e-12 ? modelTan / tLen : D3(0, 1, 0)
                points.append(SplinePointSample(point: modelPt, tangent: unitTan))
            }
        }
        if !isSelfJoint { resolvedTarget = nil }
        var ext = ExtendedConstraintSample()
        ext.chainLength = count
        ext.evenDivisions = even
        ext.yScaleMode = mode
        ext.splinePoints = points
        ext.splineTotalLength = isSelfJoint ? sampled.totalLength : sampled.totalLength * splineToModelScale
        ext.splineIsLookupTable = isLookup
        return ext
    }

    private static func clampedEntityScale(_ v: D3) -> V3 {
        let x = Swift.min(1e9, Swift.max(0.000001, v.x.isFinite ? v.x : 1))
        let y = Swift.min(1e9, Swift.max(0.000001, v.y.isFinite ? v.y : 1))
        let z = Swift.min(1e9, Swift.max(0.000001, v.z.isFinite ? v.z : 1))
        return V3(Float(x), Float(y), Float(z))
    }
}
