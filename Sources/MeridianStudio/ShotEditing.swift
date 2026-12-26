#if os(macOS)
import AppKit
import Meridian

/// The shot list of the open sequence, edited one undo step at a time.
extension Editor {
    var shotList: [Shot] { sequence?.shots ?? [] }

    /// The shot the playhead or the pin holds.
    var activeShot: Shot? {
        guard let sequence else { return nil }
        if let pinned = shots.pinned, let shot = sequence.shot(named: pinned) { return shot }
        return sequence.shotIndex(at: sequenceTick).map { sequence.shots![$0] }
    }

    /// Replace the open sequence's shots. Edits that cut the sequence by shot
    /// name follow a rename, so they are set aside and restored around the change.
    func updateShots(_ label: String?, renaming: (old: String, new: String)? = nil, _ change: (Cutscene) throws -> Cutscene) {
        guard let original = sequence, !playing else { return }
        let next: Cutscene
        do { next = try change(original) } catch { report(error); return }
        guard next != original else { return }
        let name = sequenceName
        edit(label) { game in
            var held: [(String, Edit)] = []
            if let renaming {
                for (key, cut) in game.edits.sorted(by: { $0.key < $1.key }) where cut.pictureClips.contains(where: { $0.sequence == name && $0.shot == renaming.old }) {
                    var renamed = cut
                    for i in renamed.clips.indices where renamed.clips[i].sequence == name && renamed.clips[i].shot == renaming.old {
                        renamed.clips[i].shot = renaming.new
                    }
                    for (i, lane) in (cut.videoTracks ?? []).enumerated()
                        where lane.clip.sequence == name && lane.clip.shot == renaming.old {
                        renamed.videoTracks?[i].clip.shot = renaming.new
                    }
                    held.append((key, renamed))
                    try game.setEdit(nil, named: key)
                }
            }
            do { try game.setCutscene(next, named: name) } catch let error as TrackError { throw StudioError.message(error.message) }
            for (key, cut) in held { try game.setEdit(cut, named: key) }
        }
    }

    func addShot() {
        updateShots("Add shot") { try ShotOperations.adding(at: sequenceTick, camera: cameraEntity?.id ?? shots.camera, to: $0).0 }
        shots.showingShots = true
    }

    func splitShot() {
        updateShots("Split shot") { try ShotOperations.splitting(at: Int(timeline.rate.snap(Double(sequenceTick))), in: $0).0 }
    }

    func renameShot(_ name: String, to proposed: String) {
        let new = proposed.trimmingCharacters(in: .whitespaces)
        guard new != name else { return }
        updateShots("Rename shot \(name)", renaming: (name, new)) { try ShotOperations.renaming(name, to: new, in: $0) }
        if sequence?.shot(named: new) != nil, shots.pinned == name { shots.pinned = new }
    }

    func moveShot(_ name: String, by offset: Int) {
        updateShots("Reorder \(name)") { try ShotOperations.moving(name, by: offset, in: $0) }
    }

    func deleteShot(_ name: String) {
        updateShots("Delete \(name)") { ShotOperations.removing(name, from: $0) }
        if shots.pinned == name, sequence?.shot(named: name) == nil { shots.pinned = nil }
    }

    /// Change one shot's fields: camera, look overrides and visibility.
    func updateShot(_ name: String, label: String, _ change: @escaping (inout Shot) -> Void) {
        updateShots(label) { sequence in
            var next = sequence
            guard let i = next.shots?.firstIndex(where: { $0.name == name }) else { throw StudioError.message("No shot \(name).") }
            change(&next.shots![i])
            return next
        }
    }

    /// Set a shot's start and end directly, as typed.
    func retimeShot(_ name: String, start: Int, end: Int) {
        updateShot(name, label: "Retime \(name)") { $0.start = start; $0.end = end }
    }

    /// Drag a shot edge: the gesture records one step when it ends.
    func dragShotEdge(_ edge: ShotOperations.Edge, to tick: Int) {
        if pending == nil { beginGesture() }
        let minimum = max(1, Int(timeline.rate.ticksPerFrame.rounded()))
        updateShots(nil) { ShotOperations.moving(edge, to: tick, in: $0, minimum: minimum) }
    }

    func endShotDrag() { finishGesture(label: "Retime shot") }

    /// Go to a shot: the playhead moves to its start, and with the look-through on, the view follows.
    func activateShot(_ name: String) {
        guard let shot = sequence?.shot(named: name) else { return }
        if shots.pinned != nil && shots.pinned != name { shots.pinned = name }
        setPlayhead(shot.start)
    }

    /// Work on one shot alone: its camera and look hold for every tick.
    func pin(_ name: String?) {
        shots.pinned = shots.pinned == name ? nil : name
        if let pinned = shots.pinned, let shot = sequence?.shot(named: pinned), !shot.range.contains(sequenceTick) { setPlayhead(shot.start) }
        invalidate()
    }
}
#endif
