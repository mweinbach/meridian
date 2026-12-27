#if os(macOS)
import AppKit
import Meridian
import UniformTypeIdentifiers

/// `Game.edits` edited from the edit panel: one undo step per change, and one
/// per drag. Drags apply each change to the edit as it was when the drag began.
extension Editor {
    var editOperations: EditOperations { EditOperations(sequences: game.cutscenes, videos: game.videos, edits: game.edits) }
    var openEdit: Edit? { shots.edit.flatMap { game.edits[$0] } }

    func openEditNamed(_ name: String?) {
        stopEditPlayback()
        shots.edit = name
        shots.clip = nil
        shots.editTick = 0
        shots.showingEdit = true
    }

    /// A new edit: the open sequence's shots in order, or the whole sequence.
    func newEdit() {
        guard let sequence else { message = "Open a sequence to cut an edit from."; return }
        var n = game.edits.count + 1
        while game.edits["Edit \(n)"] != nil { n += 1 }
        let name = "Edit \(n)", sequenceName = sequenceName
        let cut = sequence.shots?.isEmpty == false ? Edit.shots(of: sequenceName, in: sequence)
            : Edit(clips: [EditClip(sequence: sequenceName, start: 0, end: sequence.duration)])
        var fresh = cut
        fresh.pictureRate = timeline.rate.pictureRate
        edit("New edit \(name)") { try $0.setEdit(fresh, named: name) }
        if game.edits[name] != nil { openEditNamed(name) }
    }

    func renameEdit(_ old: String, to proposed: String) {
        let new = proposed.trimmingCharacters(in: .whitespaces)
        guard new != old, game.edits[old] != nil else { return }
        guard !new.isEmpty, game.edits[new] == nil else { message = "Choose an unused, nonblank edit name."; return }
        edit("Rename edit \(old)") { game in
            try game.renameEdit(old, to: new)
        }
        if game.edits[new] != nil { shots.edit = new }
    }

    func deleteEdit() {
        guard let name = shots.edit else { return }
        stopEditPlayback()
        edit("Delete edit \(name)") { try $0.setEdit(nil, named: name) }
        if game.edits[name] == nil { shots.edit = game.edits.keys.sorted().first; shots.clip = nil }
    }

    /// Replace the open edit; nil removes it.
    func updateEdit(_ label: String?, _ change: (Edit) throws -> Edit?) {
        guard let name = shots.edit, let current = game.edits[name], !playing else { return }
        let next: Edit?
        do { next = try change(current) } catch { report(error); return }
        guard next != current else { return }
        shotCache.preview = nil
        edit(label) { game in
            do { try game.setEdit(next, named: name) } catch let error as TrackError { throw StudioError.message(error.message) }
        }
        if game.edits[name] == nil { shots.edit = nil; shots.clip = nil }
        if let count = game.edits[name]?.clips.count, let clip = shots.clip, clip >= count { shots.clip = count - 1 }
    }

    /// A clip of a shot, or of a whole sequence without shots.
    func clip(for reference: ShotReference) -> EditClip? {
        guard let sequence = game.cutscenes[reference.sequence] else { return nil }
        if sequence.shot(named: reference.shot) != nil { return EditClip(sequence: reference.sequence, shot: reference.shot) }
        return EditClip(sequence: reference.sequence, start: 0, end: sequence.duration)
    }

    /// Add a shot to the open edit, after the picked clip or at `index`; with no edit open, start one.
    func appendClip(_ reference: ShotReference, at index: Int? = nil) {
        guard let clip = clip(for: reference) else { return }
        appendPicture(clip, at: index)
    }

    func appendPicture(_ clip: EditClip, at index: Int? = nil) {
        shots.showingEdit = true
        guard shots.edit != nil, openEdit != nil else {
            var n = game.edits.count + 1
            while game.edits["Edit \(n)"] != nil { n += 1 }
            let name = "Edit \(n)"
            var fresh = Edit(clips: [clip])
            fresh.pictureRate = timeline.rate.pictureRate
            edit("New edit \(name)") { try $0.setEdit(fresh, named: name) }
            if game.edits[name] != nil { openEditNamed(name) }
            return
        }
        let count = openEdit?.clips.count ?? 0
        let at = max(0, min(count, index ?? shots.clip.map { $0 + 1 } ?? count))
        updateEdit("Add \(clip.label) to edit") { try editOperations.inserting(clip, into: $0, at: at) }
        if openEdit?.clips.count == count + 1 { shots.clip = at }
    }

