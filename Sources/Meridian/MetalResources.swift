#if canImport(MetalKit)
import Accelerate
import MetalKit

struct MetalFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@inline(__always)
func gpuDuration(start: CFTimeInterval, end: CFTimeInterval) -> Double? {
    guard start > 0, end.isFinite, start.isFinite, end >= start else { return nil }
    return end - start
}

// Immutable assets are keyed by identity, not by filename. Keeping the source alive
// prevents address reuse; dropping unused entries each frame bounds terrain residency.
struct MetalCache<Asset: AnyObject, Resource> {
    private final class Entry {
        let asset: Asset
        let resource: Resource
        var visible = true

        init(_ asset: Asset, _ resource: Resource) {
            self.asset = asset
            self.resource = resource
        }
    }

    private var entries = [ObjectIdentifier: Entry]()

    func contains(_ asset: Asset) -> Bool {
        entries[ObjectIdentifier(asset)] != nil
    }

    mutating func resource(for asset: Asset, make: (Asset) throws -> Resource) rethrows -> Resource {
        let key = ObjectIdentifier(asset)
        if let entry = entries[key] {
            entry.visible = true
            return entry.resource
        }
        let value = try make(asset)
        entries[key] = Entry(asset, value)
        return value
    }

    mutating func endFrame() {
        // Submitted command buffers retain resources until the GPU finishes with them.
        for (key, entry) in entries {
            if entry.visible { entry.visible = false }
            else { entries[key] = nil }
        }
    }
}

struct MetalMesh {
    let vertices: any MTLBuffer
    let indices: any MTLBuffer
    /// A tint a vertex, where a live mesh carries them.
    var tints: (any MTLBuffer)? = nil
    /// A byte a triangle saying which sides are polygon edges, where known.
    var edges: (any MTLBuffer)? = nil

    fileprivate static func upload<T>(_ values: [T], device: any MTLDevice) throws -> any MTLBuffer {
        try values.withUnsafeBytes { bytes in
            guard let data = bytes.baseAddress, bytes.count <= device.maxBufferLength,
                  let buffer = device.makeBuffer(bytes: data, length: bytes.count, options: .storageModeShared)
            else { throw MetalFailure("Cannot upload mesh buffer (\(bytes.count) bytes)") }
            return buffer
        }
    }

    static func descriptor() -> MTLVertexDescriptor {
        let layout = MTLVertexDescriptor()
        layout.attributes[0].format = .float3
        layout.attributes[0].offset = MemoryLayout<Vertex>.offset(of: \.position)!
        layout.attributes[1].format = .float3
        layout.attributes[1].offset = MemoryLayout<Vertex>.offset(of: \.normal)!
        layout.attributes[2].format = .float2
        layout.attributes[2].offset = MemoryLayout<Vertex>.offset(of: \.uv)!
        layout.attributes[3].format = .short4Normalized
        layout.attributes[3].offset = MemoryLayout<Vertex>.offset(of: \.liquid)!
        layout.layouts[0].stride = MemoryLayout<Vertex>.stride
        return layout
    }
}

/// One set belongs to one Metal 4 submission slot. A slot can refill its
/// buffers only after the preceding submission on that slot has completed.
final class MetalPoseBuffers {
    private var buffers = MetalCache<Mesh.Topology, any MTLBuffer>()
    private var writers = [ObjectIdentifier: Mesh]()

    func vertices(for mesh: Mesh, device: any MTLDevice) throws -> (any MTLBuffer)? {
        let id = ObjectIdentifier(mesh.topology)
        // Another actor in this submission can use the very same topology.
        // Give it separate immutable storage instead of overwriting the first.
        if let prior = writers[id], prior !== mesh { return nil }
        let buffer = try buffers.resource(for: mesh.topology) { _ in
            let size = mesh.vertexCount * MemoryLayout<Vertex>.stride
            guard size <= device.maxBufferLength,
                  let value = device.makeBuffer(length: size, options: [.storageModeShared, .cpuCacheModeWriteCombined])
            else { throw MetalFailure("Cannot allocate posed vertices") }
            return value
        }
        if writers[id] == nil {
            writers[id] = mesh
            mesh.vertices.withUnsafeBytes { bytes in
                buffer.contents().copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
            }
        }
        return buffer
    }

