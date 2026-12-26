import Foundation

/// All maps of a material share a grid. Tile 1001 is at the lower left in
/// USD, while image storage starts at the top. Preserve gaps in the numbering.
struct USDUDIM {
    let columns, rows: Int
    let paths: Set<String>
    let tiles: [String: [Int: String]]

    init?(_ material: USDPrim, source: USDSource) {
        var paths = Set<String>()
        for (key, _) in material.attributes where key.hasPrefix("meridian:") && key.hasSuffix("Map") {
            if let file = source.value(material, key)?.text { paths.insert(file) }
        }
        if let shader = USDImportMaterial.surface(material, source: source) {
            for key in shader.attributes.keys {
                guard let node = source.source(shader, key)?.prim,
                      let file = source.value(node, "inputs:file")?.text else { continue }
                paths.insert(file)
            }
        }
        var found: [String: [Int: String]] = [:]
        var width = 1, height = 1
        for pattern in paths where pattern.contains("<UDIM>") {
            let parts = pattern.components(separatedBy: "<UDIM>")
            guard parts.count == 2 else { continue }
            for file in source.assets.siblings(of: pattern) {
                guard file.hasPrefix(parts[0]), file.hasSuffix(parts[1]),
                      file.count == parts[0].count + 4 + parts[1].count,
                      let number = Int(file.dropFirst(parts[0].count).prefix(4)), (1001...1999).contains(number) else { continue }
                let tile = number - 1001
                width = max(width, tile % 10 + 1)
                height = max(height, tile / 10 + 1)
                found[pattern, default: [:]][tile] = file
            }
        }
        guard !found.isEmpty else { return nil }
        self.paths = paths
        columns = width
        rows = height
        tiles = found
    }

    /// Build one channel at a time, holding just the destination and a single
    /// decoded tile. Ordinary maps repeat over every cell of the same grid.
    func image(_ file: String, assets: USDAssets, warnings: inout [String]) -> Data? {
        let tiled = tiles[file]
        let paths = tiled ?? [0: file]
        var width = 0, height = 0
        var pixels: [SIMD4<UInt8>] = []
        var loaded = 0
        for (tile, path) in paths.sorted(by: { $0.key < $1.key }) {
            guard let data = assets.read(path), let texture = try? Texture2D(data: data, sRGB: false) else {
                warnings.append("Missing or unreadable texture \(path) in UDIM layout")
                continue
            }
            let level = texture.levels[0]
            if pixels.isEmpty {
                width = level.width
                height = level.height
                while width * columns > 16384 || height * rows > 16384 || width * height * columns * rows > 16_777_216 {
                    width = max(1, width / 2)
                    height = max(1, height / 2)
                }
                if width < level.width || height < level.height {
                    warnings.append("\(file): UDIM tiles reduced to \(width) × \(height) to fit the atlas")
                }
                pixels = Array(repeating: .zero, count: width * height * columns * rows)
            }
            let base = texture.levels.first { $0.width <= width && $0.height <= height } ?? level
            let cells = tiled == nil ? (0..<(columns * rows)) : (tile..<(tile + 1))
            for cell in cells {
                let left = (cell % columns) * width
                let top = (rows - 1 - cell / (tiled == nil ? columns : 10)) * height
                for y in 0..<height {
                    let row = (top + y) * width * columns + left
                    for x in 0..<width {
                        let i = (y * base.height / height) * base.width + (x * base.width / width)
                        pixels[row + x] = Texture2D.Level.encoded(base[i], sRGB: false)
                    }
                }
            }
            loaded += 1
        }
        guard loaded > 0 else { return nil }
        if tiled != nil, loaded < rows * columns {
            warnings.append("\(file): \(rows * columns - loaded) missing UDIM tiles in \(columns) × \(rows) atlas left transparent")
        }
        let base = Texture2D.Level(validatedWidth: columns * width, height: rows * height, storage: .rgba8(pixels, sRGB: false))
        return Texture2D(singleLevel: base).png(sRGB: false)
    }
}

extension USDSource {
    func binding(_ prim: USDPrim) -> String? {
        var node: USDPrim? = prim
        while let p = node {
            if let target = p.relationships["material:binding"]?.first, layer.index[target] != nil { return target }
            node = p.parent
        }
        return nil
    }

    /// Use the same grid for OBJ and rig UVs, including indexed face corners.
    func uvScale(_ mesh: USDPrim) -> SIMD2<Double> {
        guard let path = binding(mesh), let layout = layouts[path] else { return SIMD2(repeating: 1) }
        return SIMD2(1 / Double(layout.columns), 1 / Double(layout.rows))
    }
}
