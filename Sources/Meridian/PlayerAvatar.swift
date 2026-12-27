import Foundation

/// Bind a skinned scene hierarchy to the character controller. The controller
/// owns world travel. In-place clips use actual ground distance, so walking
/// into a wall cannot advance a foot through its stance.
public struct PlayerAvatar: Codable, Equatable, Sendable {
    public var entity: String
    public var idle, walk: String
    public var run, air, leftFoot, rightFoot: String?
    public var walkStride, runStride, yawOffset: Float
    /// Adapt both animated legs to local ground. Each foot must name an
    /// ankle joint below a knee and thigh on the same character rig.
    public var groundFeet: Bool?
    /// Optional gameplay graph. Omit for the original idle/walk/run driver.
    public var locomotion: LocomotionGraph?

    public init(entity: String, idle: String, walk: String, run: String? = nil, air: String? = nil,
                leftFoot: String? = nil, rightFoot: String? = nil,
                walkStride: Float = 1.36, runStride: Float = 2.68, yawOffset: Float = .pi,
                groundFeet: Bool? = nil, locomotion: LocomotionGraph? = nil) {
        self.entity = entity
        self.idle = idle
        self.walk = walk
        self.run = run
        self.air = air
        self.leftFoot = leftFoot
        self.rightFoot = rightFoot
        self.walkStride = walkStride
        self.runStride = runStride
        self.yawOffset = yawOffset
        self.groundFeet = groundFeet
        self.locomotion = locomotion
    }

    func validate(_ actor: Entity?, assets: Assets) throws {
        func fail(_ reason: String) -> SceneError { .invalidEntity(entity, reason: reason) }
        guard let actor, actor.id == entity else { throw fail("does not exist; put the actor before making it the avatar") }
        guard actor.parent == nil else {
            throw fail("has parent \(actor.parent ?? ""). The avatar's controller places it in the world, so it cannot have a parent")
        }
        guard !actor.collides else { throw fail("is solid or has a body. The avatar is visual; the player's controller does its collision") }
        guard !actor.moves else { throw fail("has a velocity or spin. The avatar's controller moves it, so both must be 0") }
        guard actor.retarget == nil else { throw fail("uses a retarget. The avatar plays its model's own clips; remove retarget") }
        guard let model = assets.models[actor.mesh] else { throw fail("uses mesh \(actor.mesh), which is not a skinned model") }
        guard (0.1...20).contains(walkStride) else { throw fail("avatar walkStride is \(walkStride) m; use 0.1...20 m") }
        guard (0.1...20).contains(runStride) else { throw fail("avatar runStride is \(runStride) m; use 0.1...20 m") }
        guard yawOffset.isFinite else { throw fail("avatar yawOffset must be a finite angle in radians") }
        for (field, clip) in [("idle", idle), ("walk", walk), ("run", run), ("air", air)] {
            guard let clip, (model.animationDurations[clip] ?? 0) <= 0 else { continue }
            let known = model.animationDurations.filter { $0.value > 0 }.keys.sorted()
            throw fail("avatar \(field) clip \(clip) is not a clip of \(actor.mesh); "
                + (known.isEmpty ? "it has none, so make one with generateClip" : "its clips are " + Self.list(known)))
        }
        for (field, joint) in [("leftFoot", leftFoot), ("rightFoot", rightFoot)] {
            guard let joint, !model.jointNames.contains(joint) else { continue }
            let near = model.jointNames.filter { $0.lowercased().hasSuffix(joint.lowercased()) }
            throw fail("avatar \(field) \(joint) is not a joint of \(actor.mesh)"
                + (near.isEmpty ? "; see /models/\(actor.mesh)/jointNames" : "; did you mean " + Self.list(near) + "?"))
        }
        if groundFeet == true && !model.canGroundFeet(left: leftFoot, right: rightFoot) {
            throw fail("avatar groundFeet needs leftFoot and rightFoot, each an ankle below a knee and a thigh of \(actor.mesh)")
        }
        try locomotion?.validate(on: model)
    }

    private static func list(_ names: [String]) -> String {
        names.count <= 8 ? names.joined(separator: ", ") : names.prefix(8).joined(separator: ", ") + " and \(names.count - 8) more"
    }

    func validateHierarchy(_ entities: [String: Entity], assets: Assets) throws {
        try validate(entities[entity], assets: assets)
        for item in entities.values where item.collides {
            var parent = item.parent
            while let id = parent {
                guard id != entity else {
                    throw SceneError.invalidEntity(item.id, reason: "is solid or has a body under the avatar \(entity). The controller does the avatar's collision; make it visual-only or move it out")
                }
                parent = entities[id]?.parent
            }
        }
    }
}

struct DrivenActor {
    let id: String, feet: D3, yaw: Float, hidden: Bool
    let sample: PoseSample
}

extension Game {
    public func setAvatar(_ value: PlayerAvatar?) throws {
        if let value {
            guard routes[value.entity] == nil else {
                throw SceneError.invalidEntity(value.entity, reason: "is navigating. Stop it with navigate to null before making it the avatar")
            }
            try value.validateHierarchy(entities, assets: assets)
        }
        if avatar != value {
            locomotionPlayer = try Self.makeLocomotion(value, in: entities, assets: assets)
            if avatar?.entity != value?.entity { invalidateOcean() }
            else { invalidateOceanFrame() }
        }
        avatar = value
        footPoseCache = nil
    }

    public func movementSpeed(sprinting: Bool) -> Float {
        if viewMode == .fly { return sprinting ? 150 : 25 }
        if avatar != nil { return sprinting && avatar?.run != nil ? 4.65 : 1.46 }
        return sprinting ? 10 : 5
    }

