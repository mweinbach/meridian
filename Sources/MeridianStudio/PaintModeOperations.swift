#if os(macOS)
import Foundation
import Meridian

/// Paint mode is a second client of the paint document functions: a new
/// document, a stroke, a layer edit and a flatten each make the same calls
/// and write the same files as paintSurface, paintStrokes and flattenPaint.
extension Editor {
    /// Paint mode, or nil once its object is gone, another mode took over or Play began.
    var painting: PaintMode? {
        guard let mode = paintMode, !playing, meshEdit == nil, poseMode == nil, weightPaint == nil, curveEdit == nil,
              game.entities[mode.entity] != nil else { return nil }
        return mode
    }

    /// The document paint mode has open.
    var openPaint: OpenPaint? {
        guard let name = painting?.document else { return nil }
        return paintBook.find(name, root: root)
    }

    /// Whether the selected object draws a mesh or model that can be painted.
    var canPaint: Bool {
        guard !playing, let item = entity else { return false }
        return game.model(item.mesh) != nil || game.mesh(item.mesh) != nil
    }

    func enterPaintMode() {
        guard canPaint, let item = entity else { return }
        focusViewport()
        finishGesture()
        leaveMeshEdit()
        if poseMode != nil { exitPoseMode() }
        if weightPaint != nil { leaveWeightPaint() }
        if curveEdit != nil { leaveCurveEdit() }
        if sculptMode != nil { leaveSculptMode() }
        if groomMode != nil { leaveGroomMode() }
        if tool == .sculpt { tool = .move }
        var mode = PaintMode(entity: item.id)
        mode.documents = paintDocuments(for: item.mesh)
        mode.draft.name = SurfacePaint.freeName(item.id.filter { $0.isLetter || $0.isNumber || "-_ .".contains($0) },
                                                taken: Set(paintDocumentNames()))
        paintMode = mode
        if let first = mode.documents.first { openPaintDocument(first) }
        watchPaint()
    }

    func leavePaintMode() {
        endPaintStroke()
        if let open = openPaint { savePaintCache(open) }
        paintMode = nil
    }

    func togglePaintMode() { if painting == nil { enterPaintMode() } else { leavePaintMode() } }

    func changePaint(_ update: (inout PaintMode) -> Void) {
        guard var mode = paintMode else { return }
        update(&mode)
        paintMode = mode
    }

    // MARK: Files

    /// The project's texture folder, where paintSurface keeps documents.
    private var paintBase: String {
        (try? GameProject(opening: root)).flatMap { try? $0.manifest.expand("@textures") } ?? "@textures"
    }

    func paintFolder(_ name: String) throws -> String {
        guard !name.isEmpty, name.utf8.count <= 128, !name.hasPrefix("."),
              name.allSatisfy({ $0.isLetter || $0.isNumber || "-_ .".contains($0) }) else {
            throw StudioError.message("A paint document name is 1...128 letters, digits, spaces, dots, dashes or underscores")
        }
        return paintBase + "/" + name
    }

    func readPaintFile(_ path: String, root: URL) -> Data? {
        guard let url = try? SceneAsset.resolve(path, root: root) else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    func writePaintFile(_ path: String, _ data: Data, root: URL) throws {
        let url = try SceneAsset.resolve(path, root: root)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Names of every paint document in the project's texture folder.
    func paintDocumentNames() -> [String] {
        (try? listedPaintDocuments()) ?? []
    }

    /// Save As must distinguish an empty texture folder from an unreadable one.
    func listedPaintDocuments() throws -> [String] {
        let folder = try SceneAsset.resolve(paintBase, root: root)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        return names.filter { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0 + "/paint.json").path) }.sorted()
    }

    /// Documents that paint a mesh or model, by name.
    func paintDocuments(for source: String) -> [String] {
        paintDocumentNames().filter { name in
            guard let folder = try? paintFolder(name), let data = readPaintFile(folder + "/paint.json", root: root),
                  let document = try? SurfacePaint.decode(data) else { return false }
            return document.source == source && document.name == name
        }
    }

