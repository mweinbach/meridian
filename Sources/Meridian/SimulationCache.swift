import Foundation

/// Baked simulation on disk. See Docs/SimulationCache.md.
public enum SimulationCache {
    public static let fileExtension = "mcache"

    /// Where a cache stands against a scene, for a timeline or a render queue.
    public enum Status: Equatable, Sendable {
        case missing
        /// Baked from something else; each reason names what changed.
        case stale([String])
        case damaged(String)
        /// Holds frames `0..<frames`, every one of them usable.
        case ready(frames: Int, finished: Bool)
    }

    public static func status(of url: URL, scene: Game, source: SimulationCacheSource,
                              options: SimulationBakeOptions = SimulationBakeOptions()) -> Status {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        do {
            let reader = try SimulationCacheReader(url: url)
            let current = try expected(scene: scene, source: source, quality: options.effectiveQuality ?? reader.manifest.quality,
                                       floatBits: options.floatBits ?? reader.manifest.floatBits)
            guard current.key == reader.manifest.key else {
                return .stale(SimulationCacheKey.reasons(cached: reader.manifest, current: current))
            }
            return .ready(frames: reader.frameCount, finished: reader.finalized)
        } catch { return .damaged(error.localizedDescription) }
    }

    /// What a cache file holds, without checking it against a scene.
    public struct Info: Codable, Equatable, Sendable {
        public let source: SimulationCacheSource
        public let quality: SimulationQuality?
        public let lossless, finished: Bool
        public let frames: Int
        public let bytes: UInt64
        /// Wall seconds over every bake session the index records.
        public let bakeSeconds: Double
        public let sessions: Int
    }

    public static func info(of url: URL) -> Info? {
        guard let reader = try? SimulationCacheReader(url: url) else { return nil }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
        return Info(source: reader.manifest.source, quality: reader.manifest.quality, lossless: reader.manifest.floatBits == nil,
                    finished: reader.finalized, frames: reader.frameCount, bytes: bytes ?? 0,
                    bakeSeconds: reader.stats.seconds, sessions: reader.stats.sessions)
    }

    /// The manifest a fresh bake of `source` would write, for comparing keys.
    static func expected(scene: Game, source: SimulationCacheSource, quality: SimulationQuality?,
                         floatBits: Int?) throws -> SimulationCacheManifest {
        let start = try scene.cacheStart(source)
        start.simulationQuality = quality
        let columns = try start.simulationColumns()
        return SimulationCacheManifest(format: SimulationCacheManifest.format,
                                       key: try SimulationCacheKey.key(start: columns, source: source, quality: quality, floatBits: floatBits),
                                       source: source, quality: quality, floatBits: floatBits, keyInterval: 0,
                                       sections: try SimulationCacheKey.sections(columns))
    }
}

/// Plays a cache back as a game. Any frame restores in the time it takes to
/// decode at most one key interval, so frames render in any order and a
/// timeline can scrub to a simulated tick without stepping to it.
public final class SimulationCachePlayer {
    public let url: URL
    public let manifest: SimulationCacheManifest
    let reader: SimulationCacheReader
    /// The game frames are restored into; replaced state, shared assets.
    public let game: Game
    public private(set) var frame: Int?
    public private(set) var time: Double?
    private var blendedByVelocity = false

    public var frames: Int { reader.frameCount }
    /// True when every frame is exact, so a restored frame equals the stepped state.
    public var lossless: Bool { manifest.floatBits == nil }
    /// True when the bake ran the scene's own solver settings.
    public var exact: Bool { manifest.quality?.isExact != false }
    public var finished: Bool { reader.finalized }
    /// File bytes of the frames.
    public var frameBytes: UInt64 { reader.frameBytes }

    /// Open the cache and check that it was baked from `scene` and `source`;
    /// a stale cache fails with every reason it no longer matches.
    public init(url: URL, scene: Game, source: SimulationCacheSource? = nil, limits: SimulationCacheLimits = SimulationCacheLimits()) throws {
        self.url = url
        reader = try SimulationCacheReader(url: url, limits: limits)
        manifest = reader.manifest
        let source = source ?? manifest.source
        let current = try SimulationCache.expected(scene: scene, source: source, quality: manifest.quality,
                                                   floatBits: manifest.floatBits)
        guard current.key == manifest.key else {
            throw SimulationCacheError.stale(path: url.path, reasons: SimulationCacheKey.reasons(cached: manifest, current: current))
        }
        guard reader.frameCount > 0 else { throw SimulationCacheError.range("\(url.path) holds no frames yet") }
        game = try scene.fork(suspendingGameplay: false)
    }

    func columns(at frame: Int) throws -> SimulationColumns { try reader.columns(at: frame) }

    /// The game restored to frame `n`: `n` ticks after the source's start.
    @discardableResult public func seek(_ n: Int) throws -> Game {
        if frame == n && time == nil { return game }
        try game.restoreSimulation(columns(at: n))
        game.presentationFraction = 0
        frame = n
        time = nil
        return game
    }

    /// The game presented at a fractional tick: cached states on either
    /// side blended, curves and cameras evaluated at the exact time. With
    /// `velocity`, rigid bodies follow their velocities between the ticks.
    @discardableResult public func present(at t: Double, velocity: Bool = false) throws -> Game {
        guard t.isFinite, t >= 0, t <= Double(frames - 1) else {
            throw SimulationCacheError.range("time \(t) is outside the cache's 0...\(frames - 1)")
        }
        let n = Int(t.rounded(.down)), f = t - Double(n)
        if f == 0 || n + 1 >= frames { return try seek(n) }
        if time == t && blendedByVelocity == velocity { return game }
        let a = try columns(at: n), b = try columns(at: n + 1)
        try game.restoreSimulation(SimulationBlend.blend(a, b, f, velocity: velocity), blended: true)
        blendedByVelocity = velocity
        game.presentationFraction = SimulationBlend.offset(f)
        frame = nil
        time = t
        return game
    }
}

extension Game {
    /// Take on another copy's simulated state and presentation time, as a
    /// timeline scrubs to a cached frame. Both must come from the same scene.
    public func adoptSimulation(from other: Game) throws {
        try restoreSimulation(other.simulationColumns())
        presentationFraction = other.presentationFraction
    }
}
