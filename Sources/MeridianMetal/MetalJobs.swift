#if os(macOS)
import Foundation
import Meridian

/// Native frame sources for render jobs. Metal raster and path tracing live
/// here; the portable renderers come from the core.
@MainActor func frameRenderer(_ kind: RenderJobRenderer, samples: Int, bounces: Int, denoise: Bool, clamp: Float? = nil,
                              noiseThreshold: Float? = nil, minSamples: Int? = nil,
                              transport: RayTransport = .standard,
                              backend: AppleRenderer.Backend = .automatic, metalFX: Bool = false) throws -> FrameRenderer {
    guard kind.supports(transport) else { throw RenderJobError("offline transport requires the cpuPath renderer") }
    switch kind {
    case .metal:
        let raster = try AppleRenderer(backend: backend, metalFX: metalFX)
        return FrameRenderer(name: "\(raster.name) · \(raster.device.name)", indirect: true) { scene, settings, _ in
            try raster.render(scene, settings: settings)
        }
    case .metalPath:
        let tracer = try MetalRayRenderer()
        tracer.clamp = clamp
        tracer.noiseThreshold = noiseThreshold
        tracer.minSamples = minSamples
        let name = "Metal path tracing · \(tracer.device.name)" + (denoise ? " · denoised" : "")
        var frames = FrameRenderer(name: name, indirect: false, samples: samples, bounces: bounces) { scene, settings, seed in
            try autoreleasepool {
                try tracer.render(scene, settings: settings, samples: samples, bounces: bounces, denoise: denoise, seed: seed,
                                  noiseThreshold: noiseThreshold, minSamples: minSamples)
            }
        }
        frames.sampleSource = tracer
        frames.traced = { scene, settings, seed, count in
            try autoreleasepool {
                try tracer.render(scene, settings: settings, samples: count, bounces: bounces, denoise: denoise, seed: seed,
                                  noiseThreshold: noiseThreshold,
                                  minSamples: AdaptiveSampling.clampedMinSamples(minSamples, for: count))
            }
        }
        let trace = { (scene: RenderScene, settings: RenderSettings, seed: UInt32, count: Int, passes: Set<RenderPass>) in
            try autoreleasepool {
                try tracer.renderWithPasses(scene, settings: settings, samples: count, bounces: bounces, denoise: denoise,
                                            seed: seed, noiseThreshold: noiseThreshold,
                                            minSamples: AdaptiveSampling.clampedMinSamples(minSamples, for: count), passes: passes)
            }
        }
        frames.tracedWithPasses = trace
        frames.renderWithPasses = { try trace($0, $1, $2, samples, $3) }
        return frames
    case .software, .cpuPath:
        return try FrameRenderer.portable(kind, samples: samples, bounces: bounces, clamp: clamp,
                                          noiseThreshold: noiseThreshold, minSamples: minSamples, transport: transport)
    }
}

/// One JSON object per line on stdout: progress events, then the report.
enum JobOutput {
    static func emit(_ key: String, _ value: some Encodable) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode([key: value]) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
}

struct JobFailure: Error, CustomStringConvertible {
    let description: String
}

/// Execute every item of a job file in order. Relative paths resolve beside the job.
@MainActor func runJob(at url: URL) async throws {
    let job: RenderJob
    do { job = try RenderJob.decode(Data(contentsOf: url)) }
    catch let error as RenderJobError { throw JobFailure(description: "Invalid render job \(url.path): \(error.message)") }
    catch { throw JobFailure(description: "Cannot read render job \(url.path): \(error.localizedDescription)") }
    let base = url.deletingLastPathComponent()
    _ = try job.plans()
    let plans = try job.expandingShots(base: base).plans()
    var reports = [RenderItemReport]()
    for (index, plan) in plans.enumerated() {
        if RenderEdit.handles(plan) {
            reports.append(try await renderEdit(plan, base: base, item: index))
            continue
        }
        let (game, ticks) = try RenderSequence.prepare(plan, base: base)
        reports.append(try await renderItem(plan, game: game, ticks: ticks, base: base, item: index))
    }
    JobOutput.emit("report", RenderJobReport(items: reports))
}

