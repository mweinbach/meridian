#if os(macOS)
import Foundation
import Meridian

/// One engine edit of a sculpt, as Studio stores and replays it. Each case
/// is the value an agent sends for the same edit.
enum SculptAction {
    case stroke(SculptStroke)
    case filter(SculptFilter)
    case mask(SculptMask)
    case groups(SculptGroups)
    case transform(SculptTransform)
    case symmetrize(SculptSymmetrize)
    case enableDynamicTopology(BrushSymmetry)
    case disableDynamicTopology
    case detailFlood(SculptDetailFlood)
    case trim(SculptTrim)
    case remesh(VoxelRemeshOptions)
    case voxelRemesh(VoxelRemeshOptions, subdivide: Int)
    case quadRemesh(QuadRemeshOptions, subdivide: Int)
    case subdivide(Int)
    case form(SculptFormAction)
    case notes
    case multires(MultiresAction)

    /// Apply to `sculpt` with the engine function an agent's call reaches.
    /// Returns the change to undo, or nil for a remesh, which makes a new surface.
    func apply(to sculpt: inout Sculpt, alphas: [String: Texture2D]) throws -> SculptChange? {
        switch self {
        case .stroke(let stroke): return try sculpt.apply(stroke, alphas: alphas)
        case .filter(let filter): return try sculpt.apply(filter)
        case .mask(let mask): return try sculpt.apply(mask)
        case .groups(let groups): return try sculpt.apply(groups)
        case .transform(let transform): return try sculpt.apply(transform)
        case .symmetrize(let edit): return try sculpt.apply(edit)
        case .enableDynamicTopology(let symmetry): return try sculpt.enableDynamicTopology(symmetry: symmetry).change
        case .disableDynamicTopology: return try sculpt.disableDynamicTopology()
        case .detailFlood(let flood): return try sculpt.apply(flood)
        case .trim(let trim): return try sculpt.apply(trim)
        case .remesh(let options):
            sculpt = try sculpt.voxelRemeshed(options).sculpt
            return nil
        case .voxelRemesh(let options, let levels):
            sculpt = try sculpt.voxelRemeshed(options).sculpt.subdivided(levels: levels)
            return nil
        case .quadRemesh(let options, let levels):
            sculpt = try sculpt.quadRemeshed(options).sculpt.subdivided(levels: levels)
            return nil
        case .subdivide(let levels):
            sculpt = try sculpt.subdivided(levels: levels)
            return nil
        case .form, .notes, .multires:
            return nil
        }
    }
}

/// A sculpt edit in the undo history. Undo puts the pages it changed back
/// through the engine's change record, so it costs what the edit touched; a
/// remesh, which makes a new surface, keeps both surfaces, which share nothing.
struct SculptStep {
    enum Edit {
        case change(SculptChange)
        case swap(before: Sculpt, after: Sculpt)
        case notes(before: SculptNotes, after: SculptNotes)
        case multires(before: MultiresSculpt, after: MultiresSculpt)
        case restore(before: SculptState, after: SculptState)
    }
    let name: String
    let edit: Edit
    /// The engine value the edit stored.
    let action: SculptAction
    var notesBefore: SculptNotes? = nil
    var notesAfter: SculptNotes? = nil

    /// Bytes held only by this step: the pages it replaced, or a remeshed surface.
    var footprint: Int {
        switch edit {
        case .change(let change): return change.memoryFootprint
        case .swap(let before, let after): return (before.vertexCount + after.vertexCount) * 48
        case .notes: return 128
        case .restore(let before, let after):
            return (before.multires?.fileByteCount ?? before.sculpt.fileByteCount)
                + (after.multires?.fileByteCount ?? after.sculpt.fileByteCount)
        case .multires(let before, let after): return 128 + after.changedBytes(from: before)
        }
    }
}

extension Editor {
    /// The sculpt the selected object draws, if it draws one.
    var selectedSculpt: String? {
        guard let item = entity, game.sculpt(item.mesh) != nil else { return nil }
        return item.mesh
    }

    /// What "Sculpt this" would make a sculpt from: the selected object's shape, model or mesh.
    var sculptSource: SculptSource? {
        guard let item = entity, !item.isFluid, game.sculpt(item.mesh) == nil else { return nil }
        if let shape = game.shapes[item.mesh] { return shape.kind == "hair" ? nil : .shape(item.mesh) }
        if game.model(item.mesh) != nil { return .model(item.mesh, part: nil) }
        if game.mesh(item.mesh) != nil { return .mesh(item.mesh) }
        return nil
    }

    var canSculpt: Bool { !playing && (selectedSculpt != nil || sculptSource != nil) }

