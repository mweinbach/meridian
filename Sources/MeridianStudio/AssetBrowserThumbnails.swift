#if os(macOS)
import CoreGraphics
import Foundation
import Meridian
import SwiftUI

/// Background-rendered, cached thumbnails for the Studio Asset Browser.
@MainActor final class AssetBrowserThumbnails: ObservableObject {
    @Published private(set) var images: [String: CGImage] = [:]
    private var inFlight = Set<String>()
    private let capacity = 512

    func image(for key: String) -> CGImage? { images[key] }

    func clear() { images.removeAll(keepingCapacity: true) }

    func prepareTexture(key: String, texture: Texture2D, size: Int = 112) async {
        guard images[key] == nil, inFlight.insert(key).inserted else { return }
        defer { inFlight.remove(key) }
        if let cg = await Self.renderTexture(texture, maxSide: size) {
            store(cg, for: key)
        }
    }

    func prepareEnvironment(key: String, probe: EnvironmentProbe, width: Int = 160, height: Int = 80) async {
        guard images[key] == nil, inFlight.insert(key).inserted else { return }
        defer { inFlight.remove(key) }
        if let cg = await Self.renderEquirectangular(probe.panorama, width: width, height: height) {
            store(cg, for: key)
        }
    }

    func prepareMeshes(key: String, meshes: [Meridian.Mesh], tint: V3, size: Int = 112) async {
        guard !meshes.isEmpty, images[key] == nil, inFlight.insert(key).inserted else { return }
        defer { inFlight.remove(key) }
        if let cg = await Self.renderMeshes(meshes, tint: tint, size: size) {
            store(cg, for: key)
        }
    }

    func prepareTextureGraph(key: String, url: URL, size: Int = 96) async {
        guard images[key] == nil, inFlight.insert(key).inserted else { return }
        defer { inFlight.remove(key) }
        if let cg = await Self.renderTextureGraph(url: url, size: size) {
            store(cg, for: key)
        }
    }

    /// Prepare the thumbnail for one item synchronously-awaited (used by views and tests).
    func prepare(item: AssetBrowserItem, game: Game) async {
        guard let cacheKey = cacheKey(for: item, game: game) else { return }
        switch item.detail {
        case .texture:
            if let tex = game.texture(item.name) {
                await prepareTexture(key: cacheKey, texture: tex)
            }
        case .textureGraph(_, _, let bakedKey):
            if let bakedKey, let tex = game.texture(bakedKey) {
                await prepareTexture(key: cacheKey, texture: tex)
            } else if let url = item.fileURL {
                await prepareTextureGraph(key: cacheKey, url: url)
            }
        case .environment(let isPreset, _, _, _):
            if !isPreset, let probe = game.environmentProbe(item.name) {
                await prepareEnvironment(key: cacheKey, probe: probe)
            }
        case .model(_, _, let isBuiltIn, _):
            let meshes = game.model(item.name)?.parts.map(\.mesh) ?? game.mesh(item.name).map { [$0] } ?? []
            if !meshes.isEmpty {
                let tint = isBuiltIn ? V3(0.42, 0.72, 0.88) : V3(0.36, 0.84, 0.74)
                await prepareMeshes(key: cacheKey, meshes: meshes, tint: tint)
            }
        case .shape:
            if let mesh = game.mesh(item.name) {
                await prepareMeshes(key: cacheKey, meshes: [mesh], tint: V3(0.48, 0.78, 0.96))
            }
        case .sculpt:
            if let mesh = game.mesh(item.name) {
                await prepareMeshes(key: cacheKey, meshes: [mesh], tint: V3(0.88, 0.66, 0.44))
            }
        case .material, .groom, .poseClip, .audio, .diskFile:
            break
        }
    }

    func cacheKey(for item: AssetBrowserItem, game: Game) -> String? {
        switch item.detail {
        case .texture:
            guard let tex = game.texture(item.name) else { return nil }
            return "tex:\(ObjectIdentifier(tex).hashValue)"
        case .textureGraph(_, _, let bakedKey):
            if let bakedKey, let tex = game.texture(bakedKey) {
                return "tex:\(ObjectIdentifier(tex).hashValue)"
            }
            guard let url = item.fileURL else { return nil }
            return "graph:\(url.path)"
        case .environment(let isPreset, _, _, _):
            guard !isPreset, let probe = game.environmentProbe(item.name) else { return nil }
            return "env:\(ObjectIdentifier(probe).hashValue)"
        case .model:
            if let model = game.model(item.name), !model.parts.isEmpty {
                let ids = model.parts.map { "\(ObjectIdentifier($0.mesh).hashValue)" }.joined(separator: ",")
                return "model:\(ids)"
            }
            guard let mesh = game.mesh(item.name) else { return nil }
            return "mesh:\(ObjectIdentifier(mesh).hashValue)"
        case .shape, .sculpt:
            guard let mesh = game.mesh(item.name) else { return nil }
            return "mesh:\(ObjectIdentifier(mesh).hashValue)"
        case .material, .groom, .poseClip, .audio, .diskFile:
            return nil
        }
    }