@MainActor func renderItem(_ plan: RenderJobPlan, game: Game, ticks: Int, base: URL, item: Int,
                       backend: AppleRenderer.Backend = .automatic, metalFX: Bool = false) async throws -> RenderItemReport {
    let frames = try frameRenderer(plan.renderer, samples: plan.samples, bounces: plan.bounces, denoise: plan.denoise, clamp: plan.clamp,
                                   noiseThreshold: plan.noiseThreshold, minSamples: plan.minSamples,
                                   transport: plan.item.transport ?? .standard, backend: backend, metalFX: metalFX)
    guard plan.format == .movie else {
        return try RenderSequence.run(plan, game: game, ticks: ticks, base: base, renderer: frames, item: item) {
            JobOutput.emit("progress", $0)
        }
    }
    guard #available(macOS 26, *) else { throw JobFailure(description: "Movie export requires macOS 26 or later") }
    if plan.timed {
        let target = try movieTarget(plan, base: base)
        let clock = ContinuousClock(), start = clock.now
        var last = start
        let made = try await AppleTimedMovie.export(plan, game: game, ticks: ticks, base: base, to: target, frames: frames) { frame, count in
            JobOutput.emit("progress", RenderProgress(item: item, name: plan.name, frame: frame, frames: count, written: true,
                                                      seconds: lap(clock, &last)))
        }
        var report = RenderItemReport.movie(plan, renderer: frames, ticks: ticks, frames: made.frames, integrated: made.integratedFrames,
                                            renders: made.renderedPoses, seconds: (clock.now - start).jobSeconds)
        report.timeSamples = plan.sampler.samples
        report.temporal = made.temporal
        report.cache = plan.item.sequence.flatMap { plan.cacheURL(base: base, sequence: $0)?.path }
        (report.maxCLL, report.maxFALL) = (made.light?.maxCLL, made.light?.maxFALL)
        return report
    }
    let shot = plan.item.shot == nil ? nil : game.currentShot, startTick = game.playback?.tick
    let env = game.currentEnvironment
    let lutRoot = Compositor.jobAssetRoot(scene: plan.item.scene, base: base)
    let target = try movieTarget(plan, base: base)
    let clock = ContinuousClock(), start = clock.now
    var last = start
    let made = try await AppleMovie.export(game, to: target, frames: frames, settings: plan.settings(for: shot), ticks: ticks,
                                           fps: plan.fps, fpsDenominator: plan.pictureRate.denominator, frameAligned: plan.item.shot != nil,
                                           shutter: plan.shutter, hud: plan.hud, audio: plan.audio,
                                           codec: plan.codec, transform: plan.transform(for: shot, environment: env), hdr: plan.hdr,
                                           grade: plan.item.grade ?? shot?.grade, assetRoot: lutRoot,
                                           progress: { frame, count in
        JobOutput.emit("progress", RenderProgress(item: item, name: plan.name, frame: frame, frames: count, written: true,
                                                  seconds: lap(clock, &last)))
    })
    var report = RenderItemReport.movie(plan, renderer: frames, ticks: ticks, frames: made.frames, integrated: made.integratedFrames,
                                        renders: made.renderedPoses, seconds: (clock.now - start).jobSeconds)
    (report.maxCLL, report.maxFALL) = (made.light?.maxCLL, made.light?.maxFALL)
    if let shot {
        report.shot = shot.name
        report.startTick = startTick
    }
    return report
}

