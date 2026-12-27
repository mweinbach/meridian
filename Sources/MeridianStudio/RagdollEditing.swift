#if os(macOS)
import Foundation
import Meridian

/// The rules behind the ragdoll panel: when an actor can have one, the
/// humanoid preset when its skeleton matches, and bones to suggest otherwise.
enum RagdollAuthoring {
    /// Most bones suggested for a skeleton the humanoid preset does not fit.
    static let suggestedLimit = 24

    static func skinned(_ item: Entity, in game: Game) -> Bool { !(game.model(item.mesh)?.jointNames.isEmpty ?? true) }

    /// Why this actor cannot have a ragdoll, in plain words, or nil.
    static func refusal(_ item: Entity, in game: Game) -> String? {
        guard skinned(item, in: game) else { return "Only an object with a skinned model can have a ragdoll." }
        if item.parent != nil { return "A ragdoll's object stands at the top of the scene. Remove its parent first." }
        if game.avatar?.entity == item.id { return "This is the player's character, which the controller moves." }
        return nil
    }

    /// The humanoid description when the skeleton has the usual joint names.
    static func humanoid(_ item: Entity, in game: Game) -> RagdollDescription? {
        try? game.model(item.mesh)?.humanoidRagdoll()
    }

    /// Bones that have a child, from the root down, which leaves out finger
    /// tips and end markers. Every one descends from the first, as a ragdoll needs.
    static func suggestedBones(_ item: Entity, in game: Game) -> [String] {
        guard let joints = try? game.joints(of: item.id), let root = joints.first(where: { $0.parent == nil }) else { return [] }
        let parents = Set(joints.compactMap(\.parent))
        var keep = Set([root.name]), order = [root.name]
        for joint in joints where joint.name != root.name {
            guard let parent = joint.parent, keep.contains(parent), parents.contains(joint.name) else { continue }
            keep.insert(joint.name)
            order.append(joint.name)
        }
        return Array(order.prefix(suggestedLimit))
    }

    /// One body per chosen bone, joined to the nearest chosen bone above it
    /// by a cone-twist joint, with mass following volume. Naming no shape
    /// leaves each to its fit: a capsule along a limb, a box elsewhere.
    static func custom(_ bones: [String], in item: Entity, game: Game) -> RagdollDescription {
        let order = (try? game.joints(of: item.id).map(\.name)) ?? bones
        let chosen = Set(bones)
        return RagdollDescription(bones: order.filter(chosen.contains).map { RagdollDescription.Bone($0) },
                                  jointFriction: 0.7)
    }

    static func modeTitle(_ mode: Ragdoll.Mode?) -> String {
        switch mode {
        case nil: "As the ragdoll"
        case .animated: "Follows the clip"
        case .powered: "Simulated, driven to the clip"
        case .limp: "Limp"
        }
    }

    static func recoveryTitle(_ recovery: Ragdoll.Balance.Recovery) -> String {
        switch recovery {
        case .automatic: "Automatic"
        case .stayDown: "Stay down"
        case .faceUp: "From back"
        case .faceDown: "From front"
        }
    }
}

extension Editor {
    /// Build a ragdoll for the actor as one undo step, and show its bodies.
    func buildRagdoll(_ id: String, _ description: RagdollDescription) {
        edit("Build ragdoll") { try $0.buildRagdoll(id, description) }
        if game.ragdolls[id] != nil {
            physicsTools.showColliders = true
            collapsed.insert(id)
        }
    }

    func changeRagdoll(_ id: String, _ change: (inout Ragdoll) -> Void) {
        guard var ragdoll = game.ragdolls[id] else { return }
        let before = ragdoll
        change(&ragdoll)
        guard ragdoll != before else { return }
        edit("Edit ragdoll", coalesce: "ragdoll:\(id)") { game in try game.updateRagdoll(id) { $0 = ragdoll } }
    }

    func setRagdollBalance(_ id: String, enabled: Bool, feet: [String]? = nil) {
        edit("Active balance") { game in
            try game.updateRagdoll(id) { ragdoll in
                ragdoll.balance = enabled ? Ragdoll.Balance(feet: feet) : nil
                if enabled { ragdoll.weight = 1 }
            }
        }
    }

    func directRagdoll(_ id: String, down: Bool) {
        edit(down ? "Knock down" : "Get up") { game in
            try game.updateRagdoll(id) { ragdoll in
                if ragdoll.balance != nil {
                    ragdoll.weight = 1
                    ragdoll.balance?.recovery = down ? .stayDown : .automatic
                } else { ragdoll.weight = down ? 1 : 0 }
            }
        }
    }

    /// A reproducible, mass-scaled push, queued in the scene for Play.
    func pushRagdoll(_ id: String, speed: Double) {
        guard let own = game.entities[id], let root = game.ragdolls[id]?.bones.first,
              let mass = game.ragdollState(id)?.mass else { return }
        let impact = Ragdoll.Hit(root.joint, impulse: own.rotation.rotate(D3(0, 0, -mass * speed)))
        edit("Push ragdoll") { game in try game.updateRagdoll(id) { $0.hit = impact } }
    }

    func removeRagdoll(_ id: String) { edit("Remove ragdoll") { $0.removeRagdoll(id) } }
}
#endif