    /// The fewest subdivision levels that give at least 60,000 vertices, stopping short of 2,000,000.
    func proposedSubdivision(_ source: SculptSource) -> Int {
        var chosen = 0
        for level in 0...6 {
            guard let size = try? game.sculptSize(from: source, subdivide: level), size.vertices <= 2_000_000 else { break }
            chosen = level
            if size.vertices >= 60_000 { break }
        }
        return chosen
    }

    /// The selected object's sculpt mode on or off; on an object without a
    /// sculpt, first make one at the proposed subdivision.
    func toggleSculptMode() {
        if sculptMode != nil { leaveSculptMode(); return }
        if selectedSculpt != nil { enterSculptMode() } else if let source = sculptSource { sculptThis(subdivide: proposedSubdivision(source)) }
    }

    /// Make a sculpt from the selected object after `subdivide` levels and
    /// draw the object with it, as one undo step, then sculpt it.
    func sculptThis(subdivide: Int, multires: Bool = false) {
        guard !playing, let item = entity, let source = sculptSource else { return }
        let key = name("\(item.id) sculpt", asset: true)
        let file = key.map { "/:\\".contains($0) ? "-" : $0 }.reduce(into: "") { $0.append($1) }
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let path = "Sculpts/\(file.isEmpty ? "sculpt" : file).\(Sculpt.fileExtension)"
        let before = history.undo.count
        edit("Sculpt \(item.id)") { game in
            if multires {
                try game.createMultires(key, from: source, levels: subdivide, path: path)
            } else {
                try game.createSculpt(key, from: source, subdivide: subdivide, path: path)
            }
            var next = item
            next.mesh = key
            try game.upsert(next)
        }
        if history.undo.count > before, entity?.mesh == key { enterSculptMode() }
    }

    func enterSculptMode() {
        guard sculptMode == nil, !playing, let item = entity, let sculpt = game.sculpt(item.mesh) else { return }
        finishGesture()
        if meshEdit != nil { leaveMeshEdit() }
        weightPaint = nil
        curveEdit = nil
        if paintMode != nil { leavePaintMode() }
        if groomMode != nil { leaveGroomMode() }
        if tool == .sculpt { tool = .move }
        let size = sculpt.bounds.high - sculpt.bounds.low
        var mode = SculptMode(entity: item.id, name: item.mesh, radius: max(1e-4, size.max() * 0.06))
        if let file = SculptModeFile.read(in: root) { mode.take(file) }
        mode.hidden = game.sculptNotes(item.mesh).hiddenGroups
        let splitParts = !game.sculptMaterials(item.mesh).isEmpty
        do { sculptBench = try SculptBench(entity: item.id, name: item.mesh, sculpt: sculpt, hidden: mode.hidden, mask: mode.showMask, groups: mode.showGroups, splitParts: splitParts) } catch {
            report(error)
            return
        }
        if modelingView.isScene {
            mode.restoreView = modelingView
            modelingView.shading = .clay
        }
        sculptMode = mode
        focusViewport()
        invalidate()
    }

    /// Leave the mode. The sculpt stays in the scene and is written with the project.
    func leaveSculptMode() {
        guard let mode = sculptMode else { return }
        if let bench = sculptBench, bench.session != nil { endSculptStroke() }
        endSculptPreview(apply: false)
        saveSculptModeFile()
        for shown in [game, stage?.game].compactMap({ $0 }) {
            shown.present([:], for: mode.entity)
            if var display = shown.modelingDisplay(for: mode.entity) {
                display.rings = []
                display.planes = []
                shown.display(display.view.isScene ? nil : display, for: mode.entity)
            }
        }
        if let view = mode.restoreView, modelingView == ModelingView(shading: .clay, matcap: view.matcap) { modelingView = view }
        sculptBench = nil
        sculptMode = nil
        invalidate()
    }

    /// Keep each brush's settings, the symmetry and the reference pictures with the workspace.
    func saveSculptModeFile() {
        guard let mode = sculptMode else { return }
        do { try mode.file.write(in: root) } catch { report(error) }
    }

    /// Change the mode's settings and keep them with the workspace; a drag
    /// passes `store: false` and keeps them when it ends.
    func changeSculptMode(store: Bool = true, _ update: (inout SculptMode) -> Void) {
        guard var mode = sculptMode else { return }
        update(&mode)
        guard mode != sculptMode else { return }
        let stored = store && mode.file != sculptMode?.file
        sculptMode = mode
        do { try sculptBench?.setTints(mask: mode.showMask, groups: mode.showGroups) } catch { report(error) }
        if stored { saveSculptModeFile() }
        invalidate()
    }

