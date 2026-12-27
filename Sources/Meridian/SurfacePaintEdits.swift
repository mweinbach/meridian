import Foundation

/// Edits of a paint document's layer stack. The paintSurface operation and
/// Studio's layer panel both make their changes through these, then hand
/// the document to `SurfacePaintCanvas.update`.
extension SurfacePaint {
    /// Remove a layer from wherever it sits and return it, or nil when no layer has the name.
    @discardableResult
    public mutating func removeLayer(_ name: String) -> PaintLayer? {
        func take(_ layers: inout [PaintLayer]) -> PaintLayer? {
            if let i = layers.firstIndex(where: { $0.name == name }) { return layers.remove(at: i) }
            for i in layers.indices where layers[i].layers != nil {
                if let found = take(&layers[i].layers!) { return found }
            }
            return nil
        }
        return take(&layers)
    }

    /// Put `layer` in place of the layer of the same name. Painted content
    /// the new definition leaves out, strokes, pixels, children and mask
    /// strokes, is kept from the old one.
    public mutating func replaceLayer(_ layer: PaintLayer) throws {
        guard let old = self.layer(layer.name) else { throw ModelingError("No layer named \(layer.name)") }
        var kept = layer
        if layer.kind == .paint, old.kind == .paint, layer.strokes == nil, layer.pixels == nil {
            kept.strokes = old.strokes
            kept.pixels = old.pixels
        }
        if layer.kind == .group, old.kind == .group, layer.layers == nil { kept.layers = old.layers }
        if var mask = kept.mask, let before = old.mask, mask.strokes == nil, mask.pixels == nil {
            mask.strokes = before.strokes
            mask.pixels = before.pixels
            kept.mask = mask
        }
        try update(layer.name) { $0 = kept }
    }

    /// Add layers on top of the stack, or on top of a group's layers.
    public mutating func addLayers(_ added: [PaintLayer], group: String? = nil) throws {
        guard let group else {
            layers += added
            return
        }
        guard layer(group)?.kind == .group else { throw ModelingError("No group named \(group)") }
        try update(group) { $0.layers = ($0.layers ?? []) + added }
    }

    /// Move a layer to an index of the stack, bottom first, or of a group's layers.
    public mutating func moveLayer(_ name: String, to index: Int, group: String? = nil) throws {
        var changed = self
        guard let moved = changed.removeLayer(name) else { throw ModelingError("No layer named \(name)") }
        func insert(_ list: inout [PaintLayer]) throws {
            guard (0...list.count).contains(index) else { throw ModelingError("index must be 0...\(list.count)") }
            list.insert(moved, at: index)
        }
        if let group {
            guard changed.layer(group)?.kind == .group else { throw ModelingError("No group named \(group)") }
            try changed.update(group) { g in
                var list = g.layers ?? []
                try insert(&list)
                g.layers = list
            }
        } else { try insert(&changed.layers) }
        self = changed
    }

    /// Give a layer a new name. The canvas lays its strokes again on the next update.
    public mutating func renameLayer(_ name: String, to newName: String) throws {
        guard layer(newName) == nil else { throw ModelingError("A layer is already named \(newName)") }
        try update(name) { $0.name = newName }
    }

    /// Copy a layer, children and painted content included, and put the
    /// copy just above it. Copies inside a group are renamed too. Returns the copy's name.
    @discardableResult
    public mutating func duplicateLayer(_ name: String) throws -> String {
        guard let original = layer(name), let path = path(of: name) else { throw ModelingError("No layer named \(name)") }
        var taken = Set(allLayers.map(\.name))
        func renamed(_ layer: PaintLayer) -> PaintLayer {
            var copy = layer
            copy.name = Self.freeName(layer.name + " copy", taken: taken)
            taken.insert(copy.name)
            copy.layers = layer.layers?.map(renamed)
            return copy
        }
        let copy = renamed(original)
        func insert(_ list: inout [PaintLayer], _ rest: ArraySlice<Int>) {
            let i = rest.first!
            if rest.count == 1 { list.insert(copy, at: i + 1) } else {
                var children = list[i].layers ?? []
                insert(&children, rest.dropFirst())
                list[i].layers = children
            }
        }
        insert(&layers, path[...])
        return copy.name
    }

    /// A layer name not yet in use: `base`, else `base 2`, `base 3` and on.
    public func freeLayerName(_ base: String) -> String { Self.freeName(base, taken: Set(allLayers.map(\.name))) }

    /// `base`, else `base 2`, `base 3` and on: the first not in `taken`.
    public static func freeName(_ base: String, taken: Set<String>) -> String {
        let stem = String(base.prefix(56))
        if !taken.contains(stem) { return stem }
        var n = 2
        while taken.contains("\(stem) \(n)") { n += 1 }
        return "\(stem) \(n)"
    }
}

extension SurfacePaintCanvas {
    /// Everything flattening writes beside the document, by file name:
    /// the `.tiles` of the named layers, each map as `<map>.png` and the
    /// replay cache. The document then names the tiles in place of those layers' strokes.
    public func flattenOutputs(_ names: [String]) throws -> [String: Data] {
        var files = names.isEmpty ? [:] : try flatten(names)
        for (map, data) in maps() { files[map + ".png"] = data }
        files[Self.cacheFile] = replayCache()
        return files
    }
}

extension Game {
    /// Save As can move the same registered paint maps to another project's
    /// texture folder. Keep the decoded textures and all their metadata.
    package func relocatePaintMaps(_ paths: [String: String]) {
        for (key, path) in paths {
            guard let asset = assets.files[key] else { continue }
            assets.files[key] = SceneAsset(kind: asset.kind, path: path, surface: asset.surface,
                                           physicalMaterial: asset.physicalMaterial, recipe: asset.recipe)
        }
    }

    /// The asset kind each map of a paint document registers as.
    public static let paintMapKinds = ["color": "texture", "normal": "normal", "orm": "orm", "height": "height", "emission": "texture"]

    /// Register the flattened maps of a paint document, written as
    /// `<folder>/<map>.png`, under `<name>/<map>`. Returns the keys and their paths.
    @discardableResult
    public func registerPaintMaps(_ maps: [String], name: String, folder: String, assetRoot: URL) throws -> [String: String] {
        var registered: [String: String] = [:]
        for map in maps.sorted() {
            guard let kind = Self.paintMapKinds[map] else { throw ModelingError("A paint document has no map named \(map)") }
            let key = name + "/" + map, path = folder + "/" + map + ".png"
            try register(SceneAsset(kind: kind, path: path), as: key, assetRoot: assetRoot)
            registered[key] = path
        }
        return registered
    }
}
