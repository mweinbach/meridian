import Foundation

/// One renderer behind a sequence or movie. Raster renderers want the game's
/// indirect irradiance pass; path tracers integrate light themselves. The seed
/// is a pure function of the pose's clip tick, so a re-rendered frame matches.
public struct FrameRenderer {
    /// Workers keep the original shutter clock and fence publication at the frame store.
    var assignment: RenderFrameAssignment?
    public let name: String
    public let indirect: Bool
    public let samples, bounces: Int?
    public let render: (RenderScene, RenderSettings, UInt32) throws -> HDRFrame
    /// The job enables count readback only for adaptive temporal captures.
    package var sampleSource: (any TemporalSampleSource)?
    /// Path tracers: render with a given sample count, so a motion-blurred
    /// frame spreads its samples across the shutter's time strata.
    public var traced: ((RenderScene, RenderSettings, UInt32, Int) throws -> HDRFrame)? = nil
    /// Path tracers: render beauty together with requested expanded AOV passes in one trace.
    public var renderWithPasses: ((RenderScene, RenderSettings, UInt32, Set<RenderPass>) throws -> (HDRFrame, PassFrame))? = nil
    /// The same trace with the beauty sample budget for a single shutter stratum.
    public var tracedWithPasses: ((RenderScene, RenderSettings, UInt32, Int, Set<RenderPass>) throws -> (HDRFrame, PassFrame))? = nil

    public init(name: String, indirect: Bool, samples: Int? = nil, bounces: Int? = nil,
                render: @escaping (RenderScene, RenderSettings, UInt32) throws -> HDRFrame) {
        self.name = name
        self.indirect = indirect
        self.samples = samples
        self.bounces = bounces
        self.render = render
    }

    /// The portable renderers. Metal variants are supplied by Apple hosts.
    public static func portable(_ plan: RenderJobPlan) throws -> FrameRenderer {
        try portable(plan.renderer, samples: plan.samples, bounces: plan.bounces, clamp: plan.clamp,
                     noiseThreshold: plan.noiseThreshold, minSamples: plan.minSamples, transport: plan.item.transport ?? .standard)
    }

    public static func portable(_ renderer: RenderJobRenderer, samples: Int, bounces: Int,
                                clamp: Float? = nil, noiseThreshold: Float? = nil,
                                minSamples: Int? = nil, transport: RayTransport = .standard) throws -> FrameRenderer {
        guard renderer.supports(transport) else { throw RenderJobError("offline transport requires the cpuPath renderer") }
        switch renderer {
        case .software:
            let raster = SoftwareRenderer()
            return FrameRenderer(name: "Software", indirect: true) { scene, settings, _ in raster.render(scene, settings: settings) }
        case .cpuPath:
            let tracer = RayRenderer()
            tracer.transport = transport
            tracer.clamp = clamp
            tracer.noiseThreshold = noiseThreshold
            tracer.minSamples = minSamples
            let name = transport == .offline ? "CPU path tracing · offline" : "CPU path tracing"
            var frames = FrameRenderer(name: name, indirect: false, samples: samples, bounces: bounces) {
                try tracer.render($0, settings: $1, samples: samples, bounces: bounces, seed: $2,
                                  noiseThreshold: noiseThreshold, minSamples: minSamples)
            }
            frames.sampleSource = tracer
            frames.traced = {
                try tracer.render($0, settings: $1, samples: $3, bounces: bounces, seed: $2,
                                  noiseThreshold: noiseThreshold,
                                  minSamples: AdaptiveSampling.clampedMinSamples(minSamples, for: $3))
            }
            let trace = { (scene: RenderScene, settings: RenderSettings, seed: UInt32, count: Int, passes: Set<RenderPass>) in
                try tracer.renderWithPasses(scene, settings: settings, samples: count, bounces: bounces, seed: seed,
                                            noiseThreshold: noiseThreshold,
                                            minSamples: AdaptiveSampling.clampedMinSamples(minSamples, for: count), passes: passes)
            }
            frames.tracedWithPasses = trace
            frames.renderWithPasses = { try trace($0, $1, $2, samples, $3) }
            return frames
        case .metal, .metalPath: throw RenderJobError("The \(renderer.rawValue) renderer needs Metal on macOS")
        }
    }

    public static func seed(tick: Int) -> UInt32 { UInt32(truncatingIfNeeded: tick + 1) }
}

public struct RenderProgress: Codable, Sendable {
    public let item: Int
    public let name: String
    public let frame, frames: Int
    public let written: Bool
    public let seconds: Double

