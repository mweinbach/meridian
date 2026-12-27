#if os(macOS)
import AppKit
import Meridian

/// One queued shot: a validated plan and a private copy of the scene as it was
/// queued. Rendering never touches the document, which stays editable.
@MainActor final class RenderEntry: ObservableObject, Identifiable {
    enum Status: Codable, Equatable, Sendable { case queued, running, interrupted, done, failed(String), cancelled }

    let id: UUID
    let plan: RenderJobPlan
    let base: URL
    fileprivate var assetRoot: URL?
    fileprivate var scene: Game?
    fileprivate(set) var snapshot: RenderQueueStorage.Snapshot?
    @Published fileprivate(set) var status = Status.queued
    @Published fileprivate(set) var frame = 0
    @Published fileprivate(set) var frames: Int
    @Published fileprivate(set) var written = 0
    @Published fileprivate(set) var skipped = 0
    @Published fileprivate(set) var renderSeconds = 0.0
    @Published fileprivate(set) var temporal: TemporalDenoiseReport?
    /// Why the item's cache would fail, found when it was queued.
    @Published var cacheWarning: String?

    fileprivate init(id: UUID = UUID(), plan: RenderJobPlan, base: URL, scene: Game?, frames: Int) {
        self.id = id
        self.plan = plan
        self.base = base.absoluteURL
        self.scene = scene
        self.frames = frames
    }

    var fraction: Double { frames > 0 ? Double(frame) / Double(frames) : 0 }
    var finished: Bool { status == .done }
    var active: Bool { status == .queued || status == .running }
    var clearable: Bool { !active && status != .interrupted }

    /// Average time of the frames rendered so far, applied to those still to come.
    var remaining: Double? {
        guard status == .running, written > 0 else { return nil }
        return renderSeconds / Double(written) * Double(max(0, frames - frame))
    }

    var outputURL: URL {
        let path = plan.format == .movie || plan.contactSheet ? plan.output : plan.path(frame: 0)
        return URL(fileURLWithPath: path, relativeTo: base).standardizedFileURL
    }

    func record(_ progress: RenderProgress) {
        guard status == .running else { return }
        frame = progress.frame + 1
        frames = progress.frames
        if progress.written { written += 1; renderSeconds += progress.seconds } else { skipped += 1 }
    }
}

/// Runs queued shots one at a time, strictly in order. Every job simulates,
/// renders and encodes on a worker thread with a forked scene, so the editor
/// stays responsive. Cancel stops after the current frame and leaves no
/// partial movie. Resume verifies sequence frames against their render inputs.
@MainActor final class RenderQueue: ObservableObject {
    /// Session-only. Shared jobs own their progress on the mounted volume.
    @Published var sharedRender: URL?
    @Published private(set) var entries = [RenderEntry]()
    @Published private(set) var storageWarning: String?
    private var storage: RenderQueueStorage?
    private var worker: Task<Void, Never>?
    private var current: RenderEntry?
    private var lastCheckpoint = ContinuousClock.now

    var running: Bool { current != nil }

    /// Studio supplies an Application Support folder. Tests and temporary
    /// editor sessions use their own folder or a memory-only queue.
    init(directory: URL? = nil) {
        if let directory { restore(from: directory) }
    }

    func restore(from directory: URL) {
        guard entries.isEmpty, storage == nil else { return }
        let store = RenderQueueStorage(directory: directory)
        do {
            entries = try store.read().map { row in
                let entry = RenderEntry(id: row.id, plan: try row.item.plan(), base: row.base, scene: nil, frames: row.frames)
                entry.snapshot = row.snapshot
                entry.status = row.status == .running || row.status == .queued ? .interrupted : row.status
                entry.frame = row.frame
                entry.written = row.written
                entry.skipped = row.skipped
                entry.renderSeconds = row.renderSeconds
                return entry
            }
            storage = store
        } catch {
            // Never replace an unreadable index with an empty queue.
            storageWarning = "Could not restore \(directory.path). Queue changes are temporary. \(error.localizedDescription)"
        }
    }

