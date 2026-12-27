#if os(macOS)
import MetalKit
import QuartzCore

/// One serial queue per viewport. Captures are deterministic and independent of
/// the progressive window history. Both paths accumulate scene-linear float32 RGB.
public final class MetalRayRenderer {
    public let device: any MTLDevice
    public private(set) var accumulatedSamples = 0
    /// The most luminance one sample may add past its first blurry surface,
    /// as `RayRenderer.clamp`. Nil, the default, is the unbiased image. Set
    /// it before a render; it is not part of the scene.
    public var clamp: Float?
    /// Optional relative standard error threshold (`0.0001...1.0`) for deterministic
    /// adaptive sampling. When `nil`, every pixel receives the full `samples` budget
    /// with zero extra buffers or passes.
    public var noiseThreshold: Float?
    /// Optional minimum samples per pixel (`1...samples`) when `noiseThreshold` is set.
    /// Defaults to `min(samples, 16)` when `nil`.
    public var minSamples: Int?
    /// Summary statistics from the most recent adaptive `render` / `renderWithPasses` call,
    /// or `nil` when adaptive sampling was disabled.
    public private(set) var lastAdaptiveStats: AdaptiveStats?
    /// When `true` during an adaptive `render` / `renderWithPasses` call, retains the
    /// per-pixel sample count buffer in `lastSampleCounts` for diagnostics/heatmaps.
    public var recordSampleCounts = false
    /// Per-pixel sample counts from the most recent adaptive render when `recordSampleCounts == true`.
    public private(set) var lastSampleCounts: [UInt32]?
    @MainActor public var onPresented: (@Sendable (CFTimeInterval) -> Void)?

    private struct PathAdaptiveParams {
        var threshold: Float
        var minSamples: UInt32
        var width: UInt32
        var pad: UInt32 = 0
    }
    private struct PathAdaptiveState {
        var mean: Float = 0
        var m2: Float = 0
        var count: UInt32 = 0
        var converged: UInt32 = 0
    }
    private struct PathAOVParams {
        var mask: UInt32
        var width: UInt32
        var stride: UInt32
        var aoRadius: Float
        var posOffset: Int32 = -1
        var uvOffset: Int32 = -1
        var aoOffset: Int32 = -1
        var mistOffset: Int32 = -1
        var shadowOffset: Int32 = -1
        var diffOffset: Int32 = -1
        var specOffset: Int32 = -1
        var indOffset: Int32 = -1
        var emitOffset: Int32 = -1
        var pad0: Int32 = 0
        var pad1: Int32 = 0
        var pad2: Int32 = 0

        init(mask: RayAOVMask, width: Int) {
            self.mask = mask.rawValue
            self.width = UInt32(width)
            self.aoRadius = RayAOVMask.defaultAORadius
            var cursor: Int32 = 0
            if mask.contains(.position) { posOffset = cursor; cursor += 3 }
            if mask.contains(.uv) { uvOffset = cursor; cursor += 2 }
            if mask.contains(.ao) { aoOffset = cursor; cursor += 1 }
            if mask.contains(.mist) { mistOffset = cursor; cursor += 1 }
            if mask.contains(.shadow) { shadowOffset = cursor; cursor += 1 }
            if mask.contains(.diffuse) { diffOffset = cursor; cursor += 3 }
            if mask.contains(.specular) { specOffset = cursor; cursor += 3 }
            if mask.contains(.indirect) { indOffset = cursor; cursor += 3 }
            if mask.contains(.emission) { emitOffset = cursor; cursor += 3 }
            self.stride = UInt32(cursor)
        }
    }

    private let queue: any MTLCommandQueue
    private let library: any MTLLibrary
    private var integratePipelines = [UInt8: any MTLComputePipelineState]()
    private var skyPipelines = [UInt8: any MTLComputePipelineState]()
    private let volumeCache = MetalVolumeCache()
    private var preparedVolumes: (batch: VolumeBatchGPU, textures: [any MTLTexture])?
    private var displays = [MTLPixelFormat: any MTLRenderPipelineState]()
    private var displaysTransformed = [MTLPixelFormat: any MTLRenderPipelineState]()
    private var compositeEngine: MetalComposite?
    private var rayGuidesPipeline: (any MTLComputePipelineState)?
    private var rayClearGuidesPipeline: (any MTLComputePipelineState)?
    private var rayObjectIDTex: (any MTLTexture)?
    private var rayDepthTex: (any MTLTexture)?
    private var rayGuidesValid = false
    private var previousDrawObjects = [UInt32]()
    /// Most recent live composite LUT load/validation error, or `nil`.
    public private(set) var lastCompositeError: String?
    var debugCompositeTextureCount: Int {
        (compositeEngine?.allocatedTextureCount ?? 0) + (rayObjectIDTex == nil ? 0 : 1) + (rayDepthTex == nil ? 0 : 1)
    }
    private var pending = [any MTLCommandBuffer]()
    private var world: MetalRayWorld?
    private var worldEmissionLights = [Bool]()
    private var sceneTextures = MetalCache<Texture2D, any MTLTexture>()
    private var panorama, shoreline: (any MTLTexture)?
    private var environment: MetalRayEnvironment?
    private struct SeaMedium {
        var extinction, tint: V3
    }
    private var seaMedium = SeaMedium(extinction: .zero, tint: .zero)
    private var history: (any MTLTexture)?
    private var liveAdaptiveBuffer: (any MTLBuffer)?
    private var denoiser: MetalRayDenoise?
    private var liveFilter: MetalRayDenoise.Targets?
    private var previous: RenderScene?
    private var previousBounces = 0
    private var previousClamp: Float = 0
    private var previousExposure: Float?
    private var previousDenoise = false
    private var previousEDR: Bool?
    private var previousAdaptive: AdaptiveSampling?