    public init(item: Int, name: String, frame: Int, frames: Int, written: Bool, seconds: Double) {
        self.item = item
        self.name = name
        self.frame = frame
        self.frames = frames
        self.written = written
        self.seconds = seconds
    }
}

public struct RenderItemReport: Codable, Sendable {
    public let name, output, renderer: String
    public let width, height, fps: Int
    public var fpsDenominator: Int? = nil
    public let ticks, frames, written, skipped, renderedPoses, integratedFrames: Int
    public var pictureRate: PictureRate { PictureRate(fps, denominator: fpsDenominator ?? 1) }
    public let samples, bounces: Int?
    public let passes: [RenderPass]
    public let secondsPerFrame: Double?
    public let seconds: Double
    /// The shot rendered, and the sequence tick of its first frame, handles included.
    public var shot: String? = nil
    public var startTick: Int? = nil
    /// Time samples per frame and the cache played, for sub-tick renders.
    public var timeSamples: Int? = nil
    /// Resolved primary visibility and requested spatial sample budget (before time splitting).
    public var passPolicy: PassPolicy? = nil
    public var passSamples: Int? = nil
    public var cache: String? = nil
    public var temporal: TemporalDenoiseReport? = nil
    /// Light levels measured from a movie's frames, in cd/m².
    public var maxCLL: Int? = nil
    public var maxFALL: Int? = nil
}

extension RenderItemReport {
    /// Summary of a finished movie; every frame is written.
    public static func movie(_ plan: RenderJobPlan, renderer: FrameRenderer, ticks: Int, frames: Int,
                             integrated: Int, renders: Int, seconds: Double) -> Self {
        RenderItemReport(name: plan.name, output: plan.output, renderer: renderer.name, width: plan.settings.width,
                         height: plan.settings.height, fps: plan.fps, fpsDenominator: plan.item.fpsDenominator,
                         ticks: ticks, frames: frames, written: frames,
                         skipped: 0, renderedPoses: renders, integratedFrames: integrated, samples: renderer.samples,
                         bounces: renderer.bounces, passes: [], secondsPerFrame: frames > 0 ? seconds / Double(frames) : nil,
                         seconds: seconds)
    }
}

public struct RenderJobReport: Codable, Sendable {
    public let items: [RenderItemReport]
    public var frames: Int { items.reduce(0) { $0 + $1.frames } }
    public var written: Int { items.reduce(0) { $0 + $1.written } }
    public var seconds: Double { items.reduce(0) { $0 + $1.seconds } }

    public init(items: [RenderItemReport]) { self.items = items }

    enum CodingKeys: String, CodingKey { case items, frames, written, seconds }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items, forKey: .items)
        try c.encode(frames, forKey: .frames)
        try c.encode(written, forKey: .written)
        try c.encode(seconds, forKey: .seconds)
    }
    public init(from decoder: any Decoder) throws {
        items = try decoder.container(keyedBy: CodingKeys.self).decode([RenderItemReport].self, forKey: .items)
    }
}

public enum RenderSequence {
    /// Load the item's scene (relative to `base`), start its sequence and advance
    /// to `startTick`. Returns the game and clip length in ticks.
    public static func prepare(_ plan: RenderJobPlan, base: URL, game existing: Game? = nil) throws -> (Game, Int) {
        let game: Game
        if let existing { game = existing }
        else {
            guard let scene = plan.item.scene else { throw RenderJobError("\(plan.name): scene is required") }
            game = Game(terrain: false)
            try game.openScene(at: URL(fileURLWithPath: scene, relativeTo: base).standardizedFileURL)
        }
        // A cached clip seeks instead of stepping; the scene stays at its start.
        if plan.item.cache != nil { return (game, try RenderTimed.clipTicks(plan, game: game)) }
        if let sequence = plan.item.sequence {
            guard let timeline = game.cutscenes[sequence] else { throw RenderJobError("\(plan.name): no sequence named \(sequence)") }
            try game.playCutscene(sequence)
            if let name = plan.item.shot {
                guard let shot = timeline.shot(named: name) else { throw RenderJobError("\(plan.name): \(sequence) has no shot \(name)") }
                // Handles run past the shot through its own camera and look.
                try game.pinShot(name)
                let range = plan.range(of: shot, in: timeline)
                game.step(ticks: range.lowerBound)
                return (game, range.count)
            }
        }
        if existing == nil, game.mission != nil { try game.markLevelStart() }
        game.step(ticks: plan.startTick)
        guard let ticks = plan.ticks ?? game.replay?.remaining ?? game.cutsceneStatus.map({ $0.duration - $0.tick }),
              ticks > 0 else { throw RenderJobError("\(plan.name): specify ticks, a sequence or a replay") }
        return (game, ticks)
    }

