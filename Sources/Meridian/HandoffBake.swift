import Foundation

extension Game {
    /// Build against a local copy so a failed reach, track conflict or rig error
    /// cannot leave a partial space switch, stop playback or clear momentum.
    @discardableResult
    public func setPropHandoff(_ request: PropHandoff, on prop: String, in sequence: String,
                               recapture: Bool = false) throws -> PropHandoff {
        guard var shot = cutscenes[sequence] else { throw SceneError.missingAsset(sequence) }
        try request.check(prop: prop, duration: shot.duration)
        let previous = try shot.removeHandoffKeys(prop)
        let body = try checkHandoffWriters(prop, plan: request, shot: shot)
        let sampler = HandSampler(game: self, sequence: sequence, loops: poseClock.loops)
        var plan = request
        if !recapture, let previous, previous.giver == plan.giver, previous.receiver == plan.receiver,
           previous.meeting == plan.meeting, var contacts = previous.contacts {
            // A change to the base motion can move a contact even at the same
            // tick. Leave a free-moving wrist alone whenever it still matches.
            contacts.pinGive = try sampler.needsPin(plan.giver, at: plan.handOff.tick, goal: contacts.give, shot: shot)
            contacts.pinDrop = try sampler.needsPin(plan.receiver, at: plan.letGo.tick, goal: contacts.drop, shot: shot)
            plan.contacts = contacts
        } else {
            let staged = ConstraintTransform(translation: body.position, quaternion: body.rotation)
            let rest = recapture && playback == nil ? staged : previous?.contacts?.rest ?? staged
            plan.contacts = try sampler.capture(plan, rest: rest, shot: shot)
        }
        var handoffs = shot.handoffs ?? [:]
        handoffs[prop] = plan
        shot.handoffs = handoffs
        try shot.validateHandoffs(entities: entities)
        shot.installPins(plan)
        // Validate names, ancestry, stack limits and windows before solving any
        // generated constraint. No temporary shot ever goes into the live game.
        try shot.validatePoses(entities: entities, assets: assets)
        let motion = try sampler.compile(plan, prop: prop, shot: shot)
        shot.tracks = (shot.tracks ?? []) + motion
        try setCutscene(shot, named: sequence)
        return plan
    }

    /// Detach keeps the editable ordinary keys, remove also removes our bake.
    public func removePropHandoff(on prop: String, in sequence: String, keepKeys: Bool = false) throws {
        guard var shot = cutscenes[sequence], shot.handoffs?[prop] != nil else {
            throw TrackError("No handoff for \(prop) in \(sequence)")
        }
        if keepKeys {
            shot.handoffs?[prop] = nil
            if shot.handoffs?.isEmpty == true { shot.handoffs = nil }
        } else {
            try shot.removeHandoffKeys(prop)
        }
        try setCutscene(shot, named: sequence)
    }

    private func checkHandoffWriters(_ prop: String, plan: PropHandoff, shot: Cutscene) throws -> Entity {
        guard let body = entities[prop], body.body?.kind == .dynamic, body.parent == nil else {
            throw TrackError("Use an unparented dynamic body for \(prop)")
        }
        func controlsProp(_ track: PropertyTrack) -> Bool {
            track.target == .entity(prop) && (track.movesEntity != nil || track.path == AnimationRegistry.kinematic.path)
        }
        let driven = (drivers ?? []).contains { driver in
            guard driver.isEnabled, case .property(let target, let path, _) = driver.target,
                  target == .entity(prop) else { return false }
            return AnimationRegistry.transformPaths.contains(path)
        }
        guard shot.actors?[prop] == nil, shot.tracks?.contains(where: controlsProp) != true,
              !animations.values.contains(where: { $0.tracks.contains(where: controlsProp) }),
              body.poseStack?.follows.isEmpty != false, shot.poses?[prop]?.follows.isEmpty != false,
              !joints.values.contains(where: { $0.a == prop || $0.b == prop }),
              !mechanisms.joints.values.contains(where: { $0.a == prop || $0.b == prop }),
              !driven else {
            throw TrackError("Remove competing transforms, drivers or parents on \(prop) before assigning hands")
        }
        // Walk the pose graph before sampling. A hand looking back at a carried
        // prop, even through a helper or a parent, cannot drive that same prop.
        var visited = Set<String>(), path = Set<String>()
        func visit(_ id: String) throws {
            guard !visited.contains(id) else { return }
            guard id != prop, path.insert(id).inserted else {
                throw TrackError("Cyclic hand target through \(id) while assigning \(prop)")
            }
            defer { path.remove(id) }
            if let parent = entities[id]?.parent { try visit(parent) }
            for stack in [entities[id]?.poseStack, shot.poses?[id]].compactMap({ $0 }) {
                for constraint in stack.constraints ?? [] {
                    for target in constraint.targets {
                        if let other = target.entity, other != id { try visit(other) }
                        if target.camera == true {
                            for key in shot.cameras {
                                if let anchor = key.anchor { try visit(anchor) }
                                if let look = key.target { try visit(look) }
                            }
                        }
                    }
                }
            }
            for reach in shot.reaches?[id] ?? [] {
                if let anchor = reach.anchor { try visit(anchor) }
            }
            for driver in drivers ?? [] where driver.isEnabled && driver.target.entityID == id {
                for variable in driver.variables {
                    for other in [variable.entity, variable.target?.entityID, variable.a?.entity, variable.b?.entity].compactMap({ $0 }) {
                        if other != id { try visit(other) }
                    }
                }
            }
            visited.insert(id)
        }
        for hand in [plan.giver, plan.receiver] {
            try visit(hand.actor)
            guard shot.poses?[hand.actor]?.bake == nil else {
                throw TrackError("Remove the sequence pose bake on \(hand.actor) before pinning its wrist")
            }
        }
        return body
    }
}

