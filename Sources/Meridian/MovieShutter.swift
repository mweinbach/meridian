import Foundation

/// A shutter opens at the exact output timestamp. Every real 60 Hz pose
/// represents its nearest half-tick on either side. There are no synthetic
/// poses between physics, animation or cloth updates.
package struct MovieShutter {
    let ticks, fps: Int
    let degrees: Double
    // Edits and shot renders may end on a projected frame boundary (e.g.
    // one 24 fps frame ends at tick 3). Gameplay captures retain their
    // original coverage of every simulation tick.
    var frameAligned = false
    var frames: Int {
        if frameAligned, let count = EditFrameGrid(fps).boundary(ticks) { return count }
        return (ticks * fps + 59) / 60
    }

    struct Unsupported: LocalizedError, CustomStringConvertible {
        let fps: Int
        var description: String {
            let angles = fps == 60 ? "360°" : "\(6 * fps)° through 360°"
            return "At \(fps) fps use a shutter of 0° for a sharp frame or \(angles) to cover at least one 60 Hz tick."
        }
        var errorDescription: String? { description }
    }

    /// Nonzero exposures must span at least one 60 Hz simulation tick.
    package static func angles(fps: Int) -> ClosedRange<Double> {
        Double(fps * 6)...360
    }

    package static func validate(_ degrees: Double, fps: Int) throws {
        guard degrees == 0 || angles(fps: fps).contains(degrees) else { throw Unsupported(fps: fps) }
    }

    struct Window {
        let first, last: Int
        let open, close: Double

        func weight(at tick: Int) -> Float {
            if open == close { return 1 } // Legacy point sample.
            let start = max(open, Double(tick) - 0.5)
            let end = tick == last ? close : Double(tick) + 0.5
            return Float(end - start)
        }
    }

    subscript(frame: Int) -> Window {
        if degrees == 0 {
            let tick = frameAligned ? EditFrameGrid(fps).tick(frame) : frame * 60 / fps
            return Window(first: tick, last: tick, open: 0, close: 0)
        }
        // Compute both endpoints from the frame number so 24/25 fps cadence
        // never drifts. The final available pose holds to the clip boundary.
        let open = Double(frame * 60) / Double(fps)
        let close = min(Double(ticks), (Double(frame * 360) + degrees) / Double(fps * 6))
        let first = min(ticks - 1, Int(open.rounded()))
        let last = min(ticks - 1, Int((close - 0.5).rounded(.up)))
        return Window(first: first, last: last, open: open, close: close)
    }
}

/// Online weighted mean of scene-linear radiance. A shortened exposure at
/// a cut stays correctly normalized without holding an array of frames.
struct MovieExposure {
    private var pixels = [V3]()
    private var width = 0, height = 0
    private var total: Float = 0
    private(set) var samples = 0

    mutating func add(_ frame: HDRFrame, weight: Float) {
        total += weight
        samples += 1
        if samples == 1 {
            width = frame.width
            height = frame.height
            pixels = frame.pixels
            return
        }
        let fraction = weight / total
        for i in pixels.indices { pixels[i] += (frame.pixels[i] - pixels[i]) * fraction }
    }

    var image: HDRFrame { HDRFrame(width: width, height: height, pixels: pixels) }
}

/// Timeline keys identify cuts while preserving legitimate fast pans.
struct MoviePose {
    let tick: Int
    let playback: CutscenePlayback?
    let mode: ViewMode
    let respawning: Bool

    init(_ game: Game) {
        tick = game.tick
        playback = game.playback
        mode = game.viewMode
        if playback == nil, game.mission != nil, let replay = game.replay,
           let key = replay.track.key(at: replay.tick), key.tick == replay.tick {
            respawning = key.action == .respawn || key.action == .restart
        } else { respawning = false }
    }

    func continues(into game: Game) -> Bool {
        guard !respawning, game.tick == tick + 1, mode == game.viewMode else { return false }
        guard let playback else { return game.playback == nil }
        guard let next = game.playback, next.name == playback.name, next.tick == playback.tick + 1,
              next.shot == playback.shot, let shot = game.activeCutscene else { return false }
        // A shot boundary is a cut unless one shot is held across it.
        if playback.shot == nil, shot.shotIndex(at: next.tick) != shot.shotIndex(at: playback.tick) { return false }
        func cut<Key: TimelineKey>(_ keys: [Key]) -> Bool {
            keys.segment(at: next.tick).0.tick == next.tick && keys.segment(at: playback.tick).0.interpolation == .cut
        }
        return !cut(shot.cameras) && shot.actors?.values.contains(where: cut) != true &&
            shot.sky.map(cut) != true && shot.reaches?.values.contains { $0.contains { cut($0.keys) } } != true
    }
}
