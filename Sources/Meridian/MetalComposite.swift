#if canImport(MetalKit)
import Foundation
import MetalKit

extension DisplayTransform {
    /// Integer mode matching `displayTransformMode` in `MetalShaders.swift`.
    var gpuMode: UInt32 {
        switch self {
        case .filmic: 0
        case .filmicRec709: 1
        case .agx: 2
        case .agxPunchy: 3
        case .pq: 4
        case .hlg: 5
        case .linear: 6
        }
    }
}

extension CompositeBlend {
    var gpuMode: UInt32 {
        switch self {
        case .normal: 0
        case .add: 1
        case .multiply: 2
        case .screen: 3
        case .overlay: 4
        }
    }
}

extension CompositeStack {
    /// True when the stack is enabled and actually modifies pixels (exposure or an enabled nonzero-opacity layer).
    var hasActiveLiveGrade: Bool {
        guard isEnabled else { return false }
        if graph != nil { return true }
        if let ev = exposure, ev != 0 { return true }
        return layers.contains { $0.isEnabled && $0.effectiveOpacity > 0 }
    }
}

extension Optional where Wrapped == CompositeStack {
    var hasActiveLiveGrade: Bool { self?.hasActiveLiveGrade == true }
    var activeRequiredPasses: Set<RenderPass> {
        guard let stack = self, stack.hasActiveLiveGrade else { return [] }
        return stack.requiredPasses
    }
}

/// Depth input passed to `MetalComposite` for `mist` and `mask.depth`.
enum MetalCompositeDepth {
    case raster(depth: any MTLTexture, inverseDepth: V2)
    case linear(any MTLTexture)
    case rayGuide(any MTLTexture)
}

/// Lazily allocated live GPU `CompositeStack` evaluator shared by `MetalRenderer`,
/// `DirectMetalRenderer`, and `MetalRayRenderer`. Holds zero GPU resources until
/// created, and caches baked 1D curve textures and 3D `.cube` textures across frames.
final class MetalComposite {
    /// 192-byte uniform block matching `CompUniforms` in `MetalCompositeShaders.swift`.
    struct Uniforms: BitwiseCopyable {
        var u0: V4 = .zero
        var u1: V4 = .zero
        var u2: V4 = .zero
        var u3: V4 = .zero
        var u4: V4 = .zero
        var u5: V4 = .zero
        var u6: V4 = .zero
        var u7: V4 = .zero
        var i0: SIMD4<UInt32> = .zero
        var i1: SIMD4<UInt32> = .zero
        var i2: SIMD4<UInt32> = .zero
        var i3: SIMD4<UInt32> = .zero
    }

    struct Pass {
        let pipeline: any MTLRenderPipelineState
        let target: any MTLTexture
        let textures: [(texture: any MTLTexture, index: Int)]
        let uniforms: Uniforms
        var idBuffer: (any MTLBuffer)? = nil
        var idOffset: Int = 0
    }

    typealias Compile = (_ library: any MTLLibrary, _ vertex: String, _ fragment: String,
                         _ format: MTLPixelFormat) throws -> any MTLRenderPipelineState

    private struct PipelineKey: Hashable {
        let fragment: String
        let format: UInt
    }

    private struct CurveKey: Hashable {
        let bits: [UInt32]
        init(_ points: [[Float]]) {
            var out = [UInt32]()
            out.reserveCapacity(points.count * 2)
            for pt in points {
                out.append(pt[0].bitPattern)
                out.append(pt[1].bitPattern)
            }
            bits = out
        }
    }

    private struct LUTKey: Hashable {
        let path: String
        let root: String
    }

    private struct CachedLUT {
        let texture: any MTLTexture
        let domainMin: V3
        let domainMax: V3
        let digest: String
        let modified: Date?
        let fileSize: UInt64
        var used: Bool
    }

    private struct CachedCurve {
        let texture: any MTLTexture
        var used: Bool
    }

    let device: any MTLDevice
    private let library: any MTLLibrary
    private let compile: Compile
    private var pipelines = [PipelineKey: any MTLRenderPipelineState]()

    private let dummy1D: any MTLTexture
    let dummyFloat2D: any MTLTexture
    private let dummyUInt2D: any MTLTexture
    private var ping: (any MTLTexture)?
    private var pong: (any MTLTexture)?
    let graphTargets = MetalGraphTargets()
    private var auxA: (any MTLTexture)?
    private var auxB: (any MTLTexture)?
    private var linearDepthTex: (any MTLTexture)?
    private var maskA: (any MTLTexture)?
    private var maskB: (any MTLTexture)?
    private var glarePool = [String: any MTLTexture]()
    private let dummyIDBuffer: any MTLBuffer
    private var frameIDBuffer: (any MTLBuffer)?
    private var idBufferCursor = 0

    private var curveCache = [CurveKey: CachedCurve]()
    private var lutCache = [LUTKey: CachedLUT]()

    /// Most recent LUT load/validation error on the last `apply` call, or `nil`.
    private(set) var lastError: String?
    /// Instrumentation counters used by tests to confirm steady-state cache hits.
    private(set) var curveUploadCount = 0
    private(set) var lutUploadCount = 0

