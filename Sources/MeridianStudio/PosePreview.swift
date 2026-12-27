#if os(macOS)
import Foundation
import Meridian

/// A presentation copy for pose mode, like `PoseStage`: a clip being edited
/// plays alone on its entity at the clip playhead, and a sequence target
/// stages the sequence while the timeline is closed. The authored game is
/// never touched, so saves and undo are unaffected.
@MainActor final class PosePreview {
    let game: Game
    weak var source: Game?
    let token: UUID
    let target: PoseKeyTarget
    var clip: PoseClip?
    var shot: Cutscene?
    var tick = Int.min

    init(game: Game, source: Game, token: UUID, target: PoseKeyTarget) {
        self.game = game
        self.source = source
        self.token = token
        self.target = target
    }
}

extension Editor {
    /// The game pose mode shows instead of the authored one, or nil when the authored game (or the timeline's stage) is right.
    func posePreviewGame() -> Game? {
        guard let mode = posed else { posePreview = nil; return nil }
        switch mode.target {
        case .entity: posePreview = nil; return nil
        case .sequence where posing || sequence == nil: posePreview = nil; return nil
        default: break
        }
        if let current = posePreview, current.source === game, current.target == mode.target, current.token == token || pending != nil {
            if pending != nil { followPreview(current.game, except: mode.entity) }
        } else {
            guard let copy = try? game.fork(suspendingGameplay: true) else { posePreview = nil; return nil }
            posePreview = PosePreview(game: copy, source: game, token: token, target: mode.target)
        }
        guard let preview = posePreview else { return nil }
        do {
            switch mode.target {
            case .clip(let name):
                guard let clip = game.poseClips[name], var actor = game.entities[mode.entity] else { posePreview = nil; return nil }
                if preview.clip != clip {
                    try preview.game.setPoseClip(clip, named: name)
                    preview.clip = clip
                }
                let tick = Int(min(Double(mode.clipTick), clip.duration))
                actor.poseStack = PoseStack(layers: [PoseLayer(clip: name, blend: .override, start: preview.game.tick - tick, loop: false)])
                if preview.game.entities[mode.entity] != actor { try preview.game.upsert(actor) }
            case .sequence:
                guard let shot = sequence?.mixed(timeline) else { posePreview = nil; return nil }
                let tick = max(0, min(shot.duration - 1, sequenceTick))
                if preview.shot != shot {
                    try preview.game.setCutscene(shot, named: sequenceName)
                    preview.shot = shot
                    preview.tick = Int.min
                }
                if preview.tick != tick {
                    try preview.game.playCutscene(sequenceName, at: tick)
                    preview.game.pauseCutscene()
                    preview.tick = tick
                }
            case .entity: return nil
            }
        } catch { posePreview = nil; return nil }
        return preview.game
    }

    /// Mirror a gesture's live object changes without a fresh copy. The clip preview owns its actor's stack.
    private func followPreview(_ copy: Game, except id: String) {
        let changes = EntityDelta.diff(copy.entities, game.entities).filter { $0.id != id }.map { (id: $0.id, value: $0.after) }
        if !changes.isEmpty, (try? copy.apply(changes)) == nil { posePreview = nil }
    }

    // MARK: Playback

    /// Replay a one-shot from the beginning after reaching its last frame.
    func togglePosePlayback() { togglePosePlayback(dialogue: nil) }

    func togglePosePlayback(dialogue: EditAudioClip?) {
        guard var mode = posed else { return }
        if case .clip(let name) = mode.target {
            mode.playing.toggle()
            if mode.playing, let clip = game.poseClips[name], !clip.loops, mode.clipTick >= Int(clip.duration) { mode.clipTick = 0 }
            poseMode = mode
            if mode.playing { runPosePlayback(dialogue: dialogue) }
        } else if mode.target == .sequence, sequence != nil {
            playOrPauseSequence()
        }
    }

    private func runPosePlayback(dialogue: EditAudioClip?) {
        Task { @MainActor [weak self] in
            var output: (any EditSoundOutput)?
            if dialogue != nil, let self, self.audioEnabled {
                do { output = try self.shotCache.makeSoundOutput() }
                catch { self.report(error) }
            }
            defer { output?.pause() }
            var last = Date()
            while let self, let mode = self.posed, mode.playing, case .clip(let name) = mode.target, let clip = self.game.poseClips[name] {
                try? await Task.sleep(for: .milliseconds(16))
                let now = Date(), ticks = Int((now.timeIntervalSince(last) * 60).rounded(.down))
                guard ticks > 0, var next = self.poseMode, next.playing else { continue }
                last = last.addingTimeInterval(Double(ticks) / 60)
                let length = max(1, Int(clip.duration))
                if let dialogue, let output {
                    for i in 0..<min(ticks, 6) {
                        let tick = (next.clipTick + i) % (length + 1)
                        if !clip.loops && next.clipTick + i >= length { break }
                        output.play(self.faceDialogue(dialogue, at: tick, length: length + 1))
                    }
                }
                if !clip.loops && next.clipTick + ticks >= length {
                    next.clipTick = length
                    next.playing = false
                } else {
                    next.clipTick = (next.clipTick + ticks) % (length + 1)
                }
                self.poseMode = next
            }
        }
    }

    func setClipTick(_ tick: Int) {
        guard var mode = poseMode, case .clip(let name) = mode.target, let clip = game.poseClips[name] else { return }
        mode.clipTick = max(0, min(Int(clip.duration), tick))
        poseMode = mode
    }
}
#endif
