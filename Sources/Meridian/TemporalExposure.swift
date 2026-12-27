import Foundation

/// One sequence/shot stream, shared by the timed movie and frame writers.
/// History belongs here, before any shot grade, captions or display transform.
final class TimedBeauty {
    private let plan: RenderJobPlan
    private let source: SimulationTimeSource
    private let renderer: FrameRenderer
    private let settings: RenderSettings
    private let cuts: RenderTimed.Cuts
    let temporal: TemporalDenoiser?

    init(_ plan: RenderJobPlan, source: SimulationTimeSource, game: Game, renderer: FrameRenderer, settings: RenderSettings) throws {
        self.plan = plan
        self.source = source
        self.renderer = renderer
        self.settings = settings
        cuts = RenderTimed.Cuts(plan, game: game)
        let strength = plan.item.temporalDenoise ?? 0
        let path = renderer.sampleSource as? RayRenderer
        temporal = strength > 0 ? TemporalDenoiser(strength: strength, cache: path?.cache ?? RayCache()) : nil
        if strength > 0 && plan.noiseThreshold != nil && renderer.sampleSource == nil {
            throw RenderJobError("Adaptive temporal denoising needs a renderer that reports its per-pixel sample counts")
        }
    }

    private func times(_ index: Int) -> [Double] {
        RenderTimed.times(plan, ticks: source.ticks, frame: index, cut: cuts.after)
    }

    private func cut(at frame: Int) -> Bool {
        guard frame > 0 else { return true }
        // Compare the actual poses, not nominal frame opens. At 24 fps a
        // fractional opening at a cut may be rounded to the next shot.
        let a = times(frame - 1), b = times(frame)
        let before = Int(a[a.count / 2].rounded(.down)), now = Int(b[b.count / 2].rounded(.up))
        return (before..<max(before, now)).contains(where: cuts.after)
    }

    /// A seek or hole needs exactly one pose of *raw* history. Recreate the
    /// preceding exposure with its original seeds and integrator variant. Do
    /// this before motion/grade lookups can advance the stepped time source.
    func prepare(_ index: Int, tracedPasses: Set<RenderPass>) throws -> Int {
        guard let temporal, index > 0, temporal.lastIndex != index - 1, !cut(at: index) else { return 0 }
        return try frame(index - 1, tracedPasses: tracedPasses, warmup: true).renders
    }

    func frame(_ frame: Int, tracedPasses: Set<RenderPass> = [], warmup: Bool = false,
               record: ((PassFrame) -> Void)? = nil,
               each: ((RenderScene, Double, UInt32, Int) -> Void)? = nil) throws -> (image: HDRFrame, renders: Int) {
        let times = self.times(frame)
        let split = times.count > 1 ? renderer.traced : nil
        let spp = max(1, (renderer.samples ?? 1) / times.count)
        let adaptive = temporal != nil && plan.noiseThreshold != nil ? renderer.sampleSource : nil
        let previous = adaptive?.recordSampleCounts
        adaptive?.recordSampleCounts = true
        defer { if let previous { adaptive?.recordSampleCounts = previous } }
        var exposure = MovieExposure()
        var pose: RenderScene?
        var counts: [UInt32]?, reciprocal = [Float]()
        for (i, time) in times.enumerated() {
            if temporal != nil { try Task.checkCancellation() }
            let scene = try source.present(at: time).frameScene(indirect: renderer.indirect, aspect: settings.renderAspect)
            let seed = RenderTimed.seed(frame: frame, sample: i, count: times.count, time: time)
            each?(scene, time, seed, times.count)
            if !tracedPasses.isEmpty, let trace = renderer.tracedWithPasses {
                let (image, data) = try trace(scene, settings, seed, spp, tracedPasses)
                exposure.add(image, weight: 1)
                record?(data)
            } else {
                exposure.add(try split.map { try $0(scene, settings, seed, spp) } ?? renderer.render(scene, settings, seed), weight: 1)
            }
            if temporal != nil && i == times.count / 2 { pose = scene }
            if let adaptive {
                guard let n = adaptive.lastSampleCounts, n.count == settings.renderWidth * settings.renderHeight, !n.contains(0) else {
                    throw RenderJobError("Missing adaptive sample counts for temporal frame \(frame)")
                }
                if times.count == 1 { counts = n }
                else {
                    // An equal-weight shutter mean has variance proportional
                    // to sum(1/n_i) / strata², not 1 / sum(n_i).
                    if i == 0 { reciprocal = [Float](repeating: 0, count: n.count) }
                    for p in n.indices { reciprocal[p] += 1 / Float(n[p]) }
                }
            }
        }
        guard let temporal, let pose else { return (exposure.image, times.count) }
        guard exposure.image.width == settings.renderWidth, exposure.image.height == settings.renderHeight,
              exposure.image.width * exposure.image.height <= TemporalDenoiser.maximumPixels else {
            throw RenderJobError("Temporal guides need beauty at the validated internal render size")
        }
        if !reciprocal.isEmpty {
            let factor = Float(times.count * times.count)
            counts = reciprocal.map { UInt32((factor / $0).rounded()) }
        }
        let image = temporal.resolve(exposure.image, scene: pose, index: frame, cut: warmup || cut(at: frame),
                                     samples: spp * times.count, counts: counts, warmup: warmup)
        return (image, times.count)
    }
}
