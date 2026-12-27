import Foundation

/// Texture files an import adds to the project, keyed by source path and map kind.
struct USDTextureTable {
    struct File {
        let key, kind, ext: String
        let data: Data
    }
    let prefix: String
    /// The most pixels a packed map may have: what a texture may hold. Larger combinations are halved until they fit.
    var packingLimit = 8192 * 8192
    private(set) var files: [File] = []
    private var index: [String: String] = [:]
    private var keys = USDNames()

    init(prefix: String) { self.prefix = prefix }

    /// Decode once to validate. Linear maps reject sRGB conversion.
    mutating func key(path: String, kind: String, source: USDSource, warnings: inout [String]) -> String? {
        let id = kind + "|" + source.grid + "|" + path
        if let key = index[id] { return key }
        guard let data = source.asset(path) else {
            // Absolute paths, e.g. from usdcat --flatten, could reach outside the workspace.
            warnings.append(path.hasPrefix("/") ? "Absolute texture path \(path) is not read; use a path relative to the layer"
                                                : "Missing texture \(path)")
            return nil
        }
        guard (try? Texture2D(data: data, sRGB: kind == "texture")) != nil else {
            warnings.append("Texture \(path) is not PNG, PPM or OpenEXR and was skipped")
            return nil
        }
        let stem = path.split(separator: "/").last.map { String($0.split(separator: ".").first ?? $0) } ?? "map"
        let key = prefix + "/" + keys.unique(kind == "texture" || stem.lowercased().hasSuffix(kind) ? stem : stem + "_" + kind)
        index[id] = key
        files.append(File(key: key, kind: kind, ext: data.starts(with: [137, 80]) ? "png" : data.starts(with: TextureEXR.magic) ? "exr" : "ppm", data: data))
        return key
    }

    mutating func add(_ texture: Texture2D, name: String, kind: String) -> String {
        let key = prefix + "/" + keys.unique(name)
        files.append(File(key: key, kind: kind, ext: "png", data: texture.png(sRGB: false)))
        return key
    }
}

