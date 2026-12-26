import Foundation

extension RenderJobPlan {
    /// True when the item samples time between ticks, so any shutter angle works.
    static func samplesTime(_ item: RenderJobItem) -> Bool {
        item.shutterSamples != nil || (item.subTick != nil && item.subTick != .nearest)
    }

    /// Cache, sub-tick, shutter-sample and frame-range fields.
    static func checkTiming(_ item: RenderJobItem, format: Format) throws {
        func check(_ condition: Bool, _ message: String) throws { if !condition { throw RenderJobError(message) } }
        let edit = item.edit != nil && item.shot == nil
        if let n = item.shutterSamples {
            try check((1...64).contains(n), "shutterSamples must be 1...64")
            try check(n == 1 || (item.shutter ?? 0) > 0, "shutterSamples above 1 need a shutter above 0°")
        }
        if samplesTime(item) {
            try check((0...360).contains(item.shutter ?? 0), "shutter must be 0...360°")
            try check(item.animatic != true && item.contactSheet != true,
                      "sub-tick sampling renders a sequence, a shot or an edit; animatics and contact sheets hold whole ticks")
        }
        try check(item.shutterCurve == nil || item.shutterSamples != nil, "shutterCurve needs shutterSamples")
        if let range = item.frameRange {
            try check(range.count == 2 && range[0] <= range[1], "frameRange is [first, last] with first ≤ last")
            try check(format != .movie || edit, "frameRange applies to EXR and PNG sequences")
            try check(item.animatic != true && item.contactSheet != true,
                      "frameRange applies to sequence, shot and edit renders")
            try check(range[0] >= (item.firstFrame ?? 1), "frameRange starts before firstFrame")
        }
        if let cache = item.cache {
            try check(!cache.isEmpty && !cache.contains("\0"), "cache must be a path")
            try check(cache.lowercased().hasSuffix("." + SimulationCache.fileExtension), "cache must end in .\(SimulationCache.fileExtension)")
            try check(item.sequence != nil || item.edit != nil, "cache needs a sequence or an edit")
            try check(!edit || cache.contains("{sequence}"), "an edit's cache names one file per sequence with {sequence}")
            try check(item.contactSheet != true && item.animatic != true, "contact sheets and animatics do not read caches")
        }
        try check(item.bake == nil || item.cache != nil, "bake needs a cache")
        // Frame sequences reject hud later, with every other movie-only field.
        let timed = (item.cache != nil && !edit) || samplesTime(item)
        try check(format != .movie || !timed || item.hud != true,
                  "hud draws captions on whole ticks; it does not combine with \(edit ? "" : "cache, ")shutterSamples or subTick blend or velocity")
    }

    /// Rendered at exact frame times: from a cache, between ticks or as a frame range.
    /// An edit is timed only when it samples between ticks; its caches alone just start each clip.
    public var timed: Bool { (item.cache != nil && item.edit == nil) || Self.samplesTime(item) || (item.frameRange != nil && item.edit == nil) }

    /// Resolve `frameRange` to 0-based frame indices within `0..<count` for an edit render,
    /// validating that the range is non-empty and lies completely inside the edit's total frames.
    public func editFrameRange(totalFrames count: Int) throws -> Range<Int> {
        guard let range = item.frameRange else { return 0..<count }
        let first = range[0] - firstFrame
        let last = range[1] - firstFrame
        guard count > 0, first >= 0, first <= last, last < count else {
            let maxNumber = firstFrame + max(0, count - 1)
            throw RenderJobError("\(name): frameRange [\(range[0]), \(range[1])] is outside the edit's frames \(firstFrame)...\(maxNumber)")
        }
        return first..<(last + 1)
    }

    /// Resolve `frameRange` to a 0-based closed frame range for movie exporters, or `nil` when unset.
    public func editClosedFrameRange(totalFrames count: Int) throws -> ClosedRange<Int>? {
        guard item.frameRange != nil else { return nil }
        let range = try editFrameRange(totalFrames: count)
        return range.lowerBound...(range.upperBound - 1)
    }