    /// Switch the active sculpt tool and initialize tool-specific state (such as placing the Form ghost).
    func selectSculptTool(_ tool: SculptTool) {
        if tool != .measure { sculptBench?.probe = nil }
        if tool != .landmark { sculptBench?.hoveredLandmark = nil }
        changeSculptMode(store: false) { $0.tool = tool }
        if tool == .form { prepareSculptForm() }
    }

    /// Textures a stroke's alpha may name, by name.
    var sculptAlphas: [String: Texture2D] {
        guard let name = sculptMode?.current.alpha?.texture, let texture = game.texture(name) else { return [:] }
        return [name: texture]
    }

    /// Apply a finished stroke to a sculpt from outside the viewport, as an
    /// agent sends it: the same engine call, one undo step, and shown at once
    /// when sculpt mode is on that sculpt. Nothing changes on failure.
    func applySculptStroke(_ stroke: SculptStroke, to name: String) throws {
        var alphas: [String: Texture2D] = [:]
        if let key = stroke.alpha?.texture, let texture = game.texture(key) { alphas[key] = texture }
        try applySculpt(name, label: "Sculpt \(stroke.brush.rawValue)", .stroke(stroke), alphas: alphas)
    }

    /// Apply one engine edit to a sculpt as one undo step. Returns false when it changed nothing.
    @discardableResult
    func applySculpt(_ name: String, label: String, _ action: SculptAction, alphas: [String: Texture2D] = [:]) throws -> Bool {
        if case .multires(let multiresAction) = action {
            return try applyMultiresAction(name, label: label, multiresAction)
        }
        // These are committed by their own handlers. They have no in-place
        // Sculpt.apply implementation and must never trigger a conversion here.
        switch action {
        case .form, .notes: return false
        default: break
        }
        guard !playing else { throw StudioError.message("Stop the game to edit sculpt \(name)") }
        guard var sculpt = game.sculpt(name) else { throw StudioError.message("No sculpt named \(name)") }
        guard sculptBench?.session == nil || sculptBench?.name != name else { throw StudioError.message("Sculpt \(name) is under a stroke") }
        finishGesture()
        let before = sculpt, notesBefore = game.sculptNotes(name), state = editorState
        if game.multires(name) != nil, action.rebuildsTopology {
            try checkSculptConversion(name)
            if let change = try action.apply(to: &sculpt, alphas: alphas), change.isEmpty { return false }
            try commitSculptConversion(sculpt, name: name, label: label, action: action, before: state)
            return true
        }
        if let beforeMR = game.multires(name) {
            if let change = try action.apply(to: &sculpt, alphas: alphas), change.isEmpty { return false }
            var afterMR = beforeMR
            try afterMR.commit(sculpt)
            try game.setMultires(afterMR, named: name)
            if case .stroke = action { try game.countSculptStrokes(1, on: name) }
            let notesAfter = game.sculptNotes(name)
            let step = SculptStep(name: name, edit: .multires(before: beforeMR, after: afterMR), action: action,
                                  notesBefore: notesBefore == notesAfter ? nil : notesBefore,
                                  notesAfter: notesBefore == notesAfter ? nil : notesAfter)
            record(label, .sculpt(step), before: state)
            syncSculptBench()
            return true
        }
        let edit: SculptStep.Edit
        if let change = try action.apply(to: &sculpt, alphas: alphas) {
            guard !change.isEmpty else { return false }
            edit = .change(change)
        } else { edit = .swap(before: before, after: sculpt) }
        try game.setSculpt(sculpt, named: name)
        if case .stroke = action { try game.countSculptStrokes(1, on: name) }
        let notesAfter = game.sculptNotes(name)
        let step = SculptStep(name: name, edit: edit, action: action,
                              notesBefore: notesBefore == notesAfter ? nil : notesBefore,
                              notesAfter: notesBefore == notesAfter ? nil : notesAfter)
        record(label, .sculpt(step), before: state)
        syncSculptBench()
        return true
    }

    /// The same, with a failure shown in place of thrown.
    func sculptEdit(_ label: String, _ action: SculptAction) {
        guard let mode = sculptMode else { return }
        if allSculptGroupsHidden {
            switch action {
            case .filter(let f) where f.groups == nil: return
            case .transform(let t) where t.groups == nil: return
            default: break
            }
        }
        do { try applySculpt(mode.name, label: label, action, alphas: sculptAlphas) } catch { report(error) }
    }