    func removeClip(_ index: Int) {
        updateEdit("Remove clip") { try editOperations.removing(index, from: $0) }
    }

    func moveClip(_ index: Int, to target: Int) {
        let slot = target > index ? target - 1 : target
        guard slot != index else { return }
        updateEdit("Reorder clips") { try editOperations.moving(index, to: slot, in: $0) }
        shots.clip = slot
    }

    func setTransition(_ kind: EditTransition, ticks: Int, on index: Int) {
        updateEdit("\(kind.rawValue) on clip \(index + 1)") { try editOperations.setting(kind, ticks: ticks, on: index, in: $0) }
    }

    /// One step of a drag, computed from the edit as it was at the drag's start.
    func dragEdit(from start: Edit, _ change: (Edit) throws -> Edit) {
        if pending == nil { beginGesture() }
        guard let name = shots.edit, let next = try? change(start), next != game.edits[name] else { return }
        shotCache.preview = nil
        edit(nil) { try $0.setEdit(next, named: name) }
    }

    func endEditDrag(_ label: String) { finishGesture(label: label) }

    func setEditFPS(_ fps: Int) { setEditRate(PictureRate(fps)) }
    func setEditRate(_ rate: PictureRate) {
        updateEdit("Edit rate \(rate)") { var e = $0; e.pictureRate = rate; return e }
    }
    func setEditHandles(_ ticks: Int) { updateEdit("Edit handles") { var e = $0; e.handles = ticks <= 0 ? nil : ticks; return e } }

    func setClipSpeed(_ speed: Double, on index: Int) {
        let clamped = min(EditClip.speedRange.upperBound, max(EditClip.speedRange.lowerBound, speed))
        let normalized: Double? = abs(clamped - 1.0) < 1e-4 ? nil : clamped
        updateEdit("Clip speed") { edit in
            guard edit.clips.indices.contains(index) else { return edit }
            var next = edit
            next.clips[index].speed = normalized
            next.clips[index].speedCurve = nil
            return next
        }
    }

    func setClipSpeedCurve(_ curve: Curve?, on index: Int, label: String = "Clip speed ramp") {
        updateEdit(label) { edit in
            guard edit.clips.indices.contains(index) else { return edit }
            var next = edit
            if let curve {
                next.clips[index].speed = nil
                next.clips[index].speedCurve = curve
            } else {
                next.clips[index].speedCurve = nil
            }
            return next
        }
    }

    func toggleClipSpeedCurve(on index: Int) {
        guard let current = openEdit, current.clips.indices.contains(index) else { return }
        if current.clips[index].speedCurve != nil {
            let avg = openEditTimeline?.spans[safe: index]?.speedRamp?.averageSpeed ?? 1.0
            setClipSpeed(avg, on: index)
        } else {
            let speed = current.clips[index].effectiveSpeed
            let length = Double(max(1, openEditTimeline?.spans[safe: index]?.length ?? 60))
            let curve = Curve(keys: [
                CurveKey(tick: 0, value: speed, interpolation: .linear),
                CurveKey(tick: length, value: speed, interpolation: .linear)
            ])
            setClipSpeedCurve(curve, on: index, label: "Enable speed ramp")
        }
    }

    func addClipSpeedKey(on index: Int, tick: Double, value: Double) {
        updateEdit("Add speed key") { edit in
            guard edit.clips.indices.contains(index), var curve = edit.clips[index].speedCurve else { return edit }
            let clamped = min(EditClip.speedRange.upperBound, max(EditClip.speedRange.lowerBound, value))
            let t = max(0, tick)
            guard !curve.keys.contains(where: { abs($0.tick - t) < 0.05 }) else { return edit }
            curve.keys.append(CurveKey(tick: t, value: clamped, interpolation: .linear))
            curve.keys.sort { $0.tick < $1.tick }
            var next = edit
            next.clips[index].speedCurve = curve
            return next
        }
    }

