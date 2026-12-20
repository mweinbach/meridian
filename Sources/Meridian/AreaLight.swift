import Foundation

/// Geometric emitter shape for an analytic `AreaLight`.
public enum AreaLightShape: String, Codable, CaseIterable, Sendable {
    /// Planar rectangle in local XY emitting along local `-Z` (and `+Z` when `twoSided`).
    case rectangle
    /// Planar disk of radius `radius` in local XY emitting along local `-Z` (and `+Z` when `twoSided`).
    case disk
    /// Omnidirectional spherical emitter of radius `radius`.
    case sphere
    /// Omnidirectional capsule (cylinder of length `width` along local `X` capped by hemispheres of radius `radius`).
    case tube
}

/// Physically based analytic area light attached to an `Entity` via `Entity.areaLight`.
///
/// Uses the owning entity's world position and orientation (scale does not stretch the light).
/// Optional fields are omitted from saved JSON when `nil`.
///
/// Unit convention:
/// - `color` is linear RGB tint in `0...65504`.
/// - When `normalize != true` (default, matching `UsdLux` `inputs:normalize = false`),
///   `intensity` is emitted radiance `L` in `W/(sr*m^2)` so `L = color * intensity`,
///   matching `Material.emission` on an emissive mesh of identical size.
///   Total one-sided radiant flux is `pi * area * L` (twice that when `twoSided == true`).
/// - When `normalize == true` (matching `UsdLux` `inputs:normalize = true`),
///   `L = color * intensity / max(1e-6, area)` so total flux stays `pi * color * intensity`
///   as the light is resized.
///
/// Shadow convention:
/// - `castsShadow == nil` means `false` in rasterizers (preserving legacy scenes) and
///   `true` in path tracers (physical occlusion).
/// - `castsShadow == false` disables occlusion in both rasterizers and path tracers.
/// - `castsShadow == true` enables occlusion in path tracers and perspective local shadow
///   maps for `rectangle` and `disk` lights in rasterizers (up to 4 local shadow slots total).
public struct AreaLight: Codable, Equatable, Sendable {
    public static let maximumActive = 16
    public static let intensityRange: ClosedRange<Float> = 0...1e9
    public static let sizeRange: ClosedRange<Float> = 0.001...1e4
    public static let spreadRange: ClosedRange<Float> = 0.01...Float.pi
    public static let cutoffRange: ClosedRange<Float> = 0.01...1e6
    public static let shadowBiasRange: ClosedRange<Float> = 0...0.1
    public static let defaultShadowBias: Float = 0.002

    public var shape: AreaLightShape
    public var color: V3
    public var intensity: Float
    /// Rectangle width or tube cylinder length in meters (`0.001...1e4`, default `1.0`).
    public var width: Float
    /// Rectangle height in meters (`0.001...1e4`, default `1.0`).
    public var height: Float
    /// Disk, sphere, or tube capsule radius in meters (`0.001...1e4`, default `0.5`).
    public var radius: Float
    /// When `true`, divides `intensity` by surface area so total flux stays constant on resize.
    public var normalize: Bool?
    /// Optional full beam spread angle in radians for `rectangle` and `disk` (`0.01...pi`, default `pi`).
    public var spread: Float?
    /// Emit from both local `-Z` and `+Z` faces for `rectangle` and `disk` (default `false`).
    public var twoSided: Bool?
    /// Whether primary camera rays see the glowing emitter surface in path tracers (default `false`).
    /// Secondary (reflected/transmitted) rays always see it for accurate specular reflections and MIS.
    public var visibleInCamera: Bool?
    /// Optional smooth cutoff radius in meters (`0.01...1e6`). `nil` is unclipped in path tracers
    /// and auto-estimated in rasterizers.
    public var range: Float?
    /// Shadow toggle. `nil` = `false` in rasterizers, `true` in path tracers.
    public var castsShadow: Bool?
    /// Shadow normal/depth bias in meters (`0...0.1`, default `0.002`).
    public var shadowBias: Float?
    /// Whether the light is active (default `true`).
    public var enabled: Bool?
    /// Optional collection names this light restricts illumination to (omitted when `nil`).
    public var includeCollections: [String]?
    /// Optional collection names excluded from this light's illumination (omitted when `nil`).
    public var excludeCollections: [String]?