    /// Take a stroke the viewport drew into the scene as one undo step.
    func commitSculptStroke(_ session: SculptSession, name: String) {
        let state = editorState, notesBefore = game.sculptNotes(name)
        let change = session.finish()
        guard !change.isEmpty else { return }
        do {
            if game.multires(name) != nil, SculptAction.stroke(session.stroke).rebuildsTopology {
                try commitSculptConversion(session.sculpt, name: name, label: "Dynamic stroke", action: .stroke(session.stroke), before: state)
                return
            }
            let edit: SculptStep.Edit
            if let beforeMR = game.multires(name) {
                var afterMR = beforeMR
                try afterMR.commit(session.sculpt)
                try game.setMultires(afterMR, named: name)
                edit = .multires(before: beforeMR, after: afterMR)
            } else {
                try game.setSculpt(session.sculpt, named: name)
                edit = .change(change)
            }
            try game.countSculptStrokes(1, on: name)
            let notesAfter = game.sculptNotes(name)
            let step = SculptStep(name: name, edit: edit, action: .stroke(session.stroke),
                                  notesBefore: notesBefore == notesAfter ? nil : notesBefore,
                                  notesAfter: notesBefore == notesAfter ? nil : notesAfter)
            record("Sculpt \(session.stroke.brush.rawValue)", .sculpt(step), before: state)
        } catch { report(error) }
    }

    /// Undo or redo a sculpt step in place. Refused when the sculpt is no longer as the step left it.
    func travelSculpt(_ step: SculptStep, backwards: Bool) throws {
        guard var sculpt = game.sculpt(step.name) else { throw StudioError.message("Sculpt \(step.name) is no longer in the scene") }
        switch step.edit {
        case .restore(let before, let after):
            try game.restoreSculpt(backwards ? before : after, named: step.name)
        case .multires(let before, let after):
            try game.setMultires(backwards ? before : after, named: step.name)
        case .change(let change):
            if backwards { try sculpt.undo(change) } else { try sculpt.redo(change) }
            try game.setSculpt(sculpt, named: step.name)
        case .swap(let before, let after):
            guard sculpt == (backwards ? after : before) else {
                throw StudioError.message("Sculpt \(step.name) no longer matches the remesh. Nothing was changed.")
            }
            sculpt = backwards ? before : after
            try game.setSculpt(sculpt, named: step.name)
        case .notes(let before, let after):
            try game.setSculptNotes(backwards ? before : after, for: step.name)
        }
        if let notes = backwards ? step.notesBefore : step.notesAfter {
            try game.setSculptNotes(notes, for: step.name)
        }
        syncSculptBench()
    }

    /// A temporary folder with the files of the sculpts a checkpoint names that
    /// are not on disk yet, as after Sculpt this before a save, for a restore to
    /// read in place of the asset folder. Nil when every file is there.
    func unsavedSculpts(of image: Checkpoint) throws -> URL? {
        var folder: URL?
        for name in image.files.keys.sorted() {
            guard let asset = image.files[name], asset.kind == "sculpt", let sculpt = image.sculpts[name],
                  !FileManager.default.fileExists(atPath: try SceneAsset.resolve(asset.path, root: image.root).path) else { continue }
            let into = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("Meridian sculpts \(UUID().uuidString)")
            folder = into
            let file = try SceneAsset.resolve(asset.path, root: into)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = image.multires[name]?.fileData() ?? sculpt.fileData()
            try data.write(to: file)
        }
        return folder
    }

    /// Show the scene's sculpt in the viewport when no stroke or preview is under way.
    /// Leaves the mode when its object or sculpt is gone.
    func syncSculptBench() {
        guard let mode = sculptMode, let bench = sculptBench, bench.session == nil, bench.preview == nil else { return }
        guard game.entities[mode.entity]?.mesh == mode.name, let sculpt = game.sculpt(mode.name) else {
            DispatchQueue.main.async { [weak self] in
                guard let self, let mode = self.sculptMode, self.game.entities[mode.entity]?.mesh != mode.name
                    || self.game.sculpt(mode.name) == nil else { return }
                self.leaveSculptMode()
            }
            return
        }
        do {
            try bench.show(sculpt)
            let hidden = game.sculptNotes(mode.name).hiddenGroups
            try bench.hide(hidden)
            if mode.hidden != hidden { changeSculptMode(store: false) { $0.hidden = hidden } }
        } catch { report(error) }
    }

    // MARK: Masks, groups, filters and the transform

    func sculptMask(_ kind: SculptMask.Kind, label: String) {
        sculptEdit(label, .mask(SculptMask(kind)))
    }

    /// Mask the faces of one group, adding to the mask there is.
    func maskSculptGroup(_ group: Int32) {
        sculptEdit("Mask group \(group)", .mask(SculptMask(.group, combine: .add, groups: [group])))
    }

