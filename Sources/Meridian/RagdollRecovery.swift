import Foundation

private let vertical = D3(0, 1, 0)

private func limited(_ value: D3, to limit: Double) -> D3 {
    let size = value.norm
    return size > limit ? value * (limit / size) : value
}

private func ease(_ x: Double) -> Double {
    let t = min(1, max(0, x))
    return t * t * (3 - 2 * t)
}

extension Ragdoll.BalanceState {
    /// Decide from this tick's momentum and last tick's actual load. No
    /// position-only test can tell a supported foot from one over a gap.
    mutating func advance(_ settings: Ragdoll.Balance, hit: D3, frame: Quaternion, spin: Double, yaw: Double,
                          atHeight: Bool = true) {
        ticks = min(ticks + 1, 1_000_000)
        unsupportedTicks = support == nil ? min(unsupportedTicks + 1, 1_000_000) : 0
        let feet = !planted.isEmpty
        let upright = frame.axes.y.y
        let struck = hit.norm >= settings.fallSpeed
        if struck {
            enter(.falling)
            impact = hit
            return
        }
        if settings.recovery == .stayDown || unsupportedTicks >= 9 {
            if phase != .down || support == nil { enter(.falling) }
        }
        switch phase {
        case .standing, .staggering, .airborne:
            if hit.norm >= 0.08 {
                impact = hit
                enter(.staggering)
                ticks = 0
            }
            if upright < 0.5 || (support != nil && !feet && ticks > 6) {
                enter(.falling)
            } else if feet {
                if phase == .airborne || (phase == .staggering && ticks >= 24) { enter(.standing) }
            } else if support == nil && phase != .staggering { enter(.airborne) }
        case .falling:
            if support != nil && velocity.norm < 0.8 && spin < 3 { enter(.down) }
        case .down:
            guard support != nil else { enter(.falling); return }
            quietTicks = velocity.norm < 0.45 && spin < 1.8 ? min(quietTicks + 1, 600) : 0
            guard settings.recovery != .stayDown, quietTicks >= settings.settleTicks else { return }
            let up: Bool
            switch settings.recovery {
            case .faceUp: up = true
            case .faceDown: up = false
            default: up = frame.axes.z.y >= 0
            }
            // Supine: sit up towards the feet. Prone: push up towards
            // the head. The pelvis forward vector is vertical at rest.
            let facing = up ? -frame.axes.y : frame.axes.y
            enter(.rising)
            side = up ? .faceUp : .faceDown
            heading = hypot(facing.x, facing.z) > 0.4 ? atan2(-facing.x, facing.z) : atan2(sin(yaw), cos(yaw))
        case .rising:
            if ticks >= settings.riseTicks, feet, atHeight, upright > 0.86, velocity.norm < 0.7 {
                enter(.standing)
            } else if ticks >= settings.riseTicks * 2 {
                // A blocked get-up must release, not strain against the obstacle indefinitely.
                enter(.falling)
            }
        }
    }
}

