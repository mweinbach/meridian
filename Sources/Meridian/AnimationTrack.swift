import Foundation

/// A motion starts at a world tick or a sequence-local tick. The old clip
/// continues advancing during the fade. Looping can be disabled to hold the
/// last authored frame. A missing clip selects the rig's rest pose.
public struct AnimationKey: Codable, Hashable, Sendable {
    public var tick: Int
    public var clip: String?
    public var fadeTicks: Int?
    public var speed, offset: Float?
    public var loop: Bool?

    public init(tick: Int, clip: String?, fadeTicks: Int = 0, speed: Float = 1, offset: Float = 0, loop: Bool = true) {
        self.tick = tick
        self.clip = clip
        self.fadeTicks = fadeTicks
        self.speed = speed
        self.offset = offset
        self.loop = loop
    }

    func sample(at tick: Int) -> ClipSample { sample(at: Double(tick)) }

    func sample(at time: Double) -> ClipSample {
        let seconds = Float((time - Double(tick)) / 60)
        return ClipSample(clip: clip, time: (offset ?? 0) + seconds * (speed ?? 1), loop: loop ?? true)
    }
}

struct ClipSample: Hashable, Sendable {
    let clip: String?
    let time: Float
    let loop: Bool
}

struct PoseSample: Hashable, Sendable {
    let current: ClipSample
    var previous: ClipSample?
    var weight: Float = 1
    var locomotion: LocomotionMix?
    var grounded: GroundedPose?
    var reaches: [ReachSample] = []
    var layers: [LayerSample] = []
    var keys: [JointSample] = []
    var driverJoints: [DriverJointSample] = []
    var constraints: [ConstraintSample] = []
    /// A partial world take lands between the world and sequence solves.
    var worldConstraintCount = 0
    var worldBake: [JointSample] = []
    var sequenceBake: [JointSample] = []
    var controls: [CharacterControlSample] = []
    var ragdoll: RagdollSample?
    /// Shape key values set on the entity, in name order.
    var shapeKeys: [ShapeKeySample] = []
}

/// Use the same sampler for mesh skinning and joint-relative children. Only
/// actors explicitly staged by the director take on the sequence's clock.
struct PoseClock {
    let worldTick: Int
    var playback: CutscenePlayback?
    var shot: Cutscene?
    var avatar: DrivenActor?
    var game: Game?
    /// World-clock loops with entity tracks, in name order.
    var loops: [SceneLoop] = []
    /// The game whose ragdoll bodies pose their actors. Nil shows animation alone.
    var simulated: Game?
    /// Apply pose stacks. Off while resolving their targets.
    var posing = true
    /// Presentation between ticks: curves and clips sample this far past the tick.
    var fraction: Double = 0
    /// Constraints skipped temporarily while capturing a pre-switch world pose.
    var skippedConstraints: Set<SkippedConstraint> = []
    /// Replacing a take records its live source, never its old edited keys.
    var recordingTake: (entity: String, sequence: String?, name: String)?

    /// Layers in order: driven avatar, world loops, actor keys, then the
    /// sequence's property tracks. Each later layer wins for what it writes.
    func place(_ entity: inout Entity) {
        if let stage = game?.driverStage, let driven = stage.entities[entity.id] {
            entity = driven
            return
        }
        if let avatar, avatar.id == entity.id {
            entity.position = avatar.feet
            entity.yaw = avatar.yaw
            if avatar.hidden { entity.hidden = true }
        }
        for loop in loops { loop.tracks.apply(to: &entity, at: loop.time(at: Double(worldTick) + fraction)) }
        if let keys = shot?.actors?[entity.id], let tick = playback?.tick {
            ActorKey.apply(fraction == 0 ? keys.segment(at: tick) : keys.segment(at: Double(tick) + fraction), to: &entity)
        }
        if let tracks = shot?.tracks, let tick = playback?.tick { tracks.apply(to: &entity, at: Double(tick) + fraction) }
        if game != nil { follow(&entity) }
    }

    func sample(_ entity: Entity) -> PoseSample? {
        var sample = motion(entity)
        guard let game else { return posed(sample, entity) }
        // Only sample ground on demand for this actor. Resolving the ordinary
        // colliders visited by a floor probe must never start another probe.
        if let binding = game.avatar, binding.groundFeet == true, entity.id == binding.entity,
           game.player?.grounded == true || shot?.actors?[entity.id] != nil,
           let raw = sample, let clip = raw.current.clip,
           raw.locomotion != nil || clip == binding.idle || clip == binding.walk || clip == binding.run,
           var actor = game.entities[entity.id] {
            place(&actor)
            sample = game.groundedPose(raw, actor: actor, avatar: binding)
        }
        guard let tracks = shot?.reaches?[entity.id], let tick = playback?.tick else { return posed(sample, entity) }
        let reaches = reachSamples(tracks, at: tick, on: entity, game: game)
        guard !reaches.isEmpty else { return posed(sample, entity) }
        var adjusted = sample ?? PoseSample(current: ClipSample(clip: nil, time: 0, loop: false))
        adjusted.reaches = reaches
        return posed(adjusted, entity)
    }