    private func store(_ cg: CGImage, for key: String) {
        if images.count >= capacity { images.removeAll(keepingCapacity: true) }
        images[key] = cg
    }

    // MARK: - Off-Main-Actor Renderers

    @concurrent nonisolated private static func renderTexture(_ texture: Texture2D, maxSide: Int) async -> CGImage? {
        guard let level = texture.levels.last(where: { $0.width >= maxSide || $0.height >= maxSide }) ?? texture.levels.first,
              level.width > 0, level.height > 0 else { return nil }
        let aspect = Float(level.width) / Float(level.height)
        let w = aspect >= 1 ? maxSide : max(1, Int((Float(maxSide) * aspect).rounded()))
        let h = aspect >= 1 ? max(1, Int((Float(maxSide) / aspect).rounded())) : maxSide
        return sampleLevel(level, width: w, height: h, toneMap: true)
    }

    @concurrent nonisolated private static func renderEquirectangular(_ texture: Texture2D, width: Int, height: Int) async -> CGImage? {
        guard let level = texture.levels.last(where: { $0.width >= width && $0.height >= height }) ?? texture.levels.first,
              level.width > 0, level.height > 0 else { return nil }
        return sampleLevel(level, width: width, height: height, toneMap: true)
    }

    @concurrent nonisolated private static func renderTextureGraph(url: URL, size: Int) async -> CGImage? {
        guard let loaded = try? TextureGraphEditorState.load(from: url) else { return nil }
        let preview = loaded.graph.renderPreview(size: size, thumbnailSize: 0)
        guard let image = preview.outputs["color"] ?? preview.outputs.values.first else { return nil }
        return TextureGraphEditorState.makeCGImage(image)
    }

