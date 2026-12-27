import Foundation
import Meridian

extension StudioDocument {
    func poseJoint(_ joint: String, channel: PoseChannel, values: [Double], remove: Bool = false) throws {
        let item = try editableSelection()
        guard values.count == 3, values.allSatisfy(\.isFinite) else { throw StudioIssue("Enter three finite values.") }
        var offset = JointOffset()
        switch channel {
        case .rotation: offset.rotation = values
        case .translation: offset.translation = values
        case .scale: offset.scale = values
        }
        let owner = PoseKeyDestination.stack(entity: item.id, sequence: sequence)
        let time = sequence == nil ? Double(game.tick) : Double(tick)
        try edit { next in
            try next.keyPose([joint: offset], into: owner, at: time, channels: [channel], delete: remove)
        }
    }
}
