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
}

extension SimulationCache {
    /// A cache's manifest, without a scene: what an editor needs to resume a
    /// bake with the settings the file was started with.
    public static func manifest(of url: URL) -> SimulationCacheManifest? {
        (try? SimulationCacheReader(url: url))?.manifest
    }
}
