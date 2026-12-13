import Foundation

extension Game {
    /// A bound entity's cage with each vertex where the displayed surface
    /// puts it: posed, with shape keys applied, in the entity's own space.
    /// A weight view drawn on it lines up with what the renderer shows.
    public func presentedCage(of id: String) -> PolyMesh? {
        guard let entity = presentedEntity(id) ?? entities[id], let built = assets.rigging.built[entity.mesh],
              let model = assets.models[entity.mesh],
              let posed = parts(of: model, for: entity, eye: viewCamera.position, fovY: nil).first?.mesh.vertices else { return nil }
        let positions = built.shown.enumerated().map { v, r in posed.indices.contains(r) ? posed[r].position : built.cage.positions[v] }
        return try? built.cage.moving(positions)
    }
}