    func moveClipSpeedKey(on index: Int, key keyIndex: Int, tick: Double, value: Double, from startCurve: Curve, startEdit: Edit) {
        dragEdit(from: startEdit) { edit in
            guard edit.clips.indices.contains(index), startCurve.keys.indices.contains(keyIndex) else { return edit }
            var curve = startCurve
            let lo = keyIndex > 0 ? curve.keys[keyIndex - 1].tick + 0.05 : 0
            let hi = keyIndex + 1 < curve.keys.count ? curve.keys[keyIndex + 1].tick - 0.05 : max(lo, tick)
            curve.keys[keyIndex].tick = min(hi, max(lo, tick))
            curve.keys[keyIndex].value = min(EditClip.speedRange.upperBound, max(EditClip.speedRange.lowerBound, value))
            var next = edit
            next.clips[index].speedCurve = curve
            return next
        }
    }

    func removeClipSpeedKey(on index: Int, key keyIndex: Int) {
        updateEdit("Remove speed key") { edit in
            guard edit.clips.indices.contains(index), var curve = edit.clips[index].speedCurve,
                  curve.keys.count > 1, curve.keys.indices.contains(keyIndex) else { return edit }
            curve.keys.remove(at: keyIndex)
            var next = edit
            next.clips[index].speedCurve = curve
            return next
        }
    }

    func setClipSpeedKeyInterpolation(on index: Int, key keyIndex: Int, _ interpolation: CurveInterpolation) {
        updateEdit("Speed key interpolation") { edit in
            guard edit.clips.indices.contains(index), var curve = edit.clips[index].speedCurve,
                  curve.keys.indices.contains(keyIndex) else { return edit }
            curve.keys[keyIndex].interpolation = interpolation
            if interpolation != .linear { curve.keys[keyIndex].easing = nil }
            var next = edit
            next.clips[index].speedCurve = curve
            return next
        }
    }

    func setOverlayTrack(_ track: Int, on index: Int) {
        let clamped = min(EditOverlay.trackRange.upperBound, max(EditOverlay.trackRange.lowerBound, track))
        updateOverlay(index, label: "Overlay track") { $0.track = clamped == 0 ? nil : clamped }
    }

    func setClipGrade(_ grade: CompositeStack?, on index: Int, label: String = "Clip grade") {
        updateEdit(label) { edit in
            guard edit.clips.indices.contains(index) else { return edit }
            var next = edit
            next.clips[index].grade = grade
            return next
        }
    }

    func copySceneGradeToClip(_ index: Int) {
        guard let sceneGrade = game.environment.grade else {
            message = "The scene has no grade to copy."
            return
        }
        setClipGrade(sceneGrade, on: index, label: "Copy scene grade to clip")
    }

    func toggleClipGradeEnabled(on index: Int) {
        updateEdit("Toggle clip grade") { edit in
            guard edit.clips.indices.contains(index), var grade = edit.clips[index].grade else { return edit }
            grade.enabled = grade.isEnabled ? false : nil
            var next = edit
            next.clips[index].grade = grade
            return next
        }
    }

    func setEditGrade(_ grade: CompositeStack?, label: String = "Edit grade") {
        updateEdit(label) { edit in
            var next = edit
            next.grade = grade
            return next
        }
    }

    func copySceneGradeToEdit() {
        guard let sceneGrade = game.environment.grade else {
            message = "The scene has no grade to copy."
            return
        }
        setEditGrade(sceneGrade, label: "Copy scene grade to edit")
    }

    func toggleEditGradeEnabled() {
        updateEdit("Toggle edit grade") { edit in
            guard var grade = edit.grade else { return edit }
            grade.enabled = grade.isEnabled ? false : nil
            var next = edit
            next.grade = grade
            return next
        }
    }