    private func persist(removing removed: [RenderEntry] = []) {
        guard let storage else { return }
        do {
            try storage.write(entries)
            for entry in removed { try storage.remove(entry.id) }
            storageWarning = nil
        } catch {
            storageWarning = "Could not save the render queue. \(error.localizedDescription)"
        }
    }

    private func isBusy(_ plan: RenderJobPlan, base: URL) -> Bool {
        let output = URL(fileURLWithPath: plan.output, relativeTo: base).standardizedFileURL.path
        return entries.contains { $0.active && URL(fileURLWithPath: $0.plan.output, relativeTo: $0.base).standardizedFileURL.path == output }
    }

    /// Validate an item against the core's rules and queue it with a copy of the scene.
    @discardableResult func enqueue(_ item: RenderJobItem, from game: Game, base: URL,
                                   assetRoot: URL? = nil, copyAssets: Bool = false) throws -> RenderEntry {
        let plan = try item.plan()
        if isBusy(plan, base: base) {
            throw RenderJobError("Another queued shot already writes \(plan.output)")
        }
        let length = try plan.length(in: game)
        guard length > 0 else { throw RenderJobError("The shot starts after the sequence ends") }
        if let name = item.sequence, game.cutscenes[name] == nil { throw RenderJobError("No sequence named \(name)") }
        let copy = try game.fork()
        copy.stopCutscene()
        let origin = item.sequence.flatMap { game.cutscenes[$0] }.flatMap { sequence in
            item.shot.flatMap { sequence.shot(named: $0) }.map { plan.range(of: $0, in: sequence).lowerBound }
        }
        let entry = RenderEntry(plan: plan, base: base, scene: copy,
                                frames: plan.contactSheet ? 1 : plan.frames(ticks: length, origin: origin ?? 0))
        let root = assetRoot ?? Compositor.jobAssetRoot(scene: item.scene, base: entry.base)
        entry.assetRoot = root
        if let storage {
            entry.snapshot = try storage.capture(entry, game: copy, root: root, copyAssets: copyAssets)
            // The staging project can disappear before the very first frame.
            if copyAssets { entry.scene = nil }
            do { try storage.write(entries + [entry]) }
            catch {
                try? storage.remove(entry.id)
                throw error
            }
        }
        entries.append(entry)
        startNext()
        return entry
    }

    func cancel(_ entry: RenderEntry) {
        if current === entry { worker?.cancel() }
        else if entry.status == .queued {
            entry.status = .cancelled
            if storage != nil { entry.scene = nil }
            persist()
        }
    }

    /// Retry a stopped or failed item using the original scene and output policy.
    func resume(_ entry: RenderEntry) {
        guard entries.contains(where: { $0 === entry }), !entry.active, !entry.finished else { return }
        guard !isBusy(entry.plan, base: entry.base) else {
            entry.status = .failed("Another queued shot already writes \(entry.plan.output)")
            persist()
            return
        }
        entry.status = .queued
        entry.frame = 0
        entry.written = 0
        entry.skipped = 0
        entry.renderSeconds = 0
        persist()
        startNext()
    }

    func remove(_ entry: RenderEntry) {
        guard current !== entry, entries.contains(where: { $0 === entry }) else { return }
        entries.removeAll { $0 === entry }
        persist(removing: [entry])
    }

    func clearFinished() {
        let removed = entries.filter { $0.clearable && current !== $0 }
        entries.removeAll { $0.clearable && current !== $0 }
        persist(removing: removed)
    }

    func reveal(_ entry: RenderEntry) {
        let url = entry.outputURL
        if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        else { NSWorkspace.shared.open(url.deletingLastPathComponent()) }
    }

    /// Wait for the queue to drain; tests use this.
    func idle() async {
        while let worker { await worker.value }
    }

    private func startNext() {
        guard current == nil, let next = entries.first(where: { $0.status == .queued }) else { return }
        current = next
        next.status = .running
        lastCheckpoint = .now
        persist()
        worker = Task { [weak self] in
            let status: RenderEntry.Status
            do {
                guard let self else { return }
                try await Compositor.$queuedAssetRoot.withValue(next.snapshot?.assetRoot ?? next.assetRoot) {
                    try await self.render(next)
                }
                status = .done
            } catch is CancellationError {
                status = .cancelled
            } catch {
                status = .failed((error as? LocalizedError)?.errorDescription ?? String(describing: error))
            }
            next.status = status
            if next.finished || next.snapshot != nil { next.scene = nil }
            guard let self else { return }
            self.current = nil
            self.worker = nil
            self.persist()
            self.startNext()
        }
    }