    /// Apply a linear mask gradient between two object-space points; `erase` subtracts from the existing mask.
    func maskSculptGradient(from: V3, to: V3, erase: Bool) {
        guard from != to else { return }
        let mask = SculptMask(.gradient, combine: erase ? .subtract : .replace, from: from, to: to)
        sculptEdit(erase ? "Subtract gradient mask" : "Gradient mask", .mask(mask))
    }

    /// Mask where the surface faces the eye, where it is hollow, or the paint group.
    func maskSculptBy(_ kind: SculptMask.Kind) {
        guard sculptMode != nil else { return }
        switch kind {
        case .normal:
            let forward = sculptObjectDirection(D3(game.camera.forward))
            sculptEdit("Mask by normal", .mask(SculptMask(.normal, direction: -forward, angle: 0.8)))
        case .cavity: sculptEdit("Mask cavities", .mask(SculptMask(.cavity)))
        case .group:
            if let group = sculptMode?.paintGroup { maskSculptGroup(group) }
        default: sculptEdit("Mask", .mask(SculptMask(kind)))
        }
    }

    /// The face groups the sculpt has, ascending.
    var sculptGroupNumbers: [Int32] { sculptBench?.groupNumbers ?? [] }

    func setSculptHidden(_ hidden: Set<Int32>) {
        guard let bench = sculptBench, bench.session == nil else { return }
        if applySculptNotes("Face group visibility", update: { notes, _ in notes.hiddenGroups = hidden }) {
            syncSculptBench()
        }
    }

    /// Hide every group but `group`, or show them all when only it shows already.
    func isolateSculptGroup(_ group: Int32) {
        let others = Set(sculptGroupNumbers).subtracting([group])
        setSculptHidden(sculptMode?.hidden == others ? [] : others)
    }

    /// True when every face group on the sculpt is currently hidden.
    var allSculptGroupsHidden: Bool {
        guard let mode = sculptMode, !mode.hidden.isEmpty else { return false }
        return Sculpt.visibleGroups(in: sculptGroupNumbers, hiding: mode.hidden)?.isEmpty == true
    }

    /// Groups the next edit may touch: nil when none is hidden (or all are hidden; check `allSculptGroupsHidden`).
    var sculptVisibleGroups: [Int32]? {
        guard let mode = sculptMode,
              let open = Sculpt.visibleGroups(in: sculptGroupNumbers, hiding: mode.hidden), !open.isEmpty else { return nil }
        return open
    }

    /// The filter the panel is set to, as the engine takes it.
    func sculptFilter(_ draft: SculptFilterDraft) -> SculptFilter {
        let extent = sculptBench.map { ($0.shown.bounds.high - $0.shown.bounds.low).max() } ?? 1
        var filter = SculptFilter(draft.kind, strength: draft.strength, count: draft.count, groups: sculptVisibleGroups)
        switch draft.kind {
        case .inflate: filter.distance = draft.distance * extent
        case .noise:
            filter.distance = draft.distance * extent
            filter.size = max(1e-6, draft.size * extent)
            filter.octaves = draft.octaves
            filter.seed = draft.seed
        default: break
        }
        return filter
    }

    /// Show a filter or transform on the sculpt without keeping it.
    func previewSculpt(_ action: SculptAction) {
        if sculptBench?.detailRecovery != nil { endSculptPreview(apply: false) }
        guard let mode = sculptMode, let bench = sculptBench, bench.session == nil else { return }
        if bench.preview == nil { bench.preview = game.sculpt(mode.name) }
        guard var surface = bench.preview else { return }
        do {
            _ = try action.apply(to: &surface, alphas: sculptAlphas)
            try bench.show(surface)
        } catch {
            bench.preview = nil
            syncSculptBench()
            report(error)
        }
        invalidate()
    }

    /// Stop showing a preview; with `apply`, keep `action` as one undo step.
    func endSculptPreview(apply: Bool, _ action: SculptAction? = nil, label: String = "Filter") {
        guard let bench = sculptBench, bench.preview != nil else {
            if apply, let action { sculptEdit(label, action) }
            return
        }
        bench.preview = nil
        if bench.detailRecovery != nil {
            objectWillChange.send()
            bench.detailRecovery = nil
            if let mode = sculptMode {
                do { try bench.setTints(mask: mode.showMask, groups: mode.showGroups) }
                catch { report(error) }
            }
        }
        syncSculptBench()
        if apply, let action { sculptEdit(label, action) }
        invalidate()
    }

    /// The pivot the transform turns and sizes about, in the object's space.
    func sculptPivot(_ pivot: SculptTransformDraft.Pivot) -> V3 {
        guard let bench = sculptBench else { return .zero }
        let box = bench.shown.bounds
        switch pivot {
        case .center: return (box.low + box.high) * 0.5
        case .origin: return .zero
        case .lastStroke: return bench.lastPoint ?? (box.low + box.high) * 0.5
        case .unmasked: return bench.unmaskedCenter
        }
    }

