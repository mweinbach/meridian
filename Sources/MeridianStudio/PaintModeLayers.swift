#if os(macOS)
import Foundation
import Meridian

extension SurfacePaint {
    /// The group holding a layer, nil at the top level, and its index among its siblings, bottom first.
    func place(of name: String) -> (group: String?, index: Int, siblings: Int)? {
        func find(_ layers: [PaintLayer], _ group: String?) -> (String?, Int, Int)? {
            for (i, layer) in layers.enumerated() {
                if layer.name == name { return (group, i, layers.count) }
                if let found = find(layer.layers ?? [], layer.name) { return found }
            }
            return nil
        }
        return find(layers, nil).map { (group: $0.0, index: $0.1, siblings: $0.2) }
    }

    /// Every layer top first, with its depth in the group tree, as the layer list shows them.
    var listed: [(layer: PaintLayer, depth: Int)] {
        func walk(_ layers: [PaintLayer], _ depth: Int) -> [(layer: PaintLayer, depth: Int)] {
            layers.reversed().flatMap { [($0, depth)] + walk($0.layers ?? [], depth + 1) }
        }
        return walk(layers, 0)
    }
}

/// Layer edits in paint mode. Each makes one change to the document, as
/// paintSurface's add, remove, replace and move do, lets the canvas take it
/// in, writes the document and keeps one undo step.
extension Editor {
    var paintDocument: SurfacePaint? { openPaint?.canvas.document }

    func editPaintDocument(_ label: String, coalesce: String? = nil, _ change: (inout SurfacePaint) throws -> Void) {
        guard let open = openPaint, open.stroke == nil else { return }
        var document = open.canvas.document
        do {
            try change(&document)
            try commitPaintDocument(document, to: open, label: label, coalesce: coalesce)
        } catch { report(error) }
    }

    func commitPaintDocument(_ document: SurfacePaint, to open: OpenPaint, label: String, coalesce: String? = nil) throws {
        try document.validate()
        guard document != open.canvas.document else { return }
        let before = (revision: open.canvas.checkpoint(), bytes: open.bytes)
        let bytes = try document.encoded()
        do {
            _ = try open.canvas.update(document) { self.readPaintFile(open.folder + "/" + $0, root: open.root) }
            try writePaintFile(open.folder + "/paint.json", bytes, root: open.root)
        } catch {
            _ = try open.canvas.restore(before.revision)
            throw error
        }
        open.display.update()
        open.bytes = bytes
        keepPaintStep(open, before: before, after: bytes, label: label, coalesce: coalesce)
        changePaint { mode in
            mode.layer = Self.paintTarget(document, keeping: mode.layer)
            if case .mask(let layer) = mode.shown, document.layer(layer)?.mask == nil {
                mode.shown = nil
                open.display.show(nil)
            }
            if let layer = mode.layer, document.layer(layer)?.mask == nil { mode.onMask = false }
        }
        invalidate()
    }

    /// Change one layer's settings; its strokes, pixels, children and painted mask stay.
    func changePaintLayer(_ name: String, _ label: String, coalesce: String? = nil, _ change: (inout PaintLayer) -> Void) {
        editPaintDocument(label, coalesce: coalesce.map { "paint " + name + " " + $0 }) { document in
            guard var layer = document.layer(name) else { throw StudioError.message("No layer named \(name)") }
            change(&layer)
            try document.replaceLayer(layer)
        }
    }

    /// Add a layer above the target, in the target's group or inside it when it is a group.
    func addPaintLayer(_ kind: PaintLayer.Kind) {
        guard let document = paintDocument else { return }
        let target = painting?.layer.flatMap { document.layer($0) }
        let group = target?.kind == .group ? target?.name : target.flatMap { document.place(of: $0.name)?.group }
        let base = kind == .paint ? "Paint" : kind == .fill ? "Fill" : "Group"
        let name = document.freeLayerName(base)
        var layer = PaintLayer(name: name, kind: kind)
        if kind == .fill {
            let brush = painting?.brush ?? PaintBrush()
            layer.fill = PaintFill(values: PaintValues(color: brush.color, roughness: brush.roughness))
        }
        if kind == .group { layer.layers = [] }
        editPaintDocument("Add \(name)") { document in
            try document.addLayers([layer], group: group)
            if let target, target.kind != .group, let place = document.place(of: target.name), let mine = document.place(of: name),
               place.group == mine.group {
                try document.moveLayer(name, to: place.index + 1, group: group)
            }
        }
        changePaint { $0.layer = name; $0.onMask = false }
    }

