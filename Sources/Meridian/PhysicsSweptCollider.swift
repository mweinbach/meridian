import Foundation

extension RigidBody {
    /// Farthest any point of the shape lies from the body's position. A
    /// ball turning about its centre sweeps nothing, so its reach is zero.
    var turningReach: Double {
        switch shape?.form {
        case nil: return radius > 0 ? 0 : half.norm
        case .capsule(_, let half, let radius): return half + radius
        case .cylinder(_, let half, let radius): return (half * half + radius * radius).squareRoot()
        default: return half.norm
        }
    }

    /// The same from the centre it turns about, which for a collider that
    /// another body owns is that body's.
    var sweptReach: Double { turningReach + (owner == nil ? 0 : orbitRadius) }
}

/// A collider as a slice moves it: by itself, or carried by the body that
/// owns it, about whose centre it then turns.
struct SweptCollider {
    let body: RigidBody
    let carrier: RigidBody?
    /// Velocity of the centre it turns about, and its rate of turning.
    let linear, angular: D3
    /// Farthest any of its points lies from that centre.
    let reach: Double

    init(_ body: RigidBody, carrier: RigidBody?) {
        self.body = body
        self.carrier = carrier
        linear = carrier?.motion.linear ?? body.motion.linear
        angular = body.motion.angular
        reach = body.sweptReach
    }

    /// Fastest any of its points can move along `axis` by turning alone.
    func sweep(along axis: D3) -> Double { angular.crossed(with: axis).norm * reach }

    /// The collider `time` seconds into the slice, moved as the world moves it.
    func posed(after time: Double) -> RigidBody {
        var moved = body
        guard let carrier else {
            moved.advance(time)
            return moved
        }
        var root = carrier
        root.advance(time)
        let turn = root.orientation * carrier.orientation.conjugate
        let arm = turn.rotate(body.position - carrier.position)
        moved.position = root.position + arm
        moved.orient(turn * body.orientation)
        moved.motion = RigidMotion(linear: root.motion.velocity(at: arm), angular: root.motion.angular)
        return moved
    }
}

extension ContactPatch {
    /// Whether two bodies that touch approach where they touch, by more
    /// than the loads of this substep alone account for. The centres
    /// mislead: a body pivoting on its contact brings its centre nearer for
    /// as long as it turns while the touching points stay together, and a
    /// sweep that stopped for it would stop the whole world with it. A pair
    /// that does not overlap is not touching, and its sweep stands.
    mutating func closes(_ a: RigidBody, _ b: RigidBody, duration: Double) -> Bool {
        intersect(a, b)
        guard !hits.isEmpty else { return true }
        let slack = PairScale(a, b).feature * 1e-4, offset = b.position - a.position
        for hit in hits {
            let arm = hit.arm - offset
            let one = a.motion.velocity(at: hit.arm) - a.external.velocity(at: hit.arm)
            let two = b.motion.velocity(at: arm) - b.external.velocity(at: arm)
            if -((one - two) * hit.normal).sum() * duration >= slack { return true }
        }
        return false
    }
}