    /// The transform the draft describes, as the engine takes it.
    func sculptTransform(_ draft: SculptTransformDraft) -> SculptTransform {
        let radians = draft.turn * (Float.pi / 180)
        let turn = Mat3(pitch: radians.x, yaw: radians.y, roll: radians.z)
        let (axis, angle) = Self.axisAngle(turn)
        return SculptTransform(move: draft.move, axis: axis, angle: angle, scale: draft.scale, pivot: sculptPivot(draft.pivot),
                               groups: sculptVisibleGroups)
    }

    /// The axis and angle of a rotation.
    static func axisAngle(_ m: Mat3) -> (V3, Float) {
        let trace = m.x.x + m.y.y + m.z.z
        let angle = acos(max(-1, min(1, (trace - 1) / 2)))
        guard angle > 1e-6 else { return (V3(0, 1, 0), 0) }
        let axis = D3(m.y.z - m.z.y, m.z.x - m.x.z, m.x.y - m.y.x)
        let size = (axis * axis).sum().squareRoot()
        guard size > 1e-9 else {
            // A half turn: the axis is the column of the largest diagonal entry of (m + 1) / 2.
            let diagonal = D3(m.x.x, m.y.y, m.z.z), k = diagonal.x >= diagonal.y && diagonal.x >= diagonal.z ? 0 : diagonal.y >= diagonal.z ? 1 : 2
            let column = [m.x, m.y, m.z][k] + D3(k == 0 ? 1 : 0, k == 1 ? 1 : 0, k == 2 ? 1 : 0)
            return (normalized(V3(column)), Float(angle))
        }
        return (V3(axis / size), Float(angle))
    }

    func applySculptTransform() {
        guard let mode = sculptMode, !mode.transform.isIdentity else { return }
        endSculptPreview(apply: true, .transform(sculptTransform(mode.transform)), label: "Transform sculpt")
        changeSculptMode { $0.transform = SculptTransformDraft(pivot: $0.transform.pivot) }
    }

    func symmetrizeSculpt(axis: String, keep: SculptSymmetrize.Side) {
        guard let mode = sculptMode else { return }
        sculptEdit("Make symmetric", .symmetrize(SculptSymmetrize(axis: axis, keep: keep, pivot: mode.symmetry.pivot)))
    }

    // MARK: Dynamic topology and trim

    /// Turn dynamic topology on or off. Turning it on converts quads and drops UVs as one undo step.
    func setSculptDynamicTopology(_ enabled: Bool) {
        guard let mode = sculptMode, let sculpt = game.sculpt(mode.name) else { return }
        if enabled {
            if game.multires(mode.name) != nil {
                do {
                    try applySculpt(mode.name, label: "Enable dynamic topology", .enableDynamicTopology(mode.symmetry))
                    changeSculptMode { $0.detail.enabled = true }
                } catch { report(error) }
                return
            }
            if !sculpt.isDynamicTopology {
                guard !playing else { report(StudioError.message("Stop the game to edit sculpt \(mode.name)")); return }
                guard sculptBench?.session == nil else { report(StudioError.message("Sculpt \(mode.name) is under a stroke")); return }
                do {
                    finishGesture()
                    var next = sculpt
                    let state = editorState
                    let entry = try next.enableDynamicTopology(symmetry: mode.symmetry)
                    try game.setSculpt(next, named: mode.name)
                    record("Enable dynamic topology",
                           .sculpt(SculptStep(name: mode.name, edit: .change(entry.change), action: .enableDynamicTopology(mode.symmetry))),
                           before: state)
                    syncSculptBench()
                    var notes: [String] = []
                    if entry.quadsSplit > 0 { notes.append("split \(entry.quadsSplit.formatted()) quads") }
                    if entry.uvsDropped { notes.append("dropped UVs") }
                    let summary = notes.isEmpty ? nil : notes.joined(separator: " · ")
                    changeSculptMode {
                        $0.detail.enabled = true
                        $0.detail.entryNote = summary
                    }
                    return
                } catch {
                    report(error)
                    return
                }
            }
            changeSculptMode { $0.detail.enabled = true }
        } else {
            changeSculptMode { $0.detail.enabled = false }
        }
    }

    /// Compact a dynamic-topology sculpt back to fixed topology as one undo step.
    func leaveSculptDynamicTopology() {
        guard sculptMode != nil else { return }
        sculptEdit("Disable dynamic topology", .disableDynamicTopology)
        changeSculptMode {
            $0.detail.enabled = false
            $0.detail.entryNote = nil
        }
    }