    func endFrame() {
        writers.removeAll(keepingCapacity: true)
        buffers.endFrame()
    }
}

struct MetalGeometryCache {
    private var meshes = MetalCache<Mesh, MetalMesh>()
    private var faces = MetalCache<Mesh.Topology, any MTLBuffer>()
    private var sides = MetalCache<Mesh.Topology, any MTLBuffer>()

    /// A byte a triangle naming its polygon sides, for a plain mesh that knows them.
    mutating func edges(for mesh: Mesh, device: any MTLDevice) throws -> (any MTLBuffer)? {
        guard !mesh.isLive, let known = mesh.topology.polygonEdges, !known.isEmpty else { return nil }
        return try sides.resource(for: mesh.topology) { _ in try MetalMesh.upload(known, device: device) }
    }

    /// `live` holds the copies of live meshes for the submission being
    /// recorded. Without it a live mesh is uploaded whole, as any other.
    mutating func resource(for mesh: Mesh, device: any MTLDevice, poses: MetalPoseBuffers? = nil,
                           live: MetalLiveBuffers? = nil) throws -> MetalMesh {
        if let live, let copy = try live.resource(for: mesh, device: device) { return copy }
        // Only changing vertices on a known topology need streamed storage.
        // Stable objects still share one immutable allocation across slots.
        let moving = poses != nil && faces.contains(mesh.topology) && !meshes.contains(mesh)
        let index = try faces.resource(for: mesh.topology) { try MetalMesh.upload($0.indices, device: device) }
        if moving, let vertices = try poses?.vertices(for: mesh, device: device) {
            return MetalMesh(vertices: vertices, indices: index)
        }
        return try meshes.resource(for: mesh) {
            try MetalMesh(vertices: MetalMesh.upload($0.vertices, device: device), indices: index)
        }
    }

    mutating func endFrame() {
        meshes.endFrame()
        faces.endFrame()
        sides.endFrame()
    }
}

/// Pending transfers are private to the cache. A texture is published to
/// a draw only after every row of every requested mip has been written.
struct MetalTextureUpload {
    let texture: any MTLTexture
    let asset: Texture2D
    let baseMip: Int
    private var mip: Int
    private var row = 0
    var complete: Bool { mip == asset.levels.count }

    init(_ asset: Texture2D, device: any MTLDevice, baseMip: Int = 0) throws {
        self.asset = asset
        self.baseMip = baseMip
        mip = baseMip
        let base = asset.levels[baseMip]
        let format: MTLPixelFormat
        switch base.storage {
        case .rgba8(_, let sRGB): format = sRGB ? .rgba8Unorm_srgb : .rgba8Unorm
        case .gray16: format = .r16Unorm
        case .linear: format = .rgba16Float
        case .tiled(let pages): format = pages.sRGB ? .rgba8Unorm_srgb : .rgba8Unorm
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: base.width, height: base.height, mipmapped: asset.levels.count > baseMip+1
        )
        if format == .r16Unorm {
            descriptor.swizzle = MTLTextureSwizzleChannels(red: .red, green: .red, blue: .red, alpha: .one)
        }
        descriptor.usage = .shaderRead
        guard base.width <= 16384, base.height <= 16384, let value = device.makeTexture(descriptor: descriptor)
        else { throw MetalFailure("Cannot allocate texture (\(base.width)×\(base.height))") }
        texture = value
    }

