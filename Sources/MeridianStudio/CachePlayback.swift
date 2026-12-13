#if os(macOS)
import Foundation
import Meridian

/// The sequence preview presents ticks from the open sequence's cache when
/// one covers them: scrubs restore a cached frame on the play session's clock,
/// and Play restores each following tick in place instead of stepping.
/// Both act on the preview's own copy of the scene, which Stop discards, so
/// the document, its undo history and its dirty flag never change.
extension Editor {
    /// The cache the next preview clock may read: the open sequence's, unmuted.
    var previewCache: (url: URL, sequence: String)? {
        guard let url = sequenceCacheURL, timeline.muted.isEmpty, timeline.soloed.isEmpty else { return nil }
        return (url, sequenceName)
    }

    /// Advance a playing sequence preview from its cache. False to step live:
    /// no cache, a tick past its end, or anything but the open sequence playing.
    func advanceCached(seconds: Double) -> Bool {
        guard playing, !testingPhysics, let clock = sequenceClock, let playback = game.playback,
              playback.name == sequenceName, !playback.paused else { return false }
        guard let player = cachedPlayer(clock) else {
            caches.presenting = false
            return false
        }
        caches.remainder += seconds * 60
        let ticks = Int(caches.remainder.rounded(.down))
        caches.remainder -= Double(ticks)
        guard ticks > 0 else { return true }
        let target = playback.tick + ticks
        guard target < player.frames else {
            caches.presenting = false
            return false
        }
        do { try player.restore(target, into: game) } catch {
            caches.playback = nil
            caches.presenting = false
            report(error)
            return false
        }
        caches.presenting = true
        return true
    }

    /// The main actor's player for this clock, opened off the main actor on first use.
    private func cachedPlayer(_ clock: SequenceSimulation) -> SimulationCachePlayer? {
        if let current = caches.playback, current.clock === clock { return current.player }
        caches.playback = nil
        guard previewCache != nil, caches.opening !== clock else { return nil }
        caches.opening = clock
        caches.remainder = 0
        Task { [weak self] in
            let player = await clock.playbackPlayer()
            // `opening` stays set, so a clock without a usable cache is asked only once.
            guard let self, self.sequenceClock === clock else { return }
            if let player { self.caches.playback = (clock, player) }
        }
        return nil
    }
}
#endif
