import Foundation

struct SolePose: Equatable {
    var height: Float = 0
    var pitch: Float = 0
}

struct FootSupport {
    let point: D3
    let normal: V3
    let surface: FootstepSurface
    var collider: String?
}

extension Game {
    /// Probe at the same world point for procedural soles, rigged ankles and
    /// footstep audio. A boot over a ledge has no surface to conform to.
    func footSupport(at point: D3) -> FootSupport? {
        guard point.inWorld else { return nil }
        let vertical = D3(0, CharacterController.step + 0.01, 0)
        let ground = terrain?.height(x: point.x, z: point.z) ?? -.infinity
        if let hit = castSegment(from: point + vertical, to: point - vertical), hit.distance > 0,
           hit.normal.y > 0.55, hit.point.y >= ground {
            return FootSupport(point: hit.point, normal: hit.normal, surface: hit.surface, collider: hit.id)
        }
        guard let terrain, abs(ground - point.y) <= vertical.y else { return nil }
        let contact = D3(point.x, ground, point.z)
        return FootSupport(point: contact, normal: terrain.normal(x: point.x, z: point.z),
                           surface: terrain.footing(at: contact))
    }

    /// Let the toe clear a rising tread and the heel clear a descending one.
    /// On descent the body must settle before the heel reaches the lower deck.
    func stepClearance(at floor: FootSupport, lift: Float, yaw: Float, stride: Float) -> (boot: Float, body: Float) {
        guard floor.normal.y > 0.999, !colliders.isEmpty else { return (0, 0) }
        let start = floor.point + D3(0, 0.01, 0)
        let reach = min(0.8, stride * 0.5)
        let forward = D3(Double(sinf(yaw)), 0, -Double(cosf(yaw)))
        let swing = saturate((lift - 0.01) / 0.10)
        func rise(_ direction: D3) -> Float {
            guard swing > 0, let edge = castSegment(from: start, to: start + direction * Double(reach)),
                  edge.distance > 0, abs(edge.normal.y) < 0.01,
                  let tread = footSupport(at: floor.point + direction * (edge.distance + 0.001)) else { return 0 }
            let height = tread.point.y - floor.point.y
            guard height > 0, height <= CharacterController.step else { return 0 }
            let proximity = 1 - softwareSmooth(0, reach, Float(edge.distance))
            return Float(height) * min(proximity, swing)
        }
        func drop(_ direction: D3, weight: Float) -> Float {
            guard weight > 0, let lower = footSupport(at: floor.point + direction * Double(reach)),
                  lower.normal.y > 0.999 else { return 0 }
            let drop = floor.point.y - lower.point.y
            let probe = lower.point + D3(0, 0.01, 0)
            guard drop > 0.01, drop <= CharacterController.step,
                  let edge = castSegment(from: probe, to: probe - direction * Double(reach)),
                  abs(edge.normal.y) < 0.01 else { return 0 }
            return Float(drop) * min(weight, Float(edge.distance) / reach)
        }
        let toe = rise(forward), heel = rise(-forward)
        // A planted heel just across the lip still needs the knee flexion it
        // had on approach. Release it progressively over the next swing.
        let settle = max(drop(forward, weight: 1), drop(-forward, weight: 1 - swing))
        return (max(toe, heel), toe - settle)
    }

    /// The standing cylinder spans both feet. Resolve each boot separately so
    /// adjacent materials, stairs and ramps produce the same pose and sound.
    func sole(for player: CharacterController, side: Float, at sampleTick: Int? = nil)
        -> (point: D3, surface: FootstepSurface, pose: SolePose, support: String?) {
        let gait = player.gait
        let yaw = gait.heading ?? camera.yaw
        let right = V3(cosf(yaw), 0, sinf(yaw))
        let forward = V3(right.z, 0, -right.x)
        let travel = cosf(gait.cycle) * gait.stride * side * 0.35
        var point = player.feet + D3(right * (side * 0.126) + forward * travel)
        if let avatar, let joint = side < 0 ? avatar.leftFoot : avatar.rightFoot, var actor = entities[avatar.entity] {
            let clock = gameplayClock(at: sampleTick ?? tick)
            clock.place(&actor)
            if let foot = jointPosition(joint, on: actor, clock: clock) {
                point.x = foot.x
                point.z = foot.z
            }
        }
        if !point.inWorld { point = player.feet }
        if player.swimming {
            let elevation = basinBelow(point)?.reading.elevation ?? waterLevel ?? player.feet.y + 1.25
            return (D3(point.x, elevation, point.z), .water, SolePose(), nil)
        }

        guard let hit = footSupport(at: point) else {
            let below = player.supportID.flatMap { entities[$0] }.map(surfaceMaterial(of:))
            return (point, below ?? terrain?.footing(at: player.feet) ?? .stone, SolePose(), player.supportID)
        }
        let pitch = min(0.72, max(-0.72, atan2f(-dot(hit.normal, forward), hit.normal.y)))
        let height = Float(hit.point.y - player.feet.y)
        return (hit.point, hit.surface, SolePose(height: abs(height) < 0.0001 ? 0 : height, pitch: pitch), hit.collider)
    }
}
