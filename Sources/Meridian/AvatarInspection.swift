import Foundation

/// A transient observer of the driven character. Orbiting never writes into
/// the controller's spring arm, mission camera or the serialized level.
package struct AvatarInspection: Sendable {
    private let subject: String
    private let head, leftEye, rightEye: String?
    private let height: Double
    private var angle = V2(0.22, 0.07)
    private var framing: Float = 0.14

    package init?(in game: Game) {
        guard game.playback == nil, game.replay == nil, let avatar = game.avatar,
              let actor = game.entities[avatar.entity], actor.hidden != true,
              let model = game.model(actor.mesh) else { return nil }
        subject = avatar.entity
        func joint(_ alias: String) -> String? {
            guard let rig = model.scene?.rig, let i = rig.byAlias[alias], i >= 0 else { return nil }
            return rig.links[i].name
        }
        head = joint("head")
        leftEye = joint("leye")
        rightEye = joint("reye")
        // Estimate stature once from the bind pose, not the animated bob.
        let headY = head.flatMap { model.restJointPosition($0)?.y } ?? 0
        let extent = headY > 0 ? headY * 1.14 : (model.parts.map(\.mesh.radius).max() ?? 1.8)
        height = max(0.1, Double(extent * actor.scale.y))
    }

    package mutating func orbit(_ delta: V2) {
        angle.x = (angle.x + delta.x).remainder(dividingBy: 2 * .pi)
        angle.y = min(1.15, max(-0.65, angle.y + delta.y))
    }

    /// Zero frames the face and one includes the feet and headroom.
    package mutating func zoom(by delta: Float) {
        framing = saturate(framing + delta)
    }

    package mutating func steer(_ input: inout Input, seconds: Double) {
        orbit(input.look * Float(min(0.25, seconds)))
        input.look = .zero
    }

    package func camera(in game: Game, aspect: Float) -> Camera? {
        guard game.playback == nil, game.replay == nil, let avatar = game.avatar, avatar.entity == subject,
              game.entities[subject]?.hidden != true, let actor = game.presentedEntity(subject),
              aspect.isFinite, aspect > 0 else { return nil }
        let forward = D3(Camera(yaw: actor.yaw - avatar.yawOffset).forward)
        let clock = game.poseClock
        let top: D3
        if let leftEye, let rightEye, let left = game.jointPosition(leftEye, on: actor, clock: clock),
           let right = game.jointPosition(rightEye, on: actor, clock: clock) {
            top = left + (right - left) * 0.5 + D3(0, 0.082 * height, 0) - forward * (0.05 * height)
        } else if let head, let pivot = game.jointPosition(head, on: actor, clock: clock) {
            top = pivot + D3(0, 0.125 * height, 0)
        } else {
            top = actor.position + D3(0, height, 0)
        }

        // Ease out from the eyes to the whole body. The horizontal constraint
        // keeps the head in frame in portrait windows as well as widescreen.
        let t = Double(framing)
        let span = (0.225 + 0.975 * t) * height
        let gate = max(span, (0.18 + 0.26 * t) * height / Double(aspect))
        var center = top + (actor.position - top) * t
        center.y = top.y - span * 0.415
        let desired = gate * (55.0 / 24.0)
        var elevation = angle.y
        // A swimmer's waist is underwater. Keep the sightline and lens above
        // the waterline even when zooming back or orbiting below the eyes.
        if let water = game.waterLevel {
            center.y = max(center.y, water + 0.12)
            let crest = water + Double(game.environment.ocean?.height ?? 0) + 0.08
            let slope = (crest - center.y) / desired
            if slope > Double(sinf(elevation)) { elevation = asinf(Float(min(0.9, slope))) }
        }
        let yaw = actor.yaw - avatar.yawOffset + .pi + angle.x
        var eye = Camera(yaw: yaw, pitch: -elevation, near: 0.018, far: max(100, game.camera.far))
        var distance = clearance(in: game, from: center, along: -D3(eye.forward) * desired)
        // A wall immediately in front of the face leaves no room for a camera.
        // Try nearby angles before allowing the eye to enter the character.
        if distance < height * 0.27 {
            for offset: Float in [0.6, -0.6, 1.2, -1.2, 1.8, -1.8, .pi] {
                let trial = Camera(yaw: yaw + offset, pitch: eye.pitch)
                let available = clearance(in: game, from: center, along: -D3(trial.forward) * desired)
                if available > distance { distance = available; eye.yaw = trial.yaw }
                if distance >= height * 0.35 { break }
            }
        }
        guard distance > height * 0.18 else { return nil }
        eye.position = center - D3(eye.forward) * distance
        eye.fovY = min(0.82, Float(2 * atan(gate / (2 * distance))))
        eye.lens = CameraLens(fStop: 5.6, focusDistance: Float(distance - 0.045 * height),
                              shadowRadius: Float(min(1000, max(0.1, height * (0.6 + 0.56 * t)))))
        return eye.isValid ? eye : nil
    }

    private func clearance(in game: Game, from center: D3, along arm: D3) -> Double {
        let margin = 0.055
        let half = arm.absolute * 0.5 + D3(repeating: margin), mid = center + arm * 0.5
        var limit = 1.0
        game.collisionIndex.visit(game, low: mid - half, high: mid + half) { obstacle in
            guard obstacle.body?.kind != .trigger else { return }
            limit = min(limit, CharacterObstacle(obstacle).entry(from: center, along: arm, margin: margin))
        }
        if game.terrainEnabled {
            for step in 1...16 {
                let point = center + arm * (limit * Double(step) / 16)
                if let floor = game.groundHeight(x: point.x, z: point.z), point.y < floor + margin {
                    limit *= Double(step - 1) / 16
                    break
                }
            }
        }
        return arm.norm * limit
    }

    package func scene(in game: Game, aspect: Float, indirect: Bool) -> RenderScene? {
        guard let eye = camera(in: game, aspect: aspect) else { return nil }
        return game.scene(indirect: indirect, from: eye, showAvatar: true, aspect: aspect)
    }
}
