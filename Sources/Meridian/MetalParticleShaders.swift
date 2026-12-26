#if canImport(MetalKit)
import Foundation
import Metal
import MetalKit

/// Compact camera & lighting uniforms for the dedicated particle pass (7 x float4 = 112 bytes).
struct ParticleFrameGPU: BitwiseCopyable, Sendable {
    var right: V4     // xyz = camera right, w = tan(fovX/2)
    var up: V4        // xyz = camera up, w = tan(fovY/2)
    var forward: V4   // xyz = camera forward, w = near (negative for parallel projection)
    var sun: V4       // xyz = sun direction, w = far
    var radiance: V4  // xyz = sun color, w = fog density
    var skyUp: V4     // xyz = hemisphere ambient up, w = clipBelowWater (0/1)
    var skyDown: V4   // xyz = hemisphere ambient down, w = relative water Y

    init(_ scene: RenderScene, width: Int, height: Int) {
        let camera = scene.camera
        let aspect = Float(max(1, width)) / Float(max(1, height))
        let extentY = camera.verticalExtent
        let extentX = extentY * aspect
        let maxSun = max(scene.sunColor.x, max(scene.sunColor.y, scene.sunColor.z))
        let skyGain = min(1.0, max(0.12, maxSun * 0.25))
        let upRGB = V3(0.45, 0.58, 0.85) * skyGain
        let downRGB = V3(0.22, 0.20, 0.18) * skyGain
        right = V4(camera.right, extentX)
        up = V4(camera.up, extentY)
        forward = V4(camera.forward, camera.isOrthographic ? -camera.near : camera.near)
        sun = V4(scene.sunDirection, camera.far)
        radiance = V4(scene.sunColor, scene.fogDensity)
        skyUp = V4(upRGB, scene.clipBelowWater ? 1.0 : 0.0)
        skyDown = V4(downRGB, Float((scene.waterLevel ?? 0) - camera.position.y))
    }
}

/// Per-batch particle uniforms (32 bytes, 16-byte aligned).
struct ParticleBatchGPU: BitwiseCopyable, Sendable {
    var params: V4          // x = mode (0 billboard, 1 stretched, 2 mesh), y = speedScale, z = lengthScale, w = 0
    var flags: SIMD4<UInt32> // x = hasTexture (0/1), y = isAdditive (0/1), z = 0, w = 0

    init(_ batch: ParticleBatch) {
        switch batch.mode {
        case .billboard:
            params = V4(0, 0, 1, 0)
        case .stretchedBillboard(let speedScale, let lengthScale):
            params = V4(1, speedScale, lengthScale, 0)
        case .mesh:
            params = V4(2, 0, 1, 0)
        }
        flags = SIMD4<UInt32>(
            batch.texture != nil ? 1 : 0,
            batch.blend == .additive ? 1 : 0,
            0, 0
        )
    }
}

/// Lazy Metal 3 and Metal 4 instanced particle renderer & ring-buffered instance uploader.
/// Allocates zero GPU pipelines or buffers until a frame actually contains particles.
final class MetalParticleCache {
    private struct Pipelines {
        let billboardAlpha: any MTLRenderPipelineState
        let billboardAdditive: any MTLRenderPipelineState
        let meshOpaque: any MTLRenderPipelineState
        let meshAlpha: any MTLRenderPipelineState
        let meshAdditive: any MTLRenderPipelineState
    }

    private struct UploadSlot {
        var buffer: (any MTLBuffer)?
        weak var command: (any MTLCommandBuffer)?
    }

    private var metal3: Pipelines?
    private var metal4: Pipelines?
    private var slots: [UploadSlot] = [UploadSlot(), UploadSlot(), UploadSlot()]
    private var directSlots: [(any MTLBuffer)?] = [nil, nil, nil]

    private static let instanceStride = MemoryLayout<ParticleInstance>.stride
    private static let batchAlign = 256

    private static func aligned(_ bytes: Int) -> Int {
        (bytes + batchAlign - 1) & ~(batchAlign - 1)
    }

    private struct PackedInstances {
        let sourceOffsets: [Int]
        let interleavedOffset: Int
    }

