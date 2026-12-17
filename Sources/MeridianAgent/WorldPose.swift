import Foundation
import Meridian

/// The `world` result is the resolved entity with its rotation always spelled
/// out as a quaternion. An entity authored in angles keeps reporting exactly
/// the angles it stores; the quaternion is the same rotation in double precision.
struct WorldPose: Encodable {
    let entity: Entity

    private enum Key: String, CodingKey { case orientation }

    func encode(to encoder: Encoder) throws {
        try entity.encode(to: encoder)
        guard entity.orientation == nil else { return }
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(entity.rotation, forKey: .orientation)
    }
}