    func paintMeshes(_ source: String, part: Int?) throws -> [(index: Int, mesh: Mesh)] {
        if let model = game.model(source) {
            guard let part else { return model.parts.enumerated().map { ($0.offset, $0.element.mesh) } }
            guard model.parts.indices.contains(part) else { throw StudioError.message("part must be in 0..<\(model.parts.count)") }
            return [(part, model.parts[part].mesh)]
        }
        guard let mesh = game.mesh(source) else { throw StudioError.message("No mesh or model named \(source)") }
        guard part == nil || part == 0 else { throw StudioError.message("part is only valid for model assets") }
        return [(0, mesh)]
    }

    private func loadPaint(_ name: String) throws -> OpenPaint {
        let folder = try paintFolder(name), root = root
        guard let bytes = readPaintFile(folder + "/paint.json", root: root) else {
            throw StudioError.message("No paint document named \(name)")
        }
        let document = try SurfacePaint.decode(bytes)
        guard document.name == name else { throw StudioError.message("\(folder)/paint.json holds the document \(document.name)") }
        let surface = try PaintSurface(parts: paintMeshes(document.source, part: document.part))
        let game = game
        let canvas = try SurfacePaintCanvas(document: document, surface: surface, textures: { game.texture($0) },
                                            files: { self.readPaintFile(folder + "/" + $0, root: root) })
        let open = try OpenPaint(name: name, folder: folder, root: root, source: document.source, canvas: canvas, bytes: bytes)
        paintBook.keep(open)
        return open
    }

    func openPaintDocument(_ name: String) {
        guard var mode = painting else { return }
        endPaintStroke()
        do {
            let open = try paintBook.find(name, root: root) ?? loadPaint(name)
            paintBook.keep(open)
            mode.document = name
            mode.layer = Self.paintTarget(open.canvas.document, keeping: mode.layer)
            mode.onMask = false
            if case .mask(let layer) = mode.shown, open.canvas.document.layer(layer) == nil { mode.shown = nil }
            open.display.show(mode.shown)
            paintMode = mode
        } catch { report(error) }
    }

    /// The layer to paint on: `keeping` while it is still a paint layer, else the topmost paint layer.
    static func paintTarget(_ document: SurfacePaint, keeping: String?) -> String? {
        if let keeping, document.layer(keeping) != nil { return keeping }
        return document.allLayers.last { $0.kind == .paint }?.name ?? document.allLayers.last?.name
    }

    /// Write the replay cache beside the document, so it opens without replaying strokes.
    func savePaintCache(_ open: OpenPaint) {
        do { try writePaintFile(open.folder + "/" + SurfacePaintCanvas.cacheFile, open.canvas.replayCache(), root: open.root) }
        catch { report(error) }
    }

    /// Write the caches of every open document; saving the scene does this.
    func savePaintCaches(missingOnly: Bool = false) {
        for open in paintBook.open where open.stroke == nil {
            if missingOnly, let file = try? SceneAsset.resolve(open.folder + "/" + SurfacePaintCanvas.cacheFile, root: open.root),
               FileManager.default.fileExists(atPath: file.path) { continue }
            savePaintCache(open)
        }
    }

    // MARK: New document

