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
    let passes: [RenderPass: any MTLTexture]
}

extension CompositeStack {
    /// Auxiliary sockets and opt-in lens/transmission guides share one trace
    /// and one upload per channel. Native depth and object-only graphs stay on GPU.
    func referenceGuides(_ scene: RenderScene, width: Int, height: Int, device: any MTLDevice) throws -> MetalMaskGuides? {
        guard hasActiveLiveGrade, isValid else { return nil }
        let needed = requiredPasses
        let extra = needed.subtracting([.object, .depth])
        guard !needed.isEmpty, !extra.isEmpty || passPolicy == .visible || passSamples != nil else { return nil }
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
        // Trace all requested auxiliary inputs together at the beauty resolution.
        // Keep scalar and vector channel expansion identical to the portable evaluator.
        var passes = [RenderPass: any MTLTexture]()
        for pass in extra {
            guard let pixels = data.compositePixels(pass) else {
                throw CompositeError("Missing \(pass.rawValue) graph input")
            }
            passes[pass] = try metalGraphUpload(pixels, width: width, height: height, device: device)
        }
        return MetalMaskGuides(objects: objects, depth: depth, passes: passes)
    }
}
#endif