    public init(
        shape: AreaLightShape = .rectangle,
        color: V3 = V3(repeating: 1),
        intensity: Float = 10,
        width: Float = 1.0,
        height: Float = 1.0,
        radius: Float = 0.5,
        normalize: Bool? = nil,
        spread: Float? = nil,
        twoSided: Bool? = nil,
        visibleInCamera: Bool? = nil,
        range: Float? = nil,
        castsShadow: Bool? = nil,
        shadowBias: Float? = nil,
        enabled: Bool? = nil,
        includeCollections: [String]? = nil,
        excludeCollections: [String]? = nil
    ) {
        self.shape = shape
        self.color = color
        self.intensity = intensity
        self.width = width
        self.height = height
        self.radius = radius
        self.normalize = normalize
        self.spread = spread
        self.twoSided = twoSided
        self.visibleInCamera = visibleInCamera
        self.range = range
        self.castsShadow = castsShadow
        self.shadowBias = shadowBias
        self.enabled = enabled
        self.includeCollections = includeCollections
        self.excludeCollections = excludeCollections
    }

    public var isEnabled: Bool { enabled ?? true }
    public var isNormalized: Bool { normalize ?? false }
    public var isTwoSided: Bool { twoSided ?? false }
    public var isVisibleInCamera: Bool { visibleInCamera ?? false }
    public var resolvedSpread: Float { spread ?? Float.pi }
    public var resolvedShadowBias: Float { shadowBias ?? Self.defaultShadowBias }
    public var castsRasterShadow: Bool { castsShadow == true }
    public var castsPathShadow: Bool { castsShadow != false }

    /// Single-sided surface area in square meters (total surface area for `sphere` and `tube`).
    public var surfaceArea: Float {
        switch shape {
        case .rectangle:
            return width * height
        case .disk:
            return Float.pi * radius * radius
        case .sphere:
            return 4 * Float.pi * radius * radius
        case .tube:
            return 2 * Float.pi * radius * width + 4 * Float.pi * radius * radius
        }
    }

    /// Bounding sphere radius around the light center in meters.
    public var boundingRadius: Float {
        switch shape {
        case .rectangle:
            let hx = width * 0.5
            let hy = height * 0.5
            return (hx * hx + hy * hy).squareRoot()
        case .disk, .sphere:
            return radius
        case .tube:
            return width * 0.5 + radius
        }
    }

    /// Effective linear RGB emitted radiance `L` in `W/(sr*m^2)`.
    public var emittedRadiance: V3 {
        let base = color * intensity
        guard isNormalized else { return base }
        let invArea = 1 / max(1e-6, surfaceArea)
        return V3(
            min(1e9, base.x * invArea),
            min(1e9, base.y * invArea),
            min(1e9, base.z * invArea)
        )
    }

    /// Smooth cutoff radius used by rasterizers and perspective shadow maps.
    public var effectiveRasterRange: Float {
        if let range { return range }
        let peak = emittedRadiance.max()
        let area = max(0.05, surfaceArea)
        let raw = (peak * area / 0.005).squareRoot() + boundingRadius
        return min(500, max(8, raw.isFinite ? raw : 500))
    }

    /// First validation error message, or `nil` when valid.
    public var fault: String? {
        if !color.validRadiance {
            return "areaLight color must be linear RGB with each channel in 0...65504"
        }
        if !intensity.isFinite || !Self.intensityRange.contains(intensity) {
            return "areaLight intensity is \(intensity); expected 0...1e9"
        }
        if !width.isFinite || !Self.sizeRange.contains(width) {
            return "areaLight width is \(width); expected 0.001...1e4 m"
        }
        if !height.isFinite || !Self.sizeRange.contains(height) {
            return "areaLight height is \(height); expected 0.001...1e4 m"
        }
        if !radius.isFinite || !Self.sizeRange.contains(radius) {
            return "areaLight radius is \(radius); expected 0.001...1e4 m"
        }
        if let spread, !spread.isFinite || !Self.spreadRange.contains(spread) {
            return "areaLight spread is \(spread); expected 0.01...pi rad"
        }
        if let range, !range.isFinite || !Self.cutoffRange.contains(range) {
            return "areaLight range is \(range); expected 0.01...1e6 m"
        }
        if let shadowBias, !shadowBias.isFinite || !Self.shadowBiasRange.contains(shadowBias) {
            return "areaLight shadowBias is \(shadowBias); expected 0...0.1 m"
        }
        if let reason = LightLinking.fault(include: includeCollections, exclude: excludeCollections) {
            return "areaLight \(reason)"
        }
        return nil
    }

    public var isValid: Bool { fault == nil }