extension Game {
    /// Adjust powered joint targets and apply *bounded changes in velocity*
    /// before the ordinary solve. Dynamic bodies are never placed on a pose.
    func balanceRagdoll(_ actor: String, _ ragdoll: Ragdoll, power: Double,
                        targets: inout [(position: D3, rotation: Quaternion)]) -> Double {
        guard let settings = ragdoll.balance, let own = entities[actor], let rig = assets.models[own.mesh]?.scene?.rig,
              let root = entities[ragdoll.bones[0].body], let target = targets.first else { return power }
        var state = ragdoll.controller ?? Ragdoll.BalanceState()
        let mass = ragdollMassCenter(ragdoll)
        // Also catch an ordinary impulse applied between steps, without
        // counting the solver's impact (or a queued strike) twice.
        let external = mass.velocity - state.velocity
        let hit = (ragdoll.hit?.impulse ?? .zero) / mass.mass + external
        state.center = mass.position
        state.velocity = mass.velocity
        let frame = root.rotation * target.rotation.conjugate * own.rotation
        let spin = D3(root.body?.angularVelocity ?? .zero).norm
        let rootLocal = own.rotation.conjugate.rotate(target.position - own.position)
        let elevation = root.position.y - (state.support?.y ?? root.position.y) - ragdoll.ground
        state.advance(settings, hit: hit.norm > state.contactHit.norm ? hit : state.contactHit,
                      frame: frame, spin: spin, yaw: Double(own.yaw), atHeight: elevation >= 0.7 * rootLocal.y)
        ragdolls[actor]?.controller = state

        let feet = settings.supportJoints(rig, joints: Set(ragdoll.bones.map(\.joint)))
        let soles = ragdoll.bones.indices.filter { feet.contains(ragdoll.bones[$0].joint) }
        let origin = root.position - own.rotation.rotate(rootLocal)
        guard let point = state.support, let up = state.normal else {
            // No external lift, braking or orientation correction in flight.
            if ragdoll.follow, origin.inWorld {
                carry(actor) { $0.position += limited(origin - own.position, to: 4 * Game.timeStep) }
            }
            return state.phase == .falling ? 0 : power * 0.25
        }

        let rising = state.phase == .rising
        let standing = !state.planted.isEmpty && (state.phase == .standing || state.phase == .staggering)
        let progress = rising ? min(1, Double(state.ticks) / Double(settings.riseTicks)) : 1
        let direction = Quaternion(pitch: 0, yaw: state.heading ?? Double(own.yaw), roll: 0)
        let offset = direction.rotate(rootLocal)
        let base = root.position - offset
        // Preserve the clip's horizontal pelvis offset. Intersect the support
        // plane with the vertical through the new origin, including on a ramp.
        let height = point.y - ((base.x - point.x) * up.x + (base.z - point.z) * up.z) / up.y
        var place = D3(base.x, height + ragdoll.ground, base.z)
        if ragdoll.follow, place.inWorld {
            // Move only the model frame. Presented bones stay in world space.
            let delta = (direction * own.rotation.conjugate).rotationVector
            let yawRate = max(3.5, Double.pi / (Game.timeStep * Double(settings.riseTicks)))
            let turn = own.rotation.turned(by: limited(delta, to: yawRate * Game.timeStep))
            carry(actor) {
                $0.position += limited(place - own.position, to: 4 * Game.timeStep)
                $0.rotation = turn
            }
        }
        guard standing || rising else { return 0 }

        // The ankle targets follow the loaded plane, not a world Y=0 floor.
        let slope = vertical.crossed(with: up)
        let tilt = Quaternion(rotationVector: slope * (atan2(slope.norm, up.y) / max(1e-8, slope.norm)))
        var planted = D3.zero, count = 0
        for i in soles {
            let part = ragdoll.bones[i]
            if state.planted.contains(part.joint), let body = entities[part.body] {
                planted += body.position
                count += 1
            }
            if ragdoll.mode(of: part) == .powered { targets[i].rotation = tilt * targets[i].rotation }
        }
        // Keep the projected COM over the supported feet. A single planted
        // foot also suffices. During a rise plant under the pelvis first.
        var stance = point
        if count > 0 { stance = planted / Double(count) }
        let lean = state.phase == .staggering ? 1 - ease(Double(state.ticks) / 24) : 0
        let strength = power * (1 - 0.65 * lean)
        let stand = rising ? ease((progress - 0.25) / 0.75) : 1
        let turn = direction * own.rotation.conjugate
        let pitch = (state.side == .faceUp ? -1.0 : 1.0) * 1.3 * (1 - ease(progress / 0.65))
        let sit = Quaternion(pitch: pitch, yaw: 0, roll: 0)
        // Get the shoulders above the hips first. Keep the soles close to
        // the floor as the centre of mass moves from torso to ankles.
        let recoil = Quaternion(rotationVector: limited(vertical.crossed(with: state.impact), to: 0.22) * lean)
        let rootTurn = recoil * direction * sit * own.rotation.conjugate * target.rotation
        place.y += offset.y * (0.27 + 0.73 * stand)
        let center = state.center
        let correction = D3(stance.x - center.x, 0, stance.z - center.z)
        let speed = D3(state.velocity.x, 0, state.velocity.z)
        let seek = limited(50 * correction - 11 * speed, to: 7) * stand
        let support = rising ? ease(progress * 3) : 1
        let upDrive = min(14.0, max(-14.0, 70 * (place.y - root.position.y) - 15 * root.velocity.y))
        let dt = Game.timeStep
        let gravity = (simulationQuality?.physics(physics) ?? physics).gravity

        for (i, bone) in ragdoll.bones.enumerated() where ragdoll.mode(of: bone) == .powered {
            guard let part = entities[bone.body], let material = part.body, material.kind == .dynamic else { continue }
            let spin = D3(material.angularVelocity ?? .zero)
            var linear = seek
            linear.y = upDrive * support
            let sole = soles.contains(i)
            if sole {
                let relative = turn.rotate(targets[i].position - own.position)
                var goal = place + relative
                goal.y = height + ragdoll.ground + relative.y - offset.y * (0.27 + 0.73 * stand)
                goal.y -= ((goal.x - base.x) * up.x + (goal.z - base.z) * up.z) / up.y
                let step = limited(90 * (goal - part.position) - 16 * part.velocity, to: 15)
                linear = step
            } else {
                // Only feet or the resting body can provide a reaction.
                // Compensate part of gravity while pushing up from the floor.
                linear.y += gravity * Double(material.gravity) * (rising ? 0.92 : 0.45) * support
            }
            let targetTurn = i == 0 ? rootTurn : turn * targets[i].rotation
            let error = (targetTurn * part.rotation.conjugate).rotationVector
            let gain = i == 0 || sole ? 1.0 : (rising ? 0.55 : 0.18)
            let angular = limited(105 * error - 18 * spin, to: 48) * gain
            let authority = strength * (rising ? min(1, 0.15 + 3 * progress) : 1)
            let velocity = part.velocity + limited(linear, to: 24) * (dt * authority)
            let omega = spin + angular * (dt * authority)
            setMotion(bone.body, velocity: velocity, angular: V3(omega))
        }
        return strength * (rising ? 0.04 + 0.96 * ease(progress) : 1)
    }
}