    nonisolated private static func sampleLevel(_ level: Texture2D.Level, width: Int, height: Int, toneMap: Bool) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for py in 0..<height {
            let sy = min(level.height - 1, Int((Float(py) + 0.5) / Float(height) * Float(level.height)))
            let rowOffset = sy * level.width
            for px in 0..<width {
                let sx = min(level.width - 1, Int((Float(px) + 0.5) / Float(width) * Float(level.width)))
                let texel = level[rowOffset + sx]
                var r = max(0, texel.x)
                var g = max(0, texel.y)
                var b = max(0, texel.z)
                if toneMap {
                    let lum = r * 0.2126 + g * 0.7152 + b * 0.0722
                    if lum > 1 {
                        let scale = (1 + lum / 16) / (1 + lum)
                        r *= scale; g *= scale; b *= scale
                    }
                }
                let o = (py * width + px) * 4
                bytes[o] = toSRGB(r)
                bytes[o + 1] = toSRGB(g)
                bytes[o + 2] = toSRGB(b)
                bytes[o + 3] = 255
            }
        }
        return makeRGBAImage(bytes, width: width, height: height, premultiplied: false)
    }

    /// Compact flat-shaded isometric rasterizer over a capped triangle subset across all parts.
    @concurrent nonisolated private static func renderMeshes(_ meshes: [Meridian.Mesh], tint: V3, size: Int) async -> CGImage? {
        let totalTris = meshes.reduce(0) { $0 + $1.indices.count / 3 }
        let totalVerts = meshes.reduce(0) { $0 + $1.vertices.count }
        guard totalVerts > 0, totalTris > 0 else { return nil }

        let step = max(1, totalTris / 4500)
        var low = V3(repeating: .greatestFiniteMagnitude)
        var high = V3(repeating: -.greatestFiniteMagnitude)
        let vStep = max(1, totalVerts / 4500)
        for mesh in meshes {
            let verts = mesh.vertices
            for i in stride(from: 0, to: verts.count, by: vStep) {
                let p = verts[i].position
                low = pointwiseMin(low, p)
                high = pointwiseMax(high, p)
            }
        }
        let center = (low + high) * 0.5
        let halfExtent = (high - low) * 0.5
        let radius = max(1e-4, sqrtf(dot(halfExtent, halfExtent)))
        let scale = Float(size) * 0.42 / radius
        let halfSize = Float(size) * 0.5

        let right = normalized(V3(0.82, 0.0, -0.57))
        let up = normalized(V3(-0.23, 0.91, -0.34))
        let forward = normalized(cross(up, right))
        let keyDir = normalized(V3(-0.45, 0.78, 0.43))
        let rimDir = normalized(V3(0.68, 0.25, -0.68))

        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        var depth = [Float](repeating: -.greatestFiniteMagnitude, count: size * size)

        func project(_ p: V3) -> V3 {
            let d = p - center
            let x = halfSize + dot(d, right) * scale
            let y = halfSize - dot(d, up) * scale
            let z = dot(d, forward)
            return V3(x, y, z)
        }

        for mesh in meshes {
            let vertices = mesh.vertices
            let indices = mesh.indices
            let triCount = indices.count / 3
            for t in stride(from: 0, to: triCount, by: step) {
                let i0 = Int(indices[t * 3])
                let i1 = Int(indices[t * 3 + 1])
                let i2 = Int(indices[t * 3 + 2])
                guard i0 < vertices.count, i1 < vertices.count, i2 < vertices.count else { continue }
                let p0 = vertices[i0].position
                let p1 = vertices[i1].position
                let p2 = vertices[i2].position
                let e1 = p1 - p0
                let e2 = p2 - p0
                let rawN = cross(e1, e2)
                let lenN = sqrtf(dot(rawN, rawN))
                guard lenN > 1e-8 else { continue }
                var n = rawN / lenN
                if dot(n, forward) < 0 { n = -n }

                let s0 = project(p0)
                let s1 = project(p1)
                let s2 = project(p2)
                let area = (s1.x - s0.x) * (s2.y - s0.y) - (s2.x - s0.x) * (s1.y - s0.y)
                guard abs(area) > 0.05 else { continue }

                let minX = max(0, Int(floorf(min(s0.x, min(s1.x, s2.x)))))
                let maxX = min(size - 1, Int(ceilf(max(s0.x, max(s1.x, s2.x)))))
                let minY = max(0, Int(floorf(min(s0.y, min(s1.y, s2.y)))))
                let maxY = min(size - 1, Int(ceilf(max(s0.y, max(s1.y, s2.y)))))
                guard minX <= maxX, minY <= maxY else { continue }

                let ndl = max(0, dot(n, keyDir))
                let rim = max(0, dot(n, rimDir))
                let hemi = 0.24 + 0.16 * max(0, n.y)
                let keyTerm = tint * (0.72 * ndl + hemi)
                let rimTerm = V3(0.45, 0.85, 0.92) * (0.22 * rim)
                let shaded = keyTerm + rimTerm
                let rByte = toSRGB(shaded.x)
                let gByte = toSRGB(shaded.y)
                let bByte = toSRGB(shaded.z)
                let invArea = 1 / area

                for py in minY...maxY {
                    let fy = Float(py) + 0.5
                    for px in minX...maxX {
                        let fx = Float(px) + 0.5
                        let w0 = ((s1.x - fx) * (s2.y - fy) - (s2.x - fx) * (s1.y - fy)) * invArea
                        let w1 = ((s2.x - fx) * (s0.y - fy) - (s0.x - fx) * (s2.y - fy)) * invArea
                        let w2 = 1 - w0 - w1
                        guard w0 >= 0, w1 >= 0, w2 >= 0 else { continue }
                        let z = w0 * s0.z + w1 * s1.z + w2 * s2.z
                        let idx = py * size + px
                        if z > depth[idx] {
                            depth[idx] = z
                            let o = idx * 4
                            bytes[o] = rByte
                            bytes[o + 1] = gByte
                            bytes[o + 2] = bByte
                            bytes[o + 3] = 255
                        }
                    }
                }
            }
        }
        return makeRGBAImage(bytes, width: size, height: size, premultiplied: true)
    }

    nonisolated private static func toSRGB(_ linear: Float) -> UInt8 {
        let clamped = max(0, min(1, linear))
        let srgb = clamped <= 0.0031308 ? clamped * 12.92 : 1.055 * powf(clamped, 1 / 2.4) - 0.055
        return UInt8(max(0, min(255, srgb * 255 + 0.5)))
    }

    nonisolated private static func makeRGBAImage(_ bytes: [UInt8], width: Int, height: Int, premultiplied: Bool) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let alpha: CGImageAlphaInfo = premultiplied ? .premultipliedLast : .last
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
#endif