    func addOverlay(_ kind: EditOverlayKind) {
        let start = max(0, shots.editTick)
        let total = openEditTimeline?.duration ?? 120
        let duration = max(1, min(120, max(30, total - start)))
        let overlay: EditOverlay
        switch kind {
        case .text:
            var item = EditOverlay(kind: .text, start: start, duration: duration, text: "Title")
            item.fadeIn = min(12, duration / 2)
            item.fadeOut = min(12, duration - (item.fadeIn ?? 0))
            item.fontSize = 48
            item.position = [0.5, 0.85]
            item.anchor = .center
            item.color = V3(1, 1, 1)
            item.background = V3(0.04, 0.06, 0.1)
            item.backgroundOpacity = 0.65
            item.padding = 14
            overlay = item
        case .image:
            guard let key = game.textureNames.first else {
                message = "No texture assets are registered for an image overlay."
                return
            }
            var item = EditOverlay(kind: .image, start: start, duration: duration, texture: key)
            item.position = [0.92, 0.08]
            item.anchor = .topRight
            item.scale = 0.18
            overlay = item
        }
        updateEdit("Add \(kind.rawValue) overlay") { edit in
            var next = edit
            var list = next.overlays ?? []
            list.append(overlay)
            next.overlays = list
            return next
        }
    }

    func updateOverlay(_ index: Int, label: String = "Edit overlay", _ change: (inout EditOverlay) -> Void) {
        updateEdit(label) { edit in
            guard var list = edit.overlays, list.indices.contains(index) else { return edit }
            change(&list[index])
            var next = edit
            next.overlays = list
            return next
        }
    }

    func removeOverlay(_ index: Int) {
        updateEdit("Remove overlay") { edit in
            guard var list = edit.overlays, list.indices.contains(index) else { return edit }
            list.remove(at: index)
            var next = edit
            next.overlays = list.isEmpty ? nil : list
            return next
        }
    }

    func addAudioTrack(audio: String? = nil) {
        guard let key = audio ?? game.soundNames.first else {
            message = "No audio assets are registered for an audio track."
            return
        }
        let start = max(0, shots.editTick)
        let clip = EditAudioClip(audio: key, start: start, gain: 1.0)
        updateEdit("Add audio track") { edit in
            var next = edit
            var list = next.audioTracks ?? []
            list.append(clip)
            next.audioTracks = list
            return next
        }
    }

    func updateAudioTrack(_ index: Int, label: String = "Edit audio track", _ change: (inout EditAudioClip) -> Void) {
        updateEdit(label) { edit in
            guard var list = edit.audioTracks, list.indices.contains(index) else { return edit }
            change(&list[index])
            var next = edit
            next.audioTracks = list
            return next
        }
    }

    func removeAudioTrack(_ index: Int) {
        updateEdit("Remove audio track") { edit in
            guard var list = edit.audioTracks, list.indices.contains(index) else { return edit }
            list.remove(at: index)
            var next = edit
            next.audioTracks = list.isEmpty ? nil : list
            return next
        }
    }

    func toggleAudioGainCurve(on index: Int, duration: Double) {
        guard let track = openEdit?.audioTracks?[safe: index] else { return }
        if track.gainCurve != nil {
            updateAudioTrack(index, label: "Clear gain curve") { $0.gainCurve = nil }
        } else {
            let endTick = max(1, duration)
            let curve = Curve(keys: [
                CurveKey(tick: 0, value: 1.0, interpolation: .linear),
                CurveKey(tick: endTick, value: 1.0, interpolation: .linear)
            ])
            updateAudioTrack(index, label: "Enable gain curve") { $0.gainCurve = curve }
        }
    }

    func addAudioGainKey(on index: Int, tick: Double, value: Double) {
        updateAudioTrack(index, label: "Add gain key") { track in
            guard var curve = track.gainCurve else { return }
            let clamped = min(Double(EditAudioClip.gainRange.upperBound), max(0, value))
            let t = max(0, tick)
            guard !curve.keys.contains(where: { abs($0.tick - t) < 0.05 }) else { return }
            curve.keys.append(CurveKey(tick: t, value: clamped, interpolation: .linear))
            curve.keys.sort { $0.tick < $1.tick }
            track.gainCurve = curve
        }
    }

