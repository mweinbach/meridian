import Foundation

/// Every animatable property, addressed by target and dotted path.
public enum AnimationRegistry {
    /// A timeline control, consumed by the fixed step. It never rewrites the
    /// authored material, mass or body kind on an entity.
    public static let kinematic = AnimatableProperty("physics.kinematic", .toggle, 0...1,
        "1 drives local rigid transforms and carried colliders, 0 returns control to physics")

    public static func properties(for target: AnimationTarget) -> [AnimatableProperty] {
        switch target {
        case .entity: entity.map(\.property) + [kinematic]
        case .light: light.map(\.property)
        case .environment: environment.map(\.property)
        case .camera: camera.map(\.property)
        case .material: material.map(\.property)
        }
    }

    public static func property(_ path: String, on target: AnimationTarget) -> AnimatableProperty? {
        switch target {
        case .entity: path == kinematic.path ? kinematic : entityAccess(path)?.property
        case .light: lightPaths[path]?.property
        case .environment: environmentPaths[path]?.property
        case .camera: cameraPaths[path]?.property
        case .material: materialPaths[path]?.property
        }
    }

    /// Paths that write the same state. One shot or loop may use only one.
    static let overlaps: [String: Set<String>] = [
        "rotation": ["yaw", "pitch", "roll"], "yaw": ["rotation", "aim"], "pitch": ["rotation", "aim"],
        "roll": ["rotation"], "aim": ["yaw", "pitch"]
    ]
    static let transformPaths: Set<String> = ["position", "rotation", "yaw", "pitch", "roll", "scale"]

    private static func scalar<S>(_ path: String, _ range: ClosedRange<Double>, _ summary: String, kind: PropertyKind = .scalar,
                                  _ get: @escaping @Sendable (S) -> Float?,
                                  _ set: @escaping @Sendable (inout S, Float) -> Void) -> PropertyAccess<S> {
        PropertyAccess(AnimatableProperty(path, kind, range, summary), read: { get($0).map { [Double($0)] } },
                       write: { set(&$0, Float($1[0])) })
    }

    private static func triple<S>(_ path: String, _ kind: PropertyKind, _ range: ClosedRange<Double>, _ summary: String,
                                  _ get: @escaping @Sendable (S) -> V3?,
                                  _ set: @escaping @Sendable (inout S, V3) -> Void) -> PropertyAccess<S> {
        PropertyAccess(AnimatableProperty(path, kind, range, summary), read: { get($0)?.channels },
                       write: { set(&$0, V3(channels: $1)) })
    }

    static let light: [PropertyAccess<PointLight>] = [
        PropertyAccess(AnimatableProperty("position", .vector, -1e13...1e13, "meters"), read: { $0.position.channels },
                       write: { $0.position = D3(channels: $1) }),
        triple("color", .color, 0...65504, "linear RGB", { $0.color }, { $0.color = $1 }),
        scalar("intensity", 0...1e9, "light intensity", { $0.intensity }, { $0.intensity = $1 }),
        scalar("radius", 0.001...1e6, "cutoff in meters", { $0.radius }, { $0.radius = $1 }),
        triple("cone.direction", .vector, -1...1, "spot axis, normalized when applied", { $0.cone?.direction }) {
            if length($1) > 1e-6 { $0.cone?.direction = $1 }
        },
        scalar("cone.inner", 0...(Double.pi / 2), "full intensity half angle in radians", kind: .angle,
               { $0.cone?.inner }) { light, v in
            if let outer = light.cone?.outer { light.cone?.inner = max(0, min(v, outer - 0.001)) }
        },
        scalar("cone.outer", 0...(Double.pi / 2), "cutoff half angle in radians", kind: .angle,
               { $0.cone?.outer }) { light, v in
            if let inner = light.cone?.inner { light.cone?.outer = min(Float.pi / 2, max(v, inner + 0.001)) }
        },
        scalar("cone.scattering", 0...8, "beam strength in fog", { $0.cone.map { $0.scattering ?? 0 } }) {
            $0.cone?.scattering = $1
        }
    ]