    /// Whether the default Metal device supports hardware ray tracing.
    public static var isSupported: Bool {
        guard let device = MTLCreateSystemDefaultDevice() else { return false }
        return device.supportsRaytracing && device.argumentBuffersSupport == .tier2
            && device.readWriteTextureSupport == .tier2
    }

    /// Whether progressive viewport accumulation has reached `target` samples.
    public func hasConverged(target: Int) -> Bool {
        accumulatedSamples >= max(1, target)
    }

    /// Wait for in-flight submissions and discard progressive viewport history.
    /// Keeps compiled pipelines and cached acceleration structures so resuming stays fast.
    public func reset() {
        while !pending.isEmpty {
            let command = pending.removeFirst()
            command.waitUntilCompleted()
            if command.error != nil {
                world = nil
                worldEmissionLights = []
            }
        }
        history = nil
        liveAdaptiveBuffer = nil
        liveFilter = nil
        compositeEngine = nil
        rayObjectIDTex = nil
        rayDepthTex = nil
        rayGuidesValid = false
        previousDrawObjects = []
        lastCompositeError = nil
        previous = nil
        previousBounces = 0
        previousClamp = 0
        previousExposure = nil
        previousDenoise = false
        previousEDR = nil
        previousAdaptive = nil
        accumulatedSamples = 0
    }

