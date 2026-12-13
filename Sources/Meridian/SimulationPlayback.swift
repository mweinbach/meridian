import Foundation

/// Plays sequences in game from baked caches instead of simulating them.
/// A sequence named `X` uses `X.mcache` in the folder when its first tick
/// matches the cache's first frame exactly; each tick then restores the next
/// cached frame. When the cache ends, the game simulates on from the last
/// frame, which equals the stepped state, so play continues seamlessly.
/// A missing, stale, lossy or offline-quality cache, or a sequence started
/// anywhere but its first tick, simply simulates live. While a cache plays,
/// input is ignored as it is for any sequence, and per-tick hooks and
/// simulation-driven sounds (impacts, splashes) do not run.
public final class BakedPlayback {
    public let folder: URL
    /// Why the last sequence started live, or nil when it played from its cache.
    public private(set) var fallback: String?
    /// Ticks presented from caches so far.
    public private(set) var presented = 0
    /// The sequence playing from its cache now, if any.
    public var playing: String? { reader == nil ? nil : sequence }
    private var reader: SimulationCacheReader?
    private var sequence: String?
    private var checked: (name: String, tick: Int)?

    init(folder: URL) { self.folder = folder }

    public func url(for sequence: String) -> URL {
        folder.appendingPathComponent(String(sequence.map { "/\\:".contains($0) ? "_" : $0 }) + "." + SimulationCache.fileExtension)
    }

    /// Open the cache when `game` stands at the first tick of a sequence.
    func begin(_ game: Game, sequence name: String) {
        checked = (name, game.tick)
        reader = nil
        sequence = name
        let url = url(for: name)
        guard FileManager.default.fileExists(atPath: url.path) else { fallback = "no cache at \(url.path)"; return }
        do {
            let cache = try SimulationCacheReader(url: url)
            guard cache.manifest.source == SimulationCacheSource(sequence: name) else {
                fallback = "\(url.lastPathComponent) holds \(cache.manifest.source.label)"
                return
            }
            guard cache.manifest.floatBits == nil, cache.manifest.quality?.isExact != false else {
                fallback = "\(url.lastPathComponent) is lossy or baked at offline quality"
                return
            }
            guard cache.frameCount > 1, try cache.columns(at: 0) == game.simulationColumns() else {
                fallback = "\(url.lastPathComponent) was baked from a different start"
                return
            }
            reader = cache
            fallback = nil
        } catch { fallback = "\(url.lastPathComponent): \(error.localizedDescription)" }
    }

    /// Present the next tick from the cache; false to simulate it.
    func advance(_ game: Game) -> Bool {
        guard let playback = game.playback else {
            reader = nil
            return false
        }
        if reader == nil || sequence != playback.name {
            guard playback.tick == 0, checked.map({ $0.name != playback.name || $0.tick != game.tick }) ?? true else { return false }
            begin(game, sequence: playback.name)
        }
        guard let reader else { return false }
        let next = playback.tick + 1
        guard next < reader.frameCount, let frame = try? reader.columns(at: next) else {
            self.reader = nil
            return false
        }
        do { try game.restoreSimulation(frame) } catch {
            fallback = "frame \(next): \(error.localizedDescription)"
            self.reader = nil
            return false
        }
        presented += 1
        return true
    }
}

extension Game {
    /// Present sequences from `{sequence}.mcache` files in `folder` when
    /// they match; nil plays every sequence live.
    public func playBakedSequences(from folder: URL?) {
        bakedPlayback = folder.map { BakedPlayback(folder: $0) }
    }

    func advanceBaked() -> Bool { bakedPlayback?.advance(self) ?? false }
}
