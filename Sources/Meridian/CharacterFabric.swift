import Foundation

/// Swatches share an atlas so the jacket, hardware and leather can all live
/// on the same skinned mesh. Each chart stays within the central 3/4 of a tile
/// to leave a gutter for mip filtering.
enum TravelerFabric: Int, CaseIterable {
    case shell, yoke, trousers, rubber
    case canvas, leather, webbing, brass
    case knit, scarf, fleece, binding
    case skin, hair, glass, quilt

    private var finish: (color: V3, roughness: Float, metal: Float) {
        switch self {
        case .shell:    (V3(0.032, 0.196, 0.215), 0.71, 0)
        case .yoke:     (V3(0.016, 0.067, 0.085), 0.62, 0)
        case .trousers: (V3(0.085, 0.092, 0.086), 0.83, 0)
        case .rubber:   (V3(0.014, 0.013, 0.012), 0.87, 0)
        case .canvas:   (V3(0.43, 0.205, 0.058), 0.8, 0)
        case .leather:  (V3(0.145, 0.052, 0.021), 0.54, 0)
        case .webbing:  (V3(0.042, 0.031, 0.022), 0.79, 0)
        case .brass:    (V3(0.82, 0.49, 0.16), 0.32, 0.89)
        case .knit:     (V3(0.69, 0.12, 0.026), 0.89, 0)
        case .scarf:    (V3(0.43, 0.043, 0.019), 0.85, 0)
        case .fleece:   (V3(0.81, 0.69, 0.48), 0.94, 0)
        case .binding:  (V3(0.68, 0.42, 0.135), 0.75, 0)
        case .skin:     (V3(0.42, 0.194, 0.11), 0.57, 0)
        case .hair:     (V3(0.061, 0.025, 0.013), 0.76, 0)
        case .glass:    (V3(0.058, 0.22, 0.27), 0.13, 0.73)
        case .quilt:    (V3(0.167, 0.24, 0.17), 0.84, 0)
        }
    }

    func uv(_ u: Float, _ v: Float) -> V2 {
        let tile = V2(Float(rawValue % 4), Float(rawValue / 4))
        return (tile + V2(repeating: 0.125) + V2(u, v) * 0.75) * 0.25
    }

    static let material: Material = {
        let tile = 128, width = tile * 4
        var colors = [V4](repeating: .zero, count: width * width)
        var normals = [V4](repeating: .zero, count: width * width)
        var orm = [V4](repeating: .zero, count: width * width)
        var seed: UInt32 = 3_031
        func grain() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(seed >> 8) * (1 / 16_777_216) - 0.5
        }
        for fabric in Self.allCases {
            let surface = fabric.finish
            let origin = (fabric.rawValue / 4 * width + fabric.rawValue % 4) * tile
            for row in 0..<tile {
                let v = Float(row - 16) / 96
                let edge = saturate(min(v, 1 - v) * 13)
                for column in 0..<tile {
                    let u = Float(column - 16) / 96
                    let index = origin + row * width + column
                    let fiber = grain()
                    let warp = sinf(u * 64 * .pi), weft = sinf(v * 48 * .pi)
                    let weave = warp * weft
                    let wear = sinf(6 * .pi * u + sinf(9 * v)) * cosf(15 * v + 4 * warp * 0.03)
                    var value: Float = 1, du: Float = 0, dv: Float = 0
                    switch fabric {
                    case .knit, .scarf, .hair:
                        let rib = 2 * Float.pi * 32 * u + 0.42 * weft
                        value += 0.22 * cosf(rib) + 0.17 * fiber
                        du = 0.29 * sinf(rib)
                        dv = 0.1 * weave
                    case .webbing, .binding, .fleece:
                        value += 0.31 * fiber + 0.09 * weft
                        du = 0.32 * grain()
                        dv = 0.21 * weft
                    case .canvas, .shell, .trousers, .quilt, .yoke:
                        value += 0.11 * wear + 0.22 * fiber + 0.095 * weave
                        du = 0.115 * warp + 0.18 * grain()
                        dv = 0.12 * weft + 0.14 * grain()
                        // Double-needle topstitching inside the finished hem.
                        let hem = min(abs(v - 0.05), abs(v - 0.09))
                        if hem < 0.009 && warp > -0.6 { value += 0.34; dv += 0.18 }
                    case .leather, .rubber:
                        value += 0.15 * wear + 0.28 * fiber + 0.22 * (1 - edge)
                        du = 0.16 * grain()
                        dv = 0.16 * grain()
                    case .skin:
                        let pore = max(0, fiber - 0.28) * 4.5
                        value += 0.05 * wear + 0.026 * fiber - 0.058 * pore
                        du = 0.048 * grain() + 0.09 * pore * warp
                        dv = 0.048 * grain() + 0.09 * pore * weft
                    case .brass, .glass:
                        value += 0.035 * fiber
                    }
                    colors[index] = V4(surface.color * value, 1)
                    let n = normalized(V3(du, dv, 1)) * 0.5 + V3(repeating: 0.5)
                    normals[index] = V4(n, 1)
                    orm[index] = V4(0.73 + 0.27 * edge, surface.roughness + 0.08 * fiber, surface.metal, 1)
                }
            }
        }
        func texture(_ pixels: [V4]) -> Texture2D {
            try! Texture2D(width: width, height: width, pixels: pixels)
        }
        return Material(metallic: 1, roughness: 1, albedo: texture(colors), normalMap: texture(normals), orm: texture(orm))
    }()
}
