#if canImport(MetalKit)
import MetalKit

/// Match the default three-by-three matte grid at preview resolutions.
/// Bound scratch memory on large drawables (two 32-bit targets in raster mode).
func metalMaskGrid(_ width: Int, _ height: Int) -> Int {
    for n in [3, 2] where width * height * n * n <= 20_000_000 && max(width, height) * n <= 16_384 {
        return n
    }
    return 1
}

struct MetalMaskGuides {
    let objects: (any MTLTexture)?
    let depth: MetalCompositeDepth?
}

extension CompositeStack {
    /// The opt-in lens/transmission preview uses the same ranked samples as a
    /// single-shot export. No CPU trace or upload on the native grid path.
    func referenceGuides(_ scene: RenderScene, width: Int, height: Int, device: any MTLDevice) throws -> MetalMaskGuides? {
        guard hasActiveLiveGrade, isValid, passPolicy == .visible || passSamples != nil else { return nil }
        let needed = requiredPasses.intersection([.object, .depth])
        guard !needed.isEmpty else { return nil }
        let data = PassTracer().render(scene, previous: nil, width: width, height: height, passes: needed,
                                       policy: passPolicy ?? .surface, samples: passSamples)
        func upload<T>(_ values: [T], format: MTLPixelFormat, scale: Int) throws -> any MTLTexture {
            let w = width * scale, h = height * scale
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            desc.usage = .shaderRead
            #if os(macOS)
            desc.storageMode = device.hasUnifiedMemory ? .shared : .managed
            #else
            desc.storageMode = .shared
            #endif
            guard let texture = device.makeTexture(descriptor: desc) else {
                throw MetalFailure("Cannot allocate sampled composite guides")
            }
            values.withUnsafeBytes {
                texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                                withBytes: $0.baseAddress!, bytesPerRow: w * MemoryLayout<T>.stride)
            }
            return texture
        }
        // Four contiguous (ID bits, Float) ranks per pixel, two rows per scanline.
        let objects: (any MTLTexture)? = data.matte.isEmpty ? nil : try upload(data.matte, format: .rg32Uint, scale: 2)
        let depth: MetalCompositeDepth? = data.depth.isEmpty ? nil : .linear(try upload(data.depth, format: .r32Float, scale: 1))
        return MetalMaskGuides(objects: objects, depth: depth)
    }
}
#endif