    var allocatedTextureCount: Int {
        var count = 3 // dummies
        for t in [ping, pong, auxA, auxB, linearDepthTex, maskA, maskB] where t != nil { count += 1 }
        count += glarePool.count + curveCache.count + lutCache.count + graphTargets.count
        return count
    }

    init(device: any MTLDevice, library: any MTLLibrary, compile: @escaping Compile) throws {
        self.device = device
        self.library = library
        self.compile = compile

        let d1 = MTLTextureDescriptor()
        d1.textureType = .type1D
        d1.pixelFormat = .r32Float
        d1.width = 256
        d1.storageMode = .shared
        d1.usage = .shaderRead
        guard let tex1D = device.makeTexture(descriptor: d1) else {
            throw MetalFailure("Cannot allocate 1D composite dummy texture")
        }
        let identity = (0..<256).map { Float($0) / 255.0 }
        tex1D.replace(region: MTLRegionMake1D(0, 256), mipmapLevel: 0, withBytes: identity, bytesPerRow: 0)
        dummy1D = tex1D

        let df = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: 1, height: 1, mipmapped: false)
        df.storageMode = .shared
        df.usage = .shaderRead
        guard let texF = device.makeTexture(descriptor: df) else {
            throw MetalFailure("Cannot allocate 2D float composite dummy texture")
        }
        var one: Float = 1.0
        texF.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &one, bytesPerRow: 4)
        dummyFloat2D = texF

        let du = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Uint, width: 1, height: 1, mipmapped: false)
        du.storageMode = .shared
        du.usage = .shaderRead
        guard let texU = device.makeTexture(descriptor: du) else {
            throw MetalFailure("Cannot allocate 2D uint composite dummy texture")
        }
        var zero: UInt32 = 0
        texU.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 4)
        dummyUInt2D = texU

        guard let idBuf = device.makeBuffer(length: 256, options: .storageModeShared) else {
            throw MetalFailure("Cannot allocate composite dummy ID buffer")
        }
        dummyIDBuffer = idBuf
    }

    static func make(device: any MTLDevice) throws -> MetalComposite {
        let library = try device.makeLibrary(source: meridianCompositeSource, options: nil)
        return try MetalComposite(device: device, library: library) { lib, vertex, fragment, format in
            let desc = MTLRenderPipelineDescriptor()
            desc.label = fragment
            desc.vertexFunction = lib.makeFunction(name: vertex)
            desc.fragmentFunction = lib.makeFunction(name: fragment)
            desc.colorAttachments[0].pixelFormat = format
            return try device.makeRenderPipelineState(descriptor: desc)
        }
    }

    #if compiler(>=6.4) && canImport(MetalFX)
    @available(macOS 27.0, iOS 27.0, *)
    static func makeDirect(device: any MTLDevice, compiler: any MTL4Compiler) throws -> MetalComposite {
        let options = MTLCompileOptions()
        options.languageVersion = .version4_1
        let libDesc = MTL4LibraryDescriptor()
        libDesc.name = "MeridianComposite"
        libDesc.source = meridianCompositeSource
        libDesc.options = options
        let library = try compiler.makeLibrary(descriptor: libDesc)
        return try MetalComposite(device: device, library: library) { lib, vertex, fragment, format in
            func fn(_ name: String) -> MTL4LibraryFunctionDescriptor {
                let d = MTL4LibraryFunctionDescriptor()
                d.library = lib
                d.name = name
                return d
            }
            let desc = MTL4RenderPipelineDescriptor()
            desc.label = fragment
            desc.vertexFunctionDescriptor = fn(vertex)
            desc.fragmentFunctionDescriptor = fn(fragment)
            desc.colorAttachments[0].pixelFormat = format
            return try compiler.makeRenderPipelineState(descriptor: desc)
        }
    }
    #endif

    /// Conservative upper bound on the number of uniform slots consumed by `apply`
    /// (used by `DirectFrame` before opening a Metal 4 command buffer).
    static func uniformBudget(for stack: CompositeStack?) -> Int {
        guard let stack, stack.hasActiveLiveGrade else { return 0 }
        var total = 4 // depth linearization + legacy exposure + headroom
        if (stack.workingSpace ?? .rec709) != .rec709 { total += 2 }
        let nodes = stack.graph?.activeNodes ?? []
        for mask in stack.liveMasks(nodes) where !mask.isEmpty {
            total += (mask.feather ?? 0) > 0 ? 3 : 1
        }
        for node in nodes {
            // Four pyramid levels down and up plus the two Gaussian passes.
            total += node.kind == .blur ? 10 : 1
        }
        for layer in stack.liveLayers(nodes) {
            switch layer.kind {
            case .glare(let g):
                switch g.mode ?? .bloom {
                case .bloom: total += 16
                case .fogGlow: total += 52
                case .streaks: total += 6
                }
            case .lens:
                total += 4
            default:
                total += 1
            }
        }
        return total
    }

    func pipeline(_ fragment: String, format: MTLPixelFormat) throws -> any MTLRenderPipelineState {
        let key = PipelineKey(fragment: fragment, format: format.rawValue)
        if let cached = pipelines[key] { return cached }
        let made = try compile(library, "compFullscreen", fragment, format)
        pipelines[key] = made
        return made
    }

    private func ensure(_ slot: inout (any MTLTexture)?, format: MTLPixelFormat,
                        width: Int, height: Int) throws -> any MTLTexture {
        if let existing = slot, existing.width == width, existing.height == height,
           existing.pixelFormat == format {
            return existing
        }
        let made = try metalTarget(format, width: width, height: height, device: device, usage: .shaderRead)
        slot = made
        return made
    }

    private func glareTarget(_ name: String, width: Int, height: Int,
                             used: inout Set<String>) throws -> any MTLTexture {
        let key = "\(name)_\(width)x\(height)"
        used.insert(key)
        if let existing = glarePool[key] { return existing }
        let made = try metalTarget(.rgba16Float, width: width, height: height, device: device, usage: .shaderRead)
        glarePool[key] = made
        return made
    }

    private func beginCaches() {
        for key in curveCache.keys { curveCache[key]?.used = false }
        for key in lutCache.keys { lutCache[key]?.used = false }
    }

    private func sweepCaches() {
        for (key, value) in curveCache where !value.used { curveCache.removeValue(forKey: key) }
        for (key, value) in lutCache where !value.used { lutCache.removeValue(forKey: key) }
    }

    private func curveTexture(_ points: [[Float]]?) throws -> (any MTLTexture)? {
        guard let points else { return nil }
        let key = CurveKey(points)
        if var cached = curveCache[key] {
            cached.used = true
            curveCache[key] = cached
            return cached.texture
        }
        let curve = try MonotoneCurve(points: points)
        if curve.isIdentity { return nil }
        let table = curve.bakedTable(samples: 256)
        let desc = MTLTextureDescriptor()
        desc.textureType = .type1D
        desc.pixelFormat = .r32Float
        desc.width = 256
        desc.storageMode = .shared
        desc.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw MetalFailure("Cannot allocate 1D curve LUT texture")
        }
        tex.replace(region: MTLRegionMake1D(0, 256), mipmapLevel: 0, withBytes: table, bytesPerRow: 0)
        curveCache[key] = CachedCurve(texture: tex, used: true)
        curveUploadCount += 1
        return tex
    }

    private func resolveLUT(_ path: String, assetRoot: URL?) -> CachedLUT? {
        guard let assetRoot else {
            if lastError == nil {
                lastError = "LUT \"\(path)\": no workspace folder available to load .cube file."
            }
            return nil
        }
        let key = LUTKey(path: path, root: assetRoot.standardizedFileURL.path)
        let resolvedURL = try? SceneAsset.resolve(path, root: assetRoot)
        let attrs = resolvedURL.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path) }
        let modified = attrs?[.modificationDate] as? Date
        let fileSize = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        if var cached = lutCache[key], cached.modified == modified, cached.fileSize == fileSize, modified != nil {
            cached.used = true
            lutCache[key] = cached
            return cached
        }
        let parsed: CubeLUT
        do {
            parsed = try Compositor.loadLUT(path, root: assetRoot)
        } catch {
            if lastError == nil { lastError = error.localizedDescription }
            return nil
        }
        if var cached = lutCache[key], cached.digest == parsed.digest {
            cached = CachedLUT(texture: cached.texture, domainMin: parsed.domainMin, domainMax: parsed.domainMax,
                               digest: parsed.digest, modified: modified, fileSize: fileSize, used: true)
            lutCache[key] = cached
            return cached
        }
        let s = parsed.size
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba32Float
        desc.width = s
        desc.height = s
        desc.depth = s
        desc.storageMode = .shared
        desc.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: desc) else {
            if lastError == nil { lastError = "LUT \"\(path)\": cannot allocate 3D GPU texture." }
            return nil
        }
        var packed = [SIMD4<Float>]()
        packed.reserveCapacity(parsed.entries.count)
        for v in parsed.entries { packed.append(SIMD4<Float>(v.x, v.y, v.z, 1.0)) }
        packed.withUnsafeBytes { bytes in
            tex.replace(region: MTLRegionMake3D(0, 0, 0, s, s, s), mipmapLevel: 0, slice: 0,
                        withBytes: bytes.baseAddress!, bytesPerRow: s * 16, bytesPerImage: s * s * 16)
        }
        let entry = CachedLUT(texture: tex, domainMin: parsed.domainMin, domainMax: parsed.domainMax,
                              digest: parsed.digest, modified: modified, fileSize: fileSize, used: true)
        lutCache[key] = entry
        lutUploadCount += 1
        return entry
    }

    private func packMaskIDs(include: [UInt32], exclude: [UInt32]) -> (buffer: any MTLBuffer, offset: Int) {
        let count = include.count + exclude.count
        guard count > 0, let buf = frameIDBuffer else { return (dummyIDBuffer, 0) }
        let alignedOffset = (idBufferCursor + 255) & ~255
        let ptr = buf.contents().advanced(by: alignedOffset).bindMemory(to: UInt32.self, capacity: count)
        for (i, id) in include.enumerated() { ptr[i] = id }
        for (i, id) in exclude.enumerated() { ptr[include.count + i] = id }
        idBufferCursor = alignedOffset + count * MemoryLayout<UInt32>.stride
        return (buf, alignedOffset)
    }

    /// Allocate a fresh per-frame shared buffer when any object mask is active so
    /// in-flight GPU frames never race with subsequent CPU writes.
    private func prepareMaskIDStorage(for masks: [CompositeMask]) throws {
        var totalBytes = 0
        for mask in masks {
            let count = (mask.objects?.count ?? 0) + (mask.exclude?.count ?? 0)
            if count > 0 { totalBytes += ((count * 4) + 255) & ~255 }
        }
        if totalBytes > 0 {
            guard totalBytes <= device.maxBufferLength,
                  let made = device.makeBuffer(length: totalBytes, options: .storageModeShared) else {
                throw MetalFailure("Cannot allocate composite mask ID buffer")
            }
            frameIDBuffer = made
        } else {
            frameIDBuffer = nil
        }
        idBufferCursor = 0
    }

    /// Apply `stack` to `source` in scene-linear HDR and return the graded texture.
    func apply(_ stack: CompositeStack, to source: any MTLTexture,
               depth: MetalCompositeDepth?, objectID: (any MTLTexture)?, maskGrid: Int = 1,
               frameIndex: Int, assetRoot: URL?, passes: [RenderPass: any MTLTexture] = [:],
               draw: (Pass) throws -> Void) throws -> any MTLTexture {
        lastError = nil
        guard stack.hasActiveLiveGrade else { return source }
        do { try stack.validate() } catch {
            lastError = error.localizedDescription
            if stack.graph != nil { throw error }
            return source
        }
        let width = source.width
        let height = source.height
        beginCaches()
        defer { sweepCaches() }
        let order = stack.graph?.activeNodes ?? []
        try prepareMaskIDStorage(for: stack.liveMasks(order))

        let needed = stack.requiredPasses
        var linearDepth: (any MTLTexture)? = nil
        if needed.contains(.depth), let depth {
            switch depth {
            case .linear(let tex):
                linearDepthTex = nil
                linearDepth = tex
            case .raster(let dTex, let inv):
                let dst = try ensure(&linearDepthTex, format: .r32Float, width: dTex.width, height: dTex.height)
                var u = Uniforms()
                u.u0 = V4(inv.x, inv.y, 0, 0)
                try draw(Pass(pipeline: try pipeline("compLinearizeRasterDepth", format: .r32Float),
                              target: dst, textures: [(dTex, 0)], uniforms: u))
                linearDepth = dst
            case .rayGuide(let guide):
                let dst = try ensure(&linearDepthTex, format: .r32Float, width: guide.width, height: guide.height)
                try draw(Pass(pipeline: try pipeline("compLinearizeRayGuideDepth", format: .r32Float),
                              target: dst, textures: [(guide, 0)], uniforms: Uniforms()))
                linearDepth = dst
            }
        } else {
            linearDepthTex = nil
        }
        if stack.graph != nil {
            if needed.contains(.depth), linearDepth == nil { throw CompositeError("Missing graph depth input") }
            if needed.contains(.object), objectID == nil { throw CompositeError("Missing graph object coverage") }
        }

        let scratch = Scratch()
        var usedMask = false
        var usedMaskFeather = false
        defer {
            if !usedMask { maskA = nil }
            if !usedMaskFeather { maskB = nil }
            if !scratch.usedAuxA { auxA = nil }
            if !scratch.usedAuxB { auxB = nil }
            for key in Array(glarePool.keys) where !scratch.glare.contains(key) { glarePool.removeValue(forKey: key) }
        }
        func matte(_ mask: CompositeMask?) throws -> (any MTLTexture)? {
            if let mask, !mask.isEmpty {
                let inc = mask.objects.map { Array(Set($0.map(ObjectMatte.id))).sorted() } ?? []
                let exc = mask.exclude.map { Array(Set($0.map(ObjectMatte.id))).sorted() } ?? []
                let hasDepth = mask.depth != nil && linearDepth != nil
                let mA = try ensure(&maskA, format: .r32Float, width: width, height: height)
                usedMask = true
                var mu = Uniforms()
                mu.i0 = SIMD4<UInt32>(UInt32(inc.count), UInt32(exc.count), hasDepth ? 1 : 0, mask.invert == true ? 1 : 0)
                mu.i1 = SIMD4<UInt32>(UInt32(width), UInt32(height), UInt32(maskGrid), 0)
                if let dm = mask.depth { mu.u0 = V4(dm.near, dm.far, 0, 0) }
                let packed = packMaskIDs(include: inc, exclude: exc)
                try draw(Pass(pipeline: try pipeline("compBuildMask", format: .r32Float),
                              target: mA,
                              textures: [(objectID ?? dummyUInt2D, 0), (linearDepth ?? dummyFloat2D, 1)],
                              uniforms: mu, idBuffer: packed.buffer, idOffset: packed.offset))
                if let feather = mask.feather, feather > 0 {
                    let mB = try ensure(&maskB, format: .r32Float, width: width, height: height)
                    usedMaskFeather = true
                    let halfR = max(1, min(128, Int(ceilf(feather))))
                    let sigma = max(0.25, feather / 2.5)
                    let inv2s2: Float = -0.5 / (sigma * sigma)
                    var bu = Uniforms()
                    bu.u0 = V4(inv2s2, 0, 0, 0)
                    bu.i0 = SIMD4<UInt32>(UInt32(halfR), 0, 0, 0)
                    let pso = try pipeline("compBlurMask", format: .r32Float)
                    try draw(Pass(pipeline: pso, target: mB, textures: [(mA, 0)], uniforms: bu))
                    bu.i0.y = 1
                    try draw(Pass(pipeline: pso, target: mA, textures: [(mB, 0)], uniforms: bu))
                }
                return mA
            }
            return nil
        }

        func grade(_ layers: CompositeStack, _ image: any MTLTexture) throws -> any MTLTexture {
            try applyLayers(layers, to: image, linearDepth: linearDepth, frameIndex: frameIndex,
                            assetRoot: assetRoot, scratch: scratch, matte: matte, draw: draw)
        }
        guard let graph = stack.graph else {
            graphTargets.clear()
            return try grade(stack, source)
        }
        ping = nil
        pong = nil
        return try encodeGraph(graph, order: order, stack: stack, beauty: source, depth: linearDepth,
                               passes: passes, assetRoot: assetRoot, grade: grade, matte: matte,
                               blur: { texture, radius, destination in
                                   _ = try self.blurRGBFast(texture, width: width, height: height, radius: radius,
                                                            tag: "graph", used: &scratch.glare, output: destination, draw: draw)
                               }, draw: draw)
    }

    /// Scratch is shared by all layer and stack nodes in one evaluation.
    private final class Scratch {
        var glare = Set<String>()
        var usedAuxA = false
        var usedAuxB = false
    }

    private func applyLayers(_ stack: CompositeStack, to source: any MTLTexture,
                             linearDepth: (any MTLTexture)?, frameIndex: Int, assetRoot: URL?,
                             scratch: Scratch, matte: (CompositeMask?) throws -> (any MTLTexture)?,
                             draw: (Pass) throws -> Void) throws -> any MTLTexture {
        let width = source.width, height = source.height
        var current = source
        func nextTarget() throws -> any MTLTexture {
            if graphTargets.encoding { return try graphTargets.target(like: source, avoiding: current) }
            if current === ping { return try ensure(&pong, format: .rgba16Float, width: width, height: height) }
            return try ensure(&ping, format: .rgba16Float, width: width, height: height)
        }

        let space = stack.workingSpace ?? .rec709
        let weights = space.luma
        func convert(_ matrix: SceneRGBMatrix) throws {
            var u = Uniforms()
            u.u0 = V4(matrix.red, 0)
            u.u1 = V4(matrix.green, 0)
            u.u2 = V4(matrix.blue, 0)
            let dst = try nextTarget()
            try draw(Pass(pipeline: try pipeline("compGamut", format: .rgba16Float),
                          target: dst, textures: [(current, 0)], uniforms: u))
            current = dst
        }
        if space != .rec709 { try convert(space.fromRenderer) }

        if let ev = stack.exposure, ev != 0 {
            let gain = exp2f(ev)
            let dst = try nextTarget()
            var u = Uniforms()
            u.u0 = V4(gain, gain, gain, 0)
            u.u7 = V4(1, 0, 0, 0)
            try draw(Pass(pipeline: try pipeline("compExposure", format: .rgba16Float),
                          target: dst, textures: [(current, 0), (dummyFloat2D, 1)], uniforms: u))
            current = dst
        }

        for layer in stack.layers where layer.isEnabled && layer.effectiveOpacity > 0 {
            let opacity = layer.effectiveOpacity
            let blend = layer.effectiveBlend
            let maskTex = try matte(layer.mask)

            func stamp(_ u: inout Uniforms) {
                u.u6 = V4(weights, 0)
                u.u7 = V4(opacity, maskTex != nil ? 1 : 0, 0, 0)
                u.i3 = SIMD4<UInt32>(blend.gpuMode, maskTex != nil ? 1 : 0, 0, 0)
            }
            let boundMask = maskTex ?? dummyFloat2D

            switch layer.kind {
            case .exposure(let g):
                let stops = g.stops ?? 0, temp = g.temperature ?? 0, tint = g.tint ?? 0
                if stops == 0 && temp == 0 && tint == 0 && blend == .normal { continue }
                let evGain: Float = stops == 0 ? 1 : exp2f(stops)
                let gain: V3
                if temp == 0 && tint == 0 {
                    gain = V3(repeating: evGain)
                } else {
                    let wr: Float = exp2f(temp * 0.5)
                    let wg: Float = exp2f(-tint * 0.35)
                    let wb: Float = exp2f(-temp * 0.5)
                    let invLum: Float = 1 / CompositeOps.luminance(V3(wr, wg, wb), weights: weights)
                    gain = V3(wr * invLum * evGain, wg * invLum * evGain, wb * invLum * evGain)
                }
                let dst = try nextTarget()
                var u = Uniforms()
                u.u0 = V4(gain.x, gain.y, gain.z, 0)
                stamp(&u)
                try draw(Pass(pipeline: try pipeline("compExposure", format: .rgba16Float),
                              target: dst, textures: [(current, 0), (boundMask, 1)], uniforms: u))
                current = dst

            case .cdl(let g):
                let slope = g.slope ?? V3(repeating: 1)
                let offset = g.offset ?? .zero
                let power = g.power ?? V3(repeating: 1)
                let sat = g.saturation ?? 1
                if slope == V3(repeating: 1) && offset == .zero && power == V3(repeating: 1) && sat == 1 && blend == .normal {
                    continue
                }
                let dst = try nextTarget()
                var u = Uniforms()
                u.u0 = V4(slope.x, slope.y, slope.z, sat)
                u.u1 = V4(offset.x, offset.y, offset.z, 0)
                u.u2 = V4(power.x, power.y, power.z, 0)
                u.i0 = SIMD4<UInt32>(power != V3(repeating: 1) ? 1 : 0, sat != 1 ? 1 : 0, 0, 0)
                stamp(&u)
                try draw(Pass(pipeline: try pipeline("compCDL", format: .rgba16Float),
                              target: dst, textures: [(current, 0), (boundMask, 1)], uniforms: u))
                current = dst

            case .contrast(let g):
                let contrast = g.contrast ?? 1, pivot = g.pivot ?? 0.18
                let highlights = g.highlights ?? 0, shadows = g.shadows ?? 0
                let whites = g.whites ?? 0, blacks = g.blacks ?? 0
                let hasBands = highlights != 0 || shadows != 0 || whites != 0 || blacks != 0
                if contrast == 1 && !hasBands && blend == .normal { continue }
                let dst = try nextTarget()
                var u = Uniforms()
                u.u0 = V4(contrast, pivot, 1 / pivot, 0)
                u.u1 = V4(highlights, shadows, whites, blacks)
                u.i0 = SIMD4<UInt32>(contrast != 1 ? 1 : 0, hasBands ? 1 : 0, 0, 0)
                stamp(&u)
                try draw(Pass(pipeline: try pipeline("compContrast", format: .rgba16Float),
                              target: dst, textures: [(current, 0), (boundMask, 1)], uniforms: u))
                current = dst

            case .hueSaturation(let g):
                let hue = g.hue ?? 0, sat = g.saturation ?? 1, val = g.value ?? 1
                if hue == 0 && sat == 1 && val == 1 && blend == .normal { continue }
                let dst = try nextTarget()
                var u = Uniforms()
                u.u0 = V4(hue / 360.0, sat, val, 0)
                stamp(&u)
                try draw(Pass(pipeline: try pipeline("compHueSat", format: .rgba16Float),
                              target: dst, textures: [(current, 0), (boundMask, 1)], uniforms: u))
                current = dst

            case .curves(let g):
                let mTex = try curveTexture(g.master)
                let rTex = try curveTexture(g.red)
                let gTex = try curveTexture(g.green)
                let bTex = try curveTexture(g.blue)
                if mTex == nil && rTex == nil && gTex == nil && bTex == nil && blend == .normal { continue }
                let dst = try nextTarget()
                var u = Uniforms()
                u.u0 = V4(CurvesGrade.logEpsilon, 1 / CurvesGrade.logEpsilon,
                          CurvesGrade.logSpanEV, 1 / CurvesGrade.logSpanEV)
                u.u1 = V4(CurvesGrade.logMaximum, 0, 0, 0)
                u.i0 = SIMD4<UInt32>(mTex != nil ? 1 : 0, rTex != nil ? 1 : 0, gTex != nil ? 1 : 0, bTex != nil ? 1 : 0)
                stamp(&u)
                try draw(Pass(pipeline: try pipeline("compCurves", format: .rgba16Float),
                              target: dst,
                              textures: [(current, 0), (boundMask, 1), (mTex ?? dummy1D, 2),
                                         (rTex ?? dummy1D, 3), (gTex ?? dummy1D, 4), (bTex ?? dummy1D, 5)],
                              uniforms: u))
                current = dst

            case .lut3d(let g):
                let intensity = g.intensity ?? 1
                if intensity <= 0 && blend == .normal { continue }
                guard let lut = resolveLUT(g.path, assetRoot: assetRoot) else { continue }
                let dst = try nextTarget()
                let invSpan = V3(1 / (lut.domainMax.x - lut.domainMin.x),
                                 1 / (lut.domainMax.y - lut.domainMin.y),
                                 1 / (lut.domainMax.z - lut.domainMin.z))
                var u = Uniforms()
                u.u0 = V4(lut.domainMin.x, lut.domainMin.y, lut.domainMin.z, intensity)
                u.u1 = V4(invSpan.x, invSpan.y, invSpan.z, 0)
                u.i0 = SIMD4<UInt32>(UInt32(lut.texture.width), 0, 0, 0)
                stamp(&u)
                try draw(Pass(pipeline: try pipeline("compLUT3D", format: .rgba16Float),
                              target: dst,
                              textures: [(current, 0), (boundMask, 1), (lut.texture, 2)],
                              uniforms: u))
                current = dst

            case .glare(let g):
                let mixVal = g.mix ?? 0.25
                if mixVal <= 0 && blend == .normal { continue }
                let glareMode = g.mode ?? .bloom
                let threshold = g.threshold ?? 1.0
                let softKnee = g.softKnee ?? 0.5
                let radius = g.radius ?? 16.0
                let bright = try glareTarget("bright", width: width, height: height, used: &scratch.glare)
                var bu = Uniforms()
                bu.u0 = V4(threshold, threshold * softKnee, 0, 0)
                try draw(Pass(pipeline: try pipeline("compGlareBright", format: .rgba16Float),
                              target: bright, textures: [(current, 0)], uniforms: bu))

                let glow: any MTLTexture
                switch glareMode {
                case .bloom:
                    glow = try blurRGBFast(bright, width: width, height: height, radius: radius,
                                           tag: "bloom", used: &scratch.glare, draw: draw)
                case .fogGlow:
                    let scales: [Float] = [0.5, 1.0, 2.0, 4.0]
                    var outs = [any MTLTexture]()
                    for (si, sc) in scales.enumerated() {
                        let out = try blurRGBFast(bright, width: width, height: height,
                                                  radius: max(1, radius * sc),
                                                  tag: "fog\(si)", used: &scratch.glare, draw: draw)
                        outs.append(out)
                    }
                    let combined = try glareTarget("fogOut", width: width, height: height, used: &scratch.glare)
                    var fu = Uniforms()
                    fu.u0 = V4(0.40, 0.30, 0.20, 0.10)
                    try draw(Pass(pipeline: try pipeline("compFogCombine", format: .rgba16Float),
                                  target: combined,
                                  textures: [(outs[0], 0), (outs[1], 1), (outs[2], 2), (outs[3], 3)],
                                  uniforms: fu))
                    glow = combined
                case .streaks:
                    let streakCount = g.streaks ?? 4
                    let angleDeg = g.angle ?? 0.0
                    var srcTex = bright
                    var cw = width, ch = height, cr = radius
                    if width * height > 256 * 256 && radius > 20 && width >= 64 && height >= 64 {
                        let nw = width >> 1, nh = height >> 1
                        let down = try glareTarget("streakDown", width: nw, height: nh, used: &scratch.glare)
                        try draw(Pass(pipeline: try pipeline("compDownsample2x", format: .rgba16Float),
                                      target: down, textures: [(bright, 0)], uniforms: Uniforms()))
                        srcTex = down; cw = nw; ch = nh; cr = radius * 0.5
                    }
                    let steps = max(1, min(64, Int(ceilf(cr))))
                    let stridePx: Float = max(1, cr / Float(steps))
                    let fade: Float = expf(-3.5 / Float(steps))
                    var wCur: Float = fade, wSum: Float = 0
                    for k in 0..<steps {
                        wSum += wCur * (1 - Float(k + 1) / Float(steps + 1))
                        wCur *= fade
                    }
                    let norm: Float = 1 / max(1, wSum * Float(streakCount) * 0.35)
                    let streakOut = try glareTarget("streakOut", width: cw, height: ch, used: &scratch.glare)
                    var su = Uniforms()
                    su.u0 = V4(stridePx, fade, angleDeg * (.pi / 180), (2 * .pi) / Float(streakCount))
                    su.u1 = V4(norm, 0, 0, 0)
                    su.i0 = SIMD4<UInt32>(UInt32(steps), UInt32(streakCount), 0, 0)
                    try draw(Pass(pipeline: try pipeline("compStreaks", format: .rgba16Float),
                                  target: streakOut, textures: [(srcTex, 0)], uniforms: su))
                    glow = streakOut
                }
                let dst = try nextTarget()
                var cu = Uniforms()
                cu.u0 = V4(mixVal, 0, 0, 0)
                stamp(&cu)
                try draw(Pass(pipeline: try pipeline("compGlareCombine", format: .rgba16Float),
                              target: dst, textures: [(current, 0), (boundMask, 1), (glow, 2)], uniforms: cu))
                current = dst

            case .mist(let g):
                let intensity = g.intensity ?? 1
                if intensity <= 0 && blend == .normal { continue }
                guard let linearDepth else { continue }
                let color = g.color ?? V3(repeating: 1)
                let falloff: UInt32
                switch g.falloff ?? .quadratic {
                case .linear: falloff = 0
                case .quadratic: falloff = 1
                case .inverseQuadratic: falloff = 2
                }
                let dst = try nextTarget()
                var u = Uniforms()
                u.u0 = V4(g.start ?? 0, 1 / (g.depth ?? 100), intensity, 0)
                u.u1 = V4(color.x, color.y, color.z, 0)
                u.i0 = SIMD4<UInt32>(falloff, 0, 0, 0)
                stamp(&u)
                try draw(Pass(pipeline: try pipeline("compMist", format: .rgba16Float),
                              target: dst, textures: [(current, 0), (boundMask, 1), (linearDepth, 2)], uniforms: u))
                current = dst

            case .lens(let g):
                let ca = g.chromaticAberration ?? 0
                let sharpen = g.sharpen ?? 0
                let vignette = g.vignette ?? 0
                let roundness = g.vignetteRoundness ?? 1
                let grain = g.grain ?? 0
                let grainSize = g.grainSize ?? 1
                let grainSeed = g.grainSeed ?? 0
                if ca <= 0 && sharpen <= 0 && vignette <= 0 && grain <= 0 && blend == .normal { continue }
                let cx = Float(width - 1) * 0.5
                let cy = Float(height - 1) * 0.5
                let invCx: Float = cx > 0 ? 1 / cx : 0
                let invCy: Float = cy > 0 ? 1 / cy : 0
                var working = current
                if ca > 0 && (width > 1 || height > 1) {
                    let a = try ensure(&auxA, format: .rgba16Float, width: width, height: height)
                    scratch.usedAuxA = true
                    var u = Uniforms()
                    u.u0 = V4(ca, cx, cy, 0)
                    u.u1 = V4(invCx, invCy, 1 / Float(width), 1 / Float(height))
                    try draw(Pass(pipeline: try pipeline("compLensCA", format: .rgba16Float),
                                  target: a, textures: [(working, 0)], uniforms: u))
                    working = a
                }
                if sharpen > 0 && width > 1 && height > 1 {
                    let targetTex: any MTLTexture
                    if working === auxA {
                        targetTex = try ensure(&auxB, format: .rgba16Float, width: width, height: height)
                        scratch.usedAuxB = true
                    } else {
                        targetTex = try ensure(&auxA, format: .rgba16Float, width: width, height: height)
                        scratch.usedAuxA = true
                    }
                    var u = Uniforms()
                    u.u0 = V4(sharpen, 0, 0, 0)
                    try draw(Pass(pipeline: try pipeline("compLensSharpen", format: .rgba16Float),
                                  target: targetTex, textures: [(working, 0)], uniforms: u))
                    working = targetTex
                }
                let seedA: UInt64 = UInt64(grainSeed) &* 0x9E37_79B9_7F4A_7C15
                let seedB: UInt64 = UInt64(bitPattern: Int64(frameIndex)) &+ 0xBF58_476D_1CE4_E5B9
                let frameSeed = Self.mix64(seedA ^ (seedB &* 0x94D0_49BB_1331_11EB))
                let dst = try nextTarget()
                var u = Uniforms()
                u.u0 = V4(vignette, 1 / roundness, roundness, grain)
                u.u1 = V4(cx, cy, invCx, invCy)
                u.u2 = V4(1 / grainSize, grainSize > 1.0001 ? 1 : 0, 0, 0)
                u.i0 = SIMD4<UInt32>(UInt32(truncatingIfNeeded: frameSeed),
                                     UInt32(truncatingIfNeeded: frameSeed >> 32), 0, 0)
                stamp(&u)
                try draw(Pass(pipeline: try pipeline("compLensFinish", format: .rgba16Float),
                              target: dst, textures: [(current, 0), (boundMask, 1), (working, 2)], uniforms: u))
                current = dst
            }
        }

        if space != .rec709 { try convert(space.toRenderer) }
        return current
    }

    private func blurRGBFast(_ src: any MTLTexture, width: Int, height: Int, radius: Float,
                             tag: String, used: inout Set<String>, output: (any MTLTexture)? = nil,
                             draw: (Pass) throws -> Void) throws -> any MTLTexture {
        var cur = src
        var cw = width, ch = height, cr = radius
        var chain = [(Int, Int)]()
        while cr > 10 && cw >= 64 && ch >= 64 && chain.count < 4 {
            chain.append((cw, ch))
            let nw = max(1, cw >> 1), nh = max(1, ch >> 1)
            let down = try glareTarget("down\(chain.count)", width: nw, height: nh, used: &used)
            try draw(Pass(pipeline: try pipeline("compDownsample2x", format: .rgba16Float),
                          target: down, textures: [(cur, 0)], uniforms: Uniforms()))
            cur = down; cw = nw; ch = nh; cr *= 0.5
        }
        let clampedR = max(1, cr)
        let halfR = max(1, min(128, Int(ceilf(clampedR))))
        let sigma = max(0.25, clampedR / 2.5)
        var bu = Uniforms()
        bu.u0 = V4(-0.5 / (sigma * sigma), 0, 0, 0)
        bu.i0 = SIMD4<UInt32>(UInt32(halfR), 0, 0, 0)
        let tempH = try glareTarget("blurH", width: cw, height: ch, used: &used)
        let outName = chain.isEmpty ? "blurOut_\(tag)" : "blurV"
        let tempV = try (chain.isEmpty ? output : nil) ?? glareTarget(outName, width: cw, height: ch, used: &used)
        let blurPSO = try pipeline("compBlurRGB", format: .rgba16Float)
        try draw(Pass(pipeline: blurPSO, target: tempH, textures: [(cur, 0)], uniforms: bu))
        bu.i0.y = 1
        try draw(Pass(pipeline: blurPSO, target: tempV, textures: [(tempH, 0)], uniforms: bu))
        cur = tempV
        let upPSO = try pipeline("compUpsample", format: .rgba16Float)
        for (idx, (tw, th)) in chain.reversed().enumerated() {
            let isLast = idx == chain.count - 1
            let name = isLast ? "blurOut_\(tag)" : "up\(idx)"
            let up = try (isLast ? output : nil) ?? glareTarget(name, width: tw, height: th, used: &used)
            try draw(Pass(pipeline: upPSO, target: up, textures: [(cur, 0)], uniforms: Uniforms()))
            cur = up
        }
        return cur
    }

    @inline(__always) private static func mix64(_ z0: UInt64) -> UInt64 {
        var z = z0 &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
#endif
