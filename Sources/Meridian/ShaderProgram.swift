import Foundation

/// Bound once per draw, evaluated at the interpolated UV and view angle on
/// every hit. Device backends consume the very same register program.
public struct ShaderProgram: Sendable, Equatable {
    private static let operations = ShaderGraph.Kind.allCases
    let graph: ShaderGraph
    let code: [V4]
    let sources: [Texture2D]
    // Never submit the CPU-only tail or its images to a device.
    @_spi(MeridianShaders) public let words: [V4]
    @_spi(MeridianShaders) public let images: [Texture2D]

    var hasLiveSurface: Bool { words[0].x > 0 }

    init?(_ graph: ShaderGraph, textures: [String: Texture2D], overrideRoughness: Bool, overrideMetallic: Bool) {
        var code = graph.code
        if overrideRoughness { code[0].z = 0 }
        if overrideMetallic { code[0].w = 0 }
        guard code[0].y + code[0].z + code[0].w > 0 || graph.layers != .init() else { return nil }
        let bound = graph.textureKeys.compactMap { textures[$0] }
        guard bound.count == graph.textureKeys.count else { return nil }
        self.graph = graph
        self.code = code
        sources = bound
        if graph.liveCount == 0 || code[0].y + code[0].z + code[0].w == 0 {
            words = [.zero]
            images = []
        } else if graph.liveCount == Int(code[0].x) && bound.count <= ShaderGraph.maxTextures {
            words = code
            images = bound
        } else {
            var prefix = Array(code.prefix(1 + 2 * graph.liveCount))
            prefix[0].x = Float(graph.liveCount)
            words = prefix
            images = Array(bound.prefix(graph.liveImages))
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.code == rhs.code && lhs.graph.layers == rhs.graph.layers && lhs.graph.bakeSize == rhs.graph.bakeSize
            && lhs.sources.elementsEqual(rhs.sources, by: { $0 === $1 })
    }

    public struct Sample: Sendable {
        public var tint = V3(repeating: 1)
        public var roughness, metallic: Float
        public var normal = V3(0, 0, 1)
        public var bump: Float = 0
        public var emission = V3.zero
        public var opacity: Float = 1, transmission: Float = 0, displacement: Float = 0
    }

    /// Explicit base level for graph image nodes, including secondary rays.
    /// All graph math is in linear space. Inputs have been range checked and
    /// sorted by the compiler, so no dictionary lookups occur in the hot loop.
    public func sample(uv: V2, facing: Float, roughness: Float, metallic: Float) -> Sample {
        evaluate(code, uv: uv, facing: facing, roughness: roughness, metallic: metallic, layers: graph.layers)
    }

    func liveSample(uv: V2, facing: Float, roughness: Float, metallic: Float) -> Sample {
        evaluate(words, uv: uv, facing: facing, roughness: roughness, metallic: metallic, layers: .init())
    }

    private func evaluate(_ words: [V4], uv: V2, facing: Float, roughness: Float, metallic: Float,
                          layers: ShaderGraph.Layers) -> Sample {
        let count = Int(words[0].x)
        guard count > 0 else { return Sample(roughness: roughness, metallic: metallic) }
        return withUnsafeTemporaryAllocation(of: V3.self, capacity: count + 1) { r in
            r[0] = .zero
            let header = words[0]
            for i in 1...Int(header.x) {
                let op = words[i * 2 - 1], p = words[i * 2]
                let a = r[Int(op.y)], b = r[Int(op.z)], c = r[Int(op.w)]
                let q = op.y == 0 ? uv : V2(a.x, a.y)
                let result: V3
                switch Self.operations[Int(op.x)] {
                case .uv: result = V3(uv, 0)
                case .mapping: result = V3(q * V2(p.x, p.y) + V2(p.z, p.w), 0)
                case .u: result = V3(repeating: q.x)
                case .v: result = V3(repeating: q.y)
                case .facing: result = V3(repeating: saturate(abs(facing)))
                case .scalar: result = V3(repeating: p.x)
                case .color: result = V3(p.x, p.y, p.z)
                case .image, .normalImage:
                    let rgb = sources[Int(p.x)].sample(q, lod: 0)
                    result = V3(rgb.x, rgb.y, rgb.z)
                case .checker:
                    let cell = floorf(q.x * p.x) + floorf(q.y * p.x)
                    result = V3(repeating: cell - 2 * floorf(cell * 0.5))
                case .wave: result = V3(repeating: 0.5 + 0.5 * sinf(2 * .pi * q.x * p.x))
                case .add: result = a + b
                case .subtract: result = a - b
                case .divide: result = abs(b.x) < 1e-6 ? .zero : a / b.x
                case .minimum: result = V3(repeating: min(a.x, b.x))
                case .maximum: result = V3(repeating: max(a.x, b.x))
                case .power:
                    result = V3(repeating: a.x > 0 ? powf(a.x, min(16, max(-16, b.x))) : 0)
                case .clamp: result = V3(repeating: saturate(a.x))
                case .smoothstep:
                    let t: Float = b.x == a.x ? (c.x < a.x ? 0 : 1) : saturate((c.x - a.x) / (b.x - a.x))
                    result = V3(repeating: t * t * (3 - 2 * t))
                case .combineUV: result = V3(a.x, b.x, 0)
                case .rotate:
                    let angle = 2 * Float.pi * b.x, x = q.x - 0.5, y = q.y - 0.5
                    result = V3(0.5 + x * cosf(angle) - y * sinf(angle), 0.5 + x * sinf(angle) + y * cosf(angle), 0)
                case .rgb: result = V3(a.x, b.x, c.x)
                case .normalMap: result = op.y == 0 ? V3(0.5, 0.5, 1) : a
                case .noise: result = V3(repeating: Self.noise(q * p.x))
                case .multiply, .tint, .scaleColor: result = a * b
                case .invert: result = V3(repeating: 1) - a
                case .luminance: result = V3(repeating: dot(a, V3(0.2126, 0.7152, 0.0722)))
                case .mix, .blend: result = mix(a, b, saturate(c.x))
                }
                // Keep long scalar chains bounded even in half-float displays.
                r[i] = V3(min(65504, max(-65504, result.x)), min(65504, max(-65504, result.y)),
                          min(65504, max(-65504, result.z)))
            }
            var result = Sample(roughness: roughness, metallic: metallic)
            if header.y != 0 {
                let t = r[Int(header.y)]
                result.tint = V3(saturate(t.x), saturate(t.y), saturate(t.z))
            }
            if header.z != 0 { result.roughness = saturate(r[Int(header.z)].x) }
            if header.w != 0 { result.metallic = saturate(r[Int(header.w)].x) }
            if layers == .init() { return result }
            if layers.normal != 0 {
                let n = r[layers.normal] * 2 - V3(repeating: 1)
                result.normal = normalized(V3(n.x, n.y, max(0.0001, n.z)))
            }
            result.bump = r[layers.bump].x
            let glow = r[layers.emission]
            result.emission = V3(max(0, glow.x), max(0, glow.y), max(0, glow.z))
            if layers.opacity != 0 { result.opacity = saturate(r[layers.opacity].x) }
            result.transmission = saturate(r[layers.transmission].x)
            result.displacement = min(1, max(-1, r[layers.displacement].x))
            return result
        }
    }

    // Periodic cubic value noise. Integer-valued hash arithmetic stays below
    // 2^24 for the same lattice values on Metal, highp GL and Swift.
    private static func noise(_ q: V2) -> Float {
        let x = floorf(q.x), y = floorf(q.y)
        func hash(_ u: Float, _ v: Float) -> Float {
            func wrap(_ a: Float) -> Float { a - 251 * floorf(a / 251) }
            let n = wrap(wrap(u) * 37 + wrap(v) * 113)
            return wrap((n * n + 31) * 157 + n) / 250
        }
        let f = q - V2(x, y)
        let t = f * f * (V2(repeating: 3) - 2 * f)
        let lo = hash(x, y), hi = hash(x, y + 1)
        let a = lo + (hash(x + 1, y) - lo) * t.x
        let b = hi + (hash(x + 1, y + 1) - hi) * t.x
        return a + (b - a) * t.y
    }
}

extension VisualMaterial {
    public func shader(textures: [String: Texture2D], entity: Entity? = nil) -> ShaderProgram? {
        guard let shaderGraph else { return nil }
        return ShaderProgram(shaderGraph, textures: textures,
                             overrideRoughness: entity?.overridesRoughness == true,
                             overrideMetallic: entity?.overridesMetallic == true)
    }
}

extension Material {
    @_spi(MeridianShaders) public func shaderImage(_ slot: Int) -> Texture2D? {
        guard let shader, shader.images.indices.contains(slot) else { return nil }
        return shader.images[slot]
    }
}