    public var subTick: SubTickMode { item.subTick ?? ((item.shutterSamples ?? 1) > 1 ? .blend : .nearest) }

    public var sampler: ShutterSampler {
        ShutterSampler(fps: fps, degrees: shutter, samples: item.shutterSamples ?? 1, curve: item.shutterCurve ?? .box)
    }

    /// The cache file for `sequence`, relative to the job.
    public func cacheURL(base: URL, sequence: String) -> URL? {
        guard let cache = item.cache else { return nil }
        let name = String(sequence.map { "/\\:".contains($0) ? "_" : $0 })
        return URL(fileURLWithPath: cache.replacingOccurrences(of: "{sequence}", with: name), relativeTo: base).standardizedFileURL
    }
}

/// Renders frames at exact times: 24 fps frames open at 0, 2.5, 5 … ticks.
/// The simulation comes from a cache or from stepping; between ticks it is
/// blended (`SubTickMode`). A shutter is integrated from stratified time
/// samples, cut short at a cut. Path tracers split their samples across the
/// time strata; raster renderers average one image per time sample.
public enum RenderTimed {
    /// Clip length for a cached item, without stepping. The game stays at the scene's start.
    public static func clipTicks(_ plan: RenderJobPlan, game: Game) throws -> Int {
        guard let sequence = plan.item.sequence, let timeline = game.cutscenes[sequence] else {
            throw RenderJobError("\(plan.name): no sequence named \(plan.item.sequence ?? "")")
        }
        if let name = plan.item.shot {
            guard let shot = timeline.shot(named: name) else { throw RenderJobError("\(plan.name): \(sequence) has no shot \(name)") }
            return plan.range(of: shot, in: timeline).count
        }
        let ticks = plan.ticks ?? timeline.duration - plan.startTick
        guard ticks > 0, plan.startTick + ticks <= timeline.duration else {
            throw RenderJobError("\(plan.name): ticks \(plan.startTick)...\(plan.startTick + ticks - 1) run past \(sequence)'s \(timeline.duration)")
        }
        return ticks
    }

    /// Sequence tick of the clip's first frame.
    static func clipStart(_ plan: RenderJobPlan, game: Game) -> Int {
        if let sequence = plan.item.sequence, let name = plan.item.shot, let timeline = game.cutscenes[sequence],
           let shot = timeline.shot(named: name) { return plan.range(of: shot, in: timeline).lowerBound }
        return plan.startTick
    }

    /// Open, check, and if the item asks, bake or resume the cache for a clip.
    public static func player(_ plan: RenderJobPlan, scene: Game, sequence: String, base: URL, through frames: Int,
                              progress: (Int) -> Void = { _ in }) throws -> SimulationCachePlayer? {
        guard let url = plan.cacheURL(base: base, sequence: sequence) else { return nil }
        let source = SimulationCacheSource(sequence: sequence)
        if plan.item.bake == true {
            let status = SimulationCache.status(of: url, scene: scene, source: source)
            var have = 0
            if case .ready(let n, _) = status { have = n }
            if have < frames {
                try SimulationCache.bake(scene, source: source, frames: frames, to: url,
                                         options: SimulationBakeOptions(replace: true), progress: progress)
            }
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw RenderJobError("\(plan.name): no cache at \(url.path); bake it with bakeCache or set bake true")
        }
        do {
            let player = try SimulationCachePlayer(url: url, scene: scene)
            guard player.manifest.source.sequence == sequence else {
                throw RenderJobError("\(plan.name): \(url.lastPathComponent) holds \(player.manifest.source.label), not \(sequence)")
            }
            return player
        } catch let error as SimulationCacheError { throw RenderJobError("\(plan.name): \(error.localizedDescription)") }
    }

