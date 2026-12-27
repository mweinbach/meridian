import Foundation

/// One sampled world-space point along an entity's or rig joint's trajectory.
public struct MotionPathSample: Codable, Equatable, Sendable {
    public let tick: Int
    /// Sample time in seconds on Meridian's fixed 60 Hz clock (`Double(tick) / 60`).
    public let time: Double
    /// World-space position in meters.
    public let position: D3
    /// Estimated world-space velocity (tangent) in meters per second.
    public let velocity: D3
    /// True when an authored keyframe lands on this tick for the sampled entity or joint.
    public let isKeyframe: Bool

    public init(tick: Int, time: Double, position: D3, velocity: D3, isKeyframe: Bool) {
        self.tick = tick
        self.time = time
        self.position = position
        self.velocity = velocity
        self.isKeyframe = isKeyframe
    }
}

/// Deterministic, non-mutating trajectory sampled across a range of ticks.
public struct MotionPath: Codable, Equatable, Sendable {
    public static let maximumSamples = 4096

    public let entity: String
    public let joint: String?
    public let samples: [MotionPathSample]

    public init(entity: String, joint: String? = nil, samples: [MotionPathSample]) {
        self.entity = entity
        self.joint = joint
        self.samples = samples
    }
}

/// One bone segment of an onion-skin ghost pose in world space.
public struct OnionSkinSegment: Codable, Equatable, Sendable {
    public let joint: String
    public let parent: String?
    public let head: D3
    public let tail: D3
    public let rotation: Quaternion

    public init(joint: String, parent: String?, head: D3, tail: D3, rotation: Quaternion) {
        self.joint = joint
        self.parent = parent
        self.head = head
        self.tail = tail
        self.rotation = rotation
    }
}

/// One ghosted skeleton pose sampled at a tick offset from a reference frame.
public struct OnionSkinFrame: Codable, Equatable, Sendable {
    public static let maximumOffsets = 16

    public let tickOffset: Int
    public let tick: Int
    public let segments: [OnionSkinSegment]

    public init(tickOffset: Int, tick: Int, segments: [OnionSkinSegment]) {
        self.tickOffset = tickOffset
        self.tick = tick
        self.segments = segments
    }
}