    public func validate(for entityID: String) throws {
        if let reason = fault {
            throw SceneError.invalidEntity(entityID, reason: reason)
        }
    }
}

/// World-space resolved `AreaLight` placed in a `RenderScene`.
public struct SceneAreaLight: Equatable, Sendable {
    public var id: String
    public var position: D3
    /// Unit local `+X` axis in world space.
    public var right: V3
    /// Unit local `+Y` axis in world space.
    public var up: V3
    /// Unit local `-Z` emission axis in world space (for `rectangle` and `disk`).
    public var forward: V3
    public var light: AreaLight

    public init(id: String, position: D3, right: V3 = V3(1, 0, 0), up: V3 = V3(0, 1, 0),
                forward: V3 = V3(0, 0, -1), light: AreaLight) {
        self.id = id
        self.position = position
        self.right = normalized(right)
        self.up = normalized(up)
        self.forward = normalized(forward)
        self.light = light
    }

    /// Resolve an entity's `AreaLight` into world space using its `Basis`.
    public init?(id: String, light: AreaLight, entity: Entity) {
        guard entity.position.inWorld, light.isValid else { return nil }
        let basis = Basis(entity)
        self.id = id
        self.position = entity.position
        self.right = normalized(V3(basis.x))
        self.up = normalized(V3(basis.y))
        self.forward = normalized(V3(-basis.z))
        self.light = light
    }

    /// Filter to active, valid, nonzero lights and deterministically select up to `AreaLight.maximumActive`.
    static func active(_ lights: [SceneAreaLight], to eye: D3) -> [SceneAreaLight] {
        let valid = lights.filter {
            $0.position.inWorld && $0.light.isValid && $0.light.isEnabled
                && $0.light.intensity > 0 && $0.light.color.max() > 0
        }
        let limit = AreaLight.maximumActive
        guard valid.count > limit else { return valid }
        var best = [(score: Double, index: Int)]()
        best.reserveCapacity(limit)
        for (i, item) in valid.enumerated() {
            let delta = item.position - eye
            let dist = max(0, delta.norm - Double(item.light.boundingRadius))
            let peak = Double(item.light.emittedRadiance.max())
            let area = Double(max(0.01, item.light.surfaceArea))
            let score = (peak * area) / (1 + dist * dist)
            let slot = best.firstIndex { $0.score < score || ($0.score == score && $0.index > i) } ?? best.count
            if slot == limit { continue }
            if best.count == limit { best.removeLast() }
            best.insert((score, i), at: slot)
        }
        return best.sorted { $0.index < $1.index }.map { valid[$0.index] }
    }
}

/// 16-byte-aligned packed area light (96 bytes) shared by CPU and Metal shaders.
/// Kept completely separate from `LocalLight` in `LightGrid.swift`.
struct PackedAreaLight: Sendable, BitwiseCopyable {
    static let shapeRectangle: Float = 0
    static let shapeDisk: Float = 1
    static let shapeSphere: Float = 2
    static let shapeTube: Float = 3

    static let flagTwoSided: UInt32 = 1 << 0
    static let flagVisibleInCamera: UInt32 = 1 << 1
    static let flagCastsPathShadow: UInt32 = 1 << 2
    static let flagHasExplicitRange: UInt32 = 1 << 3

    static let zero = PackedAreaLight(
        position: .zero, right: .zero, up: .zero, forward: .zero, radiance: .zero, params: .zero
    )

    /// `xyz` = camera-relative center (m), `w` = shape code (`0` rect, `1` disk, `2` sphere, `3` tube).
    let position: V4
    /// `xyz` = unit `+X`, `w` = half-width (`rect`/`tube`) or `radius` (`disk`/`sphere`).
    let right: V4
    /// `xyz` = unit `+Y`, `w` = half-height (`rect`) or `radius` (`disk`/`sphere`/`tube`).
    let up: V4
    /// `xyz` = unit `-Z` emission normal, `w` = `cos(spread * 0.5)` (`-2` when unclipped full hemisphere).
    let forward: V4
    /// `xyz` = effective linear RGB radiance `L`, `w` = `1 / range^2` (`0` = unclipped in path tracers).
    let radiance: V4
    /// `x` = surface area (`m^2`), `y` = flags bitmask, `z` = local shadow slot (`0...3` spot, `4...7` omni, or `-1`), `w` = shadow bias (m).
    let params: V4

    init(position: V4, right: V4, up: V4, forward: V4, radiance: V4, params: V4) {
        self.position = position
        self.right = right
        self.up = up
        self.forward = forward
        self.radiance = radiance
        self.params = params
    }

