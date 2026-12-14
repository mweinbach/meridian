import Foundation

/// A character's proportions and axes at rest, which every clip generator
/// scales its defaults by: up, forward and left in model space, leg length,
/// ankle height and foot length.
struct ClipBody {
    let up = D3(0, 1, 0)
    let forward: D3
    let left: D3
    let legLength: Double
    let rest: [ClipRig.Frame]
    let ankles: [D3?]
    let ankleHeight: Double
    let heelBack, toeFront: Double

    init(_ rig: ClipRig, _ limbs: ClipLimbs, forward requested: [Double]?) throws {
        let rest = rig.rest
        self.rest = rest
        var lengths: [Double] = []
        for leg in limbs.legs.compactMap({ $0 }) {
            lengths.append(norm(rest[leg.shin].t - rest[leg.thigh].t) + norm(rest[leg.foot].t - rest[leg.shin].t))
        }
        var f = D3(0, 0, 1)
        if let r = requested {
            guard r.count == 3 else { throw TrackError("forward must be [x,y,z]") }
            f = D3(r[0], 0, r[2])
        } else {
            let toes = limbs.legs.compactMap { leg -> D3? in leg?.toe.map { rest[$0].t - rest[leg!.foot].t } }
            if let sum = toes.reduce(nil as D3?, { ($0 ?? D3(0, 0, 0)) + $1 }) { f = D3(sum.x, 0, sum.z) }
        }
        guard norm(f) > 1e-9 else { throw TrackError("forward must have a horizontal direction") }
        let ahead = f / norm(f)
        forward = ahead
        left = cross3(D3(0, 1, 0), ahead)
        let hipsHeight = rest[limbs.hips].t.y
        legLength = lengths.isEmpty ? max(0.1, hipsHeight * 0.95) : lengths.reduce(0, +) / Double(lengths.count)
        ankles = limbs.legs.map { $0.map { rest[$0.foot].t } }
        let heights = ankles.compactMap { $0?.y }
        ankleHeight = heights.isEmpty ? 0 : max(0, heights.reduce(0, +) / Double(heights.count))
        let toeReach = limbs.legs.compactMap { leg -> Double? in
            guard let leg, let toe = leg.toe else { return nil }
            return abs(dotD(rest[toe].t - rest[leg.foot].t, ahead))
        }.first
        let foot = toeReach.map { $0 * 1.4 } ?? legLength * 0.3
        heelBack = foot * 0.25
        toeFront = foot * 0.75
    }

    /// A turn about the character's left axis. Positive tips up towards
    /// forward: a forward lean, or toes pointing down.
    func pitch(_ angle: Double) -> TrackRotation { TrackRotation(axis: left, angle: angle) }
    func yaw(_ angle: Double) -> TrackRotation { TrackRotation(axis: up, angle: angle) }
    func roll(_ angle: Double) -> TrackRotation { TrackRotation(axis: forward, angle: angle) }
}

extension ClipRig {
    /// Move a joint by a model-space offset, through its parent's frame.
    mutating func move(_ i: Int, by delta: D3) {
        let p = links[i].parent
        if p < 0 { shift[i] += delta } else {
            let frame = world[p]
            shift[i] += frame.q.conjugate.rotate(delta) / frame.s
        }
        update()
    }

    /// Lower a T-posed upper arm to hang by the side, slightly out from the body.
    mutating func lowerArm(_ arm: ClipLimbs.Arm, body: ClipBody) {
        let d = world[arm.forearm].t - world[arm.arm].t
        guard norm(d) > 1e-9, abs(d.y) < 0.6 * norm(d) else { return }
        var out = d - body.up * d.y
        out /= max(1e-9, norm(out))
        aim(arm.arm, from: world[arm.forearm].t, to: world[arm.arm].t + (out * sin(0.18) - body.up * cos(0.18)) * norm(d))
    }
}
