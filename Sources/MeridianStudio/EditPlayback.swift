#if os(macOS)
import AppKit
import Meridian

/// Scrubbing and playing an edit in the viewport. Scrubbing poses one copy per
/// sequence at the clip's source tick, as the timeline poses a sequence: fast
/// and without stepping. Play runs the core's EditPlayer, which steps a fork
/// per clip from its sequence's start, exactly as a render does. Neither
/// touches the document.
extension Editor {
    /// The open edit, when the edit panel previews it in the viewport.
    var previewedEdit: (name: String, edit: Edit)? {
        guard shots.showingEdit, shots.previewEdit, !playing, let name = shots.edit, let edit = game.edits[name] else { return nil }
        return (name, edit)
    }

    var openEditTimeline: EditTimeline? { shots.edit.flatMap { game.edits[$0] }.flatMap { try? $0.timeline(game.cutscenes) } }

    func editPresentation() -> (game: Game, camera: Camera?)? {
        guard let (name, edit) = previewedEdit else { return nil }
        if shots.playingEdit, let live = shotCache.player, live.edit == name, live.token == token {
            guard let primary = live.player.primary else { return nil }
            return present(primary.game, through: primary.game.viewCamera)
        }
        guard let timeline = try? edit.timeline(game.cutscenes), timeline.duration > 0,
              let layer = timeline.layers(at: min(max(0, shots.editTick), timeline.duration - 1)).max(by: { $0.weight < $1.weight }),
              let posed = posedClip(timeline.spans[layer.clip], at: layer.tick) else { return nil }
        return present(posed, through: posed.viewCamera)
    }

    /// A sequence posed at a source tick with a clip's shot pinned, cached per sequence.
    private func posedClip(_ span: EditTimeline.Span, at tick: Int) -> Game? {
        if shotCache.editStages.token != token { shotCache.editStages = (token, [:]) }
        let key = "\(tick)/\(span.clip.shot ?? "")", sequence = span.clip.sequence
        if let cached = shotCache.editStages.games[sequence], cached.pose == key { return cached.game }
        guard let copy = shotCache.editStages.games[sequence]?.game ?? (try? game.fork()),
              (try? copy.playCutscene(sequence, at: tick)) != nil else { return nil }
        try? copy.pinShot(span.clip.shot)
        copy.pauseCutscene()
        shotCache.editStages.games[sequence] = (copy, key)
        return copy
    }

    func setEditTick(_ tick: Int) {
        let duration = openEditTimeline?.duration ?? 0
        shots.editTick = max(0, min(tick, max(0, duration - 1)))
        shotCache.player = nil
    }

    func toggleEditPlayback() {
        if shots.playingEdit { stopEditPlayback(); return }
        guard let timeline = openEditTimeline else { return }
        if shots.editTick >= timeline.duration - 1 { shots.editTick = 0 }
        shots.previewEdit = true
        shots.playingEdit = true
        runTransport()
    }

    func stopEditPlayback() {
        shots.playingEdit = false
        shotCache.player = nil
    }

    /// Step the live player by wall-clock ticks. A new player seeks by skipping,
    /// which runs nothing; each clip pays for its own preparation when it starts.
    func advanceEdit(by ticks: Int) {
        guard let name = shots.edit, let edit = game.edits[name], !playing else { stopEditPlayback(); return }
        if shotCache.player.map({ $0.edit != name || $0.token != token }) ?? true {
            guard let player = try? EditPlayer(game, edit: edit, warmup: 0) else { stopEditPlayback(); return }
            for _ in 0..<min(shots.editTick, player.duration) { player.skip() }
            shotCache.player = (name, token, player)
        }
        guard let player = shotCache.player?.player else { return }
        for _ in 0..<ticks where !player.finished {
            if (try? player.step()) == nil { stopEditPlayback(); return }
        }
        if player.finished {
            shots.editTick = max(0, player.duration - 1)
            stopEditPlayback()
        } else {
            shots.editTick = player.tick
        }
    }
}
#endif
