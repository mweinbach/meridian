#if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
import Foundation
import MetalFX
import MetalKit
import os

/// One CPU submission slot. Metal 4 commands use raw GPU addresses and IDs; keep
/// the backing objects alive and the residency set immutable until GPU feedback.
@available(macOS 27.0, iOS 27.0, *)
final class DirectFrame {
    let command: any MTL4CommandBuffer
    let table: any MTL4ArgumentTable
    let poses = MetalPoseBuffers()
    /// This slot's copies of live meshes, written only after `wait`.
    let live = MetalLiveBuffers()
    private let allocator: any MTL4CommandAllocator
    private let residency: any MTLResidencySet
    private let finished = DispatchSemaphore(value: 0)
    private let completion = OSAllocatedUnfairLock<(error: (any Error)?, gpuDuration: Double?)>(initialState: (nil, nil))
    private(set) var lastGPUDuration: Double?
    private var inFlight = false
    private var allocations = [any MTLAllocation]()
    private var uniforms: (any MTLBuffer)?
    private var offset = 0
    private(set) var emptyGraph: MTLGPUAddress = 0
    var scaler: (any MTL4FXSpatialScaler)?

    init(device: any MTLDevice) throws {
        guard let command = device.makeCommandBuffer() else { throw MetalFailure("Cannot allocate Metal 4 command buffer") }
        self.command = command
        allocator = try device.makeCommandAllocator(descriptor: MTL4CommandAllocatorDescriptor())
        residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
        let descriptor = MTL4ArgumentTableDescriptor()
        descriptor.maxBufferBindCount = 8
        descriptor.maxTextureBindCount = 27 + ShaderGraph.maxTextures
        descriptor.initializeBindings = true
        table = try device.makeArgumentTable(descriptor: descriptor)
    }

    func wait() throws {
        guard inFlight else { return }
        finished.wait()
        inFlight = false
        residency.removeAllAllocations()
        residency.commit()
        allocations.removeAll(keepingCapacity: true)
        scaler = nil
        let result = completion.withLock { $0 }
        lastGPUDuration = result.gpuDuration
        if let error = result.error { throw error }
    }

    func use(_ allocation: any MTLAllocation) {
        allocations.append(allocation)
    }

    private static func stride<T>(_ type: T.Type) -> Int {
        (MemoryLayout<T>.stride + 255) & ~255
    }

    func store<T: BitwiseCopyable>(_ value: T) -> MTLGPUAddress {
        let buffer = uniforms!
        let address = buffer.gpuAddress + MTLGPUAddress(offset)
        buffer.contents().storeBytes(of: value, toByteOffset: offset, as: T.self)
        offset += Self.stride(T.self)
        return address
    }

    /// Wait before recycling either command storage or the CPU-written uniform arena.
    func record<Result>(_ plan: MetalFrame, outputUniforms: Int, extraObjectDraws: Int = 0,
                        encode: () throws -> Result) throws -> Result {
        try wait()
        let shadows = plan.casters.count + (plan.distantCasters?.count ?? 0)
            + plan.emitters.views.reduce(0) { $0 + $1.casters.count }
            + plan.areaLights.views.reduce(0) { $0 + $1.casters.count }
        let count = shadows + plan.reflectedDraws.count + plan.draws.count + plan.overlays.count
            + plan.oceans.count + plan.liquids.count + plan.closedLiquids.count + plan.whitewater.count + plan.panes.count
            + plan.translucent.count
            + (plan.foamOrder == .crossing ? plan.whitewater.count + plan.panes.count : 0)
        let blended = [plan.reflectedDraws, plan.draws, plan.overlays, plan.panes, plan.translucent].contains { list in
            list.contains { $0.material.boxBlend != nil }
        }
        let optics = plan.optics.map { $0.x > 6 ? 2 : 1 } ?? 0
        let ao = MetalAO.uniformBudget(for: plan.ambientOcclusion)
        let params = outputUniforms + optics + ao + (plan.grade == nil ? 0 : 1)
        let views = 1 + (plan.reflection == nil ? 0 : 1) + (plan.distantCasters == nil ? 0 : 1) + (extraObjectDraws > 0 ? 1 : 0)
        let bytes = Self.stride(FrameUniforms.self) * views + Self.stride(EmitterUniforms.self) * 2
            + Self.stride(V4.self)
            + Self.stride(AreaLightUniforms.self) * 2
            + Self.stride(EmitterFace.self) * plan.emitters.views.count
            + Self.stride(LocalShadowSlot.self) * plan.areaLights.views.count
            + (Self.stride(ObjectUniforms.self) + (blended ? Self.stride(BoxUniforms.self) : 0)) * count
            + (Self.stride(ObjectUniforms.self) + Self.stride(UInt32.self)) * extraObjectDraws
            + max(Self.stride(MetalPost.Uniforms.self), Self.stride(MetalComposite.Uniforms.self)) * params
            // A modeling view draws its surface again, and once more for a cavity guide.
            + (Self.stride(ObjectUniforms.self) + Self.stride(ModelingUniforms.self)) * plan.modeled.count * 2
        if (uniforms?.length ?? 0) < bytes {
            let device = command.device
            guard bytes <= device.maxBufferLength,
                  let buffer = device.makeBuffer(length: (bytes + 65535) & ~65535,
                                                 options: [.storageModeShared, .cpuCacheModeWriteCombined])
            else { throw MetalFailure("Cannot allocate \(bytes) bytes of Metal 4 uniforms") }
            uniforms = buffer
        }
        // A previous recording might have been abandoned without a commit (e.g. no drawable).
        allocations.removeAll(keepingCapacity: true)
        scaler = nil
        offset = 0
        use(uniforms!)
        emptyGraph = store(V4.zero)
        allocator.reset()
        command.beginCommandBuffer(allocator: allocator)
        defer {
            command.endCommandBuffer()
            poses.endFrame()
            live.endFrame()
        }
        command.useResidencySet(residency)
        return try encode()
    }

    func commit(to queue: any MTL4CommandQueue) {
        residency.addAllocations(allocations)
        residency.commit()
        inFlight = true
        lastGPUDuration = nil
        // Commit feedback belongs to the submission, not the reusable command buffer.
        let options = MTL4CommitOptions()
        options.addFeedbackHandler { [finished, completion] feedback in
            let error = feedback.error
            let start = feedback.gpuStartTime, end = feedback.gpuEndTime
            let duration = start > 0 && end >= start ? end - start : nil
            completion.withLock { $0 = (error, duration) }
            finished.signal()
        }
        queue.commit([command], options: options)
    }

    func copyForReadback(_ color: any MTLTexture, y: Int, band: MetalReadback.Band) throws {
        guard let encoder = command.makeComputeCommandEncoder()
        else { throw MetalFailure("Cannot encode Metal 4 HDR readback") }
        encoder.label = "HDR readback"
        encoder.barrier(afterQueueStages: scaler == nil ? .fragment : .all, beforeStages: .blit)
        encoder.copy(sourceTexture: color, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: y, z: 0),
                     sourceSize: MTLSize(width: color.width, height: band.height, depth: 1), destinationBuffer: band.buffer,
                     destinationOffset: 0, destinationBytesPerRow: band.rowBytes, destinationBytesPerImage: band.buffer.length)
        encoder.endEncoding()
    }
}
#endif
