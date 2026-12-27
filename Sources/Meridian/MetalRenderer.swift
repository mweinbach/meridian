#if canImport(MetalKit)
import Foundation
import MetalKit
import QuartzCore

@MainActor func configureMetalView(_ view: MTKView, device: any MTLDevice, edr: Bool) throws -> Float {
    if view.device !== device { view.device = device }
    let format: MTLPixelFormat = edr ? .rgba16Float : .bgra8Unorm_srgb
    if view.colorPixelFormat != format { view.colorPixelFormat = format }
    guard let layer = view.layer as? CAMetalLayer else { throw MetalFailure("MTKView has no CAMetalLayer") }
    let space = edr ? CGColorSpace.extendedLinearSRGB : CGColorSpace.sRGB
    if layer.colorspace?.name != space { layer.colorspace = CGColorSpace(name: space) }
    #if os(macOS) || os(iOS) || os(visionOS)
    if #available(iOS 16, macCatalyst 16, *) {
        if layer.wantsExtendedDynamicRangeContent != edr { layer.wantsExtendedDynamicRangeContent = edr }
        guard edr else { return 0 }
        #if os(macOS)
        return max(1, Float(view.window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1))
        #elseif os(iOS)
        return max(1, Float(view.window?.screen.currentEDRHeadroom ?? 1))
        #else
        return 2
        #endif
    }
    #endif
    guard !edr else { throw MetalFailure("Extended dynamic range presentation is unavailable on this platform") }
    return 0
}

/// A single command queue owns the render targets. Use one renderer per concurrent view.
public final class MetalRenderer {
    public let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let post: MetalPost
    private let sky, surface, shadow, rain, strand, volumeExit: any MTLRenderPipelineState
    private let whitewater, emitterShadow: any MTLRenderPipelineState
    /// `surface` and `strand` again, with the light of emitting surfaces.
    private let surfaceLit, strandLit: any MTLRenderPipelineState
    /// `surface` and `surfaceLit` for blended box projections, made when a
    /// frame first draws one.
    private var boxed: (plain: (any MTLRenderPipelineState)?, lit: (any MTLRenderPipelineState)?)
    /// And for draws that read a second set of coordinates near forks.
    private var forked: (plain: (any MTLRenderPipelineState)?, lit: (any MTLRenderPipelineState)?)
    /// And for a modeling view that keeps the scene's light and asks for facets.
    private var faceted: (plain: (any MTLRenderPipelineState)?, lit: (any MTLRenderPipelineState)?)
    /// And for draws with active principled PBR material layers.
    private var principled: (plain: (any MTLRenderPipelineState)?, lit: (any MTLRenderPipelineState)?)
    /// Lazily compiled pipelines for scenes with analytic area lights or local shadow casters.
    private var areaLibrary, areaPrincipledLibrary: (any MTLLibrary)?
    private var areaShadow: (any MTLRenderPipelineState)?
    private var areaSurface: (plain: (any MTLRenderPipelineState)?, lit: (any MTLRenderPipelineState)?)
    private var areaPrincipled: (plain: (any MTLRenderPipelineState)?, lit: (any MTLRenderPipelineState)?)
    private var localShadowAtlas: (any MTLTexture)?
    private var activeArea: MetalAreaLights?
    /// What draws modeling views, made when a frame first has one.
    private var modeling: (surface: any MTLRenderPipelineState, guide: any MTLRenderPipelineState, assets: MetalModelingAssets)?
    private var modelingGuide: MetalTargets?
    private let reversedDepth, paneDepth, readDepth, foamDepth: any MTLDepthStencilState
    private let white, shadowMap, noTiles: any MTLTexture
    private var distantMap: (any MTLTexture)?
    private var distantStaticMap: (any MTLTexture)?
    private let shadowCache = ShadowCascadeCache()
    private var distantCache = DistantShadowCache()
    /// Depth about the emitters that cast shadows, made when a frame first has one.
    private var emitterAtlas: (any MTLTexture)?
    private var emitterTiles: MetalEmitterTiles?
    /// The emitter lights of the view being encoded.
    private var lit: MetalEmitters?
    private var meshes = MetalGeometryCache()
    /// Copies of live meshes for the three submissions the queue lets run
    /// at once, each with the submission that last drew from it.
    private let liveSlots = (0..<3).map { _ in MetalLiveBuffers() }
    private var liveWork = [(any MTLCommandBuffer)?](repeating: nil, count: 3)
    private var liveNext = 0, liveUsed = false
    private var textures = MetalTextureCache()
    private let volumeCache = MetalVolumeCache()
    private var activeVolumes: (batch: VolumeBatchGPU, textures: [any MTLTexture])?
    private let particleCache = MetalParticleCache()
    private var objectIDPipeline: (any MTLRenderPipelineState)?
    private var objectIDTexture: (any MTLTexture)?
    private var objectDepth: (any MTLTexture)?
    /// Most recent live composite LUT load/validation error, or `nil`.
    public private(set) var lastCompositeError: String?
    var debugCompositeTextureCount: Int { post.debugCompositeTextureCount + (objectIDTexture == nil ? 0 : 2) }
    var debugAOTextureCount: Int { post.debugAOTextureCount }
    var debugHasObjectIDTexture: Bool { objectIDTexture != nil }
    var debugCurveUploads: Int { post.debugCurveUploads }
    var debugLUTUploads: Int { post.debugLUTUploads }
    public var textureResidency: TextureResidency { textures.metrics }
    /// Bytes of live meshes copied to the GPU for the last frame encoded:
    /// the pages that changed since its submission slot last drew them.
    public private(set) var liveUploadBytes = 0
    /// Hardware GPU duration of the last completed submission, in seconds, if reported.
    public private(set) var lastGPUDuration: Double?
    private var targets, reflection: MetalTargets?

