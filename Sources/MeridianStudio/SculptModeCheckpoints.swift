#if os(macOS)
import Foundation
import Meridian
import SwiftUI

extension Editor {
    /// Named session checkpoints for the active sculpt, sorted by undo position then name.
    /// Checkpoints belong to the session's undo history and are not saved with the scene.
    var sculptCheckpoints: [(name: String, index: Int)] {
        guard let name = sculptMode?.name, let table = history.checkpoints[name] else { return [] }
        return table.map { ($0.key, $0.value) }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }
    }

    /// Save or move a named checkpoint at the current undo position for the active sculpt.
    func setSculptCheckpoint(_ label: String) {
        guard let mode = sculptMode, !playing else { return }
        finishGesture()
        do {
            try Sculpt.validateCheckpointName(label)
            updateHistory { $0.setCheckpoint(label, for: mode.name) }
            invalidate()
        } catch { report(error) }
    }

    /// Remove a named checkpoint from the current session.
    func removeSculptCheckpoint(_ label: String) {
        guard let name = sculptMode?.name else { return }
        updateHistory { $0.removeCheckpoint(label, for: name) }
    }

    /// Undo or redo along the session history to a named checkpoint of the active sculpt.
    func jumpToSculptCheckpoint(_ label: String) {
        guard let name = sculptMode?.name, !playing else { return }
        guard let mark = history.checkpoint(label, for: name) else {
            let known = (history.checkpoints[name]?.keys.sorted() ?? []).joined(separator: ", ")
            report(StudioError.message("No checkpoint named \(label) in this session" + (known.isEmpty ? "" : "; there are \(known)")))
            return
        }
        jump(toUndoCount: mark)
    }

    /// Undo to a named checkpoint (refuses if ahead of the current state, matching `sculptUndo(to:)`).
    func undoSculpt(to label: String) {
        guard let name = sculptMode?.name, !playing else { return }
        guard let mark = history.checkpoint(label, for: name) else {
            jumpToSculptCheckpoint(label)
            return
        }
        guard mark <= history.undo.count else {
            report(StudioError.message("Checkpoint \(label) is ahead of the sculpt as it is; use redo"))
            return
        }
        jump(toUndoCount: mark)
    }

    /// Redo to a named checkpoint (refuses if behind the current state, matching `sculptRedo(to:)`).
    func redoSculpt(to label: String) {
        guard let name = sculptMode?.name, !playing else { return }
        guard let mark = history.checkpoint(label, for: name) else {
            jumpToSculptCheckpoint(label)
            return
        }
        guard mark >= history.undo.count else {
            report(StudioError.message("Checkpoint \(label) is behind the sculpt as it is; use undo"))
            return
        }
        jump(toUndoCount: mark)
    }
}

/// Panel controls for session checkpoints, shared with the History popover.
struct SculptCheckpointsSection: View {
    @ObservedObject var editor: Editor
    let mode: SculptMode

    var body: some View {
        let items = editor.sculptCheckpoints
        let current = editor.history.undo.count
        HStack(spacing: 5) {
            TextField("Checkpoint name", text: Binding(get: { mode.checkpointName }, set: { v in
                editor.changeSculptMode(store: false) { $0.checkpointName = v }
            }), onCommit: save).textFieldStyle(.roundedBorder).controlSize(.small)
            Button("Save", action: save).controlSize(.small)
                .disabled(mode.checkpointName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        ForEach(items, id: \.name) { item in
            let here = item.index == current
            HStack(spacing: 5) {
                Button { editor.jumpToSculptCheckpoint(item.name) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: here ? "bookmark.fill" : "bookmark")
                            .font(.system(size: 10)).foregroundStyle(here ? Ink.mint : Ink.gold)
                        Text(item.name).font(.system(size: 11, weight: here ? .semibold : .regular))
                            .foregroundStyle(here ? Ink.mint : Ink.text).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(here ? "here" : "step \(item.index)").font(.system(size: 10)).monospacedDigit().foregroundStyle(Ink.muted)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("Jump undo history to \(item.name)")
                GlyphButton("xmark", "Remove checkpoint") { editor.removeSculptCheckpoint(item.name) }
            }.frame(height: 24)
        }
        sculptNote("Checkpoints belong to this session's undo history and are not saved with the scene, matching sculptCheckpoint.")
    }

    private func save() {
        let trimmed = mode.checkpointName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        editor.setSculptCheckpoint(trimmed)
        editor.changeSculptMode(store: false) { $0.checkpointName = "" }
    }
}
#endif
