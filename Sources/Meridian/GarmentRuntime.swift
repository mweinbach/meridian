import Foundation

/// Only motion crosses a save boundary. Bindings and posed meshes are local
/// caches, so forks share immutable source geometry without sharing a solver.
struct GarmentRuntime {
    var motion: [String: GarmentMotion]
    var ids: [String]?
    private var rigs: [String: GarmentRig] = [:]
    private var rendered: [String: (sources: [Mesh], result: [Model.Part])] = [:]

    init(motion: [String: GarmentMotion] = [:]) { self.motion = motion }

    mutating func reset(_ id: String) {
        ids = nil
        motion[id] = nil
        rigs[id] = nil
        rendered[id] = nil
    }

    private mutating func rig(_ id: String, model: Model, settings: GarmentSettings) -> GarmentRig? {
        if let cached = rigs[id] { return cached }
        let rig = GarmentRig(model: model, settings: settings)
        rigs[id] = rig
        return rig
    }

    @discardableResult
    mutating func step(_ entity: Entity, settings: GarmentSettings, model: Model, pose: PoseSample?,
                       source: Model?, weather: Weather?, worldGravity: Double = WorldPhysics.standardGravity,
                       water: FabricWater? = nil, export: Bool = false,
                       contacts: ((Float) -> WearableContacts)? = nil) -> WearableSurface? {
        let id = entity.id
        rendered[id] = nil
        guard let rig = rig(id, model: model, settings: settings) else { return nil }
        let frame = rig.sample(model: model, pose: pose, retarget: entity.retarget, source: source, settings: settings)
        // Root motion and retargeting can move the hem outside the bind bounds.
        let scene = contacts.map { query in
            let radius = frame.anchors.reduce(Float.zero) { max($0, length($1)) }
            return query((radius + settings.maxDisplacement) * entity.scale.max())
        }
        return motion[id, default: GarmentMotion()].step(entity, settings: settings, rig: rig, anchors: frame.anchors,
                                                         capsules: frame.capsules, weather: weather,
                                                         worldGravity: worldGravity, water: water, contacts: scene, export: export)
    }

    mutating func parts(_ input: [Model.Part], model: Model, settings: GarmentSettings, id: String) -> [Model.Part] {
        // Comparing the sources also invalidates a paused cinematic scrub,
        // which can change the pose without advancing the world tick.
        if let cached = rendered[id], cached.sources.count == input.count,
           zip(cached.sources, input).allSatisfy({ $0 === $1.mesh }) { return cached.result }
        guard let rig = rig(id, model: model, settings: settings), let state = motion[id] else { return input }
        let result = state.deform(input, rig: rig)
        rendered[id] = (input.map(\.mesh), result)
        return result
    }
}

extension Game {
    @discardableResult
    func updateGarments(water cache: FabricWaterCache = FabricWaterCache(),
                        frame: WearableFrame = WearableFrame()) -> [WearableSurface] {
        if garments.ids == nil { garments.ids = orderedIDs.filter { entities[$0]?.garment != nil } }
        guard let ids = garments.ids, !ids.isEmpty else { return [] }
        let clock = poseClock, outside = currentEnvironment.weather
        let outer = ids.contains { (entities[$0]?.garment?.contactLayer ?? 0) > 0 }
        let export = outer || (groomIDs ?? orderedIDs).contains { entities[$0]?.hair?.clothCollisions == true }
        var surfaces = [WearableSurface]()
        let order = outer ? ids.sorted {
            let a = entities[$0]?.garment?.contactLayer ?? 0, b = entities[$1]?.garment?.contactLayer ?? 0
            return a == b ? $0 < $1 : a < b
        } : ids
        for id in order {
            guard let entity = presentedEntity(id), let settings = entity.garment,
                  let model = assets.models[entity.mesh], let driver = settings.parts.first,
                  model.parts.indices.contains(driver) else { continue }
            let source = entity.retarget.flatMap { assets.models[$0.source] }
            let center = V3(settings.center.x, (settings.pinY + settings.hemY) * 0.5, settings.center.y)
            let sample = entity.position + Basis(entity).rotate(D3(center * entity.scale))
            let radius = (model.parts[driver].mesh.radius + settings.maxDisplacement) * entity.scale.max()
            let water = fabricWater(for: entity, radius: radius + 0.025, cache: cache)
            var query: ((Float) -> WearableContacts)?
            var solver: WearableSolve?
            if settings.collisions || settings.contactLayer > 0 || settings.contactResponse != nil {
                let inner = surfaces.filter { $0.layer < settings.contactLayer }
                query = {
                    let contacts = WearableContacts(entity, game: self, reach: $0, solids: settings.collisions,
                                                    surfaces: inner, response: settings.contactResponse, frame: frame)
                    solver = contacts.solve
                    return contacts
                }
            }
            let surface = garments.step(entity, settings: settings, model: model, pose: clock.sample(entity),
                                        source: source, weather: localWeather(outside, at: sample), worldGravity: physics.gravity,
                                        water: water, export: export, contacts: query)
            if let surface { surfaces.append(surface) }
            frame.reports[id] = solver?.report
        }
        return surfaces
    }

    func garmentParts(_ parts: [Model.Part], model: Model, entity: Entity) -> [Model.Part] {
        guard let settings = entity.garment else { return parts }
        return garments.parts(parts, model: model, settings: settings, id: entity.id)
    }
}
