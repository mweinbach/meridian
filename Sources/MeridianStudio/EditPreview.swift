#if os(macOS)
import Foundation
import Meridian

/// The edit as the viewport scrubs and plays it: one EditPlayer, the same
/// one a render runs, so a paused or scrubbed frame is the frame playback
/// and the movie show at that tick. Upcoming clips are prepared a slice at a
/// time while earlier ones play, so a cut never waits for its clip's fork to
/// step to its first source tick. None of it touches the document.
@MainActor final class EditPreview {
    let edit: String
    let token: UUID
    private let base: Game
    private let cut: Edit
    private(set) var player: EditPlayer
    /// A player waiting at the start with its first clip prepared, so a loop wraps without stalling.
    private var wrap: EditPlayer?
    // Carry sample phase across loops, even for a one-frame preview. Seek
    // discards the carry because it establishes a new absolute mix origin.
    private var loopFrame = 0
    private var leadSamples = 0
    /// A clip's source is ready this many ticks before the clip starts.
    static let lead = 6

    init(_ base: Game, name: String, edit: Edit, token: UUID, at tick: Int) throws {
        self.base = base
        self.edit = name
        self.token = token
        let start = try EditPlayer(base, edit: edit)
        player = start
        cut = start.edit
        player.keepsSeekCheckpoints = true
        try player.seek(to: tick)
    }

    var tick: Int { player.tick }
    var duration: Int { player.duration }

    /// True when the current tick has an active grade or overlay that must be
    /// composited through `EditMixView` rather than drawn as a raw single clip.
    var needsComposite: Bool {
        player.layers.contains { player.timeline.allSpans[$0.clip].clip.video != nil || $0.clip >= player.timeline.spans.count }
            || player.hasActiveGrade() || !EditOverlayRenderer.active(cut.overlays, at: tick).isEmpty
    }

    /// The clip that fills the frame alone at full weight, which the viewport
    /// draws directly; nil inside a dissolve, fade, grade or overlay, which must be mixed.
    var single: (clip: Int, game: Game)? {
        guard !needsComposite else { return nil }
        let layers = player.layers
        guard layers.count == 1, layers[0].weight == 1, let game = try? player.game(clip: layers[0].clip) else { return nil }
        return (layers[0].clip, game)
    }

    /// Preserve bounded simulation history and movie readers while scrubbing.
    func seek(to target: Int) throws {
        let target = max(0, min(target, duration))
        guard target != tick else { return }
        wrap = nil
        loopFrame = 0
        leadSamples = 0
        try player.seek(to: target)
    }

    /// One tick of playback: its sound, then the step. Looping wraps to a
    /// player prepared during the last clip.
    func advance(looping: Bool) throws -> [Float] {
        let frames = EditAudioMixer.framesPerTick
        var samples = [Float]()
        while leadSamples < frames && !player.finished {
            var chunk = try player.withVideoPreviews { try player.sound() }
            try player.step()
            if player.finished, let pictures = EditFrameGrid(cut.pictureRate).boundary(duration) {
                let next = loopFrame + pictures, rate = cut.pictureRate
                let delta = rate.sample(next) - rate.sample(loopFrame) - duration * frames
                if delta > 0 { chunk += player.soundtrackTail().prefix(delta * 2) }
                if delta < 0 { chunk.removeLast(-delta * 2) }
                loopFrame = next
            }
            samples += chunk
            leadSamples += chunk.count / 2
            if player.finished && looping {
                player = try wrap ?? EditPlayer(base, edit: cut)
                player.keepsSeekCheckpoints = true
                wrap = nil
            }
            if !looping { wrap = nil }
            try prepareAhead(looping: looping)
        }
        leadSamples = max(0, leadSamples - frames)
        return samples
    }

    /// Spread the next clip's preparation over the ticks before it starts.
    private func prepareAhead(looping: Bool) throws {
        if let next = player.upcoming {
            try player.prepareAhead(steps: Self.slice(next.steps, within: next.startsIn))
        } else if looping {
            let start = try wrap ?? EditPlayer(base, edit: cut)
            wrap = start
            if let next = start.upcoming { try start.prepareAhead(steps: Self.slice(next.steps, within: duration - tick)) }
        }
    }

    /// Steps to take this tick so `steps` finish `lead` ticks before `ticks` run out.
    static func slice(_ steps: Int, within ticks: Int) -> Int {
        let room = ticks - lead
        return room <= 0 ? steps : (steps + room - 1) / room
    }

    /// The mixed scene-linear frame at the playhead, with each shot's exposure
    /// and active grades, as an edit render mixes it. `view` frames each clip's camera.
    func picture(_ renderer: FrameRenderer, settings: RenderSettings, assetRoot: URL? = nil,
                 view: (Camera) -> Camera = { $0 }) throws -> HDRFrame {
        try player.withVideoPreviews {
            try player.picture(renderer, settings: settings, display: true, fresh: false,
                               frameIndex: tick, assetRoot: assetRoot, view: view)
        }
    }
}
#endif
