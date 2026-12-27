#if os(macOS)
import Foundation
import Meridian

/// Groom mode drives `GroomSession` and `HairGroom.applying(_:on:)` with the
/// same `GroomStroke` data as `groomStrokes`, saving canonical `.groom.json`
/// bytes on every finished stroke and syncing edits written by an agent.
extension Editor {
    /// Active groom mode, or nil once the groom entity disappears, another mode
    /// takes over, or Play begins.
    var grooming: GroomMode? {
        guard let mode = groomMode, !playing, meshEdit == nil, poseMode == nil, weightPaint == nil,
              curveEdit == nil, sculptMode == nil, paintMode == nil,
              let item = game.entities[mode.entity], item.mesh == mode.name,
              game.groom(mode.name) != nil else { return nil }
        return mode
    }

    /// Resolve which groom entity (if any) the current selection owns.
    func groomTargetsForSelection() -> (groomEntity: String, surfaceEntity: String?, candidates: [String])? {
        guard let item = entity else { return nil }
        if game.groom(item.mesh) != nil {
            let parent = item.parent.flatMap { id -> String? in
                guard let p = game.entities[id], isGroomSurfaceAsset(p.mesh) else { return nil }
                return id
            }
            return (item.id, parent, [item.id])
        }
        let children = game.entities.values
            .filter { $0.parent == item.id && game.groom($0.mesh) != nil }
            .map(\.id)
            .sorted()
        if let first = children.first {
            return (first, isGroomSurfaceAsset(item.mesh) ? item.id : nil, children)
        }
        let bound = game.entities.values
            .filter { child in
                guard let g = game.groom(child.mesh) else { return false }
                return g.surface == item.mesh
            }
            .map(\.id)
            .sorted()
        if let first = bound.first {
            return (first, isGroomSurfaceAsset(item.mesh) ? item.id : nil, bound)
        }
        return nil
    }

    private func isGroomSurfaceAsset(_ key: String) -> Bool {
        guard game.groom(key) == nil else { return false }
        if let shape = game.shapes[key], shape.kind == "hair" { return false }
        return game.sculpt(key) != nil || game.model(key) != nil || game.shapes[key] != nil || game.mesh(key) != nil
    }

    /// All non-groom geometry asset keys that can serve as a groom surface.
    var groomSurfaceKeys: [String] {
        var keys = Set<String>()
        for k in game.sculpts.keys { keys.insert(k) }
        for k in game.shapes.keys where game.shapes[k]?.kind != "hair" { keys.insert(k) }
        for (k, asset) in game.meridianAssets where asset.kind == "mesh" || asset.kind == "model" { keys.insert(k) }
        for e in game.entities.values where isGroomSurfaceAsset(e.mesh) { keys.insert(e.mesh) }
        return keys.sorted()
    }

    var canGroom: Bool { !playing && groomTargetsForSelection() != nil }

    func enterGroomMode() {
        guard let target = groomTargetsForSelection() else { return }
        focusViewport()
        finishGesture()
        leaveMeshEdit()
        if poseMode != nil { exitPoseMode() }
        if weightPaint != nil { leaveWeightPaint() }
        if curveEdit != nil { leaveCurveEdit() }
        if sculptMode != nil { leaveSculptMode() }
        if paintMode != nil { leavePaintMode() }
        if tool == .sculpt { tool = .move }
        openGroomEntity(target.groomEntity, surfaceEntity: target.surfaceEntity, candidates: target.candidates)
        watchGroom()
    }

    func switchGroomEntity(_ id: String) {
        guard let mode = grooming, mode.candidates.contains(id) else { return }
        endGroomStroke()
        clearGroomPresentation()
        openGroomEntity(id, surfaceEntity: mode.surfaceEntity, candidates: mode.candidates)
    }