/// UsdPreviewSurface networks into library materials. Texture `inputs:scale`
/// carries constant factors, matching the exporter.
enum USDImportMaterial {
    static func material(_ prim: USDPrim, source stage: USDSource, textures: inout USDTextureTable,
                         warnings: inout [String]) -> VisualMaterial {
        var source = stage
        if let layout = stage.layouts[prim.path] {
            source.grid = "\(layout.columns)x\(layout.rows)"
            for path in layout.paths.sorted() {
                source.packedMaps[path] = layout.image(path, assets: stage.assets, warnings: &warnings)
            }
        }
        var m = VisualMaterial()
        if let shading = source.value(prim, "meridian:shading")?.text { m.shading = ShadingModel(rawValue: shading) }
        m.physicalMaterial = source.value(prim, "meridian:physicalMaterial")?.text
        func clamped(_ value: Double?, _ range: ClosedRange<Float>) -> Float? {
            guard let value, value.isFinite else { return nil }
            return min(range.upperBound, max(range.lowerBound, Float(value)))
        }
        func clampedV3(_ value: D3?, _ range: ClosedRange<Float>) -> V3? {
            guard let value, value.x.isFinite, value.y.isFinite, value.z.isFinite else { return nil }
            return V3(min(range.upperBound, max(range.lowerBound, Float(value.x))),
                      min(range.upperBound, max(range.lowerBound, Float(value.y))),
                      min(range.upperBound, max(range.lowerBound, Float(value.z))))
        }
        m.specular = clamped(source.number(prim, "meridian:specular"), VisualMaterial.specularRange)
        m.specularTint = clampedV3(source.value(prim, "meridian:specularTint")?.v3, 0...1)
        m.transmission = clamped(source.number(prim, "meridian:transmission"), 0...1)
        m.sheen = clamped(source.number(prim, "meridian:sheen"), 0...1)
        m.sheenRoughness = clamped(source.number(prim, "meridian:sheenRoughness"), 0...1)
        m.sheenTint = clampedV3(source.value(prim, "meridian:sheenTint")?.v3, 0...1)
        m.subsurface = clamped(source.number(prim, "meridian:subsurface"), 0...1)
        m.subsurfaceRadius = clampedV3(source.value(prim, "meridian:subsurfaceRadius")?.v3, VisualMaterial.subsurfaceRadiusRange)
        m.subsurfaceScale = clamped(source.number(prim, "meridian:subsurfaceScale"), VisualMaterial.subsurfaceScaleRange)
        m.attenuationColor = clampedV3(source.value(prim, "meridian:attenuationColor")?.v3, 0...1)
        m.attenuationDistance = clamped(source.number(prim, "meridian:attenuationDistance"), VisualMaterial.attenuationDistanceRange)
        if let thin = source.number(prim, "meridian:thinWalled") { m.thinWalled = thin != 0 }
        m.anisotropy = clamped(source.number(prim, "meridian:anisotropy"), 0...1)
        m.anisotropyRotation = clamped(source.number(prim, "meridian:anisotropyRotation"), 0...1)
        if let ec = source.number(prim, "meridian:energyCompensation") { m.energyCompensation = ec != 0 }
        if let path = source.value(prim, "meridian:clearcoatMap")?.text {
            m.clearcoatMap = textures.key(path: path, kind: "texture", source: source, warnings: &warnings)
        }
        if let path = source.value(prim, "meridian:sheenMap")?.text {
            m.sheenMap = textures.key(path: path, kind: "texture", source: source, warnings: &warnings)
        }
        if let path = source.value(prim, "meridian:transmissionMap")?.text {
            m.transmissionMap = textures.key(path: path, kind: "texture", source: source, warnings: &warnings)
        }
        if let path = source.value(prim, "meridian:opacityMap")?.text {
            m.opacityMap = textures.key(path: path, kind: "texture", source: source, warnings: &warnings)
        }
        guard let surface = surface(prim, source: source) else {
            warnings.append("\(prim.path): no UsdPreviewSurface; using a neutral look")
            return m
        }
        func texture(_ input: String) -> (node: USDPrim, output: String, file: String, scale: [Double])? {
            guard let (node, output) = source.source(surface, input),
                  source.value(node, "info:id")?.text == "UsdUVTexture" else { return nil }
            guard let file = source.value(node, "inputs:file")?.text else { return nil }
            let scale = source.value(node, "inputs:scale")?.numbers ?? []
            return (node, output, file, scale.count == 4 ? scale : [1, 1, 1, 1])
        }
        func constant(_ input: String, _ fallback: Float) -> Float {
            source.number(surface, input).map(Float.init) ?? fallback
        }
        if source.number(surface, "inputs:useSpecularWorkflow") == 1 {
            warnings.append("\(prim.path): specular workflow approximated as metallic 0")
        }
        if let map = texture("inputs:diffuseColor") {
            m.texture = textures.key(path: map.file, kind: "texture", source: source, warnings: &warnings)
            m.color = V3(Float(map.scale[0]), Float(map.scale[1]), Float(map.scale[2]))
        } else {
            m.color = source.value(surface, "inputs:diffuseColor")?.v3.map { V3($0) } ?? V3(repeating: 0.18)
        }
        if let map = texture("inputs:emissiveColor") {
            m.emissionMap = textures.key(path: map.file, kind: "texture", source: source, warnings: &warnings)
            m.emission = m.emissionMap == nil ? .zero : V3(Float(map.scale[0]), Float(map.scale[1]), Float(map.scale[2]))
        } else {
            m.emission = source.value(surface, "inputs:emissiveColor")?.v3.map { V3($0) } ?? .zero
        }
        m.metallic = min(1, max(0, constant("inputs:metallic", 0)))
        m.roughness = min(1, max(0, constant("inputs:roughness", 0.5)))
        let channels = [("inputs:occlusion", "r"), ("inputs:roughness", "g"), ("inputs:metallic", "b")].map { (texture($0.0), $0.1) }
        let mapped = channels.compactMap { $0.0 }
        if let first = mapped.first {
            // Meridian reads all three channels, so one the surface leaves out must hold 1 to change nothing.
            let unused = channels.indices.filter { channels[$0].0 == nil }
            if mapped.allSatisfy({ $0.node === first.node }) && channels.allSatisfy({ $0.0 == nil || $0.0!.output == "outputs:" + $0.1 })
                && (unused.isEmpty || holdsOne(first.file, unused, source: source)) {
                m.orm = textures.key(path: first.file, kind: "orm", source: source, warnings: &warnings)
                if channels[1].0 != nil { m.roughness = Float(first.scale[1]) }
                if channels[2].0 != nil { m.metallic = Float(first.scale[2]) }
            } else if let packed = pack(channels.map { $0.0 }, constants: [1, m.roughness, m.metallic], limit: textures.packingLimit, source: source) {
                // ORM channels multiply the factors, so the packed map carries the constants too.
                m.orm = textures.add(packed, name: prim.name + "_orm", kind: "orm")
                m.roughness = 1
                m.metallic = 1
            } else {
                warnings.append("\(prim.path): roughness, metallic and occlusion maps could not be combined")
            }
        }
        if let map = texture("inputs:normal") {
            m.normalMap = textures.key(path: map.file, kind: "normal", source: source, warnings: &warnings)
        }
        if let map = texture("inputs:displacement") {
            m.height = textures.key(path: map.file, kind: "height", source: source, warnings: &warnings)
        }
        if let cutoff = source.number(surface, "inputs:opacityThreshold"), cutoff > 0 { m.alphaCutoff = Float(min(1, cutoff)) }
        else if let map = texture("inputs:opacity"), map.output != "outputs:a" {
            m.opacityMap = textures.key(path: map.file, kind: "texture", source: source, warnings: &warnings)
            if let op = clamped(map.scale[0], 0...1), op < 1 { m.opacity = op }
        } else if let op = clamped(source.number(surface, "inputs:opacity"), 0...1), op < 1 { m.opacity = op }
        if let ior = clamped(source.number(surface, "inputs:ior"), VisualMaterial.iorRange) { m.ior = ior }
        if let map = texture("inputs:clearcoat") {
            m.clearcoatMap = textures.key(path: map.file, kind: "texture", source: source, warnings: &warnings)
            if let coat = clamped(map.scale[0], 0...1), coat < 1 { m.clearcoat = coat }
        } else if let coat = clamped(source.number(surface, "inputs:clearcoat"), 0...1) { m.clearcoat = coat }
        if let coatR = clamped(source.number(surface, "inputs:clearcoatRoughness"), 0...1) { m.clearcoatRoughness = coatR }
        m.color = pointwiseMax(m.color, .zero)
        m.emission = pointwiseMin(pointwiseMax(m.emission, .zero), V3(repeating: 65504))
        return m
    }

