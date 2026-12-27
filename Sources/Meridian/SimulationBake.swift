import Foundation

public struct SimulationBakeOptions: Codable, Equatable, Sendable {
    public var quality: SimulationQuality?
    /// Mantissa bits a changed Float keeps, 4...22. Nil stores every value exactly.
    public var floatBits: Int?
    /// Frames between key frames, 1...600. Random access decodes at most this many.
    public var keyInterval: Int?
    /// Replace a stale or damaged cache instead of failing.
    public var replace: Bool?

    public init(quality: SimulationQuality? = nil, floatBits: Int? = nil, keyInterval: Int? = nil, replace: Bool? = nil) {
        self.quality = quality
        self.floatBits = floatBits
        self.keyInterval = keyInterval
        self.replace = replace
    }

    public func validate() throws {
        try quality?.validate()
        guard (4...22).contains(floatBits ?? 4) else { throw SimulationCacheError.invalid("floatBits must be 4...22") }
        guard (1...600).contains(keyInterval ?? 1) else { throw SimulationCacheError.invalid("keyInterval must be 1...600") }
    }

    /// The quality a manifest records: nil when the bake is gameplay-exact.
    var effectiveQuality: SimulationQuality? { quality?.isExact == false ? quality : nil }
}

public struct SimulationBakeReport: Codable, Equatable, Sendable {
    public let path, key: String
    public let source: SimulationCacheSource
    /// Frames the cache holds now; frame n is n ticks after the start.
    public let frames: Int
    /// Frames written by this session, and the first of them when it resumed a partial cache.
    public let baked: Int
    public let resumedAt: Int?
    public let bytes: Int
    /// File bytes per second of simulation at 60 Hz.
    public let bytesPerSecond: Double
    /// Wall seconds of this session, and per second of simulation it baked.
    public let seconds, secondsPerSecond: Double
    /// Wall seconds over every session of this cache.
    public let totalSeconds: Double
    public let lossless: Bool
    public let quality: SimulationQuality?
    /// Why an existing cache was discarded, when `replace` allowed it.
    public let replaced: [String]?
    /// Continuation decision, independent of the stale reasons in replaced.
    public internal(set) var continuation: String?
}

/// Writes frames as a fork of the scene steps through them. A cache that
/// already holds frames of the same key resumes after its last exact frame:
/// the last frame of a lossless cache, or the last key frame of a lossy one.
public final class SimulationBake {
    public let url: URL
    public let manifest: SimulationCacheManifest
    public private(set) var frames = 0
    public var source: SimulationCacheSource { manifest.source }
    private var game: Game
    private let options: SimulationBakeOptions
    private var handle: FileHandle
    private var entries: [SimulationCacheFile.Entry] = []
    private var previous: SimulationColumns?
    private var keySmokeCheckpoint: (frame: Int, states: [String: SmokeGridState])?
    private var smokeMatchesLastFrame = true
    private var offset: UInt64
    private var stats: SimulationBakeStats
    private var resumedAt: Int?
    private var replaced: [String]?
    private var continuation: String?
    private var written = 0
    private var started = ContinuousClock.now
    private var closed = false
    private let destination: URL
    private let original: FileStamp?
    fileprivate var staged: Bool { destination != url }
    private var interrupted = false

    /// Open or create the cache for `source` played from `scene`, which is not changed.
    public convenience init(scene: Game, source: SimulationCacheSource, url: URL,
                            options: SimulationBakeOptions = SimulationBakeOptions()) throws {
        try self.init(scene: scene, source: source, url: url, options: options,
                      target: nil, progress: { _ in }, cancelled: { false })
    }