    /// Whole rows only. A small shared scratch block bounds peak conversion
    /// memory even for the first visible frame of a linear 8K texture.
    @discardableResult mutating func advance(limit: Int = .max) throws -> Int {
        guard !complete else { return 0 }
        var total = 0
        var scratch: UnsafeMutableRawPointer?
        defer { scratch?.deallocate() }
        let block = min(limit, 8 << 20, asset.levels[mip].metalBytes)
        while !complete {
            let level = asset.levels[mip], stride = level.metalBytes / level.height
            var rows = min(level.height-row, (limit-total)/stride)
            if case .linear = level.storage { rows = min(rows,block/stride) }
            if rows == 0 { break }
            let region = MTLRegionMake2D(0,row,level.width,rows)
            let target = mip-baseMip, offset = row*stride
            func copy(_ bytes: UnsafeRawBufferPointer) {
                texture.replace(region:region,mipmapLevel:target,
                                withBytes:bytes.baseAddress! + offset,bytesPerRow:stride)
            }
            switch level.storage {
            case .rgba8(let values, _): values.withUnsafeBytes(copy)
            case .gray16(let values): values.withUnsafeBytes(copy)
            case .tiled(let pages):
                pages.rows.withUnsafeBytes(copy)
            case .linear(let values):
                if scratch == nil { scratch = .allocate(byteCount:block,alignment:64) }
                // vImage also supports Intel Macs without Swift.Float16.
                try values.withUnsafeBytes { bytes in
                    let w = vImagePixelCount(level.width * 4), h = vImagePixelCount(rows)
                    var src = vImage_Buffer(data:UnsafeMutableRawPointer(mutating:bytes.baseAddress! + offset*2),
                                            height:h,width:w,rowBytes:stride*2)
                    var dst = vImage_Buffer(data:scratch,height:h,width:w,rowBytes:stride)
                    guard vImageConvert_PlanarFtoPlanar16F(&src,&dst,0) == kvImageNoError else {
                        throw MetalFailure("Cannot encode half-float texture")
                    }
                    texture.replace(region:region,mipmapLevel:target,withBytes:scratch!,bytesPerRow:stride)
                }
            }
            total += rows*stride
            row += rows
            if row == level.height { row = 0; mip += 1 }
        }
        return total
    }
}

func metalTexture(_ asset: Texture2D, device: any MTLDevice, baseMip: Int = 0) throws -> any MTLTexture {
    var upload = try MetalTextureUpload(asset,device:device,baseMip:baseMip)
    try upload.advance()
    return upload.texture
}

private let shadowResolution = 2048
private let autoFarShadowResolution = 1024

func metalTarget(_ format: MTLPixelFormat, width: Int, height: Int,
                 device: any MTLDevice, usage: MTLTextureUsage) throws -> any MTLTexture {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: format, width: width, height: height, mipmapped: false
    )
    descriptor.storageMode = .private
    descriptor.usage = usage.union(.renderTarget)
    guard let texture = device.makeTexture(descriptor: descriptor)
    else { throw MetalFailure("Cannot allocate \(width)×\(height) Metal render target") }
    return texture
}

func metalShadowMap(device: any MTLDevice, size: Int = shadowResolution) throws -> any MTLTexture {
    try metalTarget(.depth32Float, width: size, height: size, device: device, usage: .shaderRead)
}

/// A directional shadow travels along the sun axis. A plane through
/// the eye parallel to that axis can reject a caster only when the whole
/// receiver frustum lies on the other side. The mirror has its own eye.
private struct ShadowReceivers {
    let main: [V4]
    let reflected: [V4]?

    init(camera: Camera, mirror: Camera?, sun: V3, aspect: Float) {
        func planes(_ view: Camera) -> [V4] {
            let origin = V3(view.position-camera.position)
            let y = tanf(0.5 * view.fovY)
            let w = view.right * (y*aspect), h = view.up * y, f = view.forward
            let rays = [f-w-h, f+w-h, f+w+h, f-w+h]
            var result = [V4]()
            for ray in rays {
                let edge = cross(ray, sun)
                guard dot(edge,edge) > 1e-8 else { continue }
                var n = normalized(edge)
                if dot(n,f) < 0 { n = -n }
                guard abs(dot(n,sun)) <= 1e-6 else { continue }
                // Only the extreme rays bound the projection. When the
                // sun axis passes through the frustum it may have no edge.
                let low = dot(n,f) - abs(dot(n,w)) - abs(dot(n,h))
                guard low >= -1e-5 else { continue }
                let slack = (1e-5 + max(0,-low))*view.far
                result.append(V4(n,slack-dot(origin,n)))
            }
            return result
        }
        main = planes(camera)
        reflected = mirror.map(planes)
    }

    func includes(_ draw: Draw, padding: Float) -> Bool {
        // A long merged deck or rail may have its pivot far from the
        // visible geometry. Use the support of its oriented mesh bounds.
        let bounds = draw.mesh.bounds
        let center = draw.transform((bounds.low+bounds.high)*0.5)
        let half = pointwiseMax(draw.scale,-draw.scale) * (bounds.high-bounds.low)*0.5
        let margin = padding + 0.00002*draw.radius
        func inside(_ plane: V4) -> Bool {
            let n = V3(plane.x,plane.y,plane.z), local = draw.unrotate(n)
            let radius = dot(half,pointwiseMax(local,-local))
            return dot(center,n) + plane.w >= -(radius+margin)
        }
        return main.allSatisfy(inside) || reflected?.allSatisfy(inside) == true
    }
}