    /// Whether a mesh has a texture layout to paint into.
    static func hasLayout(_ mesh: Mesh) -> Bool {
        let uvs = mesh.vertices.map(\.uv)
        guard let first = uvs.first else { return false }
        return stride(from: 0, to: mesh.indices.count - 2, by: 3).contains { t in
            let a = uvs[Int(mesh.indices[t])], b = uvs[Int(mesh.indices[t + 1])], c = uvs[Int(mesh.indices[t + 2])]
            return abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) > 1e-10 && (a != first || b != first)
        }
    }

    /// Whether the selected object needs an unwrap before it can be painted.
    var paintNeedsUnwrap: Bool {
        guard let mode = painting, let item = game.entities[mode.entity],
              let meshes = try? paintMeshes(item.mesh, part: mode.draft.part) else { return false }
        return meshes.contains { !Self.hasLayout($0.mesh) }
    }

    /// Keep model layouts as scene recipes. A plain mesh can use a static GLB.
    private func unwrapForPaint(_ id: String) throws -> String {
        guard let item = game.entities[id] else { throw StudioError.message("\(id) is gone") }
        let source = item.mesh
        var key = source + "-unwrapped", n = 2
        while game.model(key) != nil || game.mesh(key) != nil { key = source + "-unwrapped-\(n)"; n += 1 }
        if let model = game.model(source) {
            let chosen = painting?.draft.part
            let indices = model.parts.indices.filter { index in
                (chosen == nil || chosen == index) && !Self.hasLayout(model.parts[index].mesh)
            }
            let recipe = try ShapeRecipe.unwrappedModel(source, parts: indices)
            edit("Unwrap \(id) for painting") { game in
                try game.modelShape(recipe, as: key)
                var copy = item
                copy.mesh = key
                try game.upsert(copy)
            }
            guard game.entities[id]?.mesh == key else { throw StudioError.message("Could not unwrap \(id)") }
            return key
        }
        let models = (try? GameProject(opening: root)).flatMap { try? $0.manifest.expand("@models") } ?? "@models"
        let path = models + "/" + key + ".glb", root = root
        guard let mesh = game.mesh(source) else { throw StudioError.message("No mesh named \(source)") }
        let unwrapped = [(try mesh.uvUnwrapped().mesh, Material(color: V3(repeating: 0.8)))]
        edit("Unwrap \(id) for painting") { game in
            try game.registerMeshParts(unwrapped, as: key, path: path, assetRoot: root) { data in
                try self.writePaintFile(path, data, root: root)
            }
            guard var entity = game.entities[id] else { return }
            entity.mesh = key
            try game.upsert(entity)
        }
        guard game.entities[id]?.mesh == key else { throw StudioError.message("Could not unwrap \(id)") }
        return key
    }

    /// Make the document the panel describes, unwrapping first when the
    /// object has no texture layout, and open it.
    func createPaintDocument() {
        guard var mode = painting, let item = game.entities[mode.entity] else { return }
        let draft = mode.draft
        do {
            let folder = try paintFolder(draft.name)
            guard readPaintFile(folder + "/paint.json", root: root) == nil else {
                throw StudioError.message("A paint document named \(draft.name) already exists")
            }
            guard game.texture(draft.name + "/color") == nil else {
                throw StudioError.message("The texture \(draft.name)/color already exists; choose another name")
            }
            let source = paintNeedsUnwrap ? try unwrapForPaint(item.id) : item.mesh
            let document = SurfacePaint(name: draft.name, source: source, part: draft.part, width: draft.size, height: draft.size,
                                        base: PaintValues(color: draft.color, roughness: draft.roughness, metallic: draft.metallic),
                                        layers: [PaintLayer(name: "Paint", kind: .paint)])
            try document.validate()
            let game = game, root = root
            let canvas = try SurfacePaintCanvas(document: document, surface: PaintSurface(parts: paintMeshes(source, part: draft.part)),
                                                textures: { game.texture($0) })
            let bytes = try canvas.document.encoded()
            try writePaintFile(folder + "/paint.json", bytes, root: root)
            paintBook.keep(try OpenPaint(name: draft.name, folder: folder, root: root, source: source, canvas: canvas, bytes: bytes))
            mode = painting ?? mode
            mode.documents = paintDocuments(for: source)
            paintMode = mode
            openPaintDocument(draft.name)
        } catch { report(error) }
    }

    // MARK: Strokes

    /// The surface under a view point, in the object's own space, facing the viewer.
    func paintHit(_ p: V2, view: ViewRays) -> PaintHit? {
        guard let mode = painting, let open = openPaint, let pose = Pose.world(mode.entity, in: game.entities) else { return nil }
        let inverse = pose.rotation.transposed
        let origin = V3(inverse(view.camera.position - pose.position) / pose.scale), direction = V3(inverse(view.ray(p)) / pose.scale)
        guard let hit = open.canvas.surfaceTree.raycast(from: origin, direction: direction) else { return nil }
        return PaintHit(point: hit.position, normal: dot(hit.normal, direction) > 0 ? -hit.normal : hit.normal)
    }

    /// Start a stroke under the pen. The stroke is one undo step when it ends.
    func beginPaintStroke(at hit: PaintHit, pressure: Float) {
        guard let mode = painting, let open = openPaint, open.stroke == nil, let layer = mode.layer else { return }
        let before = (revision: open.canvas.checkpoint(), bytes: open.bytes)
        let clone = mode.brush.tool == .clone ? mode.cloneSource.map { $0 - hit.point } : nil
        if mode.brush.tool == .clone, clone == nil {
            report(StudioError.message("Command-click the surface to choose where the clone brush copies from"))
            return
        }
        do {
            let stroke = try open.canvas.beginStroke(mode.brush.stroke(clone: clone, mask: mode.onMask), layer: layer, mask: mode.onMask)
            open.stroke = stroke
            open.before = before
            continuePaintStroke(at: hit, pressure: pressure)
        } catch { report(error) }
    }

    /// Add one pen sample, exactly as it arrived (or only once past `radius * spacing` in Dots mode), and show the tiles it changed.
    func continuePaintStroke(at hit: PaintHit, pressure: Float) {
        guard let open = openPaint, let stroke = open.stroke else { return }
        guard stroke.stroke.brush.samples.count < BrushStroke.maximumSamples else { return }
        if stroke.stroke.dots == true, let last = stroke.stroke.brush.samples.last {
            let step = stroke.stroke.brush.radius * stroke.stroke.brush.spacing
            guard length(hit.point - last.position) >= step else { return }
        }
        stroke.add(BrushSample(hit.point, normal: hit.normal, pressure: min(max(pressure, 0), 1)))
        open.display.update()
        invalidate()
    }

    func endPaintStroke() {
        guard let open = paintBook.open.first(where: { $0.stroke != nil }), let stroke = open.stroke, let before = open.before else { return }
        open.stroke = nil
        open.before = nil
        stroke.finish()
        recordPaint(open, before: before, label: "Paint stroke")
    }

    /// Write the document and keep the change as one undo step.
    func recordPaint(_ open: OpenPaint, before: (revision: PaintRevision, bytes: Data), label: String) {
        do {
            let bytes = try open.canvas.document.encoded()
            guard bytes != before.bytes else { return }
            try writePaintFile(open.folder + "/paint.json", bytes, root: open.root)
            open.bytes = bytes
            keepPaintStep(open, before: before, after: bytes, label: label)
        } catch { report(error) }
    }

    func keepPaintStep(_ open: OpenPaint, before: (revision: PaintRevision, bytes: Data), after bytes: Data, label: String,
                               coalesce: String? = nil) {
        let after = open.canvas.checkpoint()
        let step = PaintStep(name: open.name, before: before.bytes, after: bytes,
                             revisions: (before.revision, after), tileBytes: before.revision.bytes(notIn: after))
        record(HistoryRecord(label: label, change: .paint(step), before: editorState, after: editorState, coalesce: coalesce, time: Date()))
    }

    /// Undo or redo a paint step: swap the canvas's tiles back when it is the
    /// canvas the step was taken on, else rebuild from the document, then write it.
    func travelPaint(_ step: PaintStep, backwards: Bool) throws {
        let target = backwards ? step.before : step.after, expected = backwards ? step.after : step.before
        // History follows Save As, including steps for documents evicted from the paint book.
        let folder = try paintFolder(step.name), root = root
        guard readPaintFile(folder + "/paint.json", root: root) == expected else {
            throw StudioError.message("The layers in \(step.name) changed on disk. Reload them before undoing this edit.")
        }
        if let open = paintBook.find(step.name, root: root) {
            if open.stroke != nil, let before = open.before {
                _ = try? open.canvas.restore(before.revision)
                open.stroke = nil
                open.before = nil
            }
            let revision = step.revisions.map { backwards ? $0.before : $0.after }
            if open.bytes != expected || revision.map({ (try? open.canvas.restore($0)) == nil }) ?? true {
                _ = try open.canvas.update(SurfacePaint.decode(target)) { self.readPaintFile(folder + "/" + $0, root: root) }
            }
            open.bytes = target
            open.display.update()
            if var mode = paintMode, mode.document == step.name {
                mode.layer = Self.paintTarget(open.canvas.document, keeping: mode.layer)
                if case .mask(let layer) = mode.shown, open.canvas.document.layer(layer) == nil { mode.shown = nil; open.display.show(nil) }
                paintMode = mode
            }
        }
        try writePaintFile(folder + "/paint.json", target, root: root)
        invalidate()
    }

    /// Take in a document an agent changed on disk, as one undo step, without reloading anything else.
    func syncPaint() {
        guard let open = openPaint, open.stroke == nil,
              let data = readPaintFile(open.folder + "/paint.json", root: open.root), data != open.bytes,
              let document = try? SurfacePaint.decode(data) else { return }
        let before = (revision: open.canvas.checkpoint(), bytes: open.bytes)
        do {
            _ = try open.canvas.update(document) { self.readPaintFile(open.folder + "/" + $0, root: open.root) }
        } catch {
            // A document the canvas cannot take in place, such as a new size, is opened afresh.
            paintBook.drop(open.name, root: open.root)
            openPaintDocument(open.name)
            return
        }
        open.bytes = data
        open.display.update()
        keepPaintStep(open, before: before, after: data, label: "Agent paint")
        changePaint { $0.layer = Self.paintTarget(document, keeping: $0.layer) }
        invalidate()
    }

    /// Look for an agent's edits a few times a second while paint mode is on.
    private func watchPaint() {
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.paintMode != nil else { return }
                self.syncPaint()
            }
        }
    }

    // MARK: Picking and brush keys

    /// Take the values the finished maps show under a point into the brush.
    func pickPaint(at hit: PaintHit) {
        guard let open = openPaint, let values = open.canvas.shownValues(at: hit.point) else { return }
        changePaint {
            $0.brush.pick(values)
            $0.picking = false
        }
    }

    /// Radius steps for [ and ], strength steps with Shift.
    func stepPaintBrush(up: Bool, strength: Bool) {
        changePaint { mode in
            if strength { mode.brush.strength = min(1, max(0.01, mode.brush.strength + (up ? 0.05 : -0.05))) }
            else { mode.brush.radius = min(PaintBrush.radii.upperBound, max(PaintBrush.radii.lowerBound, mode.brush.radius * (up ? 1.25 : 0.8))) }
        }
    }

    /// Key handling in paint mode. Returns false for keys it leaves alone.
    func paintKey(code: UInt16, shift: Bool, repeating: Bool, cursor: V2, view: ViewRays) -> Bool {
        guard let mode = painting else { return false }
        switch code {
        case 53:
            if mode.adjust != nil { changePaint { $0.brush = Self.unadjusted($0); $0.adjust = nil } }
            else if mode.picking { changePaint { $0.picking = false } }
            else { leavePaintMode() }
        case 33, 30: stepPaintBrush(up: code == 30, strength: shift)
        case 3:
            // F: hold and move the pointer to change the radius, with Shift the strength.
            guard !repeating, mode.adjust == nil else { return true }
            let kind: PaintAdjust.Kind = shift ? .strength : .radius
            changePaint {
                $0.adjust = PaintAdjust(kind: kind, start: cursor, value: kind == .radius ? $0.brush.radius : $0.brush.strength,
                                        hit: self.paintHit(cursor, view: view) ?? $0.hover)
            }
        case 34:
            if let hit = paintHit(cursor, view: view) { pickPaint(at: hit) }
        case 14:
            guard !repeating else { return true }
            changePaint { $0.brush.tool = $0.brush.tool == .erase ? .paint : .erase }
        default: return false
        }
        invalidate()
        return true
    }

    func paintKeyUp(code: UInt16) -> Bool {
        guard painting?.adjust != nil, code == 3 else { return false }
        changePaint { $0.adjust = nil }
        return true
    }

    private static func unadjusted(_ mode: PaintMode) -> PaintBrush {
        var brush = mode.brush
        if let adjust = mode.adjust {
            if adjust.kind == .radius { brush.radius = adjust.value } else { brush.strength = adjust.value }
        }
        return brush
    }
}
#endif
