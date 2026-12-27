import Foundation

extension CompositeGraph {
    /// Called after validation. Evaluate shared branches once, dropping each
    /// intermediate HDR buffer as soon as its last consumer finishes.
    func evaluate(stack: CompositeStack, beauty: HDRFrame, passes: PassFrame?, frameIndex: Int,
                  threads: Int?, imageRoot: URL?, resolveLUT: (String) throws -> CubeLUT) throws -> HDRFrame {
        let width = beauty.width, height = beauty.height, count = beauty.pixels.count
        let order = activeNodes
        var remaining = [String: Int]()
        for node in order {
            for input in node.liveInputs { remaining[input, default: 0] += 1 }
        }
        var images = [String: HDRFrame]()
        func frame(_ pixels: [V3]) -> HDRFrame { HDRFrame(width: width, height: height, pixels: pixels) }
        func apply(_ grade: CompositeStack, _ source: HDRFrame) throws -> HDRFrame {
            try Compositor.apply(grade, to: source, passes: passes, frameIndex: frameIndex, threads: threads,
                                 resolveLUT: resolveLUT)
        }
        func render(_ node: CompositeNode) throws -> HDRFrame {
            // Validation guarantees the required sockets and parameters for each kind.
            switch node.kind {
            case .beauty: return beauty
            case .stack:
                var legacy = stack
                legacy.graph = nil
                return try apply(legacy, beauty)
            case .image:
                guard let imageRoot else { throw CompositeError("graph.\(node.id): image requires an asset root") }
                return try Compositor.loadImage(node.path!, root: imageRoot)
                    .resampled(to: RenderSettings(width: width, height: height))
            case .plate:
                guard let imageRoot else { throw CompositeError("graph.\(node.id): plate requires an asset root") }
                return try node.plate!.image(at: frameIndex, root: imageRoot)
                    .resampled(to: RenderSettings(width: width, height: height))
            case .track:
                return node.track!.warp(images[node.input!]!, at: frameIndex)
            case .roto:
                return frame(node.roto!.matte(width: width, height: height, frame: frameIndex, threads: threads))
            case .key:
                return node.key!.composite(background: images[node.input!], foreground: images[node.foreground!]!,
                                           mask: node.factor.flatMap { images[$0] })
            case .pass:
                guard let passes, passes.width == width, passes.height == height,
                      let pixels = passes.compositePixels(node.pass!), pixels.count == count else {
                    throw CompositeError("graph.\(node.id) requires the \(node.pass!.rawValue) pass at \(width)x\(height)")
                }
                return frame(pixels)
            case .mask:
                let needed = node.requiredPasses
                guard needed.isEmpty || (passes?.width == width && passes?.height == height &&
                    (!needed.contains(.depth) || passes?.depth.count == count) &&
                    (!needed.contains(.object) || passes?.matte.count == count * PassFrame.matteRanks)) else {
                    throw CompositeError("graph.\(node.id) requires \(needed.sorted().map(\.rawValue)) at \(width)x\(height)")
                }
                let weights = CompositeOps.buildMask(node.mask, width: width, height: height, passes: passes, threads: threads)
                return frame(weights?.map { V3(repeating: $0) } ?? Array(repeating: V3(repeating: 1), count: count))
            case .layer:
                return try apply(CompositeStack(layers: [node.layer!]), images[node.input!]!)
            case .transform:
                return node.transformed(images[node.input!]!)
            case .blur:
                let source = images[node.input!]!
                let radius = node.radius ?? 4
                guard radius > 0 else { return source }
                return frame(CompositeOps.blurRGBFast(source.pixels, width: width, height: height, radius: radius, threads: threads))
            case .blend:
                if node.opacity == 0 { return images[node.input!]! }
                let base = images[node.input!]!.pixels, over = images[node.foreground!]!.pixels
                let factor = node.factor.flatMap { images[$0]?.pixels }
                let opacity = node.opacity ?? 1, mode = node.blend ?? .normal
                return frame(base.indices.map { i in
                    let weight = factor.map { min(1, max(0, CompositeOps.luminance($0[i]))) } ?? 1
                    return CompositeOps.mixMasked(base: base[i], effect: over[i], mode: mode, weight: opacity * weight)
                })
            }
        }
        for node in order {
            images[node.id] = try render(node)
            for input in node.liveInputs {
                remaining[input]! -= 1
                if remaining[input] == 0 { images[input] = nil }
            }
        }
        return images[output]!
    }
}

extension Compositor {
    public static func loadImage(_ path: String, root: URL) throws -> HDRFrame {
        do {
            let url = try SceneAsset.resolve(path, root: root)
            let layers = try ImageLayers(exr: Data(contentsOf: url))
            return try layers.compositeBeauty()
        } catch {
            throw CompositeError("image.path \"\(path)\": \(error.localizedDescription)")
        }
    }
}

private extension PassFrame {
    func compositePixels(_ pass: RenderPass) -> [V3]? {
        func gray(_ values: [Float]) -> [V3] { values.map { V3(repeating: $0) } }
        switch pass {
        case .depth: return gray(depth)
        case .normal: return normal
        case .albedo: return albedo
        case .emission: return emission
        case .motion: return motion.map { V3($0.x, $0.y, 0) }
        case .object: return nil // Ranked ID/coverage pairs are consumed by mask nodes.
        case .position: return position
        case .uv: return uv.map { V3($0.x, $0.y, 0) }
        case .ao: return gray(ao)
        case .mist: return gray(mist)
        case .shadow: return gray(shadow)
        case .diffuse: return diffuse
        case .specular: return specular
        case .indirect: return indirect
        }
    }
}

private extension CompositeNode {
    /// Inverse-map around the frame center. Extend with black outside the source.
    func transformed(_ frame: HDRFrame) -> HDRFrame {
        let width = frame.width, height = frame.height
        let cx = Float(width - 1) * 0.5, cy = Float(height - 1) * 0.5
        let radians = (angle ?? 0) * .pi / 180
        let c = cosf(radians) / (scale ?? 1), s = sinf(radians) / (scale ?? 1)
        func read(_ u: Int, _ v: Int) -> V3 {
            guard u >= 0, v >= 0, u < width, v < height else { return .zero }
            return frame.pixels[v * width + u]
        }
        var pixels = [V3](repeating: .zero, count: frame.pixels.count)
        for row in 0..<height {
            let dy = Float(row) - cy - (y ?? 0)
            for col in 0..<width {
                let dx = Float(col) - cx - (x ?? 0)
                let u = c * dx + s * dy + cx, v = -s * dx + c * dy + cy
                let a = Int(floorf(u)), b = Int(floorf(v))
                let fx = u - Float(a), fy = v - Float(b)
                let top = read(a, b) * (1 - fx) + read(a + 1, b) * fx
                let bottom = read(a, b + 1) * (1 - fx) + read(a + 1, b + 1) * fx
                pixels[row * width + col] = top * (1 - fy) + bottom * fy
            }
        }
        return HDRFrame(width: width, height: height, pixels: pixels)
    }
}