    static let entity: [PropertyAccess<Entity>] = [
        PropertyAccess(AnimatableProperty("position", .vector, -1e13...1e13, "local position in meters"),
                       read: { $0.position.channels }, write: { $0.position = D3(channels: $1) }),
        PropertyAccess(AnimatableProperty("rotation", .rotation, -1e6...1e6, "yaw, pitch and roll keys in radians, short-arc"),
                       read: { [Double($0.yaw), Double($0.pitch ?? 0), Double($0.roll ?? 0)] }, write: { e, v in
                           e.yaw = Float(v[0])
                           e.pitch = v[1] == 0 ? nil : Float(v[1])
                           e.roll = v[2] == 0 ? nil : Float(v[2])
                       }),
        scalar("yaw", -1e6...1e6, "radians about Y", kind: .angle, { $0.yaw }, { $0.yaw = $1 }),
        scalar("pitch", -1e6...1e6, "radians", kind: .angle, { $0.pitch ?? 0 }, { $0.pitch = $1 == 0 ? nil : $1 }),
        scalar("roll", -1e6...1e6, "radians", kind: .angle, { $0.roll ?? 0 }, { $0.roll = $1 == 0 ? nil : $1 }),
        triple("scale", .vector, 0.000001...1e9, "local scale", { $0.scale }, { $0.scale = $1 }),
        triple("color", .color, 0...65504, "linear RGB multiplier", { $0.color }, { $0.color = $1 }),
        triple("emission", .color, 0...65504, "linear RGB radiance", { $0.emission }, { $0.emission = $1 }),
        scalar("emissionStrength", 0...65504, "multiplier on emitted radiance; 1 leaves it as it is", { $0.emissionStrength ?? 1 }, { $0.emissionStrength = $1 }),
        scalar("metallic", 0...1, "metalness", { $0.metallic }, { $0.metallic = $1 }),
        scalar("roughness", 0...1, "roughness", { $0.roughness }, { $0.roughness = $1 }),
        scalar("alphaCutoff", 0...1, "alpha test threshold", { $0.alphaCutoff ?? 0 }, { $0.alphaCutoff = $1 }),
        PropertyAccess(AnimatableProperty("hidden", .toggle, 0...1, "1 hides the subtree"),
                       read: { [$0.hidden == true ? 1 : 0] }, write: { $0.hidden = $1[0] >= 0.5 }),
        scalar("audio.gain", 0...4, "emitter volume", { $0.audio?.gain }, { $0.audio?.gain = $1 }),
        scalar("audio.pitch", 0.25...4, "emitter playback rate", { $0.audio?.pitch }, { $0.audio?.pitch = $1 })
    ] + light.map { $0.lifted("light.", note: " of the attached light", get: { $0.light }, set: { $0.light = $1 }) }
        + rig.map { $0.lifted("camera.", note: " of the camera component", get: { $0.camera }, set: { $0.camera = $1 }) }
        + forceField.map { $0.lifted("forceField.", note: " of the attached force field", get: { $0.forceField }, set: { $0.forceField = $1 }) }
        + areaLight.map { $0.lifted("areaLight.", note: " of the attached area light", get: { $0.areaLight }, set: { $0.areaLight = $1 }) }

    static let areaLight: [PropertyAccess<AreaLight>] = [
        scalar("intensity", 0...1e9, "emitted radiance (W/(sr*m^2)), or normalized flux when normalize is true", { $0.intensity }, { $0.intensity = $1 }),
        triple("color", .color, 0...65504, "linear RGB tint", { $0.color }, { $0.color = $1 }),
        scalar("width", 0.001...1e4, "rectangle width or tube length in meters", { $0.width }, { $0.width = $1 }),
        scalar("height", 0.001...1e4, "rectangle height in meters", { $0.height }, { $0.height = $1 }),
        scalar("radius", 0.001...1e4, "disk, sphere, or tube radius in meters", { $0.radius }, { $0.radius = $1 }),
        scalar("spread", 0.01...Double.pi, "full beam spread angle in radians for rectangle and disk", kind: .angle,
               { $0.resolvedSpread }) { $0.spread = $1 },
        PropertyAccess(AnimatableProperty("enabled", .toggle, 0...1, "1 enables the area light"),
                       read: { [$0.isEnabled ? 1 : 0] }, write: { $0.enabled = $1[0] >= 0.5 })
    ]