private struct HandSampler {
    let game: Game
    let sequence: String
    let loops: [SceneLoop]

    /// Use the same fractional pose clock as presentation, including authored
    /// keys, layers and joint targets. Compiling never advances the simulation.
    func wrist(_ hand: HandGrip, _ time: Double, _ shot: Cutscene) throws -> ConstraintTransform {
        let tick = Int(time)
        let clock = PoseClock(worldTick: tick, playback: CutscenePlayback(name: sequence, tick: tick),
                              shot: shot, game: game, loops: loops, fraction: time - Double(tick))
        let pose = try game.capturedWorldTransform(of: hand.actor, joint: hand.joint, clock: clock)
        guard pose.isValid else { throw TrackError("Invalid pose for \(hand.actor).\(hand.joint) at \(time)") }
        // A wrist's animated scale cannot stretch a rigid collider.
        return ConstraintTransform(offset: pose.offset, turn: pose.turn)
    }

    func needsPin(_ hand: HandGrip, at tick: Int, goal: ConstraintTransform, shot: Cutscene) throws -> Bool {
        let free = try wrist(hand, Double(tick), shot)
        return (free.translation - goal.translation).norm > 1e-6
            || (free.quaternion * goal.quaternion.conjugate).rotationVector.norm > 1e-6
    }

    func capture(_ plan: PropHandoff, rest: ConstraintTransform, shot: Cutscene) throws -> PropHandoff.Contacts {
        let a = plan.giver, b = plan.receiver
        let t = plan.handOff.tick, end = plan.letGo.tick
        var pick = try wrist(a, Double(plan.pickUp.tick), shot)
        pick.offset = rest.translation + rest.quaternion.rotate(a.offset ?? .zero)
        var give = try wrist(a, Double(t), shot)
        let initial = PoseConstraint.childOfInverse(childWorld: rest, parentWorld: pick)
        var meeting = give.applied(to: initial)
        if let position = plan.meeting {
            give.offset = give.translation + (position - meeting.translation)
            meeting.offset = position
        }
        var take = try wrist(b, Double(t), shot)
        take.offset = meeting.translation + meeting.quaternion.rotate(b.offset ?? .zero)
        let drop = try wrist(b, Double(end), shot)
        return .init(rest: rest, pick: pick, give: give, take: take, drop: drop,
                     pinGive: plan.meeting != nil, pinDrop: false)
    }

    func compile(_ plan: PropHandoff, prop: String, shot: Cutscene) throws -> [PropertyTrack] {
        guard let goals = plan.contacts else { throw TrackError("Capture hand contacts before compiling") }
        let start = plan.pickUp.tick, transfer = plan.handOff.tick, end = plan.letGo.tick
        // One table key at zero plus an inclusive sample at each end.
        let density = (end - start) * 4 + 2 <= Curve.maximumKeys ? 4 : 2
        var positions: [(Double, [Double])] = [], rotations: [(Double, [Double])] = []
        func record(_ pose: ConstraintTransform, at tick: Double) {
            positions.append((tick, pose.translation.channels))
            let q = pose.quaternion
            let turn = TrackRotation(w: q.w, x: q.x, y: q.y, z: q.z)
            rotations.append((tick, turn.angles(continuing: rotations.last?.1)))
        }
        record(goals.rest, at: 0)

        func check(_ wrist: ConstraintTransform, _ target: ConstraintTransform, _ hand: HandGrip, at tick: Int) throws {
            let miss = (wrist.translation - target.translation).norm
            guard miss <= 0.002 else {
                throw TrackError("\(hand.actor).\(hand.joint) misses contact at \(tick) by \(miss) m. Move the actor or adjust the grip.")
            }
            let turn = wrist.quaternion * target.quaternion.conjugate
            guard turn.rotationVector.norm <= 0.002 else {
                throw TrackError("\(hand.actor).\(hand.joint) cannot match the contact orientation at \(tick)")
            }
        }

        // Match the incoming hand to the outgoing *evaluated pose* at the
        // same instant, exactly as switchSpace does. Only one parent is
        // sampled during each open interval. Do not interpolate ownership.
        var pose = goals.rest
        for (hand, startTick, endTick, from, to) in [
            (plan.giver, start, transfer, goals.pick, goals.give),
            (plan.receiver, transfer, end, goals.take, goals.drop)
        ] {
            let parent = try wrist(hand, Double(startTick), shot)
            try check(parent, from, hand, at: startTick)
            var space = PoseConstraint(kind: .childOf, target: PoseTarget(entity: hand.actor, joint: hand.joint), scale: false)
            let inverse = space.matchSpace(childWorld: pose, parentWorld: parent)
            if startTick == start { record(pose, at: Double(start)) }
            for i in 1...((endTick - startTick) * density) {
                let time = Double(startTick) + Double(i) / Double(density)
                let frame = try wrist(hand, time, shot)
                if time == Double(endTick) { try check(frame, to, hand, at: endTick) }
                pose = frame.applied(to: inverse)
                record(pose, at: time)
            }
        }
        // The last sweep ends at the let-go key. The solver derives both
        // velocities from that incoming substep, including off-centre shapes.
        let target = AnimationTarget.entity(prop)
        return [
            PropertyTrack(target: target, path: "position", keys: positions, interpolation: .linear),
            PropertyTrack(target: target, path: "rotation", keys: rotations, interpolation: .linear),
            PropertyTrack(target: target, path: AnimationRegistry.kinematic.path,
                          keys: [(0, [1]), (Double(end), [0])], interpolation: .constant)
        ]
    }
}