extension Game {
    /// Sample the world-space motion path of an entity or one of its rig joints
    /// across `startTick...endTick` stepping by `step` (at most `4096` samples).
    /// Runs on a forked copy of the game so the live scene and its pose caches
    /// are never mutated.
    public func sampleMotionPath(entity id: String, joint: String? = nil,
                                 startTick: Int, endTick: Int, step: Int = 1,
                                 sequence: String? = nil) throws -> MotionPath {
        guard let source = entities[id] else {
            throw SceneError.invalidEntity(id, reason: "does not exist")
        }
        if let joint {
            guard assets.models[source.mesh]?.scene?.rig?.byName[joint] != nil else {
                throw TrackError("Entity '\(id)' has no joint '\(joint)'")
            }
        }
        if let sequence {
            guard let shot = cutscenes[sequence] else {
                throw SceneError.missingAsset(sequence)
            }
            if startTick > shot.duration || endTick > shot.duration {
                throw TrackError("Tick range \(startTick)...\(endTick) exceeds sequence '\(sequence)' duration (0...\(shot.duration))")
            }
        }
        guard step >= 1 else {
            throw TrackError("step must be >= 1, got \(step)")
        }
        guard endTick >= startTick else {
            throw TrackError("endTick (\(endTick)) must be >= startTick (\(startTick))")
        }
        guard startTick >= 0, Double(endTick) <= Curve.tickLimit else {
            throw TrackError("Tick range \(startTick)...\(endTick) must lie within 0...\(Int(Curve.tickLimit))")
        }
        let span = endTick - startTick
        let count = span / step + 1
        guard count <= MotionPath.maximumSamples else {
            throw TrackError("Motion path requests \(count) samples (startTick=\(startTick), endTick=\(endTick), step=\(step)); maximum allowed is \(MotionPath.maximumSamples)")
        }

        let keyTicks = motionPathKeyTicks(entity: id, joint: joint, startTick: startTick,
                                          endTick: endTick, sequence: sequence)
        let copy = try self.fork()
        var ticks: [Int] = []
        var positions: [D3] = []
        ticks.reserveCapacity(count)
        positions.reserveCapacity(count)

        var current = startTick
        while current <= endTick {
            let clock = try copy.evaluationClock(sequence: sequence, tick: current)
            let worldPos: D3
            if let joint {
                let (resolved, scene, local) = try copy.evaluatedPose(id, clock: clock)
                guard let rig = scene.rig, let idx = rig.byName[joint] else {
                    throw TrackError("Entity '\(id)' has no joint '\(joint)'")
                }
                let frames = PoseFrames(rig, local: local)
                let pt = D3(frames.frames[idx].t)
                let s = D3(resolved.scale)
                let scaled = D3(pt.x * s.x, pt.y * s.y, pt.z * s.z)
                worldPos = resolved.position + resolved.rotation.rotate(scaled)
            } else {
                let owned = copy.hasActiveDrivers
                if owned {
                    copy.driverStage = copy.computeDriverStage(clock: clock, recordEvaluations: false)
                }
                defer { if owned { copy.driverStage = nil } }
                let resolved = copy.entities[id]?.resolved(in: copy.entities, models: copy.assets.models, clock: clock)
                    ?? copy.entities[id]!
                worldPos = resolved.position
            }
            ticks.append(current)
            positions.append(Self.cleanVector(worldPos))
            if current > endTick - step { break }
            current += step
        }

        var samples: [MotionPathSample] = []
        samples.reserveCapacity(ticks.count)
        let last = ticks.count - 1
        for i in 0..<ticks.count {
            let vel: D3
            if ticks.count == 1 {
                vel = .zero
            } else if i == 0 {
                let dt = Double(ticks[1] - ticks[0]) / 60.0
                vel = dt > 0 ? (positions[1] - positions[0]) / dt : .zero
            } else if i == last {
                let dt = Double(ticks[last] - ticks[last - 1]) / 60.0
                vel = dt > 0 ? (positions[last] - positions[last - 1]) / dt : .zero
            } else {
                let dt = Double(ticks[i + 1] - ticks[i - 1]) / 60.0
                vel = dt > 0 ? (positions[i + 1] - positions[i - 1]) / dt : .zero
            }
            let t = ticks[i]
            samples.append(MotionPathSample(
                tick: t,
                time: Double(t) / 60.0,
                position: positions[i],
                velocity: Self.cleanVector(vel),
                isKeyframe: keyTicks.contains(t)
            ))
        }
        return MotionPath(entity: id, joint: joint, samples: samples)
    }

