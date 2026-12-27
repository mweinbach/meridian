#if os(macOS)
import Foundation
import Meridian

extension Editor {
    var sequence: Cutscene? { game.cutscenes[sequenceName] }
    var soundKeys: [String] { game.meridianAssets.compactMap { $0.value.kind == "audio" ? $0.key : nil }.sorted() }

    func syncSequenceSelection() {
        if sequence == nil { sequenceName = game.cutscenes.keys.sorted().first ?? "" }
        sequenceTick = min(sequenceTick, sequence?.duration ?? 0)
    }

    func toggleDirector() {
        focusViewport()
        finishGesture()
        syncSequenceSelection()
        showingDirector.toggle()
        if showingDirector { showingMission = false; showingTimeline = true; timeline.loop = nil }
        if tool == .sculpt { tool = .move }
    }

    func newSequence(_ proposed: String) {
        let name = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 160 else { message = "Choose a name up to 160 characters long."; return }
        guard game.cutscenes[name] == nil else { message = "That sequence name is already in use."; return }
        let key = cameraKey(at: 0)
        edit { game in
            try game.setCutscene(Cutscene(duration: 360, cameras: [key]), named: name)
            sequenceName = name
            sequenceTick = 0
        }
    }

    func removeSequence() {
        guard sequence != nil else { return }
        if game.mission?.steps.contains(where: { $0.cutscene == sequenceName }) == true {
            message = "Choose a different sequence on the mission step before deleting this one."
            return
        }
        edit { game in
            try game.setCutscene(nil, named: sequenceName)
            if opening?.name == sequenceName { opening = nil }
            syncSequenceSelection()
        }
    }

    func setOpening(_ enabled: Bool) {
        guard sequence != nil else { return }
        edit { _ in opening = enabled ? CutscenePlayback(name: sequenceName) : nil }
    }

    func updateSequence(_ change: (inout Cutscene) -> Void) {
        guard var shot = sequence, !playing else { return }
        change(&shot)
        guard shot != sequence else { return }
        let editingReach = shot.reaches != sequence?.reaches
        edit { game in
            do { try game.setCutscene(shot, named: sequenceName) }
            catch SceneError.invalidSnapshot(let reason) {
                throw StudioError.message(reason ?? "Keep keys in order and captions within the sequence without overlapping.")
            } catch SceneError.invalidEntity(let id, let reason) {
                if let reason { throw StudioError.message("“\(id)”: \(reason).") }
                if editingReach {
                    throw StudioError.message("Choose three connected joints in order and keep reach weights between 0% and 100%.")
                }
                throw StudioError.message("Check “\(id)” and its children. Only visual actors without colliders can be staged.")
            }
            if let initial = opening, initial.name == sequenceName, initial.tick >= shot.duration {
                opening = CutscenePlayback(name: initial.name)
            }
            syncSequenceSelection()
        }
    }

    func updateReach(_ index: Int, on id: String, _ change: (inout ReachTrack) -> Void) {
        guard var tracks = sequence?.reaches?[id], tracks.indices.contains(index) else { return }
        change(&tracks[index])
        updateSequence { $0.reaches?[id] = tracks }
    }

    /// Keep an unfinished joint chain out of the shot. A new reach starts at
    /// the posed tip and blends in from zero when recorded after tick zero.
    func bindReach(on id: String, index: Int?, root: String, joint: String, end: String) -> Bool {
        if let index {
            updateReach(index, on: id) {
                $0.root = root
                $0.joint = joint
                $0.end = end
            }
        } else {
            guard let point = game.jointPosition(end, on: id) else { return false }
            var keys = [ReachKey(tick: sequenceTick, weight: 1)]
            if sequenceTick > 0 { keys.insert(ReachKey(tick: 0, weight: 0), at: 0) }
            let track = ReachTrack(root: root, joint: joint, end: end, target: point, keys: keys)
            let count = sequence?.reaches?[id]?.count ?? 0
            updateSequence { shot in
                var bank = shot.reaches ?? [:]
                bank[id, default: []].append(track)
                shot.reaches = bank
            }
            return sequence?.reaches?[id]?.count == count + 1
        }
        guard let tracks = sequence?.reaches?[id], let index, tracks.indices.contains(index) else { return false }
        let track = tracks[index]
        return track.root == root && track.joint == joint && track.end == end
    }

    func removeReach(_ index: Int, on id: String) {
        guard var tracks = sequence?.reaches?[id], tracks.indices.contains(index) else { return }
        tracks.remove(at: index)
        updateSequence { shot in
            shot.reaches?[id] = tracks.isEmpty ? nil : tracks
            if shot.reaches?.isEmpty == true { shot.reaches = nil }
        }
    }

    func keyReach(_ index: Int, on id: String, weight: Float?) {
        let tick = sequenceTick
        updateReach(index, on: id) { track in
            let i = track.keys.firstIndex { $0.tick >= tick } ?? track.keys.count
            if track.keys.indices.contains(i), track.keys[i].tick == tick {
                if let weight { track.keys[i].weight = weight }
                else if tick > 0 { track.keys.remove(at: i) }
            } else if let weight {
                track.keys.insert(ReachKey(tick: tick, weight: weight), at: i)
            }
        }
    }

    private func cameraKey(at tick: Int) -> CameraKey {
        let c = game.camera
        return CameraKey(tick: tick, position: c.position, yaw: c.yaw, pitch: c.pitch,
                         fovY: c.fovY, roll: c.roll, interpolation: .smooth, lens: c.lens,
                         orthographicHeight: c.orthographicHeight, pinholeSensorHeightMM: c.pinholeSensorHeightMM)
    }

    func captureCamera() {
        let key = cameraKey(at: sequenceTick)
        updateSequence { shot in
            if let i = shot.cameras.firstIndex(where: { $0.tick == key.tick }) {
                var replacement = key
                replacement.interpolation = shot.cameras[i].interpolation
                shot.cameras[i] = replacement
            } else {
                let i = shot.cameras.firstIndex { $0.tick > key.tick } ?? shot.cameras.count
                shot.cameras.insert(key, at: i)
            }
        }
    }

    func captureActor() {
        guard let item = entity else { return }
        let pose = ActorKey(tick: sequenceTick, position: item.position, yaw: item.yaw, pitch: item.pitch, roll: item.roll,
                            hidden: item.hidden, interpolation: .smooth)
        updateSequence { shot in
            var tracks = shot.actors ?? [:], keys = tracks[item.id] ?? []
            if keys.isEmpty && pose.tick > 0 {
                var start = pose
                start.tick = 0
                keys.append(start)
            }
            keys.removeAll { $0.tick == pose.tick }
            keys.append(pose)
            tracks[item.id] = keys.sorted { $0.tick < $1.tick }
            shot.actors = tracks
        }
    }

    func addCue(caption: String, sound: String?, duration: Int, source: String?) {
        guard let shot = sequence else { return }
        let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let cue = CutsceneCue(tick: sequenceTick, duration: min(duration, shot.duration - sequenceTick),
                              caption: text.isEmpty ? nil : text, sound: sound, source: sound == nil ? nil : source)
        updateSequence { shot in
            var cues = shot.cues ?? []
            cues.insert(cue, at: cues.firstIndex { $0.tick > cue.tick } ?? cues.count)
            shot.cues = cues
        }
    }

}
#endif