    init(_ item: SceneAreaLight, eye: D3, shadowSlot: Int, forRaster: Bool) {
        let l = item.light
        let shapeCode: Float
        let rx: Float
        let ry: Float
        switch l.shape {
        case .rectangle:
            shapeCode = Self.shapeRectangle
            rx = l.width * 0.5
            ry = l.height * 0.5
        case .disk:
            shapeCode = Self.shapeDisk
            rx = l.radius
            ry = l.radius
        case .sphere:
            shapeCode = Self.shapeSphere
            rx = l.radius
            ry = l.radius
        case .tube:
            shapeCode = Self.shapeTube
            rx = l.width * 0.5
            ry = l.radius
        }
        let rel = V3(item.position - eye)
        let cosHalf: Float
        if (l.shape == .rectangle || l.shape == .disk), let s = l.spread, s < Float.pi - 1e-4 {
            cosHalf = cosf(s * 0.5)
        } else {
            cosHalf = -2
        }
        let invRangeSq: Float
        if forRaster {
            let r = l.effectiveRasterRange
            invRangeSq = 1 / (r * r)
        } else if let r = l.range {
            invRangeSq = 1 / (r * r)
        } else {
            invRangeSq = 0
        }
        var flags: UInt32 = 0
        if l.isTwoSided { flags |= Self.flagTwoSided }
        if l.isVisibleInCamera { flags |= Self.flagVisibleInCamera }
        if l.castsPathShadow { flags |= Self.flagCastsPathShadow }
        if l.range != nil { flags |= Self.flagHasExplicitRange }
        position = V4(rel, shapeCode)
        right = V4(item.right, rx)
        up = V4(item.up, ry)
        forward = V4(item.forward, cosHalf)
        radiance = V4(l.emittedRadiance, invRangeSq)
        params = V4(max(1e-6, l.surfaceArea), Float(flags), Float(shadowSlot), l.resolvedShadowBias)
    }

    var center: V3 { V3(position.x, position.y, position.z) }
    var axisX: V3 { V3(right.x, right.y, right.z) }
    var axisY: V3 { V3(up.x, up.y, up.z) }
    var axisZ: V3 { V3(forward.x, forward.y, forward.z) }
    var color: V3 { V3(radiance.x, radiance.y, radiance.z) }
    var flags: UInt32 { UInt32(params.y) }
    var isTwoSided: Bool { (flags & Self.flagTwoSided) != 0 }
    var isVisibleInCamera: Bool { (flags & Self.flagVisibleInCamera) != 0 }
    var castsPathShadow: Bool { (flags & Self.flagCastsPathShadow) != 0 }
    var shadowSlot: Int { Int(params.z) }
    var shadowBias: Float { params.w }
    var area: Float { params.x }
    var invRangeSq: Float { radiance.w }
    var cosHalfSpread: Float { forward.w }
    var shapeCode: Int { Int(position.w + 0.5) }
}

/// Smooth angular beam falloff matching MSL `areaSpreadWeight`.
/// Returns 1 on the emission axis and smoothly fades to 0 at `cosHalfSpread`.
@inline(__always)
func areaSpreadWeight(_ cosTheta: Float, _ cosHalfSpread: Float) -> Float {
    if cosHalfSpread < -1 { return cosTheta > 0 ? 1 : 0 }
    if cosTheta <= cosHalfSpread { return 0 }
    let t = (cosTheta - cosHalfSpread) / max(1e-6, 1 - cosHalfSpread)
    return t * t * (3 - 2 * t)
}

/// Smooth squared-quartic distance cutoff matching MSL `areaRangeFade` and `EmitterMath`.
/// Returns 1 when `invRangeSq <= 0` (unclipped).
@inline(__always)
func areaRangeFade(_ d2: Float, _ invRangeSq: Float) -> Float {
    if invRangeSq <= 0 { return 1 }
    let part = d2 * invRangeSq
    if part >= 1 { return 0 }
    let fade = 1 - part * part
    return fade * fade
}

