#if os(macOS)
import Foundation
import Meridian
import SwiftUI

extension Editor {
    /// Saved checkpoints can outlive their undo positions. A negative index is a
    /// snapshot without a matching step in the current session.
    var sculptCheckpoints: [(name: String, index: Int)] {
        guard let name = sculptMode?.name else { return [] }
        return game.sculptCheckpointNames(name).map { ($0, history.checkpoint($0, for: name) ?? -1) }
            .sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }
    }

    /// Save or move a named checkpoint at the current undo position for the active sculpt.
    func setSculptCheckpoint(_ label: String) {
        guard let mode = sculptMode, !playing else { return }
        finishGesture()
        do {
            guard sculptBench?.session == nil, sculptBench?.preview == nil else {
                throw StudioError.message("Finish or cancel the stroke or preview first.")
            }
            try game.saveSculptCheckpoint(label, for: mode.name)
            token = UUID()
            updateHistory { $0.setCheckpoint(label, for: mode.name) }
            invalidate()
        } catch { report(error) }
    }

    /// Remove the saved state and its optional session history mark.
    func removeSculptCheckpoint(_ label: String) {
        guard let name = sculptMode?.name, !playing, sculptBench?.session == nil else { return }
        game.removeSculptCheckpoint(label, for: name)
        token = UUID()
        updateHistory { $0.removeCheckpoint(label, for: name) }
        invalidate()
    }

    /// Undo or redo along the session history to a named checkpoint of the active sculpt.
    func jumpToSculptCheckpoint(_ label: String) {
        guard let name = sculptMode?.name, !playing else { return }
        guard let mark = history.checkpoint(label, for: name) else {
            restoreSculptCheckpoint(label)
            return
        }
        jump(toUndoCount: mark)
    }

    /// A persistent checkpoint is independent of branches and the undo budget.
    func restoreSculptCheckpoint(_ label: String) {
        guard let name = sculptMode?.name, !playing, sculptBench?.session == nil else { return }
        finishGesture()
        endSculptPreview(apply: false)
        do {
            let state = editorState, before = try game.sculptState(name)
            let after = try game.sculptCheckpoint(label, for: name)
            try game.restoreSculpt(after, named: name)
            let step = SculptStep(name: name, edit: .restore(before: before, after: after), action: .notes)
            record("Restore \(label)", .sculpt(step), before: state)
            syncSculptBench()
        } catch { report(error) }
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

/// Panel controls for saved checkpoints, shared with the History popover.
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
                Button { editor.restoreSculptCheckpoint(item.name) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: here ? "bookmark.fill" : "bookmark")
                            .font(.system(size: 10)).foregroundStyle(here ? Ink.mint : Ink.gold)
                        Text(item.name).font(.system(size: 11, weight: here ? .semibold : .regular))
                            .foregroundStyle(here ? Ink.mint : Ink.text).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(here ? "here" : item.index < 0 ? "saved" : "step \(item.index)").font(.system(size: 10)).monospacedDigit().foregroundStyle(Ink.muted)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("Return to \(item.name)")
                GlyphButton("xmark", "Remove checkpoint") { editor.removeSculptCheckpoint(item.name) }
            }.frame(height: 24)
        }
        sculptNote("Named states are saved with the scene. A saved state outside this undo history restores as one edit.")
    }

    private func save() {
        let trimmed = mode.checkpointName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        editor.setSculptCheckpoint(trimmed)
        editor.changeSculptMode(store: false) { $0.checkpointName = "" }
    }
}
#endif
