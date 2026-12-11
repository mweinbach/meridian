#if os(macOS)
import Foundation
import Metal

// Metal 3 tier-2 argument buffers use native GPU addresses and resource IDs. Each
// instance can reference its own textures without a bound texture array limit.
private struct MetalRayObject {
    let object: ObjectUniforms
    let vertices, indices: UInt64
    let albedo, normals, orm: MTLResourceID
    let triangleCount: UInt32
    let lightLimit: Float
}

private struct MetalRayPrimitive {
    let mesh: MetalMesh
    let structure: any MTLAccelerationStructure
}

// Builds in one acceleration encoder can execute concurrently. Suballocate disjoint
// scratch regions for them; the command buffer retains each exhausted slab.
private struct MetalRayBuild {
    let device: any MTLDevice
    var slab: (any MTLBuffer)?
    var offset = 0

    mutating func build(_ descriptor: MTLAccelerationStructureDescriptor,
                        in encoder: any MTLAccelerationStructureCommandEncoder) throws -> any MTLAccelerationStructure {
        let sizes = device.accelerationStructureSizes(descriptor: descriptor)
        let bytes = max(256, (sizes.buildScratchBufferSize + 255) & ~255)
        if offset + bytes > (slab?.length ?? 0) {
            guard bytes <= device.maxBufferLength else { throw MetalFailure("Ray tracing scratch buffer too large") }
            let size = descriptor is MTLInstanceAccelerationStructureDescriptor ? bytes : max(1 << 20, bytes)
            slab = device.makeBuffer(length: size, options: .storageModePrivate)
            offset = 0
        }
        guard let slab, let result = device.makeAccelerationStructure(size: sizes.accelerationStructureSize)
        else { throw MetalFailure("Cannot allocate Metal ray tracing acceleration structure") }
        encoder.build(accelerationStructure: result, descriptor: descriptor, scratchBuffer: slab, scratchBufferOffset: offset)
        offset += bytes
        return result
    }

    mutating func primitive(_ mesh: Mesh, buffers: MetalMesh, in encoder: any MTLAccelerationStructureCommandEncoder) throws -> MetalRayPrimitive {
        let triangles = MTLAccelerationStructureTriangleGeometryDescriptor()
        triangles.vertexBuffer = buffers.vertices
        triangles.vertexBufferOffset = MemoryLayout<Vertex>.offset(of: \.position)!
        triangles.vertexStride = MemoryLayout<Vertex>.stride
        triangles.indexBuffer = buffers.indices
        triangles.indexType = .uint32
        triangles.triangleCount = mesh.indices.count / 3
        let descriptor = MTLPrimitiveAccelerationStructureDescriptor()
        descriptor.geometryDescriptors = [triangles]
        return MetalRayPrimitive(mesh: buffers, structure: try build(descriptor, in: encoder))
    }
}

private func instance(_ draw: Draw, primitive: UInt32) -> MTLAccelerationStructureInstanceDescriptor {
    func packed(_ x: Float, _ y: Float, _ z: Float) -> MTLPackedFloat3 {
        var p = MTLPackedFloat3()
        p.x = x; p.y = y; p.z = z
        return p
    }
    let c = cosf(draw.yaw), s = sinf(draw.yaw), scale = draw.scale, offset = draw.offset
    var result = MTLAccelerationStructureInstanceDescriptor()
    result.transformationMatrix.columns = (
        packed(c * scale.x, 0, s * scale.x), packed(0, scale.y, 0),
        packed(-s * scale.z, 0, c * scale.z), packed(offset.x, offset.y, offset.z)
    )
    result.accelerationStructureIndex = primitive
    result.mask = draw.material.kind.castsShadow ? 3 : 1
    // Bit 2 identifies the depth surface behind a layer of whitewater.
    if draw.material.kind != .whitewater && draw.material.kind != .glass && !draw.material.isRainStreak {
        result.mask |= 4
    }
    result.options = [.disableTriangleCulling, draw.material.alphaCutoff > 0 ? .nonOpaque : .opaque]
    return result
}

/// Immutable meshes share one bottom-level structure, even between cutouts and
/// opaque instances. Keep offscreen draws for indirect paths and shadow rays.
final class MetalRayWorld {
    private var primitives = MetalCache<Mesh, MetalRayPrimitive>()
    private var geometry = MetalGeometryCache()
    private var textures = MetalCache<Texture2D, any MTLTexture>()
    private var draws = [Draw]()
    private var resources = [any MTLResource]()
    private var objects: (any MTLBuffer)?
    private var structure: (any MTLAccelerationStructure)?
    private var instanceCount: UInt32 = 0
    let white: any MTLTexture

    init(device: any MTLDevice) throws {
        white = try metalTexture(Texture2D(width: 1, height: 1, pixels: [V4(repeating: 1)]), device: device)
    }

    var isEmpty: Bool { structure == nil }