/// Perspective shadow tile descriptor packed in 16-byte vectors (80 bytes).
struct LocalShadowSlot: Sendable, BitwiseCopyable {
    static let zero = LocalShadowSlot(origin: .zero, right: .zero, up: .zero, forward: .zero, params: .zero)
    /// `xyz` = camera-relative light origin (m), `w` = near plane (m).
    let origin: V4
    /// `xyz` = unit right axis, `w` = `tan(halfFovX)`.
    let right: V4
    /// `xyz` = unit up axis, `w` = `tan(halfFovY)`.
    let up: V4
    /// `xyz` = unit forward axis (emission direction), `w` = far plane (m).
    let forward: V4
    /// `x` = atlas tile UV origin X (`0` or `0.5`), `y` = tile UV origin Y (`0` or `0.5`),
    /// `z` = bias (m), `w` = `1 / (far - near)`.
    let params: V4
}

/// Six-face omnidirectional cube shadow descriptor packed in 16-byte vectors (32 bytes).
/// Faces are packed as a 3x2 block of 512x512 tiles in the 4096x2048 local shadow atlas
/// using canonical axis-aligned `+X/-X/+Y/-Y/+Z/-Z` bases.
struct OmniShadowSlot: Sendable, BitwiseCopyable {
    static let zero = OmniShadowSlot(origin: .zero, params: .zero)
    /// `xyz` = camera-relative light origin (m), `w` = near plane (m).
    let origin: V4
    /// `x` = far plane (m), `y` = bias (m), `z` = `1 / (far - near)`, `w` = `tan(halfFov)` (> 1 for PCF border).
    let params: V4
}

/// Packed uniform block (2320 bytes, under Metal's 4 KB inline `setBytes` limit)
/// shared by Metal rasterizers and the Metal path tracer.
struct AreaLightUniforms: Sendable, BitwiseCopyable {
    private typealias SlotPack = (SIMD4<Int32>, SIMD4<Int32>, SIMD4<Int32>, SIMD4<Int32>,
                                  SIMD4<Int32>, SIMD4<Int32>, SIMD4<Int32>, SIMD4<Int32>)
    private typealias ShadowPack = (LocalShadowSlot, LocalShadowSlot, LocalShadowSlot, LocalShadowSlot)
    private typealias OmniPack = (OmniShadowSlot, OmniShadowSlot, OmniShadowSlot, OmniShadowSlot)
    private typealias LightBank = (PackedAreaLight, PackedAreaLight, PackedAreaLight, PackedAreaLight)
    private typealias LightPack = (LightBank, LightBank, LightBank, LightBank)
    private typealias PointLinkPack = (SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>,
                                       SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>)
    private typealias AreaLinkPack = (SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>)

    /// `x` = active area light count, `y` = `spotShadowCount | (omniShadowCount << 4)`,
    /// `z` = path-tracer point-light shadow bitmask (bit `i` set when `lights[i].castsShadow != false`),
    /// `w` = `1` when any active light uses collection-based light linking, else `0`.
    let counts: SIMD4<UInt32>
    /// 32 `Int32` raster shadow slot indices for `Frame.lights[0..<32]` (`-1` none, `0...3` spot, `4...7` omni).
    private let pointSlots: SlotPack
    /// Up to 4 perspective shadow tiles in the local shadow atlas.
    private let shadows: ShadowPack
    /// Up to 16 packed area lights.
    private let lights: LightPack
    /// Per-point-light link bitmask (`0` = unlinked, `1 << bit` = linked) matching `Draw.lightMask`.
    private let pointLinkMasks: PointLinkPack
    /// Per-area-light link bitmask (`0` = unlinked, `1 << bit` = linked) matching `Draw.lightMask`.
    private let areaLinkMasks: AreaLinkPack
    /// Up to 4 omnidirectional 6-face cube shadow descriptors (appended to keep prior offsets unchanged).
    private let omnis: OmniPack

    static let empty = AreaLightUniforms(
        areaLights: [], shadowSlots: [], pointShadowSlots: [], pointPathShadowMask: UInt32.max
    )