    func motion(_ entity: Entity) -> PoseSample? {
        let staged = shot?.actors?[entity.id] != nil || shot?.clips?[entity.id] != nil
        if !staged, let avatar, entity.id == avatar.id { return avatar.sample }
        let presented = staged ? (playback?.tick ?? worldTick) : worldTick
        // A blended state keeps the nearer tick's counters, so the fraction
        // may be negative; keys are looked up at the tick the time falls in.
        let tick = self.fraction == 0 ? presented : Int((Double(presented) + self.fraction).rounded(.down))
        let fraction = Double(presented) + self.fraction - Double(tick)
        let base = entity.animation ?? entity.retarget?.clip
        let initial = ClipSample(clip: base, time: Float((Double(tick) + fraction) / 60), loop: true)
        guard let track = shot?.clips?[entity.id] ?? entity.clips, let first = track.first, first.tick <= tick else {
            return base == nil ? nil : PoseSample(current: initial)
        }
        var i = 0, end = track.count
        while i + 1 < end {
            let mid = (i + end) / 2
            if track[mid].tick <= tick { i = mid } else { end = mid }
        }
        let key = track[i], age = Double(tick - key.tick) + fraction, fade = key.fadeTicks ?? 0
        let now = key.sample(at: Double(tick) + fraction)
        if age >= Double(fade) { return PoseSample(current: now) }
        let prior = i == 0 ? initial : track[i - 1].sample(at: Double(tick) + fraction)
        let t = fraction == 0 ? Float(tick - key.tick) / Float(fade) : Float(age / Double(fade))
        return PoseSample(current: now, previous: prior, weight: t * t * (3 - 2 * t))
    }
}

extension Game {
    var poseClock: PoseClock {
        let shot = activeCutscene
        return PoseClock(worldTick: tick, playback: playback, shot: shot, avatar: drivenActor(hide: playback == nil),
                         game: avatar?.groundFeet == true || shot?.reaches != nil || posesNeedPresentation || hasActiveDrivers ? self : nil,
                         loops: animations.isEmpty ? [] : orderedLoops.filter { $0.tracks.animatesEntities },
                         simulated: ragdolls.isEmpty ? nil : self, fraction: presentationFraction)
    }

    /// Runtime state change. Keep the previous key only while it can contribute
    /// to this transition, so a long session doesn't build an unbounded timeline.
    public func playAnimation(_ clip: String?, on id: String, fadeTicks: Int = 0, speed: Float = 1,
                              offset: Float = 0, loop: Bool = true) throws {
        guard var actor = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist, so it cannot play a clip") }
        let cue = AnimationKey(tick: tick, clip: clip, fadeTicks: fadeTicks, speed: speed, offset: offset, loop: loop)
        var keys = [cue]
        if fadeTicks > 0, var last = actor.clips?.last(where: { $0.tick < tick }) {
            last.fadeTicks = 0
            keys.insert(last, at: 0)
        }
        actor.clips = keys
        try upsert(actor)
    }
}

extension Assets {
    func validateClips(_ keys: [AnimationKey], on entity: Entity, through end: Int = Int.max / 2) throws {
        func fail(_ reason: String) -> SceneError { .invalidEntity(entity.id, reason: reason) }
        guard let model = models[entity.mesh] else { throw fail("plays clips, but its mesh \(entity.mesh) is not a skinned model") }
        guard (1...4096).contains(keys.count) else { throw fail("clips has \(keys.count) keys; use 1...4096") }
        var previousEnd = -1, previousTick = -1
        var checked = Set<String>()
        for (i, key) in keys.enumerated() {
            let fade = key.fadeTicks ?? 0, label = "clip key \(i) at tick \(key.tick)"
            guard key.tick > previousTick else { throw fail("\(label) must come after tick \(previousTick); keep keys in increasing tick order") }
            guard key.tick >= previousEnd else { throw fail("\(label) starts before the previous fade ends at tick \(previousEnd)") }
            guard key.tick <= end else { throw fail("\(label) is after the end at tick \(end)") }
            guard (0...216000).contains(fade), fade <= end - key.tick else {
                throw fail("\(label) fadeTicks is \(fade); use 0...\(min(216000, end - key.tick)) so the fade ends in time")
            }
            guard (-16...16).contains(key.speed ?? 1) else { throw fail("\(label) speed must be -16...16") }
            guard abs(key.offset ?? 0) <= 1e6 else { throw fail("\(label) offset must be within ±1e6 s") }
            previousTick = key.tick
            previousEnd = key.tick + fade
            guard let clip = key.clip, checked.insert(clip).inserted else { continue }
            if var transfer = entity.retarget {
                guard let source = models[transfer.source] else { throw SceneError.missingAsset(transfer.source) }
                transfer.clip = clip
                try model.validateRetarget(transfer, from: source)
            } else if !model.animations.contains(clip) { throw SceneError.missingAsset(clip) }
        }
    }
}

