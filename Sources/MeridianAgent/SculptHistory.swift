import Foundation
import Meridian

/// The edits one session made to a sculpt, oldest first, for undo and redo.
/// An edit that kept the sculpt's vertices is the engine's own change record,
/// which holds only the pages that differ; one that rebuilt the surface keeps
/// both states, which share nothing. The history belongs to the session: it
/// is gone when the session ends, and it is dropped when anything else
/// changes the sculpt.
struct SculptHistory {
    struct Entry {
        let label: String
        let before, after: Sculpt
        let change: SculptChange?
        let notesBefore, notesAfter: SculptNotes
        var multiresBefore: MultiresSculpt? = nil
        var multiresAfter: MultiresSculpt? = nil
    }

    static let most = 256

    var entries: [Entry] = []
    /// How many entries are applied: those before it can be undone, the rest redone.
    var position = 0
    /// The number of edits that had been made when each checkpoint was set.
    var checkpoints: [String: Int] = [:]
    /// Content key of the sculpt as this history left it.
    var key: String
    var notes: SculptNotes
}

extension AgentSession {
    /// The history of a sculpt, started afresh when the sculpt is no longer in the state it was left in.
    func sculptHistory(_ name: String) throws -> SculptHistory {
        guard let key = game.sculptFileKey(name) else { throw Fault("No sculpt named \(name)", code: "notFound") }
        let notes = game.sculptNotes(name)
        if let history = sculptDesk.histories[name], history.key == key, history.notes == notes { return history }
        return SculptHistory(key: key, notes: notes)
    }

    /// Remember an edit just made to the scene's sculpt. `before` is the state it replaced.
    func recordSculpt(_ name: String, label: String, before: Sculpt, notesBefore: SculptNotes, history: SculptHistory,
                      multiresBefore: MultiresSculpt? = nil, multiresAfter: MultiresSculpt? = nil) {
        guard var after = game.sculpt(name), let key = game.sculptFileKey(name) else { return }
        var history = history
        // An edit made after undoing leaves nothing to redo.
        history.entries.removeLast(history.entries.count - history.position)
        history.checkpoints = history.checkpoints.filter { $0.value <= history.position }
        let notes = game.sculptNotes(name)
        let change: SculptChange? = (multiresBefore == nil && multiresAfter == nil) ? after.change(since: before) : nil
        history.entries.append(.init(label: label, before: before, after: after, change: change,
                                     notesBefore: notesBefore, notesAfter: notes,
                                     multiresBefore: multiresBefore, multiresAfter: multiresAfter))
        if history.entries.count > SculptHistory.most {
            let dropped = history.entries.count - SculptHistory.most
            history.entries.removeFirst(dropped)
            history.checkpoints = history.checkpoints.compactMapValues { $0 >= dropped ? $0 - dropped : nil }
        }
        history.position = history.entries.count
        (history.key, history.notes) = (key, notes)
        sculptDesk.histories[name] = history
    }

    /// Step the scene's sculpt back or forward by one recorded edit.
    private func stepSculpt(_ name: String, _ entry: SculptHistory.Entry, backwards: Bool) throws {
        if let multires = backwards ? entry.multiresBefore : entry.multiresAfter {
            try game.setMultires(multires, named: name)
            try game.setSculptNotes(backwards ? entry.notesBefore : entry.notesAfter, for: name)
            return
        }
        let target = backwards ? entry.before : entry.after
        var stepped = false
        if let change = entry.change {
            // The change record puts back only the pages that differ. It is refused when the
            // pages are no longer the ones it knows, and then the whole state is set instead.
            stepped = (try? game.editSculpt(name) { sculpt in
                if backwards { try sculpt.undo(change) } else { try sculpt.redo(change) }
            }) != nil
        }
        if !stepped {
            if entry.multiresBefore != nil || entry.multiresAfter != nil { try game.setPlainSculpt(target, named: name) }
            else { try game.setSculpt(target, named: name) }
        }
        try game.setSculptNotes(backwards ? entry.notesBefore : entry.notesAfter, for: name)
    }