    static let forceField: [PropertyAccess<ForceField>] = [
        PropertyAccess(AnimatableProperty("strength", .scalar, ForceField.strengthRange,
                                          "field magnitude (m/s² or N; 1/s or N·s/m for drag, >= 0)"),
                       read: { [$0.strength] }, write: { field, v in
                           field.strength = field.kind == .drag ? max(0, v[0]) : v[0]
                       }),
        PropertyAccess(AnimatableProperty("enabled", .toggle, 0...1, "1 enables the force field"),
                       read: { [$0.isEnabled ? 1 : 0] }, write: { $0.enabled = $1[0] >= 0.5 }),
        PropertyAccess(AnimatableProperty("maxDistance", .scalar, ForceField.distanceRange,
                                          "outer cutoff distance or sphere radius in meters"),
                       read: { [$0.maxDistance ?? ($0.shape == .sphere ? $0.resolvedSphereRadius : 1e6)] },
                       write: { field, v in
                           field.maxDistance = max(field.resolvedMinDistance, v[0])
                       })
    ]

    static let rig: [PropertyAccess<CameraRig>] = [
        scalar("orthographicHeight", 0.00001...1e9, "vertical span in metres", { $0.orthographicHeight }) { $0.orthographicHeight = $1 },
        scalar("fovY", 0.01...3.13, "vertical field of view in radians", { $0.focalLength == nil && $0.orthographicHeight == nil ? $0.verticalFieldOfView : nil }) {
            $0.fovY = $1
        },
        scalar("focalLength", 1...5000, "focal length in mm", { $0.focalLength }) { $0.focalLength = $1 },
        scalar("sensorHeightMM", 1...70, "vertical gate in mm", { $0.gate }) { $0.sensorHeightMM = $1 },
        scalar("fStop", 0.7...64, "aperture; sets one if absent", { $0.fStop }) { $0.fStop = $1 },
        scalar("focusDistance", 0.01...1e9, "focus in meters when there is no focus target", { $0.focusDistance ?? 5 }) {
            $0.focusDistance = $1
        }
    ]

    static let environment: [PropertyAccess<SceneEnvironment>] = [
        triple("sunDirection", .vector, -1...1, "direction toward the sun, normalized when applied", { $0.sunDirection }) {
            if length($1) > 1e-6 { $0.sunDirection = normalized($1) }
        },
        triple("sunColor", .color, 0...65504, "linear sun radiance", { $0.sunColor }, { $0.sunColor = $1 }),
        scalar("fogDensity", 0...10, "fog density", { $0.fogDensity }, { $0.fogDensity = $1 }),
        triple("weather.wind", .vector, -57...57, "air velocity in m/s", { ($0.weather ?? Weather()).wind }) {
            if length($1) <= 100 { $0.weather = Weather(wind: $1, rain: $0.weather?.rain ?? 0, wetness: $0.weather?.wetness ?? 0) }
        },
        scalar("weather.rain", 0...1, "rain rate", { ($0.weather ?? Weather()).rain }) {
            $0.weather = Weather(wind: $0.weather?.wind ?? .zero, rain: $1, wetness: $0.weather?.wetness ?? 0)
        },
        scalar("weather.wetness", 0...1, "surface wetness", { ($0.weather ?? Weather()).wetness }) {
            $0.weather = Weather(wind: $0.weather?.wind ?? .zero, rain: $0.weather?.rain ?? 0, wetness: $1)
        },
        scalar("indirect", 0...4, "raster indirect light gain", { $0.indirect ?? 0 }, { $0.indirect = $1 }),
        scalar("shadowRadius", 0.1...1000, "sun shadow half width in meters", { $0.shadowRadius ?? 60 }, { $0.shadowRadius = $1 }),
        scalar("effects.saturation", 0...2, "display saturation", { ($0.effects ?? SceneEffects()).saturation }) {
            var e = $0.effects ?? SceneEffects(); e.saturation = $1; $0.effects = e
        },
        scalar("effects.vignette", 0...1, "corner falloff", { ($0.effects ?? SceneEffects()).vignette }) {
            var e = $0.effects ?? SceneEffects(); e.vignette = $1; $0.effects = e
        },
        scalar("effects.occlusion", 0...2, "contact shading", { ($0.effects ?? SceneEffects()).occlusion }) {
            var e = $0.effects ?? SceneEffects(); e.occlusion = $1; $0.effects = e
        },
        scalar("effects.sunAngle", 0...0.62, "sun angular radius in radians", { ($0.effects ?? SceneEffects()).sunAngle }) {
            var e = $0.effects ?? SceneEffects(); e.sunAngle = $1; $0.effects = e
        },
        scalar("skyLight.intensity", 0...10000, "image light exposure multiplier", { $0.skyLight?.intensity }) {
            $0.skyLight?.intensity = $1
        },
        scalar("skyLight.rotation", -1e6...1e6, "image light yaw in radians", kind: .angle, { $0.skyLight?.rotation }) {
            $0.skyLight?.rotation = $1
        },
        triple("skyLight.tint", .color, 0...16, "image light RGB multiplier", { $0.skyLight?.tint }, { $0.skyLight?.tint = $1 }),
        scalar("skyLight.background", 0...16, "camera background multiplier", { $0.skyLight?.background }) {
            $0.skyLight?.background = $1
        }
    ]