    private func render(_ entry: RenderEntry) async throws {
        let plan = entry.plan, base = entry.base
        let scene: Game
        if let copy = entry.scene {
            scene = try copy.fork()
        } else if let storage, let snapshot = entry.snapshot {
            scene = try await storage.restore(snapshot, id: entry.id, plan: plan)
        } else {
            throw RenderJobError("Missing scene snapshot for \(plan.name)")
        }
        try Task.checkCancellation()
        let raster = plan.renderer == .metal ? try AppleRenderer() : nil
        let report: @Sendable (RenderProgress) -> Void = { progress in
            Task { @MainActor [weak self] in
                guard let self, self.current === entry else { return }
                entry.record(progress)
                if self.storage != nil, ContinuousClock.now - self.lastCheckpoint >= .seconds(5) {
                    self.lastCheckpoint = .now
                    self.persist()
                }
            }
        }
        guard plan.format == .movie else {
            let result = try await Self.sequence(plan, scene: scene, base: base, raster: raster, progress: report)
            // UI progress is delivered asynchronously. Commit final counts
            // from the report even if the last progress event is still queued.
            entry.frame = result.frames
            entry.frames = result.frames
            entry.written = result.written
            entry.skipped = result.skipped
            entry.temporal = result.temporal
            return
        }
        let target = entry.outputURL, files = FileManager.default
        if files.fileExists(atPath: target.path) && !plan.overwrite {
            throw RenderJobError("\(target.lastPathComponent) exists. Turn on Replace existing to overwrite it.")
        }
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if RenderEdit.handles(plan) { try await Self.editMovie(plan, scene: scene, base: base, to: target, raster: raster, progress: report) }
        else { entry.temporal = try await Self.movie(plan, scene: scene, base: base, to: target, raster: raster, progress: report) }
    }

    /// Frames for a job on a worker thread. The raster renderer lives on the
    /// main actor and is borrowed one frame at a time; a cancel stops before the next frame.
    nonisolated static func frames(_ plan: RenderJobPlan, raster: AppleRenderer?) throws -> FrameRenderer {
        var inner: FrameRenderer
        if let raster {
            inner = FrameRenderer(name: "Metal raster", indirect: true) { scene, settings, _ in
                try DispatchQueue.main.sync { try MainActor.assumeIsolated { try raster.render(scene, settings: settings) } }
            }
        } else if plan.renderer == .metalPath {
            let tracer = try MetalRayRenderer()
            tracer.clamp = plan.clamp
            tracer.noiseThreshold = plan.noiseThreshold
            tracer.minSamples = plan.minSamples
            inner = FrameRenderer(name: "Metal path tracing", indirect: false, samples: plan.samples, bounces: plan.bounces) {
                scene, settings, seed in
                try tracer.render(scene, settings: settings, samples: plan.samples, bounces: plan.bounces,
                                  denoise: plan.denoise, seed: seed, noiseThreshold: plan.noiseThreshold,
                                  minSamples: plan.minSamples)
            }
            inner.sampleSource = tracer
            inner.traced = { scene, settings, seed, count in
                try tracer.render(scene, settings: settings, samples: count, bounces: plan.bounces,
                                  denoise: plan.denoise, seed: seed, noiseThreshold: plan.noiseThreshold,
                                  minSamples: AdaptiveSampling.clampedMinSamples(plan.minSamples, for: count))
            }
            let trace = { (scene: RenderScene, settings: RenderSettings, seed: UInt32, count: Int, passes: Set<RenderPass>) in
                try tracer.renderWithPasses(scene, settings: settings, samples: count, bounces: plan.bounces,
                                            denoise: plan.denoise, seed: seed, noiseThreshold: plan.noiseThreshold,
                                            minSamples: AdaptiveSampling.clampedMinSamples(plan.minSamples, for: count), passes: passes)
            }
            inner.tracedWithPasses = trace
            inner.renderWithPasses = { try trace($0, $1, $2, plan.samples, $3) }
        } else {
            inner = try FrameRenderer.portable(plan)
        }
        let render = inner.render
        var frames = FrameRenderer(name: inner.name, indirect: inner.indirect, samples: inner.samples, bounces: inner.bounces) {
            try Task.checkCancellation()
            return try render($0, $1, $2)
        }
        frames.sampleSource = inner.sampleSource
        if let traced = inner.traced {
            frames.traced = {
                try Task.checkCancellation()
                return try traced($0, $1, $2, $3)
            }
        }
        if let trace = inner.tracedWithPasses {
            frames.tracedWithPasses = {
                try Task.checkCancellation()
                return try trace($0, $1, $2, $3, $4)
            }
        }
        if let renderWithPasses = inner.renderWithPasses {
            frames.renderWithPasses = {
                try Task.checkCancellation()
                return try renderWithPasses($0, $1, $2, $3)
            }
        }
        return frames
    }