    var gameplayClock: PoseClock {
        gameplayClock(at: tick)
    }

    func gameplayClock(at tick: Int) -> PoseClock {
        PoseClock(worldTick: tick, avatar: drivenActor(hide: false, at: tick),
                  game: avatar?.groundFeet == true ? self : nil)
    }

    func drivenActor(hide: Bool, at sampleTick: Int? = nil) -> DrivenActor? {
        guard let player, let avatar, let actor = entities[avatar.entity], let model = assets.models[actor.mesh] else { return nil }
        let (heading, cycle, effort) = player.gait
        let phase = (cycle < 0 ? 1 : Float.zero) + cycle / (2 * .pi)
        let seconds = Float(Double(sampleTick ?? tick) * Self.timeStep)
        let idle = ClipSample(clip: avatar.idle, time: seconds, loop: true)
        func step(_ clip: String) -> ClipSample {
            let duration = model.scene?.clips.first(where: { $0.name == clip })?.duration ?? 1
            return ClipSample(clip: clip, time: phase * duration, loop: true)
        }
        let pose: PoseSample
        if let locomotionPlayer {
            pose = locomotionPlayer.sample
        } else if !player.grounded && !player.swimming, let air = avatar.air {
            pose = PoseSample(current: ClipSample(clip: air, time: seconds, loop: true))
        } else if effort < 0.002 {
            pose = PoseSample(current: idle)
        } else if let run = avatar.run, effort > 0.36 {
            pose = PoseSample(current: step(run), previous: step(avatar.walk), weight: softwareSmooth(0.36, 0.83, effort))
        } else {
            pose = PoseSample(current: step(avatar.walk), previous: idle, weight: softwareSmooth(0, 0.245, effort))
        }
        return DrivenActor(id: actor.id, feet: player.feet, yaw: (heading ?? camera.yaw) + avatar.yawOffset,
                           hidden: hide && !player.showsBody, sample: pose)
    }

    /// Posed joint origin, in world meters. Use the same clip clock as
    /// skinning, cutscenes, attached props and the third-person driver.
    public func jointPosition(_ joint: String, on id: String) -> D3? {
        withDriverStage {
            guard let entity = presentedEntity(id) else { return nil }
            return jointPosition(joint, on: entity, clock: poseClock)
        }
    }

    func jointPosition(_ joint: String, on entity: Entity, clock: PoseClock) -> D3? {
        guard let model = assets.models[entity.mesh],
              let rig = model.scene?.rig, let i = rig.byName[joint] else { return nil }
        let source = entity.retarget.flatMap { assets.models[$0.source] }
        guard let delta = model.jointDelta(joint, animation: entity.animation, retarget: entity.retarget,
                                           source: source, time: Float(clock.worldTick) / 60,
                                           sample: clock.sample(entity)) else { return nil }
        let posed = delta.point(rig.links[i].world.t)
        return entity.position + Basis(entity).rotate(D3(posed * entity.scale))
    }

    /// Cinematically staged walking uses the same two foot plants per cycle
    /// as the controller. Infer contact from clip time rather than camera FPS.
    func stagedFootstep() {
        guard let avatar, let playback, let shot = activeCutscene, shot.actors?[avatar.entity] != nil,
              let actor = presentedEntity(avatar.entity), actor.hidden != true,
              let sample = poseClock.motion(actor), let clip = sample.current.clip, sample.weight > 0.35,
              clip == avatar.walk || clip == avatar.run, let model = assets.models[actor.mesh],
              let seconds = model.scene?.clips.first(where: { $0.name == clip })?.duration, seconds > 0 else { return }
        let time = sample.current.time
        let oldTick = max(0, playback.tick - 1)
        var prior = poseClock
        prior.playback?.tick = oldTick
        let priorSample = prior.motion(actor), previous = priorSample?.current
        let phase = floorf(2 * time / seconds)
        guard playback.tick == 0 || previous?.clip != clip || (priorSample?.weight ?? 0) <= 0.35 ||
              floorf(2 * (previous?.time ?? 0) / seconds) != phase else { return }
        let left = abs(phase.truncatingRemainder(dividingBy: 2)) == 1
        let joint = left ? avatar.leftFoot : avatar.rightFoot
        let foot = joint.flatMap { jointPosition($0, on: avatar.entity) } ?? actor.position
        let point = D3(foot.x, actor.position.y, foot.z)
        let hit = footSupport(at: point)
        let surface = hit?.surface ?? terrain?.footing(at: point) ?? .stone
        let event = Footfall(tick: tick, actor: actor.id, point: hit?.point ?? point, surface: surface,
                             left: left, landing: false, force: clip == avatar.walk ? 0.65 : 1,
                             wetness: weather(at: hit?.point ?? point)?.wetness ?? 0,
                             sound: footstepSounds[surface.rawValue]?.first, support: hit?.collider)
        var oldActor = actor
        prior.place(&oldActor)
        var travel = (actor.position - oldActor.position) / Self.timeStep
        travel.y = 0
        // A cut can jump the root between locations. For a stationary
        // or cut pose use the in-place clip's authored stride instead.
        if travel.norm < 0.01 || travel.norm > 40 {
            let stride = clip == avatar.walk ? avatar.walkStride : avatar.runStride
            let heading = Double(actor.yaw - avatar.yawOffset)
            travel = D3(sin(heading), 0, -cos(heading)) * Double(stride / seconds)
        }
        emitFootfall(event, travel: travel)
    }
}
