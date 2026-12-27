import Foundation

/// Identifies a single constraint entry skipped during space-switch pose capture.
struct SkippedConstraint: Hashable, Sendable {
    let entity: String
    let sequence: String?
    let index: Int
}

/// Outcome of a `childOf` space switch, reporting the computed inverse and the
/// child's world transform immediately before and after applying the switch.
public struct SpaceSwitchResult: Encodable, Equatable, Sendable {
    public let inverse: ConstraintTransform?
    public let worldBefore: ConstraintTransform
    public let worldAfter: ConstraintTransform
    public let constraints: [PoseConstraint]

    public init(inverse: ConstraintTransform?, worldBefore: ConstraintTransform,
                worldAfter: ConstraintTransform, constraints: [PoseConstraint]) {
        self.inverse = inverse
        self.worldBefore = worldBefore
        self.worldAfter = worldAfter
        self.constraints = constraints
    }
}

extension PoseConstraint {
    /// Shared by live space switching and rigid props compiled to collider curves.
    mutating func matchSpace(childWorld: ConstraintTransform, parentWorld: ConstraintTransform) -> ConstraintTransform {
        let offset = Self.childOfInverse(childWorld: childWorld, parentWorld: parentWorld)
        inverse = offset
        return offset
    }

    /// Compute the exact `childOf` inverse transform `parentWorld⁻¹ * childWorld`
    /// so that `parentWorld.applied(to: inverse) == childWorld` (zero pop).
    public static func childOfInverse(childWorld: ConstraintTransform,
                                      parentWorld: ConstraintTransform) -> ConstraintTransform {
        let pRot = parentWorld.quaternion
        let pScale = parentWorld.factors
        let delta = childWorld.translation - parentWorld.translation
        let unrotated = pRot.conjugate.rotate(delta)
        let invOffset = D3(
            abs(pScale.x) > 1e-12 ? unrotated.x / pScale.x : 0,
            abs(pScale.y) > 1e-12 ? unrotated.y / pScale.y : 0,
            abs(pScale.z) > 1e-12 ? unrotated.z / pScale.z : 0
        )
        let invRot = (pRot.conjugate * childWorld.quaternion).normalized ?? .identity
        let cScale = childWorld.factors
        let invScale = D3(
            abs(pScale.x) > 1e-12 ? cScale.x / pScale.x : 1,
            abs(pScale.y) > 1e-12 ? cScale.y / pScale.y : 1,
            abs(pScale.z) > 1e-12 ? cScale.z / pScale.z : 1
        )
        return ConstraintTransform(translation: invOffset, quaternion: invRot, scale: invScale)
    }

    /// Build a right-handed orientation that aligns `localAxis` with `forward`
    /// and keeps `localUp` as close as possible to `worldUp` (default +Y).
    public static func tangentOrientation(forward: D3, localAxis: D3 = D3(0, 0, 1),
                                          localUp: D3 = D3(0, 1, 0),
                                          worldUp: D3 = D3(0, 1, 0)) -> Quaternion {
        let fLen = (forward * forward).sum().squareRoot()
        let aLen = (localAxis * localAxis).sum().squareRoot()
        guard fLen > 1e-12, aLen > 1e-12 else { return .identity }
        let tz = forward / fLen
        let upLen = (worldUp * worldUp).sum().squareRoot()
        let wUp = upLen > 1e-12 ? worldUp / upLen : D3(0, 1, 0)
        let refUp = abs((tz * wUp).sum()) < 0.999 ? wUp : (abs(tz.y) < 0.999 ? D3(0, 1, 0) : D3(0, 0, 1))
        let txRaw = cross3(refUp, tz)
        let txLen = (txRaw * txRaw).sum().squareRoot()
        guard txLen > 1e-12 else { return .identity }
        let tx = txRaw / txLen
        let ty = cross3(tz, tx)
        let targetRot = Quaternion(x: tx, y: ty, z: tz)

        let lz = localAxis / aLen
        let luLen = (localUp * localUp).sum().squareRoot()
        let lUp = luLen > 1e-12 ? localUp / luLen : D3(0, 1, 0)
        let lRef = abs((lz * lUp).sum()) < 0.999 ? lUp : (abs(lz.y) < 0.999 ? D3(0, 1, 0) : D3(0, 0, 1))
        let lxRaw = cross3(lRef, lz)
        let lxLen = (lxRaw * lxRaw).sum().squareRoot()
        guard lxLen > 1e-12 else { return targetRot }
        let lx = lxRaw / lxLen
        let ly = cross3(lz, lx)
        let localRot = Quaternion(x: lx, y: ly, z: lz)

        return (targetRot * localRot.conjugate).normalized ?? .identity
    }

