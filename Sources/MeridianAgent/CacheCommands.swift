import Foundation
import Meridian

extension Catalog {
    static let cacheSource: [String: String] = [
        "path": "project-relative .mcache file",
        "scene": "scene file, project folder or manifest; omit for the live session",
        "sequence": "sequence the cache plays from its first tick; omit for the scene as it stands",
        "shot": "shot of sequence to pin while baking"
    ]

    static let cacheCommands: [String: Operation] = [
        "bakeCache": Operation("Bake a sequence, shot or the scene to a simulation cache: every 60 Hz tick of every solver, chunked and compressed, with an index and a content key. A partial cache of the same scene resumes; a stale one fails with what changed unless replace is set. Render jobs, edits and meridian-metal play the cache instead of stepping, and frames render in any order. Returns frames, bytes and bytes and seconds per second of simulation. See Docs/SimulationCache.md.", required: ["path"], Catalog.cacheSource.merging([
            "frames": "frames to hold when done, 1...216001; frame n is n ticks after the start. Default the rest of the sequence, plus one",
            "seconds": "instead of frames: seconds of simulation, frames = seconds × 60 + 1",
            "quality": "offline simulation {rate 1...16 (multiple of 60 Hz substeps), substeps, velocityIterations, positionIterations, liquidIterations, fabricSubsteps, deformableSubsteps 1...64, deformableBudget 1...6400 thousand particle steps}; authored timing stays 60 Hz",
            "floatBits": "lossy: mantissa bits 4...22 kept for changed Floats between key frames; omit for exact frames",
            "keyInterval": "frames between full key frames, 1...600, default 30",
            "replace": "discard a stale or damaged cache and bake again, default false"
        ]) { _, new in new }),
        "cacheStatus": Operation("Check a simulation cache against a scene: missing, stale (with every reason, such as an edited entity or solver setting), damaged, or ready with its frame count. Also returns the cache's source, quality, size and bake time.", required: ["path"], Catalog.cacheSource),
        "bakedPlayback": Operation("Play sequences in the live session from baked caches: a sequence named X uses folder/X.mcache when its first tick matches the cache's first frame exactly, presenting each cached tick instead of simulating it, and simulates on live where the cache ends. Missing, stale, lossy or offline-quality caches play live; fallback says why. Not saved with the scene.", [
            "folder": "project-relative folder of {sequence}.mcache files; null stops baked playback"
        ]),
        "cacheSample": Operation("Read the cached simulation at a time without stepping or changing the live session: the state at that tick, or blended between ticks for a fractional time, as a timeline scrubs. Returns the sequence tick and each requested entity's position, rotation and velocity. The cache must have been baked from the live session.", required: ["path", "time"], [
            "path": "project-relative .mcache file",
            "time": "ticks after the cache's start; fractions blend neighbouring ticks",
            "subTick": "blend (default) or velocity, which turns fast rigid bodies along their angular velocity",
            "entities": "entity ids to report, default every body, at most 256"
        ])
    ]
}

struct CacheStatusReport: Encodable {
    let path, status: String
    var frames: Int?
    var finished: Bool?
    var reasons: [String]?
    var error: String?
    var source: SimulationCacheSource?
    var quality: SimulationQuality?
    var lossless: Bool?
    var bytes: UInt64?
    var bakeSeconds: Double?
    var sessions: Int?
}

struct BakedPlaybackReport: Encodable {
    let folder, playing: String?
    let presented: Int
    let fallback: String?
}

struct CacheSampleReport: Encodable {
    struct Body: Encodable {
        let id: String
        let position, rotation, velocity: [Double]
    }
    let time: Double
    let frames: Int
    let sequence: String?
    let sequenceTick: Int?
    let fraction: Double
    let entities: [Body]
}

extension AgentSession {
    func cacheOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        let project = try project()
        if op == "bakedPlayback" { return try bakedPlayback(project, a) }
        let path = try a.string("path")
        guard path.lowercased().hasSuffix("." + SimulationCache.fileExtension) else {
            throw Fault("path must end in .\(SimulationCache.fileExtension)")
        }
        let url = try project.resolve(expanded(path))
        if op == "cacheSample" { return try cacheSample(url, a) }
        let scene: Game
        if let file = try a.optionalString("scene") {
            scene = Game(terrain: false)
            try scene.openScene(at: project.resolve(expanded(file)))
        } else { scene = game }
        let source = SimulationCacheSource(sequence: try a.optionalString("sequence"), shot: try a.optionalString("shot"))
        if let sequence = source.sequence, scene.cutscenes[sequence] == nil { throw Fault("No sequence named \(sequence)") }
        if op == "cacheStatus" { return status(url, path: path, scene: scene, source: source) }

