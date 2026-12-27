#if os(macOS)
import AppKit
import Meridian

/// Camera moves baked through the core, their path preview, and the shot report.
extension Editor {
    /// The move's tick range: the draft's, else the pinned or active shot's, else the whole sequence.
    var moveRange: Range<Int>? {
        guard let sequence else { return nil }
        if let from = shots.move.from, let to = shots.move.to {
            let start = max(0, from), end = min(to, sequence.duration)
            return start < end ? start..<end : nil
        }
        let shot = shots.pinned.flatMap { sequence.shot(named: $0) } ?? sequence.shotIndex(at: sequenceTick).map { sequence.shots![$0] }
        return shot?.range ?? 0..<sequence.duration
    }

    /// The camera a move drives: the selected camera, else the shot's, else the sequence camera (nil).
    var moveCamera: String? { cameraEntity?.id ?? steeredCamera }

    func draftMove() -> CameraMove? {
        guard let range = moveRange, range.count > 1 else { return nil }
        return shots.move.move(from: range.lowerBound, to: range.upperBound - 1, camera: moveCamera)
    }

    /// Bake the drafted move into the open sequence as one undo step.
    func applyMove() {
        let name = sequenceName
        guard sequence != nil, let move = draftMove() else {
            message = "Open a sequence in the timeline to move a camera."
            return
        }
        if let problem = move.problem { message = problem; return }
        var result: CameraMoveResult?
        edit("\(move.kind.rawValue.prefix(1).uppercased() + move.kind.rawValue.dropFirst()) \(move.camera ?? "sequence camera")") { game in
            result = try game.applyCameraMove(move, in: name)
        }
        if let result { message = "Keyed \(result.paths.joined(separator: ", ")) on \(result.camera): \(result.keys) keys." }
        shotCache.path = nil
    }

    /// World positions of the drafted move's camera, applied on a copy and sampled.
    func movePath() -> [D3]? {
        guard shots.previewMove, posing, timeline.loop == nil, let move = draftMove(), move.problem == nil else { return nil }
        let key = "\(token)|\(sequenceName)|\(move)"
        if let cached = shotCache.path, cached.key == key { return cached.points }
        var points: [D3] = []
        if let copy = try? game.fork(), (try? copy.applyCameraMove(move, in: sequenceName)) != nil {
            let samples = 64, span = move.to - move.from
            for i in 0...samples {
                let tick = move.from + span * i / samples
                guard (try? copy.playCutscene(sequenceName, at: tick)) != nil else { break }
                copy.pauseCutscene()
                if let pinned = shots.pinned, (try? copy.pinShot(pinned)) == nil { break }
                if let id = move.camera, copy.currentShot?.camera != id {
                    guard let eye = copy.cameraView(id) else { break }
                    points.append(eye.position)
                } else { points.append(copy.viewCamera.position) }
            }
        }
        shotCache.path = (key, points)
        return points
    }

    struct ShotReport {
        var visible: [ShotVisibility]
        var focus: FocusReport?
    }

    /// What a camera sees at the playhead and how sharp `subject` is.
    func shotReport(_ id: String, subject: String?) -> ShotReport? {
        let source = stagedGame() ?? game
        guard let camera = source.cameraView(id) else { return nil }
        let eye = shots.camera == nil && source.currentShot?.camera == id ? source.viewCamera : camera
        let visible = source.visibleEntities(from: eye, aspect: shots.guides.aspect).filter { $0.id != id }
        let focus = subject.flatMap { try? source.focus(on: $0, from: eye) }
        return ShotReport(visible: Array(visible.prefix(12)), focus: focus)
    }
}
#endif