    /// The source for a sequence or shot item. A cached item's `game` is the
    /// unstarted scene; otherwise it is the prepared game at the clip's start.
    public static func source(_ plan: RenderJobPlan, game: Game, ticks: Int, base: URL) throws -> SimulationTimeSource {
        if let sequence = plan.item.sequence, plan.item.cache != nil {
            let start = clipStart(plan, game: game)
            guard let player = try player(plan, scene: game, sequence: sequence, base: base, through: start + ticks) else {
                throw RenderJobError("\(plan.name): cache is required")
            }
            do { return try CachedTimeSource(player, offset: start, ticks: ticks, mode: plan.subTick, shot: plan.item.shot) }
            catch let error as SimulationCacheError { throw RenderJobError("\(plan.name): \(error.localizedDescription)") }
        }
        return SteppedTimeSource(game, ticks: ticks, mode: plan.subTick, history: plan.passes.contains(.motion))
    }

    /// Exposure times of every frame, cut short where the sequence cuts.
    public static func times(_ plan: RenderJobPlan, game: Game, ticks: Int, frame: Int) -> [Double] {
        times(plan, ticks: ticks, frame: frame, cut: Cuts(plan, game: game).after)
    }

    /// Exposure times of one frame of a clip of `ticks`, where `cut(n)` says ticks `n` and `n + 1` are two sides of a cut.
    /// The shutter closes on the last tick before a cut: nothing between the two sides is ever part of an exposure.
    static func times(_ plan: RenderJobPlan, ticks: Int, frame: Int, cut: (Int) -> Bool) -> [Double] {
        let sampler = plan.sampler, open = sampler.open(frame)
        var close = min(open + sampler.exposure, Double(ticks - 1))
        var n = Int(open.rounded(.up))
        if Double(n) > open, cut(n - 1) { close = open }
        while Double(n) < close {
            if cut(n) {
                close = Double(n)
                break
            }
            n += 1
        }
        let mode = plan.subTick
        return sampler.times(frame, close: close).map { time in
            let t = min(max(time, 0), Double(ticks - 1)), n = t.rounded(.down), f = t - n
            if mode == .nearest { return n }
            // A frame that opens between the two sides of a cut shows the nearer side.
            if f > 0, cut(Int(n)) { return f < 0.5 ? n : n + 1 }
            return t
        }
    }

    /// Cuts in the clip's sequence, by clip tick: true when tick `n` and `n + 1` are different shots.
    struct Cuts {
        let sequence: Cutscene?
        let pinned: String?
        let start: Int

        init(_ plan: RenderJobPlan, game: Game) {
            sequence = plan.item.sequence.flatMap { game.cutscenes[$0] }
            pinned = plan.item.shot
            start = RenderTimed.clipStart(plan, game: game)
        }

        /// Cuts by sequence tick, for a clip of an edit.
        init(sequence: Cutscene?, pinned: String?) {
            self.sequence = sequence
            self.pinned = pinned
            start = 0
        }

        func after(_ n: Int) -> Bool {
            guard let s = sequence else { return false }
            let p = start + n, next = p + 1
            if pinned == nil, s.shotIndex(at: next) != s.shotIndex(at: p) { return true }
            func cut<Key: TimelineKey>(_ keys: [Key]) -> Bool {
                !keys.isEmpty && keys.segment(at: next).0.tick == next && keys.segment(at: p).0.interpolation == .cut
            }
            return cut(s.cameras) || s.actors?.values.contains(where: cut) == true || s.sky.map(cut) == true
                || s.reaches?.values.contains { $0.contains { cut($0.keys) } } == true
        }
    }

    /// Seed for one time sample. A single sample keeps the legacy per-tick seed.
    static func seed(frame: Int, sample: Int, count: Int, time: Double) -> UInt32 {
        if count == 1 { return FrameRenderer.seed(tick: Int(time.rounded(.down))) }
        return FrameRenderer.seed(tick: frame) &* 0x9E37_79B1 &+ UInt32(truncatingIfNeeded: sample &* 0x85EB_CA6B)
    }