    /// Sample a spline at normalized arc-length `rawOffset` (clamped to `0...1`,
    /// or wrapped modulo 1 when `loop` is true).
    static func sampleSpline(_ spline: Spline, offset rawOffset: Double, loop: Bool) -> (point: D3, tangent: D3) {
        let u: Double
        if !rawOffset.isFinite {
            u = 0
        } else if loop {
            let wrapped = rawOffset - rawOffset.rounded(.down)
            u = wrapped >= 1 ? 0 : (wrapped < 0 ? wrapped + 1 : wrapped)
        } else {
            u = Swift.min(1, Swift.max(0, rawOffset))
        }
        let curve = SplineCurve(spline)
        let table = curve.lengthTable()
        let total = table.s.last ?? 0
        let t = total > 0 ? curve.parameters(atDistances: [u * total], table: table)[0] : 0
        return (curve.point(t), curve.tangent(t))
    }

    /// Sample points and unit tangents along a spline at arc-length distances in meters.
    static func sampleSplineDistances(_ spline: Spline, distances: [Double]) -> (points: [D3], tangents: [D3], totalLength: Double) {
        let curve = SplineCurve(spline)
        let table = curve.lengthTable()
        let total = table.s.last ?? 0
        guard !distances.isEmpty else { return ([], [], total) }
        guard total > 1e-12 else {
            let p = curve.point(0)
            let t = curve.tangent(0)
            return (Array(repeating: p, count: distances.count), Array(repeating: t, count: distances.count), 0)
        }
        let clamped = distances.map { d -> Double in
            guard d.isFinite else { return 0 }
            return Swift.min(total, Swift.max(0, d))
        }
        let params = curve.parameters(atDistances: clamped, table: table)
        var pts: [D3] = []
        var tans: [D3] = []
        pts.reserveCapacity(params.count)
        tans.reserveCapacity(params.count)
        for t in params {
            pts.append(curve.point(t))
            let raw = curve.tangent(t)
            let len = (raw * raw).sum().squareRoot()
            tans.append(len > 1e-12 ? raw / len : D3(0, 1, 0))
        }
        return (pts, tans, total)
    }

    /// Minimal-rotation swing taking unit direction `a` onto unit direction `b`
    /// in double precision, with a deterministic 180-degree orthogonal fallback.
    static func minimalSwing(from a: D3, to b: D3) -> Quaternion {
        let la = (a * a).sum().squareRoot()
        let lb = (b * b).sum().squareRoot()
        guard la.isFinite, lb.isFinite, la > 1e-12, lb > 1e-12 else { return .identity }
        let u = a / la
        let v = b / lb
        let c = Swift.min(1.0, Swift.max(-1.0, (u * v).sum()))
        if c > 1.0 - 1e-12 { return .identity }
        if c < -1.0 + 1e-12 {
            let side = abs(u.x) < 0.8 ? D3(1, 0, 0) : D3(0, 1, 0)
            let rawAxis = cross3(u, side)
            let axisLen = (rawAxis * rawAxis).sum().squareRoot()
            let axis = axisLen > 1e-12 ? rawAxis / axisLen : D3(0, 0, 1)
            return Quaternion(x: axis.x, y: axis.y, z: axis.z, w: 0).normalized ?? .identity
        }
        let axis = cross3(u, v)
        return Quaternion(x: axis.x, y: axis.y, z: axis.z, w: 1.0 + c).normalized ?? .identity
    }

    static func minimalSwingRotation(from a: D3, to b: D3) -> TrackRotation {
        let q = minimalSwing(from: a, to: b)
        return TrackRotation(w: q.w, x: q.x, y: q.y, z: q.z).normalized
    }
}

