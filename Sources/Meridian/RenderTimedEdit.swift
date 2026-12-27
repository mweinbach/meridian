import Foundation

extension EditTimeline {
    /// Picture sources at a fractional edit time. A whole tick gives exactly
    /// `layers(at:)`; between ticks the source times and the dissolve and
    /// fade weights move continuously.
    public func layers(time: Double) -> [(clip: Int, tick: Double, weight: Double)] {
        let extra = videoLayers(time: time).map { (clip: $0.clip, tick: $0.sourceTick, weight: $0.weight) }
        guard let span = span(at: Int(time.rounded(.down))) else { return extra }
        let local = time - Double(span.record.lowerBound)
        var weight = fade(span, at: local + 0.5)
        var layers = [(clip: Int, tick: Double, weight: Double)]()
        if let dissolve = span.dissolveTicks, local < Double(dissolve) {
            let mix = min(1, (local + 0.5) / Double(dissolve))
            let previous = spans[span.index - 1]
            let prevTick = tailPosition(after: previous, local: local)
            layers.append((previous.index, prevTick, 1 - mix))
            weight *= mix
        }
        let curTick = sourcePosition(in: span, local: local, clampToSource: span.isRetimed)
        layers.append((span.index, curTick, weight))
        return layers + extra
    }

    /// Record ticks a clip plays past its out point while the next clip dissolves in.
    func tail(_ clip: Int) -> Int { clip + 1 < spans.count ? spans[clip + 1].dissolveTicks ?? 0 : 0 }

    /// Source ticks a clip plays past its out point while the next clip dissolves in.
    func tailSourceTicks(_ clip: Int) -> Int {
        guard clip + 1 < spans.count, let dissolve = spans[clip + 1].clip.dissolve else { return 0 }
        return spans[clip].sourceTail(for: dissolve)
    }
}

/// An edit at exact frame times. Every clip is its own time source, a cache
/// or a fork stepped from its sequence's start, sampled between ticks like a
/// timed shot. A frame's shutter samples are edit times; each one mixes the
/// clips on screen at that instant, so a dissolve blends two moving pictures.
/// The shutter closes early at a hard cut and at a cut inside a clip.
public final class TimedEdit {
    public let plan: RenderJobPlan
    public let edit: Edit
    public let timeline: EditTimeline
    let scene: Game
    private let media: EditMedia
    let assetRoot: URL
    private let caches: [String: SimulationCachePlayer]
    private let cuts: [RenderTimed.Cuts]
    /// Ticks each clip can be asked for, from its first source tick.
    private let reach: [Int]
    private var sources: [Int: SimulationTimeSource] = [:]
    private let passTracer = PassTracer()

    /// `game` is the scene every clip forks. Sequences whose cache exists, or
    /// is baked here when the item asks, play from it; the others step.
    public init(_ plan: RenderJobPlan, game: Game, base: URL) throws {
        self.plan = plan
        scene = game
        media = EditMedia(game)
        assetRoot = Compositor.jobAssetRoot(scene: plan.item.scene, base: base)
        let player = try RenderEdit.player(plan, game: game)
        edit = player.edit
        let timeline = player.timeline
        self.timeline = timeline
        cuts = timeline.allSpans.map { RenderTimed.Cuts(sequence: game.cutscenes[$0.clip.sequence], pinned: $0.clip.shot) }
        // A time between a dissolve's last two ticks blends one tick further.
        reach = timeline.allSpans.map { span in
            let tail = timeline.tailSourceTicks(span.index)
            return min(span.source.count + tail + (tail > 0 ? 1 : 0), span.sequenceDuration - span.source.lowerBound)
        }
        var caches = [String: SimulationCachePlayer]()
        if plan.item.cache != nil {
            let needed = Dictionary(zip(timeline.allSpans, reach).filter { $0.0.clip.video == nil }
                .map { ($0.clip.sequence, $0.source.lowerBound + $1) }, uniquingKeysWith: max)
            for (sequence, frames) in needed.sorted(by: { $0.key < $1.key }) {
                guard let url = plan.cacheURL(base: base, sequence: sequence) else { continue }
                if plan.item.bake != true && !FileManager.default.fileExists(atPath: url.path) { continue }
                guard let cache = try RenderTimed.player(plan, scene: game, sequence: sequence, base: base, through: frames) else { continue }
                // Found before the first frame, not when the clip that runs past the cache comes up.
                guard cache.frames >= frames else {
                    throw RenderJobError("\(plan.name): \(url.lastPathComponent) holds \(cache.frames) frames; this edit plays "
                        + "\(sequence) to frame \(frames). Set bake true or resume the bake to frame \(frames).")
                }
                caches[sequence] = cache
            }
        }
        self.caches = caches
    }

