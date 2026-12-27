import Foundation
#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO
#endif

struct GLTFMapping: Equatable {
    let set: Int
    let offset, u, v: V2

    init(_ info: GLTFDocument.TextureInfo? = nil) throws {
        let transform = info?.extensions?.KHR_texture_transform
        let scale = transform?.scale ?? V2(repeating: 1)
        let angle = transform?.rotation ?? 0
        set = transform?.texCoord ?? info?.texCoord ?? 0
        guard set >= 0 else { throw GLTFError("Negative texture coordinate index") }
        offset = transform?.offset ?? .zero
        u = V2(cosf(angle), sinf(angle)) * scale.x
        v = V2(-sinf(angle), cosf(angle)) * scale.y
    }

    /// No transform and the first coordinate set, as every plain map uses.
    var isIdentity: Bool { self.set == 0 && offset == .zero && u == V2(1, 0) && v == V2(0, 1) }

    func apply(_ uv: V2) -> V2 { offset + u * uv.x + v * uv.y }
}

struct GLTFSurface {
    let material: Material
    let mapping: GLTFMapping?
    var atlas: GLTFUVAtlas?
}

final class GLTFMaterials {
    private let source: GLTFSource
    private var surfaces: [Int: GLTFSurface] = [:]
    private struct Key: Hashable { let image: Int; let sRGB: Bool }
    private var images: [Key: Texture2D] = [:]

    init(_ source: GLTFSource) { self.source = source }

    func surface(_ index: Int?, attributes: [String: Int], vertices: [Vertex], indices: [UInt32]) throws -> GLTFSurface {
        guard let index else {
            return GLTFSurface(material: Material(metallic: 1, roughness: 1), mapping: nil)
        }
        if let existing = surfaces[index] { return existing }
        let data = try (source.document.materials ?? []).gltf(index, "material")
        let pbr = data.pbrMetallicRoughness
        let color = pbr?.baseColorFactor ?? V4(repeating: 1)
        let metal = pbr?.metallicFactor ?? 1, roughness = pbr?.roughnessFactor ?? 1
        let strength = data.extensions?.KHR_materials_emissive_strength?.emissiveStrength ?? 1
        let emission = (data.emissiveFactor ?? .zero) * strength
        let occlusion = data.occlusionTexture?.strength ?? 1
        guard (0...3).allSatisfy({ (0...1).contains(color[$0]) }),
              (0...1).contains(roughness), (0...1).contains(metal), (0...1).contains(occlusion),
              strength >= 0, (0...2).allSatisfy({ (0...65504).contains(emission[$0]) })
        else { throw GLTFError("Invalid material factors") }

        let coat = data.extensions?.KHR_materials_clearcoat
        let sheen = data.extensions?.KHR_materials_sheen
        let transmission = data.extensions?.KHR_materials_transmission
        let emissive = emission == .zero ? nil : data.emissiveTexture
        let inputs: [GLTFDocument.TextureInfo?] = [
            pbr?.baseColorTexture, pbr?.metallicRoughnessTexture, data.normalTexture, data.occlusionTexture, emissive,
            (coat?.clearcoatFactor ?? 0) > 0 ? coat?.clearcoatTexture : nil,
            (sheen?.sheenColorFactor?.max() ?? 0) > 0 ? sheen?.sheenColorTexture : nil,
            (transmission?.transmissionFactor ?? 0) > 0 ? transmission?.transmissionTexture : nil
        ]
        let mappings = try inputs.compactMap { $0 }.map { try GLTFMapping($0) }
        let mapping = mappings.first
        let atlas: GLTFUVAtlas?
        if mappings.contains(where: { $0 != mapping }) {
            atlas = try GLTFUVAtlas(mappings: mappings, attributes: attributes, vertices: vertices, indices: indices, source: source)
        } else { atlas = nil }
        func mapped(_ info: GLTFDocument.TextureInfo?, sRGB: Bool) throws -> Texture2D? {
            guard let info, let image = try texture(info, sRGB: sRGB) else { return nil }
            guard let atlas else { return image }
            return try atlas.bake(image, mapping: GLTFMapping(info))
        }
        var albedo = try mapped(pbr?.baseColorTexture, sRGB: true)
        let glow = try mapped(emissive, sRGB: true)
        var cutoff: Float
        var opacity: Float?
        var opacityMap: Texture2D?
        switch data.alphaMode ?? "OPAQUE" {
        case "OPAQUE": cutoff = 0
        case "MASK": cutoff = data.alphaCutoff ?? 0.5
        case "BLEND":
            cutoff = 0
            if color.w < 1 { opacity = color.w }
            if let level = albedo?.levels.first {
                let count = level.width * level.height
                if (0..<count).contains(where: { level[$0].w < 0.9999 }) {
                    opacityMap = Self.linearMap(width: level.width, height: level.height) { i in
                        V4(repeating: saturate(level[i].w))
                    }
                }
            }
        default: throw GLTFError("Invalid alpha mode")
        }
        guard cutoff >= 0 else { throw GLTFError("Invalid alpha cutoff") }
        // Fold the alpha factor into the test instead of rebuilding the mip chain.
        if cutoff > color.w {
            albedo = try Texture2D(width: 1, height: 1, pixels: [.zero])
            cutoff = 1
        } else if cutoff > 0 {
            cutoff /= color.w
            albedo = albedo?.preservingCoverage(at: cutoff)
        }
        var normal = try texture(data.normalTexture, sRGB: false)
        if let scale = data.normalTexture?.scale, scale != 1, let level = normal?.levels.first {
            normal = Self.linearMap(width: level.width, height: level.height) { i in
                let pixel = level[i]
                let n = normalized((V3(pixel.x, pixel.y, pixel.z) * 2 - V3(repeating: 1)) * V3(scale, scale, 1))
                return V4(n * 0.5 + V3(repeating: 0.5), pixel.w)
            }
        }
        if let atlas, let map = normal {
            normal = try atlas.bake(map, mapping: GLTFMapping(data.normalTexture), normal: true)
        }
        let packed = try orm(mapped(pbr?.metallicRoughnessTexture, sRGB: false),
                             mapped(data.occlusionTexture, sRGB: false), strength: occlusion)
        var material = Material(color: V3(color.x, color.y, color.z), metallic: metal, roughness: roughness,
                                emission: emission, albedo: albedo, normalMap: normal,
                                kind: data.extras?.shading?.kind ?? .standard, orm: packed, alphaCutoff: cutoff,
                                irisRadius: data.extras?.irisRadius, emissionMap: glow, opacity: opacity,
                                opacityMap: opacityMap)
        if let ext = data.extensions {
            try applyExtensions(ext, texture: mapped, to: &material)
        }
        // An atlas is specific to the primitive's geometry and accessors.
        let result = GLTFSurface(material: material, mapping: atlas == nil ? mapping : nil, atlas: atlas)
        if atlas == nil { surfaces[index] = result }
        return result
    }

