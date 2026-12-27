#if os(macOS)
import Foundation
import Meridian

/// One play session owns a simulation clock. Scrub requests share a few
/// clean checkpoints, never mutable state with the viewport. When the
/// sequence has a lossless cache baked from this scene, ticks it holds are
/// restored from it instead of stepped.
actor SequenceSimulation {
    private let spacing: Int
    private var checkpoints: [Int:Game]
    private var last: (tick: Int, game: Game)?
    private let cache: (url: URL, sequence: String)?
    /// Opened on the first request; nil when the file is missing, stale or lossy.
    private var player: SimulationCachePlayer??
    /// True when the last frame came from the cache.
    private(set) var cached = false

    init(start: sending Game, duration: Int, cache: (url: URL, sequence: String)? = nil) {
        spacing = max(120,(duration+5)/6)
        checkpoints = [0:start]
        self.cache = cache
    }

    func frame(at target: Int, aspect: Float?) throws -> sending Game {
        try Task.checkCancellation()
        if let player = openCache(), target < player.frames {
            let next = try player.seek(target).fork()
            try Task.checkCancellation()
            cached = true
            if let aspect { _ = next.scene(aspect:aspect) }
            return next
        }
        cached = false
        guard var time = checkpoints.keys.filter({ $0 <= target }).max(),
              var source = checkpoints[time] else {
            throw SceneError.invalidSnapshot(reason: "No simulation checkpoint at or before tick \(target)")
        }
        if let last, last.tick <= target, last.tick > time {
            time = last.tick
            source = last.game
        }
        let next = try source.fork()
        while time < target {
            try Task.checkCancellation()
            let count = min(4,target-time,spacing-time%spacing)
            next.step(ticks:count)
            time += count
            if time.isMultiple(of:spacing) { checkpoints[time] = try next.fork() }
        }
        try Task.checkCancellation()
        if !time.isMultiple(of:spacing) { last = (time,try next.fork()) }
        // Preparing a late breaker can require the whole previous wash.
        // Leave the viewport a warm ocean and deformed character.
        if let aspect { _ = next.scene(aspect:aspect) }
        try Task.checkCancellation()
        return next
    }

    /// A second player for the main actor to play ticks from; nil without a usable cache.
    func playbackPlayer() -> sending SimulationCachePlayer? {
        guard let cache, let opened = openCache(), checkpoints[opened.frames - 1] != nil,
              let start = try? checkpoints[0]?.fork() else { return nil }
        return try? SimulationCachePlayer(url: cache.url, scene: start, source: SimulationCacheSource(sequence: cache.sequence))
    }

    /// Lossy frames are for renders only; stepping on from one would drift.
    /// Use the exact smoke checkpoint when present. A damaged or missing
    /// checkpoint leaves the original live start in charge of later ticks.
    private func openCache() -> SimulationCachePlayer? {
        if let player { return player }
        var opened: SimulationCachePlayer?
        if let cache, let start = checkpoints[0],
           let candidate = try? SimulationCachePlayer(url: cache.url, scene: start, source: SimulationCacheSource(sequence: cache.sequence)),
           candidate.lossless, candidate.exact {
            opened = candidate
            let end = candidate.frames - 1
            if end > 0, let seeded = try? candidate.continuation() { checkpoints[end] = seeded }
        }
        player = .some(opened)
        return opened
    }
}
#endif
