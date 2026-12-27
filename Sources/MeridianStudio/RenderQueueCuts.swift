#if os(macOS)
import AppKit
import Meridian

extension RenderQueue {
    /// Queue an item, first expanding `shot: "*"` into one item per shot of its sequence or edit.
    @discardableResult func enqueueAll(_ item: RenderJobItem, from game: Game, base: URL,
                                      assetRoot: URL? = nil, copyAssets: Bool = false) throws -> [RenderEntry] {
        let items = try RenderJob(items: [item]).expandingShots { _ in game }.items
        // Validate every item before queueing any, so a bad shot leaves the queue unchanged.
        for each in items { _ = try each.plan().length(in: game) }
        return try items.map { try enqueue($0, from: game, base: base, assetRoot: assetRoot, copyAssets: copyAssets) }
    }

    /// An edit or animatic movie: clips mixed in scene-linear light, encoded on a worker thread.
    @concurrent static func editMovie(_ plan: RenderJobPlan, scene: sending Game, base: URL, to target: URL, raster: AppleRenderer?,
                                      progress: @escaping @Sendable (RenderProgress) -> Void) async throws {
        guard #available(macOS 26, *) else { throw RenderJobError("Movie output needs macOS 26 or later") }
        // Sub-tick sampling needs every clip at exact frame times, not whole ticks.
        if plan.timed {
            try await AppleTimedMovie.export(TimedEdit(plan, game: scene, base: base), to: target, frames: frames(plan, raster: raster),
                                             progress: movieProgress(plan, progress))
            return
        }
        let player = try RenderEdit.player(plan, game: scene)
        // Clips start from their sequences' caches when the job names one, as the command line does.
        try RenderEdit.attachCaches(plan, player: player, game: scene, base: base)
        let editTransform = plan.transform(forEdit: player.edit, environment: scene.currentEnvironment)
        let lutRoot = Compositor.jobAssetRoot(scene: plan.item.scene, base: base)
        let frameRange = try plan.editClosedFrameRange(totalFrames: plan.frames(ticks: player.duration))
        try await AppleEditMovie.export(player, base: scene, to: target, frames: frames(plan, raster: raster), settings: plan.settings,
                                        fps: plan.fps, fpsDenominator: plan.pictureRate.denominator,
                                        shutter: plan.shutter, hud: plan.hud, audio: plan.audio, codec: plan.codec,
                                        transform: editTransform, hdr: plan.hdr, animatic: plan.animatic,
                                        grade: plan.item.grade, assetRoot: lutRoot, frameRange: frameRange,
                                        progress: movieProgress(plan, progress))
    }
}
#endif