    /// Sample skeleton joint poses of `entity` at signed tick `offsets` (at most `16`)
    /// relative to `tick` (default current tick or active sequence playhead).
    /// Out-of-range ticks (`< 0` or past sequence duration) are omitted.
    /// Runs on a forked copy so the live scene is never mutated.
    public func sampleOnionSkin(entity id: String, offsets: [Int],
                                tick: Int? = nil, sequence: String? = nil) throws -> [OnionSkinFrame] {
        guard let source = entities[id] else {
            throw SceneError.invalidEntity(id, reason: "does not exist")
        }
        guard assets.models[source.mesh]?.scene?.rig != nil else {
            throw TrackError("Entity '\(id)' has no skinned model")
        }
        guard offsets.count <= OnionSkinFrame.maximumOffsets else {
            throw TrackError("At most \(OnionSkinFrame.maximumOffsets) onion-skin offsets are allowed, got \(offsets.count)")
        }
        let maxTick: Int
        let baseTick: Int
        if let sequence {
            guard let shot = cutscenes[sequence] else {
                throw SceneError.missingAsset(sequence)
            }
            maxTick = shot.duration
            baseTick = tick ?? (playback?.name == sequence ? playback!.tick : 0)
            guard (0...shot.duration).contains(baseTick) else {
                throw TrackError("Tick \(baseTick) is outside sequence '\(sequence)' (0...\(shot.duration))")
            }
        } else {
            maxTick = Int(Curve.tickLimit)
            baseTick = tick ?? self.tick
            guard baseTick >= 0, baseTick <= maxTick else {
                throw TrackError("Tick \(baseTick) must lie within 0...\(maxTick)")
            }
        }
        guard !offsets.isEmpty else { return [] }

        let copy = try self.fork()
        let ordered = Array(Set(offsets)).sorted()
        var framesOut: [OnionSkinFrame] = []
        framesOut.reserveCapacity(ordered.count)
        for offset in ordered {
            let (targetTick, overflow) = baseTick.addingReportingOverflow(offset)
            guard !overflow, targetTick >= 0, targetTick <= maxTick else { continue }
            let clock = try copy.evaluationClock(sequence: sequence, tick: targetTick)
            let (resolved, scene, local) = try copy.evaluatedPose(id, clock: clock)
            guard let rig = scene.rig else { continue }
            let poseFrames = PoseFrames(rig, local: local)
            let segments = Self.buildOnionSegments(rig: rig, frames: poseFrames, entity: resolved)
            framesOut.append(OnionSkinFrame(tickOffset: offset, tick: targetTick, segments: segments))
        }
        return framesOut
    }

    private static func buildOnionSegments(rig: GLTFRig, frames: PoseFrames, entity: Entity) -> [OnionSkinSegment] {
        let ePos = entity.position
        let eRot = entity.rotation
        let eScale = D3(entity.scale)
        var names: [String] = []
        var parents: [String?] = []
        var heads: [D3] = []
        var upDirs: [D3] = []
        var rotations: [Quaternion] = []
        var byName: [String: Int] = [:]

        for (i, link) in rig.links.enumerated() {
            guard let name = link.name else { continue }
            let f = frames.frames[i]
            let lp = D3(f.t)
            let scaled = D3(lp.x * eScale.x, lp.y * eScale.y, lp.z * eScale.z)
            let head = cleanVector(ePos + eRot.rotate(scaled))
            let parts = f.decomposed
            let jq = Quaternion(x: Double(parts.rotation.x), y: Double(parts.rotation.y),
                                z: Double(parts.rotation.z), w: Double(parts.rotation.w)).normalized ?? .identity
            let wRot = (eRot * jq).normalized ?? .identity
            let ly = D3(f.y)
            let sy = D3(ly.x * eScale.x, ly.y * eScale.y, ly.z * eScale.z)
            let wy = eRot.rotate(sy)
            let wyLen = ExtendedConstraintMath.norm(wy)
            let up = wyLen > 1e-12 ? wy / wyLen : wRot.rotate(D3(0, 1, 0))
            let parentName = link.parent >= 0 ? rig.links[link.parent].name : nil
            byName[name] = names.count
            names.append(name)
            parents.append(parentName)
            heads.append(head)
            upDirs.append(up)
            rotations.append(wRot)
        }

        var children = [[Int]](repeating: [], count: names.count)
        for i in names.indices {
            if let p = parents[i], let pi = byName[p] { children[pi].append(i) }
        }
        var tails = heads
        for i in names.indices {
            let up = upDirs[i]
            var best: Int?
            var bestDot = -Double.infinity
            for c in children[i] {
                let diff = heads[c] - heads[i]
                let d = ExtendedConstraintMath.norm(diff)
                guard d > 1e-6 else { continue }
                let align = (diff * up).sum() / d
                if align > bestDot {
                    bestDot = align
                    best = c
                }
            }
            if let best { tails[i] = heads[best] }
        }
        for i in names.indices where tails[i] == heads[i] {
            let parentLen: Double
            if let p = parents[i], let pi = byName[p] {
                parentLen = ExtendedConstraintMath.norm(tails[pi] - heads[pi]) * 0.6
            } else {
                parentLen = 0
            }
            tails[i] = cleanVector(heads[i] + upDirs[i] * Swift.max(0.02, parentLen))
        }

        var segments: [OnionSkinSegment] = []
        segments.reserveCapacity(names.count)
        for i in names.indices {
            segments.append(OnionSkinSegment(joint: names[i], parent: parents[i],
                                             head: heads[i], tail: tails[i], rotation: rotations[i]))
        }
        return segments
    }