    public var frames: Int { plan.frames(ticks: timeline.duration) }
    /// The cache pattern, when any clip plays from a cache.
    public var cache: String? { caches.isEmpty ? nil : plan.item.cache }

    /// A player for the soundtrack. Sound is mixed from each clip's live events on the 60 Hz clock, and every
    /// clip steps from its sequence's start even beside a cache, so its reverb and loops are warm either way.
    public func soundPlayer() throws -> EditPlayer { try EditPlayer(scene, edit: edit) }

    /// True when edit ticks `n` and `n + 1` are two sides of a cut: a change
    /// of clips without a dissolve, or a cut inside a clip that plays through.
    func cut(after n: Int) -> Bool {
        let a = timeline.span(at: n), b = timeline.span(at: n + 1)
        if a?.index != b?.index && b?.clip.dissolve == nil { return true }
        if timeline.videoSpans.contains(where: { $0.record.lowerBound == n + 1 || $0.record.upperBound == n + 1 }) { return true }
        let next = Set(timeline.layers(at: n + 1).map(\.clip))
        return timeline.layers(at: n).contains { next.contains($0.clip) && cuts[$0.clip].after($0.tick) }
    }

    /// Edit times of one frame's shutter samples, cut short like a timed sequence's.
    public func times(frame: Int) -> [Double] {
        RenderTimed.times(plan, ticks: timeline.duration, frame: frame, cut: cut(after:))
    }

    private func source(_ clip: Int) throws -> SimulationTimeSource {
        if let live = sources[clip] { return live }
        let span = timeline.allSpans[clip], made: SimulationTimeSource
        if let cache = caches[span.clip.sequence] {
            do {
                made = try CachedTimeSource(cache, offset: span.source.lowerBound, ticks: reach[clip], mode: plan.subTick, shot: span.clip.shot)
            } catch let error as SimulationCacheError { throw RenderJobError("\(plan.name): \(error.localizedDescription)") }
        } else {
            // Seeking to the prior shutter can move back one frame at the clip's maximum playback speed.
            let motion = plan.passes.contains(.motion)
            let sourceRate = span.clip.speedCurve == nil ? span.clip.effectiveSpeed : EditClip.speedRange.upperBound
            let keep = motion ? Int(ceil(sourceRate * plan.sampler.interval)) + 2 : 8
            made = SteppedTimeSource(try EditPlayer.prepare(scene, span: span, at: span.source.lowerBound),
                                     ticks: reach[clip], mode: plan.subTick,
                                     history: motion, keep: keep)
        }
        sources[clip] = made
        return made
    }

    /// Exposure of the shot a clip shows, in stops.
    private func stops(_ span: EditTimeline.Span) -> Float {
        span.clip.shot.flatMap { scene.cutscenes[span.clip.sequence]?.shot(named: $0)?.exposure } ?? 0
    }

    /// One frame: the shutter's samples averaged in scene-linear light, each
    /// the weighted mix of its clips. Shot exposure is a display gain, applied
    /// only when `display` is true (PNG and movies). Frames render in order.
    public func frame(_ frame: Int, renderer: FrameRenderer, settings: RenderSettings,
                      display: Bool, frameIndex: Int? = nil) throws -> (image: HDRFrame, renders: Int, samples: Int) {
        let result = try renderFrame(frame, renderer: renderer, settings: settings, display: display, frameIndex: frameIndex)
        return (result.image, result.renders, result.samples)
    }