    /// Bring the whole sculpt to the panel's current detail size as one undo step.
    func floodSculptDetail(pixelsPerMeter: Float? = nil) {
        guard let mode = sculptMode else { return }
        let size = mode.detail.meters(radius: mode.radius, pixelsPerMeter: pixelsPerMeter)
        let flood = SculptDetailFlood(size: size, mode: mode.detail.mode, collapseRatio: mode.detail.collapseRatio,
                                      symmetry: mode.symmetry, groups: sculptVisibleGroups)
        sculptEdit("Detail flood", .detailFlood(flood))
    }

    /// Cut the sculpt with a box or lasso drawn in viewport pixels and close the cut as one undo step.
    func trimSculptOutline(_ points: [V2], view: ViewRays, keep: Bool) {
        guard let mode = sculptMode else { return }
        let lens = sculptLens(for: view)
        let outline = points.map { $0 / view.size }
        let effectiveMode: SculptTrim.Mode = keep ? (mode.trim.mode == .remove ? .keep : .remove) : mode.trim.mode
        let capDetail: Float? = (mode.trim.refineCap && mode.detail.enabled)
            ? mode.detail.meters(radius: mode.radius, pixelsPerMeter: sculptBench?.hover.map { sculptPixels(1, at: $0.point, view: view) })
            : nil
        let trim = SculptTrim(outline: outline, lens: lens, mode: effectiveMode,
                              orthographic: mode.trim.orthographic, detail: capDetail)
        sculptEdit(effectiveMode == .remove ? "Trim sculpt" : "Trim keep inside", .trim(trim))
    }

    // MARK: Remesh, retopology and extraction

    /// The voxel size the mode proposes: about 1/150 of the sculpt's largest side.
    var proposedVoxelSize: Float {
        guard let bench = sculptBench else { return 0.01 }
        return max(1e-4, (bench.shown.bounds.high - bench.shown.bounds.low).max() / 150)
    }

    func voxelOptions(_ draft: SculptRemeshDraft) -> VoxelRemeshOptions {
        var options = VoxelRemeshOptions(
            sharpAngle: draft.sharpAngle.map { $0 * .pi / 180 },
            project: draft.project,
            smooth: draft.smooth,
            adaptivity: draft.adaptivity,
            symmetry: draft.symmetry,
            threads: sculptThreads
        )
        switch draft.sizing {
        case .size: options.size = draft.size ?? proposedVoxelSize
        case .resolution: options.resolution = draft.resolution
        case .faces: options.faces = draft.faces
        }
        return options
    }

    /// What a remesh at the draft's size would make.
    func planSculptRemesh() {
        guard let mode = sculptMode, let sculpt = game.sculpt(mode.name) else { return }
        do {
            let plan = try sculpt.voxelRemeshPlan(voxelOptions(mode.remesh))
            changeSculptMode { $0.remesh.plan = plan }
        } catch { report(error) }
    }

    func remeshSculpt() { applySculptRemesh() }

    /// A new object beside the sculpt drawing a quad cage of it, as one undo step.
    func retopologizeSculpt() {
        guard let mode = sculptMode, let sculpt = game.sculpt(mode.name), let item = game.entities[mode.entity] else { return }
        let key = name("\(mode.entity) cage", asset: true)
        do {
            let options = QuadRemeshOptions(
                quads: mode.remesh.quads,
                adaptive: mode.remesh.adaptive,
                sharpAngle: mode.remesh.quadSharpAngle * .pi / 180,
                symmetry: mode.remesh.symmetry
            )
            let result = try sculpt.retopologized(options)
            let width = Double((sculpt.bounds.high.x - sculpt.bounds.low.x) * item.scale.x)
            edit("Retopologise \(mode.entity)") { game in
                var recipe = ShapeRecipe(kind: "polygons")
                recipe.base = result.mesh
                try game.modelShape(recipe, as: key)
                game.copySculptMaterials(from: mode.name, to: key)
                try game.upsert(placedBeside(item, id: name(key), mesh: key, offset: D3(width * 1.2, 0, 0)))
            }
        } catch { report(error) }
    }