    static let camera: [PropertyAccess<Camera>] = [
        PropertyAccess(AnimatableProperty("position", .vector, -1e13...1e13, "world position in meters"),
                       read: { $0.position.channels }, write: { $0.position = D3(channels: $1) }),
        scalar("yaw", -1e6...1e6, "radians", kind: .angle, { $0.yaw }, { $0.yaw = $1 }),
        scalar("pitch", -(Double.pi / 2)...(Double.pi / 2), "radians", kind: .angle, { $0.pitch }, { $0.pitch = $1 }),
        scalar("orthographicHeight", 0.00001...1e9, "vertical span in metres", { $0.orthographicHeight }, { $0.orthographicHeight = $1 }),
        scalar("fovY", 0.01...3.13, "vertical field of view in radians", { $0.fovY }, { $0.fovY = $1 }),
        scalar("roll", -1e6...1e6, "radians about the view axis, positive turns the picture clockwise; default 0", kind: .angle,
               { $0.roll ?? 0 }, { $0.roll = $1 == 0 ? nil : $1 }),
        PropertyAccess(AnimatableProperty("aim", .vector, -1e13...1e13, "world point to look at, applied after position"),
                       read: { ($0.position + D3($0.forward) * Double($0.lens?.focusDistance ?? 5)).channels },
                       write: { $0.aim(at: D3(channels: $1), autofocus: false) }),
        scalar("pinholeSensorHeightMM", 1...70, "vertical gate metadata in mm, keeping a pinhole",
               { $0.pinholeSensorHeightMM ?? CameraRig.defaultSensorHeightMM }) { $0.pinholeSensorHeightMM = $1 },
        scalar("lens.fStop", 0.7...64, "aperture; adds a lens if absent", { $0.lens?.fStop }) {
            if $0.lens == nil { $0.lens = CameraLens(fStop: $1) } else { $0.lens?.fStop = $1 }
        },
        scalar("lens.focusDistance", 0.01...1e9, "focus in meters; adds an f/64 lens if absent",
               { $0.lens.map { $0.focusDistance ?? 5 } }) {
            if $0.lens == nil { $0.lens = CameraLens(fStop: 64) }
            $0.lens?.focusDistance = $1
        },
        scalar("lens.sensorHeightMM", 1...70, "vertical gate in mm; adds an f/64 lens if absent",
               { $0.lens.map { $0.sensorHeightMM ?? 24 } }) {
            if $0.lens == nil { $0.lens = CameraLens(fStop: 64) }
            $0.lens?.sensorHeightMM = $1
        },
        scalar("lens.shadowRadius", 0.1...1000, "near shadow half width in meters",
               { $0.lens.map { $0.shadowRadius ?? 60 } }) {
            if $0.lens == nil { $0.lens = CameraLens(fStop: 64) }
            $0.lens?.shadowRadius = $1
        }
    ]

