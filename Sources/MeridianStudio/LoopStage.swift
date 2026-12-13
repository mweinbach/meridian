#if os(macOS)
import Foundation
import Meridian

/// World-clock loops posed and played on the timeline's staged copy. Every
/// loop is shifted to the world time that puts the open loop at the playhead,
/// so loops that overlap stay in step; the authored game never changes.
extension Editor {
    func posedLoop(_ stage: PoseStage) -> Game? {
        guard let name = timeline.loop, let doc = timelineDocument else { return nil }
        let key = "loop:" + name, t = max(0, min(doc.duration, timeline.loopTick))
        guard stage.name != key || stage.shot != doc || stage.tick != t || pending != nil else { return stage.game }
        if stage.game.playback != nil { stage.game.stopCutscene() }
        let shift = stage.game.tick - (t + (game.animations[name]?.offset ?? 0))
        for (other, loop) in game.animations {
            var posed = loop
            let offset = ((loop.offset ?? 0) + shift) % loop.duration
            posed.offset = offset == 0 ? nil : offset
            guard (try? stage.game.setLoop(posed, named: other)) != nil else { self.stage = nil; return nil }
        }
        stage.name = key
        stage.shot = doc
        stage.tick = t
        return stage.game
    }

    func toggleLoopPlayback() {
        guard timeline.loop != nil, timelineDocument != nil, !playing else { shots.playingLoop = false; return }
        shots.playingLoop.toggle()
        if shots.playingLoop { finishGesture(); runTransport() }
    }

    func advanceLoop(by ticks: Int) {
        guard showingTimeline, !playing, timeline.loop != nil, let doc = timelineDocument else { shots.playingLoop = false; return }
        timeline.loopTick = (timeline.loopTick + ticks) % max(1, doc.duration)
    }
}
#endif