extension GLTFScene {
    func sampled(_ sample: PoseSample, skeleton: Set<Int>? = nil) throws -> [GLTFPose] {
        if let motion = sample.locomotion { return try sampledLocomotion(motion, skeleton: skeleton) }
        func evaluate(_ key: ClipSample) throws -> [GLTFPose] {
            guard let name = key.clip else { return poses }
            guard let clip = clips.first(where: { $0.name == name }) else { throw GLTFError("Unknown clip \(name)") }
            var local = poses
            try clip.apply(time: key.time, to: &local, skeleton: skeleton, loop: key.loop)
            return local
        }
        guard let previous = sample.previous, sample.weight < 1 else { return try evaluate(sample.current) }
        if sample.weight == 0 { return try evaluate(previous) }
        let a = try evaluate(previous), t = sample.weight
        var b = try evaluate(sample.current)
        for i in b.indices where skeleton?.contains(i) != false && b[i].matrix == nil {
            b[i].translation = mix(a[i].translation, b[i].translation, t)
            b[i].scale = mix(a[i].scale, b[i].scale, t)
            b[i].rotation = try gltfSlerp(a[i].rotation, b[i].rotation, t)
            for j in b[i].weights.indices { b[i].weights[j] = a[i].weights[j] * (1 - t) + b[i].weights[j] * t }
        }
        return b
    }
}

extension Model {
    public var animationDurations: [String: Float] {
        if let alembic, alembic.duration > 0 { return [AlembicCache.clip: Float(alembic.duration)] }
        return Dictionary(uniqueKeysWithValues: (scene?.clips ?? []).map { ($0.name, $0.duration) })
    }

    func pose(_ sample: PoseSample, binding: Retarget?, source: Model?) throws -> [GLTFPose] {
        guard let scene else { throw GLTFError("No animation data") }
        var local: [GLTFPose]
        if let binding {
            guard let source else { throw GLTFError("Missing retarget source") }
            local = try RetargetPose(binding, source: source, target: self).localPose(sample)
            // A retarget returns its joints as matrices, which layers, joint keys
            // and constraints skip as fixed. It only turns and moves a rest
            // transform, so the components can be recovered without loss.
            if !sample.layers.isEmpty || !sample.keys.isEmpty || !sample.driverJoints.isEmpty || !sample.constraints.isEmpty
                || !sample.worldBake.isEmpty || !sample.sequenceBake.isEmpty || !sample.controls.isEmpty {
                for n in local.indices where local[n].matrix != nil && scene.poses[n].matrix == nil {
                    local[n].setLocal(local[n].transform)
                }
            }
        } else if let grounded = sample.grounded, grounded.skeleton === scene.rig?.plans {
            local = grounded.local
        } else {
            local = try scene.sampled(sample)
        }
        try scene.layer(sample, onto: &local)
        if !sample.driverJoints.isEmpty { scene.apply(sample.driverJoints, to: &local) }
        for reach in sample.reaches {
            let goal = reach.goal
            guard let rig = scene.rig, let chain = LimbChain(rig, root: goal.root, joint: goal.joint, end: goal.end)
            else { throw GLTFError("Missing reach chain") }
            let pose = LimbPose(rig, local: local)
            try pose.reach(chain, target: goal.target, pole: goal.pole, weight: reach.weight, local: &local)
        }
        if sample.worldBake.isEmpty && sample.sequenceBake.isEmpty {
            try scene.constrain(sample.constraints, local: &local)
        } else {
            // Live dependents see corrected targets. A chain that writes both
            // owned and live links may run, then only its owned links reset.
            func solve(_ pass: ArraySlice<ConstraintSample>, with keys: [JointSample]) throws {
                let overrides = PoseSample(current: sample.current, keys: keys)
                if !keys.isEmpty { try scene.layer(overrides, onto: &local) }
                guard !pass.isEmpty else { return }
                try scene.constrain(Array(pass), local: &local)
                if !keys.isEmpty { try scene.layer(overrides, onto: &local) }
            }
            try solve(sample.constraints.prefix(sample.worldConstraintCount), with: sample.worldBake)
            try solve(sample.constraints.dropFirst(sample.worldConstraintCount), with: sample.sequenceBake)
        }
        if !sample.controls.isEmpty {
            // A take owns only its keyed joints. Keep the rest of the control rig live.
            let owned = Set((sample.worldBake + sample.sequenceBake).map(\.joint))
            for control in sample.controls {
                let saved = control.joints.compactMap { name -> Int? in
                    guard owned.contains(name), let rig = scene.rig, let link = rig.byName[name] else { return nil }
                    return rig.links[link].node
                }.map { ($0, local[$0]) }
                try scene.apply(control, to: &local)
                for (node, pose) in saved { local[node] = pose }
            }
        }
        scene.apply(sample.shapeKeys, to: &local)
        if let ragdoll = sample.ragdoll { scene.apply(ragdoll, to: &local) }
        return local
    }

    func parts(sample: PoseSample, binding: Retarget?, source: Model?, useControl: Bool = false) -> [Part] {
        if let alembic { return alembic.parts(for: sample, rest: parts) }
        guard let scene else { return parts }
        let rest = useControl ? control?.parts ?? parts : parts
        return (try? scene.bake(local: pose(sample, binding: binding, source: source), rest: rest)) ?? rest
    }
}