    /// Render one frame from `source`: the shutter's samples averaged in scene-linear light.
    /// `each` sees every time sample's scene, time, seed and the number of samples, for sampled passes.
    public static func frame(_ plan: RenderJobPlan, source: SimulationTimeSource, game: Game, frame: Int,
                             renderer: FrameRenderer, settings: RenderSettings,
                             tracedPasses: Set<RenderPass> = [], record: ((PassFrame) -> Void)? = nil,
                             each: ((RenderScene, Double, UInt32, Int) -> Void)? = nil) throws -> (image: HDRFrame, renders: Int) {
        let times = self.times(plan, game: game, ticks: source.ticks, frame: frame)
        let split = times.count > 1 ? renderer.traced : nil
        let spp = max(1, (renderer.samples ?? 1) / times.count)
        var exposure = MovieExposure()
        for (i, time) in times.enumerated() {
            let scene = try source.present(at: time).frameScene(indirect: renderer.indirect, aspect: settings.renderAspect)
            let seed = seed(frame: frame, sample: i, count: times.count, time: time)
            each?(scene, time, seed, times.count)
            if !tracedPasses.isEmpty, let trace = renderer.tracedWithPasses {
                let (image, data) = try trace(scene, settings, seed, spp, tracedPasses)
                exposure.add(image, weight: 1)
                record?(data)
            } else {
                exposure.add(try split.map { try $0(scene, settings, seed, spp) } ?? renderer.render(scene, settings, seed), weight: 1)
            }
        }
        return (exposure.image, times.count)
    }

