import Foundation

/// A viewport allocation decision. Offline output always keeps the requested size.
public struct CompositeGraphPreview: Sendable {
    public enum Backend: Equatable, Sendable {
        case metal
        case cpu(reason: String)
    }

    public let backend: Backend
    public let settings: RenderSettings
    public let bytesPerPixel: Int

    /// Budget the actual render grid, including supersampling. The drawable keeps its
    /// original size and the presentation pass scales the result to fit it.
    public init(stack: CompositeStack, settings: RenderSettings, metalAvailable: Bool,
                floatFiltering: Bool = true, budgetBytes: Int = 192 * 1024 * 1024, views: Int = 1) throws {
        try stack.validate()
        let nodes = stack.graph?.activeNodes ?? []
        let plan = CompositeGraphLifetime(nodes)
        let layers = stack.liveLayers(nodes)
        let masks = stack.liveMasks(nodes)
        let passes = stack.requiredPasses
        // HDR beauty, bloom/resolve, live branches and layer scratch. PassTracer
        // stores SIMD3 at a 16-byte stride and the GPU retains the upload.
        var bytes = 8 * (3 + plan.peakImages)
        if passes.contains(.depth) { bytes += 8 }
        if nodes.contains(where: { $0.pass == .depth }) { bytes += 8 }
        if passes.contains(.object) { bytes += 9 * 8 }
        bytes += passes.subtracting([.object, .depth]).count * 32
        if !masks.isEmpty { bytes += 8 }
        if nodes.contains(where: { $0.kind == .blur }) { bytes += 24 }
        bytes += Set(nodes.compactMap(\.path)).count * 16
        var glare = false, lens = false
        for layer in layers {
            switch layer.kind {
            case .glare: glare = true
            case .lens: lens = true
            default: break
            }
        }
        if glare { bytes += 8 * 10 }
        if lens { bytes += 8 * 2 }
        if !metalAvailable {
            backend = .cpu(reason: "Metal graph evaluation unavailable")
        } else if (stack.workingSpace ?? .rec709) != .rec709 || nodes.contains(where: { $0.inputColor != nil || $0.ocio != nil }) {
            backend = .cpu(reason: "Color-managed graph inputs use the CPU compositor")
        } else if stack.graph?.requiresCPUFootage == true {
            backend = .cpu(reason: "Plate tracking, roto and key nodes use the CPU compositor")
        } else if !floatFiltering, let node = nodes.first(where: { $0.kind == .image || $0.kind == .pass }) {
            backend = .cpu(reason: "graph.\(node.id) requires full-precision texture filtering")
        } else {
            backend = .metal
        }
        if case .cpu = backend {
            bytes = max(bytes, 16 * (plan.peakImages + 5))
        }
        bytesPerPixel = bytes
        let pixels = max(1, budgetBytes / max(1, views) / bytes)
        let width = settings.renderWidth, height = settings.renderHeight
        let limit = backend == .metal ? 8192 : 1024
        let scale = min(1, sqrt(Double(pixels) / Double(width * height)),
                        Double(limit) / Double(max(width, height)))
        if scale == 1 && max(settings.width, settings.height) <= limit {
            self.settings = settings
        } else {
            let w = min(pixels, max(1, Int(Double(width) * scale)))
            let h = min(pixels / w, max(1, Int(Double(height) * scale)))
            // Preserve a reduced scale for renderers using MetalFX. Those backends
            // require the render grid to remain smaller than the output surface.
            let reduced = min(1, settings.scale)
            self.settings = try RenderSettings(width: min(limit, Int(Float(w) / reduced)),
                                               height: min(limit, Int(Float(h) / reduced)),
                                               scale: reduced, exposure: settings.exposure)
        }
    }

    /// Portable presentation (including non-Apple hosts) and final HDR captures.
    /// The renderer supplies one beauty. No intermediate image crosses back from Metal.
    public static func portableFrame(stack: CompositeStack, beauty: HDRFrame, scene: RenderScene, settings: RenderSettings,
                                     frameIndex: Int, assetRoot: URL) throws -> HDRFrame {
        try stack.validate()
        let data = stack.requiredPasses
        let passes = data.isEmpty ? nil : PassTracer().render(scene, previous: nil, width: settings.width,
                                                              height: settings.height, passes: data,
                                                              policy: stack.passPolicy ?? .surface, samples: stack.passSamples)
        return try Compositor.apply(stack, to: beauty.resampled(to: settings), passes: passes,
                                    frameIndex: frameIndex, assetRoot: assetRoot)
    }
}

/// Count edges, including repeated sockets. Bypasses can alias an input, so the
/// encoder checks texture identity against *all* live outputs before recycling.
struct CompositeGraphLifetime {
    private var uses = [String: Int]()
    private(set) var peakImages = 0

    init(_ order: [CompositeNode]) {
        for node in order {
            for id in node.liveInputs { uses[id, default: 0] += 1 }
        }
        var live = uses, count = 0
        for node in order {
            count += 1
            peakImages = max(peakImages, count + (node.kind == .stack ? 1 : 0))
            for id in node.liveInputs {
                live[id]! -= 1
                if live[id] == 0 { count -= 1 }
            }
        }
    }

    mutating func consume(_ id: String) -> Bool {
        uses[id]! -= 1
        return uses[id] == 0
    }
}

extension CompositeStack {
    func liveLayers(_ nodes: [CompositeNode]) -> [CompositeLayer] {
        let includeStack = graph == nil || nodes.contains { $0.kind == .stack }
        return ((includeStack ? layers : []) + nodes.compactMap(\.layer))
            .filter { $0.isEnabled && $0.effectiveOpacity > 0 }
    }

    func liveMasks(_ nodes: [CompositeNode]) -> [CompositeMask] {
        liveLayers(nodes).compactMap(\.mask) + nodes.compactMap(\.mask)
    }
}
