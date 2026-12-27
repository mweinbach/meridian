import Foundation

/// A frame range is half-open and measured from the source's first 60 Hz tick.
/// Tracks describe a shared snapshot, never a sum of independent file sizes.
public struct SimulationTimeline: Sendable, Equatable {
    public struct Track: Sendable, Equatable {
        public let name: String
        public let entities: [String]
        public let inputs: [String]
    }

    public let tracks: [Track]
    public let status: SimulationCache.Status
    public let target, stored, reusable: Int
    public let explanation: String
    public let bytesOnDisk, estimatedBytes, decodedFrameBytes, smokeSolverBytes: Int64

    public var remaining: Range<Int> { reusable..<target }
    public var ready: Bool {
        if case .ready(let frames, true) = status { return frames >= target }
        return false
    }

    static func tracks(in game: Game) -> [Track] {
        let entities = game.entities.values.sorted { $0.id < $1.id }
        let rigid = entities.filter { $0.body != nil || $0.solid == true }
        let soft = entities.filter { $0.deformable != nil }
        let wet = entities.filter { $0.liquid != nil || $0.basin != nil }
        let smoke = entities.filter { $0.smokeVolume != nil || $0.smokeEmitter != nil }
        let costumes = entities.filter { $0.garment != nil || $0.cloth != nil || $0.hair != nil }
        let fields = entities.filter { $0.forceField != nil }.map(\.id)
        var rows = [Track]()

        func add(_ name: String, _ members: [Entity], _ upstream: [String], extra: [String] = [], always: Bool = false) {
            guard always || !members.isEmpty else { return }
            var inputs = Set(fields + extra)
            inputs.formUnion(upstream.filter { game.entities[$0] != nil })
            for e in members {
                if let parent = e.parent { inputs.insert(parent) }
                for pin in e.deformable?.pins ?? [] {
                    if let id = pin.to { inputs.insert(id) }
                    else { inputs.insert("world pin") }
                }
            }
            // A pin on a child depends on the complete carrier hierarchy.
            for id in inputs.sorted() {
                var next = game.entities[id]?.parent
                while let parent = next, inputs.insert(parent).inserted {
                    next = game.entities[parent]?.parent
                }
            }
            rows.append(Track(name: name, entities: members.map(\.id), inputs: inputs.sorted()))
        }

        let colliders = rigid.map(\.id)
        let water = wet.map(\.id)
        let ocean = game.environment.ocean?.volume != nil
        var joints = game.joints.keys.sorted().map { "joint " + $0 }
        joints += game.bodyJoints.keys.sorted().map { "joint " + $0 }
        let carriers = soft.flatMap { ($0.deformable?.pins ?? []).compactMap(\.to) }
        add("Rigid bodies", rigid, water + smoke.map(\.id) + soft.map(\.id), extra: joints + carriers)
        add("Deformables", soft, colliders, extra: ["wind"])
        add("Liquids", wet, colliders, extra: ocean ? ["ocean"] : [], always: ocean)
        add("Smoke", smoke, colliders, extra: ["wind"])
        add("Wearables", costumes, colliders + water, extra: ["pose", "wind"])
        if rows.isEmpty { add("Scene", [], [], always: true) }
        return rows
    }
}

extension SimulationCache {
    /// Inspect the same input comparison and checkpoint boundary used by Bake.
    /// With no settings supplied, inspect the file at its own quality, as Resume does.
    public static func timeline(of url: URL, scene: Game, source: SimulationCacheSource, frames: Int,
                                options: SimulationBakeOptions? = nil) throws -> SimulationTimeline {
        guard (1...SimulationCacheLimits().maximumFrames).contains(frames) else {
            throw SimulationCacheError.invalid("Frame count outside simulation cache limits")
        }
        let tracks = SimulationTimeline.tracks(in: scene)
        let grids = scene.entities.values.reduce(Int64(0)) { $0 + Int64($1.smokeVolume?.solverBytes ?? 0) }
        var stored = 0, bytes: Int64 = 0, memory: Int64 = 0
        func result(_ status: Status, _ prefix: SimulationPrefix) -> SimulationTimeline {
            let mean = stored == 0 ? memory : bytes / Int64(stored)
            let estimate = min(mean, Int64.max / Int64(frames)) * Int64(frames)
            return SimulationTimeline(tracks: tracks, status: status, target: frames, stored: stored,
                                      reusable: min(frames, prefix.count), explanation: prefix.reason,
                                      bytesOnDisk: bytes, estimatedBytes: estimate,
                                      decodedFrameBytes: memory, smokeSolverBytes: grids)
        }
        let files = FileManager.default
        let game = try scene.cacheStart(source)
        do {
            let reader = files.fileExists(atPath: url.path) ? try SimulationCacheReader(url: url) : nil
            let settings = options ?? SimulationBakeOptions(quality: reader?.manifest.quality,
                                                            floatBits: reader?.manifest.floatBits,
                                                            keyInterval: reader?.manifest.keyInterval)
            try settings.validate()
            game.simulationQuality = settings.effectiveQuality
            let start = try game.simulationColumns()
            memory = Int64(start.byteCount)
            guard let reader else { return result(.missing, .init(reason: "Bake from tick 0")) }
            bytes = Int64(reader.fileSize)
            stored = reader.frameCount
            let old = reader.manifest
            if stored > 0 {
                // Validate the end of the advertised span, including the
                // preceding deltas. Prefix import rechecks every retained CRC.
                _ = try reader.columns(at: stored - 1)
            }
            let current = try makeManifest(game, source: source, start: start, options: settings)
            if old.matches(current), current.keyInterval == old.keyInterval {
                var keep = min(frames, stored)
                if keep < frames && (old.continuationKey == nil || old.gameplayStart != current.gameplayStart) {
                    return result(.stale(["the partial cache lacks exact continuation inputs"]),
                                  .init(reason: "Bake from tick 0"))
                }
                if keep < frames && old.floatBits != nil {
                    while keep > 0 && !reader.entries[keep - 1].key { keep -= 1 }
                }
                if !reader.finalized {
                    return result(.ready(frames: stored, finished: false),
                                  .init(count: keep, reason: "Recovered \(keep) ticks. Resume to finish the index."))
                }
                let reason = keep == frames ? "Covers the range" : "Resume at tick \(keep)"
                return result(.ready(frames: stored, finished: reader.finalized), .init(count: keep, reason: reason))
            }
            var reasons = SimulationCacheKey.reasons(cached: old, current: current)
            if old.keyInterval != current.keyInterval { reasons.append("key spacing changed") }
            let plan = try SimulationPrefix.plan(reader, current: current, start: start, game: game, target: frames)
            return result(.stale(reasons), plan)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return result(.damaged(error.localizedDescription), .init(reason: "Bake from tick 0"))
        }
    }

    static func makeManifest(_ startGame: Game, source: SimulationCacheSource, start: SimulationColumns,
                             options: SimulationBakeOptions) throws -> SimulationCacheManifest {
        let key = try SimulationCacheKey.key(start: start, source: source, quality: options.effectiveQuality, floatBits: options.floatBits)
        let gameplay = source.sequence != nil && source.shot == nil
        return SimulationCacheManifest(format: SimulationCacheManifest.format, key: key, source: source,
                                       quality: options.effectiveQuality, floatBits: options.floatBits,
                                       keyInterval: options.keyInterval ?? 30, sections: try SimulationCacheKey.sections(start),
                                       gameplayStart: gameplay ? startGame.gameplayStart() : nil,
                                       continuationKey: try startGame.simulationInputs())
    }
}
