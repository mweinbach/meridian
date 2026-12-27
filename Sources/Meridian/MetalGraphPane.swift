#if os(macOS) && canImport(MetalKit)
import MetalKit

extension AppleRenderer {
    /// The Quad View overlay stores SDR images. Read only its final display pass
    /// after the same submission used for live raster, including Metal 4.
    public func graphPane(_ scene: RenderScene, settings: RenderSettings, transform: DisplayTransform,
                          grade: CompositeStack, frameIndex: Int, assetRoot: URL?) throws -> [UInt8] {
        let w = settings.width, h = settings.height
        guard device.hasUnifiedMemory, w <= 8192, h <= 8192 else {
            throw MetalFailure("Quad View needs a shared Metal presentation texture")
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb,
                                                            width: w, height: h, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: desc) else {
            throw MetalFailure("Cannot allocate Quad View display surface")
        }
        guard let finish = try submit(scene, settings: settings, to: .offscreen(target),
                                      transform: transform, grade: grade, frameIndex: frameIndex, assetRoot: assetRoot)
        else { throw MetalFailure("No Quad View display surface") }
        try finish()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes {
            target.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        return bytes
    }
}
#endif