    /// Render an EXR or PNG sequence. The simulation always advances through
    /// every tick so that frames skipped on resume leave later frames unchanged.
    public static func run(_ plan: RenderJobPlan, game: Game, ticks: Int, base: URL, renderer: FrameRenderer,
                           item: Int = 0, progress: (RenderProgress) -> Void = { _ in }) throws -> RenderItemReport {
        if plan.timed { return try RenderTimed.run(plan, game: game, ticks: ticks, base: base, renderer: renderer, item: item, progress: progress) }
        guard plan.format != .movie else { throw RenderJobError("\(plan.name): movies need meridian-metal") }
        let clock = ContinuousClock(), began = clock.now
        let settings = plan.settings
        let shot = plan.item.shot == nil ? nil : game.currentShot
        let env = game.currentEnvironment
        let activeGrade = plan.grade(for: shot, environment: env)
        let sampling = plan.passSampling(grade: activeGrade)
        let lutRoot = Compositor.jobAssetRoot(scene: plan.item.scene, base: base)
        let look = (transform: plan.transform(for: shot, environment: env), settings: try plan.settings(for: shot))
        let startTick = game.playback?.tick
        let schedule = plan.schedule(ticks: ticks, origin: startTick ?? 0)
        let passes = Set(plan.passes).union(activeGrade?.requiredPasses ?? [])
        let indices = renderer.assignment?.frames ?? 0..<schedule.frames
        let store = try RenderFrameStore(plan, game: game, base: base, renderer: renderer, ticks: ticks, frames: indices)
        // Motion needs the pose one tick before each rendered frame opens.
        let motionTicks = passes.contains(.motion)
            ? Set(indices.filter { !store.skipped.contains($0) }.map { schedule[$0].first - 1 }.filter { $0 >= 0 }) : []
        var priorScenes = [Int: RenderScene]()
        let requestedTraced = plan.tracedPasses(passes, renderer: renderer, sampled: sampling.samples != nil)
        let legacyPasses = passes.subtracting(requestedTraced)
        let tracer = legacyPasses.isEmpty ? nil : PassTracer()
        let names = game.entities.keys.sorted()
        var frame = 0, written = 0, renders = 0, integrated = 0, renderSeconds = 0.0
        var exposure = MovieExposure(), previous: MoviePose?, data: PassFrame?
        var sampled: PassSamples?, prior: RenderScene?
        var aovExposure = PassAOVExposure(width: settings.width, height: settings.height)
        var started = clock.now
        for tick in 0..<ticks {
            var scene: RenderScene?
            func current() -> RenderScene {
                if let scene { return scene }
                let next = game.frameScene(indirect: renderer.indirect, aspect: settings.renderAspect)
                scene = next
                return next
            }
            var rendered: HDRFrame?
            var renderedAOV: PassFrame?
            while frame < indices.upperBound, schedule[frame].first <= tick {
                let window = schedule[frame], skipping = frame < indices.lowerBound || store.skipped.contains(frame)
                if previous?.continues(into: game) != false {
                    if !skipping {
                        if exposure.samples == 0 {
                            started = clock.now
                            prior = priorScenes.removeValue(forKey: tick)
                            if sampling.samples != nil && tracer != nil {
                                sampled = PassSamples(width: settings.width, height: settings.height, passes: legacyPasses, policy: sampling.policy)
                            } else {
                                data = tracer?.render(current(), previous: prior, width: settings.width, height: settings.height,
                                                      passes: legacyPasses, matteSamples: plan.matteSamples, names: names)
                            }
                        }
                        if let tracer, let n = sampling.samples {
                            // Every pose the exposure integrates, with its seed and weight.
                            sampled?.add(tracer, scene: current(), previous: prior, motionScale: 1 / Float(tick - window.first + 1),
                                         samples: n, seed: FrameRenderer.seed(tick: tick), weight: window.weight(at: tick))
                        }
                        if rendered == nil {
                            if let traceWithPasses = renderer.renderWithPasses, !requestedTraced.isEmpty {
                                let pair = try traceWithPasses(current(), settings, FrameRenderer.seed(tick: tick), requestedTraced)
                                rendered = pair.0
                                renderedAOV = pair.1
                            } else {
                                rendered = try renderer.render(current(), settings, FrameRenderer.seed(tick: tick))
                                renderedAOV = nil
                            }
                            renders += 1
                        }
                        let weight = window.weight(at: tick)
                        exposure.add(rendered!, weight: weight)
                        if let renderedAOV { aovExposure.add(renderedAOV, weight: weight) }
                    }
                    if tick < window.last {
                        previous = MoviePose(game)
                        break
                    }
                }
                if !skipping {
                    if exposure.samples > 1 { integrated += 1 }
                    var passData = aovExposure.merge(into: sampled?.frame(names: names) ?? data, names: names)
                    passData?.describe(plan: plan, traced: requestedTraced, poses: exposure.samples)
                    let graded = try Compositor.applyForJob(activeGrade, to: exposure.image, settings: settings,
                                                            passes: passData, frameIndex: plan.firstFrame + frame, assetRoot: lutRoot)
                    let savedPasses = activeGrade == nil ? passData : passData?.keeping(plan.passes)
                    try store.write(frame) { url in
                        try write(graded, passes: savedPasses, frame: frame, plan: plan, url: url, look: look, grade: activeGrade)
                    }
                    written += 1
                    renderSeconds += (clock.now - started).seconds
                }
                if frame >= indices.lowerBound {
                    progress(RenderProgress(item: item, name: plan.name, frame: frame, frames: schedule.frames,
                                            written: !skipping, seconds: skipping ? 0 : (clock.now - started).seconds))
                }
                exposure = MovieExposure()
                previous = nil
                data = nil
                sampled = nil
                aovExposure = PassAOVExposure(width: settings.width, height: settings.height)
                frame += 1
            }
            if motionTicks.contains(tick) { priorScenes[tick + 1] = current() }
            if renderer.assignment != nil && frame >= indices.upperBound { break }
            game.step(Input())
        }
        guard frame == indices.upperBound else { throw RenderJobError("\(plan.name): incomplete sequence") }
        var report = RenderItemReport(name: plan.name, output: plan.output, renderer: renderer.name,
                                width: settings.width, height: settings.height, fps: plan.fps, fpsDenominator: plan.item.fpsDenominator, ticks: ticks,
                                frames: indices.count, written: written, skipped: indices.count - written, renderedPoses: renders,
                                integratedFrames: integrated, samples: renderer.samples, bounces: renderer.bounces,
                                passes: plan.passes, secondsPerFrame: written > 0 ? renderSeconds / Double(written) : nil,
                                seconds: (clock.now - began).seconds)
        if !plan.passes.isEmpty {
            report.passPolicy = sampling.policy
            report.passSamples = sampling.samples
        }
        if let shot {
            report.shot = shot.name
            report.startTick = startTick
        }
        return report
    }

