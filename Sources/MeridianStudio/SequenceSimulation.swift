#if os(macOS)
import Meridian

/// One play session owns a simulation clock. Scrub requests share a few
/// clean checkpoints, never mutable state with the viewport.
actor SequenceSimulation {
    private let spacing: Int
    private var checkpoints: [Int:Game]
    private var last: (tick: Int, game: Game)?

    init(start: sending Game, duration: Int) {
        spacing = max(120,(duration+5)/6)
        checkpoints = [0:start]
    }

    func frame(at target: Int, aspect: Float?) throws -> sending Game {
        try Task.checkCancellation()
        guard var time = checkpoints.keys.filter({ $0 <= target }).max(),
              var source = checkpoints[time] else { throw SceneError.invalidSnapshot }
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
}
#endif