    init(areaLights: [PackedAreaLight], shadowSlots: [LocalShadowSlot],
         pointShadowSlots: [Int], pointPathShadowMask: UInt32,
         pointLinkBits: [UInt32] = [], areaLinkBits: [UInt32] = [],
         omniShadowSlots: [OmniShadowSlot] = []) {
        let hasLinks: UInt32 = (!pointLinkBits.isEmpty || !areaLinkBits.isEmpty) ? 1 : 0
        let spotCount = UInt32(min(shadowSlots.count, LocalShadowAtlas.maximumSlots))
        let omniCount = UInt32(min(omniShadowSlots.count, LocalShadowAtlas.maximumOmniSlots))
        counts = SIMD4<UInt32>(
            UInt32(min(areaLights.count, AreaLight.maximumActive)),
            spotCount | (omniCount << 4),
            pointPathShadowMask,
            hasLinks
        )
        func pSlot(_ i: Int) -> Int32 {
            i < pointShadowSlots.count ? Int32(pointShadowSlots[i]) : -1
        }
        func p4(_ base: Int) -> SIMD4<Int32> {
            SIMD4<Int32>(pSlot(base), pSlot(base + 1), pSlot(base + 2), pSlot(base + 3))
        }
        pointSlots = (p4(0), p4(4), p4(8), p4(12), p4(16), p4(20), p4(24), p4(28))
        func sSlot(_ i: Int) -> LocalShadowSlot {
            i < shadowSlots.count ? shadowSlots[i] : .zero
        }
        shadows = (sSlot(0), sSlot(1), sSlot(2), sSlot(3))
        func lItem(_ i: Int) -> PackedAreaLight {
            i < areaLights.count ? areaLights[i] : .zero
        }
        func l4(_ base: Int) -> LightBank {
            (lItem(base), lItem(base + 1), lItem(base + 2), lItem(base + 3))
        }
        lights = (l4(0), l4(4), l4(8), l4(12))
        func pl(_ i: Int) -> UInt32 { i < pointLinkBits.count ? pointLinkBits[i] : 0 }
        func pl4(_ base: Int) -> SIMD4<UInt32> { SIMD4<UInt32>(pl(base), pl(base + 1), pl(base + 2), pl(base + 3)) }
        pointLinkMasks = (pl4(0), pl4(4), pl4(8), pl4(12), pl4(16), pl4(20), pl4(24), pl4(28))
        func al(_ i: Int) -> UInt32 { i < areaLinkBits.count ? areaLinkBits[i] : 0 }
        func al4(_ base: Int) -> SIMD4<UInt32> { SIMD4<UInt32>(al(base), al(base + 1), al(base + 2), al(base + 3)) }
        areaLinkMasks = (al4(0), al4(4), al4(8), al4(12))
        func oSlot(_ i: Int) -> OmniShadowSlot {
            i < omniShadowSlots.count ? omniShadowSlots[i] : .zero
        }
        omnis = (oSlot(0), oSlot(1), oSlot(2), oSlot(3))
    }

    /// Build uniforms for the Metal path tracer (no raster shadow atlas slots).
    init(rayScene scene: RenderScene) {
        let eye = scene.camera.position
        let packed = scene.areaLights.prefix(AreaLight.maximumActive).map {
            PackedAreaLight($0, eye: eye, shadowSlot: -1, forRaster: false)
        }
        var mask: UInt32 = 0
        for (i, light) in scene.lights.prefix(32).enumerated() where light.castsShadow != false {
            mask |= 1 << UInt32(i)
        }
        self.init(areaLights: packed, shadowSlots: [], pointShadowSlots: [], pointPathShadowMask: mask,
                  pointLinkBits: scene.pointLightLinkBits, areaLinkBits: scene.areaLightLinkBits)
    }
}

/// Summary returned by `listAreaLights` and `Game.listAreaLights()`.
public struct AreaLightSummary: Codable, Equatable, Sendable {
    public let id: String
    public let position: D3
    public let right: V3
    public let up: V3
    public let direction: V3
    public let light: AreaLight
}

extension Game {
    /// List all entities carrying an `AreaLight`, sorted deterministically by entity ID.
    public func listAreaLights() -> [AreaLightSummary] {
        var result: [AreaLightSummary] = []
        for id in entities.keys.sorted() {
            guard let raw = entities[id], raw.areaLight != nil else { continue }
            guard let world = presentedEntity(id) ?? worldEntity(id),
                  let area = world.areaLight ?? raw.areaLight else { continue }
            let basis = Basis(world)
            result.append(AreaLightSummary(
                id: id,
                position: world.position,
                right: normalized(V3(basis.x)),
                up: normalized(V3(basis.y)),
                direction: normalized(V3(-basis.z)),
                light: area
            ))
        }
        return result
    }
}

extension RenderScene {
    /// Whether any active local light (`PointLight` or `AreaLight`) enables raster shadows.
    var hasLocalShadowCasters: Bool {
        if lights.contains(where: { $0.castsShadow == true && $0.intensity > 0 && $0.color.max() > 0 }) {
            return true
        }
        return areaLights.contains {
            $0.light.castsRasterShadow && $0.light.isEnabled && $0.light.intensity > 0 && $0.light.color.max() > 0
        }
    }
}
