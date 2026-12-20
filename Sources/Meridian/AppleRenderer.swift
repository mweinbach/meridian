#if canImport(MetalKit)
import MetalKit
import QuartzCore

/// Acquire the window's drawable as late as possible. An offscreen target
/// uses the same display pass, with SDR headroom and no compositor.
@MainActor enum MetalPresentation {
    typealias Surface = (texture: any MTLTexture, drawable: (any CAMetalDrawable)?)
    case view(MTKView, edr: Bool)
    case offscreen(any MTLTexture)

    func headroom(device: any MTLDevice) throws -> Float {
        guard case let .view(view, edr) = self else { return 0 }
        return try configureMetalView(view, device: device, edr: edr)
    }

    func acquire() -> Surface? {
        switch self {
        case .view(let view, _):
            guard let drawable = view.currentDrawable else { return nil }
            return (drawable.texture, drawable)
        case .offscreen(let texture): return (texture, nil)
        }
    }
}

typealias MetalCompletion = () throws -> Void

/// Selects a renderer once, before any resources are allocated. Explicit requirements
/// such as MetalFX are errors on unsupported systems rather than silent substitutions.
@MainActor public final class AppleRenderer {
    public enum Backend: String, Sendable { case automatic, metal4, classic }
    public enum Failure: Error { case requiresMetal41, requiresMetal4FX, upscalingRequiresReducedScale }

    public let device: any MTLDevice
    public let name: String
    public let metalFX: Bool
    private let presentFrame: (RenderScene, RenderSettings, MetalPresentation, DisplayTransform, CompositeStack?, Int, URL?) throws -> MetalCompletion?
    private let captureFrame: (RenderScene, RenderSettings) throws -> HDRFrame
    private let readCompositeError: () -> String?
    /// Most recent live composite LUT load/validation error, or `nil`.
    public var lastCompositeError: String? { readCompositeError() }
    private let readResidency: () -> TextureResidency
    public var textureResidency: TextureResidency { readResidency() }
    private let readLiveUpload: () -> Int
    /// Bytes of live meshes copied to the GPU for the last frame: the
    /// pages that changed since its submission slot last drew them.
    public var liveUploadBytes: Int { readLiveUpload() }
    private let readGPUDuration: () -> Double?
    /// Hardware GPU duration of the last completed submission, in seconds, if reported.
    public var lastGPUDuration: Double? { readGPUDuration() }
    private let installHandler: ((@Sendable (CFTimeInterval) -> Void)?) -> Void
    public var onPresented: (@Sendable (CFTimeInterval) -> Void)? {
        didSet { installHandler(onPresented) }
    }

    public init(backend: Backend = .automatic, metalFX: Bool = false) throws {
        self.metalFX = metalFX
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), backend != .classic, DirectMetalRenderer.isSupported {
            if metalFX && !DirectMetalRenderer.supportsMetalFX { throw Failure.requiresMetal4FX }
            let direct = try DirectMetalRenderer()
            name = metalFX ? "Metal 4.1 + MetalFX" : "Metal 4.1"
            device = direct.device
            installHandler = { direct.onPresented = $0 }
            presentFrame = { try direct.submit($0, settings: $1, to: $2, metalFX: metalFX,
                                               transform: $3, grade: $4, frameIndex: $5, assetRoot: $6) }
            captureFrame = { try direct.render($0, settings: $1, metalFX: metalFX) }
            readCompositeError = { direct.lastCompositeError }
            readResidency = { direct.textureResidency }
            readLiveUpload = { direct.liveUploadBytes }
            readGPUDuration = { direct.lastGPUDuration }
            return
        }
        #endif
        guard backend != .metal4 else { throw Failure.requiresMetal41 }
        guard !metalFX else { throw Failure.requiresMetal4FX }
        let classic = try MetalRenderer()
        name = "Metal"
        device = classic.device
        installHandler = { classic.onPresented = $0 }
        presentFrame = { try classic.submit($0, settings: $1, to: $2,
                                            transform: $3, grade: $4, frameIndex: $5, assetRoot: $6) }
        captureFrame = { try classic.render($0, settings: $1) }
        readCompositeError = { classic.lastCompositeError }
        readResidency = { classic.textureResidency }
        readLiveUpload = { classic.liveUploadBytes }
        readGPUDuration = { classic.lastGPUDuration }
    }

    public func present(_ scene: RenderScene, settings: RenderSettings, in view: MTKView, edr: Bool,
                        transform: DisplayTransform = .filmic, grade: CompositeStack? = nil,
                        frameIndex: Int = 0, assetRoot: URL? = nil) throws {
        _ = try submit(scene, settings: settings, to: .view(view, edr: edr),
                       transform: transform, grade: grade, frameIndex: frameIndex, assetRoot: assetRoot)
    }

    func submit(_ scene: RenderScene, settings: RenderSettings, to output: MetalPresentation,
                transform: DisplayTransform = .filmic, grade: CompositeStack? = nil,
                frameIndex: Int = 0, assetRoot: URL? = nil) throws -> MetalCompletion? {
        guard !metalFX || settings.scale < 1 else { throw Failure.upscalingRequiresReducedScale }
        return try presentFrame(scene, settings, output, transform, grade, frameIndex, assetRoot)
    }

    public func render(_ scene: RenderScene, settings: RenderSettings) throws -> HDRFrame {
        guard !metalFX || settings.scale < 1 else { throw Failure.upscalingRequiresReducedScale }
        return try captureFrame(scene, settings)
    }
}
#endif
