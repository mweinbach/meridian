import Foundation

struct SplinePointSample: Hashable, Sendable {
    let point: D3
    let tangent: D3
}

/// Sampled parameters for the six extended pose constraint kinds
/// (`copyLocation`, `copyRotation`, `limitDistance`, `dampedTrack`, `stretchTo`, `splineIK`).
struct ExtendedConstraintSample: Hashable, Sendable {
    var useX = true
    var useY = true
    var useZ = true
    var invertX = false
    var invertY = false
    var invertZ = false
    var useOffset = false
    var ownerSpace: ConstraintSpace = .world
    var targetSpace: ConstraintSpace = .world
    var distance: Double = 0
    var limitMode: LimitDistanceMode = .inside
    var trackAxis: V3 = V3(0, 1, 0)
    var restLength: Double?
    var volumeMode: StretchVolumeMode = .xz
    var volumeVariation: Double = 1
    var bulgeMin: Double?
    var bulgeMax: Double?
    var chainLength = 1
    var evenDivisions = false
    var yScaleMode: SplineYScaleMode = .fitCurve
    var actorPosition: D3?
    var actorRotation: SIMD4<Double>?
    var actorScale: D3?
    var targetWorldPosition: D3?
    var targetWorldRotation: SIMD4<Double>?
    var targetLocalPosition: D3?
    var targetLocalRotation: SIMD4<Double>?
    var splinePoints: [SplinePointSample]?
    var splineTotalLength: Double = 0
    var splineIsLookupTable = false
}

enum ExtendedConstraintMath {
    static func pack(_ q: Quaternion) -> SIMD4<Double> {
        let u = q.normalized ?? .identity
        return SIMD4(u.x, u.y, u.z, u.w)
    }

    static func unpack(_ v: SIMD4<Double>) -> Quaternion {
        Quaternion(x: v.x, y: v.y, z: v.z, w: v.w).normalized ?? .identity
    }

    static func unpack(_ v: V4) -> Quaternion {
        Quaternion(x: Double(v.x), y: Double(v.y), z: Double(v.z), w: Double(v.w)).normalized ?? .identity
    }

    static func toTrack(_ q: Quaternion) -> TrackRotation {
        let u = q.normalized ?? .identity
        return TrackRotation(w: u.w, x: u.x, y: u.y, z: u.z)
    }

    static func fromTrack(_ r: TrackRotation) -> Quaternion {
        let u = r.normalized
        return Quaternion(x: u.x, y: u.y, z: u.z, w: u.w)
    }

    static func norm(_ v: D3) -> Double {
        let sq = v.x * v.x + v.y * v.y + v.z * v.z
        return sq > 0 ? sq.squareRoot() : 0
    }

    static func invScale(_ s: D3) -> D3 {
        let ix = abs(s.x) > 1e-12 ? 1.0 / s.x : 0.0
        let iy = abs(s.y) > 1e-12 ? 1.0 / s.y : 0.0
        let iz = abs(s.z) > 1e-12 ? 1.0 / s.z : 0.0
        return D3(ix, iy, iz)
    }

    static func copyLocation(owner: D3, target: D3, use: (Bool, Bool, Bool),
                             invert: (Bool, Bool, Bool), offset: Bool) -> D3 {
        let tx = invert.0 ? -target.x : target.x
        let ty = invert.1 ? -target.y : target.y
        let tz = invert.2 ? -target.z : target.z
        let ox = use.0 ? (offset ? owner.x + tx : tx) : owner.x
        let oy = use.1 ? (offset ? owner.y + ty : ty) : owner.y
        let oz = use.2 ? (offset ? owner.z + tz : tz) : owner.z
        return D3(ox, oy, oz)
    }

