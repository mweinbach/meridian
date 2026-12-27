#if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
import Foundation
import MetalFX
import MetalKit
import QuartzCore

/// A serial renderer with three asynchronous presentation slots. The HDR, depth
/// and shadow targets are shared on one queue, not triplicated at capture sizes.
@available(macOS 27.0, iOS 27.0, *)
public final class DirectMetalRenderer {
    public static var isSupported: Bool {
        MTLCreateSystemDefaultDevice()?.supportsFamily(.metal4) == true
    }

    public static var supportsMetalFX: Bool {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.metal4) else { return false }
        return MTLFXSpatialScalerDescriptor.supportsMetal4FX(device)
    }

    public let device: any MTLDevice
    @MainActor public var onPresented: (@Sendable (CFTimeInterval) -> Void)?

    private let queue: any MTL4CommandQueue
    private let compiler: any MTL4Compiler
    private let post: MetalPost
    private let sky, surface, shadows, rain, strand, volumeExit: any MTLRenderPipelineState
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
    private var activeArea: (lights: MetalAreaLights, address: MTLGPUAddress)?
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
    /// The emitter lights of the view being encoded, and where the shaders read them.
    private var lit: (set: EmitterLights, address: MTLGPUAddress)?
    private let frames: [DirectFrame]
    private var next = 0
    private var meshes = MetalGeometryCache()
    private var textures = MetalTextureCache()
    private let volumeCache = MetalVolumeCache()
    private var activeVolumes: (address: MTLGPUAddress, textures: [any MTLTexture])?
    private let particleCache = MetalParticleCache()
    private var objectIDPipeline: (any MTLRenderPipelineState)?
    private var objectIDTexture: (any MTLTexture)?
    private var objectDepth: (any MTLTexture)?
    /// Most recent live composite LUT load/validation error, or `nil`.
    public private(set) var lastCompositeError: String?
    var debugCompositeTextureCount: Int { post.debugCompositeTextureCount + (objectIDTexture == nil ? 0 : 2) }
    var debugAOTextureCount: Int { post.debugAOTextureCount }
    var debugHasObjectIDTexture: Bool { objectIDTexture != nil }
    public var textureResidency: TextureResidency { textures.metrics }
    /// Bytes of live meshes copied to the GPU for the last frame recorded:
    /// the pages that changed since its submission slot last drew them.
    public private(set) var liveUploadBytes = 0
    /// Hardware GPU duration of the last completed submission, in seconds, if reported.
    public private(set) var lastGPUDuration: Double?
    private var targets, reflected: MetalTargets?
    private var upscale: DirectScale?

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.metal4) else {
            throw MetalFailure("A Metal 4 GPU is required for direct rendering")
        }
        self.device = device
        queue = try device.makeMTL4CommandQueue(descriptor: MTL4CommandQueueDescriptor())
        let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
        self.compiler = compiler
        let library = try Self.library(compiler, "Meridian", meridianMetalSource + meridianPostSource)
        post = try MetalPost(
            compile: { try Self.pipeline(compiler, library, vertex: "fullscreen", fragment: $0, format: $1) },
            makeComposite: { try MetalComposite.makeDirect(device: device, compiler: compiler) },
            makeAO: { try MetalAO.makeDirect(device: device, compiler: compiler) }
        )
        sky = try Self.pipeline(compiler, library, vertex: "fullscreen", fragment: "sky")
        surface = try Self.pipeline(compiler, library, vertex: "geometry", fragment: "surface", layout: MetalMesh.descriptor())
        rain = try Self.pipeline(compiler, library, vertex: "geometry", fragment: "rainStreak", layout: MetalMesh.descriptor())
        whitewater = try Self.pipeline(compiler, library, vertex: "geometry", fragment: "whitewaterFragment",
                                       layout: MetalMesh.descriptor())
        strand = try Self.pipeline(compiler, library, vertex: "strandVertex", fragment: "strandFragment")
        surfaceLit = try Self.pipeline(compiler, library, vertex: "geometry", fragment: "surfaceLit",
                                       layout: MetalMesh.descriptor())
        strandLit = try Self.pipeline(compiler, library, vertex: "strandVertex", fragment: "strandFragmentLit")
        volumeExit = try Self.pipeline(compiler, library, vertex: "geometry", fragment: "liquidExit",
                                       format: .r16Float, layout: MetalMesh.descriptor())
        shadows = try Self.pipeline(compiler, library, vertex: "shadowVertex", fragment: "shadowFragment",
                                    format: .invalid, layout: MetalMesh.descriptor())
        emitterShadow = try Self.pipeline(compiler, library, vertex: "emitterShadowVertex", fragment: "shadowFragment",
                                          format: .invalid, layout: MetalMesh.descriptor())
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .greaterEqual
        depth.isDepthWriteEnabled = true
        guard let reversedDepth = device.makeDepthStencilState(descriptor: depth)
        else { throw MetalFailure("Cannot create Metal 4 reverse-Z depth state") }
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
        shadowMap = try metalShadowMap(device: device)
        white = try metalTexture(Texture2D(width: 1, height: 1, pixels: [V4(repeating: 1)]), device: device)
        noTiles = try MetalEmitterTiles.none(device: device)
        frames = try (0..<3).map { _ in try DirectFrame(device: device) }
    }

    deinit {
        // In particular, don't release pipeline states or command allocators while in flight.
        for frame in frames { try? frame.wait() }
    }

    private static func library(_ compiler: any MTL4Compiler, _ name: String, _ source: String) throws -> any MTLLibrary {
        let options = MTLCompileOptions()
        options.languageVersion = .version4_1
        let descriptor = MTL4LibraryDescriptor()
        descriptor.name = name
        descriptor.source = source
        descriptor.options = options
        return try compiler.makeLibrary(descriptor: descriptor)
    }

    private func boxedSurface(lit: Bool) throws -> any MTLRenderPipelineState {
        if let made = lit ? boxed.lit : boxed.plain { return made }
        let library = try Self.library(compiler, "Meridian box projection", meridianBoxedSource)
        func make(_ fragment: String) throws -> any MTLRenderPipelineState {
            try Self.pipeline(compiler, library, vertex: "geometry", fragment: fragment, layout: MetalMesh.descriptor())
        }
        let made = (plain: try make("surfaceBoxed"), lit: try make("surfaceLitBoxed"))
        boxed = (made.plain, made.lit)
        return lit ? made.lit : made.plain
    }

    private func forkedSurface(lit: Bool) throws -> any MTLRenderPipelineState {
        if let made = lit ? forked.lit : forked.plain { return made }
        let library = try Self.library(compiler, "Meridian forks", meridianForkedSource)
        func make(_ fragment: String) throws -> any MTLRenderPipelineState {
            try Self.pipeline(compiler, library, vertex: "geometryForked", fragment: fragment, layout: MetalMesh.descriptor())
        }
        let made = (plain: try make("surfaceForked"), lit: try make("surfaceLitForked"))
        forked = (made.plain, made.lit)
        return lit ? made.lit : made.plain
    }

    private func facetedSurface(lit: Bool) throws -> any MTLRenderPipelineState {
        if let made = lit ? faceted.lit : faceted.plain { return made }
        let library = try Self.library(compiler, "Meridian facets", meridianFacetedSource)
        func make(_ fragment: String) throws -> any MTLRenderPipelineState {
            try Self.pipeline(compiler, library, vertex: "geometry", fragment: fragment, layout: MetalMesh.descriptor())
        }
        let made = (plain: try make("surfaceFaceted"), lit: try make("surfaceLitFaceted"))
        faceted = (made.plain, made.lit)
        return lit ? made.lit : made.plain
    }

    private func principledSurface(lit: Bool) throws -> any MTLRenderPipelineState {
        if let made = lit ? principled.lit : principled.plain { return made }
        let library = try Self.library(compiler, "Meridian principled", meridianPrincipledSource)
        func make(_ fragment: String) throws -> any MTLRenderPipelineState {
            try Self.pipeline(compiler, library, vertex: "geometry", fragment: fragment, layout: MetalMesh.descriptor())
        }
        let made = (plain: try make("surfacePrincipled"), lit: try make("surfaceLitPrincipled"))
        principled = (made.plain, made.lit)
        return lit ? made.lit : made.plain
    }

    private func areaBaseLibrary() throws -> any MTLLibrary {
        if let areaLibrary { return areaLibrary }
        let lib = try Self.library(compiler, "Meridian area lights", meridianAreaLightSource)
        areaLibrary = lib
        return lib
    }

    private func areaShadowPipeline() throws -> any MTLRenderPipelineState {
        if let areaShadow { return areaShadow }
        let lib = try areaBaseLibrary()
        let p = try Self.pipeline(compiler, lib, vertex: "localShadowVertex", fragment: "shadowFragment",
                                  format: .invalid, layout: MetalMesh.descriptor())
        areaShadow = p
        return p
    }

    private func areaSurfacePipeline(lit: Bool) throws -> any MTLRenderPipelineState {
        if let made = lit ? areaSurface.lit : areaSurface.plain { return made }
        let lib = try areaBaseLibrary()
        let name = lit ? "surfaceLitArea" : "surfaceArea"
        let p = try Self.pipeline(compiler, lib, vertex: "geometry", fragment: name, layout: MetalMesh.descriptor())
        if lit { areaSurface.lit = p } else { areaSurface.plain = p }
        return p
    }

    private func areaPrincipledPipeline(lit: Bool) throws -> any MTLRenderPipelineState {
        if let made = lit ? areaPrincipled.lit : areaPrincipled.plain { return made }
        let lib: any MTLLibrary
        if let cached = areaPrincipledLibrary {
            lib = cached
        } else {
            lib = try Self.library(compiler, "Meridian principled area lights", meridianPrincipledAreaSource)
            areaPrincipledLibrary = lib
        }
        let name = lit ? "surfaceLitPrincipledArea" : "surfacePrincipledArea"
        let p = try Self.pipeline(compiler, lib, vertex: "geometry", fragment: name, layout: MetalMesh.descriptor())
        if lit { areaPrincipled.lit = p } else { areaPrincipled.plain = p }
        return p
    }

    private func modelingViews() throws -> (surface: any MTLRenderPipelineState, guide: any MTLRenderPipelineState,
                                            assets: MetalModelingAssets) {
        if let modeling { return modeling }
        let library = try Self.library(compiler, "Meridian modeling views", meridianModelingSource)
        let made = (surface: try Self.pipeline(compiler, library, vertex: "modelingVertex", fragment: "modeling",
                                               layout: MetalMesh.descriptor()),
                    guide: try Self.pipeline(compiler, library, vertex: "modelingVertex", fragment: "modelingGuide",
                                             layout: MetalMesh.descriptor()),
                    assets: try MetalModelingAssets(device: device))
        modeling = made
        return made
    }

    /// Draws the modeling views of the main view over the surfaces the
    /// scene pass laid down: first the facings a cavity view compares, then
    /// each look, composed with what is under it.
    private func drawModeling(_ plan: MetalFrame, frame: DirectFrame, uniforms: MTLGPUAddress, settings: RenderSettings,
                              headroom: Float, beforeScale: Bool, saveDepth: Bool) throws {
        guard !plan.modeled.isEmpty, MetalModelingAssets.isSupported(device), let targets else { return }
        let views = try modelingViews(), table = frame.table
        func submit(_ item: (draw: Draw, look: ModelingLook), to encoder: any MTL4RenderCommandEncoder) throws {
            let draw = item.draw
            let mesh = try meshes.resource(for: draw.mesh, device: device, poses: frame.poses, live: frame.live)
            let edges = try mesh.edges ?? meshes.edges(for: draw.mesh, device: device)
            let tints = item.look.tinted ? mesh.tints : nil
            for buffer in [mesh.vertices, mesh.indices, tints ?? views.assets.blank, edges ?? views.assets.blank] { frame.use(buffer) }
            table.setAddress(mesh.vertices.gpuAddress, index: 0)
            table.setAddress(frame.store(ObjectUniforms(draw)), index: 2)
            var look = item.look
            if tints == nil { look.tinted = false }
            table.setAddress(frame.store(ModelingUniforms(look, edges: edges != nil, exposure: settings.exposure,
                                                          headroom: headroom, height: settings.renderHeight)), index: 5)
            table.setAddress((tints ?? views.assets.blank).gpuAddress, index: 6)
            let looks = try views.assets.texture(ModelingLooks.table(for: look.view), device: device)
            frame.use(looks)
            table.setTexture(looks.gpuResourceID, index: 14)
            Self.submit(draw, mesh, to: encoder) { first in
                table.setAddress((edges?.gpuAddress).map { $0 + MTLGPUAddress(first) } ?? views.assets.blank.gpuAddress, index: 7)
            }
        }
        var facings = white
        let hollowed = plan.modeled.filter { $0.look.view.cavity > 0 }
        if !hollowed.isEmpty {
            if modelingGuide?.color.width != targets.color.width || modelingGuide?.color.height != targets.color.height {
                modelingGuide = try MetalTargets(width: targets.color.width, height: targets.color.height, device: device)
            }
            let guide = modelingGuide!
            frame.use(guide.color)
            let encoder = try renderPass(frame, color: guide.color, depth: guide.depth, label: "Modeling guide",
                                         after: .all, clear: true)
            table.setAddress(uniforms, index: 1)
            encoder.setRenderPipelineState(views.guide)
            encoder.setDepthStencilState(reversedDepth)
            for item in hollowed { try submit(item, to: encoder) }
            encoder.endEncoding()
            facings = guide.color
        }
        let checker = try views.assets.texture(ModelingLooks.checker, device: device)
        frame.use(checker)
        frame.use(targets.color)
        let encoder = try renderPass(frame, color: targets.color, depth: targets.depth, label: "Modeling views",
                                     after: .fragment, saveDepth: saveDepth, overlay: true)
        defer { encoder.endEncoding() }
        table.setAddress(uniforms, index: 1)
        table.setTexture(checker.gpuResourceID, index: 15)
        table.setTexture(facings.gpuResourceID, index: 16)
        encoder.setRenderPipelineState(views.surface)
        encoder.setDepthStencilState(readDepth)
        for item in plan.modeled { try submit(item, to: encoder) }
        if beforeScale { encoder.barrier(afterStages: .fragment, beforeQueueStages: .all) }
    }

    private static func pipeline(_ compiler: any MTL4Compiler, _ library: any MTLLibrary,
                                 vertex: String, fragment: String, format: MTLPixelFormat = .rgba16Float,
                                 layout: MTLVertexDescriptor? = nil) throws -> any MTLRenderPipelineState {
        func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
            let descriptor = MTL4LibraryFunctionDescriptor()
            descriptor.library = library
            descriptor.name = name
            return descriptor
        }
        let pipeline = MTL4RenderPipelineDescriptor()
        pipeline.label = fragment
        pipeline.vertexFunctionDescriptor = function(vertex)
        pipeline.fragmentFunctionDescriptor = function(fragment)
        pipeline.vertexDescriptor = layout
        pipeline.colorAttachments[0].pixelFormat = format
        if fragment == "rainStreak" || fragment.hasPrefix("strandFragment") || fragment == "whitewaterFragment" {
            pipeline.colorAttachments[0].blendingState = .enabled
            pipeline.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            pipeline.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            pipeline.colorAttachments[0].writeMask = [.red, .green, .blue]
        }
        if fragment == "liquidExit" {
            pipeline.colorAttachments[0].blendingState = .enabled
            pipeline.colorAttachments[0].rgbBlendOperation = .min
            pipeline.colorAttachments[0].destinationRGBBlendFactor = .one
        }
        return try compiler.makeRenderPipelineState(descriptor: pipeline)
    }

    private func texture(_ asset: Texture2D?, frame: DirectFrame) throws -> MTLResourceID {
        guard let asset else { return white.gpuResourceID }
        let texture = try (asset.isLive ? frame.live.texture(for: asset, device: device) : nil)
            ?? textures.resource(for: asset, device: device)
        frame.use(texture)
        return texture.gpuResourceID
    }

    private func renderPass(_ frame: DirectFrame, color: (any MTLTexture)?, depth: (any MTLTexture)?,
                            label: String, after stages: MTLStages, saveDepth: Bool = false,
                            overlay: Bool = false, exitsOnly: Bool = false,
                            clear: Bool = false) throws -> any MTL4RenderCommandEncoder {
        let pass = MTL4RenderPassDescriptor()
        if let color {
            pass.colorAttachments[0].texture = color
            pass.colorAttachments[0].loadAction = overlay ? .load : .dontCare
            if exitsOnly {
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].clearColor = MTLClearColorMake(65504, 0, 0, 0)
            }
            if clear {
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            }
            pass.colorAttachments[0].storeAction = .store
        }
        if let depth {
            frame.use(depth)
            pass.depthAttachment.texture = depth
            pass.depthAttachment.clearDepth = 0
            pass.depthAttachment.loadAction = overlay ? .load : .clear
            pass.depthAttachment.storeAction = color == nil || saveDepth ? .store : .dontCare
        }
        guard let encoder = frame.command.makeRenderCommandEncoder(descriptor: pass) else {
            throw MetalFailure("Cannot encode Metal 4 pass: \(label)")
        }
        encoder.label = label
        encoder.barrier(afterQueueStages: stages, beforeStages: .fragment)
        encoder.setArgumentTable(frame.table, stages: [.vertex, .fragment])
        return encoder
    }

    private func draw(_ draws: [Draw], frame: DirectFrame, uniforms: MTLGPUAddress,
                      target: MetalTargets?, mirror: (any MTLTexture)? = nil, panorama: Texture2D? = nil,
                      shoreline: Texture2D? = nil, label: String,
                      beforeScale: Bool = false, saveDepth: Bool = false, overlay: Bool = false, strandGrade: V4? = nil,
                      backdrop: (any MTLTexture)? = nil, exits: (any MTLTexture)? = nil,
                      shadowTarget: (any MTLTexture)? = nil, paneGuide: (any MTLTexture)? = nil) throws {
        // The first pass also orders reuse of shared attachments against the prior
        // frame. Later passes only need the preceding fragment stores to be visible.
        let exitOnly = target == nil && exits != nil
        let encoder = try renderPass(frame, color: target?.color ?? exits, depth: exitOnly ? nil : target?.depth ?? shadowTarget ?? shadowMap,
                                     label: label, after: target == nil ? .all : .fragment,
                                     saveDepth: saveDepth, overlay: overlay, exitsOnly: exitOnly)
        defer { encoder.endEncoding() }
        let table = frame.table
        table.setAddress(uniforms, index: 1)
        let lights = lit?.set.isEmpty == false
        let useArea = target != nil && activeArea?.lights.isEmpty == false
        let useVolumes = target != nil && activeVolumes != nil
        let surface = useVolumes
            ? try volumeCache.directSurfacePipeline(variant: 0, lit: lights, area: useArea, compiler: compiler)
            : (useArea ? try areaSurfacePipeline(lit: lights) : (lights ? surfaceLit : surface))
        let strand = lights ? strandLit : strand
        if let target {
            frame.use(target.color)
            table.setTexture(try texture(panorama, frame: frame), index: 6)
            table.setTexture((backdrop ?? white).gpuResourceID, index: 7)
            table.setTexture((exits ?? white).gpuResourceID, index: 8)
            table.setTexture((distantMap ?? shadowMap).gpuResourceID, index: 9)
            table.setTexture(try texture(shoreline, frame: frame), index: 10)
            if let lit { table.setAddress(lit.address, index: 3) }
            table.setTexture((emitterAtlas ?? shadowMap).gpuResourceID, index: 12)
            table.setTexture((emitterTiles?.texture ?? noTiles).gpuResourceID, index: 13)
            if let activeArea, !activeArea.lights.isEmpty {
                table.setAddress(activeArea.address, index: 5)
                let atlas = activeArea.lights.castsShadows ? (localShadowAtlas ?? shadowMap) : shadowMap
                table.setTexture(atlas.gpuResourceID, index: 14)
            }
            if let activeVolumes {
                table.setAddress(activeVolumes.address, index: 6)
                for i in 0..<activeVolumes.textures.count {
                    table.setTexture(activeVolumes.textures[i].gpuResourceID, index: 19 + i)
                }
            }
            if !overlay {
                encoder.setRenderPipelineState(sky)
                encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)
            }
            encoder.setRenderPipelineState(surface)
            table.setTexture(shadowMap.gpuResourceID, index: 3)
            table.setTexture((mirror ?? white).gpuResourceID, index: 4)
        } else if let exits {
            frame.use(exits)
            encoder.setRenderPipelineState(volumeExit)
        } else {
            encoder.setRenderPipelineState(shadows)
            if draws.first?.material.kind != .glass { encoder.setDepthClipMode(.clamp) }
        }
        let opaqueDepth = draws.first?.material.kind == .glass ? paneDepth : reversedDepth
        if !exitOnly { encoder.setDepthStencilState(opaqueDepth) }
        // A draw snapshots the argument table, so one binding serves the entire pass.
        // The opaque surface's variant: 0 plain, 1 a blended box projection, 2 forked.
        var layer = MetalLayer.opaque, variant = 0
        var shadowHasCustomAlbedo = false
        var graphBuffers = MetalGraphBuffers()
        var graphBound = false
        if target != nil {
            table.setAddress(frame.emptyGraph, index: 7)
            for i in 0..<ShaderGraph.maxTextures { table.setTexture(white.gpuResourceID, index: 27 + i) }
        }
        if target == nil && !exitOnly { table.setTexture(white.gpuResourceID, index: 0) }
        var index = 0
        while index < draws.count {
            let run = Draw.geometryRun(in: draws, from: index)
            let draw = draws[index]
            index = run.upperBound
            guard draw.mesh.indexCount > 0 else { continue }
            if target != nil && layer != draw.metalLayer {
                layer = draw.metalLayer
                variant = 0
                switch layer {
                case .opaque: encoder.setRenderPipelineState(surface)
                case .strand: encoder.setRenderPipelineState(strand)
                case .rain: encoder.setRenderPipelineState(rain)
                case .whitewater:
                    encoder.setRenderPipelineState(whitewater)
                    table.setTexture((paneGuide ?? shadowMap).gpuResourceID, index: 8)
                }
                encoder.setDepthStencilState(layer == .opaque ? opaqueDepth : layer == .whitewater ? foamDepth : readDepth)
            }
            let isFluidOrGlass = draw.material.kind == .water || draw.material.kind == .liquid || draw.material.kind == .glass
            let wanted = draw.material.boxBlend != nil ? 1
                : draw.material.forked ? 2
                : draw.sceneFaceted ? 3
                : draw.material.usesPrincipledRaster ? 4
                : (useArea && lights && isFluidOrGlass) ? 5 : 0
            if target != nil && layer == .opaque && variant != wanted {
                variant = wanted
                let nextPipeline: any MTLRenderPipelineState
                if useVolumes {
                    nextPipeline = try volumeCache.directSurfacePipeline(variant: variant, lit: lights, area: useArea, compiler: compiler)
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
            if blended { table.setAddress(frame.store(BoxUniforms(draw)), index: 4) }
            let mesh = try meshes.resource(for: draw.mesh, device: device, poses: frame.poses, live: frame.live)
            frame.use(mesh.vertices)
            frame.use(mesh.indices)
            table.setAddress(mesh.vertices.gpuAddress, index: 0)
            let own = target == nil ? 0 : lit?.set.own(draw) ?? 0
            table.setAddress(frame.store(ObjectUniforms(draw, strandGrade: strandGrade, behindGlass: paneGuide != nil,
                                                        own: own)), index: 2)
            // ObjectUniforms occupies exactly one 256-byte arena slot. The
            // argument table points to the first record of this contiguous run.
            for i in run.dropFirst() { _ = frame.store(ObjectUniforms(draws[i])) }
            let material = draw.material
            if target == nil && !exitOnly {
                if material.alphaCutoff > 0, let albedo = material.albedo {
                    table.setTexture(try texture(albedo, frame: frame), index: 0)
                    shadowHasCustomAlbedo = true
                } else if shadowHasCustomAlbedo {
                    table.setTexture(white.gpuResourceID, index: 0)
                    shadowHasCustomAlbedo = false
                }
            } else {
                let albedo = target == nil && material.alphaCutoff <= 0 ? nil : material.albedo
                table.setTexture(try texture(albedo, frame: frame), index: 0)
            }
            if target != nil {
                table.setTexture(try texture(material.normalMap, frame: frame), index: 1)
                table.setTexture(try texture(material.orm, frame: frame), index: 2)
                table.setTexture(try texture(material.emissionMap, frame: frame), index: 11)
                if material.shader != nil || graphBound {
                    if let shader = material.shader {
                        let code = try graphBuffers.buffer(shader, device: device)
                        frame.use(code)
                        table.setAddress(code.gpuAddress, index: 7)
                    } else { table.setAddress(frame.emptyGraph, index: 7) }
                    for i in 0..<ShaderGraph.maxTextures {
                        table.setTexture(try texture(material.shaderImage(i), frame: frame), index: 27 + i)
                    }
                    graphBound = material.shader != nil
                }
                table.setTexture(try texture(draw.irradiance?.texture, frame: frame), index: 5)
                if variant == 4 {
                    table.setTexture(try texture(material.clearcoatMap, frame: frame), index: 15)
                    table.setTexture(try texture(material.sheenMap, frame: frame), index: 16)
                    table.setTexture(try texture(material.transmissionMap, frame: frame), index: 17)
                    table.setTexture(try texture(material.opacityMap, frame: frame), index: 18)
                }
            }
            Self.submit(draw, mesh, to: encoder, instances: run.count)
        }
        // MetalFX owns its internal stages. Order the input store before all its work.
        if beforeScale { encoder.barrier(afterStages: .fragment, beforeQueueStages: .all) }
    }

    /// Depth as the light of each shadowed emitter sees the scene, one tile a cube face.
    private func encodeEmitterShadows(_ emitters: MetalEmitters, frame: DirectFrame) throws {
        guard emitters.castsShadows else { return }
        if emitterAtlas == nil { emitterAtlas = try MetalEmitters.atlas(device: device) }
        let encoder = try renderPass(frame, color: nil, depth: emitterAtlas, label: "Emitter shadows", after: .all)
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(emitterShadow)
        encoder.setDepthStencilState(reversedDepth)
        let table = frame.table
        for view in emitters.views {
            encoder.setViewport(MetalEmitters.viewport(view))
            encoder.setScissorRect(MetalEmitters.scissor(view))
            table.setAddress(frame.store(view.face), index: 1)
            for draw in view.casters {
                let mesh = try meshes.resource(for: draw.mesh, device: device, poses: frame.poses, live: frame.live)
                frame.use(mesh.vertices)
                frame.use(mesh.indices)
                table.setAddress(mesh.vertices.gpuAddress, index: 0)
                table.setAddress(frame.store(ObjectUniforms(draw)), index: 2)
                let albedo = draw.material.alphaCutoff > 0 ? draw.material.albedo : nil
                table.setTexture(try texture(albedo, frame: frame), index: 0)
                Self.submit(draw, mesh, to: encoder)
            }
        }
    }

    private func encodeLocalShadows(_ areaLights: MetalAreaLights, frame: DirectFrame) throws {
        guard areaLights.castsShadows else { return }
        if localShadowAtlas == nil || localShadowAtlas?.width != areaLights.atlasWidth || localShadowAtlas?.height != areaLights.atlasHeight {
            localShadowAtlas = try MetalAreaLights.atlas(device: device, width: areaLights.atlasWidth, height: areaLights.atlasHeight)
        }
        let shadowPipe = try areaShadowPipeline()
        let encoder = try renderPass(frame, color: nil, depth: localShadowAtlas, label: "Local shadows", after: .all)
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(shadowPipe)
        encoder.setDepthStencilState(reversedDepth)
        let table = frame.table
        for view in areaLights.views {
            encoder.setViewport(MetalAreaLights.viewport(view))
            encoder.setScissorRect(MetalAreaLights.scissor(view))
            table.setAddress(frame.store(view.slot), index: 1)
            for draw in view.casters {
                let mesh = try meshes.resource(for: draw.mesh, device: device, poses: frame.poses, live: frame.live)
                frame.use(mesh.vertices)
                frame.use(mesh.indices)
                table.setAddress(mesh.vertices.gpuAddress, index: 0)
                table.setAddress(frame.store(ObjectUniforms(draw)), index: 2)
                let albedo = draw.material.alphaCutoff > 0 ? draw.material.albedo : nil
                table.setTexture(try texture(albedo, frame: frame), index: 0)
                Self.submit(draw, mesh, to: encoder)
            }
        }
    }

    /// Draws the whole mesh, or the runs of a live mesh the view can see.
    /// `each` is told the first triangle of a run before it is drawn.
    private static func submit(_ draw: Draw, _ mesh: MetalMesh, to encoder: any MTL4RenderCommandEncoder,
                               instances: Int = 1, each: (Int) -> Void = { _ in }) {
        for span in draw.spans ?? [0..<draw.mesh.indexCount] {
            let offset = span.lowerBound * MemoryLayout<UInt32>.stride
            each(span.lowerBound / 3)
            encoder.drawIndexedPrimitives(primitiveType: .triangle, indexCount: span.count, indexType: .uint32,
                                          indexBuffer: mesh.indices.gpuAddress + MTLGPUAddress(offset),
                                          indexBufferLength: mesh.indices.length - offset,
                                          instanceCount: instances, baseVertex: 0, baseInstance: 0)
        }
    }

    private func copyShadowMap(from source: any MTLTexture, to destination: any MTLTexture,
                               frame: DirectFrame) throws {
        frame.use(source)
        frame.use(destination)
        guard let encoder = frame.command.makeComputeCommandEncoder()
        else { throw MetalFailure("Cannot encode Metal 4 distant shadow copy") }
        encoder.label = "Distant shadow copy"
        encoder.barrier(afterQueueStages: .all, beforeStages: .blit)
        encoder.copy(sourceTexture: source, destinationTexture: destination)
        encoder.barrier(afterStages: .blit, beforeQueueStages: .all)
        encoder.endEncoding()
    }

    private func encodeObjectID(_ plan: MetalFrame, frame: DirectFrame, uniforms: MTLGPUAddress,
                                target: MetalTargets) throws -> any MTLTexture {
        if objectIDPipeline == nil {
            let lib = try Self.library(compiler, "Meridian object ID", meridianCompositeObjectIDSource)
            objectIDPipeline = try Self.pipeline(compiler, lib, vertex: "compObjectIDVertex", fragment: "compObjectID",
                                                 format: .r32Uint, layout: MetalMesh.descriptor())
        }
        let grid = metalMaskGrid(target.depth.width, target.depth.height)
        let w = target.depth.width * grid, h = target.depth.height * grid
        if objectIDTexture?.width != w || objectIDTexture?.height != h || objectDepth == nil {
            let ids = try metalTarget(.r32Uint, width: w, height: h, device: device, usage: .shaderRead)
            objectDepth = try metalTarget(.depth32Float, width: w, height: h, device: device, usage: [])
            objectIDTexture = ids
        }
        let oidTex = objectIDTexture!
        frame.use(oidTex)
        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = oidTex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        frame.use(objectDepth!)
        pass.depthAttachment.texture = objectDepth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = frame.command.makeRenderCommandEncoder(descriptor: pass) else {
            throw MetalFailure("Cannot encode Metal 4 object-ID pass")
        }
        encoder.label = "Object ID"
        defer { encoder.endEncoding() }
        encoder.barrier(afterQueueStages: .fragment, beforeStages: .fragment)
        encoder.setArgumentTable(frame.table, stages: [.vertex, .fragment])
        encoder.setRenderPipelineState(objectIDPipeline!)
        encoder.setDepthStencilState(reversedDepth)
        let table = frame.table
        table.setAddress(uniforms, index: 1)
        table.setTexture(white.gpuResourceID, index: 0)
        var customAlbedo = false
        for list in [plan.draws, plan.oceans, plan.liquids, plan.panes, plan.translucent] {
            for draw in list where draw.mesh.indexCount > 0 {
                let mesh = try meshes.resource(for: draw.mesh, device: device, poses: frame.poses, live: frame.live)
                frame.use(mesh.vertices)
                frame.use(mesh.indices)
                table.setAddress(mesh.vertices.gpuAddress, index: 0)
                table.setAddress(frame.store(ObjectUniforms(draw)), index: 2)
                table.setAddress(frame.store(draw.object), index: 3)
                if draw.material.alphaCutoff > 0, let albedo = draw.material.albedo {
                    table.setTexture(try texture(albedo, frame: frame), index: 0)
                    customAlbedo = true
                } else if customAlbedo {
                    table.setTexture(white.gpuResourceID, index: 0)
                    customAlbedo = false
                }
                Self.submit(draw, mesh, to: encoder)
            }
        }
        return oidTex
    }

    private func encode(_ plan: MetalFrame, volumes: [RenderVolume], particles: [ParticleBatch] = [],
                        particleFrame: ParticleFrameGPU? = nil, settings: RenderSettings, metalFX: Bool,
                        headroom: Float = 0, needsDepth: Bool = false, needsObjectID: Bool = false,
                        into frame: DirectFrame) throws -> (color: any MTLTexture, objectID: (any MTLTexture)?) {
        if metalFX {
            guard settings.scale < 1, settings.renderWidth < settings.width || settings.renderHeight < settings.height else {
                throw MetalFailure("MetalFX requires a render scale below 1 and a larger output image")
            }
            if upscale?.matches(settings) != true { upscale = try DirectScale(settings, compiler: compiler) }
        } else {
            upscale = nil
        }
        let usage = upscale?.scaler.colorTextureUsage ?? []
        let width = settings.renderWidth, height = settings.renderHeight
        if targets?.color.width != width || targets?.color.height != height || targets?.color.usage.contains(usage) != true {
            targets = try MetalTargets(width: width, height: height, device: device, colorUsage: usage)
        }
        frame.use(white)
        textures.beginFrame(plan.textureDemand)
        defer {
            meshes.endFrame()
            textures.prefetch(plan.upcomingTextures, device: device) { frame.use($0) }
            textures.endFrame()
        }
        for asset in plan.residentTextures {
            _ = try texture(asset, frame: frame)
        }
        let main = frame.store(plan.main)
        try draw(plan.casters, frame: frame, uniforms: main, target: nil, label: "Sun shadows")
        if let distant = plan.distantCasters, let volumeKey = plan.distantVolumeKey {
            if distantMap?.width != plan.distantResolution {
                distantMap = try metalShadowMap(device: device, size: plan.distantResolution)
                distantStaticMap = nil
                distantCache.reset()
            }
            let target = distantMap!
            switch distantCache.plan(volume: volumeKey, casters: distant) {
            case .rebuildAll(let list):
                distantStaticMap = nil
                try draw(list, frame: frame, uniforms: frame.store(plan.main.wideProjection), target: nil,
                         label: "Distant sun shadows", shadowTarget: target)
            case .reuseAll:
                frame.use(target)
                distantCache.touchStatic(meshes: &meshes, textures: &textures)
            case .rebuildStatic(let staticCasters, let dynamicCasters):
                if distantStaticMap?.width != plan.distantResolution {
                    distantStaticMap = try metalShadowMap(device: device, size: plan.distantResolution)
                }
                let staticMap = distantStaticMap!
                let wideUniforms = frame.store(plan.main.wideProjection)
                try draw(staticCasters, frame: frame, uniforms: wideUniforms, target: nil,
                         label: "Distant static shadows", shadowTarget: staticMap)
                try copyShadowMap(from: staticMap, to: target, frame: frame)
                if !dynamicCasters.isEmpty {
                    try draw(dynamicCasters, frame: frame, uniforms: wideUniforms, target: nil,
                             label: "Distant dynamic shadows", overlay: true, shadowTarget: target)
                }
            case .reuseStatic(let dynamicCasters):
                distantCache.touchStatic(meshes: &meshes, textures: &textures)
                try copyShadowMap(from: distantStaticMap!, to: target, frame: frame)
                if !dynamicCasters.isEmpty {
                    try draw(dynamicCasters, frame: frame, uniforms: frame.store(plan.main.wideProjection), target: nil,
                             label: "Distant dynamic shadows", overlay: true, shadowTarget: target)
                }
            }
        } else {
            distantMap = nil
            distantStaticMap = nil
            distantCache.reset()
        }
        try encodeEmitterShadows(plan.emitters, frame: frame)
        if let atlas = emitterAtlas { frame.use(atlas) }
        try encodeLocalShadows(plan.areaLights, frame: frame)
        if plan.areaLights.castsShadows, let atlas = localShadowAtlas { frame.use(atlas) }
        for emitters in [plan.emitters, plan.reflectedEmitters].compactMap({ $0 })
        where emitters.set.tiles.contains(where: { $0 != nil }) {
            if emitterTiles == nil { emitterTiles = try MetalEmitterTiles(device: device) }
            try emitterTiles?.hold(emitters)
        }
        frame.use(emitterTiles?.texture ?? noTiles)
        let glow = (plan.emitters.set, frame.store(plan.emitters.uniforms))
        lit = plan.reflectedEmitters.map { ($0.set, frame.store($0.uniforms)) } ?? glow
        let mainArea: (MetalAreaLights, MTLGPUAddress)? = plan.areaLights.isEmpty ? nil
            : (plan.areaLights, frame.store(plan.areaLights.uniforms))
        activeArea = plan.reflectedAreaLights.flatMap { $0.isEmpty ? nil : ($0, frame.store($0.uniforms)) }
        defer { lit = nil; activeArea = nil }
        if let reflection = plan.reflection {
            if reflected?.color.width != plan.reflectionWidth || reflected?.color.height != plan.reflectionHeight {
                reflected = try MetalTargets(width: plan.reflectionWidth, height: plan.reflectionHeight, device: device)
            }
            try draw(plan.reflectedDraws, frame: frame, uniforms: frame.store(reflection),
                     target: reflected, panorama: plan.panorama, shoreline: plan.shoreline, label: "Planar reflection")
        } else {
            reflected = nil
        }
        lit = glow
        activeArea = mainArea
        let hasVolumes = !volumes.isEmpty
        if hasVolumes {
            let prepared = try volumeCache.prepare(volumes, device: device)
            for tex in prepared.textures { frame.use(tex) }
            activeVolumes = (frame.store(prepared.batch), prepared.textures)
        } else {
            activeVolumes = nil
        }
        defer { activeVolumes = nil }
        let hasParticles = !particles.isEmpty
        let keepDepth = plan.keepDepth || hasVolumes || hasParticles || needsDepth
        let scaleNext = metalFX && !hasVolumes && !hasParticles && plan.optics == nil && plan.grade == nil && plan.ambientOcclusion == nil && plan.overlays.isEmpty
        let views = !plan.modeled.isEmpty && MetalModelingAssets.isSupported(device)
        try draw(plan.draws, frame: frame, uniforms: main, target: targets, mirror: reflected?.color,
                 panorama: plan.panorama, shoreline: plan.shoreline, label: "HDR scene",
                 beforeScale: scaleNext && !plan.hasTransmission && !views,
                 saveDepth: keepDepth || plan.hasTransmission)
        try drawModeling(plan, frame: frame, uniforms: main, settings: settings, headroom: headroom,
                         beforeScale: scaleNext && !plan.hasTransmission, saveDepth: keepDepth || plan.hasTransmission)
        let hasMoreTranslucent = !plan.translucent.isEmpty
        if !plan.oceans.isEmpty {
            let background = try post.transmissionInput(targets!.color) { try fullscreen($0, frame: frame) }
            let more = !plan.liquids.isEmpty || !plan.whitewater.isEmpty || !plan.panes.isEmpty || hasMoreTranslucent
            try draw(plan.oceans, frame: frame, uniforms: main, target: targets, mirror: reflected?.color,
                     panorama: plan.panorama, shoreline: plan.shoreline, label: "Shallow ocean transmission", beforeScale: scaleNext && !more,
                     saveDepth: keepDepth || more, overlay: true, backdrop: background)
        }
        if let glass = try post.refraction(targets!.color, frame: plan, draw: {
            try fullscreen($0, frame: frame)
        }) {
            if let exit = glass.exit {
                try draw(plan.closedLiquids, frame: frame, uniforms: main, target: nil, label: "Liquid thickness", exits: exit)
            }
            let afterLiquid = !plan.whitewater.isEmpty || !plan.panes.isEmpty || hasMoreTranslucent
            try draw(plan.liquids, frame: frame, uniforms: main, target: targets, panorama: plan.panorama,
                     label: "Liquid transmission", beforeScale: scaleNext && !afterLiquid,
                     saveDepth: keepDepth || afterLiquid,
                     overlay: true, backdrop: glass.background, exits: glass.exit)
        }
        let foamBed = try post.contactDepth(targets!.depth,frame:plan) { try fullscreen($0,frame:frame) }
        let guide = try post.windowDepth(targets!.color, order: plan.foamOrder)
        if let guide {
            try draw(plan.panes, frame: frame, uniforms: main, target: nil, label: "Nearest window", shadowTarget: guide)
        }
        if !plan.whitewater.isEmpty && plan.foamOrder != .afterGlass {
            try draw(plan.whitewater, frame: frame, uniforms: main, target: targets, panorama: plan.panorama,
                     label: "Aerated water", beforeScale: scaleNext && plan.panes.isEmpty && !hasMoreTranslucent,
                     saveDepth: keepDepth || !plan.panes.isEmpty || hasMoreTranslucent, overlay: true,
                     backdrop: foamBed, paneGuide: guide)
        }
        if !plan.panes.isEmpty {
            let background = try post.transmissionInput(targets!.color) { try fullscreen($0, frame: frame) }
            try draw(plan.panes, frame: frame, uniforms: main, target: targets, panorama: plan.panorama,
                     label: "Window transmission", beforeScale: scaleNext && plan.foamOrder == .beforeGlass && !hasMoreTranslucent,
                     saveDepth: keepDepth || plan.foamOrder != .beforeGlass || hasMoreTranslucent,
                     overlay: true, backdrop: background)
        }
        if hasMoreTranslucent {
            let background = try post.transmissionInput(targets!.color) { try fullscreen($0, frame: frame) }
            try draw(plan.translucent, frame: frame, uniforms: main, target: targets, panorama: plan.panorama,
                     label: "Principled transmission", beforeScale: scaleNext && plan.foamOrder == .beforeGlass,
                     saveDepth: keepDepth || plan.foamOrder != .beforeGlass,
                     overlay: true, backdrop: background)
        }
        if plan.foamOrder != .beforeGlass {
            try draw(plan.whitewater, frame: frame, uniforms: main, target: targets, panorama: plan.panorama,
                     label: "Foreground spray", beforeScale: scaleNext, saveDepth: keepDepth,
                     overlay: true, backdrop: foamBed)
        }
        if let prepared = activeVolumes {
            let pso = try volumeCache.directPipeline(compiler: compiler)
            let encoder = try renderPass(frame, color: targets!.color, depth: nil, label: "Smoke volumes",
                                         after: .fragment, overlay: true)
            encoder.setRenderPipelineState(pso)
            frame.use(targets!.depth)
            frame.table.setAddress(main, index: 0)
            frame.table.setAddress(prepared.address, index: 1)
            frame.table.setTexture(targets!.depth.gpuResourceID, index: 0)
            for i in 0..<prepared.textures.count {
                frame.table.setTexture(prepared.textures[i].gpuResourceID, index: 1 + i)
            }
            encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)
            if !hasParticles && metalFX && plan.optics == nil && plan.grade == nil && plan.ambientOcclusion == nil && plan.overlays.isEmpty {
                encoder.barrier(afterStages: .fragment, beforeQueueStages: .all)
            }
            encoder.endEncoding()
            activeVolumes = nil
        }
        if hasParticles, let particleFrame {
            try particleCache.encodeDirect(
                particles: particles, frameUniforms: particleFrame, frame: frame, slot: next,
                target: targets!, device: device, compiler: compiler,
                saveDepth: plan.keepDepth || needsDepth,
                beforeScale: metalFX && plan.optics == nil && plan.grade == nil && plan.ambientOcclusion == nil && plan.overlays.isEmpty,
                reversedDepth: reversedDepth, readDepth: readDepth,
                meshes: &meshes, texture: { try self.texture($0, frame: frame) }
            )
        }
        let aoBeforeScale = metalFX && plan.overlays.isEmpty && plan.grade == nil && plan.optics == nil
        let color = try post.optics(targets!, frame: plan, usage: usage, draw: {
            try fullscreen($0, frame: frame, beforeScale: metalFX && plan.overlays.isEmpty)
        }, drawAO: {
            try self.runComposite($0, frame: frame, beforeScale: aoBeforeScale)
        })
        if !plan.overlays.isEmpty {
            try draw(plan.overlays, frame: frame, uniforms: main, target: MetalTargets(color: color, depth: targets!.depth),
                     panorama: plan.panorama, label: "Fine strands and precipitation", beforeScale: metalFX,
                     saveDepth: needsDepth, overlay: true, strandGrade: plan.grade)
        }
        let oid: (any MTLTexture)?
        if needsObjectID {
            oid = try encodeObjectID(plan, frame: frame, uniforms: main, target: targets!)
        } else {
            objectIDTexture = nil
            objectDepth = nil
            oid = nil
        }
        guard let upscale else { return (color, oid) }
        upscale.encode(color, into: frame)
        return (upscale.output, oid)
    }

    private func runComposite(_ pass: MetalComposite.Pass, frame: DirectFrame, beforeScale: Bool = false) throws {
        frame.use(pass.target)
        for (tex, _) in pass.textures { frame.use(tex) }
        if let idBuf = pass.idBuffer { frame.use(idBuf) }
        let afterScale = frame.scaler != nil && pass.textures.contains { $0.texture === upscale?.output }
        let encoder = try renderPass(frame, color: pass.target, depth: nil, label: pass.pipeline.label ?? "Composite",
                                     after: afterScale ? .all : .fragment)
        encoder.setRenderPipelineState(pass.pipeline)
        for (tex, index) in pass.textures { frame.table.setTexture(tex.gpuResourceID, index: index) }
        frame.table.setAddress(frame.store(pass.uniforms), index: 0)
        if let idBuf = pass.idBuffer {
            frame.table.setAddress(idBuf.gpuAddress + MTLGPUAddress(pass.idOffset), index: 1)
        }
        encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)
        if beforeScale { encoder.barrier(afterStages: .fragment, beforeQueueStages: .all) }
        encoder.endEncoding()
    }

    private func fullscreen(_ pass: MetalPost.Pass, frame: DirectFrame, drawable: (any MTLTexture)? = nil,
                            beforeScale: Bool = false) throws {
        if pass.target !== drawable { frame.use(pass.target) }
        // A MetalFX result can come from any stage. Scatter levels and all other
        // scene targets are produced by the preceding render pass's fragment stage.
        let afterScale = frame.scaler != nil && pass.source === upscale?.output
        let encoder = try renderPass(frame, color: pass.target, depth: nil, label: pass.pipeline.label ?? "Post",
                                     after: afterScale ? .all : .fragment)
        encoder.setRenderPipelineState(pass.pipeline)
        pass.bind { frame.table.setTexture($0.gpuResourceID, index: $1) }
        if let params = pass.uniforms { frame.table.setAddress(frame.store(params), index: 0) }
        encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)
        if beforeScale { encoder.barrier(afterStages: .fragment, beforeQueueStages: .all) }
        encoder.endEncoding()
    }

    /// Synchronous linear HDR readback, at internal resolution unless upscaled by MetalFX.
    public func render(_ scene: RenderScene, settings: RenderSettings, metalFX: Bool = false) throws -> HDRFrame {
        let frame = frames[next]
        let plan = MetalFrame(scene, width: settings.renderWidth, height: settings.renderHeight, shadowCache: shadowCache)
        let output = try post.captureTarget(device: device, width: metalFX ? settings.width : settings.renderWidth,
                                            height: metalFX ? settings.height : settings.renderHeight,
                                            filtered: scene.bloomEnabled)
        var committed = false
        defer { if !committed { distantCache.reset() } }
        let volUniforms = scene.volumes.isEmpty ? 0 : 8
        let particleUniforms = scene.particles.isEmpty ? 0 : 1 + scene.particles.count
        let particleFrame = scene.particles.isEmpty ? nil : ParticleFrameGPU(scene, width: settings.renderWidth, height: settings.renderHeight)
        try frame.record(plan, outputUniforms: (output.filtered ? 1 + output.bands.count : 0) + volUniforms + particleUniforms) {
            let color = try encode(plan, volumes: scene.volumes, particles: scene.particles, particleFrame: particleFrame, settings: settings, metalFX: metalFX, into: frame).color
            for band in output.bands { frame.use(band.buffer) }
            try post.capture(color, to: output, draw: { try fullscreen($0, frame: frame) }, copy: frame.copyForReadback)
        }
        liveUploadBytes = frame.live.lastCopied
        frame.commit(to: queue)
        committed = true
        try frame.wait()
        lastGPUDuration = frame.lastGPUDuration
        return try output.image()
    }

    /// GPU-only presentation. A hidden or minimized view can temporarily have no drawable.
    @MainActor public func present(_ scene: RenderScene, settings: RenderSettings, in view: MTKView,
                                   edr: Bool, metalFX: Bool = false,
                                   transform: DisplayTransform = .filmic, grade: CompositeStack? = nil,
                                   frameIndex: Int = 0, assetRoot: URL? = nil) throws {
        _ = try submit(scene, settings: settings, to: .view(view, edr: edr), metalFX: metalFX,
                       transform: transform, grade: grade, frameIndex: frameIndex, assetRoot: assetRoot)
    }

    @MainActor func submit(_ scene: RenderScene, settings: RenderSettings, to output: MetalPresentation,
                           metalFX: Bool, transform: DisplayTransform = .filmic, grade: CompositeStack? = nil,
                           frameIndex: Int = 0, assetRoot: URL? = nil) throws -> MetalCompletion? {
        let headroom = try output.headroom(device: device)
        let frame = frames[next]
        let plan = MetalFrame(scene, width: settings.renderWidth, height: settings.renderHeight, shadowCache: shadowCache)
        let enabled = scene.bloomEnabled
        let req = grade.activeRequiredPasses
        let reference = try grade?.referenceGuides(scene, width: metalFX ? settings.width : settings.renderWidth,
                                                   height: metalFX ? settings.height : settings.renderHeight, device: device)
        let needsDepth = reference == nil && req.contains(.depth)
        let needsObject = reference == nil && req.contains(.object)
        let extraObjectDraws = needsObject
            ? plan.draws.count + plan.oceans.count + plan.liquids.count + plan.panes.count + plan.translucent.count
            : 0
        let compUniforms = MetalComposite.uniformBudget(for: grade) + (grade.hasActiveLiveGrade ? 2 : 0)
        var committed = false
        defer { if !committed { distantCache.reset() } }
        let volUniforms = scene.volumes.isEmpty ? 0 : 8
        let particleUniforms = scene.particles.isEmpty ? 0 : 1 + scene.particles.count
        let particleFrame = scene.particles.isEmpty ? nil : ParticleFrameGPU(scene, width: settings.renderWidth, height: settings.renderHeight)
        let destination: MetalPresentation.Surface? = try frame.record(
            plan, outputUniforms: (enabled ? 2 : 1) + volUniforms + particleUniforms + compUniforms, extraObjectDraws: extraObjectDraws
        ) {
            let encoded = try encode(plan, volumes: scene.volumes, particles: scene.particles, particleFrame: particleFrame,
                                     settings: settings, metalFX: metalFX, headroom: headroom,
                                     needsDepth: needsDepth, needsObjectID: needsObject, into: frame)
            guard let target = output.acquire() else { return nil }
            if let drawable = target.drawable { frame.command.useResidencySet(drawable.layer.residencySet) }
            let depthInput: MetalCompositeDepth? = reference?.depth ?? (needsDepth ? targets.map { .raster(depth: $0.depth, inverseDepth: plan.main.inverseDepth) } : nil)
            try post.present(encoded.color, to: target.texture, enabled: enabled,
                             exposure: settings.exposure, headroom: headroom,
                             transform: transform, grade: grade, depth: depthInput, objectID: reference?.objects ?? encoded.objectID,
                             maskGrid: reference == nil ? metalMaskGrid(settings.renderWidth, settings.renderHeight) : 0,
                             passes: reference?.passes ?? [:],
                             frameIndex: frameIndex, assetRoot: assetRoot,
                             draw: { try fullscreen($0, frame: frame, drawable: target.drawable?.texture) },
                             drawComposite: { try self.runComposite($0, frame: frame) })
            lastCompositeError = post.lastCompositeError
            return target
        }
        liveUploadBytes = frame.live.lastCopied
        guard let destination else { return nil }
        if let drawable = destination.drawable {
            if let onPresented { drawable.addPresentedHandler { onPresented($0.presentedTime) } }
            queue.waitForDrawable(drawable)
        }
        frame.commit(to: queue)
        committed = true
        next = (next + 1) % frames.count
        guard let drawable = destination.drawable else {
            return {
                try frame.wait()
                self.lastGPUDuration = frame.lastGPUDuration
            }
        }
        queue.signalDrawable(drawable)
        drawable.present()
        return nil
    }
}
#endif