    private func openGroomEntity(_ entityId: String, surfaceEntity: String?, candidates: [String]) {
        guard let item = game.entities[entityId], let groom = game.groom(item.mesh) else { return }
        let name = item.mesh
        let path = game.meridianAssets[name]?.path ?? ("Models/" + name + ".groom.json")
        let surfaceKey: String? = groom.surface
            ?? surfaceEntity.flatMap { game.entities[$0]?.mesh }
            ?? item.parent.flatMap { id -> String? in
                guard let m = game.entities[id]?.mesh, isGroomSurfaceAsset(m) else { return nil }
                return m
            }
        let surface = makeGroomSurface(key: surfaceKey)
        let bytes = (try? groom.encoded()) ?? Data()
        let extent = groom.bounds.map { ($0.high - $0.low).max() } ?? 0.5
        var brush = groomMode?.brush ?? GroomBrush()
        if groomMode == nil {
            brush.radius = min(GroomBrush.radii.upperBound, max(GroomBrush.radii.lowerBound, extent * 0.12))
            brush.amount = max(0.002, extent * 0.05)
        }
        groomBench = GroomBench(name: name, entity: entityId, path: path, root: root,
                                surfaceKey: surfaceKey, surface: surface, bytes: bytes)
        groomMode = GroomMode(entity: entityId, name: name, surfaceEntity: surfaceEntity,
                              surfaceKey: surfaceKey, candidates: candidates, brush: brush)
        invalidate()
    }

    func leaveGroomMode() {
        endGroomStroke()
        clearGroomPresentation()
        groomBench = nil
        groomMode = nil
        invalidate()
    }

    func toggleGroomMode() {
        if grooming == nil { enterGroomMode() } else { leaveGroomMode() }
    }

    func changeGroom(_ update: (inout GroomMode) -> Void) {
        guard var mode = groomMode else { return }
        update(&mode)
        groomMode = mode
    }

    func setGroomSurface(_ key: String?) {
        guard let bench = groomBench else { return }
        endGroomStroke()
        bench.surfaceKey = key
        bench.surface = makeGroomSurface(key: key)
        changeGroom { $0.surfaceKey = key }
    }

    private func makeGroomSurface(key: String?) -> GroomSurface {
        guard let key else { return GroomSurface(SurfaceTree(positions: [], triangles: [])) }
        if let sculpt = game.sculpt(key) { return GroomSurface(sculpt) }
        if let model = game.model(key) { return GroomSurface(model.parts.map(\.mesh)) }
        if let shape = game.shapes[key], shape.kind != "hair", let poly = try? game.shapePolygons(key) {
            return GroomSurface(poly)
        }
        if let mesh = game.mesh(key) { return GroomSurface(mesh) }
        return GroomSurface(SurfaceTree(positions: [], triangles: []))
    }

    // MARK: Files