    /// Shared library material fields, addressed as `material:<name>`. Every
    /// user of the material follows; inline per-entity overrides still apply.
    static let material: [PropertyAccess<VisualMaterial>] = [
        triple("color", .color, 0...65504, "linear RGB base color", { $0.color }, { $0.color = $1 }),
        triple("emission", .color, 0...65504, "linear RGB radiance", { $0.emission }, { $0.emission = $1 }),
        scalar("emissionStrength", 0...65504, "multiplier on emitted radiance; 1 leaves it as it is", { $0.emissionStrength ?? 1 }, { $0.emissionStrength = $1 }),
        scalar("metallic", 0...1, "metalness", { $0.metallic }, { $0.metallic = $1 }),
        scalar("roughness", 0...1, "roughness", { $0.roughness }, { $0.roughness = $1 }),
        scalar("specular", 0...2, "dielectric F0 scale; default 1", { $0.specular ?? 1 }, { $0.specular = $1 == 1 ? nil : $1 }),
        triple("specularTint", .color, 0...1, "linear RGB tint on dielectric F0", { $0.specularTint ?? V3(repeating: 1) }, { $0.specularTint = $1 == V3(repeating: 1) ? nil : $1 }),
        scalar("ior", 1...3, "dielectric index of refraction; default 1.5", { $0.ior ?? 1.5 }, { $0.ior = $1 == 1.5 ? nil : $1 }),
        scalar("clearcoat", 0...1, "clearcoat layer weight; default 0", { $0.clearcoat ?? 0 }, { $0.clearcoat = $1 == 0 ? nil : $1 }),
        scalar("clearcoatRoughness", 0...1, "clearcoat GGX roughness; default 0.03", { $0.clearcoatRoughness ?? 0.03 }, { $0.clearcoatRoughness = $1 }),
        scalar("sheen", 0...1, "microfiber sheen weight; default 0", { $0.sheen ?? 0 }, { $0.sheen = $1 == 0 ? nil : $1 }),
        scalar("sheenRoughness", 0...1, "sheen roughness; default 0.5", { $0.sheenRoughness ?? 0.5 }, { $0.sheenRoughness = $1 }),
        triple("sheenTint", .color, 0...1, "linear RGB sheen tint", { $0.sheenTint ?? V3(repeating: 1) }, { $0.sheenTint = $1 == V3(repeating: 1) ? nil : $1 }),
        scalar("transmission", 0...1, "dielectric transmission weight; default 0", { $0.transmission ?? 0 }, { $0.transmission = $1 == 0 ? nil : $1 }),
        triple("attenuationColor", .color, 0...1, "Beer-Lambert volume transmittance color", { $0.attenuationColor ?? V3(repeating: 1) }, { $0.attenuationColor = $1 == V3(repeating: 1) ? nil : $1 }),
        scalar("attenuationDistance", 0.0001...1e6, "Beer-Lambert attenuation distance in meters", { $0.attenuationDistance ?? 1e6 }, { $0.attenuationDistance = $1 >= 1e6 ? nil : $1 }),
        scalar("subsurface", 0...1, "subsurface scattering weight; default 0", { $0.subsurface ?? 0 }, { $0.subsurface = $1 == 0 ? nil : $1 }),
        triple("subsurfaceRadius", .vector, 0.0001...10, "per-channel subsurface mean free path in meters", { $0.subsurfaceRadius ?? VisualMaterial.defaultSubsurfaceRadius }, { $0.subsurfaceRadius = $1 }),
        scalar("subsurfaceScale", 0...10, "subsurface radius multiplier in meters; default 0.02", { $0.subsurfaceScale ?? 0.02 }, { $0.subsurfaceScale = $1 }),
        scalar("opacity", 0...1, "smooth geometric opacity; default 1", { $0.opacity ?? 1 }, { $0.opacity = $1 == 1 ? nil : $1 }),
        scalar("anisotropy", 0...1, "anisotropic GGX strength; default 0", { $0.anisotropy ?? 0 }, { $0.anisotropy = $1 == 0 ? nil : $1 }),
        scalar("anisotropyRotation", 0...1, "anisotropic tangent rotation in turns (0...1 = 0...2*pi rad); default 0", { $0.anisotropyRotation ?? 0 }, { $0.anisotropyRotation = $1 == 0 ? nil : $1 })
    ]

    static let entityPaths = index(entity), lightPaths = index(light), materialPaths = index(material)
    static let environmentPaths = index(environment), cameraPaths = index(camera)

    private static func index<S>(_ table: [PropertyAccess<S>]) -> [String: PropertyAccess<S>] {
        Dictionary(uniqueKeysWithValues: table.map { ($0.property.path, $0) })
    }
}
