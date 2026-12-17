#if os(macOS)
import AppKit
import Meridian

/// Scrubbing and playing an edit in the viewport. Both run the edit's
/// preview, the core's EditPlayer stepping a fork per clip from its
/// sequence's start exactly as a render does, so a paused frame is the
/// played frame. Play hands each tick's sound to the live output; scrubbing
/// while paused is silent. Neither touches the document.
extension Editor {
    /// The open edit, when the edit panel previews it in the viewport.
    var previewedEdit: (name: String, edit: Edit)? {
        guard shots.showingEdit, shots.previewEdit, !playing, let name = shots.edit, let edit = game.edits[name] else { return nil }
        return (name, edit)
    }

    var openEditTimeline: EditTimeline? { shots.edit.flatMap { game.edits[$0] }.flatMap { try? $0.timeline(game.cutscenes) } }

    /// The open edit's preview, rebuilt after the document changes.
    func editPreview() -> EditPreview? {
        guard let name = shots.edit, let edit = game.edits[name] else { return nil }
        if let live = shotCache.preview, live.edit == name, live.token == token { return live }
        let made = try? EditPreview(game, name: name, edit: edit, token: token, at: shots.editTick)
        shotCache.preview = made
        return made
    }

    /// The clip with most weight, through its camera: what picks and guides line up with.
    func editPresentation() -> (game: Game, camera: Camera?)? {
        guard previewedEdit != nil, let preview = editPreview() else { return nil }
        guard (try? preview.seek(to: shots.editTick)) != nil, let primary = preview.player.primary else { return nil }
        return present(primary.game, through: primary.game.viewCamera)
    }

    /// The shot exposure the viewport adds to its own when one clip fills the frame.
    var editExposure: Float {
        guard previewedEdit != nil, let preview = editPreview(), (try? preview.seek(to: shots.editTick)) != nil,
              let single = preview.single else { return 0 }
        return preview.player.exposure(clip: single.clip)
    }

    func setEditTick(_ tick: Int) {
        let duration = openEditTimeline?.duration ?? 0
        shots.editTick = max(0, min(tick, max(0, duration - 1)))
    }

    func toggleEditPlayback() {
        if shots.playingEdit { stopEditPlayback(); return }
        guard let timeline = openEditTimeline else { return }
        if shots.editTick >= timeline.duration - 1 { shots.editTick = 0 }
        shots.previewEdit = true
        shots.playingEdit = true
        // Two ticks of silence ahead of the first, so timer jitter never starves the output.
        editSoundOutput()?.play([Float](repeating: 0, count: 3_200))
        runTransport()
    }

    func stopEditPlayback() {
        shots.playingEdit = false
        shotCache.soundOutput?.pause()
        // Release the output once its ramp has played, unless play resumed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.shots.playingEdit else { return }
                self.shotCache.soundOutput = nil
            }
        }
    }

    /// Play wall-clock ticks of the edit and hand their sound to the output.
    func advanceEdit(by ticks: Int) {
        guard !playing, let preview = editPreview() else { stopEditPlayback(); return }
        var sound = [Float]()
        do {
            try preview.seek(to: shots.editTick)
            for _ in 0..<ticks where !preview.player.finished { sound += try preview.advance(looping: shots.loopEdit) }
        } catch { report(error); stopEditPlayback(); return }
        if !sound.isEmpty { editSoundOutput()?.play(shots.muteEdit ? [Float](repeating: 0, count: sound.count) : sound) }
        if preview.player.finished {
            shots.editTick = max(0, preview.duration - 1)
            stopEditPlayback()
        } else {
            shots.editTick = preview.tick
        }
    }

    /// The live output for the edit's sound, opened on first use. Muted play
    /// still hands silence of the same length, so unmuting stays in sync.
    private func editSoundOutput() -> (any EditSoundOutput)? {
        if let output = shotCache.soundOutput { return output }
        guard audioEnabled else { return nil }
        do { shotCache.soundOutput = try shotCache.makeSoundOutput() }
        catch { report(StudioError.message("Audio unavailable: \(error.localizedDescription)")) }
        return shotCache.soundOutput
    }
}

/// Where the edit preview's sound goes: the live speaker, or a recorder in tests.
@MainActor protocol EditSoundOutput: AnyObject {
    func play(_ samples: [Float])
    func pause()
}

extension AppleSound: EditSoundOutput {
    func play(_ samples: [Float]) { enqueue(samples) }
    func pause() { drain() }
}
#endif