        var options = SimulationBakeOptions(replace: try a.bool("replace", default: false))
        if let value = a.fields["quality"] {
            let known: Set = ["rate", "substeps", "velocityIterations", "positionIterations", "liquidIterations", "fabricSubsteps", "deformableSubsteps", "deformableBudget"]
            guard case .object(let knobs) = value, let unknown = Optional(knobs.keys.filter { !known.contains($0) }), unknown.isEmpty else {
                throw Fault("quality takes only " + known.sorted().joined(separator: ", "))
            }
            do { options.quality = try JSONDecoder().decode(SimulationQuality.self, from: JSONEncoder().encode(value)) }
            catch { throw Fault("quality must be an object of rate, substeps, velocityIterations, positionIterations, liquidIterations, fabricSubsteps, deformableSubsteps and deformableBudget") }
        }
        if a.fields["floatBits"] != nil { options.floatBits = try a.integer("floatBits", default: 0) }
        if a.fields["keyInterval"] != nil { options.keyInterval = try a.integer("keyInterval", default: 30) }
        let frames: Int
        switch (a.fields["frames"], a.fields["seconds"]) {
        case (.some, nil): frames = try a.integer("frames", default: 0)
        case (nil, .some): frames = Int((try a.double("seconds", default: 0, in: 1.0 / 60...3600) * 60).rounded()) + 1
        case (nil, nil):
            guard let sequence = source.sequence, let duration = scene.cutscenes[sequence]?.duration else {
                throw Fault("Give frames or seconds to bake a scene without a sequence")
            }
            frames = duration + 1
        default: throw Fault("Give frames or seconds, not both")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { return try SimulationCache.bake(scene, source: source, frames: frames, to: url, options: options) }
        catch let error as SimulationCacheError { throw Fault(error.localizedDescription, code: "cacheFailed") }
    }

    private func status(_ url: URL, path: String, scene: Game, source: SimulationCacheSource) -> CacheStatusReport {
        var report: CacheStatusReport
        switch SimulationCache.status(of: url, scene: scene, source: source) {
        case .missing: return CacheStatusReport(path: path, status: "missing")
        case .damaged(let why):
            report = CacheStatusReport(path: path, status: "damaged")
            report.error = why
            return report
        case .stale(let reasons):
            report = CacheStatusReport(path: path, status: "stale")
            report.reasons = reasons
        case .ready(let frames, let finished):
            report = CacheStatusReport(path: path, status: "ready")
            (report.frames, report.finished) = (frames, finished)
        }
        if let info = SimulationCache.info(of: url) {
            report.source = info.source
            report.quality = info.quality
            report.lossless = info.lossless
            report.bytes = info.bytes
            report.bakeSeconds = info.bakeSeconds
            report.sessions = info.sessions
        }
        return report
    }

    private func bakedPlayback(_ project: GameProject, _ a: Arguments) throws -> any Encodable {
        if a.fields["folder"] != nil, a.fields["folder"] != .null {
            game.playBakedSequences(from: try project.resolve(expanded(a.string("folder"))))
        } else if a.fields["folder"] == .null {
            game.playBakedSequences(from: nil)
        }
        let baked = game.bakedPlayback
        return BakedPlaybackReport(folder: baked?.folder.path, playing: baked?.playing, presented: baked?.presented ?? 0,
                                   fallback: baked?.fallback)
    }

    private func cacheSample(_ url: URL, _ a: Arguments) throws -> any Encodable {
        let time = try a.double("time", default: 0, in: 0...216_000)
        let mode = try a.optionalString("subTick") ?? "blend"
        guard ["blend", "velocity"].contains(mode) else { throw Fault("subTick must be blend or velocity") }
        var ids: [String]?
        if a.fields["entities"] != nil {
            ids = try a.array("entities").map {
                guard case .string(let id) = $0 else { throw Fault("entities must be ids") }
                return id
            }
            guard ids!.count <= 256 else { throw Fault("Ask for at most 256 entities") }
        }
        do {
            let player = try SimulationCachePlayer(url: url, scene: game)
            let shown = try player.present(at: time, velocity: mode == "velocity")
            let names = ids ?? shown.entities.values.filter { $0.body != nil }.map(\.id).sorted().prefix(256).map { $0 }
            let states = try names.map { id -> CacheSampleReport.Body in
                guard let e = shown.entities[id] else { throw Fault("No entity \(id) at that time") }
                let q = e.rotation
                return .init(id: id, position: [e.position.x, e.position.y, e.position.z], rotation: [q.x, q.y, q.z, q.w],
                             velocity: [e.velocity.x, e.velocity.y, e.velocity.z])
            }
            // The blend keeps the nearer tick's counters; report the tick the time falls in.
            let exact = shown.playback.map { Double($0.tick) + shown.presentationFraction }
            let tick = exact.map { Int($0.rounded(.down)) }
            return CacheSampleReport(time: time, frames: player.frames, sequence: shown.playback?.name, sequenceTick: tick,
                                     fraction: exact.map { $0 - $0.rounded(.down) } ?? time - time.rounded(.down), entities: states)
        } catch let error as SimulationCacheError { throw Fault(error.localizedDescription, code: "cacheFailed") }
    }
}
