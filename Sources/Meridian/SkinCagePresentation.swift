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

    /// World positions of a bound entity's cage vertices as presented at a
    /// tick of a sequence or the world clock, or now: what a script checks
    /// after posing, without rendering.
    public func posedCage(of id: String, sequence: String? = nil, tick: Int? = nil) throws -> [D3] {
        guard let source = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist") }
        guard let built = assets.rigging.built[source.mesh], let model = assets.models[source.mesh] else {
            throw ModelingError("\(id) does not draw a bound shape")
        }
        let clock = try evaluationClock(sequence: sequence, tick: tick)
        let entity = source.resolved(in: entities, models: assets.models, clock: clock) ?? source
        let parts = clock.sample(entity).map { model.parts(sample: $0, binding: nil, source: nil) } ?? model.parts
        let posed = parts.first?.mesh.vertices ?? [], basis = Basis(entity)
        return built.shown.enumerated().map { v, r in
            let local = posed.indices.contains(r) ? posed[r].position : built.cage.positions[v]
            return entity.position + basis.rotate(D3(local * entity.scale))
        }
    }
}
