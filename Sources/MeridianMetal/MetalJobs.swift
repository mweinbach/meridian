#if os(macOS)
import Foundation
import Meridian

/// Native frame sources for render jobs. Metal raster and path tracing live
/// here; the portable renderers come from the core.
@MainActor func frameRenderer(_ kind: RenderJobRenderer, samples: Int, bounces: Int, denoise: Bool,
                              backend: AppleRenderer.Backend = .automatic, metalFX: Bool = false) throws -> FrameRenderer {
    switch kind {
    case .metal:
        let raster = try AppleRenderer(backend: backend, metalFX: metalFX)
        return FrameRenderer(name: "\(raster.name) · \(raster.device.name)", indirect: true) { scene, settings, _ in
            try raster.render(scene, settings: settings)
        }
    case .metalPath:
        let tracer = try MetalRayRenderer()
        let name = "Metal path tracing · \(tracer.device.name)" + (denoise ? " · denoised" : "")
        return FrameRenderer(name: name, indirect: false, samples: samples, bounces: bounces) { scene, settings, seed in
            try autoreleasepool {
                try tracer.render(scene, settings: settings, samples: samples, bounces: bounces, denoise: denoise, seed: seed)
            }
        }
    case .software, .cpuPath: return try FrameRenderer.portable(kind, samples: samples, bounces: bounces)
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
    do { job = try JSONDecoder().decode(RenderJob.self, from: Data(contentsOf: url)) }
    catch { throw JobFailure(description: "Cannot read render job \(url.path): \(error)") }
    let plans = try job.plans()
    let base = url.deletingLastPathComponent()
    var reports = [RenderItemReport]()
    for (index, plan) in plans.enumerated() {
        let (game, ticks) = try RenderSequence.prepare(plan, base: base)
        reports.append(try await renderItem(plan, game: game, ticks: ticks, base: base, item: index))
    }
    JobOutput.emit("report", RenderJobReport(items: reports))
}

@MainActor func renderItem(_ plan: RenderJobPlan, game: Game, ticks: Int, base: URL, item: Int,
                       backend: AppleRenderer.Backend = .automatic, metalFX: Bool = false) async throws -> RenderItemReport {
    let frames = try frameRenderer(plan.renderer, samples: plan.samples, bounces: plan.bounces, denoise: plan.denoise,
                                   backend: backend, metalFX: metalFX)
    guard plan.format == .movie else {
        return try RenderSequence.run(plan, game: game, ticks: ticks, base: base, renderer: frames, item: item) {
            JobOutput.emit("progress", $0)
        }
    }
    guard #available(macOS 26, *) else { throw JobFailure(description: "Movie export requires macOS 26 or later") }
    let target = URL(fileURLWithPath: plan.output, relativeTo: base).standardizedFileURL
    let files = FileManager.default
    if files.fileExists(atPath: target.path) && !plan.overwrite {
        throw JobFailure(description: "\(target.path) exists; set overwrite to replace it")
    }
    try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    let clock = ContinuousClock(), start = clock.now
    var last = start
    let report = try await AppleMovie.export(game, to: target, frames: frames, settings: plan.settings, ticks: ticks,
                                             fps: plan.fps, shutter: plan.shutter, hud: plan.hud, audio: plan.audio,
                                             codec: plan.codec, transform: plan.transform, progress: { frame, count in
        let now = clock.now, elapsed = now - last
        last = now
        JobOutput.emit("progress", RenderProgress(item: item, name: plan.name, frame: frame, frames: count, written: true,
                                                  seconds: Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18))
    })
    let elapsed = clock.now - start
    return .movie(plan, renderer: frames, ticks: ticks, frames: report.frames, integrated: report.integratedFrames,
                  renders: report.renderedPoses,
                  seconds: Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18)
}
#endif
