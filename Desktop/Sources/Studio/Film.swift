import Foundation
import Meridian

/// One short software render of the authored take, including unsaved edits.
/// The renderer replays from zero so simulated motion at the in point is real.
struct FilmJob: Sendable {
    static let capabilities = "OpenGL viewport, CPU frames. No Metal, hardware export, movie codecs or muxed audio."
    let plan: RenderJobPlan
    let folder: URL

    init(_ doc: StudioDocument, folder: URL, start: Int, ticks: Int, width: Int = 640, height: Int = 360,
         fps: Int = 30, exr: Bool = false) throws {
        guard let sequence = doc.sequence, let shot = doc.shot else { throw StudioIssue("Choose a take to export.") }
        guard (0...doc.lastTick).contains(start), (1...600).contains(ticks), ticks <= shot.duration - start,
              (64...1920).contains(width), (64...1080).contains(height), [24, 30, 60].contains(fps) else {
            throw StudioIssue("Use 1-600 ticks within the take, up to 1920 x 1080, at 24, 30 or 60 fps.")
        }
        guard !["mov", "mp4", "m4v", "avi", "webm"].contains(folder.pathExtension.lowercased()) else {
            throw StudioIssue("Movie codecs unavailable. Choose a new directory for PNG or EXR frames.")
        }
        guard !FileManager.default.fileExists(atPath: folder.path) else {
            throw StudioIssue("Choose a new output folder. Existing files are never replaced.")
        }
        var item = RenderJobItem(output: exr ? "frame.####.exr" : "frame.####.png")
        item.scene = doc.file?.path
        item.sequence = sequence
        item.startTick = start
        item.ticks = ticks
        item.width = width
        item.height = height
        item.fps = fps
        item.renderer = .software
        item.resume = false
        self.folder = folder
        plan = try item.plan()
    }

    func run(_ snapshot: Game, progress: (RenderProgress) -> Void = { _ in }) throws -> RenderItemReport {
        let renderer = try FrameRenderer.portable(plan)
        let (world, count) = try RenderSequence.prepare(plan, base: folder, game: snapshot)
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return try RenderSequence.run(plan, game: world, ticks: count, base: folder, renderer: renderer, progress: progress)
    }
}

/// The window polls a single progress value. The render task owns its game
/// fork and touches neither the window nor document history.
final class FilmProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: (message: String, finished: Bool, failed: Bool) = ("Preparing software render", false, false)

    func post(_ message: String, finished: Bool = false, failed: Bool = false) {
        lock.withLock { latest = (message, finished, failed) }
    }

    func read() -> (message: String, finished: Bool, failed: Bool) { lock.withLock { latest } }
}

extension Workspace {
    func startFilm(_ job: FilmJob) throws {
        guard export == nil else { throw StudioIssue("A frame job is already running.") }
        let copy = try doc.game.fork(suspendingGameplay: true)
        let progress = FilmProgress()
        let worker = Task.detached(priority: .utility) {
            do {
                let report = try job.run(copy) { update in
                    progress.post("Software render   \(update.frame + 1) / \(update.frames)")
                }
                progress.post("Saved \(report.written) frames in \(job.folder.path)", finished: true)
            } catch is CancellationError {
                progress.post("Cancelled. Completed frames remain in \(job.folder.path)", finished: true)
            } catch {
                progress.post("Frame export failed. \(error)", finished: true, failed: true)
            }
        }
        export = (worker, progress)
    }

    func pollFilm() {
        guard let result = export?.progress.read(), result.finished else { return }
        status = result.message
        failure = result.failed
        export = nil
    }
}

extension StudioDocument {
    func keyCamera() throws {
        guard let sequence, var shot else { throw StudioIssue("Create or choose a take first.") }
        if let i = shot.cameras.firstIndex(where: { $0.tick == tick }) {
            guard shot.cameras[i].anchor == nil, shot.cameras[i].target == nil else {
                throw StudioIssue("This camera is attached or tracking a target. Choose another tick.")
            }
            shot.cameras[i].position = eye.position
            shot.cameras[i].yaw = eye.yaw
            shot.cameras[i].pitch = eye.pitch
            shot.cameras[i].fovY = eye.fovY
            shot.cameras[i].orthographicHeight = eye.orthographicHeight
        } else {
            shot.cameras.append(CameraKey(tick: tick, position: eye.position, yaw: eye.yaw, pitch: eye.pitch,
                                          fovY: eye.fovY, lens: eye.lens, orthographicHeight: eye.orthographicHeight))
            shot.cameras.sort { $0.tick < $1.tick }
        }
        try edit { try $0.setCutscene(shot, named: sequence) }
    }
}