    fileprivate init(scene: Game, source: SimulationCacheSource, url: URL, options: SimulationBakeOptions,
                     target: Int?, progress: (Int) -> Void, cancelled: () -> Bool) throws {
        try options.validate()
        self.url = url
        self.options = options
        game = try scene.cacheStart(source)
        game.simulationQuality = options.effectiveQuality
        let start = try game.simulationColumns()
        manifest = try SimulationCache.makeManifest(game, source: source, start: start, options: options)
        let files = FileManager.default
        var resume: SimulationCacheReader?
        var prefix: (SimulationCacheReader, Int)?
        let exists = files.fileExists(atPath: url.path)
        // The low-level streaming writer also supports explicit in-place
        // append/recovery. A timed job or any replacement always stages.
        let staging = exists && (target != nil || options.replace == true)
        original = staging ? try FileStamp(url) : nil
        destination = staging ? url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).baking") : url
        var initialized = false
        let work = destination
        defer { if !initialized && staging { try? files.removeItem(at: work) } }
        if exists {
            do {
                let reader = try SimulationCacheReader(url: url)
                if reader.manifest.matches(manifest) && reader.manifest.continuationKey != nil &&
                    reader.manifest.keyInterval == manifest.keyInterval &&
                    reader.manifest.gameplayStart == manifest.gameplayStart {
                    resume = reader
                } else {
                    let why: [String]
                    if !reader.manifest.matches(manifest) {
                        why = SimulationCacheKey.reasons(cached: reader.manifest, current: manifest)
                    } else if reader.manifest.continuationKey == nil {
                        why = ["the cache predates exact continuation inputs"]
                    } else if reader.manifest.gameplayStart != manifest.gameplayStart {
                        why = ["it lacks matching gameplay data"]
                    } else {
                        why = ["it uses key frames every \(reader.manifest.keyInterval) ticks"]
                    }
                    guard options.replace == true else { throw SimulationCacheError.stale(path: url.path, reasons: why) }
                    replaced = why
                    let plan = try SimulationPrefix.plan(reader, current: manifest, start: start, game: game,
                                                         target: target ?? SimulationCacheLimits().maximumFrames)
                    if plan.count > 1 { prefix = (reader, plan.count) }
                    continuation = plan.reason
                }
            } catch let error as SimulationCacheError {
                if case .stale = error { throw error }
                guard options.replace == true else { throw error }
                replaced = [error.localizedDescription]
            }
        }
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let reader = resume, reader.frameCount > 0 {
            // A shorter shot request must not rewind a complete lossy file
            // to a key frame and publish a shorter generation. A no-op also
            // keeps downstream frame receipts bound to the existing bytes.
            if let target, reader.finalized, reader.frameCount >= target {
                _ = try reader.columns(at: reader.frameCount - 1)
                handle = try FileHandle(forReadingFrom: url)
                frames = reader.frameCount
                offset = reader.validEnd
                stats = reader.stats
                resumedAt = frames
                try handle.close()
                closed = true
                initialized = true
                return
            }
            let startSmoke = game.smokeStates
            let hadSmokeAtStart = game.smokeVolumeCount > 0
            var keep = reader.frameCount - 1
            if manifest.floatBits != nil { while !reader.entries[keep].key { keep -= 1 } }
            let columns = try reader.columns(at: keep)
            let restoredSmoke = try game.restoreSimulation(columns, resumingBake: true)
            if keep == reader.frameCount - 1 { game.lastFootfall = reader.stats.lastFootfall }
            var replay = game.particleSystemCount > 0 ||
                (keep > 0 && (!reader.finalized || manifest.gameplayStart == nil ||
                              (keep != reader.frameCount - 1 && reader.stats.lastFootfall != nil)))
            if hadSmokeAtStart || game.smokeVolumeCount > 0 || !restoredSmoke.isEmpty {
                if let checkpoint = reader.readSmokeCheckpoint(for: keep, matching: game),
                   Set(checkpoint.keys) == restoredSmoke {
                    game.smokeStates = checkpoint
                } else if keep == 0 {
                    game.smokeStates = startSmoke
                } else if restoredSmoke.isEmpty {
                    game.smokeStates = [:]
                } else {
                    replay = true
                }
            }
            if replay {
                // Saved particles are presentation-only. A scanned tail has no
                // exact event cursor, and shot-only saves lack solver outputs.
                // Preserve the checked columns and reconstruct the live world.
                let live = try scene.cacheStart(source)
                live.simulationQuality = options.effectiveQuality
                for _ in 0..<keep {
                    if cancelled() { throw CancellationError() }
                    live.step(Input())
                }
                game = live
                continuation = "Live replay to tick \(keep) for missing continuation state"
            }
            if manifest.floatBits != nil {
                keySmokeCheckpoint = game.exactSmokeSnapshot().map { (keep, $0) }
            }
            previous = columns
            entries = Array(reader.entries[...keep])
            frames = keep + 1
            offset = keep + 1 < reader.entries.count ? reader.entries[keep + 1].offset : reader.validEnd
            stats = reader.stats
            resumedAt = frames
            if staging { try files.copyItem(at: url, to: work) }
            handle = try FileHandle(forUpdating: work)
            try handle.truncate(atOffset: offset)
        } else {
            let json = Array(try JSONEncoder().encode(manifest))
            let head = SimulationCacheFile.header(json) + json
            try Data(head).write(to: work)
            handle = try FileHandle(forUpdating: work)
            offset = UInt64(head.count)
            stats = SimulationBakeStats()
            previous = start
            try append(start)
            if let (reader, count) = prefix {
                do {
                    try retain(reader, count: count, progress: progress, cancelled: cancelled)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // A bad intermediate CRC, unavailable exact handoff or
                    // validation failure invalidates the entire coupled span.
                    continuation = "Full bake: \(error.localizedDescription)"
                    try handle.truncate(atOffset: UInt64(head.count))
                    offset = UInt64(head.count)
                    entries.removeAll()
                    previous = start
                    written = 0
                    try append(start)
                }
            }
        }
        stats.sessions += 1
        initialized = true
    }

    deinit {
        guard !closed else { return }
        if destination == url { _ = try? finish() }
        else {
            try? handle.close()
            try? FileManager.default.removeItem(at: destination)
        }
    }

    /// Every prefix frame contains the authored sequence, including future
    /// keys. Keep the old physical columns and events but re-encode the new
    /// sequence into each save so a seek cannot resurrect the old keys.
    private func retain(_ reader: SimulationCacheReader, count: Int, progress: (Int) -> Void,
                        cancelled: () -> Bool) throws {
        guard let name = source.sequence, let sequence = game.cutscenes[name] else {
            throw SimulationCacheError.invalid("Missing sequence for continuation")
        }
        let handoff = try game.fork()
        var previousStep = game.lastFootfall
        let prior = try reader.columns(at: 0).decode(Game.Snapshot.self).cutscenes?[name]
        handoff.simulationQuality = options.effectiveQuality
        for frame in 1..<count {
            if cancelled() { throw CancellationError() }
            let columns = try reader.columns(at: frame)
            var state = try columns.decode(Game.Snapshot.self)
            guard state.tick == game.tick + frame, state.playback?.name == name,
                  state.playback?.tick == frame, state.gameplay != nil, state.cutscenes?[name] == prior,
                  try SimulationColumns.encode(state) == columns else {
                throw SimulationCacheError.corrupt("incomplete continuation at tick \(frame)")
            }
            if let step = state.gameplay?.footfalls.last(where: { $0.actor == nil }) { previousStep = step }
            state.cutscenes?[name] = sequence
            let current = try SimulationColumns.encode(state)
            if frame == count - 1 {
                let active = try handoff.restoreSimulation(current, resumingBake: true)
                handoff.lastFootfall = previousStep
                guard handoff.particleSystemCount == 0 else {
                    throw SimulationCacheError.invalid("Particles require live history at tick \(frame)")
                }
                if !active.isEmpty {
                    guard let exact = reader.readSmokeCheckpoint(for: frame, matching: handoff),
                          Set(exact.keys) == active else {
                        throw SimulationCacheError.invalid("No exact smoke state at tick \(frame)")
                    }
                    handoff.smokeStates = exact
                }
            }
            try append(current)
            progress(frame)
        }
        game = handoff
        resumedAt = count
        written = 0
    }

    private func append(_ columns: SimulationColumns) throws {
        let frame = entries.count, key = frame % manifest.keyInterval == 0
        let (payload, decoded) = SimulationFrameCodec.encode(columns, previous: key ? nil : previous,
                                                            floatBits: manifest.floatBits)
        let (codec, stored) = SimulationFrameCodec.compress(payload, codec: SimulationFrameCodec.preferred)
        let chunk = SimulationCacheFile.chunk(frame: frame, key: key, codec: codec, stored: stored, raw: payload.count)
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: chunk)
        entries.append(.init(offset: offset, key: key))
        offset += UInt64(chunk.count)
        previous = key && manifest.floatBits != nil ? columns : decoded
        if key && manifest.floatBits != nil {
            keySmokeCheckpoint = game.exactSmokeSnapshot().map { (frame, $0) }
        }
        smokeMatchesLastFrame = true
        frames = entries.count
        written += 1
    }

    /// Simulate and store one more tick.
    public func step() throws {
        guard !closed else { throw SimulationCacheError.invalid("The bake of \(url.path) has finished") }
        guard frames < SimulationCacheLimits().maximumFrames else { throw SimulationCacheError.limit("a cache holds at most \(SimulationCacheLimits().maximumFrames) frames") }
        smokeMatchesLastFrame = false
        game.step(Input())
        try append(game.simulationColumns(gameplay: manifest.gameplayStart != nil))
    }

    /// Bake until the cache holds frame `last`. `cancelled` is checked between ticks.
    public func bake(through last: Int, progress: (Int) -> Void = { _ in }, cancelled: () -> Bool = { false }) throws {
        while frames <= last {
            if cancelled() { interrupted = true; return }
            try step()
            progress(frames - 1)
        }
    }

    /// Write the index. A bake that never finishes is still resumable.
    @discardableResult public func finish() throws -> SimulationBakeReport {
        if destination != url && interrupted { throw CancellationError() }
        let elapsed = (ContinuousClock.now - started).seconds
        if !closed {
            stats.seconds += elapsed
            stats.lastFootfall = game.lastFootfall
            var indexOffset = offset
            try handle.seek(toOffset: offset)
            let checkpoint = manifest.floatBits == nil
                ? (smokeMatchesLastFrame ? game.exactSmokeSnapshot().map { (frames - 1, $0) } : nil)
                : keySmokeCheckpoint
            if let (cpFrame, cpStates) = checkpoint,
               cpFrame >= 0, cpFrame < frames,
               let raw = ExactSmokeCheckpoint.encode(cpStates) {
                let limit = SimulationCacheLimits().maximumFrameBytes
                if raw.count <= limit, UInt32(exactly: raw.count) != nil {
                    let (codec, stored) = SimulationFrameCodec.compress(raw, codec: SimulationFrameCodec.preferred)
                    if stored.count <= limit, UInt32(exactly: stored.count) != nil {
                        let chunk = SimulationCacheFile.smokeCheckpoint(
                            frame: cpFrame, codec: codec, stored: stored, raw: raw.count
                        )
                        try handle.write(contentsOf: chunk)
                        indexOffset += UInt64(chunk.count)
                    }
                }
            }
            try handle.write(contentsOf: SimulationCacheFile.index(entries, stats: stats, at: indexOffset))
            try handle.truncate(atOffset: try handle.offset())
            try handle.close()
            if destination != url {
                do {
                    let checked = try SimulationCacheReader(url: destination)
                    guard checked.finalized, checked.frameCount == frames, checked.manifest == manifest else {
                        throw SimulationCacheError.corrupt("the replacement index does not match the completed bake")
                    }
                }
                guard let original, try FileStamp(url) == original else {
                    throw SimulationCacheError.invalid("Another writer changed \(url.lastPathComponent) during the bake")
                }
                try Task.checkCancellation()
                try FileManager.default.install(destination, at: url)
            }
            closed = true
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let simulated = Double(max(1, frames - 1)) / 60, session = Double(max(1, written)) / 60
        return SimulationBakeReport(path: url.path, key: manifest.key, source: manifest.source, frames: frames, baked: written,
                                    resumedAt: resumedAt, bytes: size, bytesPerSecond: Double(size) / simulated,
                                    seconds: elapsed, secondsPerSecond: elapsed / session, totalSeconds: stats.seconds,
                                    lossless: manifest.floatBits == nil, quality: manifest.quality, replaced: replaced,
                                    continuation: continuation)
    }
}