    /// Called on the presentation thread with the drawable's presentation timestamp.
    @MainActor public var onPresented: (@Sendable (CFTimeInterval) -> Void)?

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(maxCommandBufferCount: 3)
        else { throw MetalFailure("Metal device or command queue unavailable") }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: meridianMetalSource + meridianPostSource, options: nil)
        post = try MetalPost(
            compile: { try Self.pipeline(library, vertex: "fullscreen", fragment: $0, format: $1) },
            makeComposite: { try MetalComposite.make(device: device) },
            makeAO: { try MetalAO.make(device: device) }
        )
        sky = try Self.pipeline(library, vertex: "fullscreen", fragment: "sky", depth: true)
        surface = try Self.pipeline(library, vertex: "geometry", fragment: "surface", depth: true,
                                    layout: MetalMesh.descriptor())
        rain = try Self.pipeline(library, vertex: "geometry", fragment: "rainStreak", depth: true,
                                 layout: MetalMesh.descriptor())
        whitewater = try Self.pipeline(library, vertex: "geometry", fragment: "whitewaterFragment", depth: true,
                                       layout: MetalMesh.descriptor())
        strand = try Self.pipeline(library, vertex: "strandVertex", fragment: "strandFragment", depth: true)
        surfaceLit = try Self.pipeline(library, vertex: "geometry", fragment: "surfaceLit", depth: true,
                                       layout: MetalMesh.descriptor())
        strandLit = try Self.pipeline(library, vertex: "strandVertex", fragment: "strandFragmentLit", depth: true)
        volumeExit = try Self.pipeline(library, vertex: "geometry", fragment: "liquidExit", format: .r16Float,
                                       layout: MetalMesh.descriptor())
        shadow = try Self.pipeline(library, vertex: "shadowVertex", fragment: "shadowFragment", format: .invalid,
                                   depth: true, layout: MetalMesh.descriptor())
        emitterShadow = try Self.pipeline(library, vertex: "emitterShadowVertex", fragment: "shadowFragment",
                                          format: .invalid, depth: true, layout: MetalMesh.descriptor())
        shadowMap = try metalShadowMap(device: device)
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .greaterEqual
        depth.isDepthWriteEnabled = true
        guard let reversedDepth = device.makeDepthStencilState(descriptor: depth)
        else { throw MetalFailure("Cannot create reverse-Z depth state") }
        self.reversedDepth = reversedDepth
        // The opaque frame owns a depth tie with the pane it surrounds.
        depth.depthCompareFunction = .greater
        guard let paneDepth = device.makeDepthStencilState(descriptor: depth)
        else { throw MetalFailure("Cannot create window depth state") }
        self.paneDepth = paneDepth
        depth.isDepthWriteEnabled = false
        guard let foamDepth = device.makeDepthStencilState(descriptor: depth)
        else { throw MetalFailure("Cannot create whitewater depth test") }
        self.foamDepth = foamDepth
        depth.depthCompareFunction = .greaterEqual
        guard let readDepth = device.makeDepthStencilState(descriptor: depth)
        else { throw MetalFailure("Cannot create precipitation depth test") }
        self.readDepth = readDepth
        white = try metalTexture(Texture2D(width: 1, height: 1, pixels: [V4(repeating: 1)]), device: device)
        noTiles = try MetalEmitterTiles.none(device: device)
    }

    private static func pipeline(_ library: any MTLLibrary, vertex: String, fragment: String,
                                 format: MTLPixelFormat = .rgba16Float, depth: Bool = false,
                                 layout: MTLVertexDescriptor? = nil) throws -> any MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = fragment
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        descriptor.vertexDescriptor = layout
        descriptor.colorAttachments[0].pixelFormat = format
        if fragment == "rainStreak" || fragment.hasPrefix("strandFragment") || fragment == "whitewaterFragment" {
            descriptor.colorAttachments[0].isBlendingEnabled = true
            descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            descriptor.colorAttachments[0].writeMask = [.red, .green, .blue]
        }
        if fragment == "liquidExit" {
            descriptor.colorAttachments[0].isBlendingEnabled = true
            descriptor.colorAttachments[0].rgbBlendOperation = .min
            descriptor.colorAttachments[0].destinationRGBBlendFactor = .one
        }
        if depth { descriptor.depthAttachmentPixelFormat = .depth32Float }
        return try library.device.makeRenderPipelineState(descriptor: descriptor)
    }

    private func boxedSurface(lit: Bool) throws -> any MTLRenderPipelineState {
        if let made = lit ? boxed.lit : boxed.plain { return made }
        let library = try device.makeLibrary(source: meridianBoxedSource, options: nil)
        func make(_ fragment: String) throws -> any MTLRenderPipelineState {
            try Self.pipeline(library, vertex: "geometry", fragment: fragment, depth: true, layout: MetalMesh.descriptor())
        }
        let made = (plain: try make("surfaceBoxed"), lit: try make("surfaceLitBoxed"))
        boxed = (made.plain, made.lit)
        return lit ? made.lit : made.plain
    }

    private func forkedSurface(lit: Bool) throws -> any MTLRenderPipelineState {
        if let made = lit ? forked.lit : forked.plain { return made }
        let library = try device.makeLibrary(source: meridianForkedSource, options: nil)
        func make(_ fragment: String) throws -> any MTLRenderPipelineState {
            try Self.pipeline(library, vertex: "geometryForked", fragment: fragment, depth: true, layout: MetalMesh.descriptor())
        }
        let made = (plain: try make("surfaceForked"), lit: try make("surfaceLitForked"))
        forked = (made.plain, made.lit)
        return lit ? made.lit : made.plain
    }

    private func facetedSurface(lit: Bool) throws -> any MTLRenderPipelineState {
        if let made = lit ? faceted.lit : faceted.plain { return made }
        let library = try device.makeLibrary(source: meridianFacetedSource, options: nil)
        func make(_ fragment: String) throws -> any MTLRenderPipelineState {
            try Self.pipeline(library, vertex: "geometry", fragment: fragment, depth: true, layout: MetalMesh.descriptor())
        }
        let made = (plain: try make("surfaceFaceted"), lit: try make("surfaceLitFaceted"))
        faceted = (made.plain, made.lit)
        return lit ? made.lit : made.plain
    }

    private func principledSurface(lit: Bool) throws -> any MTLRenderPipelineState {
        if let made = lit ? principled.lit : principled.plain { return made }
        let library = try device.makeLibrary(source: meridianPrincipledSource, options: nil)
        func make(_ fragment: String) throws -> any MTLRenderPipelineState {
            try Self.pipeline(library, vertex: "geometry", fragment: fragment, depth: true, layout: MetalMesh.descriptor())
        }
        let made = (plain: try make("surfacePrincipled"), lit: try make("surfaceLitPrincipled"))
        principled = (made.plain, made.lit)
        return lit ? made.lit : made.plain
    }

    private func areaBaseLibrary() throws -> any MTLLibrary {
        if let areaLibrary { return areaLibrary }
        let lib = try device.makeLibrary(source: meridianAreaLightSource, options: nil)
        areaLibrary = lib
        return lib
    }

    private func areaShadowPipeline() throws -> any MTLRenderPipelineState {
        if let areaShadow { return areaShadow }
        let lib = try areaBaseLibrary()
        let p = try Self.pipeline(lib, vertex: "localShadowVertex", fragment: "shadowFragment",
                                  format: .invalid, depth: true, layout: MetalMesh.descriptor())
        areaShadow = p
        return p
    }

    private func areaSurfacePipeline(lit: Bool) throws -> any MTLRenderPipelineState {
        if let made = lit ? areaSurface.lit : areaSurface.plain { return made }
        let lib = try areaBaseLibrary()
        let name = lit ? "surfaceLitArea" : "surfaceArea"
        let p = try Self.pipeline(lib, vertex: "geometry", fragment: name, depth: true, layout: MetalMesh.descriptor())
        if lit { areaSurface.lit = p } else { areaSurface.plain = p }
        return p
    }

    private func areaPrincipledPipeline(lit: Bool) throws -> any MTLRenderPipelineState {
        if let made = lit ? areaPrincipled.lit : areaPrincipled.plain { return made }
        let lib: any MTLLibrary
        if let cached = areaPrincipledLibrary {
            lib = cached
        } else {
            lib = try device.makeLibrary(source: meridianPrincipledAreaSource, options: nil)
            areaPrincipledLibrary = lib
        }
        let name = lit ? "surfaceLitPrincipledArea" : "surfacePrincipledArea"
        let p = try Self.pipeline(lib, vertex: "geometry", fragment: name, depth: true, layout: MetalMesh.descriptor())
        if lit { areaPrincipled.lit = p } else { areaPrincipled.plain = p }
        return p
    }

    private func modelingViews() throws -> (surface: any MTLRenderPipelineState, guide: any MTLRenderPipelineState,
                                            assets: MetalModelingAssets) {
        if let modeling { return modeling }
        let library = try device.makeLibrary(source: meridianModelingSource, options: nil)
        let made = (surface: try Self.pipeline(library, vertex: "modelingVertex", fragment: "modeling", depth: true,
                                               layout: MetalMesh.descriptor()),
                    guide: try Self.pipeline(library, vertex: "modelingVertex", fragment: "modelingGuide", depth: true,
                                             layout: MetalMesh.descriptor()),
                    assets: try MetalModelingAssets(device: device))
        modeling = made
        return made
    }

    /// Draws the modeling views of the main view over the surfaces the
    /// scene pass laid down: first the facings a cavity view compares, then
    /// each look, composed with what is under it.
    private func encodeModeling(_ frame: MetalFrame, target: MetalTargets, settings: RenderSettings, headroom: Float,
                                saveDepth: Bool, into command: any MTLCommandBuffer) throws {
        guard !frame.modeled.isEmpty, MetalModelingAssets.isSupported(device) else { return }
        let views = try modelingViews()
        var constants = frame.main
        func begin(_ encoder: any MTLRenderCommandEncoder, _ pipeline: any MTLRenderPipelineState,
                   _ depth: any MTLDepthStencilState) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setDepthStencilState(depth)
            encoder.setVertexBytes(&constants, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&constants, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        }
        func submit(_ item: (draw: Draw, look: ModelingLook), to encoder: any MTLRenderCommandEncoder) throws {
            let draw = item.draw
            let mesh = try meshes.resource(for: draw.mesh, device: device, live: liveBuffers(for: draw.mesh))
            let edges = try mesh.edges ?? meshes.edges(for: draw.mesh, device: device)
            let tints = item.look.tinted ? mesh.tints : nil
            var look = item.look
            if tints == nil { look.tinted = false }
            var object = ObjectUniforms(draw)
            var uniforms = ModelingUniforms(look, edges: edges != nil, exposure: settings.exposure, headroom: headroom,
                                            height: settings.renderHeight)
            encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
            encoder.setVertexBytes(&object, length: MemoryLayout<ObjectUniforms>.stride, index: 2)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ModelingUniforms>.stride, index: 5)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ModelingUniforms>.stride, index: 5)
            encoder.setVertexBuffer(tints ?? views.assets.blank, offset: 0, index: 6)
            encoder.setFragmentBuffer(edges ?? views.assets.blank, offset: 0, index: 7)
            encoder.setFragmentTexture(try views.assets.texture(ModelingLooks.table(for: look.view), device: device), index: 14)
            Self.submit(draw, mesh, to: encoder) { first in
                if edges != nil { encoder.setFragmentBufferOffset(first, index: 7) }
            }
        }
        var facings = white
        let hollowed = frame.modeled.filter { $0.look.view.cavity > 0 }
        if !hollowed.isEmpty {
            if modelingGuide?.color.width != target.color.width || modelingGuide?.color.height != target.color.height {
                modelingGuide = try MetalTargets(width: target.color.width, height: target.color.height, device: device)
            }
            let guide = modelingGuide!
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = guide.color
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = guide.depth
            pass.depthAttachment.clearDepth = 0
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .dontCare
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass)
            else { throw MetalFailure("Cannot encode the modeling guide") }
            encoder.label = "Modeling guide"
            begin(encoder, views.guide, reversedDepth)
            defer { encoder.endEncoding() }
            for item in hollowed { try submit(item, to: encoder) }
            facings = guide.color
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target.color
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = target.depth
        pass.depthAttachment.loadAction = .load
        pass.depthAttachment.storeAction = saveDepth ? .store : .dontCare
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { throw MetalFailure("Cannot encode modeling views") }
        encoder.label = "Modeling views"
        defer { encoder.endEncoding() }
        begin(encoder, views.surface, readDepth)
        encoder.setFragmentTexture(try views.assets.texture(ModelingLooks.checker, device: device), index: 15)
        encoder.setFragmentTexture(facings, index: 16)
        for item in frame.modeled { try submit(item, to: encoder) }
    }

    /// The copies this submission may write: those whose last submission
    /// is done. Waits for it the first time a frame draws a live mesh.
    private func liveBuffers(for mesh: Mesh) -> MetalLiveBuffers? {
        guard mesh.isLive else { return nil }
        return liveSlot()
    }

    private func liveSlot() -> MetalLiveBuffers {
        if !liveUsed {
            liveWork[liveNext]?.waitUntilCompleted()
            liveWork[liveNext] = nil
            liveUsed = true
        }
        return liveSlots[liveNext]
    }

    /// After a commit: the copies this submission drew from stay as they are until it is done.
    private func liveCommitted(_ command: any MTLCommandBuffer) {
        guard liveUsed else { return }
        liveWork[liveNext] = command
        liveNext = (liveNext + 1) % liveSlots.count
        liveUsed = false
    }

    /// Draws the whole mesh, or the runs of a live mesh the view can see.
    /// `each` is told the first triangle of a run before it is drawn.
    private static func submit(_ draw: Draw, _ mesh: MetalMesh, to encoder: any MTLRenderCommandEncoder,
                               instances: Int = 1, each: (Int) -> Void = { _ in }) {
        for span in draw.spans ?? [0..<draw.mesh.indexCount] {
            each(span.lowerBound / 3)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: span.count, indexType: .uint32,
                                          indexBuffer: mesh.indices,
                                          indexBufferOffset: span.lowerBound * MemoryLayout<UInt32>.stride,
                                          instanceCount: instances)
        }
    }

    private func texture(_ source: Texture2D?) throws -> any MTLTexture {
        guard let source else { return white }
        if source.isLive, let live = try liveSlot().texture(for: source, device: device) { return live }
        return try textures.resource(for: source, device: device)
    }

    private func draw(_ draws: [Draw], frame: FrameUniforms, into encoder: any MTLRenderCommandEncoder,
                      shadowsOnly: Bool, exitsOnly: Bool = false, strandGrade: V4? = nil,
                      paneGuide: (any MTLTexture)? = nil) throws {
        var frame = frame
        let lights = lit?.set.isEmpty == false
        let useArea = !shadowsOnly && !exitsOnly && activeArea?.isEmpty == false
        let useVolumes = !shadowsOnly && !exitsOnly && activeVolumes != nil
        let surface = useVolumes
            ? try volumeCache.surfacePipeline(variant: 0, lit: lights, area: useArea, device: device)
            : (useArea ? try areaSurfacePipeline(lit: lights) : (lights ? surfaceLit : surface))
        let strand = lights ? strandLit : strand
        encoder.setRenderPipelineState(exitsOnly ? volumeExit : shadowsOnly ? shadow : surface)
        let opaqueDepth = draws.first?.material.kind == .glass ? paneDepth : reversedDepth
        if !exitsOnly { encoder.setDepthStencilState(opaqueDepth) }
        encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        // The opaque surface's variant: 0 plain, 1 a blended box projection, 2 forked.
        var layer = MetalLayer.opaque, variant = 0
        var shadowHasCustomAlbedo = false
        var graphBound = false
        var disabled = V4.zero
        if !shadowsOnly && !exitsOnly {
            encoder.setFragmentBytes(&disabled, length: MemoryLayout<V4>.stride, index: 7)
            for i in 0..<ShaderGraph.maxTextures { encoder.setFragmentTexture(white, index: 27 + i) }
        }
        if shadowsOnly { encoder.setFragmentTexture(white, index: 0) }
        var index = 0
        while index < draws.count {
            let run = Draw.geometryRun(in: draws, from: index)
            let draw = draws[index]
            index = run.upperBound
            guard draw.mesh.indexCount > 0 else { continue }
            if !shadowsOnly && !exitsOnly && layer != draw.metalLayer {
                layer = draw.metalLayer
                variant = 0
                switch layer {
                case .opaque: encoder.setRenderPipelineState(surface)
                case .strand: encoder.setRenderPipelineState(strand)
                case .rain: encoder.setRenderPipelineState(rain)
                case .whitewater:
                    encoder.setRenderPipelineState(whitewater)
                    encoder.setFragmentTexture(paneGuide ?? shadowMap, index: 8)
                }
                encoder.setDepthStencilState(layer == .opaque ? opaqueDepth : layer == .whitewater ? foamDepth : readDepth)
            }
            let isFluidOrGlass = draw.material.kind == .water || draw.material.kind == .liquid || draw.material.kind == .glass
            let wanted = draw.material.boxBlend != nil ? 1
                : draw.material.forked ? 2
                : draw.sceneFaceted ? 3
                : draw.material.usesPrincipledRaster ? 4
                : (useArea && lights && isFluidOrGlass) ? 5 : 0
            if !shadowsOnly && !exitsOnly && layer == .opaque && variant != wanted {
                variant = wanted
                let nextPipeline: any MTLRenderPipelineState
                if useVolumes {
                    nextPipeline = try volumeCache.surfacePipeline(variant: variant, lit: lights, area: useArea, device: device)
                } else if variant == 4 && useArea {
                    nextPipeline = try areaPrincipledPipeline(lit: lights)
                } else if variant == 5 {
                    nextPipeline = try areaSurfacePipeline(lit: false)
                } else {
                    nextPipeline = variant == 1 ? try boxedSurface(lit: lights)
                        : variant == 2 ? try forkedSurface(lit: lights)
                        : variant == 3 ? try facetedSurface(lit: lights)
                        : variant == 4 ? try principledSurface(lit: lights) : surface
                }
                encoder.setRenderPipelineState(nextPipeline)
            }
            let blended = variant == 1
            let mesh = try meshes.resource(for: draw.mesh, device: device, live: liveBuffers(for: draw.mesh))
            let material = draw.material
            if blended {
                var box = BoxUniforms(draw)
                encoder.setFragmentBytes(&box, length: MemoryLayout<BoxUniforms>.stride, index: 4)
            }
            var object = ObjectUniforms(draw, strandGrade: strandGrade, behindGlass: paneGuide != nil,
                                        own: shadowsOnly ? 0 : lit?.set.own(draw) ?? 0)
            encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
            if run.count == 1 {
                encoder.setVertexBytes(&object, length: MemoryLayout<ObjectUniforms>.stride, index: 2)
            } else {
                let objects = draws[run].map { ObjectUniforms($0) }
                objects.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 2) }
            }
            encoder.setFragmentBytes(&object, length: MemoryLayout<ObjectUniforms>.stride, index: 2)
            if shadowsOnly {
                if material.alphaCutoff > 0, let albedo = material.albedo {
                    encoder.setFragmentTexture(try texture(albedo), index: 0)
                    shadowHasCustomAlbedo = true
                } else if shadowHasCustomAlbedo {
                    encoder.setFragmentTexture(white, index: 0)
                    shadowHasCustomAlbedo = false
                }
            } else {
                encoder.setFragmentTexture(try texture(material.albedo), index: 0)
                encoder.setFragmentTexture(try texture(material.normalMap), index: 1)
                encoder.setFragmentTexture(try texture(material.orm), index: 2)
                encoder.setFragmentTexture(try texture(material.emissionMap), index: 11)
                if material.shader != nil || graphBound {
                    let words = material.shader?.words ?? [.zero]
                    words.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 7) }
                    for i in 0..<ShaderGraph.maxTextures {
                        encoder.setFragmentTexture(try texture(material.shaderImage(i)), index: 27 + i)
                    }
                    graphBound = material.shader != nil
                }
                encoder.setFragmentTexture(try texture(draw.irradiance?.texture), index: 5)
                if variant == 4 {
                    encoder.setFragmentTexture(try texture(material.clearcoatMap), index: 15)
                    encoder.setFragmentTexture(try texture(material.sheenMap), index: 16)
                    encoder.setFragmentTexture(try texture(material.transmissionMap), index: 17)
                    encoder.setFragmentTexture(try texture(material.opacityMap), index: 18)
                }
            }
            Self.submit(draw, mesh, to: encoder, instances: run.count)
        }
    }

    private func encodeShadows(_ casters: [Draw], frame: FrameUniforms, target: any MTLTexture,
                               loadExisting: Bool = false, into command: any MTLCommandBuffer) throws {
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = target
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.loadAction = loadExisting ? .load : .clear
        pass.depthAttachment.storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { throw MetalFailure("Cannot encode sunlight shadow map") }
        defer { encoder.endEncoding() }
        encoder.setDepthClipMode(.clamp)
        try draw(casters, frame: frame, into: encoder, shadowsOnly: true)
    }

    /// Where the mapped lights of the frame are bright. A scene with none allocates nothing.
    private func holdEmitterTiles(_ main: MetalEmitters, _ mirrored: MetalEmitters?) throws {
        for emitters in [main, mirrored].compactMap({ $0 }) where emitters.set.tiles.contains(where: { $0 != nil }) {
            if emitterTiles == nil { emitterTiles = try MetalEmitterTiles(device: device) }
            try emitterTiles?.hold(emitters)
        }
    }

    /// Depth as the light of each shadowed emitter sees the scene, one tile a cube face.
    private func encodeEmitterShadows(_ emitters: MetalEmitters, into command: any MTLCommandBuffer) throws {
        guard emitters.castsShadows else { return }
        if emitterAtlas == nil { emitterAtlas = try MetalEmitters.atlas(device: device) }
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = emitterAtlas
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { throw MetalFailure("Cannot encode emitter shadow maps") }
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(emitterShadow)
        encoder.setDepthStencilState(reversedDepth)
        for view in emitters.views {
            encoder.setViewport(MetalEmitters.viewport(view))
            encoder.setScissorRect(MetalEmitters.scissor(view))
            var face = view.face
            encoder.setVertexBytes(&face, length: MemoryLayout<EmitterFace>.stride, index: 1)
            for draw in view.casters {
                let mesh = try meshes.resource(for: draw.mesh, device: device, live: liveBuffers(for: draw.mesh))
                var object = ObjectUniforms(draw)
                encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
                encoder.setVertexBytes(&object, length: MemoryLayout<ObjectUniforms>.stride, index: 2)
                encoder.setFragmentBytes(&object, length: MemoryLayout<ObjectUniforms>.stride, index: 2)
                encoder.setFragmentTexture(try texture(draw.material.alphaCutoff > 0 ? draw.material.albedo : nil), index: 0)
                Self.submit(draw, mesh, to: encoder)
            }
        }
    }

    private func encodeLocalShadows(_ areaLights: MetalAreaLights, into command: any MTLCommandBuffer) throws {
        guard areaLights.castsShadows else { return }
        if localShadowAtlas == nil || localShadowAtlas?.width != areaLights.atlasWidth || localShadowAtlas?.height != areaLights.atlasHeight {
            localShadowAtlas = try MetalAreaLights.atlas(device: device, width: areaLights.atlasWidth, height: areaLights.atlasHeight)
        }
        let shadowPipe = try areaShadowPipeline()
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = localShadowAtlas
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { throw MetalFailure("Cannot encode local shadow maps") }
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(shadowPipe)
        encoder.setDepthStencilState(reversedDepth)
        for view in areaLights.views {
            encoder.setViewport(MetalAreaLights.viewport(view))
            encoder.setScissorRect(MetalAreaLights.scissor(view))
            var slot = view.slot
            encoder.setVertexBytes(&slot, length: MemoryLayout<LocalShadowSlot>.stride, index: 1)
            for draw in view.casters {
                let mesh = try meshes.resource(for: draw.mesh, device: device, live: liveBuffers(for: draw.mesh))
                var object = ObjectUniforms(draw)
                encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
                encoder.setVertexBytes(&object, length: MemoryLayout<ObjectUniforms>.stride, index: 2)
                encoder.setFragmentBytes(&object, length: MemoryLayout<ObjectUniforms>.stride, index: 2)
                encoder.setFragmentTexture(try texture(draw.material.alphaCutoff > 0 ? draw.material.albedo : nil), index: 0)
                Self.submit(draw, mesh, to: encoder)
            }
        }
    }

    private func encodeView(_ draws: [Draw], frame: FrameUniforms, target: MetalTargets,
                            mirror: (any MTLTexture)?, panorama: Texture2D?, shoreline: Texture2D? = nil, saveDepth: Bool = false,
                            overlay: Bool = false, strandGrade: V4? = nil,
                            backdrop: (any MTLTexture)? = nil, exits: (any MTLTexture)? = nil, paneGuide: (any MTLTexture)? = nil,
                            into command: any MTLCommandBuffer) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target.color
        pass.colorAttachments[0].loadAction = overlay ? .load : .dontCare
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = target.depth
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.loadAction = overlay ? .load : .clear
        pass.depthAttachment.storeAction = saveDepth ? .store : .dontCare
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { throw MetalFailure("Cannot encode Metal scene") }
        defer { encoder.endEncoding() }
        var constants = frame
        encoder.setFragmentBytes(&constants, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        encoder.setFragmentTexture(try texture(panorama), index: 6)
        encoder.setFragmentTexture(backdrop ?? white, index: 7)
        encoder.setFragmentTexture(exits ?? white, index: 8)
        encoder.setFragmentTexture(distantMap ?? shadowMap, index: 9)
        encoder.setFragmentTexture(try texture(shoreline), index: 10)
        if var emitters = lit?.uniforms {
            encoder.setFragmentBytes(&emitters, length: MemoryLayout<EmitterUniforms>.stride, index: 3)
        }
        encoder.setFragmentTexture(emitterAtlas ?? shadowMap, index: 12)
        encoder.setFragmentTexture(emitterTiles?.texture ?? noTiles, index: 13)
        if let activeArea, !activeArea.isEmpty {
            var areaUniforms = activeArea.uniforms
            encoder.setFragmentBytes(&areaUniforms, length: MemoryLayout<AreaLightUniforms>.stride, index: 5)
            encoder.setFragmentTexture(activeArea.castsShadows ? (localShadowAtlas ?? shadowMap) : shadowMap, index: 14)
        }
        if let activeVolumes {
            var batch = activeVolumes.batch
            encoder.setFragmentBytes(&batch, length: MemoryLayout<VolumeBatchGPU>.stride, index: 6)
            for i in 0..<activeVolumes.textures.count {
                encoder.setFragmentTexture(activeVolumes.textures[i], index: 19 + i)
            }
        }
        if !overlay {
            encoder.setRenderPipelineState(sky)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.setFragmentTexture(shadowMap, index: 3)
        encoder.setFragmentTexture(mirror ?? white, index: 4)
        try draw(draws, frame: frame, into: encoder, shadowsOnly: false, strandGrade: strandGrade, paneGuide: paneGuide)
    }

    private func copyShadowMap(from source: any MTLTexture, to destination: any MTLTexture,
                               into command: any MTLCommandBuffer) throws {
        guard let blit = command.makeBlitCommandEncoder()
        else { throw MetalFailure("Cannot encode distant shadow copy") }
        blit.label = "Distant shadow copy"
        blit.copy(from: source, to: destination)
        blit.endEncoding()
    }

    private func encodeObjectID(_ frame: MetalFrame, target: MetalTargets,
                                into command: any MTLCommandBuffer) throws -> any MTLTexture {
        if objectIDPipeline == nil {
            let lib = try device.makeLibrary(source: meridianCompositeObjectIDSource, options: nil)
            objectIDPipeline = try Self.pipeline(lib, vertex: "compObjectIDVertex", fragment: "compObjectID",
                                                 format: .r32Uint, depth: true, layout: MetalMesh.descriptor())
        }
        let grid = metalMaskGrid(target.depth.width, target.depth.height)
        let w = target.depth.width * grid, h = target.depth.height * grid
        if objectIDTexture?.width != w || objectIDTexture?.height != h || objectDepth == nil {
            let ids = try metalTarget(.r32Uint, width: w, height: h, device: device, usage: .shaderRead)
            objectDepth = try metalTarget(.depth32Float, width: w, height: h, device: device, usage: [])
            objectIDTexture = ids
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = objectIDTexture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = objectDepth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { throw MetalFailure("Cannot encode object-ID pass") }
        encoder.label = "Object ID"
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(objectIDPipeline!)
        encoder.setDepthStencilState(reversedDepth)
        var constants = frame.main
        encoder.setVertexBytes(&constants, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        encoder.setFragmentTexture(white, index: 0)
        var customAlbedo = false
        for list in [frame.draws, frame.oceans, frame.liquids, frame.panes, frame.translucent] {
            for draw in list where draw.mesh.indexCount > 0 {
                let mesh = try meshes.resource(for: draw.mesh, device: device, live: liveBuffers(for: draw.mesh))
                var object = ObjectUniforms(draw)
                var oid = draw.object
                encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
                encoder.setVertexBytes(&object, length: MemoryLayout<ObjectUniforms>.stride, index: 2)
                encoder.setFragmentBytes(&object, length: MemoryLayout<ObjectUniforms>.stride, index: 2)
                encoder.setFragmentBytes(&oid, length: MemoryLayout<UInt32>.stride, index: 3)
                if draw.material.alphaCutoff > 0, let albedo = draw.material.albedo {
                    encoder.setFragmentTexture(try texture(albedo), index: 0)
                    customAlbedo = true
                } else if customAlbedo {
                    encoder.setFragmentTexture(white, index: 0)
                    customAlbedo = false
                }
                Self.submit(draw, mesh, to: encoder)
            }
        }
        return objectIDTexture!
    }

    private func encode(_ scene: RenderScene, settings: RenderSettings, headroom: Float = 0,
                        needsDepth: Bool = false, needsObjectID: Bool = false,
                        into command: any MTLCommandBuffer) throws -> (color: any MTLTexture, inverseDepth: V2, objectID: (any MTLTexture)?) {
        let width = settings.renderWidth, height = settings.renderHeight
        let frame = MetalFrame(scene, width: width, height: height, shadowCache: shadowCache)
        textures.beginFrame(frame.textureDemand)
        defer {
            meshes.endFrame()
            // A frame with no live mesh lets every slot go of what it holds.
            for slot in liveUsed ? [liveSlots[liveNext]] : liveSlots { slot.endFrame() }
            liveUploadBytes = liveUsed ? liveSlots[liveNext].lastCopied : 0
            textures.prefetch(frame.upcomingTextures, device: device)
            textures.endFrame()
        }
        for asset in frame.residentTextures { _ = try texture(asset) }
        if targets?.color.width != width || targets?.color.height != height {
            targets = try MetalTargets(width: width, height: height, device: device)
        }
        try encodeShadows(frame.casters, frame: frame.main, target: shadowMap, into: command)
        if let distant = frame.distantCasters, let volumeKey = frame.distantVolumeKey {
            if distantMap?.width != frame.distantResolution {
                distantMap = try metalShadowMap(device: device, size: frame.distantResolution)
                distantStaticMap = nil
                distantCache.reset()
            }
            let target = distantMap!
            switch distantCache.plan(volume: volumeKey, casters: distant) {
            case .rebuildAll(let list):
                distantStaticMap = nil
                try encodeShadows(list, frame: frame.main.wideProjection, target: target, into: command)
            case .reuseAll:
                distantCache.touchStatic(meshes: &meshes, textures: &textures)
            case .rebuildStatic(let staticCasters, let dynamicCasters):
                if distantStaticMap?.width != frame.distantResolution {
                    distantStaticMap = try metalShadowMap(device: device, size: frame.distantResolution)
                }
                let staticMap = distantStaticMap!
                let wideFrame = frame.main.wideProjection
                try encodeShadows(staticCasters, frame: wideFrame, target: staticMap, into: command)
                try copyShadowMap(from: staticMap, to: target, into: command)
                if !dynamicCasters.isEmpty {
                    try encodeShadows(dynamicCasters, frame: wideFrame, target: target, loadExisting: true, into: command)
                }
            case .reuseStatic(let dynamicCasters):
                distantCache.touchStatic(meshes: &meshes, textures: &textures)
                try copyShadowMap(from: distantStaticMap!, to: target, into: command)
                if !dynamicCasters.isEmpty {
                    try encodeShadows(dynamicCasters, frame: frame.main.wideProjection, target: target,
                                      loadExisting: true, into: command)
                }
            }
        } else {
            distantMap = nil
            distantStaticMap = nil
            distantCache.reset()
        }
        try encodeEmitterShadows(frame.emitters, into: command)
        try encodeLocalShadows(frame.areaLights, into: command)
        try holdEmitterTiles(frame.emitters, frame.reflectedEmitters)
        lit = frame.reflectedEmitters
        activeArea = frame.reflectedAreaLights
        defer { lit = nil; activeArea = nil }
        if let reflected = frame.reflection {
            if reflection?.color.width != frame.reflectionWidth || reflection?.color.height != frame.reflectionHeight {
                reflection = try MetalTargets(width: frame.reflectionWidth, height: frame.reflectionHeight, device: device)
            }
            try encodeView(frame.reflectedDraws, frame: reflected, target: reflection!, mirror: nil,
                           panorama: frame.panorama, shoreline: frame.shoreline, into: command)
        } else {
            reflection = nil
        }
        let target = targets!
        lit = frame.emitters
        activeArea = frame.areaLights
        let hasVolumes = !scene.volumes.isEmpty
        activeVolumes = hasVolumes ? try volumeCache.prepare(scene.volumes, device: device) : nil
        defer { activeVolumes = nil }
        let hasParticles = !scene.particles.isEmpty
        let keepDepth = frame.keepDepth || hasVolumes || hasParticles || needsDepth
        try encodeView(frame.draws, frame: frame.main, target: target, mirror: reflection?.color,
                       panorama: frame.panorama, shoreline: frame.shoreline,
                       saveDepth: keepDepth || frame.hasTransmission, into: command)
        try encodeModeling(frame, target: target, settings: settings, headroom: headroom,
                           saveDepth: keepDepth || frame.hasTransmission, into: command)
        let hasMoreTranslucent = !frame.translucent.isEmpty
        if !frame.oceans.isEmpty {
            let background = try post.transmissionInput(target.color) { try fullscreen($0, into: command) }
            try encodeView(frame.oceans, frame: frame.main, target: target, mirror: reflection?.color,
                           panorama: frame.panorama, shoreline: frame.shoreline,
                           saveDepth: keepDepth || !frame.liquids.isEmpty || !frame.whitewater.isEmpty || !frame.panes.isEmpty || hasMoreTranslucent,
                           overlay: true, backdrop: background, into: command)
        }
        if let glass = try post.refraction(target.color, frame: frame, draw: {
            try fullscreen($0, into: command)
        }) {
            if let exit = glass.exit {
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = exit
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].clearColor = MTLClearColorMake(65504, 0, 0, 0)
                pass.colorAttachments[0].storeAction = .store
                guard let encoder = command.makeRenderCommandEncoder(descriptor: pass)
                else { throw MetalFailure("Cannot encode liquid thickness") }
                var constants = frame.main
                encoder.setFragmentBytes(&constants, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                try draw(frame.closedLiquids, frame: frame.main, into: encoder, shadowsOnly: false, exitsOnly: true)
                encoder.endEncoding()
            }
            try encodeView(frame.liquids, frame: frame.main, target: target, mirror: nil,
                           panorama: frame.panorama, saveDepth: keepDepth || !frame.whitewater.isEmpty || !frame.panes.isEmpty || hasMoreTranslucent,
                           overlay: true, backdrop: glass.background, exits: glass.exit, into: command)
        }
        let foamBed = try post.contactDepth(target.depth,frame:frame) { try fullscreen($0,into:command) }
        let guide = try post.windowDepth(target.color, order: frame.foamOrder)
        if let guide { try encodeShadows(frame.panes, frame: frame.main, target: guide, into: command) }
        if !frame.whitewater.isEmpty && frame.foamOrder != .afterGlass {
            try encodeView(frame.whitewater, frame: frame.main, target: target, mirror: nil, panorama: frame.panorama,
                           saveDepth: keepDepth || !frame.panes.isEmpty || hasMoreTranslucent, overlay: true,
                           backdrop: foamBed, paneGuide: guide, into: command)
        }
        if !frame.panes.isEmpty {
            let background = try post.transmissionInput(target.color) { try fullscreen($0, into: command) }
            try encodeView(frame.panes, frame: frame.main, target: target, mirror: nil, panorama: frame.panorama,
                           saveDepth: keepDepth || frame.foamOrder != .beforeGlass || hasMoreTranslucent,
                           overlay: true, backdrop: background, into: command)
        }
        if !frame.translucent.isEmpty {
            let background = try post.transmissionInput(target.color) { try fullscreen($0, into: command) }
            try encodeView(frame.translucent, frame: frame.main, target: target, mirror: nil, panorama: frame.panorama,
                           saveDepth: keepDepth || frame.foamOrder != .beforeGlass,
                           overlay: true, backdrop: background, into: command)
        }
        if frame.foamOrder != .beforeGlass {
            try encodeView(frame.whitewater, frame: frame.main, target: target, mirror: nil, panorama: frame.panorama,
                           saveDepth: keepDepth, overlay: true, backdrop: foamBed, into: command)
        }
        if let prepared = activeVolumes {
            let pso = try volumeCache.pipeline(device: device)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target.color
            pass.colorAttachments[0].loadAction = .load
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass)
            else { throw MetalFailure("Cannot encode Metal smoke volumes") }
            encoder.label = "Smoke volumes"
            encoder.setRenderPipelineState(pso)
            var mainUniforms = frame.main
            var batch = prepared.batch
            encoder.setFragmentBytes(&mainUniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&batch, length: MemoryLayout<VolumeBatchGPU>.stride, index: 1)
            encoder.setFragmentTexture(target.depth, index: 0)
            for i in 0..<prepared.textures.count {
                encoder.setFragmentTexture(prepared.textures[i], index: 1 + i)
            }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            activeVolumes = nil
        }
        if hasParticles {
            try particleCache.encode(
                scene: scene, target: target, saveDepth: frame.keepDepth || needsDepth,
                reversedDepth: reversedDepth, readDepth: readDepth,
                meshes: &meshes, texture: { try self.texture($0) }, into: command
            )
        }
        let color = try post.optics(target, frame: frame, draw: { try fullscreen($0, into: command) },
                                    drawAO: { try self.runComposite($0, into: command) })
        if !frame.overlays.isEmpty {
            try encodeView(frame.overlays, frame: frame.main, target: MetalTargets(color: color, depth: target.depth),
                           mirror: nil, panorama: frame.panorama, saveDepth: needsDepth, overlay: true, strandGrade: frame.grade, into: command)
        }
        let oid: (any MTLTexture)?
        if needsObjectID {
            oid = try encodeObjectID(frame, target: target, into: command)
        } else {
            objectIDTexture = nil
            objectDepth = nil
            oid = nil
        }
        return (color, frame.main.inverseDepth, oid)
    }

    func runComposite(_ pass: MetalComposite.Pass, into command: any MTLCommandBuffer) throws {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = pass.target
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: descriptor)
        else { throw MetalFailure("Cannot encode Metal composite pass") }
        encoder.label = pass.pipeline.label
        encoder.setRenderPipelineState(pass.pipeline)
        for (tex, index) in pass.textures { encoder.setFragmentTexture(tex, index: index) }
        var uniforms = pass.uniforms
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MetalComposite.Uniforms>.stride, index: 0)
        if let idBuf = pass.idBuffer { encoder.setFragmentBuffer(idBuf, offset: pass.idOffset, index: 1) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func fullscreen(_ pass: MetalPost.Pass, into command: any MTLCommandBuffer) throws {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = pass.target
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: descriptor)
        else { throw MetalFailure("Cannot encode Metal post-processing") }
        encoder.label = pass.pipeline.label
        encoder.setRenderPipelineState(pass.pipeline)
        pass.bind { encoder.setFragmentTexture($0, index: $1) }
        if var params = pass.uniforms {
            encoder.setFragmentBytes(&params, length: MemoryLayout<MetalPost.Uniforms>.stride, index: 0)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// Synchronous linear HDR readback at internal resolution, before exposure and display mapping.
    public func render(_ scene: RenderScene, settings: RenderSettings) throws -> HDRFrame {
        guard let command = queue.makeCommandBuffer() else { throw MetalFailure("Cannot create Metal command buffer") }
        var committed = false
        defer {
            liveUsed = false
            if !committed { distantCache.reset() }
        }
        let image = try encode(scene, settings: settings, into: command).color
        let output = try post.captureTarget(device: device, width: image.width, height: image.height,
                                            filtered: scene.bloomEnabled)
        try post.capture(image, to: output, draw: { try fullscreen($0, into: command) }) { texture, y, band in
            guard let blit = command.makeBlitCommandEncoder() else { throw MetalFailure("Cannot encode Metal readback") }
            blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: y, z: 0),
                      sourceSize: MTLSize(width: texture.width, height: band.height, depth: 1), to: band.buffer,
                      destinationOffset: 0, destinationBytesPerRow: band.rowBytes, destinationBytesPerImage: band.buffer.length)
            blit.endEncoding()
        }
        command.commit()
        committed = true
        liveCommitted(command)
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        lastGPUDuration = gpuDuration(start: command.gpuStartTime, end: command.gpuEndTime)
        return try output.image()
    }

    /// GPU-only presentation. A temporarily unavailable drawable (e.g. a minimized window) skips the frame.
    @MainActor public func present(_ scene: RenderScene, settings: RenderSettings, in view: MTKView, edr: Bool,
                                   transform: DisplayTransform = .filmic, grade: CompositeStack? = nil,
                                   frameIndex: Int = 0, assetRoot: URL? = nil) throws {
        _ = try submit(scene, settings: settings, to: .view(view, edr: edr),
                       transform: transform, grade: grade, frameIndex: frameIndex, assetRoot: assetRoot)
    }

    @MainActor func submit(_ scene: RenderScene, settings: RenderSettings, to output: MetalPresentation,
                           transform: DisplayTransform = .filmic, grade: CompositeStack? = nil,
                           frameIndex: Int = 0, assetRoot: URL? = nil) throws -> MetalCompletion? {
        let headroom = try output.headroom(device: device)
        guard let command = queue.makeCommandBuffer() else { throw MetalFailure("Cannot create Metal command buffer") }
        // A frame that is not committed, for want of a drawable, leaves its slot free.
        var committed = false
        defer {
            liveUsed = false
            if !committed { distantCache.reset() }
        }
        let req = grade.activeRequiredPasses
        let reference = try grade?.referenceGuides(scene, width: settings.renderWidth, height: settings.renderHeight, device: device)
        let needsDepth = reference == nil && req.contains(.depth)
        let needsObject = reference == nil && req.contains(.object)
        let encoded = try encode(scene, settings: settings, headroom: headroom,
                                 needsDepth: needsDepth, needsObjectID: needsObject, into: command)
        guard let destination = output.acquire() else { return nil }
        let depthInput: MetalCompositeDepth? = reference?.depth ?? (needsDepth ? targets.map { .raster(depth: $0.depth, inverseDepth: encoded.inverseDepth) } : nil)
        try post.present(encoded.color, to: destination.texture, enabled: scene.bloomEnabled,
                         exposure: settings.exposure, headroom: headroom,
                         transform: transform, grade: grade, depth: depthInput, objectID: reference?.objects ?? encoded.objectID,
                         maskGrid: reference == nil ? metalMaskGrid(settings.renderWidth, settings.renderHeight) : 0,
                         passes: reference?.passes ?? [:],
                         frameIndex: frameIndex, assetRoot: assetRoot,
                         draw: { try fullscreen($0, into: command) },
                         drawComposite: { try self.runComposite($0, into: command) })
        lastCompositeError = post.lastCompositeError
        if let drawable = destination.drawable {
            if let onPresented { drawable.addPresentedHandler { onPresented($0.presentedTime) } }
            command.present(drawable)
        }
        command.commit()
        committed = true
        liveCommitted(command)
        guard destination.drawable == nil else { return nil }
        return {
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            guard command.status == .completed else { throw MetalFailure("Metal submission did not complete") }
            self.lastGPUDuration = gpuDuration(start: command.gpuStartTime, end: command.gpuEndTime)
        }
    }
}
#endif