    func renderFrame(_ frame: Int, renderer: FrameRenderer, settings: RenderSettings,
                     display: Bool, frameIndex: Int? = nil) throws -> (image: HDRFrame, renders: Int, samples: Int, passes: PassFrame?) {
        let now = Int(plan.sampler.open(frame).rounded(.down))
        for clip in sources.keys where timeline.allSpans[clip].record.upperBound + timeline.tail(clip) <= now { sources[clip] = nil }
        let times = self.times(frame: frame)
        let split = times.count > 1 && renderer.traced != nil
        let spp = max(1, (renderer.samples ?? 1) / times.count)
        let gradeIdx = frameIndex ?? (plan.format == .movie ? frame : plan.firstFrame + frame)
        let masterGrade = Compositor.activeEditGrade(item: plan.item.grade, edit: edit.grade)
        var passSource = EditPassSource(settings, master: masterGrade, plan: plan, times: times.count, tracer: passTracer)
        var passes = EditPassExposure(master: masterGrade, requested: plan.passes)
        if plan.passes.contains(.motion) {
            let open = min(plan.sampler.open(frame), Double(timeline.duration - 1)), prior = open - plan.sampler.interval
            if prior >= 0, !(Int(prior.rounded(.down))..<Int(open.rounded(.up))).contains(where: cut(after:)) {
                let activeClips = Set(times.flatMap { timeline.layers(time: $0).map { $0.clip } })
                for layer in timeline.layers(time: prior) where layer.weight > 0 && activeClips.contains(layer.clip) {
                    let span = timeline.allSpans[layer.clip]
                    if span.clip.video != nil { continue }
                    let game = try source(layer.clip).present(at: layer.tick - Double(span.source.lowerBound))
                    if game.playback?.shot != span.clip.shot { try game.pinShot(span.clip.shot) }
                    passSource.previous[layer.clip] = game.frameScene(indirect: false, aspect: settings.renderAspect)
                }
            }
        }
        let uniformOutput = settings.scale != 1 && (masterGrade != nil
            || (plan.item.grade == nil && (scene.environment.grade?.isEnabled == true
                || timeline.allSpans.contains { $0.clip.grade?.isEnabled == true }
                || timeline.allSpans.contains { s in s.clip.shot.flatMap { scene.cutscenes[s.clip.sequence]?.shot(named: $0)?.grade?.isEnabled } == true })))
        var exposure = MovieExposure(), renders = 0
        for (i, time) in times.enumerated() {
            if !passSource.previous.isEmpty {
                let delta = max(0, time - plan.sampler.open(frame))
                passSource.motionScale = Float(plan.sampler.interval / (plan.sampler.interval + delta))
            }
            let active = timeline.layers(time: time).filter { $0.weight > 0 }
            var outW = uniformOutput ? settings.width : settings.renderWidth
            var outH = uniformOutput ? settings.height : settings.renderHeight
            var pixels: [V3]?
            var contributions = [EditPassLayer]()
            for layer in active {
                let span = timeline.allSpans[layer.clip]
                if span.clip.video != nil {
                    let look = Compositor.activeClipGrade(item: plan.item.grade, clip: span.clip.grade, shot: nil, environment: nil)
                    let image = try media.frame(span, at: layer.tick, settings: settings, grade: look, frameIndex: gradeIdx,
                                                assetRoot: assetRoot, outputSize: uniformOutput)
                    if pixels == nil { pixels = [V3](repeating: .zero, count: outW * outH) }
                    span.composite(image, weight: layer.weight, into: &pixels!)
                    if !passSource.needed.isEmpty {
                        contributions.append(.init(nil, Float(layer.weight), track: span.videoTrack))
                    }
                    renders += 1
                    continue
                }
                let game = try source(layer.clip).present(at: layer.tick - Double(span.source.lowerBound))
                // Two clips can share one cache player, so pin and render before advancing to the next layer.
                if game.playback?.shot != span.clip.shot { try game.pinShot(span.clip.shot) }
                let shot = span.clip.shot.flatMap { game.cutscenes[span.clip.sequence]?.shot(named: $0) }
                let clipGrade = Compositor.activeClipGrade(item: plan.item.grade, clip: span.clip.grade,
                                                           shot: shot?.grade, environment: game.currentEnvironment.grade)
                let renderScene = game.frameScene(indirect: renderer.indirect, aspect: settings.renderAspect)
                let seed = RenderTimed.seed(frame: frame, sample: i, count: times.count, time: layer.tick)
                var (image, data) = try passSource.render(renderScene, game: game, renderer: renderer, seed: seed,
                                                          clip: layer.clip, grade: clipGrade, split: split ? spp : nil)
                if !passSource.needed.isEmpty {
                    contributions.append(.init(data, Float(layer.weight), track: span.videoTrack))
                }
                if let clipGrade {
                    image = try Compositor.applyForJob(clipGrade, to: image, settings: settings,
                                                       passes: data, frameIndex: gradeIdx, assetRoot: assetRoot)
                    if let existing = pixels, (outW != settings.width || outH != settings.height) {
                        pixels = HDRFrame(width: outW, height: outH, pixels: existing).resampled(to: settings).pixels
                    }
                    outW = settings.width
                    outH = settings.height
                } else if image.width != outW || image.height != outH {
                    image = image.resampled(to: settings)
                }
                if pixels == nil { pixels = [V3](repeating: .zero, count: outW * outH) }
                span.composite(image, weight: layer.weight, exposure: display ? exp2f(stops(span)) : 1, into: &pixels!)
                renders += 1
            }
            passes.add(contributions, weight: 1)
            if !media.videos.isEmpty { media.release(except: Set(active.map(\.clip))) }
            let black = [V3](repeating: .zero, count: outW * outH)
            let sampleFrame = HDRFrame(width: outW, height: outH, pixels: pixels ?? black)
            let uniform = uniformOutput && sampleFrame.width != settings.width
            exposure.add(uniform ? sampleFrame.resampled(to: settings) : sampleFrame, weight: 1)
        }
        let data = passes.finish()
        let graded = try passes.gradeForJob(exposure.image, settings: settings, frameIndex: gradeIdx, assetRoot: assetRoot)
        return (graded, renders, times.count, data)
    }
}