    private func readGroomFile(_ path: String, root: URL) -> Data? {
        guard let url = try? SceneAsset.resolve(path, root: root) else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    private func writeGroomFile(_ path: String, _ data: Data, root: URL) throws {
        let url = try SceneAsset.resolve(path, root: root)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    // MARK: Picking and view conversion

    private func groomLocalRay(_ p: V2, view: ViewRays, entity id: String) -> (origin: V3, direction: V3)? {
        guard let pose = Pose.world(id, in: game.entities) else { return nil }
        let inverse = pose.rotation.transposed
        let origin = V3(inverse(view.origin(p) - pose.position) / pose.scale)
        let direction = normalized(V3(inverse(view.ray(p)) / pose.scale))
        guard direction != .zero else { return nil }
        return (origin, direction)
    }

    /// Build an `InspectionView` whose eye equals the viewport camera in groom local space.
    private func groomCutView(from view: ViewRays, entity id: String) -> InspectionView? {
        guard let pose = Pose.world(id, in: game.entities) else { return nil }
        let inverse = pose.rotation.transposed
        let localEye = V3(inverse(view.camera.position - pose.position) / pose.scale)
        let forward = normalized(V3(inverse(D3(view.camera.forward)) / pose.scale))
        guard forward != .zero else { return nil }
        let w = max(1, min(8192, Int(view.size.x.rounded())))
        let h = max(1, min(8192, Int(view.size.y.rounded())))
        let yaw = atan2f(forward.x, -forward.z)
        let pitch = asinf(min(1, max(-1, forward.y)))
        let distance = Float(2.24 * max(1, Double(h) / Double(w)))
        let cam = Camera(yaw: yaw, pitch: pitch, fovY: 0.56)
        let target = localEye + cam.forward * distance
        let scale = V3(inverse(D3(view.camera.up)) / pose.scale)
        let span = view.camera.orthographicHeight.map { $0 * length(scale) }
        let iv = InspectionView(yaw: yaw, pitch: pitch, target: target, size: 1, zoom: 1,
                                width: w, height: h, orthographicHeight: span)
        return (try? iv.validate()) != nil ? iv : nil
    }

    /// Raycast the groom surface, falling back to a camera-facing plane through
    /// the groom bounds center so hair protruding past the scalp can be brushed.
    func groomHit(_ p: V2, view: ViewRays) -> GroomHit? {
        guard let mode = grooming, let bench = groomBench,
              let ray = groomLocalRay(p, view: view, entity: mode.entity) else { return nil }
        if !bench.surface.isEmpty, let hit = bench.surface.tree.raycast(from: ray.origin, direction: ray.direction) {
            let n = bench.surface.normal(at: hit)
            return GroomHit(point: hit.position, normal: dot(n, ray.direction) > 0 ? -n : n, onSurface: true)
        }
        guard mode.brush.tool != .add, let bounds = game.groom(mode.name)?.bounds else { return nil }
        let center = (bounds.low + bounds.high) * 0.5
        let t = dot(center - ray.origin, ray.direction)
        guard t > 0 else { return nil }
        return GroomHit(point: ray.origin + ray.direction * t, normal: -ray.direction, onSurface: false)
    }

    // MARK: Strokes

    func beginGroomStroke(at hit: GroomHit, view: ViewRays, pressure: Float) {
        guard let mode = grooming, let bench = groomBench, bench.session == nil,
              let groom = game.groom(mode.name) else { return }
        if mode.brush.tool == .add, bench.surface.isEmpty {
            report(StudioError.message("Choose a surface mesh before adding guides"))
            return
        }
        do {
            let beforeBytes = try groom.encoded()
            let cutView = mode.brush.tool == .cut ? groomCutView(from: view, entity: mode.entity) : nil
            let stroke = mode.brush.stroke(view: cutView)
            bench.session = try GroomSession(groom, stroke: stroke, on: bench.surface)
            bench.recordedSamples = []
            bench.beforeBytes = beforeBytes
            continueGroomStroke(at: hit, pressure: pressure)
        } catch {
            bench.session = nil
            bench.beforeBytes = nil
            report(error)
        }
    }

    func continueGroomStroke(at hit: GroomHit, pressure: Float) {
        guard let bench = groomBench, var session = bench.session else { return }
        guard bench.recordedSamples.count < BrushStroke.maximumSamples else { return }
        let sample = BrushSample(hit.point, normal: hit.normal, pressure: min(max(pressure, 0), 1))
        bench.recordedSamples.append(sample)
        session.add(sample)
        bench.session = session
        bench.previewMesh = try? session.previewGroom.build()
        invalidate()
    }

    func endGroomStroke() {
        guard let bench = groomBench, let session = bench.session, let beforeBytes = bench.beforeBytes else { return }
        let recorded = bench.recordedSamples
        bench.session = nil
        bench.recordedSamples = []
        bench.beforeBytes = nil
        bench.previewMesh = nil
        if let presented = bench.presented {
            for shown in [game, stage?.game].compactMap({ $0 }) { shown.present(nil, for: presented) }
            bench.presented = nil
        }
        do {
            let result = try session.finish()
            var fullStroke = session.stroke
            fullStroke.brush.samples = recorded
            bench.lastStroke = fullStroke
            guard result.changed else {
                invalidate()
                return
            }
            var next = result.groom
            if next.surface == nil, let key = bench.surfaceKey { next.surface = key }
            let afterBytes = try next.encoded()
            guard afterBytes != beforeBytes else {
                invalidate()
                return
            }
            try game.setGroom(next, named: bench.name)
            try writeGroomFile(bench.path, afterBytes, root: bench.root)
            bench.bytes = afterBytes
            if session.stroke.tool == .add {
                changeGroom { $0.brush.seed &+= 1 }
            }
            let step = GroomStep(name: bench.name, path: bench.path, root: bench.root, before: beforeBytes, after: afterBytes)
            record(HistoryRecord(label: "Groom \(session.stroke.tool.rawValue)", change: .groom(step),
                                 before: editorState, after: editorState, coalesce: nil, time: Date()))
        } catch {
            report(error)
        }
        invalidate()
    }

    /// Undo or redo a groom stroke, restoring both the in-memory asset and its `.groom.json` file.
    func travelGroom(_ step: GroomStep, backwards: Bool) throws {
        if let bench = groomBench, bench.name == step.name, bench.session != nil {
            bench.session = nil
            bench.recordedSamples = []
            bench.beforeBytes = nil
            bench.previewMesh = nil
        }
        let target = backwards ? step.before : step.after
        let groom = try JSONDecoder().decode(HairGroom.self, from: target)
        try game.setGroom(groom, named: step.name)
        try writeGroomFile(step.path, target, root: step.root)
        if let bench = groomBench, bench.name == step.name {
            bench.bytes = target
            if let presented = bench.presented {
                for shown in [game, stage?.game].compactMap({ $0 }) { shown.present(nil, for: presented) }
                bench.presented = nil
            }
        }
        invalidate()
    }

    /// Pull in edits an agent wrote to the groom's `.groom.json` file, recording one undo step.
    func syncGroom() {
        guard let bench = groomBench, bench.session == nil,
              let data = readGroomFile(bench.path, root: bench.root), data != bench.bytes,
              let groom = try? JSONDecoder().decode(HairGroom.self, from: data) else { return }
        let before = bench.bytes
        do {
            try game.setGroom(groom, named: bench.name)
            bench.bytes = data
            let step = GroomStep(name: bench.name, path: bench.path, root: bench.root, before: before, after: data)
            record(HistoryRecord(label: "Agent groom", change: .groom(step),
                                 before: editorState, after: editorState, coalesce: nil, time: Date()))
            invalidate()
        } catch {
            // Wait until the file finishes validating if written mid-operation.
        }
    }

    private func watchGroom() {
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.groomMode != nil else { return }
                self.syncGroom()
            }
        }
    }

