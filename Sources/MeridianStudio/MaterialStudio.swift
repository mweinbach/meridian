#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// Editor state that outlives the panels: rendered material swatches and the
/// USD transfer in progress. Swatches render off the main actor and are keyed
/// by the material's content, so an edit shows the previous image until the
/// new one is ready.
@MainActor final class MaterialStudio: ObservableObject {
    @Published private(set) var swatches: [String: CGImage] = [:]
    /// The material open in the library panel.
    @Published var focused: String?
    @Published var transfer: String?
    var transferTask: Task<Void, Never>?
    private var latest: [String: CGImage] = [:]
    private var rendering = Set<String>()
    lazy var menu = InterchangeMenu()

    func swatch(_ key: String, name: String) -> CGImage? { swatches[key] ?? latest[name] }

    /// Render a swatch unless it is cached or already in flight.
    func prepare(_ key: String, name: String, look: VisualMaterial, albedo: Texture2D?, shader: ShaderProgram? = nil) async {
        guard swatches[key] == nil, rendering.insert(key).inserted else { return }
        defer { rendering.remove(key) }
        let image = await MaterialStudio.render(look, albedo: albedo, size: 96, shader: shader)
        guard let image else { return }
        if swatches.count > 512 { swatches.removeAll(keepingCapacity: true) }
        swatches[key] = image
        latest[name] = image
    }

    /// A content key: the encoded material and the identity of its albedo map.
    static func key(_ look: VisualMaterial, albedo: Texture2D?) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let body = (try? encoder.encode(look)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return body + (albedo.map { "#\(ObjectIdentifier($0).hashValue)" } ?? "")
    }