/// Edits, animatics and contact sheets: several clips mixed in scene-linear light.
@MainActor func renderEdit(_ plan: RenderJobPlan, base: URL, item: Int) async throws -> RenderItemReport {
    let frames = try frameRenderer(plan.renderer, samples: plan.samples, bounces: plan.bounces, denoise: plan.denoise, clamp: plan.clamp,
                                   noiseThreshold: plan.noiseThreshold, minSamples: plan.minSamples, transport: plan.item.transport ?? .standard)
    guard plan.format == .movie else {
        return try RenderSequence.render(plan, base: base, renderer: frames, item: item) { JobOutput.emit("progress", $0) }
    }
    guard #available(macOS 26, *) else { throw JobFailure(description: "Movie export requires macOS 26 or later") }
    let game = try RenderEdit.scene(plan, base: base)
    let target = try movieTarget(plan, base: base)
    let clock = ContinuousClock(), start = clock.now
    var last = start
    if plan.timed {
        let edit = try TimedEdit(plan, game: game, base: base)
        let made = try await AppleTimedMovie.export(edit, to: target, frames: frames) { frame, count in
            JobOutput.emit("progress", RenderProgress(item: item, name: plan.name, frame: frame, frames: count, written: true,
                                                      seconds: lap(clock, &last)))
        }
        var report = RenderItemReport.movie(plan, renderer: frames, ticks: edit.timeline.duration, frames: made.frames,
                                            integrated: made.integratedFrames, renders: made.renderedPoses,
                                            seconds: (clock.now - start).jobSeconds)
        (report.timeSamples, report.cache) = (plan.sampler.samples, edit.cache)
        (report.maxCLL, report.maxFALL) = (made.light?.maxCLL, made.light?.maxFALL)
        return report
    }
    let player = try RenderEdit.player(plan, game: game)
    try RenderEdit.attachCaches(plan, player: player, game: game, base: base)
    let editTransform = plan.transform(forEdit: player.edit, environment: game.currentEnvironment)
    let lutRoot = Compositor.jobAssetRoot(scene: plan.item.scene, base: base)
    let frameRange = try plan.editClosedFrameRange(totalFrames: plan.frames(ticks: player.duration))
    let made = try await AppleEditMovie.export(player, base: game, to: target, frames: frames, settings: plan.settings, fps: plan.fps,
                                               fpsDenominator: plan.pictureRate.denominator,
                                               shutter: plan.shutter, hud: plan.hud, audio: plan.audio, codec: plan.codec,
                                               transform: editTransform, hdr: plan.hdr, animatic: plan.animatic,
                                               grade: plan.item.grade, assetRoot: lutRoot, frameRange: frameRange,
                                               progress: { frame, count in
        JobOutput.emit("progress", RenderProgress(item: item, name: plan.name, frame: frame, frames: count, written: true,
                                                  seconds: lap(clock, &last)))
    })
    var report = RenderItemReport.movie(plan, renderer: frames, ticks: player.duration, frames: made.frames,
                                        integrated: made.integratedFrames, renders: made.renderedPoses,
                                        seconds: (clock.now - start).jobSeconds)
    (report.maxCLL, report.maxFALL) = (made.light?.maxCLL, made.light?.maxFALL)
    return report
}

private func movieTarget(_ plan: RenderJobPlan, base: URL) throws -> URL {
    let target = URL(fileURLWithPath: plan.output, relativeTo: base).standardizedFileURL
    let files = FileManager.default
    if files.fileExists(atPath: target.path) && !plan.overwrite {
        throw JobFailure(description: "\(target.path) exists; set overwrite to replace it")
    }
    try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    return target
}

private func lap(_ clock: ContinuousClock, _ last: inout ContinuousClock.Instant) -> Double {
    let now = clock.now, elapsed = now - last
    last = now
    return elapsed.jobSeconds
}

private extension Duration {
    var jobSeconds: Double { Double(components.seconds) + Double(components.attoseconds) * 1e-18 }
}

extension RenderItemReport {
    /// The measured light levels of an HDR movie, for the one-line summary.
    var lightLevels: String { maxCLL.map { " · MaxCLL \($0) · MaxFALL \(maxFALL ?? 0) cd/m²" } ?? "" }
}
#endif
