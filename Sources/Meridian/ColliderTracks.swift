import Foundation

/// One timeline must explicitly take ownership of each local transform it
/// writes on a collider's path. A toggle in another timeline cannot opt in
/// otherwise visual keys.
struct ColliderTracks {
    let moved, driven, scaled: Set<String>

    init(_ tracks: [PropertyTrack]) {
        moved = tracks.movedEntities
        driven = Set(tracks.compactMap { $0.path == AnimationRegistry.kinematic.path ? $0.target.entityID : nil })
        scaled = Set(tracks.compactMap { $0.path == "scale" ? $0.target.entityID : nil })
    }

    func validateTarget(_ entity: Entity) throws {
        let id = entity.id
        guard driven.contains(id) else { return }
        if scaled.contains(id) { throw TrackError("Cannot scale a rigid target \(id); key position and rotation only") }
        if entity.fracture != nil || entity.deformable != nil || entity.isFluid {
            throw TrackError("physics.kinematic on \(id) needs a rigid transform. Remove fracture, deformable and liquid components first")
        }
        if entity.spin != 0 || (entity.body?.kind != .dynamic && entity.velocity != .zero) {
            throw TrackError("Clear spin and prescribed velocity before keying physics.kinematic on \(id)")
        }
    }

    func validate(_ collider: Entity, in entities: [String: Entity]) throws {
        guard !moved.isEmpty || !driven.isEmpty else { return }
        if let id = collider.ancestor(in: entities, where: { moved.contains($0) && !driven.contains($0) }) {
            throw TrackError("Tracks move \(id), which carries the collider \(collider.id). Key physics.kinematic on \(id) or animate a visual-only subtree.")
        }
        guard let id = collider.ancestor(in: entities, where: driven.contains) else { return }
        guard collider.fracture == nil else {
            throw TrackError("A fracture wall needs fixed supports; detach \(collider.id) from \(id)")
        }
        if let owner = collider.ancestor(in: entities, where: { entities[$0]?.body?.kind == .dynamic }), owner != id {
            throw TrackError("The fixture \(id) belongs to dynamic root \(owner). Key physics.kinematic on \(owner)")
        }
    }
}

extension Game {
    /// Ragdoll bones already have a prescribed-motion writer and their own
    /// animated/simulated switches. A property curve must never override one.
    static func validateColliderControls(_ tracks: [PropertyTrack], ragdolls: [String: Ragdoll]) throws {
        guard !ragdolls.isEmpty else { return }
        let controlled = Set(tracks.compactMap { $0.path == AnimationRegistry.kinematic.path ? $0.target.entityID : nil })
        guard !controlled.isEmpty else { return }
        for name in ragdolls.keys.sorted() {
            if let bone = ragdolls[name]?.bones.first(where: { controlled.contains($0.body) }) {
                throw TrackError("\(bone.body) belongs to ragdoll \(name); use its bone controls instead of physics.kinematic")
            }
        }
    }
}