    /// The masked part as a new object using the Extract settings (`as`, `path`, `thickness`, `subdivide`), as one undo step.
    func extractSculptMask() {
        guard let mode = sculptMode, let sculpt = game.sculpt(mode.name), let item = game.entities[mode.entity] else { return }
        let draft = mode.extract
        let wantedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = wantedName.isEmpty ? name("\(mode.entity) extract", asset: true) : wantedName
        let wantedPath = draft.path.trimmingCharacters(in: .whitespacesAndNewlines)
        let sanitized = key.map { "/:\\".contains($0) ? "-" : $0 }.reduce(into: "") { $0.append($1) }
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let path = wantedPath.isEmpty ? "Sculpts/\(sanitized.isEmpty ? "extract" : sanitized).\(Sculpt.fileExtension)" : wantedPath
        do {
            let shell = try sculpt.extractMask(thickness: draft.thickness)
            guard shell.faceCount > 0 else { throw StudioError.message("Nothing is masked a half or more, so there is nothing to extract") }
            edit("Extract mask") { game in
                try game.createSculpt(key, from: .polygons(shell), subdivide: draft.subdivide, path: path)
                game.copySculptMaterials(from: mode.name, to: key)
                try game.upsert(placedBeside(item, id: name(key), mesh: key, offset: .zero))
            }
        } catch { report(error) }
    }

    /// A new object turned, sized and parented like `item`, moved by `offset`.
    func placedBeside(_ item: Entity, id: String, mesh: String, offset: D3) -> Entity {
        var placed = Entity(id: id, mesh: mesh, position: item.position + offset)
        placed.parent = item.parent
        placed.yaw = item.yaw
        placed.pitch = item.pitch
        placed.roll = item.roll
        placed.scale = item.scale
        return placed
    }

    // MARK: Space

    /// The pose of the sculpted object as drawn.
    var sculptPose: Pose? {
        guard let mode = sculptMode, let item = presented.game.worldEntity(mode.entity) ?? game.worldEntity(mode.entity) else { return nil }
        return Pose(item)
    }

    func sculptObjectPoint(_ p: D3) -> V3 {
        guard let pose = sculptPose else { return V3(p) }
        return V3(pose.rotation.transposed(p - pose.position) / pose.scale)
    }

    func sculptObjectDirection(_ d: D3) -> V3 {
        guard let pose = sculptPose else { return V3(d) }
        return normalized(V3(pose.rotation.transposed(d) / pose.scale))
    }

    func sculptObjectNormal(_ d: D3) -> V3 {
        guard let pose = sculptPose else { return normalized(V3(d)) }
        return normalized(V3(pose.rotation.transposed(d) * pose.scale))
    }

    func sculptLens(for view: ViewRays) -> SculptLens {
        let camera = view.camera
        guard let pose = sculptPose else {
            return SculptLens(eye: V3(camera.position), forward: camera.forward, up: camera.up, fovY: camera.fovY, aspect: view.aspect,
                              orthographicHeight: camera.orthographicHeight)
        }
        let scale = V3(pose.scale)
        let validScale = (0..<3).allSatisfy({ scale[$0].isFinite && abs(scale[$0]) >= 1e-6 && abs(scale[$0]) <= 1e9 })
        return SculptLens(eye: sculptObjectPoint(camera.position),
                          forward: V3(pose.rotation.transposed(D3(camera.forward))),
                          up: V3(pose.rotation.transposed(D3(camera.up))),
                          fovY: camera.fovY, aspect: view.aspect,
                          scale: validScale && scale != V3(repeating: 1) ? scale : nil,
                          orthographicHeight: camera.orthographicHeight)
    }

    func sculptWorldPoint(_ p: V3) -> D3 {
        guard let pose = sculptPose else { return D3(p) }
        return pose.position + pose.rotation(D3(p) * pose.scale)
    }

    /// The orbit turns about the last stroke's end while sculpting.
    var sculptOrbitPivot: D3? { sculptBench?.lastPoint.map(sculptWorldPoint) }
}

extension SculptBench {
    /// The face group numbers in use, ascending.
    var groupNumbers: [Int32] {
        if let kept = keptGroups, kept.surface == shown.key { return kept.numbers }
        var seen = [Bool](), numbers = [Int32]()
        for group in shown.faceGroups where group >= 0 {
            if Int(group) >= seen.count { seen += [Bool](repeating: false, count: Int(group) + 1 - seen.count) }
            if !seen[Int(group)] { seen[Int(group)] = true }
        }
        for (i, used) in seen.enumerated() where used { numbers.append(Int32(i)) }
        keptGroups = (shown.key, numbers)
        return numbers
    }

    /// The middle of what the mask leaves free, weighted by how free it is.
    var unmaskedCenter: V3 {
        if let kept = keptCenter, kept.surface == shown.key { return kept.center }
        var sum = D3.zero, weight = 0.0
        let positions = shown.positions, masks = shown.masks
        for i in positions.indices {
            let free = Double(1 - masks[i])
            sum += D3(positions[i]) * free
            weight += free
        }
        let box = shown.bounds
        let center = weight > 0 ? V3(sum / weight) : (box.low + box.high) * 0.5
        keptCenter = (shown.key, center)
        return center
    }
}
#endif