    func moveAudioGainKey(on index: Int, key keyIndex: Int, tick: Double, value: Double, from startCurve: Curve, startEdit: Edit) {
        dragEdit(from: startEdit) { edit in
            guard var list = edit.audioTracks, list.indices.contains(index),
                  startCurve.keys.indices.contains(keyIndex) else { return edit }
            var curve = startCurve
            let lo = keyIndex > 0 ? curve.keys[keyIndex - 1].tick + 0.05 : 0
            let hi = keyIndex + 1 < curve.keys.count ? curve.keys[keyIndex + 1].tick - 0.05 : max(lo, tick)
            curve.keys[keyIndex].tick = min(hi, max(lo, tick))
            curve.keys[keyIndex].value = min(Double(EditAudioClip.gainRange.upperBound), max(0, value))
            list[index].gainCurve = curve
            var next = edit
            next.audioTracks = list
            return next
        }
    }

    func removeAudioGainKey(on index: Int, key keyIndex: Int) {
        updateAudioTrack(index, label: "Remove gain key") { track in
            guard var curve = track.gainCurve, curve.keys.count > 1, curve.keys.indices.contains(keyIndex) else { return }
            curve.keys.remove(at: keyIndex)
            track.gainCurve = curve
        }
    }

    func setAudioGainKeyInterpolation(on index: Int, key keyIndex: Int, _ interpolation: CurveInterpolation) {
        updateAudioTrack(index, label: "Gain key interpolation") { track in
            guard var curve = track.gainCurve, curve.keys.indices.contains(keyIndex) else { return }
            curve.keys[keyIndex].interpolation = interpolation
            if interpolation != .linear { curve.keys[keyIndex].easing = nil }
            track.gainCurve = curve
        }
    }

    /// Keep the original cut open until the conform and its asset checks pass.
    func importOpenTimelineIO() {
        let panel = NSOpenPanel()
        panel.title = "Import OpenTimelineIO"
        panel.allowedContentTypes = [UTType(filenameExtension: "otio") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try importOTIO(Data(contentsOf: url)) }
        catch { report(error) }
    }

    func importOTIO(_ data: Data) throws {
        let result = try EditImport.otio(data, game: game, assetRoot: root)
        let title = result.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = String((title.isEmpty ? "Imported Edit" : title).prefix(150))
        var name = base, suffix = 2
        while game.edits[name] != nil { name = "\(base) \(suffix)"; suffix += 1 }
        edit("Import edit \(name)") { try $0.setEdit(result.edit, named: name) }
        guard game.edits[name] != nil else { return }
        openEditNamed(name)
        if !result.warnings.isEmpty { message = result.warnings.joined(separator: "\n") }
    }

    /// Write the open edit as a CMX 3600 EDL or an OpenTimelineIO file.
    func exportEdit(otio: Bool, reference: Bool = false) {
        guard let name = shots.edit, let cut = openEdit else { return }
        var format: EditExchangeFormat = otio ? .otio : .edl
        if reference {
            let choose = NSOpenPanel()
            choose.title = "Choose a Full-Length Render at Source Timecode Zero"
            choose.allowedContentTypes = [.movie]
            guard choose.runModal() == .OK, let movie = choose.url else { return }
            format = .referenceEDL(movie)
        }
        let panel = NSSavePanel()
        panel.title = otio ? "Export OpenTimelineIO" : "Export EDL"
        panel.allowedContentTypes = [UTType(filenameExtension: otio ? "otio" : "edl") ?? .data]
        panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-") + (otio ? ".otio" : ".edl")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let conform = EditConform(title: name, edit: cut)
            let file = try EditExport.exchange(cut, game: game, assetRoot: root, conform: conform, format: format)
            try file.data.write(to: url, options: .atomic)
            if !file.warnings.isEmpty { message = file.warnings.joined(separator: "\n") }
        } catch { report(error) }
    }
}
#endif