extension Game {
    /// Compute and store the exact `inverse` transform on a `childOf` constraint
    /// at `tick` (default current tick), excluding that constraint while sampling
    /// the child's current world pose so enabling it causes zero pop.
    @discardableResult
    public func setConstraintInverse(on id: String, sequence: String? = nil, index: Int,
                                     tick: Int? = nil, keyInfluence: Bool = false) throws -> ConstraintTransform {
        var (stack, at) = try validatedStackForSpaceSwitch(on: id, sequence: sequence, tick: tick)
        guard var list = stack.constraints, list.indices.contains(index) else {
            throw TrackError("Constraint index \(index) is out of range for \(id)")
        }
        let constraint = list[index]
        guard constraint.kind == .childOf else {
            throw TrackError("Constraint \(index) on \(id) is \(constraint.kind.rawValue), not childOf")
        }
        guard let target = constraint.target else {
            throw TrackError("Constraint \(index) on \(id) has no target")
        }
        var clock = try evaluationClock(sequence: sequence, tick: at)
        clock.skippedConstraints.insert(SkippedConstraint(entity: id, sequence: sequence, index: index))
        let childWorld = try capturedWorldTransform(of: id, joint: constraint.joint, clock: clock)
        let parentWorld = try capturedTargetWorldTransform(target, for: id, clock: clock)
        let inverse = list[index].matchSpace(childWorld: childWorld, parentWorld: parentWorld)
        if keyInfluence {
            let prev = list[index].influence.map { $0.value(at: Double(Swift.max(0, at - 1))) } ?? 0
            list[index].influence = Self.stepInfluenceCurve(list[index].influence, at: at, before: prev, value: 1)
        }
        stack.constraints = list
        if let sequence { try setPoseStack(stack, on: id, in: sequence) } else { try setPoseStack(stack, on: id) }
        return inverse
    }

    /// Switch the active `childOf` parent on `id` (or on `joint` when constraining
    /// a bone) to constraint `index` at `tick` with zero pop, optionally keying
    /// every competing `childOf` constraint's `influence` on the preceding and
    /// current tick (`constant` interpolation). Pass `to: nil` to turn off all
    /// `childOf` constraints on `joint` at `tick`.
    @discardableResult
    public func switchSpace(on id: String, sequence: String? = nil, to index: Int?,
                            joint: String? = nil, tick: Int? = nil,
                            keyInfluence: Bool = true) throws -> SpaceSwitchResult {
        var (stack, at) = try validatedStackForSpaceSwitch(on: id, sequence: sequence, tick: tick)
        guard var list = stack.constraints, !list.isEmpty else {
            throw TrackError("\(id) has no constraints to switch space on")
        }
        let targetJoint: String?
        if let index {
            guard list.indices.contains(index) else {
                throw TrackError("Constraint index \(index) is out of range for \(id)")
            }
            guard list[index].kind == .childOf else {
                throw TrackError("Constraint \(index) on \(id) is \(list[index].kind.rawValue), not childOf")
            }
            guard list[index].target != nil else {
                throw TrackError("Constraint \(index) on \(id) has no target")
            }
            if let joint, list[index].joint != joint {
                throw TrackError("Constraint \(index) targets joint \(list[index].joint ?? "entity"), not \(joint)")
            }
            targetJoint = list[index].joint
        } else {
            targetJoint = joint
        }

        var captureClock = try evaluationClock(sequence: sequence, tick: at)
        if let index {
            let currentInfluence = list[index].influence?.value(at: Double(at)) ?? 1
            if list[index].inverse == nil && currentInfluence > 0.5 {
                captureClock.skippedConstraints.insert(SkippedConstraint(entity: id, sequence: sequence, index: index))
            }
        }
        let worldBefore = try capturedWorldTransform(of: id, joint: targetJoint, clock: captureClock)

        var computedInverse: ConstraintTransform?
        if let index, let target = list[index].target {
            let parentWorld = try capturedTargetWorldTransform(target, for: id, clock: captureClock)
            computedInverse = list[index].matchSpace(childWorld: worldBefore, parentWorld: parentWorld)
        }

        if keyInfluence {
            for k in list.indices where list[k].kind == .childOf && list[k].joint == targetJoint {
                if k == index {
                    let prev = list[k].influence.map { $0.value(at: Double(Swift.max(0, at - 1))) } ?? 0
                    list[k].influence = Self.stepInfluenceCurve(list[k].influence, at: at, before: prev, value: 1)
                } else {
                    let prev = list[k].influence?.value(at: Double(Swift.max(0, at - 1))) ?? 1
                    list[k].influence = Self.stepInfluenceCurve(list[k].influence, at: at, before: prev, value: 0)
                }
            }
        }

        stack.constraints = list
        if let sequence { try setPoseStack(stack, on: id, in: sequence) } else { try setPoseStack(stack, on: id) }

        let afterClock = try evaluationClock(sequence: sequence, tick: at)
        let worldAfter = try capturedWorldTransform(of: id, joint: targetJoint, clock: afterClock)
        return SpaceSwitchResult(inverse: computedInverse, worldBefore: worldBefore,
                                 worldAfter: worldAfter, constraints: list)
    }