    static func copyRotation(owner: Quaternion, target: Quaternion, use: (Bool, Bool, Bool),
                             invert: (Bool, Bool, Bool), offset: Bool) -> Quaternion {
        let oq = owner.normalized ?? .identity
        let tq = target.normalized ?? .identity
        if use.0 && use.1 && use.2 && !invert.0 && !invert.1 && !invert.2 {
            return offset ? ((oq * tq).normalized ?? oq) : tq
        }
        let oe = oq.euler
        let te = tq.euler
        let tp = invert.0 ? -te.pitch : te.pitch
        let ty = invert.1 ? -te.yaw : te.yaw
        let tr = invert.2 ? -te.roll : te.roll
        let pitch = use.0 ? (offset ? oe.pitch + tp : tp) : oe.pitch
        let yaw = use.1 ? (offset ? oe.yaw + ty : ty) : oe.yaw
        let roll = use.2 ? (offset ? oe.roll + tr : tr) : oe.roll
        return Quaternion(pitch: pitch, yaw: yaw, roll: roll).normalized ?? .identity
    }

    static func limitDistance(owner: D3, target: D3, distance: Double, mode: LimitDistanceMode) -> D3? {
        let delta = owner - target
        let dist = norm(delta)
        let clampNeeded: Bool
        switch mode {
        case .inside: clampNeeded = dist > distance
        case .outside: clampNeeded = dist < distance
        case .onSurface: clampNeeded = abs(dist - distance) > 1e-12
        }
        guard clampNeeded else { return nil }
        let dir = dist > 1e-12 ? (delta / dist) : D3(0, 1, 0)
        return target + dir * distance
    }

    static func stretchFactors(distance: Double, restLength: Double, mode: StretchVolumeMode,
                               variation: Double, bulgeMin: Double?, bulgeMax: Double?) -> D3 {
        let safeRest = restLength > 1e-12 ? restLength : 1.0
        let rawRatio = distance / safeRest
        let ratio = Swift.min(1e4, Swift.max(1e-4, rawRatio.isFinite ? rawRatio : 1.0))
        let rawBulge: Double
        switch mode {
        case .none: rawBulge = 1.0
        case .xz: rawBulge = Foundation.pow(ratio, -0.5 * variation)
        case .x, .z: rawBulge = Foundation.pow(ratio, -variation)
        }
        let lo = bulgeMin ?? 1e-4
        let hi = bulgeMax ?? 1e4
        let finiteBulge = rawBulge.isFinite ? rawBulge : 1.0
        let bulge = Swift.min(hi, Swift.max(lo, finiteBulge))
        let sx = (mode == .xz || mode == .x) ? bulge : 1.0
        let sz = (mode == .xz || mode == .z) ? bulge : 1.0
        return D3(sx, ratio, sz)
    }

    static func primaryChild(rig: GLTFRig, link: Int) -> Int? {
        let origin = D3(rig.links[link].world.t)
        let up = D3(rig.links[link].world.y)
        let upLen = norm(up)
        let upDir = upLen > 1e-12 ? up / upLen : D3(0, 1, 0)
        var best: Int?
        var bestDot = -Double.infinity
        for (i, child) in rig.links.enumerated() where child.parent == link {
            let diff = D3(child.world.t) - origin
            let d = norm(diff)
            guard d > 1e-6 else { continue }
            let align = (diff * upDir).sum() / d
            if align > bestDot {
                bestDot = align
                best = i
            }
        }
        return best
    }

    static func restBoneLength(rig: GLTFRig, link: Int) -> Double {
        if let child = primaryChild(rig: rig, link: link) {
            return norm(D3(rig.links[child].world.t) - D3(rig.links[link].world.t))
        }
        let origin = D3(rig.links[link].world.t)
        let p = rig.links[link].parent
        if p >= 0 {
            let pDiff = origin - D3(rig.links[p].world.t)
            let pd = norm(pDiff)
            if pd > 1e-6 { return Swift.max(0.02, pd * 0.6) }
        }
        return 1.0
    }

    static func splineRestLengths(rig: GLTFRig, chain: [Int]) -> [Double] {
        var lengths: [Double] = []
        lengths.reserveCapacity(chain.count)
        for k in 0..<chain.count {
            if k + 1 < chain.count {
                let a = D3(rig.links[chain[k]].world.t)
                let b = D3(rig.links[chain[k + 1]].world.t)
                lengths.append(Swift.max(1e-6, norm(b - a)))
            } else {
                lengths.append(Swift.max(1e-6, restBoneLength(rig: rig, link: chain[k])))
            }
        }
        return lengths
    }

