import Foundation

extension Model {
    /// A unique, usable left/right ankle pair inferred from humanoid aliases.
    public var footJoints: (left: String, right: String)? {
        guard let rig = scene?.rig, let l = rig.byAlias["lfoot"], let r = rig.byAlias["rfoot"], l >= 0, r >= 0,
              let left = rig.links[l].name, let right = rig.links[r].name,
              canGroundFeet(left: left, right: right) else { return nil }
        return (left, right)
    }

    /// The two legs need distinct, nonzero segments below a shared pelvis.
    public func canGroundFeet(left: String?, right: String?) -> Bool {
        guard let rig = scene?.rig else { return false }
        return AvatarLegs(left: left, right: right, rig: rig) != nil
    }
}

struct AvatarLegs {
    let left, right: LimbChain
    let pelvis: Int

    init?(left: String?, right: String?, rig: GLTFRig) {
        func leg(_ name: String?, side: String) -> LimbChain? {
            guard let name, let end = rig.byName[name] else { return nil }
            // Prefer the anatomical joints over twist bones on a recognized
            // humanoid rig. Custom rigs can name their three joints freely.
            func ancestor(_ index: Int, _ role: String) -> Int? {
                if let i = rig.byAlias[side + role], i >= 0 { return i }
                var i = rig.links[index].parent
                while i >= 0 && rig.links[i].name == nil { i = rig.links[i].parent }
                return i >= 0 ? i : nil
            }
            guard let joint = ancestor(end, "shin"), let root = ancestor(joint, "thigh") else { return nil }
            return LimbChain(rig, root: root, joint: joint, end: end)
        }
        guard let left = leg(left, side: "l"), let right = leg(right, side: "r") else { return nil }
        // Rig indices are parent-first. Ascending the later link finds the
        // common pelvis even when the hip sockets have extra helper nodes.
        var a = left.root, b = right.root
        while a != b {
            if a > b { a = rig.links[a].parent } else { b = rig.links[b].parent }
        }
        guard a >= 0, a != left.root, a != right.root else { return nil }
        self.left = left
        self.right = right
        pelvis = a
    }
}

/// An immutable local pose can travel through the normal animation cache
/// without hashing a matrix array for every garment or joint attachment.
final class GroundedPose: Hashable, Sendable {
    let local: [GLTFPose]
    let skeleton: RetargetPlans

    init(_ local: [GLTFPose], rig: GLTFRig) {
        self.local = local
        skeleton = rig.plans
    }

    static func == (a: GroundedPose, b: GroundedPose) -> Bool { a === b }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

private let soleUp = V3(0, 1, 0)

private struct FootTarget: Equatable {
    let offset, normal: V3
    let drop: Float
}

/// Retain just one sampled clip and its last fit. Re-probe the floor on a
/// repeated query because the editor can move a platform without ticking.
struct FootPoseCache {
    let avatar: PlayerAvatar
    let sample: PoseSample
    let legs: AvatarLegs
    let pose: LimbPose
    let local: [GLTFPose]
    private var left, right: FootTarget?
    private var result: GroundedPose?

    init?(_ avatar: PlayerAvatar, sample: PoseSample, scene: GLTFScene) {
        guard let rig = scene.rig, let legs = AvatarLegs(left: avatar.leftFoot, right: avatar.rightFoot, rig: rig),
              let local = try? scene.sampled(sample) else { return nil }
        self.avatar = avatar
        self.sample = sample
        self.legs = legs
        self.local = local
        pose = LimbPose(rig, local: local)
    }