    static func write(_ image: HDRFrame, passes: PassFrame?, frame: Int, plan: RenderJobPlan, url: (String) -> URL,
                      look: (transform: DisplayTransform, settings: RenderSettings)? = nil, grade: CompositeStack? = nil) throws {
        let settings = plan.settings
        switch plan.format {
        case .exr:
            var layers = ImageLayers(width: settings.width, height: settings.height)
            layers.set(rgb: nil, image.resampled(to: settings).pixels)
            layers.markLinearBeauty(grade: grade)
            passes?.write(into: &layers)
            layers.store(plan.pixelType)
            try plan.writeEXR(layers, to: url(plan.path(frame: frame)))
        case .png:
            let data = (look?.transform ?? plan.transform).png(image, settings: look?.settings ?? settings, compress: true)
            try data.write(to: url(plan.path(frame: frame)), options: .atomic)
        case .movie: throw RenderJobError("movies are not frame sequences")
        }
        try writePassFiles(passes, frame: frame, plan: plan, url: url)
    }

    static func writePassFiles(_ passes: PassFrame?, frame: Int, plan: RenderJobPlan, url: (String) -> URL) throws {
        guard let passes, plan.passFiles else { return }
        let settings = plan.settings
        for pass in plan.passes {
            var single = passes
            for other in RenderPass.allCases where other != pass { single.clear(other) }
            var layers = ImageLayers(width: settings.width, height: settings.height)
            single.write(into: &layers)
            layers.store(plan.pixelType)
            try layers.writeEXR(to: url(plan.path(frame: frame, pass: pass)), compression: plan.compression, tiles: plan.exrLayout.tiles)
        }
    }
}

extension PassFrame {
    mutating func clear(_ pass: RenderPass) {
        switch pass {
        case .depth: depth = []
        case .normal: normal = []
        case .albedo: albedo = []
        case .emission: emission = []
        case .motion: motion = []
        case .object: matte = []
        case .position: position = []
        case .uv: uv = []
        case .ao: ao = []
        case .mist: mist = []
        case .shadow: shadow = []
        case .diffuse: diffuse = []
        case .specular: specular = []
        case .indirect: indirect = []
        }
    }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) * 1e-18 }
}
