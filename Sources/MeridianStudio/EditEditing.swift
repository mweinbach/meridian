#if os(macOS)
import AppKit
import Meridian
import UniformTypeIdentifiers

/// `Game.edits` edited from the edit panel: one undo step per change, and one
/// per drag. Drags apply each change to the edit as it was when the drag began.
extension Editor {
    var editOperations: EditOperations { EditOperations(sequences: game.cutscenes) }
    var openEdit: Edit? { shots.edit.flatMap { game.edits[$0] } }

    func openEditNamed(_ name: String?) {
        stopEditPlayback()
        shots.edit = name
        shots.clip = nil
        shots.editTick = 0
        shots.showingEdit = true
    }

    /// A new edit: the open sequence's shots in order, or the whole sequence.
    func newEdit() {
        guard let sequence else { message = "Open a sequence to cut an edit from."; return }
        var n = game.edits.count + 1
        while game.edits["Edit \(n)"] != nil { n += 1 }
        let name = "Edit \(n)", sequenceName = sequenceName
        let cut = sequence.shots?.isEmpty == false ? Edit.shots(of: sequenceName, in: sequence)
            : Edit(clips: [EditClip(sequence: sequenceName, start: 0, end: sequence.duration)])
        var fresh = cut
        fresh.fps = timeline.rate.fps
        edit("New edit \(name)") { try $0.setEdit(fresh, named: name) }
        if game.edits[name] != nil { openEditNamed(name) }
    }

    func renameEdit(_ old: String, to proposed: String) {
        let new = proposed.trimmingCharacters(in: .whitespaces)
        guard new != old, let cut = game.edits[old] else { return }
        guard !new.isEmpty, game.edits[new] == nil else { message = "Choose an unused, nonblank edit name."; return }
        edit("Rename edit \(old)") { game in
            try game.setEdit(nil, named: old)
            try game.setEdit(cut, named: new)
        }
        if game.edits[new] != nil { shots.edit = new }
    }

    func deleteEdit() {
        guard let name = shots.edit else { return }
        stopEditPlayback()
        edit("Delete edit \(name)") { try $0.setEdit(nil, named: name) }
        if game.edits[name] == nil { shots.edit = game.edits.keys.sorted().first; shots.clip = nil }
    }

    /// Replace the open edit; nil removes it.
    func updateEdit(_ label: String?, _ change: (Edit) throws -> Edit?) {
        guard let name = shots.edit, let current = game.edits[name], !playing else { return }
        let next: Edit?
        do { next = try change(current) } catch { report(error); return }
        guard next != current else { return }
        shotCache.preview = nil
        edit(label) { game in
            do { try game.setEdit(next, named: name) } catch let error as TrackError { throw StudioError.message(error.message) }
        }
        if game.edits[name] == nil { shots.edit = nil; shots.clip = nil }
        if let count = game.edits[name]?.clips.count, let clip = shots.clip, clip >= count { shots.clip = count - 1 }
    }

    /// A clip of a shot, or of a whole sequence without shots.
    func clip(for reference: ShotReference) -> EditClip? {
        guard let sequence = game.cutscenes[reference.sequence] else { return nil }
        if sequence.shot(named: reference.shot) != nil { return EditClip(sequence: reference.sequence, shot: reference.shot) }
        return EditClip(sequence: reference.sequence, start: 0, end: sequence.duration)
    }

    /// Add a shot to the open edit, after the picked clip or at `index`; with no edit open, start one.
    func appendClip(_ reference: ShotReference, at index: Int? = nil) {
        guard let clip = clip(for: reference) else { return }
        shots.showingEdit = true
        guard shots.edit != nil, openEdit != nil else {
            var n = game.edits.count + 1
            while game.edits["Edit \(n)"] != nil { n += 1 }
            let name = "Edit \(n)", fresh = Edit(clips: [clip], fps: timeline.rate.fps)
            edit("New edit \(name)") { try $0.setEdit(fresh, named: name) }
            if game.edits[name] != nil { openEditNamed(name) }
            return
        }
        let at = index ?? shots.clip.map { $0 + 1 }
        updateEdit("Add \(clip.label) to edit") { try editOperations.inserting(clip, into: $0, at: at) }
        shots.clip = at ?? (openEdit.map { $0.clips.count - 1 })
    }

    func removeClip(_ index: Int) {
        updateEdit("Remove clip") { try editOperations.removing(index, from: $0) }
    }

    func moveClip(_ index: Int, to target: Int) {
        let slot = target > index ? target - 1 : target
        guard slot != index else { return }
        updateEdit("Reorder clips") { try editOperations.moving(index, to: slot, in: $0) }
        shots.clip = slot
    }

    func setTransition(_ kind: EditTransition, ticks: Int, on index: Int) {
        updateEdit("\(kind.rawValue) on clip \(index + 1)") { try editOperations.setting(kind, ticks: ticks, on: index, in: $0) }
    }

    /// One step of a drag, computed from the edit as it was at the drag's start.
    func dragEdit(from start: Edit, _ change: (Edit) throws -> Edit) {
        if pending == nil { beginGesture() }
        guard let name = shots.edit, let next = try? change(start), next != game.edits[name] else { return }
        shotCache.preview = nil
        edit(nil) { try $0.setEdit(next, named: name) }
    }

    func endEditDrag(_ label: String) { finishGesture(label: label) }

    func setEditFPS(_ fps: Int) { updateEdit("Edit rate \(fps)") { var e = $0; e.fps = fps; return e } }
    func setEditHandles(_ ticks: Int) { updateEdit("Edit handles") { var e = $0; e.handles = ticks <= 0 ? nil : ticks; return e } }

    /// Write the open edit as a CMX 3600 EDL or an OpenTimelineIO file.
    func exportEdit(otio: Bool) {
        guard let name = shots.edit, let cut = openEdit else { return }
        let panel = NSSavePanel()
        panel.title = otio ? "Export OpenTimelineIO" : "Export EDL"
        panel.allowedContentTypes = [UTType(filenameExtension: otio ? "otio" : "edl") ?? .data]
        panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-") + (otio ? ".otio" : ".edl")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let conform = EditConform(title: name, fps: cut.fps ?? 24, handles: cut.handles ?? 0)
            if otio { try EditExport.otio(cut, sequences: game.cutscenes, conform: conform).write(to: url) }
            else { try EditExport.edl(cut, sequences: game.cutscenes, conform: conform).write(to: url, atomically: true, encoding: .utf8) }
        } catch { report(error) }
    }
}
#endif