    private func motionPathKeyTicks(entity id: String, joint: String?, startTick: Int,
                                    endTick: Int, sequence: String?) -> Set<Int> {
        var result = Set<Int>()
        let lo = Double(startTick), hi = Double(endTick)
        func record(_ tick: Double) {
            guard tick.isFinite, tick >= lo - 1e-6, tick <= hi + 1e-6 else { return }
            let rounded = tick.rounded()
            if abs(tick - rounded) <= 1e-6 { result.insert(Int(rounded)) }
        }
        func recordCurve(_ curve: Curve?) {
            guard let curve else { return }
            for key in curve.keys { record(key.tick) }
        }
        func recordStack(_ stack: PoseStack?) {
            guard let stack else { return }
            if let joint {
                let baked = stack.bakes.filter { $0.muted != true }.flatMap(\.joints)
                for track in (stack.joints ?? []) + baked where track.joint == joint {
                    track.rotation?.forEach(recordCurve)
                    track.translation?.forEach(recordCurve)
                    track.scale?.forEach(recordCurve)
                    recordCurve(track.weight)
                }
                for c in stack.constraints ?? [] where c.joint == joint {
                    recordCurve(c.influence)
                    recordCurve(c.offset)
                }
            } else {
                for c in stack.constraints ?? [] where c.joint == nil {
                    recordCurve(c.influence)
                    recordCurve(c.offset)
                }
            }
        }
        if let entity = entities[id] {
            if sequence == nil {
                recordStack(entity.poseStack)
                if joint != nil {
                    for cue in entity.clips ?? [] { record(Double(cue.tick)) }
                }
            }
        }
        if let sequence, let shot = cutscenes[sequence] {
            recordStack(shot.poses?[id])
            if joint != nil {
                for cue in shot.clips?[id] ?? [] { record(Double(cue.tick)) }
            } else {
                for actorKey in shot.actors?[id] ?? [] { record(Double(actorKey.tick)) }
                for track in shot.tracks ?? [] where track.target == .entity(id) {
                    if AnimationRegistry.transformPaths.contains(track.path) {
                        track.channels.forEach(recordCurve)
                    }
                }
            }
        } else if joint == nil {
            for loop in orderedLoops where loop.duration > 0 {
                let offset = loop.offset ?? 0
                let dur = loop.duration
                for track in loop.tracks where track.target == .entity(id) && AnimationRegistry.transformPaths.contains(track.path) {
                    for ch in track.channels {
                        for key in ch.keys {
                            let local = key.tick.rounded()
                            guard abs(key.tick - local) <= 1e-6 else { continue }
                            let k = Int(local)
                            let firstRep = Int((Double(startTick - offset - k) / Double(dur)).rounded(.up))
                            let lastRep = Int((Double(endTick - offset - k) / Double(dur)).rounded(.down))
                            guard firstRep <= lastRep else { continue }
                            for rep in firstRep...lastRep {
                                let wt = offset + rep * dur + k
                                if wt >= startTick && wt <= endTick { result.insert(wt) }
                            }
                        }
                    }
                }
            }
        }
        return result
    }

    private static func cleanVector(_ v: D3) -> D3 {
        let x = v.x.isFinite ? (v.x == 0 ? 0 : v.x) : 0
        let y = v.y.isFinite ? (v.y == 0 ? 0 : v.y) : 0
        let z = v.z.isFinite ? (v.z == 0 ? 0 : v.z) : 0
        return D3(x, y, z)
    }
}