    static func lookupSpline(_ table: [SplinePointSample], totalLength: Double, distance: Double) -> SplinePointSample {
        guard let first = table.first else { return SplinePointSample(point: .zero, tangent: D3(0, 1, 0)) }
        guard table.count >= 2, totalLength > 1e-12 else { return first }
        let u = Swift.min(1.0, Swift.max(0.0, distance / totalLength))
        let scaled = u * Double(table.count - 1)
        let idx = Swift.min(table.count - 2, Int(scaled.rounded(.down)))
        let frac = scaled - Double(idx)
        let a = table[idx]
        let b = table[idx + 1]
        let pt = a.point + (b.point - a.point) * frac
        let rawTan = a.tangent + (b.tangent - a.tangent) * frac
        let tLen = norm(rawTan)
        let tan = tLen > 1e-12 ? rawTan / tLen : a.tangent
        return SplinePointSample(point: pt, tangent: tan)
    }

    static func clampedJointScale(_ s: D3) -> V3 {
        let lo = PoseClip.scaleRange.lowerBound
        let hi = PoseClip.scaleRange.upperBound
        let x = Swift.min(hi, Swift.max(lo, s.x.isFinite ? s.x : 1.0))
        let y = Swift.min(hi, Swift.max(lo, s.y.isFinite ? s.y : 1.0))
        let z = Swift.min(hi, Swift.max(lo, s.z.isFinite ? s.z : 1.0))
        return V3(Float(x), Float(y), Float(z))
    }
}

