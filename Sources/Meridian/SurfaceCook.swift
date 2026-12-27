import Foundation

/// All writes target the staged copy. Collect uses before replacing shared files
/// so a normal map never goes through an albedo transfer curve, or vice versa.
struct SurfaceCook {
    let limit: Int
    var files: [URL: Sampling] = [:]

    mutating func run(game: Game, stage: URL) throws {
        var cutoffs: [String: Float] = [:]
        for source in game.entities.values {
            let entity = game.appearance(of: source)
            guard let name = entity.texture else { continue }
            // An albedo override inherits the model's alpha test unless the
            // entity supplies one. Fit the strictest use of each shared map.
            let cutoff = entity.alphaCutoff ?? game.model(entity.mesh)?.parts.lazy.map(\.material.alphaCutoff).max() ?? 0
            cutoffs[name] = max(cutoffs[name] ?? 0, cutoff)
        }
        var loaded: [URL: Texture2D] = [:], skies: [URL: Texture2D] = [:], models = Set<URL>()
        for (name, asset) in game.meridianAssets {
            let file = try SceneAsset.resolve(asset.path, root: stage)
            switch asset.kind {
            case "model": if file.pathExtension.lowercased() != "abc" { models.insert(file) }
            case "environment": skies[file] = game.environmentProbe(name)?.panorama
            case "texture", "normal", "orm", "height":
                let use: Sampling = asset.kind == "texture" ? .color(cutoffs[name] ?? 0) : .linear
                files[file] = use.merging(files[file])
                loaded[file] = game.texture(name)
            default: break
            }
        }
        // An EXR may double as a texture or panorama. The compositor needs
        // the original channels at the authored resolution.
        for path in game.compositePaths() where path.lowercased().hasSuffix(".exr") {
            files[try SceneAsset.resolve(path, root: stage)] = .preserve
        }
        for file in models { try cookModel(file) }
        for (file, sky) in skies where files[file] == nil {
            if let data = panorama(sky) { try data.write(to: file, options: .atomic) }
        }
        for (file, use) in files where use != .preserve {
            let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
            if let data = try use.encode(bytes, limit: limit, loaded: loaded[file]) {
                try data.write(to: file, options: .atomic)
            }
        }
    }

    enum Sampling: Equatable {
        case color(Float), linear, preserve

        func merging(_ other: Self?) -> Self {
            guard let other else { return self }
            switch (self, other) {
            case (.color(let a), .color(let b)): return .color(max(a, b))
            case (.linear, .linear): return .linear
            default: return .preserve
            }
        }

        func encode(_ data: Data, limit: Int, loaded: Texture2D? = nil) throws -> Data? {
            let sRGB: Bool, cutoff: Float
            switch self {
            case .preserve: return nil
            case .linear: sRGB = false; cutoff = 0
            case .color(let value): sRGB = true; cutoff = value
            }
            let png = data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
            guard png || data.starts(with: [80, 51]) || data.starts(with: [80, 54]) else { return nil }
            // Skip decoding embedded PNGs that already fit. Registered surfaces
            // can use the mip chain the scene loader has already generated.
            if png && data.count >= 24 && data.withUnsafeBytes({ raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                return max(bytes.pngUInt32(16), bytes.pngUInt32(20)) <= limit
            }) { return nil }
            let texture = try loaded ?? Texture2D(data: data, sRGB: sRGB)
            guard let index = texture.levels.firstIndex(where: { max($0.width, $0.height) <= limit }),
                  index > 0 else { return nil }
            let level = texture.preservingCoverage(at: cutoff).levels[index]
            if png { return Texture2D(singleLevel: level).png(sRGB: sRGB) }

            // PPM stores untonemapped RGB. Keep data channels linear.
            var result = Data("P6\n\(level.width) \(level.height)\n255\n".utf8)
            result.reserveCapacity(result.count + level.count * 3)
            for i in 0..<level.count {
                let p = level[i]
                result.append(pngByte(p.x, sRGB: sRGB))
                result.append(pngByte(p.y, sRGB: sRGB))
                result.append(pngByte(p.z, sRGB: sRGB))
            }
            return result
        }
    }

    private func panorama(_ sky: Texture2D) -> Data? {
        guard sky.levels[0].height > limit, let level = sky.levels.first(where: { $0.height <= limit })
        else { return nil }
        let width = level.height * 2
        var pixels = [V3]()
        pixels.reserveCapacity(width * level.height)
        for y in 0..<level.height {
            for x in 0..<width {
                let i = y * level.width + x
                var p = level.pixels[i]
                // An odd source height leaves one extra column after halving.
                // Area-filter that column back into the exact 2:1 projection.
                if level.width > width {
                    p += (level.pixels[i + 1] - p) * (Float(x + 1) / Float(level.width))
                }
                pixels.append(V3(p.x, p.y, p.z))
            }
        }
        return HDRFrame(width: width, height: level.height, pixels: pixels).radiance()
    }
}