    func sculptCheckpoint(_ a: Arguments, remove: Bool, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), label = try a.string("checkpoint")
        try Sculpt.validateCheckpointName(label)
        var history = try sculptHistory(name)
        var report = try sculptReport(name, sculptNamed(name), since: nil, notes: game.sculptNotes(name), a, renderer: renderer)
        if remove {
            guard game.sculptCheckpointNames(name).contains(label) else { throw Fault("No checkpoint named \(label)") }
            game.removeSculptCheckpoint(label, for: name)
            history.checkpoints[label] = nil
        } else {
            try game.saveSculptCheckpoint(label, for: name)
            history.checkpoints[label] = history.position
        }
        sculptDesk.histories[name] = history
        report.history(history)
        return changed(report)
    }

    /// Restoring a named state after reload (or a branch) is one new, undoable edit.
    func restoreCheckpoint(_ label: String, _ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), history = try sculptHistory(name)
        let before = try game.sculptState(name), after = try game.sculptCheckpoint(label, for: name)
        var report = try sculptReport(name, after.sculpt, since: before.sculpt, notes: after.notes, a, renderer: renderer)
        report.level = after.multires?.activeLevel
        report.maxLevel = after.multires?.maxLevel
        report.hiddenGroups = after.notes.hiddenGroups.isEmpty ? nil : after.notes.hiddenGroups.sorted()
        if try a.bool("previewOnly", default: false) {
            report.previewOnly = true
            return report
        }
        try game.restoreSculpt(after, named: name)
        recordSculpt(name, label: "Restore \(label)", before: before.sculpt, notesBefore: before.notes, history: history,
                     multiresBefore: before.multires, multiresAfter: after.multires)
        if let recorded = sculptDesk.histories[name] { report.history(recorded) }
        return changed(report)
    }

    func sculptUndo(_ a: Arguments, redo: Bool, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name")
        var history = try sculptHistory(name)
        let start = try sculptNamed(name)
        var steps = try a.integer("count", default: 1)
        if let label = try a.optionalString("to") {
            guard a.fields["count"] == nil else { throw Fault("Give count or to, one of them") }
            guard let mark = history.checkpoints[label] else {
                let saved = game.sculptCheckpointNames(name)
                if saved.contains(label) { return try restoreCheckpoint(label, a, renderer: renderer) }
                let known = saved.joined(separator: ", ")
                throw Fault("No checkpoint named \(label) on this sculpt" + (known.isEmpty ? "" : "; there are \(known)"))
            }
            steps = redo ? mark - history.position : history.position - mark
            guard steps >= 0 else {
                throw Fault("Checkpoint \(label) is \(redo ? "behind" : "ahead of") the sculpt as it is; use \(redo ? "sculptUndo" : "sculptRedo")")
            }
        }
        let room = redo ? history.entries.count - history.position : history.position
        guard steps >= 0 else { throw Fault("count must be 0 or more") }
        guard steps <= room else {
            throw Fault(room == 0 ? "There is nothing to \(redo ? "redo" : "undo") on \(name) in this session"
                                  : "Only \(room) edit\(room == 1 ? "" : "s") of \(name) can be \(redo ? "redone" : "undone")")
        }
        // Look first: a picture that cannot be made must not leave the sculpt half way.
        var end = start, notes = game.sculptNotes(name)
        if steps > 0 {
            let last = redo ? history.entries[history.position + steps - 1] : history.entries[history.position - steps]
            (end, notes) = redo ? (last.after, last.notesAfter) : (last.before, last.notesBefore)
        }
        var report = try sculptReport(name, end, since: start, notes: notes, a, renderer: renderer)
        for _ in 0..<steps {
            try stepSculpt(name, history.entries[redo ? history.position : history.position - 1], backwards: !redo)
            history.position += redo ? 1 : -1
            (history.key, history.notes) = (game.sculptFileKey(name)!, game.sculptNotes(name))
            sculptDesk.histories[name] = history
        }
        if let mr = game.multires(name) { (report.level, report.maxLevel) = (mr.activeLevel, mr.maxLevel) }
        if redo { report.redone = steps } else { report.undone = steps }
        report.history(history)
        return changed(report)
    }
}