    // MARK: Keys

    func stepGroomBrush(up: Bool, strength: Bool) {
        changeGroom { mode in
            if strength {
                mode.brush.strength = min(1, max(0.01, mode.brush.strength + (up ? 0.05 : -0.05)))
            } else {
                mode.brush.radius = min(GroomBrush.radii.upperBound,
                                        max(GroomBrush.radii.lowerBound, mode.brush.radius * (up ? 1.25 : 0.8)))
            }
        }
    }

    func groomKey(code: UInt16, shift: Bool, repeating: Bool, cursor: V2, view: ViewRays) -> Bool {
        guard let mode = grooming else { return false }
        if !shift, let entry = GroomToolEntry.all.first(where: { $0.keyCode == code }) {
            guard !repeating else { return true }
            changeGroom { $0.brush.tool = entry.tool }
            invalidate()
            return true
        }
        switch code {
        case 53: // Esc
            if mode.adjust != nil {
                changeGroom {
                    if let adj = $0.adjust {
                        if adj.kind == .radius { $0.brush.radius = adj.value } else { $0.brush.strength = adj.value }
                    }
                    $0.adjust = nil
                }
            } else {
                leaveGroomMode()
            }
        case 33, 30: // [ and ]
            stepGroomBrush(up: code == 30, strength: shift)
        case 3: // F
            guard !repeating, mode.adjust == nil else { return true }
            let kind: GroomAdjust.Kind = shift ? .strength : .radius
            changeGroom {
                $0.adjust = GroomAdjust(kind: kind, start: cursor,
                                        value: kind == .radius ? $0.brush.radius : $0.brush.strength,
                                        hit: self.groomHit(cursor, view: view) ?? $0.hover)
            }
        case 7: // X toggles mirror X
            guard !repeating, !shift else { return true }
            changeGroom {
                if $0.brush.mirror.contains("x") { $0.brush.mirror.removeAll { $0 == "x" } }
                else { $0.brush.mirror.append("x") }
            }
        default:
            return false
        }
        invalidate()
        return true
    }

    func groomKeyUp(code: UInt16) -> Bool {
        guard grooming?.adjust != nil, code == 3 else { return false }
        changeGroom { $0.adjust = nil }
        return true
    }

    func clearGroomPresentation() {
        guard let bench = groomBench else { return }
        for shown in [game, stage?.game].compactMap({ $0 }) {
            if let presented = bench.presented { shown.present(nil, for: presented) }
            if let ringed = bench.ringed, var display = shown.modelingDisplay(for: ringed) {
                display.rings = []
                display.planes = []
                shown.display(display.view.isScene ? nil : display, for: ringed)
            }
        }
        bench.presented = nil
        bench.ringed = nil
    }
}
#endif
