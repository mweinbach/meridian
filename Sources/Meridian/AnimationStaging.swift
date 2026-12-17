import Foundation

/// Read and write one animatable path of a value, for editors that key what
/// an author sees. Writes clamp to the property's range like playback does.
extension AnimationRegistry {
    public static func value(_ path: String, of entity: Entity) -> [Double]? { entityAccess(path)?.read(entity) }
    public static func value(_ path: String, of light: PointLight) -> [Double]? { lightPaths[path]?.read(light) }
    public static func value(_ path: String, of environment: SceneEnvironment) -> [Double]? {
        environmentPaths[path]?.read(environment)
    }
    public static func value(_ path: String, of camera: Camera) -> [Double]? { cameraPaths[path]?.read(camera) }

    public static func set(_ values: [Double], _ path: String, on entity: inout Entity) {
        entityAccess(path)?.apply(values, to: &entity)
    }
    public static func set(_ values: [Double], _ path: String, on light: inout PointLight) {
        lightPaths[path]?.apply(values, to: &light)
    }
    public static func set(_ values: [Double], _ path: String, on environment: inout SceneEnvironment) {
        environmentPaths[path]?.apply(values, to: &environment)
    }
}

extension Cutscene {
    /// The entity as this sequence stages it at a tick, without a running
    /// game: actor keys, then property tracks. Loops, clips and reaches are
    /// left out, and the transform stays local to the parent.
    public func staging(_ entity: Entity, at tick: Double) -> Entity {
        var posed = entity
        if let keys = actors?[entity.id], !keys.isEmpty {
            ActorKey.apply(keys.segment(at: Int(tick.rounded(.down))), to: &posed)
        }
        tracks?.apply(to: &posed, at: tick)
        return posed
    }

    /// Scene lights and environment values with this sequence's tracks applied.
    public func staging(_ environment: SceneEnvironment, at tick: Double) -> SceneEnvironment {
        var sky = environment
        tracks?.apply(to: &sky, at: tick)
        return sky
    }
}

extension SceneLoop {
    /// The entity with this loop's tracks applied at a local time.
    public func staging(_ entity: Entity, at time: Double) -> Entity {
        var posed = entity
        tracks.apply(to: &posed, at: time)
        return posed
    }

    public func staging(_ environment: SceneEnvironment, at time: Double) -> SceneEnvironment {
        var sky = environment
        tracks.apply(to: &sky, at: time)
        return sky
    }
}
