import Foundation

/// What a ragdoll is doing now.
public struct RagdollState: Codable, Equatable, Sendable {
    public struct Bone: Codable, Equatable, Sendable {
        public var joint, body: String
        public var link: String?
        public var mode: Ragdoll.Mode
        /// Whether the solver moves the body this tick, or the clip carries it.
        public var simulated: Bool
        public var mass: Double
        public var position: D3
    }

    /// Weight and power as the keys of the world clock and of the sequence
    /// that is playing leave them.
    public var weight, power: Double
    public var mass: Double
    public var bones: [Bone]
    /// Contact, impact and recovery measurements for active ragdolls.
    public var balance: Ragdoll.BalanceState?
}

extension Game {
    public func ragdollState(_ actor: String) -> RagdollState? {
        guard let ragdoll = ragdolls[actor] else { return nil }
        let clock = poseClock
        let (weight, power) = ragdoll.levels(worldTick: clock.worldTick, playback: clock.playback)
        let bones = ragdoll.bones.map { bone -> RagdollState.Bone in
            let body = entities[bone.body]
            return RagdollState.Bone(joint: bone.joint, body: bone.body, link: bone.link, mode: ragdoll.mode(of: bone),
                                     simulated: body?.body?.kind == .dynamic, mass: Double(body?.body?.mass ?? 0),
                                     position: body?.position ?? .zero)
        }
        return RagdollState(weight: weight, power: power, mass: bones.reduce(0) { $0 + $1.mass }, bones: bones,
                            balance: ragdoll.controller)
    }
}
