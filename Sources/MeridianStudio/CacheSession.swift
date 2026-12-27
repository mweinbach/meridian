#if os(macOS)
import Foundation
import Meridian

/// What the timeline's cache bar shows for one sequence.
struct CacheLaneState: Equatable {
    enum Kind: Equatable { case checking, missing, ready, partial, stale, damaged, baking }
    var kind: Kind
    /// Frames the file holds; frame n is sequence tick n.
    var frames = 0
    /// Frames a whole bake holds: the sequence plus its final state.
    var needed = 1
    /// The core's words for why a cache is stale or damaged, verbatim.
    var reasons: [String] = []

    var fraction: Double { min(1, Double(frames) / Double(max(1, needed))) }

    init(kind: Kind, frames: Int = 0, needed: Int = 1, reasons: [String] = []) {
        self.kind = kind
        self.frames = frames
        self.needed = needed
        self.reasons = reasons
    }

    init(_ status: SimulationCache.Status, needed: Int) {
        switch status {
        case .missing: self.init(kind: .missing, needed: needed)
        case .stale(let reasons): self.init(kind: .stale, needed: needed, reasons: reasons)
        case .damaged(let message): self.init(kind: .damaged, needed: needed, reasons: [message])
        case .ready(let frames, let finished):
            self.init(kind: finished && frames >= needed ? .ready : .partial, frames: frames, needed: needed)
        }
    }

    var summary: String {
        switch kind {
        case .checking: "Checking the cache…"
        case .missing: "Not baked"
        case .ready: "Baked · \(frames) frames"
        case .partial: "Partly baked · \(frames) of \(needed) frames"
        case .stale: "Stale: the scene changed since the bake"
        case .damaged: "Damaged"
        case .baking: "Baking · \(frames) of \(needed) frames"
        }
    }
}

/// A bake running for the open sequence, as the cache bar shows it.
struct CacheBakeProgress: Equatable {
    let id = UUID()
    let sequence: String
    /// The cache holds frames `0..<frames`; the bake stops at `target`.
    var frames: Int
    let target: Int
    var firstFrame: Int?
    var started = ContinuousClock.now
    var cancelling = false

    /// Seconds per frame of this session so far, applied to the frames left.
    var remaining: Double? {
        guard let first = firstFrame, frames > first else { return nil }
        let elapsed = (ContinuousClock.now - started) / .seconds(1)
        return elapsed / Double(frames - first) * Double(max(0, target - frames))
    }
}

/// Session state for simulation caches: each sequence's status, the bake
/// in flight and the offline settings for the next one. Nothing here is saved
/// with the scene; caches live in the project's `Caches` folder.
@MainActor final class CacheSession: ObservableObject {
    nonisolated static let folderName = "Caches"

    @Published private(set) var lanes = [String: CacheLaneState]()
    @Published private(set) var timelines = [String: SimulationTimeline]()
    /// The editor token and file date each lane was computed for.
    private var checked = [String: (token: UUID, modified: Date?)]()
    @Published var bake: CacheBakeProgress?
    var bakeTask: Task<Void, Never>?
    /// Offline settings for Bake and Rebake; Resume keeps the file's own.
    @Published var quality = SimulationQuality()
    /// Mantissa bits for a lossy bake; nil bakes lossless.
    @Published var floatBits: Int?
    /// Play sequences in game from their caches; see `Game.playBakedSequences`.
    @Published var bakedPlayback = false
    /// True while the viewport shows a frame restored from a cache.
    @Published var presenting = false
    /// The main actor's player for cached play, tied to the play session's clock.
    var playback: (clock: SequenceSimulation, player: SimulationCachePlayer)?
    /// The clock last asked for a player, so a missing cache is not asked again each frame.
    var opening: SequenceSimulation?
    var remainder = 0.0

    nonisolated static func folder(root: URL) -> URL { root.appendingPathComponent(folderName, isDirectory: true) }

    /// Where a sequence's cache lives, named as render jobs and baked playback name it.
    nonisolated static func url(root: URL, sequence: String) -> URL {
        let name = String(sequence.map { "/\\:".contains($0) ? "_" : $0 })
        return folder(root: root).appendingPathComponent(name + "." + SimulationCache.fileExtension)
    }

    var options: SimulationBakeOptions {
        SimulationBakeOptions(quality: quality.isExact ? nil : quality, floatBits: floatBits)
    }

    func lane(_ sequence: String) -> CacheLaneState? {
        if let bake, bake.sequence == sequence {
            return CacheLaneState(kind: .baking, frames: bake.frames, needed: bake.target)
        }
        return lanes[sequence]
    }

    func forget(_ sequence: String) {
        lanes[sequence] = nil
        timelines[sequence] = nil
        checked[sequence] = nil
    }

    /// Recompute the open sequence's status on a copy of the scene, off the
    /// main actor. Skipped while previewing, baking it, or when neither the
    /// scene nor the file changed since the last check.
    func refresh(_ editor: Editor, recheck: Bool = false) async {
        guard !editor.playing, let sequence = editor.sequence, bake?.sequence != editor.sequenceName else { return }
        let name = editor.sequenceName, token = editor.token
        let url = Self.url(root: editor.root, sequence: name)
        let modified = Self.modified(url)
        if !recheck, let last = checked[name], last.token == token, last.modified == modified, lanes[name] != nil { return }
        guard let scene = try? editor.game.fork() else { return }
        let plan = await Self.inspect(url, scene: scene, sequence: name, frames: sequence.duration + 1)
        guard !Task.isCancelled, editor.token == token, editor.sequenceName == name, bake?.sequence != name else { return }
        timelines[name] = plan
        var lane = CacheLaneState(plan?.status ?? .damaged("Unable to read simulation inputs"), needed: sequence.duration + 1)
        if let plan, lane.kind == .stale { lane.frames = plan.reusable }
        lanes[name] = lane
        checked[name] = (token, modified)
    }

    @concurrent static func inspect(_ url: URL, scene: sending Game, sequence: String, frames: Int) async -> SimulationTimeline? {
        try? SimulationCache.timeline(of: url, scene: scene, source: SimulationCacheSource(sequence: sequence), frames: frames)
    }

    nonisolated static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}

extension Editor {
    /// The open sequence's cache file in the project.
    var sequenceCacheURL: URL? { sequence == nil ? nil : CacheSession.url(root: root, sequence: sequenceName) }

    /// Session folder for in-game baked playback, or nil to simulate live.
    var bakedPlaybackFolder: URL? { caches.bakedPlayback ? CacheSession.folder(root: root) : nil }
}
#endif