extension GLTFScene {
    func applyExtended(_ c: ConstraintSample, rig: GLTFRig, joint j: Int, limits: [JointLimit],
                       frames: inout PoseFrames, local: inout [GLTFPose]) throws {
        guard let ext = c.extended else { return }
        let node = rig.links[j].node
        let actorPos = ext.actorPosition ?? .zero
        let actorRot = ext.actorRotation.map(ExtendedConstraintMath.unpack) ?? .identity
        let actorScale = ext.actorScale ?? D3(1, 1, 1)
        let invActorScale = ExtendedConstraintMath.invScale(actorScale)

        func modelToWorldPoint(_ m: D3) -> D3 {
            let scaled = D3(m.x * actorScale.x, m.y * actorScale.y, m.z * actorScale.z)
            return actorPos + actorRot.rotate(scaled)
        }
        func worldToModelPoint(_ w: D3) -> D3 {
            let unrot = actorRot.conjugate.rotate(w - actorPos)
            return D3(unrot.x * invActorScale.x, unrot.y * invActorScale.y, unrot.z * invActorScale.z)
        }
        func setModelTranslation(_ link: Int, _ modelPoint: D3) throws {
            let n = rig.links[link].node
            let parent = frames.parent(link)
            var pose = local[n]
            if pose.matrix != nil { pose.setLocal(pose.transform) }
            let diff = V3(modelPoint) - parent.t
            pose.translation = try parent.linearInverse().direction(diff)
            local[n] = pose
            frames.refresh(from: link, local: local)
        }

        switch c.kind {
        case .copyLocation:
            guard let goal = c.target else { return }
            let targetPos: D3
            if ext.targetSpace == .local {
                if let tJoint = goal.joint {
                    guard let ti = rig.byName[tJoint] else { throw GLTFError("Unknown target joint \(tJoint)") }
                    let tn = rig.links[ti].node
                    var tp = local[tn]
                    if tp.matrix != nil { tp.setLocal(tp.transform) }
                    targetPos = D3(tp.translation - poses[tn].translation)
                } else {
                    targetPos = ext.targetLocalPosition ?? D3(goal.point)
                }
            } else {
                if goal.joint != nil {
                    let resolved = try resolve(goal, frames)
                    targetPos = modelToWorldPoint(D3(resolved.point))
                } else {
                    targetPos = ext.targetWorldPosition ?? modelToWorldPoint(D3(goal.point))
                }
            }
            let use = (ext.useX, ext.useY, ext.useZ)
            let inv = (ext.invertX, ext.invertY, ext.invertZ)
            if ext.ownerSpace == .local {
                var pose = local[node]
                if pose.matrix != nil { pose.setLocal(pose.transform) }
                let rest = D3(poses[node].translation)
                let ownerPos = D3(pose.translation) - rest
                let nextOff = ExtendedConstraintMath.copyLocation(owner: ownerPos, target: targetPos,
                                                                  use: use, invert: inv, offset: ext.useOffset)
                pose.translation = V3(rest + nextOff)
                local[node] = pose
                frames.refresh(from: j, local: local)
            } else {
                let ownerWorld = modelToWorldPoint(D3(frames.frames[j].t))
                let nextWorld = ExtendedConstraintMath.copyLocation(owner: ownerWorld, target: targetPos,
                                                                    use: use, invert: inv, offset: ext.useOffset)
                try setModelTranslation(j, worldToModelPoint(nextWorld))
            }

        case .copyRotation:
            guard let goal = c.target else { return }
            let targetRot: Quaternion
            if ext.targetSpace == .local {
                if let tJoint = goal.joint {
                    guard let ti = rig.byName[tJoint] else { throw GLTFError("Unknown target joint \(tJoint)") }
                    let tn = rig.links[ti].node
                    var tp = local[tn]
                    if tp.matrix != nil { tp.setLocal(tp.transform) }
                    let restQ = ExtendedConstraintMath.unpack(poses[tn].rotation)
                    let posedQ = ExtendedConstraintMath.unpack(tp.rotation)
                    targetRot = (restQ.conjugate * posedQ).normalized ?? .identity
                } else {
                    targetRot = ext.targetLocalRotation.map(ExtendedConstraintMath.unpack) ?? .identity
                }
            } else {
                if goal.joint != nil {
                    let resolved = try resolve(goal, frames)
                    let mQ = resolved.rotation.map(ExtendedConstraintMath.unpack) ?? .identity
                    targetRot = (actorRot * mQ).normalized ?? .identity
                } else {
                    targetRot = ext.targetWorldRotation.map(ExtendedConstraintMath.unpack) ?? .identity
                }
            }
            let use = (ext.useX, ext.useY, ext.useZ)
            let inv = (ext.invertX, ext.invertY, ext.invertZ)
            if ext.ownerSpace == .local {
                var pose = local[node]
                if pose.matrix != nil { pose.setLocal(pose.transform) }
                let restQ = ExtendedConstraintMath.unpack(poses[node].rotation)
                let curQ = ExtendedConstraintMath.unpack(pose.rotation)
                let ownerOff = (restQ.conjugate * curQ).normalized ?? .identity
                let nextOff = ExtendedConstraintMath.copyRotation(owner: ownerOff, target: targetRot,
                                                                  use: use, invert: inv, offset: ext.useOffset)
                let finalQ = (restQ * nextOff).normalized ?? .identity
                pose.rotation = V4(Float(finalQ.x), Float(finalQ.y), Float(finalQ.z), Float(finalQ.w))
                local[node] = pose
                frames.refresh(from: j, local: local)
            } else {
                let ownerModel = ExtendedConstraintMath.fromTrack(frames.orientation(j))
                let ownerWorld = (actorRot * ownerModel).normalized ?? .identity
                let nextWorld = ExtendedConstraintMath.copyRotation(owner: ownerWorld, target: targetRot,
                                                                    use: use, invert: inv, offset: ext.useOffset)
                let nextModel = (actorRot.conjugate * nextWorld).normalized ?? .identity
                let delta = (ExtendedConstraintMath.toTrack(nextModel) * frames.orientation(j).conjugate).normalized
                try frames.turn(j, by: delta, local: &local)
            }
            try clamp(limits, frames: &frames, local: &local)

        case .limitDistance:
            guard let goal = c.target else { return }
            let targetWorld: D3
            if goal.joint != nil {
                let resolved = try resolve(goal, frames)
                targetWorld = modelToWorldPoint(D3(resolved.point))
            } else {
                targetWorld = ext.targetWorldPosition ?? modelToWorldPoint(D3(goal.point))
            }
            let ownerWorld = modelToWorldPoint(D3(frames.frames[j].t))
            if let clamped = ExtendedConstraintMath.limitDistance(owner: ownerWorld, target: targetWorld,
                                                                  distance: ext.distance, mode: ext.limitMode) {
                try setModelTranslation(j, worldToModelPoint(clamped))
            }

        case .dampedTrack:
            guard let goal = c.target else { return }
            let resolved = try resolve(goal, frames)
            let want = D3(resolved.point) - D3(frames.frames[j].t)
            guard ExtendedConstraintMath.norm(want) > 1e-12 else { return }
            let current = D3(frames.frames[j].direction(normalized(ext.trackAxis)))
            guard ExtendedConstraintMath.norm(current) > 1e-12 else { return }
            let swing = PoseConstraint.minimalSwingRotation(from: current, to: want)
            try frames.turn(j, by: swing, local: &local)
            try clamp(limits, frames: &frames, local: &local)

        case .stretchTo:
            guard let goal = c.target else { return }
            let resolved = try resolve(goal, frames)
            let origin = D3(frames.frames[j].t)
            let want = D3(resolved.point) - origin
            let dist = ExtendedConstraintMath.norm(want)
            let currentAxis: D3
            if let child = ExtendedConstraintMath.primaryChild(rig: rig, link: j) {
                let diff = D3(frames.frames[child].t) - origin
                currentAxis = ExtendedConstraintMath.norm(diff) > 1e-12 ? diff : D3(frames.frames[j].direction(V3(0, 1, 0)))
            } else {
                currentAxis = D3(frames.frames[j].direction(V3(0, 1, 0)))
            }
            if dist > 1e-12, ExtendedConstraintMath.norm(currentAxis) > 1e-12 {
                let swing = PoseConstraint.minimalSwingRotation(from: currentAxis, to: want)
                try frames.turn(j, by: swing, local: &local)
            }
            let restLen = ext.restLength ?? ExtendedConstraintMath.restBoneLength(rig: rig, link: j)
            let factors = ExtendedConstraintMath.stretchFactors(
                distance: dist, restLength: restLen, mode: ext.volumeMode,
                variation: ext.volumeVariation, bulgeMin: ext.bulgeMin, bulgeMax: ext.bulgeMax
            )
            var pose = local[node]
            if pose.matrix != nil { pose.setLocal(pose.transform) }
            let restScale = D3(poses[node].scale)
            let nextScale = D3(restScale.x * factors.x, restScale.y * factors.y, restScale.z * factors.z)
            pose.scale = ExtendedConstraintMath.clampedJointScale(nextScale)
            local[node] = pose
            frames.refresh(from: j, local: local)
            try clamp(limits, frames: &frames, local: &local)

        case .splineIK:
            guard let rawSamples = ext.splinePoints, !rawSamples.isEmpty else { return }
            guard let chain = PoseConstraint.ancestorChain(rig: rig, tip: j, length: ext.chainLength) else {
                throw GLTFError("Invalid splineIK chain length \(ext.chainLength)")
            }
            var anchorPos: D3?
            var anchorRot: TrackRotation?
            var anchorScale: D3?
            if let goal = c.target, goal.joint != nil {
                let resolved = try resolve(goal, frames)
                anchorPos = D3(resolved.point)
                anchorRot = resolved.rotation.map { TrackRotation($0).normalized } ?? .identity
                anchorScale = D3(resolved.scale)
            }
            let samples: [SplinePointSample]
            if let aPos = anchorPos, let aRot = anchorRot, let aScale = anchorScale {
                samples = rawSamples.map { s in
                    let sp = D3(s.point.x * aScale.x, s.point.y * aScale.y, s.point.z * aScale.z)
                    let st = aRot.rotate(s.tangent)
                    return SplinePointSample(point: aPos + aRot.rotate(sp), tangent: st)
                }
            } else {
                samples = rawSamples
            }
            let n = chain.count
            let restLengths = ExtendedConstraintMath.splineRestLengths(rig: rig, chain: chain)
            var origFactors: [Double] = []
            origFactors.reserveCapacity(n)
            for link in chain {
                let ln = rig.links[link].node
                let rs = Double(poses[ln].scale.y)
                var lp = local[ln]
                if lp.matrix != nil { lp.setLocal(lp.transform) }
                origFactors.append(abs(rs) > 1e-6 ? Double(lp.scale.y) / rs : 1.0)
            }
            let endpoints: [SplinePointSample]
            if ext.splineIsLookupTable {
                var list: [SplinePointSample] = []
                list.reserveCapacity(n + 1)
                var accum = 0.0
                list.append(ExtendedConstraintMath.lookupSpline(samples, totalLength: ext.splineTotalLength, distance: 0))
                for k in 0..<n {
                    accum += restLengths[k] * Swift.max(1e-4, abs(origFactors[k]))
                    list.append(ExtendedConstraintMath.lookupSpline(samples, totalLength: ext.splineTotalLength, distance: accum))
                }
                endpoints = list
            } else {
                guard samples.count >= n + 1 else { return }
                endpoints = samples
            }
            for k in 0..<n {
                let link = chain[k]
                let ln = rig.links[link].node
                let head = endpoints[k].point
                let tail = endpoints[k + 1].point
                try setModelTranslation(link, head)
                let chord = tail - head
                let segLen = ExtendedConstraintMath.norm(chord)
                let wantDir = segLen > 1e-9 ? chord : endpoints[k].tangent
                let curDir: D3
                if k + 1 < n {
                    let childDiff = D3(frames.frames[chain[k + 1]].t) - D3(frames.frames[link].t)
                    curDir = ExtendedConstraintMath.norm(childDiff) > 1e-9 ? childDiff : D3(frames.frames[link].y)
                } else if let child = ExtendedConstraintMath.primaryChild(rig: rig, link: link) {
                    let childDiff = D3(frames.frames[child].t) - D3(frames.frames[link].t)
                    curDir = ExtendedConstraintMath.norm(childDiff) > 1e-9 ? childDiff : D3(frames.frames[link].y)
                } else if k > 0 {
                    let prevLink = chain[k - 1]
                    let restStep = D3(rig.links[link].world.t) - D3(rig.links[prevLink].world.t)
                    let restPrevY = D3(rig.links[prevLink].world.y)
                    let sign: Double = (restStep * restPrevY).sum() < 0 ? -1.0 : 1.0
                    curDir = D3(frames.frames[link].y) * sign
                } else {
                    curDir = D3(frames.frames[link].y)
                }
                if ExtendedConstraintMath.norm(wantDir) > 1e-9, ExtendedConstraintMath.norm(curDir) > 1e-9 {
                    let swing = PoseConstraint.minimalSwingRotation(from: curDir, to: wantDir)
                    try frames.turn(link, by: swing, local: &local)
                }
                let targetLen: Double
                switch ext.yScaleMode {
                case .fitCurve: targetLen = segLen
                case .none: targetLen = restLengths[k]
                case .boneOriginal: targetLen = restLengths[k] * Swift.max(1e-4, abs(origFactors[k]))
                }
                let curWorldY = Double(length(frames.frames[link].y))
                let restWorldY = Double(length(rig.links[link].world.y))
                if curWorldY > 1e-9, restWorldY > 1e-9 {
                    let curModelLen = restLengths[k] * (curWorldY / restWorldY)
                    if curModelLen > 1e-9 {
                        var pose = local[ln]
                        if pose.matrix != nil { pose.setLocal(pose.transform) }
                        let factor = targetLen / curModelLen
                        let nextY = Double(pose.scale.y) * factor
                        let clampedY = Swift.min(PoseClip.scaleRange.upperBound,
                                                 Swift.max(PoseClip.scaleRange.lowerBound, nextY))
                        pose.scale.y = Float(clampedY)
                        local[ln] = pose
                        frames.refresh(from: link, local: local)
                    }
                }
                try clamp(limits, only: link, frames: &frames, local: &local)
            }

        default:
            break
        }
    }
}