    private func applyExtensions(_ ext: GLTFDocument.Surface.Extensions,
                                 texture: (GLTFDocument.TextureInfo?, Bool) throws -> Texture2D?, to m: inout Material) throws {
        func checkUnit(_ v: Float) throws -> Float {
            guard (0...1).contains(v) else { throw GLTFError("Invalid material extension factor") }
            return v
        }
        func checkUnitColor(_ v: V3) throws -> V3 {
            guard (0...1).contains(v.x), (0...1).contains(v.y), (0...1).contains(v.z) else {
                throw GLTFError("Invalid material extension color")
            }
            return v
        }
        if let iorExt = ext.KHR_materials_ior, let raw = iorExt.ior {
            guard raw.isFinite, raw >= 0 else { throw GLTFError("Invalid material ior") }
            m.ior = raw == 0 ? 1 : min(3, max(1, raw))
        }
        if let spec = ext.KHR_materials_specular {
            let factor = spec.specularFactor ?? 1
            let tint = spec.specularColorFactor ?? V3(repeating: 1)
            guard (0...2).contains(factor), tint.x.isFinite, tint.y.isFinite, tint.z.isFinite,
                  tint.min() >= 0 else { throw GLTFError("Invalid material specular extension") }
            let peak = tint.max()
            if peak > 1 {
                m.specular = min(2, factor * peak)
                m.specularTint = tint / peak
            } else {
                if spec.specularFactor != nil { m.specular = factor }
                if spec.specularColorFactor != nil { m.specularTint = tint }
            }
        }
        if let coat = ext.KHR_materials_clearcoat {
            if let v = coat.clearcoatFactor { m.clearcoat = try checkUnit(v) }
            if let v = coat.clearcoatRoughnessFactor { m.clearcoatRoughness = try checkUnit(v) }
            if (coat.clearcoatFactor ?? 0) > 0, let map = try texture(coat.clearcoatTexture, false) {
                m.clearcoatMap = map
            }
        }
        if let sheen = ext.KHR_materials_sheen {
            if let c = sheen.sheenColorFactor {
                let valid = try checkUnitColor(c)
                let peak = valid.max()
                m.sheen = peak
                if peak > 0 { m.sheenTint = valid / peak }
            }
            if let v = sheen.sheenRoughnessFactor { m.sheenRoughness = try checkUnit(v) }
            if (m.sheen ?? 0) > 0, let map = try texture(sheen.sheenColorTexture, true),
               let level = map.levels.first {
                m.sheenMap = Self.linearMap(width: level.width, height: level.height) { i in
                    let p = level[i]
                    return V4(repeating: saturate(max(p.x, max(p.y, p.z))))
                }
            }
        }
        if let tr = ext.KHR_materials_transmission {
            if let v = tr.transmissionFactor { m.transmission = try checkUnit(v) }
            if (tr.transmissionFactor ?? 0) > 0, let map = try texture(tr.transmissionTexture, false) {
                m.transmissionMap = map
            }
        }
        if let aniso = ext.KHR_materials_anisotropy {
            if let v = aniso.anisotropyStrength { m.anisotropy = try checkUnit(v) }
            if let r = aniso.anisotropyRotation {
                guard r.isFinite else { throw GLTFError("Invalid material anisotropyRotation") }
                var turns = (r / (2 * Float.pi)).truncatingRemainder(dividingBy: 1)
                if turns < 0 { turns += 1 }
                if turns >= 1 { turns = 0 }
                m.anisotropyRotation = turns
            }
        }
        if let vol = ext.KHR_materials_volume {
            if let t = vol.thicknessFactor {
                guard t.isFinite, t >= 0 else { throw GLTFError("Invalid material thicknessFactor") }
                if t == 0 { m.thinWalled = true }
            }
            if let c = vol.attenuationColor { m.attenuationColor = try checkUnitColor(c) }
            if let d = vol.attenuationDistance {
                guard d.isFinite, d > 0 else { throw GLTFError("Invalid material attenuationDistance") }
                m.attenuationDistance = min(1e6, max(0.0001, d))
            }
        }
    }