// Project in camera-relative space, but snap the light-space center to a fixed world
// texel grid in Double. The mirrored view uses the very same depth map and origin.
private struct ShadowVolume {
    let x, y, z: V3
    let center: V3
    let halfWidth, halfDepth: Float

    init(scene: RenderScene, cascade: ShadowCascade, x: V3, y: V3, z: V3, resolution: Int = shadowResolution) {
        self.x = x
        self.y = y
        self.z = z
        halfWidth = cascade.halfWidth
        halfDepth = cascade.halfDepth
        let focus = cascade.focus(camera: scene.camera, explicitRadius: scene.shadowRadius)
        let world = scene.camera.position + D3(focus)
        let texel = 2 * Double(halfWidth) / Double(resolution)
        func snap(_ axis: V3) -> Float {
            let p = world * D3(axis)
            return Float((p.x + p.y + p.z).remainder(dividingBy: texel))
        }
        center = focus - x * snap(x) - y * snap(y)
    }

    func includes(_ draw: Draw) -> Bool {
        let p = draw.offset - center, radius = draw.radius
        return abs(dot(p, x)) <= halfWidth + radius && abs(dot(p, y)) <= halfWidth + radius
            && dot(p, z) >= -(halfDepth + radius)
    }
}

// Shared with MSL. The lights and screen masks fit in a single inline
// constant block, also used by secondary ray hits outside the camera view.
struct FrameUniforms {
    private let right, up, forward, sun, radiance, origin, effects, viewport: V4
    /// Invert cameraClip's finite reverse-Z projection after rasterization.
    var inverseDepth: V2 { V2(1/forward.w-1/sun.w,1/sun.w) }
    private var shadowX, shadowY, shadowZ: V4
    private let farX, farY, farZ, climate, optics: V4
    private let storm, sea, skin, shafts, probeGain, probeOptions: V4
    private let diffuse: (V4, V4, V4, V4, V4, V4, V4, V4, V4)
    private typealias Bank = (LocalLight, LocalLight, LocalLight, LocalLight, LocalLight, LocalLight, LocalLight, LocalLight)
    private typealias Row = SIMD16<UInt32>
    private let lights: (Bank, Bank, Bank, Bank)
    private let grid: (Row, Row, Row, Row, Row, Row, Row, Row, Row)
    private typealias Shelter = (V4, V4, V4)
    private let shelters: (Shelter, Shelter, Shelter, Shelter)

    init(rayScene scene: RenderScene, width: Int, height: Int) {
        let aspect = Float(width) / Float(height)
        let layout = scene.shadowCascades(aspect: aspect)
        let shadow = ShadowVolume(scene: scene, cascade: layout.near, x: layout.x, y: layout.y, z: layout.z)
        self.init(scene, aspect: aspect, width: width, height: height,
                  shadow: shadow, eye: scene.camera.position, hasReflection: scene.waterLevel != nil)
    }

