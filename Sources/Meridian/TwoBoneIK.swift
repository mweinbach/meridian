import Foundation

/// Analytic reach for an arm or leg. All points, including the optional
/// pole that indicates which way the elbow or knee should bend, share a frame.
public enum TwoBoneIK {
    public struct Solution: Equatable, Sendable {
        public let joint, end: V3
        public let reached: Bool
    }

    /// Keep the root fixed and both segment lengths constant. A target beyond
    /// either reach limit stops at the nearest point on the reachable shell.
    public static func solve(root: V3, joint: V3, end: V3, target: V3, pole: V3? = nil) -> Solution? {
        // Double keeps the triangle well conditioned near full extension.
        let origin = D3(root), upper = D3(joint) - origin, lower = D3(end) - D3(joint)
        let request = D3(target) - origin, hint = D3(pole ?? joint) - origin
        let a = upper.norm, b = lower.norm, distance = request.norm
        guard a > 0, b > 0, (a + b + distance + hint.norm).isFinite else { return nil }
        let reach = min(a + b, max(abs(a - b), distance))
        if reach == 0 {
            let fold = hint.norm > 0 ? hint / hint.norm : upper / a
            return Solution(joint: V3(origin + fold * a), end: root, reached: true)
        }
        let current = D3(end) - origin
        let axis = distance > 0 ? request / distance : current / current.norm
        // Project the pole into the bend plane. A pole on the reach axis
        // falls back to the previous joint, then a deterministic perpendicular.
        func perpendicular(_ v: D3) -> D3 { v - axis * axis.projected(on: v) }
        var bend = perpendicular(hint)
        if bend.norm <= 1e-8 * hint.norm { bend = perpendicular(upper) }
        if bend.norm <= 1e-8 * a { bend = perpendicular(abs(axis.x) < 0.8 ? D3(1, 0, 0) : D3(0, 1, 0)) }
        let along = ((a - b) * (a + b) + reach * reach) / (2 * reach)
        let height = max(0, (a - along) * (a + along)).squareRoot()
        let middle = origin + axis * along + bend * (height / bend.norm)
        return Solution(joint: V3(middle), end: V3(origin + axis * reach), reached: reach == distance)
    }
}

/// Named chain and goal in the model's coordinates. For a hand, use the upper
/// arm, forearm and hand joints and place the pole towards the desired elbow.
public struct LimbTarget: Codable, Hashable, Sendable {
    public var root, joint, end: String
    public var target: V3
    public var pole: V3?

    public init(root: String, joint: String, end: String, target: V3, pole: V3? = nil) {
        self.root = root
        self.joint = joint
        self.end = end
        self.target = target
        self.pole = pole
    }
}

extension Model {
    /// Joint origin in the same model rest space used by attached entities.
    public func restJointPosition(_ joint: String) -> V3? {
        guard let rig = scene?.rig, let index = rig.byName[joint] else { return nil }
        return rig.links[index].world.t
    }

    /// Reach from a clip or the rest pose, preserving the hand or foot's
    /// original orientation. Invalid chains and degenerate poses throw.
    public func parts(animation: String? = nil, time: Float = 0, reaching goal: LimbTarget) throws -> [Part] {
        guard time.isFinite, let scene, let rig = scene.rig,
              let chain = LimbChain(rig, root: goal.root, joint: goal.joint, end: goal.end) else {
            throw GLTFError("Expected an upper joint, bend joint and tip on one limb")
        }
        let sample = PoseSample(current: ClipSample(clip: animation, time: time, loop: true))
        var local = try scene.sampled(sample)
        let pose = LimbPose(rig, local: local)
        try pose.reach(chain, target: goal.target, pole: goal.pole, local: &local)
        return try scene.bake(local: local, rest: parts)
    }
}

struct LimbChain {
    let root, joint, end: Int

    init?(_ rig: GLTFRig, root: String, joint: String, end: String) {
        guard let a = rig.byName[root], let b = rig.byName[joint], let c = rig.byName[end] else { return nil }
        self.init(rig, root: a, joint: b, end: c)
    }

