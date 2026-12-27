import Foundation

extension Ragdoll {
    /// Weight and power on a clock: the stored values, replaced by the world
    /// clock's keys and then by those of the sequence that is playing.
    func levels(worldTick: Int, playback: CutscenePlayback?) -> (weight: Double, power: Double) {
        var levels = (weight, power)
        func apply(_ keyed: Keys?, at tick: Int) {
            guard let keyed else { return }
            if let curve = keyed.weight { levels.0 = curve.value(at: Double(tick)) }
            if let curve = keyed.power { levels.1 = curve.value(at: Double(tick)) }
        }
        if let keys {
            apply(keys[""], at: worldTick)
            if let playback { apply(keys[playback.name], at: playback.tick) }
        }
        return (min(1, max(0, levels.0)), min(1, max(0, levels.1)))
    }
}

extension Game {
    /// The pose clock a number of ticks ahead, as the step will leave it.
    func ragdollClock(ahead: Int) -> PoseClock {
        let now = poseClock
        var playback = now.playback
        if ahead != 0, var playing = playback, !playing.paused, let shot = now.shot {
            playing.tick = min(playing.tick + ahead, shot.duration)
            playback = playing
        }
        return PoseClock(worldTick: now.worldTick + ahead, playback: playback, shot: now.shot, avatar: now.avatar,
                         game: self, loops: now.loops)
    }

    /// Where the animation alone puts each bone's body on a clock.
    func ragdollTargets(_ actor: String, _ ragdoll: Ragdoll, clock: PoseClock) -> [(position: D3, rotation: Quaternion)]? {
        var plain = clock
        plain.simulated = nil
        guard let (entity, scene, local) = try? evaluatedPose(actor, clock: plain), let rig = scene.rig else { return nil }
        let frames = PoseFrames(rig, local: local).frames
        let turn = entity.rotation, scale = D3(entity.scale)
        var targets: [(position: D3, rotation: Quaternion)] = []
        targets.reserveCapacity(ragdoll.bones.count)
        for bone in ragdoll.bones {
            guard let link = rig.byName[bone.joint] else { return nil }
            let parts = frames[link].decomposed, q = TrackRotation(parts.rotation)
            let joint = turn * Quaternion(x: q.x, y: q.y, z: q.z, w: q.w)
            guard let rotation = (joint * bone.offset.rotation.conjugate).normalized else { return nil }
            let origin = entity.position + turn.rotate(D3(parts.translation) * scale)
            let position = origin - rotation.rotate(bone.offset.position)
            guard position.inWorld else { return nil }
            targets.append((position, rotation))
        }
        return targets
    }

    /// Put every body on the animation as it is presented now, at rest.
    func poseRagdoll(_ actor: String) {
        guard let ragdoll = ragdolls[actor], let targets = ragdollTargets(actor, ragdoll, clock: ragdollClock(ahead: 0)) else { return }
        for (bone, target) in zip(ragdoll.bones, targets) {
            carry(bone.body) { body in
                body.position = target.position
                body.rotation = target.rotation
                body.velocity = .zero
                body.body?.angularVelocity = nil
                body.body?.kind = .kinematic
            }
        }
    }

    /// A drive given as a frequency, in physical units for one joint. The
    /// joint turns everything beyond it against everything before it, so the
    /// inertia that sets its stiffness is that of the two sides about the
    /// joint, not of the two bodies it happens to connect: a spine that only
    /// counted its own vertebra could not hold up the chest, arms and head.
    private func ragdollGains(_ spring: Joint.Spring, _ ragdoll: Ragdoll, bone: Int, parents index: [String: Int]) -> Joint.Spring {
        guard let frequency = spring.frequency, let own = entities[ragdoll.bones[bone].body] else { return spring }
        let anchor = own.position + own.rotation.rotate(ragdoll.bones[bone].offset.position)
        // Bones are listed parent before child, so one pass marks the subtree.
        var beyond = [Bool](repeating: false, count: ragdoll.bones.count)
        beyond[bone] = true
        var far = 0.0, near = 0.0, held = false
        for (n, part) in ragdoll.bones.enumerated() {
            guard let body = entities[part.body], let material = body.body else { continue }
            if n > bone, let link = part.link, let parent = mechanisms.joints[link]?.b.flatMap({ index[$0] }), beyond[parent] { beyond[n] = true }
            let size = D3(body.scale), arm = body.position - anchor, mass = Double(material.mass)
            let inertia = mass * (arm.projected(on: arm) + size.projected(on: size) / 18)
            if beyond[n] { far += inertia } else if material.kind != .dynamic { held = true } else { near += inertia }
        }
        let moved = held || near <= 0 ? far : far * near / (far + near)
        let omega = 2 * Double.pi * frequency
        return Joint.Spring(stiffness: omega * omega * moved, damping: 2 * (spring.dampingRatio ?? 1) * omega * moved,
                            maxForce: spring.maxForce)
    }