    fileprivate init(_ scene: RenderScene, aspect: Float, width: Int, height: Int,
                     shadow: ShadowVolume, wide: ShadowVolume? = nil, eye: D3, hasReflection: Bool) {
        let camera = scene.camera, position = camera.position
        let extent = tanf(camera.fovY * 0.5)
        right = V4(camera.right, extent * aspect)
        up = V4(camera.up, extent)
        forward = V4(camera.forward, camera.near)
        sun = V4(shadow.z, camera.far)
        radiance = V4(scene.sunColor, scene.fogDensity)
        origin = V4(Float(position.x.truncatingRemainder(dividingBy: 4096)), Float(position.y),
                    Float(position.z.truncatingRemainder(dividingBy: 4096)), scene.time)
        effects = V4(Float(position.y - (scene.waterLevel ?? 0)), scene.clipBelowWater ? 1 : 0,
                     hasReflection ? 1 : 0, Float(scene.lights.count))
        viewport = V4(1 / Float(width), 1 / Float(height), 2 * shadow.halfWidth / Float(shadowResolution),
                      scene.effects.map { tanf($0.sunAngle) } ?? -1)
        climate = scene.climateUniform
        storm = V4(scene.cloudCover, scene.flash, scene.weather?.wind.x ?? 0, scene.weather?.wind.z ?? 0)
        sea = scene.ocean?.shaderControls ?? .zero
        skin = scene.skinUniform
        shafts = scene.shaftUniform
        optics = scene.camera.opticalParameters(height: height)
        let axis = scene.ocean?.detailAxis ?? .zero
        // The unused alpha lanes hold the ocean axis and water clock.
        let waterTime = scene.waterTime
        let basin = scene.basinControls
        if let lighting = scene.imageLighting {
            probeGain = V4(lighting.gain, lighting.lastLevel)
            probeOptions = V4(lighting.cosine, lighting.sine, lighting.sky.background, lighting.sky.blur)
            let c = lighting.probe.diffuse
            diffuse = (V4(c[0], lighting.sky.horizon ?? 0), V4(c[1], axis.x), V4(c[2], axis.y), V4(c[3], waterTime), V4(c[4], basin.x),
                       V4(c[5], basin.y), V4(c[6], basin.z), V4(c[7], basin.w), V4(c[8], 0))
        } else {
            probeGain = V4(0, 0, 0, -1)
            probeOptions = .zero
            diffuse = (.zero, V4(0, 0, 0, axis.x), V4(0, 0, 0, axis.y), V4(0, 0, 0, waterTime),
                       V4(0,0,0,basin.x), V4(0,0,0,basin.y), V4(0,0,0,basin.z), V4(0,0,0,basin.w), .zero)
        }
        let center = shadow.center - V3(position - eye)
        shadowX = V4(shadow.x, -dot(center, shadow.x)) / shadow.halfWidth
        shadowY = V4(shadow.y, -dot(center, shadow.y)) / shadow.halfWidth
        shadowZ = V4(shadow.z, shadow.halfDepth - dot(center, shadow.z)) / (2 * shadow.halfDepth)
        if let wide {
            let p = wide.center - V3(position - eye)
            farX = V4(wide.x, -dot(p, wide.x)) / wide.halfWidth
            farY = V4(wide.y, -dot(p, wide.y)) / wide.halfWidth
            farZ = V4(wide.z, wide.halfDepth - dot(p, wide.z)) / (2 * wide.halfDepth)
        } else {
            farX = .zero; farY = .zero; farZ = .zero
        }
        let masks = LightGrid(scene, aspect: aspect).masks
        func row(_ i: Int) -> Row { Row(masks[(i * 16)..<(i * 16 + 16)]) }
        grid = (row(0), row(1), row(2), row(3), row(4), row(5), row(6), row(7), row(8))
        shelters = (scene.shelterRows(0), scene.shelterRows(1), scene.shelterRows(2), scene.shelterRows(3))
        let off = LocalLight(PointLight(position: .zero, intensity: 0), eye: .zero)
        func item(_ i: Int) -> LocalLight { i < scene.lights.count ? LocalLight(scene.lights[i], eye: position) : off }
        func bank(_ i: Int) -> Bank {
            (item(i), item(i + 1), item(i + 2), item(i + 3), item(i + 4), item(i + 5), item(i + 6), item(i + 7))
        }
        lights = (bank(0), bank(8), bank(16), bank(24))
    }

    var wideProjection: Self {
        var result = self
        result.shadowX = farX; result.shadowY = farY; result.shadowZ = farZ
        return result
    }
}

struct ObjectUniforms {
    private let offset, scale, color, emission, inverseScale, material: V4
    private let chartOrigin, chartDensity, chartSize: V4
    /// The emitter lights fitted to this draw, which it takes no light from.
    private let lights: V4

