#if canImport(MetalKit)
import Foundation
import MetalKit

/// One set of pipelines and bloom levels per serial render queue, not per presentation slot.
/// Composite straight into the drawable or capture buffer: no second full-size HDR scene.
final class MetalPost {
    struct Uniforms: BitwiseCopyable {
        let params: V4
        let inverseDepth: V2
        let mode: UInt32
        let pad: UInt32
    }

    struct Pass {
        let pipeline: any MTLRenderPipelineState
        let source, target: any MTLTexture
        let levels: [any MTLTexture]
        let params: V4?
        var secondary: (any MTLTexture)? = nil
        var inverseDepth: V2 = .zero
        var mode: UInt32 = 0
        var uniforms: Uniforms? { params.map { Uniforms(params: $0, inverseDepth: inverseDepth, mode: mode, pad: 0) } }

        func bind(_ set: (any MTLTexture, Int) -> Void) {
            set(source, 0)
            if let secondary { set(secondary, 1) }
            // Level zero is the bright pass. Even tiny frames have four scatter bindings.
            if !levels.isEmpty {
                for index in 1...4 { set(levels[min(index, levels.count - 1)], index) }
            }
        }
    }

    private let compile: (String, MTLPixelFormat) throws -> any MTLRenderPipelineState
    private let makeComposite: (() throws -> MetalComposite)?
    private let makeAO: (() throws -> MetalAO)?
    private var displays = [MTLPixelFormat: any MTLRenderPipelineState]()
    private var displaysTransformed = [MTLPixelFormat: any MTLRenderPipelineState]()
    private var composites = [MTLPixelFormat: any MTLRenderPipelineState]()
    private var compositesTransformed = [MTLPixelFormat: any MTLRenderPipelineState]()
    private var highlights, scatter: (any MTLRenderPipelineState)?
    private var levels = [any MTLTexture]()
    private var bloomLinear: (any MTLTexture)?
    private var compositeEngine: MetalComposite?
    private var aoEngine: MetalAO?
    private let opticsPipeline: any MTLRenderPipelineState
    private var farPipeline: (any MTLRenderPipelineState)?
    private var background: (any MTLTexture)?
    private var focused: (any MTLTexture)?
    private var cameraPipeline: (any MTLRenderPipelineState)?
    private var graded: (any MTLTexture)?
    private var backdrop: (any MTLTexture)?
    private var copyPipeline: (any MTLRenderPipelineState)?
    private var contactGuide: (any MTLTexture)?
    private var depthCopy: (any MTLRenderPipelineState)?
    private var exitDepth: (any MTLTexture)?
    private var paneGuide: (any MTLTexture)?

    func windowDepth(_ image: any MTLTexture, order: WhitewaterOrder) throws -> (any MTLTexture)? {
        guard order == .crossing else { paneGuide = nil; return nil }
        if paneGuide?.width != image.width || paneGuide?.height != image.height {
            paneGuide = try metalTarget(.depth32Float, width: image.width, height: image.height,
                                        device: image.device, usage: .shaderRead)
        }
        return paneGuide
    }
    private var readback: MetalReadback?

    var lastCompositeError: String? { compositeEngine?.lastError }
    var debugCompositeTextureCount: Int { (compositeEngine?.allocatedTextureCount ?? 0) + (bloomLinear == nil ? 0 : 1) }
    var debugAOTextureCount: Int { aoEngine?.allocatedTextureCount ?? 0 }
    var debugCurveUploads: Int { compositeEngine?.curveUploadCount ?? 0 }
    var debugLUTUploads: Int { compositeEngine?.lutUploadCount ?? 0 }

    init(compile: @escaping (String, MTLPixelFormat) throws -> any MTLRenderPipelineState,
         makeComposite: (() throws -> MetalComposite)? = nil,
         makeAO: (() throws -> MetalAO)? = nil) throws {
        self.compile = compile
        self.makeComposite = makeComposite
        self.makeAO = makeAO
        opticsPipeline = try compile("opticalResolve", .rgba16Float)
    }

