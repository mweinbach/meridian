#if canImport(MetalKit)
import Foundation
import MetalKit

/// One serial encoder owns the pool. Targets become writable immediately after
/// their last read is encoded. Command buffers retain the actual resources.
final class MetalGraphTargets {
    private var textures = [any MTLTexture]()
    private var used = Set<ObjectIdentifier>()
    private var plates = [URL: (modified: Date?, bytes: Int, texture: any MTLTexture)]()
    private var usedPlates = Set<URL>()
    var images = [String: any MTLTexture]()
    private(set) var encoding = false
    var count: Int { textures.count + plates.count }

    func begin(_ beauty: any MTLTexture) {
        encoding = true
        if let first = textures.first, first.width != beauty.width || first.height != beauty.height {
            textures.removeAll()
        }
    }

    func end() {
        images.removeAll(keepingCapacity: true)
        textures.removeAll { !used.contains(ObjectIdentifier($0)) }
        plates = plates.filter { usedPlates.contains($0.key) }
        used.removeAll(keepingCapacity: true)
        usedPlates.removeAll(keepingCapacity: true)
        encoding = false
    }

    func clear() {
        textures.removeAll()
        plates.removeAll()
    }

    func target(like source: any MTLTexture, avoiding current: (any MTLTexture)? = nil,
                format: MTLPixelFormat = .rgba16Float) throws -> any MTLTexture {
        // A disabled layer or a zero-radius blur may alias a still-live branch.
        if let free = textures.first(where: { candidate in
            candidate.pixelFormat == format && candidate !== current && !images.values.contains(where: { $0 === candidate })
        }) {
            used.insert(ObjectIdentifier(free))
            return free
        }
        let result = try metalTarget(format, width: source.width, height: source.height,
                                     device: source.device, usage: .shaderRead)
        textures.append(result)
        used.insert(ObjectIdentifier(result))
        return result
    }

    func plate(_ path: String, root: URL, like beauty: any MTLTexture) throws -> any MTLTexture {
        let url = try SceneAsset.resolve(path, root: root)
        let info = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        usedPlates.insert(url)
        if let old = plates[url], old.modified == info.contentModificationDate, old.bytes == info.fileSize,
           old.texture.width == beauty.width, old.texture.height == beauty.height { return old.texture }
        let output = try RenderSettings(width: beauty.width, height: beauty.height)
        let frame = try Compositor.loadImage(path, root: root).resampled(to: output)
        let texture = try metalGraphUpload(frame.pixels, width: frame.width, height: frame.height, device: beauty.device)
        plates[url] = (info.contentModificationDate, info.fileSize ?? 0, texture)
        return texture
    }
}

/// Image assets and auxiliary channels are inputs, never readbacks. Retain full
/// precision for signed positions, normals and the depth background sentinel.
func metalGraphUpload(_ pixels: [V3], width: Int, height: Int, device: any MTLDevice) throws -> any MTLTexture {
    guard pixels.count == width * height else { throw CompositeError("Graph input has the wrong dimensions") }
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: width, height: height,
                                                        mipmapped: false)
    desc.usage = .shaderRead
    #if os(macOS)
    desc.storageMode = device.hasUnifiedMemory ? .shared : .managed
    #else
    desc.storageMode = .shared
    #endif
    guard let texture = device.makeTexture(descriptor: desc) else { throw MetalFailure("Cannot allocate graph input") }
    // V3 has SIMD4 stride. Like HDR readback, the fourth lane is unused.
    pixels.withUnsafeBytes {
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: $0.baseAddress!, bytesPerRow: width * MemoryLayout<V3>.stride)
    }
    return texture
}

extension MetalComposite {
    func encodeGraph(_ graph: CompositeGraph, order: [CompositeNode], stack: CompositeStack,
                     beauty: any MTLTexture, depth: (any MTLTexture)?, passes: [RenderPass: any MTLTexture],
                     assetRoot: URL?, grade: (CompositeStack, any MTLTexture) throws -> any MTLTexture,
                     matte: (CompositeMask?) throws -> (any MTLTexture)?,
                     blur: (any MTLTexture, Float, any MTLTexture) throws -> Void,
                     draw: (Pass) throws -> Void) throws -> any MTLTexture {
        let pool = graphTargets
        pool.begin(beauty)
        defer { pool.end() }
        var lifetime = CompositeGraphLifetime(order)
        func fragment(_ name: String, _ sources: [any MTLTexture], _ u: Uniforms = Uniforms(),
                      format: MTLPixelFormat = .rgba16Float) throws -> any MTLTexture {
            let dst = try pool.target(like: beauty, format: format)
            let inputs = sources.enumerated().map { (texture: $0.element, index: $0.offset) }
            try draw(Pass(pipeline: try pipeline(name, format: dst.pixelFormat),
                          target: dst, textures: inputs, uniforms: u))
            return dst
        }
        func render(_ node: CompositeNode) throws -> any MTLTexture {
            // The authored graph is validated before encoding, including disconnected drafts.
            switch node.kind {
            case .plate, .track, .roto, .key:
                throw CompositeError("graph.\(node.id) requires the CPU footage compositor")
            case .beauty: return beauty
            case .stack:
                var legacy = stack
                legacy.graph = nil
                return try grade(legacy, beauty)
            case .image:
                guard let assetRoot else { throw CompositeError("graph.\(node.id): image requires an asset root") }
                return try pool.plate(node.path!, root: assetRoot, like: beauty)
            case .pass:
                let pass = node.pass!
                let input = pass == .depth ? depth : passes[pass]
                guard let input, pass == .depth || (input.width == beauty.width && input.height == beauty.height) else {
                    throw CompositeError("graph.\(node.id) requires the \(pass.rawValue) pass at \(beauty.width)x\(beauty.height)")
                }
                // Preserve PassFrame.background (1e10) when depth feeds another node.
                if pass == .depth { return try fragment("compGraphGray", [input], format: .rgba32Float) }
                return input
            case .mask:
                return try fragment("compGraphGray", [matte(node.mask) ?? dummyFloat2D])
            case .layer:
                return try grade(CompositeStack(layers: [node.layer!]), pool.images[node.input!]!)
            case .transform:
                let radians = (node.angle ?? 0) * .pi / 180
                let scale = node.scale ?? 1
                var u = Uniforms()
                u.u0 = V4(node.x ?? 0, node.y ?? 0, cosf(radians) / scale, sinf(radians) / scale)
                return try fragment("compGraphTransform", [pool.images[node.input!]!], u)
            case .blur:
                let source = pool.images[node.input!]!
                let radius = node.radius ?? 4
                guard radius > 0 else { return source }
                let dst = try pool.target(like: beauty)
                try blur(source, radius, dst)
                return dst
            case .blend:
                let base = pool.images[node.input!]!
                guard node.opacity != 0 else { return base }
                let factor = node.factor.flatMap { pool.images[$0] }
                var u = Uniforms()
                u.u0.x = node.opacity ?? 1
                u.i0.x = (node.blend ?? .normal).gpuMode
                u.i0.y = factor == nil ? 0 : 1
                return try fragment("compGraphBlend", [base, pool.images[node.foreground!]!, factor ?? dummyFloat2D], u)
            }
        }
        for node in order {
            let result = try render(node)
            pool.images[node.id] = result
            for input in node.liveInputs where lifetime.consume(input) { pool.images[input] = nil }
        }
        return pool.images[graph.output]!
    }
}
#endif
