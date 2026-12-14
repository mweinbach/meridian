import Foundation

/// How a deformable's mesh vertices map to its particles, and how many
/// constraints hold the particles together. An editor needs this to show
/// which particles a pin holds and to name the particles it picks.
public struct DeformableLayout: Equatable, Sendable {
    /// For each vertex of the entity's mesh, its particle. A rope's
    /// particles name themselves: entry `i` is `i`.
    public let particleOfVertex: [Int]
    /// Edges or links that keep their length.
    public let links: Int
    /// Pairs across a fold, or along a rope, that resist bending.
    public let folds: Int
    /// A soft body's volume and shape, one constraint each.
    public let solids: Int

    public var constraints: Int { links + folds + solids }
}

extension Game {
    /// The vertex-to-particle map and the constraint counts of a deformable,
    /// or nil when the entity has none or it cannot be built.
    public func deformableLayout(_ id: String) -> DeformableLayout? {
        guard let world = presentedEntity(id), let settings = world.deformable,
              let rig = deformableRig(world, settings) else { return nil }
        let map = rig.kind == .rope ? Array(0..<rig.count) : rig.particleOf.map(Int.init)
        return DeformableLayout(particleOfVertex: map, links: rig.stretch.count, folds: rig.bend.count,
                                solids: rig.kind == .soft ? 2 : 0)
    }

    /// Put a deformable back in its rest shape at the entity's place, as if
    /// it had never been stepped. Nothing else changes.
    public func resetDeformable(_ id: String) {
        guard entities[id]?.deformable != nil else { return }
        deformables.reset(id)
    }
}
