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

    mutating func touch(_ asset: Asset) {
        entries[ObjectIdentifier(asset)]?.visible = true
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

    mutating func touch(_ mesh: Mesh) {
        guard !mesh.isLive else { return }
        meshes.touch(mesh)
        faces.touch(mesh.topology)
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
            guard !view.isOrthographic else { return [] }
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

    func includes(_ draw: Draw, padding: Float, obb: DrawOBB? = nil) -> Bool {
        minSlack(draw, obb: obb) >= -(padding + 0.00002 * draw.radius)
    }

    @inline(__always)
    func minSlack(_ draw: Draw, obb: DrawOBB? = nil) -> Float {
        // A long merged deck or rail may have its pivot far from the
        // visible geometry. Use the support of its oriented mesh bounds.
        let center: V3, half: V3
        if let obb {
            center = obb.center
            half = obb.half
        } else {
            let bounds = draw.mesh.bounds
            center = draw.transform((bounds.low + bounds.high) * 0.5)
            half = pointwiseMax(draw.scale, -draw.scale) * (bounds.high - bounds.low) * 0.5
        }
        func slack(_ planes: [V4]) -> Float {
            var best = Float.infinity
            for plane in planes {
                let n = V3(plane.x, plane.y, plane.z), local = draw.unrotate(n)
                let radius = dot(half, pointwiseMax(local, -local))
                let s = dot(center, n) + plane.w + radius
                if s < best { best = s }
            }
            return best
        }
        let mainSlack = slack(main)
        if let reflected { return max(mainSlack, slack(reflected)) }
        return mainSlack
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
    var inverseDepth: V2 {
        // A negative slope encodes linear reverse Z, positive encodes reciprocal Z.
        diffuse.8.w != 0 ? V2(forward.w - sun.w, sun.w) : V2(1/forward.w-1/sun.w,1/sun.w)
    }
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
        let extent = camera.verticalExtent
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
        // The last diffuse alpha is unused by lighting. Share the mode with
        // all Metal stages without changing the constant buffer layout.
        let parallel: Float = camera.isOrthographic ? 1 : 0
        let waterTime = scene.waterTime
        let basin = scene.basinControls
        if let lighting = scene.imageLighting {
            probeGain = V4(lighting.gain, lighting.lastLevel)
            probeOptions = V4(lighting.cosine, lighting.sine, lighting.sky.background, lighting.sky.blur)
            let c = lighting.probe.diffuse
            diffuse = (V4(c[0], lighting.sky.horizon ?? 0), V4(c[1], axis.x), V4(c[2], axis.y), V4(c[3], waterTime), V4(c[4], basin.x),
                       V4(c[5], basin.y), V4(c[6], basin.z), V4(c[7], basin.w), V4(c[8], parallel))
        } else {
            probeGain = V4(0, 0, 0, -1)
            probeOptions = .zero
            diffuse = (.zero, V4(0, 0, 0, axis.x), V4(0, 0, 0, axis.y), V4(0, 0, 0, waterTime),
                       V4(0,0,0,basin.x), V4(0,0,0,basin.y), V4(0,0,0,basin.z), V4(0,0,0,basin.w), V4(0,0,0,parallel))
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

    func farVolumeKey(resolution: Int) -> DistantShadowCache.VolumeKey {
        DistantShadowCache.VolumeKey(farX: farX, farY: farY, farZ: farZ, resolution: resolution)
    }
}

/// Tracks the distant shadow cascade's static and dynamic casters so stationary
/// or mostly-stationary frames skip re-rendering unchanged distant casters.
///
/// Frame 1 renders every caster into the distant shadow map and records their keys.
/// When the projection and resolution match on the next frame, draws unchanged
/// from the previous frame are kept as a static base (rendered once into a private
/// copy and blitted before the remaining dynamic casters). Dropped or replaced
/// meshes and textures are released immediately on the frame they leave.
struct DistantShadowCache {
    struct VolumeKey: Equatable {
        let x, y, z: SIMD4<UInt32>
        let resolution: Int

        init(farX: V4, farY: V4, farZ: V4, resolution: Int) {
            x = SIMD4(farX.x.bitPattern, farX.y.bitPattern, farX.z.bitPattern, farX.w.bitPattern)
            y = SIMD4(farY.x.bitPattern, farY.y.bitPattern, farY.z.bitPattern, farY.w.bitPattern)
            z = SIMD4(farZ.x.bitPattern, farZ.y.bitPattern, farZ.z.bitPattern, farZ.w.bitPattern)
            self.resolution = resolution
        }
    }

    struct CasterKey: Hashable {
        let mesh: Mesh
        let albedo: Texture2D?
        let ox, oy, oz, sx, sy, sz, yaw, cutoff: UInt32

        init(_ draw: Draw) {
            mesh = draw.mesh
            albedo = draw.material.alphaCutoff > 0 ? draw.material.albedo : nil
            ox = draw.offset.x.bitPattern; oy = draw.offset.y.bitPattern; oz = draw.offset.z.bitPattern
            sx = draw.scale.x.bitPattern; sy = draw.scale.y.bitPattern; sz = draw.scale.z.bitPattern
            yaw = draw.yaw.bitPattern
            cutoff = draw.material.alphaCutoff.bitPattern
        }

        @inline(__always)
        static func isEligible(_ draw: Draw) -> Bool {
            !draw.mesh.isLive && draw.spans == nil
                && !(draw.material.alphaCutoff > 0 && draw.material.albedo?.isLive == true)
        }

        @inline(__always)
        func matches(_ draw: Draw) -> Bool {
            mesh === draw.mesh
                && cutoff == draw.material.alphaCutoff.bitPattern
                && ox == draw.offset.x.bitPattern
                && oy == draw.offset.y.bitPattern
                && oz == draw.offset.z.bitPattern
                && sx == draw.scale.x.bitPattern
                && sy == draw.scale.y.bitPattern
                && sz == draw.scale.z.bitPattern
                && yaw == draw.yaw.bitPattern
                && (draw.material.alphaCutoff <= 0 || albedo === draw.material.albedo)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.mesh === rhs.mesh && lhs.albedo === rhs.albedo
                && lhs.ox == rhs.ox && lhs.oy == rhs.oy && lhs.oz == rhs.oz
                && lhs.sx == rhs.sx && lhs.sy == rhs.sy && lhs.sz == rhs.sz
                && lhs.yaw == rhs.yaw && lhs.cutoff == rhs.cutoff
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(ObjectIdentifier(mesh))
            if let albedo { hasher.combine(ObjectIdentifier(albedo)) }
            hasher.combine(ox); hasher.combine(oy); hasher.combine(oz)
            hasher.combine(sx); hasher.combine(sy); hasher.combine(sz)
            hasher.combine(yaw); hasher.combine(cutoff)
        }
    }

    enum Plan {
        case rebuildAll([Draw])
        case reuseAll
        case rebuildStatic(staticCasters: [Draw], dynamicCasters: [Draw])
        case reuseStatic(dynamicCasters: [Draw])
    }

    private var volume: VolumeKey?
    private var lastKeys: [CasterKey] = []
    private var lastAllEligible = false
    private var staticKeys: [CasterKey] = []
    private var hasStatic = false
    private var lastHadDynamic = true

    mutating func reset() {
        volume = nil
        lastKeys.removeAll(keepingCapacity: false)
        lastAllEligible = false
        staticKeys.removeAll(keepingCapacity: false)
        hasStatic = false
        lastHadDynamic = true
    }

    mutating func touchStatic(meshes: inout MetalGeometryCache, textures: inout MetalTextureCache) {
        let keys = hasStatic ? staticKeys : lastKeys
        for key in keys {
            meshes.touch(key.mesh)
            if let albedo = key.albedo { textures.touch(albedo) }
        }
    }

    mutating func plan(volume: VolumeKey, casters: [Draw]) -> Plan {
        if self.volume != volume {
            self.volume = volume
            staticKeys.removeAll(keepingCapacity: false)
            hasStatic = false
            lastHadDynamic = true
            captureLast(casters)
            return .rebuildAll(casters)
        }

        if hasStatic {
            var si = 0
            let sn = staticKeys.count
            var dynamic = [Draw]()
            for draw in casters {
                if si < sn && CasterKey.isEligible(draw) && staticKeys[si].matches(draw) {
                    si += 1
                } else {
                    dynamic.append(draw)
                }
            }
            if si == sn {
                if dynamic.isEmpty && !lastHadDynamic {
                    return .reuseAll
                }
                lastHadDynamic = !dynamic.isEmpty
                return .reuseStatic(dynamicCasters: dynamic)
            }
            // A formerly static caster moved or vanished; rebuild against current list.
            staticKeys.removeAll(keepingCapacity: false)
            hasStatic = false
        }

        // Check whether every caster is unchanged from the previous frame.
        if lastAllEligible && lastKeys.count == casters.count {
            var allSame = true
            for i in 0..<casters.count {
                let draw = casters[i]
                if !CasterKey.isEligible(draw) || !lastKeys[i].matches(draw) {
                    allSame = false
                    break
                }
            }
            if allSame {
                return .reuseAll
            }
        }

        // Partition into unchanged (static) and changed (dynamic) casters.
        if !lastKeys.isEmpty && !casters.isEmpty {
            var counts = [CasterKey: Int](minimumCapacity: lastKeys.count)
            for key in lastKeys { counts[key, default: 0] += 1 }
            var staticDraws = [Draw]()
            var dynamicDraws = [Draw]()
            var newStaticKeys = [CasterKey]()
            staticDraws.reserveCapacity(casters.count)
            newStaticKeys.reserveCapacity(casters.count)
            for draw in casters {
                if CasterKey.isEligible(draw) {
                    let key = CasterKey(draw)
                    if let remaining = counts[key], remaining > 0 {
                        counts[key] = remaining - 1
                        staticDraws.append(draw)
                        newStaticKeys.append(key)
                        continue
                    }
                }
                dynamicDraws.append(draw)
            }
            if !staticDraws.isEmpty && staticDraws.count * 2 >= casters.count {
                staticKeys = newStaticKeys
                hasStatic = true
                lastHadDynamic = !dynamicDraws.isEmpty
                lastKeys.removeAll(keepingCapacity: false)
                lastAllEligible = false
                return .rebuildStatic(staticCasters: staticDraws, dynamicCasters: dynamicDraws)
            }
        }

        captureLast(casters)
        lastHadDynamic = true
        return .rebuildAll(casters)
    }

    private mutating func captureLast(_ casters: [Draw]) {
        lastKeys.removeAll(keepingCapacity: true)
        lastKeys.reserveCapacity(casters.count)
        var allEligible = true
        for draw in casters {
            if CasterKey.isEligible(draw) {
                lastKeys.append(CasterKey(draw))
            } else {
                allEligible = false
            }
        }
        lastAllEligible = allEligible
    }
}

struct ObjectUniforms {
    private let offset, scale, color, emission, inverseScale, material: V4
    private let chartOrigin, chartDensity, chartSize: V4
    /// The emitter lights fitted to this draw (`xy`), principled layer bitmask (`z`), and opacity (`w`).
    private let lights: V4
    /// Packed principled PBR layers. Unread by shaders when `lights.z == 0`.
    /// `anisoPacked` (unorm2x16 anisotropy + rotation) and `lightMask` share the last two
    /// lanes of `pbr5` so total struct size stays 256 bytes, matching `DirectFrame`'s stride.
    private let pbr0, pbr1, pbr2, pbr3, pbr4: V4
    private let pbr5x, pbr5y: Float
    private let anisoPacked: UInt32
    private let lightMask: UInt32

    init(_ draw: Draw, strandGrade: V4? = nil, behindGlass: Bool = false, own: UInt32 = 0) {
        let m = draw.material
        let flags = m.principledFlags
        lights = V4(Float(own & 0xffff), Float(own >> 16), Float(flags), m.opacity ?? 1)
        lightMask = draw.lightMask
        if flags == 0 {
            pbr0 = .zero; pbr1 = .zero; pbr2 = .zero; pbr3 = .zero; pbr4 = .zero
            pbr5x = 0; pbr5y = 0; anisoPacked = 0
        } else {
            let allowVolume = m.kind != .glass && m.kind != .water && m.kind != .liquid
            let specTint = m.specularTint ?? V3(repeating: 1)
            let shTint = m.sheenTint ?? V3(repeating: 1)
            let attColor = m.attenuationColor ?? V3(repeating: 1)
            let sssRad = m.subsurfaceRadius ?? VisualMaterial.defaultSubsurfaceRadius
            pbr0 = V4(m.specular ?? 1, m.ior ?? 1.5, m.clearcoat ?? (m.clearcoatMap != nil ? 1 : 0), m.clearcoatRoughness ?? 0.03)
            pbr1 = V4(specTint, m.sheen ?? (m.sheenMap != nil ? 1 : 0))
            pbr2 = V4(shTint, m.sheenRoughness ?? 0.5)
            pbr3 = V4(allowVolume ? (m.transmission ?? (m.transmissionMap != nil ? 1 : 0)) : 0, m.attenuationDistance ?? 0,
                      allowVolume ? (m.subsurface ?? 0) : 0, m.subsurfaceScale ?? 0.02)
            pbr4 = V4(attColor, sssRad.x)
            pbr5x = sssRad.y; pbr5y = sssRad.z
            let anisoLo = UInt32(max(0, min(1, m.anisotropy ?? 0)) * 65535 + 0.5)
            let anisoHi = UInt32(max(0, min(1, m.anisotropyRotation ?? 0)) * 65535 + 0.5)
            anisoPacked = anisoLo | (anisoHi << 16)
        }
        offset = V4(draw.offset, draw.cosine)
        scale = V4(draw.scale, draw.sine)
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
    let ambientOcclusion: AmbientOcclusionSettings?
    let focal: Float
    let reflection: FrameUniforms?
    let draws, reflectedDraws, casters, overlays, oceans, liquids, closedLiquids, whitewater, panes, translucent: [Draw]
    let foamOrder: WhitewaterOrder
    var hasTransmission: Bool { !oceans.isEmpty || !liquids.isEmpty || !whitewater.isEmpty || !panes.isEmpty || !translucent.isEmpty }
    var keepDepth: Bool { !overlays.isEmpty || grade != nil || ambientOcclusion != nil || !modeled.isEmpty }
    /// The draws of the main view a modeling view changes, each with its look.
    let modeled: [(draw: Draw, look: ModelingLook)]
    let distantCasters: [Draw]?
    let distantResolution: Int
    let distantVolumeKey: DistantShadowCache.VolumeKey?
    let residentTextures: [Texture2D]
    let upcomingTextures: [Texture2D]
    let textureDemand: TextureDemand?
    let panorama, shoreline: Texture2D?
    let reflectionWidth, reflectionHeight: Int
    /// The scene's emitting surfaces as lights, and as a mirrored view sees them.
    let emitters: MetalEmitters
    let reflectedEmitters: MetalEmitters?
    let areaLights: MetalAreaLights
    let reflectedAreaLights: MetalAreaLights?

    init(_ scene: RenderScene, width: Int, height: Int, shadowCache: ShadowCascadeCache? = nil) {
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
        let blended = visible.filter {
            $0.metalLayer == .opaque && $0.material.isPrincipledTranslucent
        }.sorted { dot($0.offset, scene.camera.forward) > dot($1.offset, scene.camera.forward) }
        translucent = blended
        foamOrder = WhitewaterOrder(sheets: foam, panes: windows, camera: scene.camera)
        // A modeling view is drawn over the opaque surfaces, so rain falls after it.
        let delayRain = scene.camera.lens != nil || !seas.isEmpty || !waterVolumes.isEmpty || !windows.isEmpty
            || !blended.isEmpty || !strands.isEmpty || !foam.isEmpty || visible.contains { $0.display != nil }
        overlays = delayRain ? strands + visible.filter { $0.material.isRainStreak } : []
        draws = overlays.isEmpty && seas.isEmpty && waterVolumes.isEmpty && windows.isEmpty && blended.isEmpty && foam.isEmpty ? visible :
            visible.filter {
                $0.metalLayer == .opaque && $0.material.kind != .liquid && $0.material.kind != .glass
                    && !(readsBed && $0.material.kind == .water) && !$0.material.isPrincipledTranslucent
            }
        modeled = Self.modeled(draws)
        residentTextures = scene.residentTextures
        upcomingTextures = scene.upcomingTextures(aspect: aspect)
        panorama = scene.imageLighting?.probe.panorama
        shoreline = scene.shorelineAtlas
        optics = scene.camera.needsOpticalPass(draws, height: height) ? scene.camera.opticalParameters(height: height) : nil
        grade = scene.effects?.cameraParameters(scene.camera, height: height)
        ambientOcclusion = scene.clipBelowWater ? nil : scene.effects?.activeAmbientOcclusion
        focal = 0.5 * Float(height) / scene.camera.verticalExtent
        let mirror = visible.contains { $0.material.kind == .water } ? scene.reflection() : nil
        let scale = min(0.5, 1024 / Float(max(width, height)))
        reflectionWidth = max(1, Int((Float(width) * scale).rounded()))
        reflectionHeight = max(1, Int((Float(height) * scale).rounded()))
        let layout = scene.shadowCascades(aspect: aspect, cache: shadowCache)
        let shadow = ShadowVolume(scene: scene, cascade: layout.near, x: layout.x, y: layout.y, z: layout.z)
        let receivers = ShadowReceivers(camera: scene.camera, mirror: mirror?.camera, sun: shadow.z, aspect: aspect)
        // Include the receiver normal bias, the full blocker search disk
        // (30 * 11/8 texels), and the linear comparison footprint.
        let nearTexel = 2 * shadow.halfWidth / Float(shadowResolution)
        let nearPad: Float = 0.005 + 46 * nearTexel
        let farCandidate: (volume: ShadowVolume, texel: Float, minSize: Float, pad: Float, resolution: Int, isExplicit: Bool)?
        if let farCascade = layout.far, scene.sunColor != .zero {
            let isExplicit = scene.effects?.farShadowRadius != nil
            let resolution = isExplicit ? shadowResolution : autoFarShadowResolution
            let volume = ShadowVolume(scene: scene, cascade: farCascade, x: layout.x, y: layout.y, z: layout.z,
                                      resolution: resolution)
            let texel = 2 * volume.halfWidth / Float(resolution)
            farCandidate = (volume, texel, (isExplicit ? 0.5 : 1.0) * texel, 0.005 + 6 * texel, resolution, isExplicit)
        } else {
            farCandidate = nil
        }
        var nearList = [Draw]()
        var farList = [Draw]()
        if scene.sunColor != .zero {
            let allDraws = scene.allDraws
            for i in 0..<allDraws.count {
                let draw = allDraws[i]
                guard draw.material.castsShadow && draw.metalLayer != .strand && draw.mesh.indexCount > 0 else { continue }
                let inNearVol = shadow.includes(draw)
                let inFarVol: Bool
                if let fc = farCandidate {
                    inFarVol = draw.radius >= fc.minSize && fc.volume.includes(draw)
                } else {
                    inFarVol = false
                }
                guard inNearVol || inFarVol else { continue }
                let slack = receivers.minSlack(draw, obb: shadowCache?.obb(at: i))
                let eps = 0.00002 * draw.radius
                if inNearVol && slack >= -(nearPad + eps) {
                    nearList.append(scene.shadowCaster(draw, texel: nearTexel))
                }
                if inFarVol, let fc = farCandidate, slack >= -(fc.pad + eps) {
                    farList.append(scene.shadowCaster(draw, texel: fc.texel))
                }
            }
        }
        casters = nearList
        let wide: ShadowVolume?
        if let fc = farCandidate, !farList.isEmpty || fc.isExplicit {
            wide = fc.volume
            distantCasters = farList
            distantResolution = fc.resolution
        } else {
            wide = nil
            distantCasters = nil
            distantResolution = 0
        }
        main = FrameUniforms(scene, aspect: aspect, width: width, height: height,
                             shadow: shadow, wide: wide, eye: scene.camera.position, hasReflection: mirror != nil)
        distantVolumeKey = wide != nil ? main.farVolumeKey(resolution: distantResolution) : nil
        emitters = MetalEmitters(scene, aspect: aspect, shadows: true)
        reflectedEmitters = mirror.map { MetalEmitters($0, aspect: aspect, shadows: false) }
        areaLights = MetalAreaLights(scene, shadows: true)
        reflectedAreaLights = mirror.map { MetalAreaLights($0, shadows: false) }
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
