import Foundation

/// Bound once per draw, evaluated at the interpolated UV and view angle on
/// every hit. Device backends consume the very same register program.
public struct ShaderProgram: Sendable, Equatable {
    private static let operations = ShaderGraph.Kind.allCases
    @_spi(MeridianShaders) public let words: [V4]
    @_spi(MeridianShaders) public let images: [Texture2D]

    init?(_ graph: ShaderGraph, textures: [String: Texture2D], overrideRoughness: Bool, overrideMetallic: Bool) {
        var code = graph.code
        if overrideRoughness { code[0].z = 0 }
        if overrideMetallic { code[0].w = 0 }
        guard code[0].y + code[0].z + code[0].w > 0 else { return nil }
        let bound = graph.textureKeys.compactMap { textures[$0] }
        guard bound.count == graph.textureKeys.count else { return nil }
        words = code
        images = bound
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.words == rhs.words && lhs.images.elementsEqual(rhs.images, by: { $0 === $1 })
    }

    public struct Sample: Sendable {
        public var tint = V3(repeating: 1)
        public var roughness, metallic: Float
    }

    /// Explicit base level for graph image nodes, including secondary rays.
    /// All graph math is in linear space. Inputs have been range checked and
    /// sorted by the compiler, so no dictionary lookups occur in the hot loop.
    public func sample(uv: V2, facing: Float, roughness: Float, metallic: Float) -> Sample {
        withUnsafeTemporaryAllocation(of: V3.self, capacity: ShaderGraph.maxNodes + 1) { r in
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
                case .image:
                    let rgb = images[Int(p.x)].sample(q, lod: 0)
                    result = V3(rgb.x, rgb.y, rgb.z)
                case .checker:
                    let cell = floorf(q.x * p.x) + floorf(q.y * p.x)
                    result = V3(repeating: cell - 2 * floorf(cell * 0.5))
                case .wave: result = V3(repeating: 0.5 + 0.5 * sinf(2 * .pi * q.x * p.x))
                case .add: result = a + b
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
            return result
        }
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
