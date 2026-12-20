import Foundation

extension SimulationCachePlayer {
    /// Restore whole tick `n` straight into `game`, another copy of the scene
    /// the player was opened for. A viewport playing from a cache restores
    /// each tick in place this way: one decode and one restore, where
    /// `adoptSimulation(from: seek(n))` costs a second restore and an encode.
    public func restore(_ n: Int, into game: Game) throws {
        try game.restoreSimulation(columns(at: n))
        game.presentationFraction = 0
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