    func matches(_ next: [Draw]) -> Bool {
        guard draws.count == next.count else { return false }
        if draws.withUnsafeBufferPointer({ a in next.withUnsafeBufferPointer { a.baseAddress == $0.baseAddress } }) {
            return true
        }
        for (a, b) in zip(draws, next) {
            guard a.mesh === b.mesh, a.offset == b.offset, a.scale == b.scale, a.yaw == b.yaw else { return false }
            let x = a.material, y = b.material
            guard x.color == y.color, x.metallic == y.metallic, x.roughness == y.roughness, x.emission == y.emission,
                  x.kind == y.kind, x.alphaCutoff == y.alphaCutoff, x.corneaRadius == y.corneaRadius,
                  x.liquidIsOpen == y.liquidIsOpen, x.liquidFrequencies == y.liquidFrequencies,
                  x.liquidStrength == y.liquidStrength, x.albedo === y.albedo,
                  x.basinResponse == y.basinResponse,
                  x.normalMap === y.normalMap, x.orm === y.orm else { return false }
        }
        return true
    }

    func bind(_ encoder: any MTLComputeCommandEncoder) {
        guard let structure else { return }
        encoder.setAccelerationStructure(structure, bufferIndex: 2)
        encoder.setBuffer(objects, offset: 0, index: 3)
        encoder.setBytes(&instanceCount, length: MemoryLayout<UInt32>.size, index: 4)
        encoder.useResources(resources, usage: .read)
    }

    func rebuild(_ next: [Draw], in command: any MTLCommandBuffer) throws {
        let device = command.device
        draws = next
        resources.removeAll(keepingCapacity: true)
        structure = nil
        objects = nil
        defer {
            primitives.endFrame()
            geometry.endFrame()
            textures.endFrame()
        }
        let count = next.count { !$0.mesh.indices.isEmpty }
        guard count > 0 else { return }
        typealias Instance = MTLAccelerationStructureInstanceDescriptor
        func buffer<T>(_ type: T.Type) throws -> any MTLBuffer {
            let length = count * MemoryLayout<T>.stride
            guard length <= device.maxBufferLength,
                  let buffer = device.makeBuffer(length: length, options: .storageModeShared)
            else { throw MetalFailure("Cannot allocate Metal ray instance buffer") }
            return buffer
        }
        let instances = try buffer(Instance.self), objects = try buffer(MetalRayObject.self)
        self.objects = objects
        let descriptors = instances.contents().bindMemory(to: Instance.self, capacity: count)
        let records = objects.contents().bindMemory(to: MetalRayObject.self, capacity: count)
        var bottom = [any MTLAccelerationStructure]()
        var indices = [ObjectIdentifier: UInt32]()
        var images = [ObjectIdentifier: MTLResourceID]()
        resources.append(white)
        func texture(_ asset: Texture2D?) throws -> MTLResourceID {
            guard let asset else { return white.gpuResourceID }
            let key = ObjectIdentifier(asset)
            if let id = images[key] { return id }
            let texture = try textures.resource(for: asset) { try metalTexture($0, device: device) }
            resources.append(texture)
            images[key] = texture.gpuResourceID
            return texture.gpuResourceID
        }
        var build = MetalRayBuild(device: device)
        var encoder: (any MTLAccelerationStructureCommandEncoder)?
        defer { encoder?.endEncoding() }
        var lightLimit: Float = 0
        var i = 0
        for draw in next where !draw.mesh.indices.isEmpty {
            guard draw.scale.x != 0, draw.scale.y != 0, draw.scale.z != 0 else {
                throw MetalFailure("Ray instances require an invertible scale")
            }
            let buffers = try geometry.resource(for: draw.mesh, device: device)
            let primitive = try primitives.resource(for: draw.mesh) { mesh in
                if encoder == nil { encoder = command.makeAccelerationStructureCommandEncoder() }
                guard let encoder else { throw MetalFailure("Cannot encode Metal mesh acceleration") }
                return try build.primitive(mesh, buffers: buffers, in: encoder)
            }
            let key = ObjectIdentifier(draw.mesh)
            let index: UInt32
            if let previous = indices[key] {
                index = previous
            } else {
                index = UInt32(bottom.count)
                indices[key] = index
                bottom.append(primitive.structure)
                resources.append(primitive.structure)
                resources.append(primitive.mesh.vertices)
                resources.append(primitive.mesh.indices)
            }
            descriptors[i] = instance(draw, primitive: index)
            // Approximate area for light selection only. The shader uses the exact
            // area of the sampled triangle when converting to solid-angle PDF.
            if draw.material.emission != .zero {
                let power = dot(draw.material.emission, V3(0.2126, 0.7152, 0.0722))
                let radius = draw.radius
                lightLimit += power * radius * radius
            }
            records[i] = try MetalRayObject(object: ObjectUniforms(draw), vertices: primitive.mesh.vertices.gpuAddress,
                                            indices: primitive.mesh.indices.gpuAddress, albedo: texture(draw.material.albedo),
                                            normals: texture(draw.material.normalMap), orm: texture(draw.material.orm),
                                            triangleCount: UInt32(draw.mesh.indices.count / 3), lightLimit: lightLimit)
            i += 1
        }
        // Separate encoders establish a dependency on all new primitive builds.
        encoder?.endEncoding()
        encoder = nil
        let top = MTLInstanceAccelerationStructureDescriptor()
        top.instancedAccelerationStructures = bottom
        top.instanceCount = count
        instanceCount = UInt32(count)
        top.instanceDescriptorBuffer = instances
        guard let topEncoder = command.makeAccelerationStructureCommandEncoder()
        else { throw MetalFailure("Cannot encode Metal instance acceleration") }
        defer { topEncoder.endEncoding() }
        structure = try build.build(top, in: topEncoder)
    }
}
#endif