    func duplicatePaintLayer(_ name: String) {
        var copy: String?
        editPaintDocument("Duplicate \(name)") { copy = try $0.duplicateLayer(name) }
        if let copy { changePaint { $0.layer = copy } }
    }

    func deletePaintLayer(_ name: String) {
        editPaintDocument("Delete \(name)") { document in
            guard document.removeLayer(name) != nil else { throw StudioError.message("No layer named \(name)") }
        }
    }

    func renamePaintLayer(_ name: String, to new: String) {
        let trimmed = new.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != name else { return }
        editPaintDocument("Rename \(name)") { try $0.renameLayer(name, to: trimmed) }
        changePaint { if $0.layer == name { $0.layer = trimmed } }
    }

    /// Move a layer one place up (toward the top of the list) or down among its siblings.
    func stepPaintLayer(_ name: String, up: Bool) {
        guard let place = paintDocument?.place(of: name) else { return }
        let index = place.index + (up ? 1 : -1)
        guard (0..<place.siblings).contains(index) else { return }
        editPaintDocument("Move \(name)") { try $0.moveLayer(name, to: index, group: place.group) }
    }

    /// Drop a dragged layer where another sits: into it when it is a group, else just above it.
    func dropPaintLayer(_ name: String, onto target: String) {
        guard name != target, let document = paintDocument, let over = document.layer(target) else { return }
        editPaintDocument("Move \(name)") { document in
            if over.kind == .group {
                try document.moveLayer(name, to: over.layers?.count ?? 0, group: target)
            } else {
                guard let place = document.place(of: target) else { return }
                let mine = document.place(of: name)
                let index = mine?.group == place.group && (mine?.index ?? 0) < place.index ? place.index : place.index + 1
                try document.moveLayer(name, to: min(index, place.siblings - (mine?.group == place.group ? 1 : 0)), group: place.group)
            }
        }
    }

    /// Bake layers' strokes into tiles, and write and register the maps, as flattenPaint does. No layers writes only the maps.
    func flattenPaint(_ layers: [String]) {
        guard let open = openPaint, open.stroke == nil else { return }
        let before = (revision: open.canvas.checkpoint(), bytes: open.bytes)
        do {
            let files = try open.canvas.flattenOutputs(layers)
            for name in files.keys.sorted() { try writePaintFile(open.folder + "/" + name, files[name]!, root: open.root) }
            recordPaint(open, before: before, label: layers.isEmpty ? "Write paint maps" : "Flatten " + layers.joined(separator: ", "))
            let maps = files.keys.filter { $0.hasSuffix(".png") }.map { String($0.dropLast(4)) }, root = root
            edit("Register \(open.name) maps") { try $0.registerPaintMaps(maps, name: open.name, folder: open.folder, assetRoot: root) }
            invalidate()
        } catch { report(error) }
    }

    /// Draw the object with the document's registered maps once paint mode closes.
    func usePaintMaps() {
        guard let mode = painting, let open = openPaint, game.texture(open.name + "/color") != nil else { return }
        edit("Use \(open.name) maps") { game in
            guard var item = game.entities[mode.entity] else { return }
            item.useTextureSet(open.name, emission: game.texture(open.name + "/emission") != nil)
            try game.upsert(item)
        }
    }

    // MARK: Lists the panel offers

    /// Project textures a stamp can use.
    var paintTextureKeys: [String] {
        game.meridianAssets.filter { $0.value.kind == "texture" }.keys.sorted()
    }

    /// Registered texture sets a fill can use.
    var paintMaterialSets: [String] {
        game.meridianAssets.keys.filter { $0.hasSuffix("/color") }.map { String($0.dropLast(6)) }.sorted()
    }
}
#endif