    private var effectiveClamp: Float {
        guard let clamp, clamp.isFinite, clamp > 0 else { return 0 }
        return clamp
    }

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsRaytracing,
              device.argumentBuffersSupport == .tier2, device.readWriteTextureSupport == .tier2,
              let queue = device.makeCommandQueue(maxCommandBufferCount: 3) else {
            throw MetalFailure("Metal ray tracing unavailable; use --cpu-trace for a CPU capture")
        }
        self.device = device
        self.queue = queue
        let options = MTLCompileOptions()
        options.languageVersion = .version3_1
        let library = try device.makeLibrary(source: meridianMetalSource + meridianVolumeCommonSource + meridianRaySource + meridianRayDenoiseSource + meridianRayPrimaryGuidesSource,
                                             options: options)
        self.library = library
        _ = try Self.makeSkyPipeline(device: device, library: library, cache: &skyPipelines,
                                     hasVolumes: false, adaptive: false, hasAOVs: false)
        _ = try Self.makeIntegratePipeline(device: device, library: library, cache: &integratePipelines,
                                           guided: false, hasVolumes: false, adaptive: false,
                                           hasAOVs: false, hasPrincipled: false, hasLightLinking: false)
    }

    private static func makeSkyPipeline(device: any MTLDevice, library: any MTLLibrary,
                                        cache: inout [UInt8: any MTLComputePipelineState],
                                        hasVolumes: Bool, adaptive: Bool, hasAOVs: Bool) throws -> any MTLComputePipelineState {
        let key: UInt8 = (hasVolumes ? 1 : 0) | (adaptive ? 2 : 0) | (hasAOVs ? 4 : 0)
        if let cached = cache[key] { return cached }
        let c = MTLFunctionConstantValues()
        var v = hasVolumes, a = adaptive, o = hasAOVs
        c.setConstantValue(&v, type: .bool, index: 1)
        c.setConstantValue(&a, type: .bool, index: 2)
        c.setConstantValue(&o, type: .bool, index: 3)
        let fn = try library.makeFunction(name: "pathSky", constantValues: c)
        let pipeline = try device.makeComputePipelineState(function: fn)
        cache[key] = pipeline
        return pipeline
    }

    private static func makeIntegratePipeline(device: any MTLDevice, library: any MTLLibrary,
                                              cache: inout [UInt8: any MTLComputePipelineState],
                                              guided: Bool, hasVolumes: Bool, adaptive: Bool,
                                              hasAOVs: Bool, hasPrincipled: Bool,
                                              hasLightLinking: Bool) throws -> any MTLComputePipelineState {
        let key: UInt8 = (guided ? 1 : 0) | (hasVolumes ? 2 : 0) | (adaptive ? 4 : 0)
            | (hasAOVs ? 8 : 0) | (hasPrincipled ? 16 : 0) | (hasLightLinking ? 32 : 0)
        if let cached = cache[key] { return cached }
        let c = MTLFunctionConstantValues()
        var g = guided, v = hasVolumes, a = adaptive, o = hasAOVs, p = hasPrincipled, l = hasLightLinking
        c.setConstantValue(&g, type: .bool, index: 0)
        c.setConstantValue(&v, type: .bool, index: 1)
        c.setConstantValue(&a, type: .bool, index: 2)
        c.setConstantValue(&o, type: .bool, index: 3)
        c.setConstantValue(&p, type: .bool, index: 4)
        c.setConstantValue(&l, type: .bool, index: 5)
        let fn = try library.makeFunction(name: "pathIntegrate", constantValues: c)
        let pipeline = try device.makeComputePipelineState(function: fn)
        cache[key] = pipeline
        return pipeline
    }

    private func validate(_ scene: RenderScene, samples: Int, bounces: Int) throws {
        guard scene.camera.isValid else { throw MetalFailure("Invalid path tracing camera") }
        guard RayRenderer.sampleRange.contains(samples), RayRenderer.bounceRange.contains(bounces) else {
            throw MetalFailure("Path tracing requires \(RayRenderer.sampleRange) samples and \(RayRenderer.bounceRange) bounces")
        }
    }

    private func finishOldest() throws {
        let command = pending.removeFirst()
        command.waitUntilCompleted()
        if let error = command.error {
            // A failed build invalidates all acceleration structures in its batch.
            world = nil
            worldEmissionLights = []
            previous = nil
            accumulatedSamples = 0
            throw error
        }
    }

    private func begin() throws -> any MTLCommandBuffer {
        if pending.count == 3 { try finishOldest() }
        guard let command = queue.makeCommandBuffer() else { throw MetalFailure("Cannot create Metal ray command buffer") }
        return command
    }

    private func submit(_ command: any MTLCommandBuffer) {
        command.commit()
        pending.append(command)
    }

    private func prepare(_ scene: RenderScene) throws -> MetalRayWorld {
        let world = try self.world ?? MetalRayWorld(device: device)
        panorama = try scene.imageLighting.map { lighting in
            try sceneTextures.resource(for: lighting.probe.panorama) { try metalTexture($0, device: device) }
        }
        environment = try MetalRayEnvironment.matching(scene.imageLighting, previous: environment, device: device)
        shoreline = try scene.shorelineAtlas.map { chart in
            try sceneTextures.resource(for: chart) { try metalTexture($0, device: device) }
        }
        seaMedium = SeaMedium(extinction: scene.ocean?.bedExtinction ?? .zero, tint: scene.ocean?.color ?? .zero)
        sceneTextures.endFrame()
        if scene.volumes.isEmpty {
            preparedVolumes = nil
        } else {
            preparedVolumes = try volumeCache.prepare(scene.volumes, device: device)
        }
        if world.matches(scene.allDraws),
           scene.allDraws.elementsEqual(worldEmissionLights, by: { $0.material.emissionLight == $1 }) {
            self.world = world
            return world
        }
        // Drain in-flight work before rebuilding so evicted BLAS, geometry, or
        // texture caches cannot be dropped while an earlier command buffer reads them.
        while !pending.isEmpty { try finishOldest() }
        previous = nil
        accumulatedSamples = 0
        let command = try begin()
        command.label = "Build ray tracing acceleration structures"
        // Publish the cache only after all builds are encoded and committed. A
        // partial failure must not leave unbuilt mesh handles in the next frame.
        self.world = nil
        worldEmissionLights = []
        try world.rebuild(scene.allDraws, in: command)
        submit(command)
        self.world = world
        worldEmissionLights = scene.allDraws.map(\.material.emissionLight)
        return world
    }

    private func image(_ settings: RenderSettings, capture: Bool) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float,
            width: settings.renderWidth, height: settings.renderHeight, mipmapped: false)
        descriptor.storageMode = capture ? (device.hasUnifiedMemory ? .shared : .managed) : .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let image = device.makeTexture(descriptor: descriptor)
        else { throw MetalFailure("Cannot allocate Metal path accumulation texture") }
        return image
    }

    private func makeFilter(_ settings: RenderSettings, capture: Bool) throws -> MetalRayDenoise.Targets {
        let program = try denoiser ?? MetalRayDenoise(library)
        denoiser = program
        return try MetalRayDenoise.Targets(program: program, output: image(settings, capture: capture))
    }

    private func encode(_ world: MetalRayWorld, frame: inout FrameUniforms, areaLights: inout AreaLightUniforms,
                        image: any MTLTexture, filter: MetalRayDenoise.Targets?,
                        adaptive: AdaptiveSampling? = nil, adaptiveBuffer: (any MTLBuffer)? = nil,
                        aovParams: PathAOVParams? = nil, aovBuffer: (any MTLBuffer)? = nil,
                        hasLightLinking: Bool = false,
                        from: Int, samples: Int, bounces: Int, y: Int, rows: Int, seed: UInt32 = 0,
                        in command: any MTLCommandBuffer) throws {
        guard let encoder = command.makeComputeCommandEncoder() else { throw MetalFailure("Cannot encode Metal ray tracing") }
        let hasVolumes = preparedVolumes != nil
        let useAdaptive = adaptive != nil && adaptiveBuffer != nil
        let useAOVs = aovParams != nil && aovBuffer != nil
        let pipeline: any MTLComputePipelineState
        if world.isEmpty {
            pipeline = try Self.makeSkyPipeline(device: device, library: library, cache: &skyPipelines,
                                                hasVolumes: hasVolumes, adaptive: useAdaptive, hasAOVs: useAOVs)
        } else {
            pipeline = try Self.makeIntegratePipeline(device: device, library: library, cache: &integratePipelines,
                                                      guided: filter != nil, hasVolumes: hasVolumes,
                                                      adaptive: useAdaptive, hasAOVs: useAOVs,
                                                      hasPrincipled: world.hasPrincipled,
                                                      hasLightLinking: hasLightLinking)
        }
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        var batch = SIMD4<UInt32>(UInt32(from), UInt32(samples), UInt32(bounces), UInt32(y))
        encoder.setBytes(&batch, length: MemoryLayout.size(ofValue: batch), index: 1)
        var seed = seed
        encoder.setBytes(&seed, length: MemoryLayout<UInt32>.size, index: 6)
        world.bind(encoder)
        MetalRayEnvironment.bind(environment, to: encoder, empty: world.emptyBuffer)
        var limit = effectiveClamp
        encoder.setBytes(&limit, length: MemoryLayout<Float>.size, index: 14)
        encoder.setBytes(&areaLights, length: MemoryLayout<AreaLightUniforms>.stride, index: 15)
        encoder.setTexture(image, index: 0)
        encoder.setTexture(panorama ?? world.white, index: 3)
        if !world.isEmpty {
            encoder.setTexture(shoreline ?? world.white, index: 4)
            encoder.setBytes(&seaMedium, length: MemoryLayout<SeaMedium>.stride, index: 5)
        }
        if let prepared = preparedVolumes {
            var batch = prepared.batch
            encoder.setBytes(&batch, length: MemoryLayout<VolumeBatchGPU>.stride, index: 16)
            for i in 0..<prepared.textures.count {
                encoder.setTexture(prepared.textures[i], index: 5 + i)
            }
        }
        if let adaptive, let adaptiveBuffer {
            var params = PathAdaptiveParams(threshold: adaptive.noiseThreshold,
                                            minSamples: UInt32(adaptive.minSamples),
                                            width: UInt32(image.width))
            encoder.setBytes(&params, length: MemoryLayout<PathAdaptiveParams>.stride, index: 17)
            encoder.setBuffer(adaptiveBuffer, offset: 0, index: 18)
        }
        if var aovParams, let aovBuffer {
            encoder.setBytes(&aovParams, length: MemoryLayout<PathAOVParams>.stride, index: 19)
            encoder.setBuffer(aovBuffer, offset: 0, index: 20)
        }
        filter?.bind(encoder)
        let width = pipeline.threadExecutionWidth
        let height = min(4, pipeline.maxTotalThreadsPerThreadgroup / width)
        encoder.dispatchThreads(MTLSize(width: image.width, height: rows, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        encoder.endEncoding()
    }

    /// Synchronous capture before display mapping, without a window or drawable.
    /// Filtering is opt-in so HDR exports are raw Monte Carlo estimates by default.
    /// Every call starts a fresh accumulation. Sequences pass a per-frame seed so
    /// noise decorrelates between frames; seed 0 reproduces still captures.
    public func render(_ scene: RenderScene, settings: RenderSettings, samples: Int, bounces: Int,
                       denoise: Bool = false, seed: UInt32 = 0,
                       noiseThreshold: Float? = nil, minSamples: Int? = nil) throws -> HDRFrame {
        try renderCore(scene, settings: settings, samples: samples, bounces: bounces,
                       denoise: denoise, seed: seed, noiseThreshold: noiseThreshold,
                       minSamples: minSamples, passes: []).frame
    }

    /// Synchronous capture that also evaluates any requested expanded AOV passes
    /// (`position`, `uv`, `ao`, `mist`, `shadow`, `diffuse`, `specular`, `indirect`,
    /// plus beauty-aligned `emission` when paired with a lighting AOV). Unrequested
    /// passes allocate zero GPU memory and stay empty in the returned `PassFrame`.
    public func renderWithPasses(_ scene: RenderScene, settings: RenderSettings, samples: Int, bounces: Int,
                                 denoise: Bool = false, seed: UInt32 = 0,
                                 noiseThreshold: Float? = nil, minSamples: Int? = nil,
                                 passes: Set<RenderPass>) throws -> (frame: HDRFrame, passes: PassFrame) {
        try renderCore(scene, settings: settings, samples: samples, bounces: bounces,
                       denoise: denoise, seed: seed, noiseThreshold: noiseThreshold,
                       minSamples: minSamples, passes: passes)
    }

    private func renderCore(_ scene: RenderScene, settings: RenderSettings, samples: Int, bounces: Int,
                            denoise: Bool, seed: UInt32,
                            noiseThreshold: Float?, minSamples: Int?,
                            passes: Set<RenderPass>) throws -> (frame: HDRFrame, passes: PassFrame) {
        try validate(scene, samples: samples, bounces: bounces)
        let adaptive = try AdaptiveSampling.resolve(noiseThreshold: noiseThreshold ?? self.noiseThreshold,
                                                    minSamples: minSamples ?? self.minSamples,
                                                    samples: samples)
        let world = try prepare(scene)
        let filter = denoise && !world.isEmpty ? try makeFilter(settings, capture: true) : nil
        let image = try image(settings, capture: filter == nil)
        let output = filter?.output ?? image
        let width = image.width, height = image.height
        let pixelCount = width * height
        let readOptions: MTLResourceOptions = device.hasUnifiedMemory ? .storageModeShared : .storageModeManaged
        var adaptiveBuffer: (any MTLBuffer)?
        if adaptive != nil {
            let length = max(16, pixelCount * MemoryLayout<PathAdaptiveState>.stride)
            guard length <= device.maxBufferLength,
                  let buf = device.makeBuffer(length: length, options: readOptions) else {
                throw MetalFailure("Cannot allocate Metal adaptive sampling buffer")
            }
            adaptiveBuffer = buf
        }
        let includeEmit = !passes.isDisjoint(with: RenderPass.lightingAOVs) && passes.contains(.emission)
        let aovMask = RayAOVMask(passes, includeEmission: includeEmit)
        let aovParams = aovMask.isEmpty ? nil : PathAOVParams(mask: aovMask, width: width)
        var aovBuffer: (any MTLBuffer)?
        if let aovParams, aovParams.stride > 0 {
            let length = max(16, pixelCount * Int(aovParams.stride) * MemoryLayout<Float>.stride)
            guard length <= device.maxBufferLength,
                  let buf = device.makeBuffer(length: length, options: readOptions) else {
                throw MetalFailure("Cannot allocate Metal AOV buffer")
            }
            aovBuffer = buf
        }
        var frame = FrameUniforms(rayScene: scene, width: width, height: height)
        var areaLights = AreaLightUniforms(rayScene: scene)
        // Bound GPU work per command even for large, many-bounce captures. Queue
        // several bands ahead of the GPU; never read intermediate results on CPU.
        let paths = (1 << 23) / ((bounces + 1) * (1 + scene.lights.count + scene.areaLights.count))
        let rows = min(height, max(1, paths / width))
        let batch = min(16, max(1, paths / (width * rows)))
        for y in stride(from: 0, to: height, by: rows) {
            let count = min(height - y, rows)
            for start in stride(from: 0, to: samples, by: batch) {
                try autoreleasepool {
                    let command = try begin()
                    command.label = "Integrate path samples"
                    try encode(world, frame: &frame, areaLights: &areaLights, image: image, filter: filter,
                               adaptive: adaptive, adaptiveBuffer: adaptiveBuffer,
                               aovParams: aovParams, aovBuffer: aovBuffer,
                               hasLightLinking: scene.hasLightLinking,
                               from: start, samples: min(samples - start, batch), bounces: bounces,
                               y: y, rows: count, seed: seed, in: command)
                    let last = y + count == height && start + batch >= samples
                    if last { try filter?.filter(image, samples: samples, camera: scene.camera, adaptive: adaptiveBuffer, in: command) }
                    if last && !device.hasUnifiedMemory {
                        if let blit = command.makeBlitCommandEncoder() {
                            if output.storageMode == .managed { blit.synchronize(resource: output) }
                            if let adaptiveBuffer { blit.synchronize(resource: adaptiveBuffer) }
                            if let aovBuffer { blit.synchronize(resource: aovBuffer) }
                            blit.endEncoding()
                        } else {
                            throw MetalFailure("Cannot read Metal capture")
                        }
                    }
                    submit(command)
                }
            }
        }
        while !pending.isEmpty { try finishOldest() }
        // SIMD3<Float> has a fourth padding lane matching the texture's alpha.
        let pixels = [V3](unsafeUninitializedCapacity: pixelCount) { pixels, count in
            output.getBytes(pixels.baseAddress!, bytesPerRow: width * MemoryLayout<V3>.stride,
                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            count = pixels.count
        }
        if let adaptive, let adaptiveBuffer {
            let ptr = adaptiveBuffer.contents().bindMemory(to: PathAdaptiveState.self, capacity: pixelCount)
            var totalSamples: UInt64 = 0
            var convergedPixels: UInt64 = 0
            var counts: [UInt32]? = recordSampleCounts ? [UInt32](repeating: 0, count: pixelCount) : nil
            for i in 0..<pixelCount {
                let st = ptr[i]
                totalSamples &+= UInt64(st.count)
                if st.converged != 0 { convergedPixels &+= 1 }
                counts?[i] = st.count
            }
            lastAdaptiveStats = AdaptiveStats.summarize(totalSamples: totalSamples, convergedPixels: convergedPixels,
                                                        pixelCount: pixelCount, minSamples: adaptive.minSamples,
                                                        maxSamples: samples)
            lastSampleCounts = counts
        } else {
            lastAdaptiveStats = nil
            lastSampleCounts = nil
        }
        var passFrame = PassFrame(width: width, height: height)
        if let aovParams, let aovBuffer, aovParams.stride > 0 {
            let stride = Int(aovParams.stride)
            let ptr = aovBuffer.contents().bindMemory(to: Float.self, capacity: pixelCount * stride)
            let eye = scene.camera.position
            if aovParams.posOffset >= 0 {
                let off = Int(aovParams.posOffset)
                passFrame.position = (0..<pixelCount).map { i in
                    let b = i * stride + off
                    let rel = V3(ptr[b], ptr[b + 1], ptr[b + 2])
                    return rel == .zero ? .zero : V3(eye + D3(rel))
                }
            }
            if aovParams.uvOffset >= 0 {
                let off = Int(aovParams.uvOffset)
                passFrame.uv = (0..<pixelCount).map { i in
                    let b = i * stride + off
                    return V2(ptr[b], ptr[b + 1])
                }
            }
            func unpack1(_ offset: Int32) -> [Float] {
                guard offset >= 0 else { return [] }
                let off = Int(offset)
                return (0..<pixelCount).map { ptr[$0 * stride + off] }
            }
            func unpack3(_ offset: Int32) -> [V3] {
                guard offset >= 0 else { return [] }
                let off = Int(offset)
                return (0..<pixelCount).map { i in
                    let b = i * stride + off
                    return V3(ptr[b], ptr[b + 1], ptr[b + 2])
                }
            }
            passFrame.ao = unpack1(aovParams.aoOffset)
            passFrame.mist = unpack1(aovParams.mistOffset)
            passFrame.shadow = unpack1(aovParams.shadowOffset)
            passFrame.diffuse = unpack3(aovParams.diffOffset)
            passFrame.specular = unpack3(aovParams.specOffset)
            passFrame.indirect = unpack3(aovParams.indOffset)
            passFrame.emission = unpack3(aovParams.emitOffset)
        }
        return (HDRFrame(width: width, height: height, pixels: pixels), passFrame)
    }

    private func display(_ format: MTLPixelFormat, transformed: Bool = false) throws -> any MTLRenderPipelineState {
        if transformed {
            if let result = displaysTransformed[format] { return result }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "fullscreen")
            descriptor.fragmentFunction = library.makeFunction(name: "displayTransformed")
            descriptor.colorAttachments[0].pixelFormat = format
            let result = try device.makeRenderPipelineState(descriptor: descriptor)
            displaysTransformed[format] = result
            return result
        }
        if let result = displays[format] { return result }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "fullscreen")
        descriptor.fragmentFunction = library.makeFunction(name: "display")
        descriptor.colorAttachments[0].pixelFormat = format
        let result = try device.makeRenderPipelineState(descriptor: descriptor)
        displays[format] = result
        return result
    }

    private func encodeRayPrimaryGuides(_ scene: RenderScene, world: MetalRayWorld, width: Int, height: Int, grid: Int,
                                        in command: any MTLCommandBuffer) throws {
        if rayGuidesPipeline == nil || rayClearGuidesPipeline == nil {
            guard let traceFn = library.makeFunction(name: "compRayPrimaryGuides"),
                  let clearFn = library.makeFunction(name: "compRayClearGuides") else {
                throw MetalFailure("Missing Metal ray primary-guide kernels")
            }
            rayGuidesPipeline = try device.makeComputePipelineState(function: traceFn)
            rayClearGuidesPipeline = try device.makeComputePipelineState(function: clearFn)
        }
        let wID = width * grid, hID = height * grid
        func makeTex(_ format: MTLPixelFormat, _ width: Int, _ height: Int) throws -> any MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            desc.storageMode = .private
            desc.usage = [.shaderRead, .shaderWrite]
            guard let tex = device.makeTexture(descriptor: desc) else {
                throw MetalFailure("Cannot allocate Metal ray guide texture")
            }
            return tex
        }
        if rayObjectIDTex?.width != wID || rayObjectIDTex?.height != hID || rayDepthTex?.width != width || rayDepthTex?.height != height {
            rayObjectIDTex = try makeTex(.r32Uint, wID, hID)
            rayDepthTex = try makeTex(.r32Float, width, height)
        }
        guard let encoder = command.makeComputeCommandEncoder() else {
            throw MetalFailure("Cannot encode Metal ray primary guides")
        }
        encoder.label = "Ray primary guides"
        if world.isEmpty {
            let pso = rayClearGuidesPipeline!
            encoder.setComputePipelineState(pso)
            encoder.setTexture(rayObjectIDTex!, index: 0)
            encoder.setTexture(rayDepthTex!, index: 1)
            let w = pso.threadExecutionWidth
            let h = min(4, pso.maxTotalThreadsPerThreadgroup / w)
            encoder.dispatchThreads(MTLSize(width: wID, height: hID, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
            encoder.endEncoding()
            return
        }
        let ids = scene.allDraws.compactMap { $0.mesh.indexCount > 0 ? $0.object : nil }
        let idBytes = max(4, ids.count * MemoryLayout<UInt32>.stride)
        let idBuffer = ids.isEmpty
            ? device.makeBuffer(length: idBytes, options: .storageModeShared)
            : ids.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: idBytes, options: .storageModeShared) }
        guard let idBuffer else { throw MetalFailure("Cannot allocate Metal ray object-ID buffer") }
        let pso = rayGuidesPipeline!
        encoder.setComputePipelineState(pso)
        world.bind(encoder)
        var frame = FrameUniforms(rayScene: scene, width: width, height: height)
        encoder.setBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        encoder.setBuffer(idBuffer, offset: 0, index: 1)
        encoder.setTexture(rayObjectIDTex!, index: 0)
        encoder.setTexture(rayDepthTex!, index: 1)
        let w = pso.threadExecutionWidth
        let h = min(4, pso.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreads(MTLSize(width: wID, height: hID, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        encoder.endEncoding()
    }

    private func matches(_ scene: RenderScene, bounces: Int, clamp: Float, exposure: Float,
                         denoise: Bool, edr: Bool, adaptive: AdaptiveSampling?) -> Bool {
        guard let previous else { return false }
        return previousBounces == bounces && previousClamp == clamp
            && previousExposure == exposure && previousDenoise == denoise && previousEDR == edr
            && previousAdaptive == adaptive
            && previous.camera == scene.camera && previous.time == scene.time
            && previous.sunDirection == scene.sunDirection && previous.sunColor == scene.sunColor
            && previous.fogDensity == scene.fogDensity && previous.waterLevel == scene.waterLevel
            && previous.weather == scene.weather && previous.cloudOffset == scene.cloudOffset
            && previous.imageLighting == scene.imageLighting
            && previous.effects == scene.effects
            && previous.ocean == scene.ocean && previous.waterTime == scene.waterTime
            && previous.oceanContact === scene.oceanContact
            && BasinFilm.matches(previous.basinFilm,scene.basinFilm)
            && previous.skin == scene.skin
            && previous.shelters == scene.shelters
            && previous.cloudCover == scene.cloudCover && previous.flash == scene.flash
            && previous.lights == scene.lights && previous.areaLights == scene.areaLights
            && previous.pointLightLinkBits == scene.pointLightLinkBits
            && previous.areaLightLinkBits == scene.areaLightLinkBits
            && previous.clipBelowWater == scene.clipBelowWater
            && previous.volumes == scene.volumes
    }

    /// Trace one additional sample per frame until the still image reaches the
    /// requested budget. Camera, scene or presentation-setting changes immediately
    /// discard stale paths. Returns `true` when a drawable was presented.
    @discardableResult
    @MainActor public func present(_ scene: RenderScene, settings: RenderSettings, samples: Int, bounces: Int,
                                   in view: MTKView, edr: Bool, denoise: Bool = true,
                                   transform: DisplayTransform = .filmic, grade: CompositeStack? = nil,
                                   frameIndex: Int = 0, assetRoot: URL? = nil) throws -> Bool {
        try validate(scene, samples: samples, bounces: bounces)
        let headroom = try configureMetalView(view, device: device, edr: edr)
        guard let drawable = view.currentDrawable,
              drawable.texture.width > 0, drawable.texture.height > 0 else { return false }
        try encodePresentation(scene, settings: settings, samples: samples, bounces: bounces,
                               target: drawable.texture, drawable: drawable, edr: edr, headroom: headroom,
                               denoise: denoise, transform: transform, grade: grade,
                               frameIndex: frameIndex, assetRoot: assetRoot)
        return true
    }

    @MainActor func presentOffscreen(_ scene: RenderScene, settings: RenderSettings, samples: Int, bounces: Int,
                                     to target: any MTLTexture, edr: Bool = false, headroom: Float = 0,
                                     denoise: Bool = true, transform: DisplayTransform = .filmic,
                                     grade: CompositeStack? = nil, frameIndex: Int = 0,
                                     assetRoot: URL? = nil) throws {
        try validate(scene, samples: samples, bounces: bounces)
        try encodePresentation(scene, settings: settings, samples: samples, bounces: bounces,
                               target: target, drawable: nil, edr: edr, headroom: headroom,
                               denoise: denoise, transform: transform, grade: grade,
                               frameIndex: frameIndex, assetRoot: assetRoot)
        while !pending.isEmpty { try finishOldest() }
    }

    @MainActor private func encodePresentation(_ scene: RenderScene, settings: RenderSettings, samples: Int, bounces: Int,
                                               target: any MTLTexture, drawable: (any CAMetalDrawable)?,
                                               edr: Bool, headroom: Float, denoise: Bool,
                                               transform: DisplayTransform, grade: CompositeStack?,
                                               frameIndex: Int, assetRoot: URL?) throws {
        let world = try prepare(scene)
        let width = settings.renderWidth, height = settings.renderHeight
        let history: any MTLTexture
        if let image = self.history, image.width == width, image.height == height {
            history = image
        } else {
            history = try image(settings, capture: false)
            self.history = history
            previous = nil
            rayGuidesValid = false
        }
        let clamp = effectiveClamp
        let adaptive = try AdaptiveSampling.resolve(
            noiseThreshold: noiseThreshold,
            minSamples: AdaptiveSampling.clampedMinSamples(minSamples, for: samples),
            samples: samples
        )
        if adaptive != nil {
            let needed = max(16, width * height * MemoryLayout<PathAdaptiveState>.stride)
            if liveAdaptiveBuffer?.length != needed {
                liveAdaptiveBuffer = device.makeBuffer(length: needed, options: .storageModePrivate)
                previous = nil
            }
        } else {
            liveAdaptiveBuffer = nil
        }
        let useDenoise = denoise && !world.isEmpty
        if useDenoise {
            if liveFilter?.output.width != width || liveFilter?.output.height != height {
                liveFilter = try makeFilter(settings, capture: false)
                previous = nil // New guides require the unjittered center sample.
            }
        } else {
            liveFilter = nil
        }
        let command = try begin()
        let restart = !matches(scene, bounces: bounces, clamp: clamp, exposure: settings.exposure,
                               denoise: useDenoise, edr: edr, adaptive: adaptive) || accumulatedSamples > samples
        if restart { rayGuidesValid = false }
        let start = restart ? 0 : accumulatedSamples
        if start < samples {
            var frame = FrameUniforms(rayScene: scene, width: width, height: height)
            var areaLights = AreaLightUniforms(rayScene: scene)
            try encode(world, frame: &frame, areaLights: &areaLights, image: history, filter: liveFilter,
                       adaptive: adaptive, adaptiveBuffer: liveAdaptiveBuffer,
                       hasLightLinking: scene.hasLightLinking,
                       from: start, samples: 1, bounces: bounces, y: 0, rows: height, in: command)
            try liveFilter?.filter(history, samples: start + 1, camera: scene.camera, adaptive: liveAdaptiveBuffer, in: command)
        }
        var displaySource: any MTLTexture = liveFilter?.output ?? history
        if let activeGrade = grade, activeGrade.hasActiveLiveGrade {
            let req = activeGrade.requiredPasses
            let needsObject = req.contains(.object)
            let needsDepth = req.contains(.depth)
            let reference = try activeGrade.referenceGuides(scene, width: width, height: height, device: device)
            let grid = needsObject ? metalMaskGrid(width, height) : 1
            let drawObjects = needsObject ? scene.allDraws.compactMap { $0.mesh.indexCount > 0 ? $0.object : nil } : []
            if reference == nil && (needsObject || needsDepth) {
                let sizeChanged = rayObjectIDTex?.width != width * grid || rayObjectIDTex?.height != height * grid
                    || rayDepthTex?.width != width || rayDepthTex?.height != height
                let idsChanged = needsObject && drawObjects != previousDrawObjects
                if !rayGuidesValid || sizeChanged || idsChanged {
                    try encodeRayPrimaryGuides(scene, world: world, width: width, height: height, grid: grid, in: command)
                    rayGuidesValid = true
                    previousDrawObjects = drawObjects
                }
            } else {
                rayObjectIDTex = nil
                rayDepthTex = nil
                rayGuidesValid = false
                previousDrawObjects = []
            }
            let depthInput: MetalCompositeDepth? = needsDepth ? (reference?.depth ?? rayDepthTex.map { .linear($0) }) : nil
            if compositeEngine == nil { compositeEngine = try MetalComposite.make(device: device) }
            displaySource = try compositeEngine!.apply(
                activeGrade, to: displaySource, depth: depthInput, objectID: reference?.objects ?? rayObjectIDTex,
                maskGrid: reference == nil ? grid : 0,
                frameIndex: frameIndex, assetRoot: assetRoot, passes: reference?.passes ?? [:]
            ) { pass in
                let desc = MTLRenderPassDescriptor()
                desc.colorAttachments[0].texture = pass.target
                desc.colorAttachments[0].loadAction = .dontCare
                desc.colorAttachments[0].storeAction = .store
                guard let enc = command.makeRenderCommandEncoder(descriptor: desc) else {
                    throw MetalFailure("Cannot encode Metal ray composite pass")
                }
                enc.label = pass.pipeline.label
                enc.setRenderPipelineState(pass.pipeline)
                for (tex, idx) in pass.textures { enc.setFragmentTexture(tex, index: idx) }
                var uniforms = pass.uniforms
                enc.setFragmentBytes(&uniforms, length: MemoryLayout<MetalComposite.Uniforms>.stride, index: 0)
                if let idBuf = pass.idBuffer { enc.setFragmentBuffer(idBuf, offset: pass.idOffset, index: 1) }
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
            lastCompositeError = compositeEngine?.lastError
        } else {
            compositeEngine = nil
            rayObjectIDTex = nil
            rayDepthTex = nil
            rayGuidesValid = false
            previousDrawObjects = []
            lastCompositeError = nil
        }
        let transformed = transform != .filmic
        let pipeline = try display(target.pixelFormat, transformed: transformed)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { throw MetalFailure("Cannot present Metal path tracing result") }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(displaySource, index: 0)
        let params = V4(Float(displaySource.width) / Float(target.width),
                        Float(displaySource.height) / Float(target.height),
                        exp2f(settings.exposure), headroom)
        if transformed {
            var uniforms = MetalPost.Uniforms(params: params, inverseDepth: .zero, mode: transform.gpuMode, pad: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MetalPost.Uniforms>.stride, index: 0)
        } else {
            var raw = params
            encoder.setFragmentBytes(&raw, length: MemoryLayout<V4>.stride, index: 0)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        if let drawable {
            if let onPresented { drawable.addPresentedHandler { onPresented($0.presentedTime) } }
            command.present(drawable)
        }
        submit(command)
        accumulatedSamples = min(start + 1, samples)
        previous = scene
        previousBounces = bounces
        previousClamp = clamp
        previousExposure = settings.exposure
        previousDenoise = useDenoise
        previousEDR = edr
        previousAdaptive = adaptive
    }
}
#endif