    /// Progress for each encoded movie frame, timed from the one before.
    nonisolated static func movieProgress(_ plan: RenderJobPlan, _ report: @escaping @Sendable (RenderProgress) -> Void) -> (Int, Int) -> Void {
        let clock = ContinuousClock()
        var last = clock.now
        return { frame, count in
            let now = clock.now, elapsed = now - last
            last = now
            report(RenderProgress(item: 0, name: plan.name, frame: frame, frames: count, written: true,
                                  seconds: Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18))
        }
    }

    /// Prepare and render on a worker thread, so a long start tick or trace never stalls the editor.
    @concurrent private static func sequence(_ plan: RenderJobPlan, scene: sending Game, base: URL, raster: AppleRenderer?,
                                             progress: @escaping @Sendable (RenderProgress) -> Void) async throws -> RenderItemReport {
        let frames = try frames(plan, raster: raster)
        if RenderEdit.handles(plan) {
            return try RenderSequence.render(plan, base: base, live: scene, renderer: frames, progress: progress)
        }
        let (game, ticks) = try RenderSequence.prepare(plan, base: base, game: scene)
        return try RenderSequence.run(plan, game: game, ticks: ticks, base: base, renderer: frames, progress: progress)
    }

    /// Simulate, render and encode a movie on a worker thread. The movie
    /// appears only once complete; a cancel or failure leaves nothing behind.
    @concurrent private static func movie(_ plan: RenderJobPlan, scene: sending Game, base: URL, to target: URL, raster: AppleRenderer?,
                                          progress: @escaping @Sendable (RenderProgress) -> Void) async throws -> TemporalDenoiseReport? {
        guard #available(macOS 26, *) else { throw RenderJobError("Movie output needs macOS 26 or later") }
        let (game, ticks) = try RenderSequence.prepare(plan, base: base, game: scene)
        // A cache, sub-tick sampling or a frame range needs frames at exact times, not whole ticks.
        if plan.timed {
            let made = try await AppleTimedMovie.export(plan, game: game, ticks: ticks, base: base, to: target,
                                                        frames: frames(plan, raster: raster), progress: movieProgress(plan, progress))
            return made.temporal
        }
        let shot = plan.item.shot == nil ? nil : game.currentShot
        let env = game.currentEnvironment
        let lutRoot = Compositor.jobAssetRoot(scene: plan.item.scene, base: base)
        try await AppleMovie.export(game, to: target, frames: frames(plan, raster: raster), settings: plan.settings(for: shot), ticks: ticks,
                                    fps: plan.fps, fpsDenominator: plan.pictureRate.denominator, frameAligned: plan.item.shot != nil,
                                    shutter: plan.shutter, hud: plan.hud, audio: plan.audio, codec: plan.codec,
                                    transform: plan.transform(for: shot, environment: env), hdr: plan.hdr,
                                    grade: plan.item.grade ?? shot?.grade, assetRoot: lutRoot, progress: movieProgress(plan, progress))
        return nil
    }
}
#endif
