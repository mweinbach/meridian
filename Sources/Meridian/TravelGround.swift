import Foundation

/// Where the ground is under a point: the terrain's height field and the
/// top of any static collider, found by a downward segment cast. Without
/// either, the height the route starts at; with ground following off, the route's own height.
struct TravelGround {
    struct Spot {
        var height: Double
        var normal: D3
        var support: String?
    }

    unowned let game: Game
    let enabled: Bool
    let exclude: String?
    /// How far above and below the reference height to search.
    let above, below: Double
    /// Height of open ground where nothing is found: the start of the route.
    let floor: Double

    func probe(_ x: Double, _ z: Double, near y: Double) -> Spot {
        guard enabled else { return Spot(height: y, normal: D3(0, 1, 0)) }
        var best: Spot?
        if let h = game.groundHeight(x: x, z: z), h <= y + above {
            let e = 0.02
            let dx = (game.groundHeight(x: x + e, z: z) ?? h) - (game.groundHeight(x: x - e, z: z) ?? h)
            let dz = (game.groundHeight(x: x, z: z + e) ?? h) - (game.groundHeight(x: x, z: z - e) ?? h)
            let n = D3(-dx, 2 * e, -dz)
            best = Spot(height: h, normal: n / norm(n))
        }
        if let hit = game.castSegment(from: D3(x, y + above, z), to: D3(x, y - below, z), excluding: exclude),
           hit.point.y > best?.height ?? -.infinity {
            var n = D3(hit.normal)
            if n.y < 0.2 { n = D3(0, 1, 0) }
            best = Spot(height: hit.point.y, normal: n / norm(n), support: hit.id)
        }
        return best ?? Spot(height: floor, normal: D3(0, 1, 0))
    }

    /// Height only, for clearance and measurement.
    func height(_ p: D3, near y: Double) -> Double { probe(p.x, p.z, near: y).height }
}

/// The root of the character over time: where the entity stands, which way
/// it faces, how fast it moves and how fast it turns, per tick.
struct TravelRoot {
    var position: [D3] = []
    /// The entity's yaw, unwrapped.
    var yaw: [Double] = []
    /// Ground speed of the root and turn rate of the body, per second.
    var speed: [Double] = []
    var spin: [Double] = []
    /// First tick where the root has stopped for good (or the last tick).
    var stop = 0

    var count: Int { position.count }
    func at(_ k: Int) -> Int { min(max(0, k), position.count - 1) }

    /// Hold the last pose for `ticks` more ticks.
    mutating func extend(to ticks: Int) {
        while position.count < ticks {
            position.append(position.last!)
            yaw.append(yaw.last!)
            speed.append(0)
            spin.append(0)
        }
    }

    /// Entity-convention rotation for a yaw: Basis(yaw:) as a quaternion.
    static func turn(_ yaw: Double) -> TrackRotation { TrackRotation(axis: D3(0, 1, 0), angle: -yaw) }
}

/// Facing yaw (entity convention, 0 faces +Z) of a horizontal direction.
func headingYaw(_ d: D3) -> Double { atan2(-d.x, d.z) }
func headingDirection(_ yaw: Double) -> D3 { D3(-sin(yaw), 0, cos(yaw)) }

/// Wrap an angle into -π…π.
func wrapAngle(_ a: Double) -> Double {
    var x = a.truncatingRemainder(dividingBy: 2 * .pi)
    if x > .pi { x -= 2 * .pi } else if x < -.pi { x += 2 * .pi }
    return x
}
