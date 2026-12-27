#if os(macOS)
import Foundation
import Meridian

/// A presentation copy of the scene, posed at the playhead while the timeline
/// is open. The authored game never carries a playback, so saves, history and
/// physics previews are unaffected. The copy never steps: cloth, water and
/// other simulated motion show their authored state, as in a paused edit.
@MainActor final class PoseStage {
    let game: Game
    weak var source: Game?
    let token: UUID
    var name = ""
    var shot: Cutscene?
    var tick = -1
    var pinned: String?

    init(game: Game, source: Game, token: UUID) {
        self.game = game
        self.source = source
        self.token = token
    }
}

extension Editor {
    /// Pose the viewport at the playhead, a sequence or a loop, outside Play.
    var posing: Bool { showingTimeline && !playing && (timeline.loop == nil ? sequence != nil : timelineDocument != nil) && loadingScene == nil }

    /// The game the viewport draws.
    var presented: (game: Game, camera: Camera?) {
        if let preview = posePreviewGame() { return (preview, game.camera) }
        if let shown = shotPresentation() { return shown }
        if let checker = uvCheckerGame() { return (checker, game.camera) }
        guard let staged = stagedGame() else { return (game, nil) }
        return (staged, timeline.lookThrough ? nil : game.camera)
    }

    func presentedScene(aspect: Float) -> RenderScene {
        let (shown, camera) = presented
        let source = shown === game ? retopologyStage() ?? shown : shown
        showModelingView(in: source)
        showPaint(in: source)
        showGroom(in: source)
        showSculptMode(in: source)
        showWeightPaint(in: source)
        return source.scene(from: camera, aspect: aspect, soloCollection: playing ? nil : soloCollection,
                            pinned: Set(selectedIDs))
    }

    func stagedGame() -> Game? {
        guard posing else { stage = nil; return nil }
        if let current = stage, current.source === game, current.token == token || pending != nil {
            if pending != nil { follow(current.game) }
        } else {
            guard let copy = try? game.fork() else { stage = nil; return nil }
            stage = PoseStage(game: copy, source: game, token: token)
        }
        guard let stage else { return nil }
        if timeline.loop != nil { return posedLoop(stage) }
        guard let original = sequence else { self.stage = nil; return nil }
        if stage.name.hasPrefix("loop:") { self.stage = nil; return stagedGame() }
        let shot = original.mixed(timeline)
        let tick = max(0, min(original.duration - 1, sequenceTick))
        if stage.shot != shot || stage.name != sequenceName {
            guard (try? stage.game.setCutscene(shot, named: sequenceName)) != nil else { self.stage = nil; return nil }
            stage.shot = shot
            stage.name = sequenceName
            stage.tick = -1
        }
        let pinned = shots.pinned.flatMap { original.shot(named: $0) == nil ? nil : $0 }
        if stage.tick != tick || stage.pinned != pinned {
            guard (try? stage.game.playCutscene(sequenceName, at: tick)) != nil else { self.stage = nil; return nil }
            if let pinned { try? stage.game.pinShot(pinned) }
            stage.game.pauseCutscene()
            stage.tick = tick
            stage.pinned = pinned
        }
        return stage.game
    }

    /// Mirror a gesture's live changes without a fresh copy: objects, sky and loops.
    func follow(_ copy: Game) {
        let changes = EntityDelta.diff(copy.entities, game.entities).map { (id: $0.id, value: $0.after) }
        if !changes.isEmpty, (try? copy.apply(changes)) == nil { stage = nil; return }
        if copy.environment != game.environment { copy.environment = game.environment }
        for name in Set(copy.animations.keys).union(game.animations.keys) where copy.animations[name] != game.animations[name] {
            if (try? copy.setLoop(game.animations[name], named: name)) == nil { stage = nil; return }
        }
    }
}
#endif
