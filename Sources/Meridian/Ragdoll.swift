import Foundation

/// PLACEHOLDER replaced below in this lane.
public struct Ragdoll: Codable, Equatable, Sendable {
    public struct Bone: Codable, Equatable, Sendable {
        public var joint: String
        public var body: String
        public var link: String?
    }
    public var actor: String
    public var bones: [Bone]

    func validate(_ name: String, in entities: [String: Entity], joints: [String: Joint], assets: Assets) throws {}
}

extension Game {
    func driveRagdolls() {}
}