    private static func totalBytes(for plan: ParticleDrawPlan) -> Int {
        var total = 0
        for i in plan.sources.indices where plan.usesSourceDirectly[i] {
            total = aligned(total + plan.sources[i].instances.count * instanceStride)
        }
        if !plan.interleaved.isEmpty {
            total = aligned(total + plan.interleaved.count * instanceStride)
        }
        return total
    }

    private static func packInstances(
        _ plan: ParticleDrawPlan,
        into buffer: any MTLBuffer
    ) -> PackedInstances {
        let dst = buffer.contents()
        var sourceOffsets = [Int](repeating: 0, count: plan.sources.count)
        var cursor = 0
        for i in plan.sources.indices where plan.usesSourceDirectly[i] {
            sourceOffsets[i] = cursor
            let bytes = plan.sources[i].instances.count * instanceStride
            if bytes > 0 {
                plan.sources[i].instances.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        dst.advanced(by: cursor).copyMemory(from: base, byteCount: bytes)
                    }
                }
            }
            cursor = aligned(cursor + bytes)
        }
        let interleavedOffset = cursor
        if !plan.interleaved.isEmpty {
            let bytes = plan.interleaved.count * instanceStride
            plan.interleaved.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    dst.advanced(by: cursor).copyMemory(from: base, byteCount: bytes)
                }
            }
        }
        return PackedInstances(sourceOffsets: sourceOffsets, interleavedOffset: interleavedOffset)
    }

    private static func allocateBuffer(bytes: Int, device: any MTLDevice) throws -> any MTLBuffer {
        let rounded = max(4096, (bytes + 65535) & ~65535)
        guard rounded <= device.maxBufferLength,
              let buffer = device.makeBuffer(length: rounded, options: .storageModeShared) else {
            throw MetalFailure("Cannot allocate \(rounded) bytes for particle instances")
        }
        buffer.label = "Particle instances"
        return buffer
    }

    private func acquireMetal3Buffer(bytes: Int, device: any MTLDevice, command: any MTLCommandBuffer) throws -> any MTLBuffer {
        for i in slots.indices {
            let status = slots[i].command?.status
            let free = status == nil || status == .completed || status == .error
            if free {
                if let existing = slots[i].buffer, existing.length >= bytes {
                    slots[i].command = command
                    return existing
                }
                let created = try Self.allocateBuffer(bytes: bytes, device: device)
                slots[i].buffer = created
                slots[i].command = command
                return created
            }
        }
        // All cached slots are currently in flight; allocate a transient buffer for this submission.
        return try Self.allocateBuffer(bytes: bytes, device: device)
    }

    private func acquireDirectBuffer(bytes: Int, slot: Int, device: any MTLDevice) throws -> any MTLBuffer {
        let idx = slot % directSlots.count
        if let existing = directSlots[idx], existing.length >= bytes {
            return existing
        }
        let created = try Self.allocateBuffer(bytes: bytes, device: device)
        directSlots[idx] = created
        return created
    }

    private func pipelines(device: any MTLDevice) throws -> Pipelines {
        if let metal3 { return metal3 }
        let library = try device.makeLibrary(source: meridianParticleMetalSource, options: nil)
        func make(label: String, vertex: String, fragment: String, mesh: Bool, blend: Int) throws -> any MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.label = label
            desc.vertexFunction = library.makeFunction(name: vertex)
            desc.fragmentFunction = library.makeFunction(name: fragment)
            if mesh { desc.vertexDescriptor = MetalMesh.descriptor() }
            desc.colorAttachments[0].pixelFormat = .rgba16Float
            desc.depthAttachmentPixelFormat = .depth32Float
            if blend == 1 {
                desc.colorAttachments[0].isBlendingEnabled = true
                desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
                desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                desc.colorAttachments[0].writeMask = [.red, .green, .blue]
            } else if blend == 2 {
                desc.colorAttachments[0].isBlendingEnabled = true
                desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
                desc.colorAttachments[0].destinationRGBBlendFactor = .one
                desc.colorAttachments[0].writeMask = [.red, .green, .blue]
            }
            return try device.makeRenderPipelineState(descriptor: desc)
        }
        let built = Pipelines(
            billboardAlpha: try make(label: "particlesBillboardAlpha", vertex: "particleBillboardVertex", fragment: "particleBillboardFragment", mesh: false, blend: 1),
            billboardAdditive: try make(label: "particlesBillboardAdditive", vertex: "particleBillboardVertex", fragment: "particleBillboardFragment", mesh: false, blend: 2),
            meshOpaque: try make(label: "particlesMeshOpaque", vertex: "particleMeshVertex", fragment: "particleMeshFragment", mesh: true, blend: 0),
            meshAlpha: try make(label: "particlesMeshAlpha", vertex: "particleMeshVertex", fragment: "particleMeshFragment", mesh: true, blend: 1),
            meshAdditive: try make(label: "particlesMeshAdditive", vertex: "particleMeshVertex", fragment: "particleMeshFragment", mesh: true, blend: 2)
        )
        metal3 = built
        return built
    }

    func encode(
        scene: RenderScene,
        target: MetalTargets,
        saveDepth: Bool,
        reversedDepth: any MTLDepthStencilState,
        readDepth: any MTLDepthStencilState,
        meshes: inout MetalGeometryCache,
        texture: (Texture2D?) throws -> any MTLTexture,
        into command: any MTLCommandBuffer
    ) throws {
        let plan = ParticleDrawPlan(batches: scene.particles, forward: scene.camera.forward)
        guard !plan.isEmpty else { return }
        let device = target.color.device
        let pso = try pipelines(device: device)
        let bytes = Self.totalBytes(for: plan)
        guard bytes > 0 else { return }
        let instanceBuffer = try acquireMetal3Buffer(bytes: bytes, device: device, command: command)
        let packed = Self.packInstances(plan, into: instanceBuffer)
        let sprites = try plan.sources.map { try texture($0.texture) }
        var gpuMeshes = [MetalMesh?](repeating: nil, count: plan.sources.count)
        for (i, batch) in plan.sources.enumerated() {
            if case .mesh = batch.mode, let mesh = batch.mesh, mesh.indexCount > 0 {
                gpuMeshes[i] = try meshes.resource(for: mesh, device: device)
            }
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target.color
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = target.depth
        pass.depthAttachment.loadAction = .load
        pass.depthAttachment.storeAction = saveDepth ? .store : .dontCare
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw MetalFailure("Cannot encode Metal particles")
        }
        encoder.label = "Particles"
        encoder.setCullMode(.none)

        var frameUniforms = ParticleFrameGPU(scene, width: target.color.width, height: target.color.height)
        encoder.setVertexBytes(&frameUniforms, length: MemoryLayout<ParticleFrameGPU>.stride, index: 1)
        encoder.setFragmentBytes(&frameUniforms, length: MemoryLayout<ParticleFrameGPU>.stride, index: 1)

        var boundSource = -1
        for run in plan.runs {
            let i = run.sourceIndex
            let batch = plan.sources[i]
            let baseOffset = run.fromInterleaved ? packed.interleavedOffset : packed.sourceOffsets[i]
            encoder.setVertexBuffer(instanceBuffer, offset: baseOffset, index: 3)
            if boundSource != i {
                boundSource = i
                var batchUniforms = ParticleBatchGPU(batch)
                encoder.setVertexBytes(&batchUniforms, length: MemoryLayout<ParticleBatchGPU>.stride, index: 2)
                encoder.setFragmentBytes(&batchUniforms, length: MemoryLayout<ParticleBatchGPU>.stride, index: 2)
                encoder.setFragmentTexture(sprites[i], index: 0)
                if let gpuMesh = gpuMeshes[i] {
                    if batch.isOpaque {
                        encoder.setRenderPipelineState(pso.meshOpaque)
                        encoder.setDepthStencilState(reversedDepth)
                    } else if batch.blend == .additive {
                        encoder.setRenderPipelineState(pso.meshAdditive)
                        encoder.setDepthStencilState(readDepth)
                    } else {
                        encoder.setRenderPipelineState(pso.meshAlpha)
                        encoder.setDepthStencilState(readDepth)
                    }
                    encoder.setVertexBuffer(gpuMesh.vertices, offset: 0, index: 0)
                } else {
                    encoder.setRenderPipelineState(batch.blend == .additive ? pso.billboardAdditive : pso.billboardAlpha)
                    encoder.setDepthStencilState(readDepth)
                }
            }
            if let gpuMesh = gpuMeshes[i], let mesh = batch.mesh {
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: mesh.indexCount,
                    indexType: .uint32,
                    indexBuffer: gpuMesh.indices,
                    indexBufferOffset: 0,
                    instanceCount: run.count,
                    baseVertex: 0,
                    baseInstance: run.start
                )
            } else {
                encoder.drawPrimitives(
                    type: .triangle,
                    vertexStart: 0,
                    vertexCount: 6,
                    instanceCount: run.count,
                    baseInstance: run.start
                )
            }
        }
        encoder.endEncoding()
    }

    #if compiler(>=6.4) && canImport(MetalFX)
    @available(macOS 27.0, iOS 27.0, *)
    private func directPipelines(compiler: any MTL4Compiler) throws -> Pipelines {
        if let metal4 { return metal4 }
        let options = MTLCompileOptions()
        options.languageVersion = .version4_1
        let libDesc = MTL4LibraryDescriptor()
        libDesc.name = "Meridian particles"
        libDesc.source = meridianParticleMetalSource
        libDesc.options = options
        let library = try compiler.makeLibrary(descriptor: libDesc)
        func fn(_ name: String) -> MTL4LibraryFunctionDescriptor {
            let d = MTL4LibraryFunctionDescriptor()
            d.library = library
            d.name = name
            return d
        }
        func make(label: String, vertex: String, fragment: String, mesh: Bool, blend: Int) throws -> any MTLRenderPipelineState {
            let desc = MTL4RenderPipelineDescriptor()
            desc.label = label
            desc.vertexFunctionDescriptor = fn(vertex)
            desc.fragmentFunctionDescriptor = fn(fragment)
            if mesh { desc.vertexDescriptor = MetalMesh.descriptor() }
            desc.colorAttachments[0].pixelFormat = .rgba16Float
            if blend == 1 {
                desc.colorAttachments[0].blendingState = .enabled
                desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
                desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                desc.colorAttachments[0].writeMask = [.red, .green, .blue]
            } else if blend == 2 {
                desc.colorAttachments[0].blendingState = .enabled
                desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
                desc.colorAttachments[0].destinationRGBBlendFactor = .one
                desc.colorAttachments[0].writeMask = [.red, .green, .blue]
            }
            return try compiler.makeRenderPipelineState(descriptor: desc)
        }
        let built = Pipelines(
            billboardAlpha: try make(label: "particlesBillboardAlpha", vertex: "particleBillboardVertex", fragment: "particleBillboardFragment", mesh: false, blend: 1),
            billboardAdditive: try make(label: "particlesBillboardAdditive", vertex: "particleBillboardVertex", fragment: "particleBillboardFragment", mesh: false, blend: 2),
            meshOpaque: try make(label: "particlesMeshOpaque", vertex: "particleMeshVertex", fragment: "particleMeshFragment", mesh: true, blend: 0),
            meshAlpha: try make(label: "particlesMeshAlpha", vertex: "particleMeshVertex", fragment: "particleMeshFragment", mesh: true, blend: 1),
            meshAdditive: try make(label: "particlesMeshAdditive", vertex: "particleMeshVertex", fragment: "particleMeshFragment", mesh: true, blend: 2)
        )
        metal4 = built
        return built
    }

    @available(macOS 27.0, iOS 27.0, *)
    func encodeDirect(
        particles: [ParticleBatch],
        frameUniforms: ParticleFrameGPU,
        frame: DirectFrame,
        slot: Int,
        target: MetalTargets,
        device: any MTLDevice,
        compiler: any MTL4Compiler,
        saveDepth: Bool,
        beforeScale: Bool,
        reversedDepth: any MTLDepthStencilState,
        readDepth: any MTLDepthStencilState,
        meshes: inout MetalGeometryCache,
        texture: (Texture2D?) throws -> MTLResourceID
    ) throws {
        let forward = V3(frameUniforms.forward.x, frameUniforms.forward.y, frameUniforms.forward.z)
        let plan = ParticleDrawPlan(batches: particles, forward: forward)
        guard !plan.isEmpty else { return }
        let pso = try directPipelines(compiler: compiler)
        let bytes = Self.totalBytes(for: plan)
        guard bytes > 0 else { return }
        let instanceBuffer = try acquireDirectBuffer(bytes: bytes, slot: slot, device: device)
        let packed = Self.packInstances(plan, into: instanceBuffer)
        frame.use(instanceBuffer)
        frame.use(target.color)
        frame.use(target.depth)

        // Store one uniform struct per source batch so interleaved draw runs stay inside DirectFrame's budget.
        let batchAddrs = plan.sources.map { frame.store(ParticleBatchGPU($0)) }
        let spriteIDs = try plan.sources.map { try texture($0.texture) }
        var gpuMeshes = [MetalMesh?](repeating: nil, count: plan.sources.count)
        for (i, batch) in plan.sources.enumerated() {
            if case .mesh = batch.mode, let mesh = batch.mesh, mesh.indexCount > 0 {
                let gpuMesh = try meshes.resource(for: mesh, device: device, poses: frame.poses, live: frame.live)
                frame.use(gpuMesh.vertices)
                frame.use(gpuMesh.indices)
                gpuMeshes[i] = gpuMesh
            }
        }

        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = target.color
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = target.depth
        pass.depthAttachment.loadAction = .load
        pass.depthAttachment.storeAction = saveDepth ? .store : .dontCare
        guard let encoder = frame.command.makeRenderCommandEncoder(descriptor: pass) else {
            throw MetalFailure("Cannot encode Metal 4 particles")
        }
        encoder.label = "Particles"
        encoder.barrier(afterQueueStages: .fragment, beforeStages: .fragment)
        encoder.setArgumentTable(frame.table, stages: [.vertex, .fragment])
        encoder.setCullMode(.none)

        let frameAddr = frame.store(frameUniforms)
        frame.table.setAddress(frameAddr, index: 1)

        var boundSource = -1
        for run in plan.runs {
            let i = run.sourceIndex
            let batch = plan.sources[i]
            let baseOffset = run.fromInterleaved ? packed.interleavedOffset : packed.sourceOffsets[i]
            frame.table.setAddress(instanceBuffer.gpuAddress + MTLGPUAddress(baseOffset), index: 3)
            if boundSource != i {
                boundSource = i
                frame.table.setAddress(batchAddrs[i], index: 2)
                frame.table.setTexture(spriteIDs[i], index: 0)
                if let gpuMesh = gpuMeshes[i] {
                    frame.table.setAddress(gpuMesh.vertices.gpuAddress, index: 0)
                    if batch.isOpaque {
                        encoder.setRenderPipelineState(pso.meshOpaque)
                        encoder.setDepthStencilState(reversedDepth)
                    } else if batch.blend == .additive {
                        encoder.setRenderPipelineState(pso.meshAdditive)
                        encoder.setDepthStencilState(readDepth)
                    } else {
                        encoder.setRenderPipelineState(pso.meshAlpha)
                        encoder.setDepthStencilState(readDepth)
                    }
                } else {
                    encoder.setRenderPipelineState(batch.blend == .additive ? pso.billboardAdditive : pso.billboardAlpha)
                    encoder.setDepthStencilState(readDepth)
                }
            }
            if let gpuMesh = gpuMeshes[i], let mesh = batch.mesh {
                encoder.drawIndexedPrimitives(
                    primitiveType: .triangle,
                    indexCount: mesh.indexCount,
                    indexType: .uint32,
                    indexBuffer: gpuMesh.indices.gpuAddress,
                    indexBufferLength: gpuMesh.indices.length,
                    instanceCount: run.count,
                    baseVertex: 0,
                    baseInstance: run.start
                )
            } else {
                encoder.drawPrimitives(
                    primitiveType: .triangle,
                    vertexStart: 0,
                    vertexCount: 6,
                    instanceCount: run.count,
                    baseInstance: run.start
                )
            }
        }
        if beforeScale {
            encoder.barrier(afterStages: .fragment, beforeQueueStages: .all)
        }
        encoder.endEncoding()
    }
    #endif
}

