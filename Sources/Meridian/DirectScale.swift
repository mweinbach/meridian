#if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
import MetalFX
import MetalKit

/// Cache the scaler and its private HDR output together; both dimensions are
/// part of the scaler's compiled configuration, including rounded input sizes.
@available(macOS 27.0, iOS 27.0, *)
struct DirectScale {
    let scaler: any MTL4FXSpatialScaler
    let output: any MTLTexture

    func matches(_ settings: RenderSettings) -> Bool {
        scaler.inputWidth == settings.renderWidth && scaler.inputHeight == settings.renderHeight
            && output.width == settings.width && output.height == settings.height
    }

    init(_ settings: RenderSettings, compiler: any MTL4Compiler) throws {
        let device = compiler.device
        guard MTLFXSpatialScalerDescriptor.supportsMetal4FX(device) else {
            throw MetalFailure("Metal 4 FX spatial upscaling is not supported by \(device.name)")
        }
        let descriptor = MTLFXSpatialScalerDescriptor()
        descriptor.inputWidth = settings.renderWidth
        descriptor.inputHeight = settings.renderHeight
        descriptor.outputWidth = settings.width
        descriptor.outputHeight = settings.height
        descriptor.colorTextureFormat = .rgba16Float
        descriptor.outputTextureFormat = .rgba16Float
        descriptor.colorProcessingMode = .hdr
        guard let scaler = descriptor.makeSpatialScaler(device: device, compiler: compiler) else {
            throw MetalFailure("Cannot create Metal 4 FX spatial scaler for \(settings.renderWidth)×\(settings.renderHeight) → \(settings.width)×\(settings.height)")
        }
        self.scaler = scaler
        let texture = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: settings.width, height: settings.height, mipmapped: false
        )
        texture.storageMode = .private
        texture.usage = scaler.outputTextureUsage.union(.shaderRead)
        guard let output = device.makeTexture(descriptor: texture) else {
            throw MetalFailure("Cannot allocate \(settings.width)×\(settings.height) MetalFX output")
        }
        self.output = output
        scaler.inputContentWidth = settings.renderWidth
        scaler.inputContentHeight = settings.renderHeight
        scaler.outputTexture = output
    }

    func encode(_ input: any MTLTexture, into frame: DirectFrame) {
        frame.use(output)
        frame.scaler = scaler
        scaler.colorTexture = input
        scaler.encode(commandBuffer: frame.command)
    }
}
#endif
