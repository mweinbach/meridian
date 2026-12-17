#if os(macOS)
import Foundation
import Meridian

/// Axes a bone turns and moves along.
enum PoseSpace: String, CaseIterable, Identifiable {
    case local = "Local", parent = "Parent", model = "Model", world = "World"
    var id: String { rawValue }
}

/// Joint offsets from world-space gestures. Joint transforms come from
/// `Game.joints`, whose rotations use the entity's yaw, pitch and roll
/// convention, so they convert through `Mat3` exactly. With W the joint's world
/// orientation and O its offset from rest, a world turn R gives the offset
/// O·Wᵀ·R·W: the parent's frame cancels.
enum BoneMath {
    static func rotation(_ angles: [Double]) -> Mat3 {
        Mat3(pitch: Float(angles[1]), yaw: Float(angles[0]), roll: Float(angles[2]))
    }

    /// Yaw, pitch and roll, the order joint offsets store.
    static func angles(_ m: Mat3) -> [Double] {
        let e = m.euler
        return [Double(e.yaw), Double(e.pitch), Double(e.roll)]
    }

    static func world(_ info: JointInfo) -> Mat3 { rotation(info.world.rotation) }

    /// The parent's world orientation, including any helper nodes above the joint.
    static func parent(_ info: JointInfo) -> Mat3 { world(info) * rotation(info.local.rotation).transposed }

    static func point(_ t: [Double]) -> D3 { D3(t[0], t[1], t[2]) }

    /// The axes of a space at a joint. `model` is the entity's world orientation.
    static func frame(_ info: JointInfo, space: PoseSpace, model: Mat3) -> Mat3 {
        switch space {
        case .local: world(info)
        case .parent: parent(info)
        case .model: model
        case .world: .identity
        }
    }

    /// The offset after turning the joint by a world rotation about its own origin.
    static func rotated(_ info: JointInfo, by turn: Mat3) -> JointOffset {
        let w = world(info)
        var offset = info.offset
        offset.rotation = angles(rotation(info.offset.rotation) * (w.transposed * turn * w))
        return offset
    }

    /// The offset after moving the joint's origin by a world displacement.
    static func moved(_ info: JointInfo, by delta: D3) -> JointOffset {
        let local = rotation(info.local.rotation), w = world(info)
        let ws = point(info.world.scale), ls = point(info.local.scale)
        let s = D3(ws.x == 0 ? 1 : ls.x / ws.x, ws.y == 0 ? 1 : ls.y / ws.y, ws.z == 0 ? 1 : ls.z / ws.z)
        let d = local(w.transposed(delta) * s)
        var offset = info.offset
        offset.translation = [offset.translation[0] + d.x, offset.translation[1] + d.y, offset.translation[2] + d.z]
        return offset
    }

    /// The offset after scaling along the joint's own axes.
    static func scaled(_ info: JointInfo, by factors: D3) -> JointOffset {
        var offset = info.offset
        offset.scale = (0..<3).map { offset.scale[$0] * factors[$0] }
        return offset
    }

    /// Joint offsets that put a chain's origins on an IK solution. `chain` runs
    /// root first and must be a parent path; the tip keeps its world
    /// orientation, as the core's chain constraint does.
    static func solved(_ chain: [JointInfo], target: D3, pole: D3?) -> [String: JointOffset]? {
        guard chain.count >= 2 else { return nil }
        let start = chain.map { point($0.world.translation) }
        guard let goal = ChainIK.solve(start, target: target, pole: pole) else { return nil }
        var current = start, carried = Mat3.identity, result = [String: JointOffset]()
        for (k, info) in chain.enumerated() {
            let w = world(info), now = carried * w
            let turn: Mat3
            if k + 1 < chain.count {
                let have = current[k + 1] - current[k], want = goal[k + 1] - goal[k]
                turn = Mat3.aligning(unit(have), to: unit(want))
            } else { turn = w * now.transposed }
            var offset = info.offset
            offset.rotation = angles(rotation(info.offset.rotation) * (w.transposed * carried.transposed * turn * now))
            result[info.name] = offset
            for j in (k + 1)..<max(k + 1, chain.count) { current[j] = current[k] + turn(current[j] - current[k]) }
            carried = turn * carried
        }
        return result
    }

    static func unit(_ v: D3) -> D3 {
        let n = (v * v).sum().squareRoot()
        return n > 1e-12 ? v / n : D3(0, 1, 0)
    }
}
#endif