    init(_ draw: Draw, strandGrade: V4? = nil, behindGlass: Bool = false, own: UInt32 = 0) {
        let m = draw.material
        lights = V4(Float(own & 0xffff), Float(own >> 16), 0, 0)
        offset = V4(draw.offset, cosf(draw.yaw))
        scale = V4(draw.scale, sinf(draw.yaw))
        color = V4(m.color, m.metallic)
        emission = V4(m.emission, m.roughness)
        inverseScale = V4(V3(repeating: 1) / draw.scale, m.normalMap == nil ? 0 : 1)
        let gi = draw.irradiance
        // Whitewater is excluded from GI. Its fourth lane flags the rear
        // half of a split draw, where the nearest window clips the spray.
        material = V4(Float(m.kind.rawValue), m.alphaCutoff, m.orm == nil ? 0 : 1, behindGlass ? -1 : gi?.strength ?? 0)
        // The strand pass runs after the lens and applies the same vignette
        // and saturation. The irradiance chart uses only XYZ of these vectors.
        if m.kind == .standard || m.kind == .terrain {
            chartOrigin = V4(gi?.origin ?? .zero,m.basinResponse.x)
            chartDensity = V4(gi?.density ?? .zero,m.basinResponse.y)
            chartSize = V4(gi?.size ?? .zero,m.basinResponse.z)
        } else {
            let profile = m.hasLiquidMaps ? 1 : m.kind == .eye ? m.corneaRadius : Float(draw.mesh.topology.strandColumns)
            chartOrigin = m.kind == .liquid ? V4(m.liquidIsOpen ? 1 : 0, 0, 0, profile) : V4(gi?.origin ?? .zero, profile)
            chartDensity = m.kind == .liquid ? m.liquidFrequencies : V4(gi?.density ?? .zero, strandGrade?.z ?? 0)
            chartSize = m.kind == .liquid ? m.liquidStrength : V4(gi?.size ?? .zero, strandGrade?.w ?? 1)
        }
    }
}

struct MetalFrame {
    let main: FrameUniforms
    let optics, grade: V4?
    let reflection: FrameUniforms?
    let draws, reflectedDraws, casters, overlays, oceans, liquids, closedLiquids, whitewater, panes: [Draw]
    let foamOrder: WhitewaterOrder
    var hasTransmission: Bool { !oceans.isEmpty || !liquids.isEmpty || !whitewater.isEmpty || !panes.isEmpty }
    var keepDepth: Bool { !overlays.isEmpty || grade != nil || !modeled.isEmpty }
    /// The draws of the main view a modeling view changes, each with its look.
    let modeled: [(draw: Draw, look: ModelingLook)]
    let distantCasters: [Draw]?
    let distantResolution: Int
    let residentTextures: [Texture2D]
    let upcomingTextures: [Texture2D]
    let textureDemand: TextureDemand?
    let panorama, shoreline: Texture2D?
    let reflectionWidth, reflectionHeight: Int
    /// The scene's emitting surfaces as lights, and as a mirrored view sees them.
    let emitters: MetalEmitters
    let reflectedEmitters: MetalEmitters?