/// A second bake or a project restore can publish a new generation while this
/// writer is running. Compare the target itself, never its containing folder.
private struct FileStamp: Equatable {
    let number: UInt64?
    let modified: Date?
    let size: UInt64?

    init(_ url: URL) throws {
        let info = try FileManager.default.attributesOfItem(atPath: url.path)
        number = info[.systemFileNumber] as? UInt64
        modified = info[.modificationDate] as? Date
        size = info[.size] as? UInt64
    }
}

extension SimulationCache {
    /// Bake `source` of `scene` until the cache at `url` holds `frames` frames, resuming what is there.
    @discardableResult
    public static func bake(_ scene: Game, source: SimulationCacheSource, frames: Int, to url: URL,
                            options: SimulationBakeOptions = SimulationBakeOptions(),
                            progress: (Int) -> Void = { _ in }, cancelled: () -> Bool = { false }) throws -> SimulationBakeReport {
        guard (1...SimulationCacheLimits().maximumFrames).contains(frames) else {
            throw SimulationCacheError.invalid("frames must be 1...\(SimulationCacheLimits().maximumFrames)")
        }
        let bake = try SimulationBake(scene: scene, source: source, url: url, options: options,
                                      target: frames, progress: progress, cancelled: cancelled)
        try bake.bake(through: frames - 1, progress: progress, cancelled: cancelled)
        if bake.staged && cancelled() { throw CancellationError() }
        return try bake.finish()
    }
}