    /// A lit sphere: key and fill lights, a sky-to-ground ambient, GGX specular and the albedo map in sphere UVs.
    @concurrent nonisolated static func render(_ m: VisualMaterial, albedo: Texture2D?, size: Int, shader: ShaderProgram? = nil) async -> CGImage? {
        let level = albedo?.levels.last { $0.width >= 48 && $0.height >= 48 } ?? albedo?.levels.first
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        let keyLight = normalized(V3(-0.55, 0.7, 0.55)), fill = normalized(V3(0.8, 0.1, 0.4))
        let glass = m.shading == .glass
        for py in 0..<size {
            for px in 0..<size {
                let x = (Float(px) + 0.5) / Float(size) * 2 - 1, y = 1 - (Float(py) + 0.5) / Float(size) * 2
                let d2 = x * x + y * y
                let coverage = min(1, max(0, (1 - sqrtf(d2)) * Float(size) * 0.5 + 0.5))
                guard coverage > 0 else { continue }
                var n = V3(x, y, sqrtf(max(0, 1 - min(1, d2))))
                var base = m.color
                let u = atan2f(n.x, n.z) / (2 * .pi) + 0.5, v = acosf(max(-1, min(1, n.y))) / .pi
                let graph = shader?.sample(uv: V2(u,v), facing: n.z, roughness: m.roughness, metallic: m.metallic)
                if let graph {
                    base *= graph.tint
                    if graph.normal != V3(0, 0, 1) || graph.bump != 0 {
                        let tangent = normalized(V3(n.z, 0, -n.x))
                        var slope = V2(graph.normal.x, graph.normal.y) / max(0.001, graph.normal.z)
                        if let shader, m.shaderGraph?.outputs["bump"] != nil {
                            let h: Float = 1 / Float(size)
                            func height(_ du: Float, _ dv: Float) -> Float {
                                shader.sample(uv: V2(u + du, v + dv), facing: n.z, roughness: 1, metallic: 1).bump
                            }
                            slope -= V2(height(h, 0) - height(-h, 0), height(0, h) - height(0, -h)) / (2 * h)
                        }
                        n = normalized(n + tangent * slope.x + cross(n, tangent) * slope.y)
                    }
                }
                let r = max(0.045, graph?.roughness ?? m.roughness)
                let metal = graph?.metallic ?? m.metallic
                if let level {
                    let tx = min(level.width - 1, Int(u * Float(level.width))), ty = min(level.height - 1, Int(v * Float(level.height)))
                    let t = level[ty * level.width + tx]
                    base *= V3(t.x, t.y, t.z)
                }
                let ior = m.ior ?? 1.5
                let iorF0 = ((ior - 1) / (ior + 1)) * ((ior - 1) / (ior + 1)) * (m.specular ?? 1)
                let specTint = m.specularTint ?? V3(repeating: 1)
                let dielF0 = V3(min(1, iorF0 * specTint.x), min(1, iorF0 * specTint.y), min(1, iorF0 * specTint.z))
                let hasTransmission = m.shaderGraph?.outputs["transmission"] != nil
                let mask: Float = hasTransmission ? (graph?.transmission ?? 0) : 1
                let tr = (m.transmission ?? (hasTransmission ? 1 : 0)) * mask * (1 - metal)
                let coat = m.clearcoat ?? 0, coatR = max(0.03, m.clearcoatRoughness ?? 0.03)
                let sheen = m.sheen ?? 0, sheenColor = (m.sheenTint ?? V3(repeating: 1)) * sheen
                let sss = (m.subsurface ?? 0) * (1 - metal)
                let diffuse = base * (1 - metal) * (glass ? 0.35 : (1 - tr))
                let f0 = dielF0 * (1 - metal) + base * metal
                let aniso = m.anisotropy ?? 0
                let anisoRot = m.anisotropyRotation ?? 0
                let msOn = m.energyCompensation == true
                let tRef = abs(n.y) < 0.95 ? V3(0, 1, 0) : V3(1, 0, 0)
                let t0 = normalized(cross(tRef, n))
                let b0 = cross(n, t0)
                let phi = anisoRot * 2 * .pi
                let tDir = t0 * cosf(phi) + b0 * sinf(phi)
                let bDir = b0 * cosf(phi) - t0 * sinf(phi)
                let msBoost: V3 = msOn ? (V3(repeating: 1) + f0 * (0.85 * r * r)) : V3(repeating: 1)
                func ggx(_ l: V3, _ rough: Float, _ f0L: V3, _ anisotropic: Bool) -> V3 {
                    let nl = max(0, dot(n, l))
                    guard nl > 0 else { return .zero }
                    let h = normalized(l + V3(0, 0, 1)), nh = max(0, dot(n, h)), nv = max(0.02, n.z)
                    let alpha = max(0.002, rough * rough)
                    let distribution: Float
                    let g: Float
                    if anisotropic && aniso > 0 {
                        let aspect = sqrtf(max(0.01, 1 - 0.9 * aniso))
                        let ax = max(0.002, alpha / aspect), ay = max(0.002, alpha * aspect)
                        let hx = dot(h, tDir) / ax, hy = dot(h, bDir) / ay
                        let dd = hx * hx + hy * hy + nh * nh
                        distribution = 1 / max(1e-20, .pi * ax * ay * dd * dd)
                        let vx = ax * tDir.z, vy = ay * bDir.z
                        let av = sqrtf(vx * vx + vy * vy + nv * nv)
                        let lx = ax * dot(l, tDir), ly = ay * dot(l, bDir)
                        let al = sqrtf(lx * lx + ly * ly + nl * nl)
                        g = 2 * nv * nl / max(1e-12, nl * av + nv * al)
                    } else {
                        let a2L = alpha * alpha
                        let dd = nh * nh * (a2L - 1) + 1
                        distribution = a2L / (.pi * dd * dd)
                        let k = (rough + 1) * (rough + 1) / 8
                        g = nv / (nv * (1 - k) + k) * nl / (nl * (1 - k) + k)
                    }
                    let fresnel = f0L + (V3(repeating: 1) - f0L) * powf(1 - max(0, dot(h, V3(0, 0, 1))), 5)
                    let comp = anisotropic ? msBoost : V3(repeating: 1)
                    return fresnel * comp * (distribution * g / (4 * nv * nl + 1e-4)) * nl
                }
                func lobe(_ l: V3, _ intensity: Float) -> V3 {
                    let nl = dot(n, l)
                    let diffTerm = sss > 0 ? max(0, (nl + 0.35 * sss) / (1 + 0.35 * sss)) : max(0, nl)
                    var out = (diffuse / .pi) * diffTerm + ggx(l, r, f0, true)
                    if coat > 0 { out += ggx(l, coatR, V3(repeating: 0.04), false) * coat }
                    return out * intensity
                }
                let sky = V3(0.55, 0.62, 0.72) * (0.5 + 0.5 * n.y) + V3(0.22, 0.2, 0.18) * (0.5 - 0.5 * n.y)
                let reflected = 2 * n.z * n - V3(0, 0, 1)
                let horizon = V3(0.6, 0.61, 0.63) * (0.55 + 0.45 * reflected.y)
                let blur = horizon * (1 - r) + sky * r
                let grazing = powf(1 - max(0, n.z), 3)
                let coatEnv = coat > 0 ? (horizon * (1 - coatR) + sky * coatR) * (coat * (0.04 + 0.96 * powf(1 - n.z, 5))) : .zero
                let sheenEnv = sheen > 0 ? sheenColor * (0.65 * grazing) : .zero
                let transEnv = tr > 0 ? base * (m.attenuationColor ?? V3(repeating: 1)) * (0.55 * tr) : .zero
                var c = lobe(keyLight, 3.2) + lobe(fill, 0.8) + diffuse * sky * 0.55 + f0 * blur * (1 + 1.2 * (1 - r)) + coatEnv + sheenEnv + transEnv + m.emission
                if let graph, m.shaderGraph?.outputs["emission"] != nil {
                    let tint = m.emission == .zero ? V3(repeating: 1) : m.emission
                    c -= m.emission
                    c += tint * graph.emission * (m.emissionStrength ?? 1)
                }
                // Extended Reinhard on luminance, white point 4: keeps hue and saturation, so gold reads as gold.
                let luminance = max(1e-5, dot(c, V3(0.2126, 0.7152, 0.0722)))
                c = c * ((1 + luminance / 16) / (1 + luminance))
                let alpha = saturate(coverage * (glass ? 0.75 : (1 - 0.25 * tr)) * (m.opacity ?? 1) * (graph?.opacity ?? 1))
                let o = (py * size + px) * 4
                for i in 0..<3 {
                    let lin = max(0, min(1, c[i]))
                    let srgb = lin <= 0.0031308 ? lin * 12.92 : 1.055 * powf(lin, 1 / 2.4) - 0.055
                    bytes[o + i] = UInt8(max(0, min(255, srgb * alpha * 255 + 0.5)))
                }
                bytes[o + 3] = UInt8(alpha * 255 + 0.5)
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// A material's preview sphere. Renders in the background and keeps the last image while a new one is prepared.
struct MaterialSwatch: View {
    @ObservedObject var studio: MaterialStudio
    let name: String
    let look: VisualMaterial
    let albedo: Texture2D?
    var images = [String: Texture2D]()
    var size: CGFloat = 34

    var body: some View {
        let key = MaterialStudio.key(look, albedo: albedo) + images.keys.sorted().compactMap { images[$0] }
            .map { "#\(ObjectIdentifier($0).hashValue)" }.joined()
        ZStack {
            Circle().fill(Ink.inset).overlay(Circle().strokeBorder(Ink.border))
            if let image = studio.swatch(key, name: name) {
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
            }
        }.frame(width: size, height: size)
            .task(id: key) { await studio.prepare(key, name: name, look: look, albedo: albedo, shader: look.shader(textures: images)) }
            .accessibilityHidden(true)
    }
}

extension Editor {
    func swatch(_ name: String, size: CGFloat = 34) -> MaterialSwatch? {
        guard let look = shownMaterial(name) ?? game.visualMaterial(named: name) else { return nil }
        var images = [String: Texture2D]()
        for key in look.shaderGraph?.textureKeys ?? [] { images[key] = game.texture(key) }
        return MaterialSwatch(studio: materialStudio, name: name, look: look, albedo: look.texture.flatMap(game.texture),
                              images: images, size: size)
    }
}
#endif