    private func orm(_ mr: Texture2D?, _ ao: Texture2D?, strength: Float) throws -> Texture2D? {
        guard mr != nil || ao != nil else { return nil }
        if mr === ao, strength == 1 { return mr }
        let width = max(mr?.levels[0].width ?? 1, ao?.levels[0].width ?? 1)
        let height = max(mr?.levels[0].height ?? 1, ao?.levels[0].height ?? 1)
        try Texture2D.Level.checkSize(width, height)
        func pixel(_ texture: Texture2D?, _ i: Int) -> V4 {
            guard let texture else { return V4(repeating: 1) }
            let level = texture.levels[0]
            if level.width == width, level.height == height { return level[i] }
            let uv = (V2(Float(i % width), Float(i / width)) + V2(repeating: 0.5)) / V2(Float(width), Float(height))
            return texture.sample(uv, lod: 0)
        }
        return Self.linearMap(width: width, height: height) { i in
            let a = pixel(ao, i).x, p = pixel(mr, i)
            return V4(1 + strength * (a - 1), p.y, p.z, p.w)
        }
    }

    private static func linearMap(width: Int, height: Int, pixel: (Int) -> V4) -> Texture2D {
        let range = 0..<(width * height)
        let storage: Texture2D.Level.Storage
        if range.count >= Texture2D.Level.packingThreshold {
            storage = .rgba8(range.map { Texture2D.Level.encoded(pixel($0), sRGB: false) }, sRGB: false)
        } else {
            storage = .linear(range.map(pixel))
        }
        return Texture2D(base: .init(validatedWidth: width, height: height, storage: storage))
    }

    private func texture(_ info: GLTFDocument.TextureInfo?, sRGB: Bool) throws -> Texture2D? {
        guard let info else { return nil }
        let texture = try (source.document.textures ?? []).gltf(info.index, "texture")
        let key = Key(image: texture.source, sRGB: sRGB)
        if let cached = images[key] { return cached }
        let image = try (source.document.images ?? []).gltf(texture.source, "image")
        let data: Data
        switch (image.uri, image.bufferView) {
        case (let uri?, nil): data = try GLTFSource.resolve(uri, root: source.root)
        case (nil, let view?): data = try source.view(view)
        default: throw GLTFError("Image requires one URI or bufferView")
        }
        let decoded: Texture2D
        if data.starts(with: [0xff, 0xd8]) {
            #if canImport(ImageIO) && canImport(CoreGraphics)
            decoded = try Self.jpeg(data, sRGB: sRGB)
            #else
            throw GLTFError("JPEG textures require ImageIO; use PNG for portable assets")
            #endif
        } else {
            decoded = try Texture2D(data: data, sRGB: sRGB)
        }
        images[key] = decoded
        return decoded
    }

    #if canImport(ImageIO) && canImport(CoreGraphics)
    private static func jpeg(_ data: Data, sRGB: Bool) throws -> Texture2D {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw GLTFError("Invalid JPEG image") }
        let width = image.width, height = image.height
        try Texture2D.Level.checkSize(width, height)
        let transfer = TextureTransfer(maximum: 255, sRGB: sRGB)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw GLTFError("Cannot decode JPEG pixels") }
            context.draw(image.copy(colorSpace: space) ?? image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        if width * height >= Texture2D.Level.packingThreshold {
            let packed = stride(from: 0, to: bytes.count, by: 4).map { SIMD4(bytes[$0], bytes[$0 + 1], bytes[$0 + 2], 255) }
            return Texture2D(base: .init(validatedWidth: width, height: height, storage: .rgba8(packed, sRGB: sRGB)))
        }
        let pixels = stride(from: 0, to: bytes.count, by: 4).map { i in
            V4(transfer.color(Int(bytes[i])), transfer.color(Int(bytes[i + 1])), transfer.color(Int(bytes[i + 2])), 1)
        }
        return try Texture2D(width: width, height: height, pixels: pixels)
    }
    #endif
}