    static func surface(_ material: USDPrim, source: USDSource) -> USDPrim? {
        if let (node, _) = source.source(material, "outputs:surface"), source.value(node, "info:id")?.text == "UsdPreviewSurface" {
            return node
        }
        var stack = material.children
        while let prim = stack.popLast() {
            if source.value(prim, "info:id")?.text == "UsdPreviewSurface" { return prim }
            stack += prim.children
        }
        return nil
    }

    /// Whether these channels of a map are 1 everywhere. An unreadable map passes, and is reported when it is added.
    private static func holdsOne(_ file: String, _ channels: [Int], source: USDSource) -> Bool {
        guard let data = source.asset(file), let base = (try? Texture2D(data: data, sRGB: false))?.levels[0] else { return true }
        return (0..<base.width * base.height).allSatisfy { i in channels.allSatisfy { base[i][$0] > 0.998 } }
    }

    /// A new ORM from separate single-channel maps, sampled at the largest size.
    private static func pack(_ maps: [(node: USDPrim, output: String, file: String, scale: [Double])?],
                             constants: [Float], limit: Int, source: USDSource) -> Texture2D? {
        var inputs: [(texture: Texture2D, channel: Int, scale: Float)?] = []
        var width = 1, height = 1
        for map in maps {
            guard let map else { inputs.append(nil); continue }
            guard let data = source.asset(map.file), let texture = try? Texture2D(data: data, sRGB: false) else { return nil }
            let base = texture.levels[0]
            let channel = ["outputs:g": 1, "outputs:b": 2, "outputs:a": 3][map.output] ?? 0
            inputs.append((texture, channel, Float(map.scale[channel])))
            width = max(width, base.width)
            height = max(height, base.height)
        }
        while width * height > limit, width * height > 1 { (width, height) = (max(1, width / 2), max(1, height / 2)) }
        // The sharpest mip of each map that fits, which is the map itself unless the size was halved.
        let levels = inputs.map { input in
            input.map { i in (i.texture.levels.first { $0.width <= width && $0.height <= height } ?? i.texture.levels.last!, i.channel, i.scale) }
        }
        // Bytes, as the PNG will hold: an 8K map would take a gigabyte in floats.
        var pixels = [SIMD4<UInt8>]()
        pixels.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                var p = V4(constants[0], constants[1], constants[2], 1)
                for (c, level) in levels.enumerated() {
                    guard let (base, channel, scale) = level else { continue }
                    let sx = x * base.width / width, sy = y * base.height / height
                    p[c] = min(1, max(0, base[sy * base.width + sx][channel] * scale))
                }
                pixels.append(Texture2D.Level.encoded(p, sRGB: false))
            }
        }
        return Texture2D(singleLevel: Texture2D.Level(validatedWidth: width, height: height, storage: .rgba8(pixels, sRGB: false)))
    }
}