    init(_ scene: RenderScene, width: Int, height: Int) {
        precondition(scene.camera.isValid)
        let aspect = Float(width) / Float(height)
        let visible = scene.visibleDraws(aspect: aspect, height: height)
        // Each fine strand needs its own circle of confusion, independent
        // of the depth of the sky, skin or shoulder seen through its edges.
        let strands = Self.strands(in: visible, forward: scene.camera.forward)
        // The wind sea reads the actual submerged surfaces from opaque HDR.
        // Legacy water stays in the opaque pass, with no scene-color copy.
        let readsBed = scene.ocean.map { $0.hasCoastalSurface && scene.camera.position.y > $0.level } ?? false
        let seas = readsBed ? visible.filter { $0.material.kind == .water } : []
        oceans = seas
        let waterVolumes = visible.filter { $0.material.kind == .liquid }
        liquids = waterVolumes
        closedLiquids = waterVolumes.filter { !$0.material.liquidIsOpen }
        let foam = Draw.whitewater(in: visible, forward: scene.camera.forward)
        whitewater = foam
        let windows = visible.filter { $0.material.kind == .glass }
        panes = windows
        foamOrder = WhitewaterOrder(sheets: foam, panes: windows, camera: scene.camera)
        // A modeling view is drawn over the opaque surfaces, so rain falls after it.
        let delayRain = scene.camera.lens != nil || !seas.isEmpty || !waterVolumes.isEmpty || !windows.isEmpty || !strands.isEmpty || !foam.isEmpty
            || visible.contains { $0.display != nil }
        overlays = delayRain ? strands + visible.filter { $0.material.isRainStreak } : []
        draws = overlays.isEmpty && seas.isEmpty && waterVolumes.isEmpty && windows.isEmpty && foam.isEmpty ? visible :
            visible.filter {
                $0.metalLayer == .opaque && $0.material.kind != .liquid && $0.material.kind != .glass
                    && !(readsBed && $0.material.kind == .water)
            }
        modeled = Self.modeled(draws)
        residentTextures = scene.residentTextures
        upcomingTextures = scene.upcomingTextures(aspect: aspect)
        panorama = scene.imageLighting?.probe.panorama
        shoreline = scene.shorelineAtlas
        optics = scene.camera.needsOpticalPass(draws, height: height) ? scene.camera.opticalParameters(height: height) : nil
        grade = scene.effects?.cameraParameters(scene.camera, height: height)
        let mirror = visible.contains { $0.material.kind == .water } ? scene.reflection() : nil
        let scale = min(0.5, 1024 / Float(max(width, height)))
        reflectionWidth = max(1, Int((Float(width) * scale).rounded()))
        reflectionHeight = max(1, Int((Float(height) * scale).rounded()))
        let layout = scene.shadowCascades(aspect: aspect)
        let shadow = ShadowVolume(scene: scene, cascade: layout.near, x: layout.x, y: layout.y, z: layout.z)
        let receivers = ShadowReceivers(camera: scene.camera, mirror: mirror?.camera, sun: shadow.z, aspect: aspect)
        // Include the receiver normal bias, the full blocker search disk
        // (30 * 11/8 texels), and the linear comparison footprint.
        let nearPad: Float = 0.005 + 46 * (2 * shadow.halfWidth / Float(shadowResolution))
        let wide: ShadowVolume?
        if let farCascade = layout.far, scene.sunColor != .zero {
            let isExplicit = scene.effects?.farShadowRadius != nil
            let resolution = isExplicit ? shadowResolution : autoFarShadowResolution
            let volume = ShadowVolume(scene: scene, cascade: farCascade, x: layout.x, y: layout.y, z: layout.z,
                                      resolution: resolution)
            let texel = 2 * volume.halfWidth / Float(resolution)
            let minSize = (isExplicit ? 0.5 : 1.0) * texel
            let farPad: Float = 0.005 + 6 * texel
            let list: [Draw] = scene.allDraws.compactMap {
                guard $0.material.kind.castsShadow && $0.metalLayer != .strand &&
                    $0.mesh.indexCount > 0 && $0.radius >= minSize && volume.includes($0)
                    && receivers.includes($0, padding: farPad) else { return nil }
                return scene.shadowCaster($0, texel: texel)
            }
            if !list.isEmpty || isExplicit {
                wide = volume
                distantCasters = list
                distantResolution = resolution
            } else {
                wide = nil
                distantCasters = nil
                distantResolution = 0
            }
        } else {
            wide = nil
            distantCasters = nil
            distantResolution = 0
        }
        casters = scene.sunColor == .zero ? [] : scene.allDraws.compactMap {
            guard $0.material.kind.castsShadow && $0.metalLayer != .strand && $0.mesh.indexCount > 0 && shadow.includes($0)
                && receivers.includes($0, padding: nearPad) else { return nil }
            return scene.shadowCaster($0, texel: 2 * shadow.halfWidth / Float(shadowResolution))
        }
        main = FrameUniforms(scene, aspect: aspect, width: width, height: height,
                             shadow: shadow, wide: wide, eye: scene.camera.position, hasReflection: mirror != nil)
        emitters = MetalEmitters(scene, aspect: aspect, shadows: true)
        reflectedEmitters = mirror.map { MetalEmitters($0, aspect: aspect, shadows: false) }
        if let mirror {
            reflection = FrameUniforms(mirror, aspect: aspect, width: reflectionWidth, height: reflectionHeight,
                                       shadow: shadow, wide: wide, eye: scene.camera.position, hasReflection: false)
            // Thin glass transmits the reflected scene without another framebuffer copy.
            let reflected = mirror.visibleDraws(aspect: aspect, height: reflectionHeight).filter { $0.material.kind != .glass }
            let fine = Self.strands(in: reflected, forward: mirror.camera.forward)
            let spray = Draw.whitewater(in: reflected, forward: mirror.camera.forward)
            reflectedDraws = fine.isEmpty && spray.isEmpty ? reflected :
                reflected.filter { $0.metalLayer != .strand && $0.metalLayer != .whitewater } + spray + fine
        } else {
            reflection = nil
            reflectedDraws = []
        }
        if let limit = scene.textureBudgetMiB {
            var demand = TextureDemand(budgetMiB: limit)
            for map in residentTextures { demand.pin(map) }
            demand.pin(panorama)
            demand.pin(shoreline)
            for caster in casters where caster.material.alphaCutoff > 0 { demand.pin(caster.material.albedo) }
            for caster in distantCasters ?? [] where caster.material.alphaCutoff > 0 { demand.pin(caster.material.albedo) }
            for view in emitters.views {
                for caster in view.casters where caster.material.alphaCutoff > 0 { demand.pin(caster.material.albedo) }
            }
            demand.include(visible, camera: scene.camera, height: height)
            if let mirror { demand.include(reflectedDraws, camera: mirror.camera, height: reflectionHeight) }
            textureDemand = demand
        } else { textureDemand = nil }
    }
}