    /// Captures complete synchronously and image() copies into independent
    /// Float storage. Keep one same-size allocation for movies and profiles.
    /// Large stills and switching back to presentation release it.
    func captureTarget(device: any MTLDevice, width: Int, height: Int, filtered: Bool) throws -> MetalReadback {
        if let readback, readback.width == width, readback.height == height, readback.filtered == filtered {
            return readback
        }
        readback = nil
        let output = try MetalReadback(device: device, width: width, height: height, filtered: filtered)
        if output.bands.count == 1 && output.bands[0].buffer.length <= 64 * 1024 * 1024 { readback = output }
        return output
    }

    func optics(_ targets: MetalTargets, frame: MetalFrame, usage: MTLTextureUsage = [],
                draw: (Pass) throws -> Void,
                drawAO: ((MetalComposite.Pass) throws -> Void)? = nil) throws -> any MTLTexture {
        let source = targets.color
        var image = source
        if let ao = frame.ambientOcclusion, ao.enabled, ao.strength > 0, let drawAO, let makeAO {
            if aoEngine == nil { aoEngine = try makeAO() }
            let aoUsage: MTLTextureUsage = (frame.grade == nil && frame.optics == nil) ? usage : []
            image = try aoEngine!.apply(color: image, depth: targets.depth, focal: frame.focal,
                                        inverseDepth: frame.main.inverseDepth, settings: ao,
                                        usage: aoUsage, draw: drawAO)
        } else {
            aoEngine = nil
        }
        if let grade = frame.grade {
            if cameraPipeline == nil { cameraPipeline = try compile("cameraFinish", .rgba16Float) }
            if graded?.width != source.width || graded?.height != source.height || graded?.usage.contains(usage) != true {
                graded = try metalTarget(.rgba16Float, width: source.width, height: source.height, device: source.device,
                                         usage: usage.union(.shaderRead))
            }
            try draw(Pass(pipeline: cameraPipeline!, source: image, target: graded!, levels: [], params: grade,
                          secondary: targets.depth, inverseDepth: frame.main.inverseDepth))
            image = graded!
        } else { graded = nil }
        guard let parameters = frame.optics else { focused = nil; background = nil; return image }
        if focused?.width != image.width || focused?.height != image.height || focused?.usage.contains(usage) != true {
            focused = try metalTarget(.rgba16Float, width: image.width, height: image.height, device: image.device,
                                      usage: usage.union(.shaderRead))
        }
        // Infinity is the maximum far blur. Near blur and diffusion use only the full-size image.
        if parameters.x > 6 {
            if farPipeline == nil { farPipeline = try compile("gatherBackground", .rgba16Float) }
            let w = (image.width + 3) / 4, h = (image.height + 3) / 4
            if background?.width != w || background?.height != h {
                background = try metalTarget(.rgba16Float, width: w, height: h, device: image.device, usage: .shaderRead)
            }
            try draw(Pass(pipeline: farPipeline!, source: image, target: background!, levels: [], params: parameters))
        } else { background = nil }
        try draw(Pass(pipeline: opticsPipeline, source: image, target: focused!, levels: [],
                      params: parameters, secondary: background ?? image))
        return focused!
    }

