#if os(macOS)
import Foundation
import Meridian

/// Where the viewport draws a joint: its anchor and axis on A's side, and its
/// limits in B's frame, which is what the limits are measured against. A hinge
/// shows the arc it may turn through, a ball or cone-twist the cone its axis
/// may lean within, a slider the stretch of rail it may travel.
struct JointHandles {
    let anchor: D3
    /// A's X in the world, of unit length.
    let axis: D3
    /// B's frame in the world: the origin and the three axes the limits use.
    let origin: D3
    let frame: [D3]
    /// Drawn length of the axis, from the size of A.
    let length: Double
    var tip: D3 { anchor + axis * length }

    static let steps = 24

    init?(_ joint: Joint, in game: Game) {
        guard let a = JointAuthoring.frame(joint, side: false, in: game),
              let b = JointAuthoring.frame(joint, side: true, in: game) else { return nil }
        anchor = a.position
        axis = a.rotation.rotate(D3(1, 0, 0))
        origin = b.position
        frame = [D3(1, 0, 0), D3(0, 1, 0), D3(0, 0, 1)].map(b.rotation.rotate)
        let scale = game.worldEntity(joint.a)?.scale ?? V3(1, 1, 1)
        length = min(3, max(0.25, 0.6 * Double(max(scale.x, scale.y, scale.z))))
    }

    /// The limits as world-space polylines.
    func limits(_ joint: Joint) -> [[D3]] {
        var lines = [[D3]]()
        let r = length * 0.6, x = frame[0], y = frame[1], z = frame[2]
        func arc(from lower: Double, to upper: Double) -> [D3] {
            (0...Self.steps).map { i in
                let t = lower + (upper - lower) * Double(i) / Double(Self.steps)
                return origin + (y * cos(t) + z * sin(t)) * r
            }
        }
        let twist = joint.angular[0]
        if let limit = twist.limit, twist.motion == .limited {
            let curve = arc(from: limit.lower, to: limit.upper)
            lines.append(curve)
            lines.append([curve.first!, origin, curve.last!])
        } else if twist.motion == .free, joint.angular[1].motion == .locked, joint.angular[2].motion == .locked {
            lines.append(arc(from: 0, to: 2 * .pi))
        }
        // Both swings limited form one elliptical cone about X: towards Y is a
        // swing about Z, towards Z a swing about Y.
        if let aboutY = joint.angular[1].limit, let aboutZ = joint.angular[2].limit,
           joint.angular[1].motion == .limited, joint.angular[2].motion == .limited {
            let ly = max(1e-3, max(abs(aboutY.lower), abs(aboutY.upper)))
            let lz = max(1e-3, max(abs(aboutZ.lower), abs(aboutZ.upper)))
            let rim = (0...Self.steps).map { i -> D3 in
                let phi = 2 * Double.pi * Double(i) / Double(Self.steps)
                let lean = 1 / ((cos(phi) / lz) * (cos(phi) / lz) + (sin(phi) / ly) * (sin(phi) / ly)).squareRoot()
                return origin + (x * cos(lean) + (y * cos(phi) + z * sin(phi)) * sin(lean)) * length
            }
            lines.append(rim)
            for k in stride(from: 0, to: Self.steps, by: Self.steps / 4) { lines.append([origin, rim[k]]) }
        }
        for k in 0..<3 where joint.linear[k].motion != .locked {
            let direction = frame[k], side = frame[(k + 1) % 3] * (length * 0.08)
            let range = joint.linear[k].limit.map { ($0.lower, $0.upper) } ?? (-length, length)
            let low = origin + direction * range.0, high = origin + direction * range.1
            lines.append([low, high])
            if joint.linear[k].motion == .limited {
                lines.append([low - side, low + side])
                lines.append([high - side, high + side])
            }
        }
        return lines
    }
}
#endif