private let meridianParticleMetalSource = """
#include <metal_stdlib>
using namespace metal;

struct ParticleFrame {
    float4 right;
    float4 up;
    float4 forward;
    float4 sun;
    float4 radiance;
    float4 skyUp;
    float4 skyDown;
};

struct ParticleBatchParams {
    float4 params; // x = mode (0 billboard, 1 stretched, 2 mesh), y = speedScale, z = lengthScale, w = 0
    uint4 flags;   // x = hasTexture, y = isAdditive
};

struct ParticleInstanceGPU {
    float4 positionAndSize;
    float4 velocityAndRotation;
    float4 color;
};

struct ParticleVertexIn {
    float3 position [[attribute(0)]];
    float3 normal [[attribute(1)]];
    float2 uv [[attribute(2)]];
    float4 liquid [[attribute(3)]];
};

struct ParticleOut {
    float4 clip [[position]];
    float3 relative;
    float3 normal;
    float2 uv;
    float4 color;
};

static inline float4 particleClip(float3 p, constant ParticleFrame &f) {
    float z = dot(p, f.forward.xyz);
    if (f.forward.w < 0.0f) {
        float depth = (f.sun.w - z) / (f.sun.w + f.forward.w);
        return float4(dot(p, f.right.xyz) / f.right.w, dot(p, f.up.xyz) / f.up.w, depth, 1);
    }
    float depth = f.forward.w * ((f.sun.w - z) / (f.sun.w - f.forward.w));
    return float4(dot(p, f.right.xyz) / f.right.w, dot(p, f.up.xyz) / f.up.w, depth, z);
}

static inline float3 particleRotateMesh(float3 v, float angle) {
    if (angle == 0.0f) return v;
    const float3 k = float3(0.30151134f, 0.90453403f, 0.30151134f); // normalize(0.3, 0.9, 0.3)
    float c = cos(angle);
    float s = sin(angle);
    return v * c + cross(k, v) * s + k * (dot(k, v) * (1.0f - c));
}

constant float2 kQuadCorners[6] = {
    float2(-1.0f,  1.0f),
    float2( 1.0f,  1.0f),
    float2( 1.0f, -1.0f),
    float2(-1.0f,  1.0f),
    float2( 1.0f, -1.0f),
    float2(-1.0f, -1.0f)
};

constant float2 kQuadUVs[6] = {
    float2(0.0f, 0.0f),
    float2(1.0f, 0.0f),
    float2(1.0f, 1.0f),
    float2(0.0f, 0.0f),
    float2(1.0f, 1.0f),
    float2(0.0f, 1.0f)
};

vertex ParticleOut particleBillboardVertex(
    uint vid [[vertex_id]],
    uint iid [[instance_id]],
    constant ParticleFrame &f [[buffer(1)]],
    constant ParticleBatchParams &b [[buffer(2)]],
    device const ParticleInstanceGPU *instances [[buffer(3)]]
) {
    ParticleOut out;
    ParticleInstanceGPU inst = instances[iid];
    float size = inst.positionAndSize.w;
    if (size <= 1e-6f || inst.color.a <= 1e-4f) {
        out.clip = float4(2.0f, 2.0f, 2.0f, 1.0f);
        out.relative = float3(0.0f);
        out.normal = float3(0.0f, 1.0f, 0.0f);
        out.uv = float2(0.0f);
        out.color = float4(0.0f);
        return out;
    }
    float3 center = inst.positionAndSize.xyz;
    float halfSize = size * 0.5f;
    float3 axisX;
    float3 axisY;
    if (b.params.x > 0.5f) {
        float3 vel = inst.velocityAndRotation.xyz;
        float speed = length(vel);
        float3 proj = vel - f.forward.xyz * dot(vel, f.forward.xyz);
        float projLen = length(proj);
        float3 dirY;
        float3 dirX;
        if (projLen > 1e-4f) {
            dirY = proj / projLen;
            dirX = normalize(cross(dirY, f.forward.xyz));
        } else {
            dirY = f.up.xyz;
            dirX = f.right.xyz;
        }
        float halfLen = max(halfSize, (size * b.params.z + speed * b.params.y) * 0.5f);
        axisX = dirX * halfSize;
        axisY = dirY * halfLen;
    } else {
        float angle = inst.velocityAndRotation.w;
        if (angle == 0.0f) {
            axisX = f.right.xyz * halfSize;
            axisY = f.up.xyz * halfSize;
        } else {
            float c = cos(angle);
            float s = sin(angle);
            axisX = (f.right.xyz * c + f.up.xyz * s) * halfSize;
            axisY = (f.up.xyz * c - f.right.xyz * s) * halfSize;
        }
    }
    uint cornerIdx = vid % 6u;
    float2 corner = kQuadCorners[cornerIdx];
    float3 pos = center + axisX * corner.x + axisY * corner.y;
    out.clip = particleClip(pos, f);
    out.relative = pos;
    out.normal = -f.forward.xyz;
    out.uv = kQuadUVs[cornerIdx];
    out.color = inst.color;
    return out;
}

vertex ParticleOut particleMeshVertex(
    ParticleVertexIn v [[stage_in]],
    uint iid [[instance_id]],
    constant ParticleFrame &f [[buffer(1)]],
    constant ParticleBatchParams &b [[buffer(2)]],
    device const ParticleInstanceGPU *instances [[buffer(3)]]
) {
    ParticleOut out;
    ParticleInstanceGPU inst = instances[iid];
    float size = inst.positionAndSize.w;
    if (size <= 1e-6f || inst.color.a <= 1e-4f) {
        out.clip = float4(2.0f, 2.0f, 2.0f, 1.0f);
        out.relative = float3(0.0f);
        out.normal = float3(0.0f, 1.0f, 0.0f);
        out.uv = float2(0.0f);
        out.color = float4(0.0f);
        return out;
    }
    float angle = inst.velocityAndRotation.w;
    float3 pos = particleRotateMesh(v.position, angle) * size + inst.positionAndSize.xyz;
    float3 nrm = particleRotateMesh(v.normal, angle);
    float nLen = length(nrm);
    out.clip = particleClip(pos, f);
    out.relative = pos;
    out.normal = nLen > 1e-6f ? (nrm / nLen) : float3(0.0f, 1.0f, 0.0f);
    out.uv = v.uv;
    out.color = inst.color;
    return out;
}

constexpr sampler kParticleSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);

fragment float4 particleBillboardFragment(
    ParticleOut in [[stage_in]],
    constant ParticleFrame &f [[buffer(1)]],
    constant ParticleBatchParams &b [[buffer(2)]],
    texture2d<float> sprite [[texture(0)]]
) {
    if (f.skyUp.w > 0.5f && in.relative.y < f.skyDown.w) discard_fragment();
    float3 rgb = in.color.rgb;
    float alpha = in.color.a;
    if (b.flags.x != 0u) {
        float4 tex = sprite.sample(kParticleSampler, in.uv);
        rgb *= tex.rgb;
        alpha *= tex.a;
    } else {
        float2 d = in.uv * 2.0f - 1.0f;
        float r = length(d);
        if (r >= 1.0f) discard_fragment();
        float s = smoothstep(0.25f, 1.0f, r);
        float falloff = (1.0f - s) * (1.0f - s);
        alpha *= falloff;
    }
    if (alpha <= 1e-3f) discard_fragment();
    float fog = f.radiance.w;
    if (fog > 0.0f) {
        float dist = f.forward.w < 0.0f ? dot(in.relative, f.forward.xyz) : length(in.relative);
        float trans = exp(-fog * dist);
        if (b.flags.y != 0u) {
            rgb *= trans;
        }
    }
    return float4(rgb, saturate(alpha));
}

fragment float4 particleMeshFragment(
    ParticleOut in [[stage_in]],
    constant ParticleFrame &f [[buffer(1)]],
    constant ParticleBatchParams &b [[buffer(2)]],
    texture2d<float> sprite [[texture(0)]]
) {
    if (f.skyUp.w > 0.5f && in.relative.y < f.skyDown.w) discard_fragment();
    float3 rgb = in.color.rgb;
    float alpha = in.color.a;
    if (b.flags.x != 0u) {
        float4 tex = sprite.sample(kParticleSampler, in.uv);
        rgb *= tex.rgb;
        alpha *= tex.a;
    }
    if (alpha <= 1e-3f) discard_fragment();
    if (b.flags.y != 0u) {
        return float4(rgb, saturate(alpha));
    }
    float3 baseColor = min(float3(1.0f), rgb);
    float3 hdrEmit = max(float3(0.0f), rgb - 1.0f);
    float nLen = length(in.normal);
    float3 n = nLen > 1e-6f ? (in.normal / nLen) : float3(0.0f, 1.0f, 0.0f);
    float ndl = max(0.0f, dot(n, f.sun.xyz));
    float hemi = n.y * 0.5f + 0.5f;
    float3 ambient = mix(f.skyDown.xyz, f.skyUp.xyz, hemi);
    float3 lit = baseColor * (f.radiance.xyz * (ndl * 0.31830988f) + ambient) + hdrEmit;
    return float4(lit, saturate(alpha));
}
"""
#endif