    private func bloom(_ image: any MTLTexture, draw: (Pass) throws -> Void) throws {
        if highlights == nil { highlights = try compile("highlights", .rg11b10Float) }
        if scatter == nil { scatter = try compile("scatter", .rg11b10Float) }
        // Cap the first level at 2048 on the long axis (~22 MiB for the entire pyramid).
        // Larger captures integrate a wider footprint rather than skipping bright pixels.
        let scale = max(2, (max(image.width, image.height) + 2047) / 2048)
        var width = (image.width + scale - 1) / scale, height = (image.height + scale - 1) / scale
        if levels.first?.width != width || levels.first?.height != height {
            var pyramid = [any MTLTexture]()
            for _ in 0...4 {
                pyramid.append(try metalTarget(.rg11b10Float, width: width, height: height,
                                                device: image.device, usage: .shaderRead))
                if width == 1 && height == 1 { break }
                width = (width + 1) / 2
                height = (height + 1) / 2
            }
            levels = pyramid
        }
        var source = image
        for (index, target) in levels.enumerated() {
            let params = index == 0 ? V4(Float(target.width), Float(target.height), 0, 0) : nil
            try draw(Pass(pipeline: index == 0 ? highlights! : scatter!, source: source,
                          target: target, levels: [], params: params))
            source = target
        }
    }

    /// The same color buffer can carry the opaque image into the water pass
    /// and then the resolved water into a nearer pane. Each copy has its own
    /// render pass, so a fragment never samples the target it's writing.
    func transmissionInput(_ image: any MTLTexture, draw: (Pass) throws -> Void) throws -> any MTLTexture {
        if copyPipeline == nil { copyPipeline = try compile("copyBackdrop", .rgba16Float) }
        if backdrop?.width != image.width || backdrop?.height != image.height {
            backdrop = try metalTarget(.rgba16Float, width: image.width, height: image.height,
                                       device: image.device, usage: .shaderRead)
        }
        try draw(Pass(pipeline: copyPipeline!, source: image, target: backdrop!, levels: [], params: nil))
        return backdrop!
    }

    /// Freeze the solid depth once for both sides of a window. Depth remains
    /// attached for hardware testing while the foam samples this copy.
    func contactDepth(_ depth: any MTLTexture, frame: MetalFrame,
                      draw: (Pass) throws -> Void) throws -> (any MTLTexture)? {
        guard !frame.oceans.isEmpty, !frame.whitewater.isEmpty else {
            contactGuide = nil
            return nil
        }
        if depthCopy == nil { depthCopy = try compile("copyContactDepth", .r32Float) }
        if contactGuide?.width != depth.width || contactGuide?.height != depth.height {
            contactGuide = try metalTarget(.r32Float, width:depth.width, height:depth.height,
                                           device:depth.device, usage:.shaderRead)
        }
        try draw(Pass(pipeline:depthCopy!,source:depth,target:contactGuide!,levels:[],params:nil))
        return contactGuide
    }

    func refraction(_ image: any MTLTexture, frame: MetalFrame, draw: (Pass) throws -> Void) throws
        -> (background: any MTLTexture, exit: (any MTLTexture)?)? {
        guard !frame.liquids.isEmpty else {
            if !frame.hasTransmission { backdrop = nil }
            exitDepth = nil
            return nil
        }
        let background = try transmissionInput(image, draw: draw)
        if frame.closedLiquids.isEmpty {
            exitDepth = nil
            return (background, nil)
        }
        if exitDepth?.width != image.width || exitDepth?.height != image.height {
            exitDepth = try metalTarget(.r16Float, width: image.width, height: image.height,
                                        device: image.device, usage: .shaderRead)
        }
        return (background, exitDepth)
    }

    private func composite(_ format: MTLPixelFormat) throws -> any MTLRenderPipelineState {
        if let pipeline = composites[format] { return pipeline }
        let pipeline = try compile("composite", format)
        composites[format] = pipeline
        return pipeline
    }

    private func compositeTransformed(_ format: MTLPixelFormat) throws -> any MTLRenderPipelineState {
        if let pipeline = compositesTransformed[format] { return pipeline }
        let pipeline = try compile("compositeTransformed", format)
        compositesTransformed[format] = pipeline
        return pipeline
    }