extension RenderEdit {
    /// Clips whose sequence has a cache start from it instead of stepping
    /// from the sequence's first tick; they step live from there.
    public static func attachCaches(_ plan: RenderJobPlan, player: EditPlayer, game: Game, base: URL) throws {
        guard plan.item.cache != nil else { return }
        let needed = Dictionary(player.timeline.allSpans.filter { $0.clip.video == nil }
            .map { ($0.clip.sequence, $0.source.upperBound) }, uniquingKeysWith: max)
        for (sequence, frames) in needed.sorted(by: { $0.key < $1.key }) {
            guard let url = plan.cacheURL(base: base, sequence: sequence) else { continue }
            if plan.item.bake != true && !FileManager.default.fileExists(atPath: url.path) { continue }
            if let cache = try RenderTimed.player(plan, scene: game, sequence: sequence, base: base, through: frames) {
                player.caches[sequence] = cache
            }
        }
    }

    /// Render an edit's EXR or PNG frames at exact times, verifying any reused frames.
    public static func runTimed(_ plan: RenderJobPlan, game: Game, base: URL, renderer: FrameRenderer,
                                item: Int = 0, progress: (RenderProgress) -> Void = { _ in }) throws -> RenderItemReport {
        guard plan.format != .movie else { throw RenderJobError("\(plan.name): movies need meridian-metal") }
        let clock = ContinuousClock(), began = clock.now
        let settings = plan.settings, display = plan.format != .exr
        let edit = try TimedEdit(plan, game: game, base: base), count = edit.frames
        let indices = try plan.editFrameRange(totalFrames: count)
        let store = try RenderFrameStore(plan, game: game, base: base, renderer: renderer, ticks: edit.timeline.duration, edit: edit.edit, frames: indices)
        var written = 0, renders = 0, integrated = 0, renderSeconds = 0.0
        let transform = plan.transform(forEdit: edit.edit, environment: game.currentEnvironment)
        let hasOverlays = edit.edit.overlays?.isEmpty == false
        for frame in indices {
            if store.skipped.contains(frame) {
                progress(RenderProgress(item: item, name: plan.name, frame: frame, frames: count, written: false, seconds: 0))
                continue
            }
            let started = clock.now
            let made = try edit.renderFrame(frame, renderer: renderer, settings: settings, display: display)
            renders += made.renders
            if made.samples > 1 { integrated += 1 }
            try store.write(frame) { url in
                if hasOverlays || transform != plan.transform {
                    let overlayTick = min(edit.timeline.duration - 1, EditFrameGrid(plan.pictureRate).tick(frame))
                    try writeFrame(made.image, passes: made.passes, frame: frame, overlayTick: overlayTick, edit: edit.edit,
                                   game: game, plan: plan, url: url, transform: transform)
                } else {
                    let master = Compositor.activeEditGrade(item: plan.item.grade, edit: edit.edit.grade)
                    try RenderSequence.write(made.image, passes: made.passes, frame: frame, plan: plan, url: url, grade: master)
                }
            }
            written += 1
            let seconds = (clock.now - started).seconds
            renderSeconds += seconds
            progress(RenderProgress(item: item, name: plan.name, frame: frame, frames: count, written: true, seconds: seconds))
        }
        let sampler = plan.sampler
        let spp = renderer.traced != nil && sampler.samples > 1 ? renderer.samples.map { max(1, $0 / sampler.samples) * sampler.samples } : renderer.samples
        var report = RenderItemReport(name: plan.name, output: plan.output, renderer: renderer.name, width: settings.width,
                                      height: settings.height, fps: plan.fps, fpsDenominator: plan.item.fpsDenominator,
                                      ticks: edit.timeline.duration, frames: indices.count,
                                      written: written, skipped: indices.count - written, renderedPoses: renders, integratedFrames: integrated,
                                      samples: spp, bounces: renderer.bounces, passes: plan.passes,
                                      secondsPerFrame: written > 0 ? renderSeconds / Double(written) : nil, seconds: (clock.now - began).seconds)
        report.timeSamples = sampler.samples
        report.cache = edit.cache
        return report
    }
}