    private func validatedStackForSpaceSwitch(on id: String, sequence: String?, tick: Int?) throws -> (PoseStack, Int) {
        guard let entity = entities[id] else {
            throw SceneError.invalidEntity(id, reason: "does not exist")
        }
        let at: Int
        let stack: PoseStack
        if let sequence {
            guard let shot = cutscenes[sequence] else { throw SceneError.missingAsset(sequence) }
            at = tick ?? (playback?.name == sequence ? playback!.tick : 0)
            guard (0...shot.duration).contains(at) else {
                throw TrackError("Tick \(at) is outside sequence \(sequence) (0...\(shot.duration))")
            }
            guard let existing = shot.poses?[id] else {
                throw TrackError("\(id) has no pose stack in sequence \(sequence)")
            }
            stack = existing
        } else {
            at = tick ?? self.tick
            guard at >= 0, Double(at) <= Curve.tickLimit else {
                throw TrackError("Tick \(at) must be within 0...\(Int(Curve.tickLimit))")
            }
            guard let existing = entity.poseStack else {
                throw TrackError("\(id) has no pose stack")
            }
            stack = existing
        }
        return (stack, at)
    }

    func capturedWorldTransform(of id: String, joint: String?, clock: PoseClock) throws -> ConstraintTransform {
        guard let source = entities[id] else {
            throw SceneError.invalidEntity(id, reason: "does not exist")
        }
        let ownedDriverStage = hasActiveDrivers && driverStage == nil && !evaluatingDrivers
        if ownedDriverStage {
            driverStage = computeDriverStage(clock: clock, recordEvaluations: false)
        }
        defer { if ownedDriverStage { driverStage = nil } }
        guard let resolved = source.resolved(in: entities, models: assets.models, clock: clock) else {
            throw SceneError.invalidEntity(id, reason: "could not resolve world transform")
        }
        guard let joint else {
            return ConstraintTransform(translation: resolved.position, quaternion: resolved.rotation,
                                       scale: D3(resolved.scale))
        }
        guard let model = assets.models[resolved.mesh], let scene = model.scene,
              let rig = scene.rig, let i = rig.byName[joint] else {
            throw TrackError("\(id) has no joint '\(joint)'")
        }
        let local: [GLTFPose]
        if let sample = clock.sample(resolved) {
            let binding = resolved.retarget
            let from = binding.flatMap { assets.models[$0.source] }
            local = try model.pose(sample, binding: binding, source: from)
        } else {
            local = scene.poses
        }
        let frames = PoseFrames(rig, local: local)
        let parts = frames.frames[i].decomposed
        let entityRot = resolved.rotation
        let entityScale = D3(resolved.scale)
        let worldPos = resolved.position + entityRot.rotate(D3(parts.translation) * entityScale)
        let jointRot = Quaternion(x: Double(parts.rotation.x), y: Double(parts.rotation.y),
                                  z: Double(parts.rotation.z), w: Double(parts.rotation.w)).normalized ?? .identity
        let worldRot = (entityRot * jointRot).normalized ?? .identity
        let worldScale = D3(parts.scale) * entityScale
        return ConstraintTransform(translation: worldPos, quaternion: worldRot, scale: worldScale)
    }

    private func capturedTargetWorldTransform(_ target: PoseTarget, for id: String,
                                              clock: PoseClock) throws -> ConstraintTransform {
        guard let source = entities[id],
              let actor = source.resolved(in: entities, models: assets.models, clock: clock) else {
            throw SceneError.invalidEntity(id, reason: "could not resolve world transform")
        }
        if target.entity == nil, target.camera != true, let joint = target.joint {
            let base = try capturedWorldTransform(of: id, joint: joint, clock: clock)
            let offset = target.offset ?? .zero
            let modelOffset = base.quaternion.rotate(offset)
            let pos = base.translation + actor.rotation.rotate(actor.rotation.conjugate.rotate(modelOffset) * D3(actor.scale))
            let rot = (base.quaternion * target.quaternion).normalized ?? base.quaternion
            return ConstraintTransform(translation: pos, quaternion: rot, scale: base.factors)
        }
        guard let world = clock.worldTransform(target, for: actor) else {
            throw TrackError("Could not resolve constraint target for \(id)")
        }
        return world
    }

    private static func stepInfluenceCurve(_ existing: Curve?, at tick: Int, before: Double, value: Double) -> Curve {
        var curve = existing ?? Curve(keys: [])
        let clampedBefore = Swift.min(1, Swift.max(0, before.isFinite ? before : 0))
        let clampedValue = Swift.min(1, Swift.max(0, value.isFinite ? value : 0))
        if tick > 0 {
            curve.setKey(CurveKey(tick: Double(tick - 1), value: clampedBefore, interpolation: .constant))
        }
        curve.setKey(CurveKey(tick: Double(tick), value: clampedValue, interpolation: .constant))
        return curve
    }
}