    private func displayPipeline(_ format: MTLPixelFormat, transform: DisplayTransform) throws -> any MTLRenderPipelineState {
        if transform != .filmic {
            if let pipeline = displaysTransformed[format] { return pipeline }
            let pipeline = try compile("displayTransformed", format)
            displaysTransformed[format] = pipeline
            return pipeline
        }
        if let pipeline = displays[format] { return pipeline }
        let pipeline = try compile("display", format)
        displays[format] = pipeline
        return pipeline
    }

    func present(_ image: any MTLTexture, to target: any MTLTexture, enabled: Bool,
                 exposure: Float, headroom: Float,
                 transform: DisplayTransform = .filmic,
                 grade: CompositeStack? = nil,
                 depth: MetalCompositeDepth? = nil,
                 objectID: (any MTLTexture)? = nil, maskGrid: Int = 1,
                 passes: [RenderPass: any MTLTexture] = [:],
                 frameIndex: Int = 0,
                 assetRoot: URL? = nil,
                 draw: (Pass) throws -> Void,
                 drawComposite: ((MetalComposite.Pass) throws -> Void)? = nil) throws {
        readback = nil
        let format = target.pixelFormat
        guard let activeGrade = grade, activeGrade.hasActiveLiveGrade else {
            compositeEngine = nil
            bloomLinear = nil
            let pipeline: any MTLRenderPipelineState
            if enabled {
                try bloom(image, draw: draw)
                pipeline = transform != .filmic ? try compositeTransformed(format) : try composite(format)
            } else {
                levels.removeAll()
                pipeline = try displayPipeline(format, transform: transform)
            }
            let params = V4(Float(image.width) / Float(target.width), Float(image.height) / Float(target.height),
                            exp2f(exposure), headroom)
            try draw(Pass(pipeline: pipeline, source: image, target: target, levels: levels,
                          params: params, mode: transform.gpuMode))
            return
        }
        var input = image
        if enabled {
            try bloom(image, draw: draw)
            if bloomLinear?.width != image.width || bloomLinear?.height != image.height {
                bloomLinear = try metalTarget(.rgba16Float, width: image.width, height: image.height,
                                              device: image.device, usage: .shaderRead)
            }
            let params = V4(1, 0, 1, -1)
            try draw(Pass(pipeline: try composite(.rgba16Float), source: image, target: bloomLinear!,
                          levels: levels, params: params))
            input = bloomLinear!
        } else {
            levels.removeAll()
            bloomLinear = nil
        }
        if let drawComposite, let makeComposite {
            if compositeEngine == nil { compositeEngine = try makeComposite() }
            input = try compositeEngine!.apply(activeGrade, to: input, depth: depth, objectID: objectID, maskGrid: maskGrid,
                                               frameIndex: frameIndex, assetRoot: assetRoot, passes: passes, draw: drawComposite)
        } else if activeGrade.graph != nil {
            throw MetalFailure("Metal graph encoder unavailable")
        }
        let pipeline = try displayPipeline(format, transform: transform)
        let params = V4(Float(input.width) / Float(target.width), Float(input.height) / Float(target.height),
                        exp2f(exposure), headroom)
        try draw(Pass(pipeline: pipeline, source: input, target: target, levels: [],
                      params: params, mode: transform.gpuMode))
    }

    func capture(_ image: any MTLTexture, to output: MetalReadback, draw: (Pass) throws -> Void,
                 copy: (any MTLTexture, Int, MetalReadback.Band) throws -> Void) throws {
        if output.filtered { try bloom(image, draw: draw) } else { levels.removeAll() }
        for band in output.bands {
            if let target = band.target {
                // Negative headroom requests a linear, unexposed result. Y locates the band in the image.
                let params = V4(1, Float(band.y), 1, -1)
                try draw(Pass(pipeline: try composite(target.pixelFormat), source: image, target: target,
                              levels: levels, params: params))
                if target.buffer == nil { try copy(target, 0, band) }
            } else {
                try copy(image, band.y, band)
            }
        }
    }
}
#endif
