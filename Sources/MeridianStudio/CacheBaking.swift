#if os(macOS)
import Foundation
import Meridian

/// Bake, resume, rebake and delete the open sequence's cache. A bake runs on
/// a worker thread with a copy of the scene, so the editor stays usable; an
/// edit made meanwhile only makes the finished cache stale. Cancel preserves
/// the prior generation or leaves the first bake resumable.
extension CacheSession {
    enum BakeMode { case bake, resume, rebake }

    /// Frames a bake through the end of the sequence, or of one of its shots, holds.
    static func frames(_ sequence: Cutscene, shot: String?) -> Int {
        guard let shot, let take = sequence.shot(named: shot) else { return sequence.duration + 1 }
        return min(sequence.duration, take.end) + 1
    }

    /// Bake the open sequence from its first tick until the cache holds frames
    /// through `shot`'s end, or the whole sequence. A shot uses the sequence's
    /// cache: render jobs and the viewport pin the shot on its frames.
    func start(_ mode: BakeMode, editor: Editor, shot: String? = nil) {
        guard bake == nil else { return }
        guard !editor.playing else { editor.message = "Stop the preview to bake the authored scene."; return }
        guard let sequence = editor.sequence, let url = editor.sequenceCacheURL else { return }
        let name = editor.sequenceName, target = Self.frames(sequence, shot: shot)
        var options = options
        switch mode {
        case .bake: break
        case .resume:
            // Resuming must reproduce the file's key, so it keeps the file's own settings.
            if let manifest = SimulationCache.manifest(of: url) {
                options = SimulationBakeOptions(quality: manifest.quality, floatBits: manifest.floatBits,
                                                keyInterval: manifest.keyInterval)
            }
        case .rebake:
            options.replace = true
        }
        // The copy is taken now, so edits made after Bake only make the result stale.
        let scene: Game
        do {
            try options.validate()
            scene = try editor.game.fork()
        } catch { editor.report(error); return }
        let known = lanes[name]
        let have = mode != .rebake && (known?.kind == .ready || known?.kind == .partial) ? known?.frames ?? 0 : 0
        let progress = CacheBakeProgress(sequence: name, frames: have, target: target)
        bake = progress
        let id = progress.id
        let report: @Sendable (Int) -> Void = { frame in
            Task { @MainActor [weak self] in self?.advance(id, to: frame + 1) }
        }
        bakeTask = Task { [weak self] in
            var failure: Error?
            do {
                let result = try await Self.run(try scene.fork(), sequence: name, frames: target, url: url, options: options, progress: report)
                if let note = result.continuation { editor.message = note }
            } catch { failure = error }
            guard let self, self.bake?.id == id else { return }
            self.bake = nil
            self.bakeTask = nil
            self.forget(name)
            if let failure, !(failure is CancellationError) { editor.report(failure) }
            // A cancelled bake's task is cancelled too; check the file it left in a fresh one.
            await Task { await self.refresh(editor) }.value
        }
    }

    func cancelBake() {
        bake?.cancelling = true
        bakeTask?.cancel()
    }

    /// Remove the open sequence's cache file.
    func delete(editor: Editor) {
        guard let url = editor.sequenceCacheURL, bake?.sequence != editor.sequenceName else { return }
        do { try Self.delete(url) } catch { editor.report(error) }
        forget(editor.sequenceName)
    }

    private static func delete(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private func advance(_ id: UUID, to frames: Int) {
        guard var progress = bake, progress.id == id else { return }
        if progress.firstFrame == nil {
            progress.firstFrame = frames - 1
            progress.started = .now
        }
        progress.frames = max(progress.frames, frames)
        bake = progress
    }

    /// Bake on a worker thread. Cancelling the task stops between ticks.
    @concurrent static func run(_ scene: sending Game, sequence: String, frames: Int, url: URL, options: SimulationBakeOptions,
                                progress: @escaping @Sendable (Int) -> Void) async throws -> SimulationBakeReport {
        try SimulationCache.bake(scene, source: SimulationCacheSource(sequence: sequence), frames: frames, to: url,
                                 options: options, progress: progress, cancelled: { Task.isCancelled })
    }
}
#endif