struct MetalTargets {
    let color: any MTLTexture
    let depth: any MTLTexture

    init(color: any MTLTexture, depth: any MTLTexture) {
        self.color = color
        self.depth = depth
    }

    init(width: Int, height: Int, device: any MTLDevice, colorUsage: MTLTextureUsage = []) throws {
        color = try metalTarget(.rgba16Float, width: width, height: height, device: device,
                                usage: colorUsage.union(.shaderRead))
        depth = try metalTarget(.depth32Float, width: width, height: height, device: device, usage: .shaderRead)
    }
}

/// A 16K half-float image can exceed the device's maximum buffer length. Keep each
/// band independent on the GPU, then decode directly into its final rows on the CPU.
struct MetalReadback {
    struct Band {
        let y, height, rowBytes: Int
        let buffer: any MTLBuffer
        let target: (any MTLTexture)?
    }

    let width, height: Int
    let filtered: Bool
    let bands: [Band]

    init(device: any MTLDevice, width: Int, height: Int, filtered: Bool) throws {
        self.width = width
        self.height = height
        self.filtered = filtered
        let linear = filtered && device.supportsFamily(.apple1)
        let alignment = linear ? max(256, device.minimumLinearTextureAlignment(for: .rgba16Float)) : 256
        let rowBytes = (width * 8 + alignment - 1) & ~(alignment - 1)
        let rows = min(device.maxBufferLength, 256 * 1024 * 1024) / rowBytes
        var bands = [Band]()
        for y in stride(from: 0, to: height, by: rows) {
            let count = min(rows, height - y)
            guard let buffer = device.makeBuffer(length: rowBytes * count, options: .storageModeShared)
            else { throw MetalFailure("Cannot allocate Metal HDR readback") }
            let target: (any MTLTexture)?
            if linear {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .rgba16Float, width: width, height: count, mipmapped: false
                )
                descriptor.storageMode = .shared
                descriptor.usage = .renderTarget
                guard let texture = buffer.makeTexture(descriptor: descriptor, offset: 0, bytesPerRow: rowBytes)
                else { throw MetalFailure("Cannot render into Metal HDR readback") }
                target = texture
            } else if filtered {
                // Macs without Apple GPU family support cannot render to a linear texture.
                target = try metalTarget(.rgba16Float, width: width, height: count, device: device, usage: [])
            } else {
                target = nil
            }
            bands.append(Band(y: y, height: count, rowBytes: rowBytes, buffer: buffer, target: target))
        }
        self.bands = bands
    }

    func image() throws -> HDRFrame {
        // SIMD3<Float> has a 16-byte stride; the unused fourth lane absorbs alpha.
        let pixels = try [V3](unsafeUninitializedCapacity: width * height) { values, count in
            let w = vImagePixelCount(width * 4)
            for band in bands {
                let h = vImagePixelCount(band.height)
                var src = vImage_Buffer(data: band.buffer.contents(), height: h, width: w, rowBytes: band.rowBytes)
                var dst = vImage_Buffer(data: values.baseAddress! + band.y * width, height: h, width: w,
                                        rowBytes: width * 16)
                guard vImageConvert_Planar16FtoPlanarF(&src, &dst, 0) == kvImageNoError
                else { throw MetalFailure("Cannot decode half-float render target") }
                count += band.height * width
            }
        }
        return HDRFrame(width: width, height: height, pixels: pixels)
    }
}
#endif
