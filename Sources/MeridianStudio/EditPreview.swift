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
    /// A clip's source is ready this many ticks before the clip starts.
    static let lead = 6

    init(_ base: Game, name: String, edit: Edit, token: UUID, at tick: Int) throws {
        self.base = base
        self.edit = name
        cut = edit
        self.token = token
        player = try EditPlayer(base, edit: edit)
        for _ in 0..<min(tick, player.duration) { player.skip() }
    }

    var tick: Int { player.tick }
    var duration: Int { player.duration }

    /// True when the current tick has an active grade or overlay that must be
    /// composited through `EditMixView` rather than drawn as a raw single clip.
    var needsComposite: Bool {
        player.hasActiveGrade() || !EditOverlayRenderer.active(cut.overlays, at: tick).isEmpty
    }

    /// The clip that fills the frame alone at full weight, which the viewport
    /// draws directly; nil inside a dissolve, fade, grade or overlay, which must be mixed.
    var single: (clip: Int, game: Game)? {
        guard !needsComposite else { return nil }
        let layers = player.layers
        guard layers.count == 1, layers[0].weight == 1, let game = try? player.game(clip: layers[0].clip) else { return nil }
        return (layers[0].clip, game)
    }

    /// Move the playhead without sound. Forward, the player plays silently
    /// when that is cheaper than starting the clips there cold; either way
    /// each clip's game is the one playback reaches.
    func seek(to target: Int) throws {
        let target = max(0, min(target, duration))
        guard target != tick else { return }
        let cold = player.timeline.layers(at: target).map(\.tick).max() ?? 0
        if target > tick && target - tick <= cold {
            while tick < target {
                _ = try player.sound()
                try player.step()
            }
        } else {
            player = try wrap.flatMap { target == 0 ? $0 : nil } ?? EditPlayer(base, edit: cut)
            wrap = nil
            for _ in 0..<target { player.skip() }
        }
    }

    /// One tick of playback: its sound, then the step. Looping wraps to a
    /// player prepared during the last clip.
    func advance(looping: Bool) throws -> [Float] {
        let samples = try player.sound()
        try player.step()
        if player.finished && looping {
            player = try wrap ?? EditPlayer(base, edit: cut)
            wrap = nil
        }
        if !looping { wrap = nil }
        try prepareAhead(looping: looping)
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
        try player.picture(renderer, settings: settings, display: true, fresh: false,
                           frameIndex: tick, assetRoot: assetRoot, view: view)
    }
}
#endif
