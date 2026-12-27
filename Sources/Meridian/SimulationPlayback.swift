import Foundation

/// Solver outputs that a save omits. The host owns the listener, mixer and
/// recent history, so a frame contributes only events emitted on this tick.
struct BakedTick: Codable {
    let contacts: [Contact]
    let brokenJoints: [String]
    let sleeping: Bool
    let impacts: [ContactSoundEvent]
    let footfalls: [Footfall]

    init(_ game: Game) {
        contacts = game.contacts
        brokenJoints = game.brokenJoints
        sleeping = game.physicsSleeping
        impacts = game.recentContactSounds.filter { $0.tick == game.tick }
        footfalls = game.recentFootfalls.filter { $0.tick == game.tick }
    }

    func apply(to game: Game) {
        game.recordContactSounds(impacts)
        game.discardOldFootfalls()
        for step in footfalls { game.rememberFootfall(step) }
        // These transient solvers consume the final poses of this tick.
        // Carry their live buffers forward so even an interrupted cache
        // can hand off immediately, without seeding a solve from Float16.
        if game.smokeVolumeCount > 0 { game.advanceSmokeVolumes() }
        if game.particleSystemCount > 0 { game.advanceParticleSystems() }
    }
}

/// Plays sequences in game from baked caches instead of simulating them.
/// A sequence named `X` uses `X.mcache` in the folder when its first tick
/// matches the cache's first frame exactly; each tick then restores the next
/// cached frame. When the cache ends, the game simulates on from the last
/// frame, which equals the stepped state, so play continues seamlessly.
/// A missing, stale, lossy or offline-quality cache, or a sequence started
/// anywhere but its first tick, simply simulates live. Old presentation-only
/// caches also play live. Hooks run before each tick with sequence input,
/// and the host receives the same simulation events as during live play.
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
    private var expectedTick = 0
    private var expectedFrame = 0

    init(folder: URL) { self.folder = folder }

    public func url(for sequence: String) -> URL {
        folder.appendingPathComponent(String(sequence.map { "/\\:".contains($0) ? "_" : $0 }) + "." + SimulationCache.fileExtension)
    }

    /// Open the cache when `game` stands at the first tick of a sequence.
    func begin(_ game: Game, sequence name: String) {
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
            guard let start = cache.manifest.gameplayStart else {
                fallback = "\(url.lastPathComponent) lacks gameplay events. Re-bake it with replace enabled."
                return
            }
            guard cache.frameCount > 1 else {
                fallback = "\(url.lastPathComponent) holds no playable ticks"
                return
            }
            // The host's fractional catch-up time belongs to its display
            // clock. Compare every solver input, and keep the host clock.
            let first = try cache.columns(at: 0)
            let clock = try first.decode(Game.Snapshot.self).remainder
            guard start == game.gameplayStart(), try cache.manifest.inputsMatch(game),
                  try first == game.simulationColumns(hostRemainder: clock) else {
                fallback = "\(url.lastPathComponent) was baked from a different start"
                return
            }
            reader = cache
            expectedTick = game.tick
            expectedFrame = 0
            fallback = nil
        } catch { fallback = "\(url.lastPathComponent): \(error.localizedDescription)" }
    }

    /// A script sees the previous tick, just as it does live. When it edits
    /// the scene, keep the edit and step this tick live without calling it again.
    func run(_ hook: (Game, Input) -> Void, in game: Game, input: Input) {
        let before = try? game.simulationColumns()
        hook(game, input)
        guard let before, before == (try? game.simulationColumns()) else {
            fallback = "a tick hook changed the scene"
            reader = nil
            return
        }
    }

    /// Present the next tick from the cache; false to simulate it.
    func advance(_ game: Game) -> Bool {
        guard let playback = game.playback else {
            reader = nil
            return false
        }
        guard let reader else { return false }
        guard playback.name == sequence, playback.tick == expectedFrame, game.tick == expectedTick,
              playback.shot == nil, !playback.paused else {
            self.reader = nil
            fallback = "the sequence moved off the cached timeline"
            return false
        }
        let next = playback.tick + 1
        guard next < reader.frameCount else {
            self.reader = nil
            return false
        }
        do {
            let frame = try reader.columns(at: next).decode(Game.Snapshot.self)
            let end = game.cutscenes[playback.name]?.duration == next
            let expected = end ? nil : CutscenePlayback(name: playback.name, tick: next)
            guard let events = frame.gameplay, frame.tick == game.tick + 1, frame.playback == expected,
                  events.impacts.count <= 4, events.footfalls.count <= 64,
                  events.impacts.allSatisfy({ $0.tick == frame.tick }),
                  events.footfalls.allSatisfy({ $0.tick == frame.tick }) else {
                throw SimulationCacheError.corrupt("missing or out-of-order gameplay events")
            }
            try game.restore(frame, root: nil, sharedShapes: true, continuing: events)
        } catch {
            fallback = "frame \(next): \(error.localizedDescription)"
            self.reader = nil
            return false
        }
        presented += 1
        expectedTick = game.tick
        expectedFrame = next
        if game.playback == nil { self.reader = nil }
        return true
    }
}

extension Game {
    /// Present sequences from `{sequence}.mcache` files in `folder` when
    /// they match; nil plays every sequence live.
    public func playBakedSequences(from folder: URL?) {
        bakedPlayback = folder.map { BakedPlayback(folder: $0) }
    }

    /// Half-float frame zero alone cannot distinguish two live Float32
    /// starts. Include the exact seed grids once, without storing a second
    /// full grid on every tick.
    func gameplayStart() -> String {
        var digest = SHA256Digest()
        digest.update("meridian-gameplay-1")
        // The player's sample bank avoids repeating the previous choice.
        if let sound = lastFootfall?.sound { digest.update(sound) }
        if let states = exactSmokeSnapshot(), let bytes = ExactSmokeCheckpoint.encode(states) {
            digest.update(bytes)
        }
        return digest.finish()
    }
}