    /// Before each physics step: carry the bodies that follow the animation,
    /// release the ones that simulate, aim the drives of powered joints at
    /// the pose the clip takes at the end of the tick, and bring the actor
    /// along under a body that has fallen.
    func driveRagdolls() {
        let clock = ragdollClock(ahead: 1), dt = Game.timeStep
        for actor in ragdolls.keys.sorted() {
            let ragdoll = ragdolls[actor]!
            let (weight, keyedPower) = ragdoll.levels(worldTick: clock.worldTick, playback: clock.playback)
            var power = keyedPower
            let simulated = weight > 0
            let active = simulated && power > 0 && ragdoll.balance != nil && ragdoll.mode(of: ragdoll.bones[0]) == .powered
            let needed = !simulated || active || ragdoll.bones.contains {
                let mode = ragdoll.mode(of: $0)
                return mode == .animated || (mode == .powered && power > 0) || entities[$0.body]?.body?.kind != .dynamic
            }
            var targets = needed ? ragdollTargets(actor, ragdoll, clock: clock) : nil
            if active, var pose = targets {
                power = balanceRagdoll(actor, ragdoll, power: power, targets: &pose)
                targets = pose
            } else if ragdoll.controller != nil {
                ragdolls[actor]?.controller = nil
            }
            var index = [String: Int]()
            let ragdollMass = active ? ragdoll.bones.reduce(0.0) { $0 + Double(entities[$1.body]?.body?.mass ?? 0) } : 0
            for (n, bone) in ragdoll.bones.enumerated() { index[bone.body] = n }
            for (n, bone) in ragdoll.bones.enumerated() {
                guard let body = entities[bone.body] else { continue }
                let mode = ragdoll.mode(of: bone)
                var motion = RigidMotion()
                if let target = targets?[n] {
                    motion.linear = (target.position - body.position) / dt
                    motion.angular = (target.rotation * body.rotation.conjugate).rotationVector / dt
                    // A cut or a body returning from the floor is not a sweep.
                    if motion.linear.norm > 60 || motion.angular.norm > 60 { motion = RigidMotion() }
                }
                if !simulated || mode == .animated {
                    guard let target = targets?[n] else { continue }
                    mechanisms.prescribed[bone.body] = motion
                    carry(bone.body) { body in
                        body.position = target.position
                        body.rotation = target.rotation
                        body.velocity = .zero
                        body.body?.angularVelocity = nil
                        body.body?.kind = .kinematic
                    }
                } else if body.body?.kind != .dynamic {
                    // Released with the velocity the clip was giving it.
                    carry(bone.body) { body in
                        body.velocity = motion.linear
                        body.body?.angularVelocity = motion.angular == .zero ? nil : V3(motion.angular)
                        body.body?.kind = .dynamic
                    }
                    wakeIsland(of: bone.body)
                }
                if let hit = ragdoll.hit, hit.joint == bone.joint, let part = entities[bone.body], let mass = part.body?.mass {
                    setMotion(bone.body, velocity: part.velocity + hit.impulse / Double(mass), angular: part.body?.angularVelocity)
                    ragdolls[actor]?.hit = nil
                }
                guard let link = bone.link, let joint = mechanisms.joints[link], var drive = joint.drive else { continue }
                var spring = Ragdoll.slack
                if simulated, mode == .powered, power > 0, let targets, let parent = joint.b.flatMap({ index[$0] }) {
                    spring = ragdoll.drive(power: power)
                    if spring.frequency != nil { spring = ragdollGains(spring, ragdoll, bone: n, parents: index) }
                    if active {
                        let limit = 3 * ragdollMass * power
                        spring.maxForce = min(spring.maxForce ?? limit, limit)
                    }
                    let frameA = targets[n].rotation * joint.frameA.rotation, frameB = targets[parent].rotation * joint.frameB.rotation
                    drive.target = (frameB.conjugate * frameA).normalized ?? drive.target
                }
                drive.spring = spring
                if joint.drive != drive {
                    mechanisms.joints[link]!.drive = drive
                    // A drive that asks for something new moves a resting limb.
                    wakeIsland(of: bone.body)
                }
            }
            // A root on the animation is placed by the actor, so it cannot lead it.
            if !active, weight >= 1, ragdoll.follow, ragdoll.mode(of: ragdoll.bones[0]) != .animated, let root = entities[ragdoll.bones[0].body], let own = entities[actor] {
                let hips = root.position + root.rotation.rotate(ragdoll.bones[0].offset.position)
                var floor = Double.infinity
                for bone in ragdoll.bones {
                    guard let body = entities[bone.body] else { continue }
                    floor = min(floor, body.position.y - RigidBody(body).extent.y)
                }
                let place = D3(hips.x, floor.isFinite ? floor + ragdoll.ground : own.position.y, hips.z)
                if place.inWorld, place != own.position { carry(actor) { $0.position = place } }
            }
        }
    }
}
