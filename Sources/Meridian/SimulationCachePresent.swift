import Foundation

extension SimulationCachePlayer {
    /// Restore whole tick `n` straight into `game`, another copy of the scene
    /// the player was opened for. A viewport playing from a cache restores
    /// each tick in place this way: one decode and one restore, where
    /// `adoptSimulation(from: seek(n))` costs a second restore and an encode.
    public func restore(_ n: Int, into game: Game) throws {
        try restoreFrame(n, into: game)
    }

    /// Independent live checkpoint for stepping past a partial cache. An old
    /// or torn file can still be scrubbed even when it has no exact handoff.
    public func continuation() throws -> Game? {
        guard lossless, exact, finished, manifest.continuationKey != nil,
              game.particleSystemCount == 0 else { return nil }
        let copy = try game.fork()
        guard try restoreFrame(frames - 1, into: copy, continuing: true) else { return nil }
        guard copy.particleSystemCount == 0 else { return nil }
        copy.lastFootfall = reader.stats.lastFootfall
        return copy
    }

    /// Scrubbing is silent. Only a matching checkpoint can promote the
    /// compact picture grids to simulation state without stepping from zero.
    @discardableResult private func restoreFrame(_ n: Int, into game: Game, continuing: Bool = false) throws -> Bool {
        let active = try game.restoreSimulation(columns(at: n), resumingBake: continuing)
        game.presentationFraction = 0
        guard !active.isEmpty else { return true }
        guard lossless, exact, n == frames - 1,
              let checkpoint = reader.readSmokeCheckpoint(for: n, matching: game),
              Set(checkpoint.keys) == active else { return false }
        game.smokeStates = checkpoint
        return true
    }

    /// Present fractional tick `t` straight into `game`, blending cached states
    /// (including active smoke voxel grids) on either side without an extra copy.
    public func present(at t: Double, velocity: Bool = false, into game: Game) throws {
        guard t.isFinite, t >= 0, t <= Double(frames - 1) else {
            throw SimulationCacheError.range("time \(t) is outside the cache's 0...\(frames - 1)")
        }
        let n = Int(t.rounded(.down)), f = t - Double(n)
        if f == 0 || n + 1 >= frames {
            try restore(n, into: game)
            return
        }
        let a = try columns(at: n), b = try columns(at: n + 1)
        try game.restoreSimulation(SimulationBlend.blend(a, b, f, velocity: velocity), blended: true)
        game.presentationFraction = SimulationBlend.offset(f)
    }
}

extension SimulationCache {
    /// A cache's manifest, without a scene: what an editor needs to resume a
    /// bake with the settings the file was started with.
    public static func manifest(of url: URL) -> SimulationCacheManifest? {
        (try? SimulationCacheReader(url: url))?.manifest
    }
}