    fileprivate mutating func fit(left: FootTarget?, right: FootTarget?, vertical: V3) throws -> GroundedPose {
        if self.left == left, self.right == right, let result { return result }
        var local = self.local
        let up = normalized(vertical)
        func drop(_ leg: LimbChain, _ foot: FootTarget?) -> Float {
            guard let foot, foot.drop > 0 else { return 0 }
            let a = pose.frames[leg.root].t, b = pose.frames[leg.joint].t, c = pose.frames[leg.end].t
            let span = length(b - a) + length(c - b)
            let down = dot(a - c, up), across = (c - a) + up * down
            let reach = max(0, span * span - dot(across, across)).squareRoot()
            // Spend a quarter of the available extension on a down-step.
            // Locking the knee straight would erase the authored compression
            // and jerk the torso up and down each time the feet trade support.
            return max(0, foot.drop - max(0, reach - down) * 0.25)
        }
        // Only the common parent translates. The torso keeps all of its
        // authored rotations and motion.
        let shift = -up * max(drop(legs.left, left), drop(legs.right, right))
        if shift != .zero {
            let node = pose.rig.links[legs.pelvis].node
            var pelvis = local[node].transform
            pelvis.t += try pose.parentFrame(legs.pelvis).linearInverse().direction(shift)
            local[node].matrix = pelvis
        }
        func plant(_ leg: LimbChain, _ foot: FootTarget?) throws {
            guard let foot, foot.offset != shift || foot.normal != soleUp else { return }
            let a = pose.frames[leg.root].t, b = pose.frames[leg.joint].t, c = pose.frames[leg.end].t
            let axis = normalized(c - a)
            let bend = b - a - axis * dot(b - a, axis)
            // Near full extension an almost-straight leg has no reliable
            // bend plane. Bias it toward the character's facing direction.
            let forward = V3(-sinf(avatar.yawOffset), 0, -cosf(avatar.yawOffset))
            let offset = foot.offset - shift
            let pole = a + bend + forward * min(length(offset), 0.05)
            try pose.reach(leg, target: c + offset, pole: pole,
                           alignEnd: .turn(soleUp, to: foot.normal), local: &local)
        }
        try plant(legs.left, left)
        try plant(legs.right, right)
        let fitted = GroundedPose(local, rig: pose.rig)
        self.left = left
        self.right = right
        result = fitted
        return fitted
    }
}

// The toe joint is the last pivot on the ball of the foot. Estimate the
// ends of the sole from the ankle clearance and rotate both with the foot.
// A custom rig with no recognized toe keeps the original ankle probe.
private extension FootPoseCache {
    func sole(_ leg: LimbChain, side: String) -> (front: V3, back: V3)? {
        let rig = pose.rig
        guard let toe = rig.byAlias[side + "toe"], toe >= 0,
              rig.links[toe].parent == leg.end else { return nil }
        let foot = rig.links[leg.end].world
        let height = foot.t.y
        let ball = rig.links[toe].world.t - foot.t
        let along = V3(ball.x, 0, ball.z)
        guard height > 0, length(along) > 0, let rest = try? foot.linearInverse() else { return nil }
        let turn = pose.frames[leg.end].applied(to: rest)
        let end = normalized(along) * (0.8 * height)
        return (turn.direction(along + end - soleUp * height), turn.direction(-end - soleUp * height))
    }
}

private extension Game {
    // Query the tread just past the struck face. A toe approaching at a
    // glancing angle can leave the side of the step before reaching its tip.
    func riser(from floor: FootSupport, along reach: D3) -> (tread: FootSupport, push: V3, progress: Float)? {
        let start = floor.point + D3(0, 0.01, 0)
        let end = start + reach
        guard let hit = castSegment(from: start, to: end), hit.distance > 0, abs(hit.normal.y) < 0.01,
              let tread = footSupport(at: hit.point - D3(hit.normal) * 0.001), tread.normal.y > 0.999,
              tread.point.y > start.y, tread.point.y - floor.point.y <= CharacterController.step else { return nil }
        let push = hit.normal * dot(V3(hit.point - end), hit.normal)
        return (tread, push, 1 - Float(hit.distance / reach.norm))
    }
}

extension Game {
    func groundedPose(_ sample: PoseSample, actor: Entity, avatar: PlayerAvatar) -> PoseSample {
        guard let scene = assets.models[actor.mesh]?.scene, let rig = scene.rig else { return sample }
        if footPoseCache?.pose.rig.plans !== rig.plans || footPoseCache?.avatar != avatar || footPoseCache?.sample != sample {
            footPoseCache = FootPoseCache(avatar, sample: sample, scene: scene)
        }
        guard var cache = footPoseCache else { return sample }
        let basis = Basis(actor)
        let vertical = V3(basis.inverse(D3(0, 1, 0))) / actor.scale
        let run = sample.current.clip == avatar.run ? sample.weight : 0
        let stride = avatar.walkStride + (avatar.runStride - avatar.walkStride) * run
        func target(_ leg: LimbChain, side: String) -> FootTarget? {
            let ankle = cache.pose.frames[leg.end].t
            let relative = basis.rotate(D3(ankle * actor.scale))
            let point = actor.position + D3(relative.x, 0, relative.z)
            let sole = cache.sole(leg, side: side)
            let soleDepth = rig.links[leg.end].world.t.y * actor.scale.y
            let below = footSupport(at: point)
            // The controller may have already climbed the next tread while
            // the rear leg is in swing above the previous one.
            let previous = below == nil && sole != nil && sample.current.clip != avatar.idle
                ? footSupport(at: point - D3(0, Double(soleDepth), 0)) : nil
            guard let floor = below ?? previous else { return nil }
            // Pull the plane normal back through the actor's full TRS. Preserve
            // ankle clearance measured perpendicular to an inclined surface.
            let normal = normalized(V3(basis.inverse(D3(floor.normal))) * actor.scale)
            var height = Float(floor.point.y - actor.position.y - relative.y) + ankle.y / dot(normal, vertical)
            let lift = (ankle.y - rig.links[leg.end].world.t.y) * actor.scale.y
            var support = height
            if sample.current.clip != avatar.idle {
                let step = stepClearance(at: floor, lift: lift, yaw: actor.yaw - avatar.yawOffset, stride: stride)
                let weight = sample.previous?.clip == avatar.idle ? sample.weight : 1
                height += step.boot * weight
                support += step.body * weight
            }
            // Only the ankle carries the pelvis. A raised toe or dangling
            // heel should not snap the torso onto the next tread.
            if below == nil { support = 0 }
            var adjustment = V3.zero
            if let sole, floor.normal.y > 0.999 {
                let toe = basis.rotate(D3(sole.front * actor.scale))
                let heel = basis.rotate(D3(sole.back * actor.scale))
                let clearance = Float(relative.y + min(toe.y, heel.y))
                height = max(height, Float(floor.point.y - actor.position.y) - clearance)
                // The rounded toe box extends beyond its rolling contact.
                let axis = V3(Float(toe.x), 0, Float(toe.z))
                let reach = D3(axis + normalized(axis) * (0.42 * soleDepth))
                if let edge = riser(from: floor, along: reach) {
                    let top = Float(edge.tread.point.y - actor.position.y)
                    if length(edge.push) + max(0, lift) >= min(soleDepth, Float(edge.tread.point.y - floor.point.y)) {
                        // As the weight crosses onto the upper tread, ease
                        // in clearance for the following one before the
                        // ankle itself reaches the edge.
                        let next = stepClearance(at: edge.tread, lift: lift, yaw: actor.yaw - avatar.yawOffset, stride: stride)
                        let weight = sample.previous?.clip == avatar.idle ? sample.weight : 1
                        let lead = next.boot * weight * edge.progress * edge.progress
                        let room = clearance - max(0, clearance) * edge.progress
                        height = max(height, top + lead - room)
                    } else {
                        // A planted heel stays down. Back up just far enough
                        // to keep the toe against the riser.
                        adjustment = V3(basis.inverse(D3(edge.push))) / actor.scale
                    }
                }
            }
            let stance = 1 - softwareSmooth(0.025, 0.13, lift)
            if sample.locomotion != nil, let clock = locomotionPlayer?.cursor, let plant = clock.plant,
               plant.left == (side == "l") {
                var drift = plant.point - point
                drift.y = 0
                let phase = clock.phase - (plant.left ? 0.5 : 0)
                let release = 1 - softwareSmooth(0.22, 0.34, phase)
                let lock = stance * release * (1 - softwareSmooth(0.12, 0.28, Float(drift.norm)))
                adjustment += V3(basis.inverse(drift)) / actor.scale * lock
            }
            // The animated ankle already includes swing lift. Only the sole's
            // inclination should fade out as it leaves the ground.
            let offset = abs(height) < 0.0001 ? Float.zero : height
            return FootTarget(offset: vertical * offset + adjustment, normal: normalized(mix(soleUp, normal, stance)),
                              drop: support < -0.0001 ? -support * length(vertical) : 0)
        }
        let left = target(cache.legs.left, side: "l"), right = target(cache.legs.right, side: "r")
        guard let pose = try? cache.fit(left: left, right: right, vertical: vertical) else { return sample }
        footPoseCache = cache
        var adjusted = sample
        adjusted.grounded = pose
        return adjusted
    }
}
