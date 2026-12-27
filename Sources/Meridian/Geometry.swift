import Foundation

public typealias V2 = SIMD2<Float>
public typealias V3 = SIMD3<Float>
public typealias V4 = SIMD4<Float>
public typealias D3 = SIMD3<Double>

@inlinable public func dot(_ a: V3, _ b: V3) -> Float {
    a.x * b.x + a.y * b.y + a.z * b.z
}

@inlinable public func cross(_ a: V3, _ b: V3) -> V3 {
    V3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

@inlinable public func length(_ a: V3) -> Float { dot(a, a).squareRoot() }

@inlinable public func normalized(_ a: V3) -> V3 {
    let magnitude = length(a)
    return magnitude > 0 ? a / magnitude : .zero
}

@inlinable public func mix(_ a: V3, _ b: V3, _ t: Float) -> V3 { a + (b - a) * t }
@inlinable public func saturate(_ x: Float) -> Float { min(1, max(0, x)) }

extension D3 {
    var inWorld: Bool { abs(x) <= 1e13 && abs(y) <= 1e13 && abs(z) <= 1e13 }
}

public struct Camera: Codable, Sendable, Equatable {
    public var position: D3
    public var yaw, pitch, fovY, near, far: Float
    /// Vertical span in world metres. Nil keeps the perspective projection.
    public var orthographicHeight: Float?
    public var lens: CameraLens?
    /// Physical gate for a pinhole view. Does not enable aperture blur.
    public var pinholeSensorHeightMM: Float?
    /// Turn about the view axis in radians, counter-clockwise as seen by the
    /// camera. Nil is level; camera entities and imported views set it.
    public var roll: Float?

    public init(position: D3 = .zero, yaw: Float = 0, pitch: Float = 0,
                fovY: Float = 1.05, near: Float = 0.1, far: Float = 50_000, lens: CameraLens? = nil,
                orthographicHeight: Float? = nil) {
        self.position = position
        self.yaw = yaw
        self.pitch = pitch
        self.fovY = fovY
        self.orthographicHeight = orthographicHeight
        self.near = near
        self.far = far
        self.lens = lens
    }

    public var isValid: Bool {
        position.inWorld && yaw.isFinite && abs(pitch) <= .pi / 2 && (0.01...3.13).contains(fovY)
            && Self.heightRange.contains(orthographicHeight ?? 1)
            && (1...70).contains(pinholeSensorHeightMM ?? 24)
            && near >= 0.0001 && near < far && far <= 1e9 && lens?.isValid != false && (roll ?? 0).isFinite
    }

    public var forward: V3 {
        // Eliminate trig residue for exact plan and elevation views.
        if isOrthographic {
            if abs(pitch) == .pi / 2 { return V3(0, pitch > 0 ? 1 : -1, 0) }
            if abs(yaw) == .pi / 2 { return V3(sinf(yaw) * cosf(pitch), sinf(pitch), 0) }
        }
        return V3(sinf(yaw) * cosf(pitch), sinf(pitch), -cosf(yaw) * cosf(pitch))
    }
    public var right: V3 {
        let level = isOrthographic && abs(yaw) == .pi / 2 ? V3(0, 0, sinf(yaw)) : V3(cosf(yaw), 0, sinf(yaw))
        guard let roll, roll != 0 else { return level }
        return level * cosf(roll) + cross(level, forward) * sinf(roll)
    }
    public var up: V3 { cross(right, forward) }
}

public struct Vertex: Sendable {
    public var position, normal: V3
    public var uv: V2
    /// Surface-specific data in the eight spare bytes of a 48-byte vertex.
    /// Liquids store four normalized channels. Fine grooms store the length
    /// of one UV repeat along the strand in 1/8192 metre units. Forked bark
    /// stores a second set of coordinates and its weight; see `Fork`.
    @_spi(MeridianShaders) public var liquid = SIMD4<Int16>.zero

    @_spi(MeridianShaders) public var strandRepeat: Int16 {
        get { liquid.x }
        set { liquid.x = newValue }
    }

    public init(position: V3, normal: V3, uv: V2) {
        self.position = position
        self.normal = normal
        self.uv = uv
    }
}

public final class Mesh: Sendable {
    /// Immutable topology has its own identity. A skinned pose can change
    /// every vertex without uploading or validating the triangles again.
    public final class Topology: Sendable {
        private let stored: [UInt32]
        /// The paged triangles of a live mesh, read in place by the
        /// renderers. `indices` gathers them into one array on first use.
        let live: LiveFaces?
        public var indices: [UInt32] {
            _read {
                if let live { yield live.resolved.stored } else { yield stored }
            }
        }
        /// Three a triangle, without gathering a live mesh's pages.
        public var indexCount: Int { live?.indexCount ?? stored.count }
        /// Rows of two or three vertices describe the width of a fine hair.
        /// Retain that layout when the groom is posed or a face morphs.
        let strandColumns: Int
        /// One byte a triangle saying which of its sides are edges of the
        /// polygon it was cut from: bit 0 the side from its first corner to
        /// its second, bit 1 second to third, bit 2 third to first. Nil
        /// where the polygons are not known, and every side is drawn.
        /// Gathers the pages of a live mesh.
        var polygonEdges: [UInt8]? { live.map { $0.resolved.storedEdges } ?? storedEdges }
        private let storedEdges: [UInt8]?
        fileprivate init(_ indices: [UInt32], strandColumns: Int, polygonEdges: [UInt8]? = nil) {
            precondition(polygonEdges == nil || polygonEdges!.count * 3 == indices.count)
            stored = indices
            live = nil
            self.strandColumns = strandColumns
            storedEdges = polygonEdges
        }

        init(live: LiveFaces) {
            stored = []
            self.live = live
            strandColumns = 0
            storedEdges = nil
        }
    }
    private let stored: [Vertex]
    /// The pages of a live mesh at one moment. The renderers read them in
    /// place; `vertices` gathers them into one array on first use.
    let live: LiveSnapshot?
    public var vertices: [Vertex] {
        _read {
            if let live { yield live.resolved.stored } else { yield stored }
        }
    }
    public let topology: Topology
    /// Optional raster alternatives, from finest to coarsest. The vertices
    /// and indices on this mesh always describe the original surface.
    public let detailLevels: [GeometryDetailLevel]
    private let partition: RasterPartition?
    /// Bounds of each run of 256 triangles. A live mesh makes its own from
    /// the bounds of its pages, on first use.
    var rasterPartition: RasterPartition? { live?.partition ?? partition }
    public var indices: [UInt32] {
        _read { yield topology.indices }
    }
    /// Counts that do not gather the pages of a live mesh into one array.
    public var vertexCount: Int { live?.vertexCount ?? stored.count }
    public var indexCount: Int { topology.indexCount }
    public let radius: Float
    public let bounds: (low: V3, high: V3)
    let digestBox = DigestBox()

    private static func extent(of vertices: [Vertex]) -> (Float, (V3, V3)) {
        var r: Float = 0
        var low = vertices.first?.position ?? .zero, high = low
        for v in vertices {
            let p = v.position
            r = max(r, dot(p, p))
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        return (r.squareRoot(), (low, high))
    }

    public convenience init(vertices: [Vertex], indices: [UInt32]) {
        self.init(vertices: vertices, indices: indices, strandColumns: 0)
    }

    init(vertices: [Vertex], indices: [UInt32], strandColumns: Int, polygonEdges: [UInt8]? = nil) {
        precondition(indices.count.isMultiple(of: 3) && indices.allSatisfy { Int($0) < vertices.count })
        precondition(strandColumns == 0 || ((2...3).contains(strandColumns) && vertices.count.isMultiple(of: strandColumns)))
        stored = vertices
        live = nil
        topology = Topology(indices, strandColumns: strandColumns, polygonEdges: polygonEdges)
        detailLevels = []
        partition = nil
        (radius,bounds) = Self.extent(of: vertices)
    }

    public init(deforming source: Mesh, vertices: [Vertex]) {
        precondition(source.vertexCount == vertices.count)
        stored = vertices
        live = nil
        topology = source.topology.live?.resolved ?? source.topology
        detailLevels = []
        partition = nil
        (radius,bounds) = Self.extent(of: vertices)
    }

    init(sharing source: Mesh, detailLevels: [GeometryDetailLevel], partition: RasterPartition) {
        stored = source.vertices
        live = nil
        topology = source.topology.live?.resolved ?? source.topology
        radius = source.radius
        bounds = source.bounds
        self.detailLevels = detailLevels
        self.partition = partition
    }

    /// A live mesh at one moment. Nothing is copied or measured again: the
    /// pages carry their own bounds.
    init(live: LiveSnapshot, topology: Topology) {
        stored = []
        self.live = live
        self.topology = topology
        detailLevels = []
        partition = nil
        radius = live.radius
        bounds = live.bounds
    }

    /// The pages of a live mesh gathered into plain arrays, already checked.
    init(gathered vertices: [Vertex], topology: Topology, radius: Float,
         bounds: (low: V3, high: V3), partition: RasterPartition?) {
        stored = vertices
        live = nil
        self.topology = topology
        detailLevels = []
        self.partition = partition
        self.radius = radius
        self.bounds = bounds
    }

    /// The triangles of a live mesh gathered into one array.
    static func gatheredTopology(_ indices: [UInt32], polygonEdges: [UInt8]?) -> Topology {
        Topology(indices, strandColumns: 0, polygonEdges: polygonEdges)
    }
}

public enum SurfaceKind: Int, Sendable, Codable {
    case standard, terrain, water, foliage, skin, hair, rain, fabric, eye, liquid, glass, whitewater

    public var castsShadow: Bool { self != .water && self != .rain && self != .liquid && self != .glass && self != .whitewater }
}

/// Author-facing profiles. Terrain and water use specialized geometry channels
/// and are generated by the landscape system.
public enum ShadingModel: String, Codable, Sendable, CaseIterable {
    case standard, foliage, skin, hair, fabric, eye, glass

    var kind: SurfaceKind {
        switch self {
        case .standard: .standard
        case .foliage: .foliage
        case .skin: .skin
        case .hair: .hair
        case .fabric: .fabric
        case .eye: .eye
        case .glass: .glass
        }
    }
}

public struct Material: Sendable {
    public var shader: ShaderProgram?
    var shaderRelief: ShaderRelief?
    public var color: V3
    public var metallic, roughness: Float
    public var emission: V3
    public var albedo, normalMap: Texture2D?
    public var kind: SurfaceKind
    /// Linear occlusion, roughness and metalness. Alpha masks scatter or sheen.
    public var orm: Texture2D?
    public var alphaCutoff: Float
    /// Linear colour whose texels scale `emission`; values above 1 keep their
    /// range. Without a map the whole surface emits `emission`.
    public var emissionMap: Texture2D?
    /// Whether the real-time renderers light the scene from this surface's
    /// emission. Off, it only glows there. Path tracers always carry its light.
    public var emissionLight = true
    /// Opt in to a recessed iris under the eye's clear surface. The color
    /// map must use a planar disk centered at (0.5, 0.5), in UV units.
    public var irisRadius: Float?
    /// Optional principled PBR BSDF layer fields. When all are `nil`, renderers
    /// execute the unchanged standard path. See `VisualMaterial` for ranges.
    public var specular: Float?
    public var specularTint: V3?
    public var ior: Float?
    public var clearcoat: Float?
    public var clearcoatRoughness: Float?
    public var sheen: Float?
    public var sheenRoughness: Float?
    public var sheenTint: V3?
    public var transmission: Float?
    public var attenuationColor: V3?
    public var attenuationDistance: Float?
    public var thinWalled: Bool?
    public var subsurface: Float?
    public var subsurfaceRadius: V3?
    public var subsurfaceScale: Float?
    public var opacity: Float?
    public var anisotropy: Float?
    public var anisotropyRotation: Float?
    public var energyCompensation: Bool?
    public var clearcoatMap, sheenMap, transmissionMap, opacityMap: Texture2D?
    /// A depth-averaged basin has one interface. A closed particle shell
    /// can have a second water-to-air crossing around a droplet or a jet.
    @_spi(MeridianShaders) public var liquidIsOpen = false
    /// Angular rates of the four finite-liquid capillary bands, in radians/s.
    @_spi(MeridianShaders) public var liquidFrequencies = V4(19.1, 29.9, 46, 81.8)
    @_spi(MeridianShaders) public var liquidStrength = V4(repeating: 1)
    /// Surface retention, material porosity and moving contact-plane slot.
    @_spi(MeridianShaders) public internal(set) var basinResponse = V3(0.87,0.018,0)

    /// How a box mapping that fades between its directions reads the maps.
    /// Nil where the mesh's coordinates are all there is to it.
    @_spi(MeridianShaders) public internal(set) var boxBlend: BoxBlend?

    /// Whether the mesh's vertices carry a second set of coordinates in
    /// their spare bytes, read as well as the first and mixed by weight, as
    /// the bark of a growth does at its forks. See `Vertex.Fork`.
    @_spi(MeridianShaders) public internal(set) var forked = false

    @_spi(MeridianShaders) public var corneaRadius: Float {
        guard kind == .eye, albedo != nil, let irisRadius, irisRadius > 0, irisRadius <= 0.5 else { return 0 }
        return irisRadius
    }

    @_spi(MeridianShaders) public var isRainStreak: Bool { kind == .rain && emission == .zero }

    /// Whether any optional principled BSDF layer field is explicitly set.
    public var hasPrincipledLayers: Bool {
        specular != nil || specularTint != nil || ior != nil
            || clearcoat != nil || clearcoatRoughness != nil
            || sheen != nil || sheenRoughness != nil || sheenTint != nil
            || transmission != nil || attenuationColor != nil || attenuationDistance != nil || thinWalled != nil
            || subsurface != nil || subsurfaceRadius != nil || subsurfaceScale != nil
            || opacity != nil
            || anisotropy != nil || anisotropyRotation != nil || energyCompensation != nil
            || hasPrincipledMaps
    }

    var hasPrincipledMaps: Bool {
        clearcoatMap != nil || sheenMap != nil || transmissionMap != nil || opacityMap != nil
    }

    /// Whether any principled layer differs from its neutral default and affects shading.
    public var isPrincipledActive: Bool { principledFlags != 0 }

    /// Whether Metal rasterizers route this draw to the standalone principled pipeline.
    var usesPrincipledRaster: Bool {
        principledFlags != 0 && kind != .glass && kind != .water && kind != .liquid
    }

    /// Whether the rasterizers must draw this surface in the translucent backdrop pass.
    var isPrincipledTranslucent: Bool {
        guard kind != .water && kind != .liquid && kind != .glass && kind != .whitewater && kind != .rain else { return false }
        let hasTrans = (transmission ?? (transmissionMap != nil ? 1 : 0)) > 0
        return (opacity ?? 1) < 0.999 || opacityMap != nil || (hasTrans && metallic < 1)
    }

    /// Whether shadow maps include this surface. Matches `kind.castsShadow` whenever
    /// `opacity` and `transmission` are unset.
    var castsShadow: Bool {
        guard kind.castsShadow else { return false }
        if (opacity ?? 1) < 0.5 { return false }
        if (transmission ?? 0) > 0.5 && metallic < 0.5 { return false }
        return true
    }

    /// Whether path-tracer shadow rays pass partially through this surface instead of blocking outright.
    var hasTransparentShadow: Bool {
        let hasTrans = (transmission ?? (transmissionMap != nil ? 1 : 0)) > 0
        return (opacity ?? 1) < 1 || opacityMap != nil || (hasTrans && metallic < 1)
    }

    /// Compact bitmask of active principled layers shared by CPU and Metal.
    /// Zero guarantees the legacy shading path runs without extra reads.
    var principledFlags: UInt32 {
        var f: UInt32 = 0
        let allowVolume = kind != .glass && kind != .water && kind != .liquid
        if (specular != nil && specular != 1)
            || (specularTint != nil && specularTint != V3(repeating: 1))
            || (ior != nil && ior != 1.5) { f |= 1 }
        let effCoat = clearcoat ?? (clearcoatMap != nil ? 1 : 0)
        if effCoat > 0 { f |= 2 }
        let effSheen = sheen ?? (sheenMap != nil ? 1 : 0)
        if effSheen > 0 { f |= 4 }
        let effTrans = allowVolume ? (transmission ?? (transmissionMap != nil ? 1 : 0)) : 0
        if effTrans > 0 { f |= 8 }
        if (subsurface ?? 0) > 0 && allowVolume { f |= 16 }
        if (opacity ?? 1) < 1 || opacityMap != nil { f |= 32 }
        if thinWalled == true { f |= 64 }
        if (anisotropy ?? 0) > 0 { f |= 128 }
        if energyCompensation == true { f |= 256 }
        if clearcoatMap != nil && effCoat > 0 { f |= 512 }
        if sheenMap != nil && effSheen > 0 { f |= 1024 }
        if transmissionMap != nil && effTrans > 0 { f |= 2048 }
        if opacityMap != nil { f |= 4096 }
        // Keep 0 when only thinWalled is set without transmission or subsurface.
        if f == 64 { f = 0 }
        return f
    }

    /// Compare all principled BSDF layer fields for cache invalidation.
    func samePrincipled(as other: Material) -> Bool {
        shader == other.shader && specular == other.specular && specularTint == other.specularTint && ior == other.ior
            && clearcoat == other.clearcoat && clearcoatRoughness == other.clearcoatRoughness
            && sheen == other.sheen && sheenRoughness == other.sheenRoughness && sheenTint == other.sheenTint
            && transmission == other.transmission && attenuationColor == other.attenuationColor
            && attenuationDistance == other.attenuationDistance && thinWalled == other.thinWalled
            && subsurface == other.subsurface && subsurfaceRadius == other.subsurfaceRadius
            && subsurfaceScale == other.subsurfaceScale && opacity == other.opacity
            && anisotropy == other.anisotropy && anisotropyRotation == other.anisotropyRotation
            && energyCompensation == other.energyCompensation
            && clearcoatMap === other.clearcoatMap && sheenMap === other.sheenMap
            && transmissionMap === other.transmissionMap && opacityMap === other.opacityMap
    }

    /// Overlay non-nil principled layer fields from a resolved `VisualMaterial`.
    public mutating func applyLayers(from look: VisualMaterial, textures: [String: Texture2D] = [:]) {
        if let v = look.specular { specular = v }
        if let v = look.specularTint { specularTint = v }
        if let v = look.ior { ior = v }
        if let v = look.clearcoat { clearcoat = v }
        if let v = look.clearcoatRoughness { clearcoatRoughness = v }
        if let v = look.sheen { sheen = v }
        if let v = look.sheenRoughness { sheenRoughness = v }
        if let v = look.sheenTint { sheenTint = v }
        if let v = look.transmission { transmission = v }
        if let v = look.attenuationColor { attenuationColor = v }
        if let v = look.attenuationDistance { attenuationDistance = v }
        if let v = look.thinWalled { thinWalled = v }
        if let v = look.subsurface { subsurface = v }
        if let v = look.subsurfaceRadius { subsurfaceRadius = v }
        if let v = look.subsurfaceScale { subsurfaceScale = v }
        if let v = look.opacity { opacity = v }
        if let v = look.anisotropy { anisotropy = v }
        if let v = look.anisotropyRotation { anisotropyRotation = v }
        if let v = look.energyCompensation { energyCompensation = v }
        if let k = look.clearcoatMap, let t = textures[k] { clearcoatMap = t }
        if let k = look.sheenMap, let t = textures[k] { sheenMap = t }
        if let k = look.transmissionMap, let t = textures[k] { transmissionMap = t }
        if let k = look.opacityMap, let t = textures[k] { opacityMap = t }
    }

    public init(color: V3 = V3(repeating: 1), metallic: Float = 0, roughness: Float = 0.7,
                emission: V3 = .zero, albedo: Texture2D? = nil, normalMap: Texture2D? = nil,
                kind: SurfaceKind = .standard, orm: Texture2D? = nil, alphaCutoff: Float = 0, irisRadius: Float? = nil,
                emissionMap: Texture2D? = nil,
                specular: Float? = nil, specularTint: V3? = nil, ior: Float? = nil,
                clearcoat: Float? = nil, clearcoatRoughness: Float? = nil,
                sheen: Float? = nil, sheenRoughness: Float? = nil, sheenTint: V3? = nil,
                transmission: Float? = nil, attenuationColor: V3? = nil, attenuationDistance: Float? = nil,
                thinWalled: Bool? = nil, subsurface: Float? = nil, subsurfaceRadius: V3? = nil,
                subsurfaceScale: Float? = nil, opacity: Float? = nil,
                anisotropy: Float? = nil, anisotropyRotation: Float? = nil, energyCompensation: Bool? = nil,
                clearcoatMap: Texture2D? = nil, sheenMap: Texture2D? = nil,
                transmissionMap: Texture2D? = nil, opacityMap: Texture2D? = nil) {
        self.emissionMap = emissionMap
        self.color = color
        self.metallic = metallic
        self.roughness = roughness
        self.emission = emission
        self.albedo = albedo
        self.normalMap = normalMap
        self.kind = kind
        self.orm = orm
        self.alphaCutoff = alphaCutoff
        self.irisRadius = irisRadius
        self.specular = specular
        self.specularTint = specularTint
        self.ior = ior
        self.clearcoat = clearcoat
        self.clearcoatRoughness = clearcoatRoughness
        self.sheen = sheen
        self.sheenRoughness = sheenRoughness
        self.sheenTint = sheenTint
        self.transmission = transmission
        self.attenuationColor = attenuationColor
        self.attenuationDistance = attenuationDistance
        self.thinWalled = thinWalled
        self.subsurface = subsurface
        self.subsurfaceRadius = subsurfaceRadius
        self.subsurfaceScale = subsurfaceScale
        self.opacity = opacity
        self.anisotropy = anisotropy
        self.anisotropyRotation = anisotropyRotation
        self.energyCompensation = energyCompensation
        self.clearcoatMap = clearcoatMap
        self.sheenMap = sheenMap
        self.transmissionMap = transmissionMap
        self.opacityMap = opacityMap
    }
}

public struct Draw: Sendable {
    var geometryGroup: GeometryDrawGroup?
    public let mesh: Mesh
    public let material: Material
    /// Translation relative to the camera, never a global float coordinate.
    public let offset, scale: V3
    public let yaw: Float
    /// Directional diffuse light in scaled object space, shared by both raster views.
    public internal(set) var irradiance: Irradiance?
    /// Cryptomatte hash of the owning entity ID, or 0 for terrain, water and effects.
    public internal(set) var object: UInt32 = 0
    /// Light-linking visibility bitmask (default `.max` receives every linked light).
    public var lightMask: UInt32 = .max
    /// How a modeling view shows this draw in place of its material. Nil draws it as the scene does.
    public var display: ModelingDisplay?
    /// The runs of indices of a live mesh that one view can see, where
    /// that is not all of them. Set by `RenderScene.visibleDraws`.
    var spans: [Range<Int>]?
    let cosine, sine: Float

    public init(mesh: Mesh, material: Material, offset: V3, scale: V3 = V3(repeating: 1), yaw: Float = 0,
                lightMask: UInt32 = .max) {
        if let relief = material.shaderRelief {
            self.mesh = relief.displaced(mesh)
            var resolved = material
            resolved.shaderRelief = nil // Replacing or exporting this draw must not displace twice.
            self.material = resolved
        } else {
            self.mesh = mesh
            self.material = material
        }
        self.offset = offset
        self.scale = scale
        self.yaw = yaw
        self.lightMask = lightMask
        cosine = cosf(yaw)
        sine = sinf(yaw)
    }

    /// The same draw of another mesh, with everything a renderer was told about it.
    func replacing(mesh: Mesh) -> Draw {
        var draw = Draw(mesh: mesh, material: material, offset: offset, scale: scale, yaw: yaw, lightMask: lightMask)
        draw.irradiance = irradiance
        draw.object = object
        draw.display = display
        draw.geometryGroup = geometryGroup
        return draw
    }

    func rotate(_ p: V3) -> V3 {
        V3(p.x * cosine - p.z * sine, p.y, p.x * sine + p.z * cosine)
    }

    func unrotate(_ p: V3) -> V3 {
        V3(p.x * cosine + p.z * sine, p.y, p.z * cosine - p.x * sine)
    }

    public func transform(_ local: V3) -> V3 { rotate(local * scale) + offset }
    public func transformNormal(_ local: V3) -> V3 { normalized(rotate(local / scale)) }
    var radius: Float { mesh.radius * max(abs(scale.x), abs(scale.y), abs(scale.z)) }
}

public struct RenderScene: Sendable {
    public internal(set) var worldFrame: WorldFrame?
    public let camera: Camera
    public let draws: [Draw]
    public var sunDirection, sunColor: V3
    public var fogDensity: Float
    public let allDraws: [Draw]
    /// Tolerance for static mesh simplification in raster pixels. Zero
    /// forces the original mesh, including in reflection and shadow passes.
    public var geometryError: Float = 1
    /// Recurrent assets to keep available across cuts even when their
    /// geometry leaves the view. An empty list restores normal eviction.
    public var residentTextures: [Texture2D] = []
    /// A possible next view for streaming only. Never used for drawing,
    /// reflection, lighting, simulation or listener placement.
    var upcomingCamera: Camera?
    /// A known return view can be prepared while the last shot is running.
    var returnCamera: Camera?
    /// Optional working set for sampled textures in the Metal rasterizers.
    /// Nil uploads the original mip chains with no footprint selection.
    public var textureBudgetMiB: Int?
    public var imageLighting: ImageLighting?
    /// The most lights the real-time renderers make of emitting surfaces,
    /// up to `EmitterLights.most`. Zero leaves emitters as a glow.
    public var emitterBudget = 32
    public var shadowRadius: Float?
    /// Optional camera-relative center for the near shadow volume, in meters.
    public var shadowCenter: V3?
    public var effects: SceneEffects?
    public var cloudCover: Float = 0
    public var flash: Float = 0
    public var ocean: Ocean?
    var terrainWaterRate: Float = 1
    /// The gravity-driven material clock is separate from wind drift and
    /// the measured world-space velocities in a breaker’s return chart.
    @_spi(MeridianShaders) public var waterTime: Float { time * (ocean?.waveRate ?? terrainWaterRate) }
    var shoreline: ShoreChart?
    @_spi(MeridianShaders) public internal(set) var oceanContact: Texture2D? {
        get { shoreline?.data }
        set { shoreline = newValue.map { ShoreChart($0) } }
    }
    var basinFilm: BasinFilm?
    @_spi(MeridianShaders) public var shorelineAtlas: Texture2D? { basinFilm?.texture ?? shoreline?.atlas }
    @_spi(MeridianShaders) public var basinControls: V4 {
        guard let basinFilm else { return .zero }
        return V4(basinFilm.header,Float(camera.position.y-basinFilm.eyeY))
    }
    public var skin: SkinSettings?
    /// Active heterogeneous smoke, fire, and static fog volumes (camera-relative, up to 8).
    public var volumes: [RenderVolume] = []
    /// Active deterministic instanced particle batches (camera-relative; empty for path tracers when expanded to `draws`).
    public var particles: [ParticleBatch] = []
    var shelters: [WeatherShelter] = []
    var bloomEnabled: Bool { effects?.bloom ?? (waterLevel != nil) }
    public let time: Float
    public let lights: [PointLight]
    /// Up to `AreaLight.maximumActive` (16) resolved analytic area lights in world space.
    public var areaLights: [SceneAreaLight] = []
    /// Per-active-point-light link bit (`0` = unlinked, `1 << bit` = linked). Empty when unused.
    public internal(set) var pointLightLinkBits: [UInt32] = []
    /// Per-active-area-light link bit (`0` = unlinked, `1 << bit` = linked). Empty when unused.
    public internal(set) var areaLightLinkBits: [UInt32] = []
    /// `true` when at least one active light specifies collection-based light linking.
    public var hasLightLinking: Bool { !pointLightLinkBits.isEmpty || !areaLightLinkBits.isEmpty }
    public let waterLevel: Double?
    public let weather: Weather?
    public let cloudOffset: V2
    /// Accumulated cloud offset, precipitation and surface wetness.
    public var climateUniform: V4 {
        V4(cloudOffset.x, cloudOffset.y, weather?.rain ?? 0, weather?.wetness ?? 0)
    }
    public private(set) var clipBelowWater = false

    public init(camera: Camera, draws: [Draw], sunDirection: V3 = normalized(V3(-0.45, 0.55, -0.65)),
                sunColor: V3 = V3(5.5, 4.5, 3.2), fogDensity: Float = 0.0007,
                time: Float = 0, lights: [PointLight] = [], waterLevel: Double? = nil, weather: Weather? = nil,
                cloudOffset: V2? = nil) {
        self.allDraws = draws
        self.time = time
        self.waterLevel = waterLevel
        self.weather = weather
        let speed = weather.map { V2($0.wind.x, $0.wind.z) * 0.003 } ?? V2(0.012, 0.004)
        self.cloudOffset = cloudOffset ?? speed * time
        self.lights = PointLight.active(lights, to: camera.position)
        self.camera = camera
        self.sunDirection = sunDirection
        self.sunColor = sunColor
        self.fogDensity = fogDensity
        let forward = camera.forward, up = camera.up
        let slope = camera.verticalExtent
        let normalLength: Float = camera.isOrthographic ? 1 : (1 + slope * slope).squareRoot()
        self.draws = draws.filter { draw in
            let z = dot(draw.offset, forward), r = draw.radius
            return z + r >= camera.near && z - r <= camera.far
                && abs(dot(draw.offset, up)) <= (camera.isOrthographic ? slope : z * slope) + r * normalLength
        }
    }

    /// Reflect the eye and pitch, not the world. Renderers flip the projected Y coordinate
    /// when sampling this pass and clip fragments below the water plane.
    public func reflection() -> RenderScene? {
        guard let level = waterLevel, !clipBelowWater, camera.position.y > level, ocean?.reflections != false,
              draws.contains(where: { $0.material.kind == .water }) else { return nil }
        var mirror = camera
        mirror.position.y = 2 * level - camera.position.y
        mirror.pitch = -camera.pitch
        let displacement = V3(camera.position - mirror.position)
        let reflected = allDraws.compactMap { draw -> Draw? in
            guard draw.material.kind != .water else { return nil }
            var copy = Draw(mesh: draw.mesh, material: draw.material, offset: draw.offset + displacement,
                            scale: draw.scale, yaw: draw.yaw, lightMask: draw.lightMask)
            copy.irradiance = draw.irradiance
            copy.display = draw.display
            return copy
        }
        var scene = RenderScene(camera: mirror, draws: reflected, sunDirection: sunDirection,
                                sunColor: sunColor, fogDensity: fogDensity, time: time, lights: lights,
                                waterLevel: level, weather: weather, cloudOffset: cloudOffset)
        scene.clipBelowWater = true
        scene.geometryError = geometryError
        scene.textureBudgetMiB = textureBudgetMiB
        scene.imageLighting = imageLighting
        scene.emitterBudget = emitterBudget
        scene.shadowRadius = shadowRadius
        scene.shadowCenter = shadowCenter.map { $0 + displacement }
        scene.effects = effects
        scene.cloudCover = cloudCover
        scene.flash = flash
        scene.ocean = ocean
        scene.terrainWaterRate = terrainWaterRate
        scene.shoreline = shoreline
        scene.basinFilm = basinFilm
        scene.skin = skin
        scene.shelters = shelters.map { $0.shifted(by: displacement) }
        if !volumes.isEmpty { scene.volumes = volumes.map { $0.shifted(by: displacement) } }
        if !particles.isEmpty { scene.particles = particles.map { $0.shifted(by: displacement) } }
        scene.areaLights = areaLights
        scene.pointLightLinkBits = pointLightLinkBits
        scene.areaLightLinkBits = areaLightLinkBits
        return scene
    }

    /// Pass the actual raster height for the same geometry selection used
    /// by the rasterizers. Omit it for the full-resolution source draws.
    public func visibleDraws(aspect: Float, height: Int? = nil) -> [Draw] {
        let forward = camera.forward, right = camera.right
        let halfY = camera.verticalExtent, slope = halfY * aspect
        let normalLength: Float = camera.isOrthographic ? 1 : (1 + slope * slope).squareRoot()
        let pixels = height ?? 0
        let pixelSlope = pixels > 0 ? 2 * halfY * geometryError / Float(pixels) : 0
        var result: [Draw] = []
        result.reserveCapacity(draws.count)
        for draw in draws where abs(dot(draw.offset, right)) <= (camera.isOrthographic ? slope : dot(draw.offset, forward) * slope) + draw.radius * normalLength {
            if pixels > 0 && draw.mesh.rasterPartition != nil {
                if let visible = draw.rasterDetail(camera: camera, slopes: V2(slope, halfY), pixelSlope: pixelSlope) {
                    result.append(visible.windowed(camera: camera, slopes: V2(slope, halfY)).modelingReady)
                }
            } else {
                result.append(draw.modelingReady)
            }
        }
        return result
    }
}