    /// Render an EXR or PNG sequence at exact frame times.
    public static func run(_ plan: RenderJobPlan, game: Game, ticks: Int, base: URL, renderer: FrameRenderer,
                           item: Int = 0, progress: (RenderProgress) -> Void = { _ in }) throws -> RenderItemReport {
        guard plan.format != .movie else { throw RenderJobError("\(plan.name): movies need meridian-metal") }
        let clock = ContinuousClock(), began = clock.now
        let settings = plan.settings
        let shot = plan.item.sequence.flatMap { game.cutscenes[$0] }.flatMap { s in plan.item.shot.flatMap { s.shot(named: $0) } }
        let env = game.currentEnvironment
        let activeGrade = plan.grade(for: shot, environment: env)
        let sampling = plan.passSampling(grade: activeGrade)
        let lutRoot = Compositor.jobAssetRoot(scene: plan.item.scene, base: base)
        let look = (transform: plan.transform(for: shot, environment: env), settings: try plan.settings(for: shot))
        let source = try self.source(plan, game: game, ticks: ticks, base: base)
        let sampler = plan.sampler
        let count = MovieShutter(ticks: ticks, fps: plan.fps, degrees: plan.shutter).frames
        var indices = 0..<count
        if let range = plan.item.frameRange {
            let first = range[0] - plan.firstFrame, last = range[1] - plan.firstFrame
            guard first < count else {
                throw RenderJobError("\(plan.name): frameRange starts at \(range[0]); the clip ends at frame \(plan.firstFrame + count - 1)")
            }
            indices = first..<min(count, last + 1)
        }
        let files = FileManager.default
        func url(_ path: String) -> URL { URL(fileURLWithPath: path, relativeTo: base).standardizedFileURL }
        func outputs(_ frame: Int) -> [URL] {
            [url(plan.path(frame: frame))] + (plan.passFiles ? plan.passes.map { url(plan.path(frame: frame, pass: $0)) } : [])
        }
        var skip = Set<Int>()
        for frame in indices {
            let existing = outputs(frame).filter { files.fileExists(atPath: $0.path) }
            if existing.isEmpty || plan.overwrite { continue }
            guard plan.resume else { throw RenderJobError("\(existing[0].path) exists; set resume or overwrite") }
            if outputs(frame).allSatisfy(FrameFile.isComplete) { skip.insert(frame) }
        }
        try files.createDirectory(at: url(plan.path(frame: indices.lowerBound)).deletingLastPathComponent(),
                                  withIntermediateDirectories: true)
        let required = Set(plan.passes).union(activeGrade?.requiredPasses ?? [])
        let traced = plan.tracedPasses(required, renderer: renderer, sampled: sampling.samples != nil)
        let passes = required.subtracting(traced), tracer = passes.isEmpty ? nil : PassTracer()
        let names = game.entities.keys.sorted(), cuts = Cuts(plan, game: game)
        var written = 0, renders = 0, integrated = 0, renderSeconds = 0.0
        for frame in indices {
            let started = clock.now
            if skip.contains(frame) {
                progress(RenderProgress(item: item, name: plan.name, frame: frame, frames: count, written: false, seconds: 0))
                continue
            }
            var data: PassFrame?, sampled: PassSamples?, each: ((RenderScene, Double, UInt32, Int) -> Void)?
            if let tracer {
                // Motion covers one exact frame interval, unless a cut lies inside it.
                let open = min(sampler.open(frame), Double(ticks - 1)), before = open - sampler.interval
                var previous: RenderScene?
                if passes.contains(.motion), before >= 0,
                   !(Int(before.rounded(.down))..<Int(open.rounded(.up))).contains(where: cuts.after) {
                    previous = try source.present(at: before).frameScene(indirect: renderer.indirect, aspect: settings.renderAspect)
                }
                if let n = sampling.samples {
                    // The beauty's own time samples: its scenes, seeds and split of the sample count.
                    let into = PassSamples(width: settings.width, height: settings.height, passes: passes, policy: sampling.policy)
                    sampled = into
                    each = { scene, time, seed, count in
                        into.add(tracer, scene: scene, previous: previous, motionScale: Float(sampler.interval / (time - before)),
                                 samples: max(1, n / count), seed: seed)
                    }
                } else {
                    let now = try source.present(at: open).frameScene(indirect: renderer.indirect, aspect: settings.renderAspect)
                    data = tracer.render(now, previous: previous, width: settings.width, height: settings.height, passes: passes,
                                         matteSamples: plan.matteSamples, names: names)
                }
            }
            var lighting = PassAOVExposure(width: settings.width, height: settings.height)
            let (image, samples) = try self.frame(plan, source: source, game: game, frame: frame, renderer: renderer,
                                                   settings: settings, tracedPasses: traced,
                                                   record: { lighting.add($0, weight: 1) }, each: each)
            data = lighting.merge(into: sampled?.frame(names: names) ?? data, names: names)
            data?.describe(plan: plan, traced: traced, poses: samples)
            renders += samples
            if samples > 1 { integrated += 1 }
            let graded = try Compositor.applyForJob(activeGrade, to: image, settings: settings,
                                                    passes: data, frameIndex: plan.firstFrame + frame, assetRoot: lutRoot)
            let savedPasses = activeGrade == nil ? data : data?.keeping(plan.passes)
            try RenderSequence.write(graded, passes: savedPasses, frame: frame, plan: plan, url: url, look: look)
            written += 1
            let seconds = (clock.now - started).seconds
            renderSeconds += seconds
            progress(RenderProgress(item: item, name: plan.name, frame: frame, frames: count, written: true, seconds: seconds))
        }
        let spp = renderer.traced != nil && sampler.samples > 1 ? renderer.samples.map { max(1, $0 / sampler.samples) * sampler.samples } : renderer.samples
        var report = RenderItemReport(name: plan.name, output: plan.output, renderer: renderer.name,
                                      width: settings.width, height: settings.height, fps: plan.fps, ticks: ticks,
                                      frames: indices.count, written: written, skipped: indices.count - written, renderedPoses: renders,
                                      integratedFrames: integrated, samples: spp, bounces: renderer.bounces,
                                      passes: plan.passes, secondsPerFrame: written > 0 ? renderSeconds / Double(written) : nil,
                                      seconds: (clock.now - began).seconds)
        if let shot {
            report.shot = shot.name
            report.startTick = clipStart(plan, game: game)
        }
        report.timeSamples = sampler.samples
        if !plan.passes.isEmpty {
            report.passPolicy = sampling.policy
            report.passSamples = sampling.samples
        }
        report.cache = plan.item.sequence.flatMap { plan.cacheURL(base: base, sequence: $0)?.path }
        return report
    }
}
