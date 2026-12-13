#if os(macOS)
import AppKit
import Meridian

extension RenderQueue {
    /// Queue an item, first expanding `shot: "*"` into one item per shot of its sequence or edit.
    @discardableResult func enqueueAll(_ item: RenderJobItem, from game: Game, base: URL) throws -> [RenderEntry] {
        let items = item.shot == "*" ? try RenderJob(items: [item]).expandingShots { _ in game }.items : [item]
        // Validate every item before queueing any, so a bad shot leaves the queue unchanged.
        for each in items { _ = try each.plan().length(in: game) }
        return try items.map { try enqueue($0, from: game, base: base) }
    }

    /// An edit or animatic movie: clips mixed in scene-linear light, encoded on the main actor.
    static func editMovie(_ entry: RenderEntry) async throws {
        guard #available(macOS 26, *) else { throw RenderJobError("Movie output needs macOS 26 or later") }
        let plan = entry.plan, target = entry.outputURL, files = FileManager.default
        if files.fileExists(atPath: target.path) && !plan.overwrite {
            throw RenderJobError("\(target.lastPathComponent) exists. Turn on Replace existing to overwrite it.")
        }
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let game = try entry.scene.fork(), player = try RenderEdit.player(plan, game: game)
        let inner: FrameRenderer
        switch plan.renderer {
        case .metal:
            let raster = try AppleRenderer()
            inner = FrameRenderer(name: raster.name, indirect: true) { scene, settings, _ in try raster.render(scene, settings: settings) }
        case .metalPath:
            let tracer = try MetalRayRenderer()
            inner = FrameRenderer(name: "Metal path tracing", indirect: false, samples: plan.samples, bounces: plan.bounces) {
                try tracer.render($0, settings: $1, samples: plan.samples, bounces: plan.bounces, denoise: plan.denoise, seed: $2)
            }
        default: inner = try FrameRenderer.portable(plan)
        }
        let frames = FrameRenderer(name: inner.name, indirect: inner.indirect) {
            try Task.checkCancellation()
            return try inner.render($0, $1, $2)
        }
        let clock = ContinuousClock()
        var last = clock.now
        try await AppleEditMovie.export(player, base: game, to: target, frames: frames, settings: plan.settings, fps: plan.fps,
                                        shutter: plan.shutter, audio: plan.audio, codec: plan.codec, transform: plan.transform,
                                        animatic: plan.animatic, progress: { frame, count in
            let now = clock.now, elapsed = now - last
            last = now
            entry.record(RenderProgress(item: 0, name: plan.name, frame: frame, frames: count, written: true,
                                        seconds: Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18))
        })
    }
}
#endif