    init?(_ rig: GLTFRig, root: Int, joint: Int, end: Int) {
        func connected(_ parent: Int, _ child: Int) -> Bool {
            var p = rig.links[child].parent
            while p >= 0 && p != parent { p = rig.links[p].parent }
            let span = length(rig.links[child].world.t - rig.links[parent].world.t)
            return p == parent && span > 0 && span.isFinite
        }
        guard connected(root, joint), connected(joint, end) else { return nil }
        self.root = root
        self.joint = joint
        self.end = end
    }
}

/// A snapshot of the animated joint frames before procedural adjustments.
/// Intermediate helper nodes stay in place, inheriting their parent's turn.
struct LimbPose {
    let rig: GLTFRig
    let frames: [GLTFAffine]

    init(_ rig: GLTFRig, local: [GLTFPose]) {
        var world = [GLTFAffine]()
        world.reserveCapacity(rig.links.count)
        for link in rig.links {
            let transform = local[link.node].transform
            world.append(link.parent < 0 ? transform : world[link.parent].applied(to: transform))
        }
        self.rig = rig
        frames = world
    }

    func parentFrame(_ index: Int) -> GLTFAffine {
        let parent = rig.links[index].parent
        return parent < 0 ? .identity : frames[parent]
    }

    func reach(_ chain: LimbChain, target: V3, pole: V3?, weight: Float = 1, alignEnd: GLTFAffine = .identity,
               local: inout [GLTFPose]) throws {
        let a = frames[chain.root].t, b = frames[chain.joint].t, c = frames[chain.end].t
        guard var solved = TwoBoneIK.solve(root: a, joint: b, end: c, target: target, pole: pole) else {
            throw GLTFError("Invalid limb lengths or reach target")
        }
        // Interpolate towards the reachable point, so distant targets cannot
        // consume the entire fade immediately. Re-solve to preserve both spans.
        if weight < 1 {
            let goal = mix(c, solved.end, weight)
            let axis = normalized(goal - a)
            let start = b - a - axis * dot(b - a, axis)
            let finish = solved.joint - a - axis * dot(solved.joint - a, axis)
            var hint = mix(b, solved.joint, weight)
            if axis != .zero, length(start) > 1e-6, length(finish) > 1e-6 {
                // Interpolate around the bend circle. A straight line between
                // opposite poles passes through its center and flips the elbow.
                let tangent = cross(axis, start)
                let angle = atan2f(dot(tangent, finish), dot(start, finish)) * weight
                hint = a + start * cosf(angle) + tangent * sinf(angle)
            }
            guard let blend = TwoBoneIK.solve(root: a, joint: b, end: c, target: goal, pole: hint) else {
                throw GLTFError("Invalid blended limb target")
            }
            solved = blend
        }
        // Turn the upper bone, then bend the lower in its new frame. Express
        // each turn back in local space so skinning and props see one hierarchy.
        let upper = GLTFAffine.turn(b - a, to: solved.joint - a)
        let bend = GLTFAffine.turn(upper.direction(c - b), to: solved.end - solved.joint)
        let lower = bend.applied(to: upper)
        func steer(_ index: Int, parentTurn: GLTFAffine, turn: GLTFAffine) throws {
            let node = rig.links[index].node
            let parent = parentTurn.applied(to: parentFrame(index))
            var transform = try parent.linearInverse().applied(to: turn.applied(to: frames[index]))
            transform.t = local[node].transform.t
            local[node].matrix = transform
        }
        try steer(chain.root, parentTurn: .identity, turn: upper)
        try steer(chain.joint, parentTurn: upper, turn: lower)
        try steer(chain.end, parentTurn: lower, turn: alignEnd)
    }
}

extension GLTFAffine {
    /// Shortest turn without imposing a twist around the bone's axis.
    static func turn(_ from: V3, to: V3) -> Self {
        let a = normalized(from), b = normalized(to)
        let axis = cross(a, b), sine = length(axis), cosine = dot(a, b)
        if sine < 1e-7 && cosine >= 0 { return .identity }
        let perpendicular = abs(a.x) < 0.8 ? V3(1, 0, 0) : V3(0, 1, 0)
        let unit = sine > 0 ? axis / sine : normalized(cross(a, perpendicular))
        let angle = 0.5 * atan2f(sine, cosine)
        return .trs(.zero, V4(unit * sinf(angle), cosf(angle)), V3(repeating: 1))
    }
}
