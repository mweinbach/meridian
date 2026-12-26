#if os(macOS)
import Foundation
import Meridian

/// Timeline edits. Each operation is one undo step; a drag is one gesture
/// that restores the document it started from on every pointer event.
extension Editor {
    /// The sequence, or the chosen loop presented as a sequence without director keys.
    var timelineDocument: TimelineDocument? {
        if let clip = poseTimelineClip, let mode = poseMode { return game.poseClips[clip]?.document(on: mode.entity) }
        guard let name = timeline.loop else { return sequence?.presentingPoses() }
        if let loop = game.animations[name] { return Cutscene(duration: loop.duration, cameras: [], tracks: loop.tracks) }
        if let draft = timeline.draft, draft.name == name { return Cutscene(duration: draft.duration, cameras: [], tracks: nil) }
        return nil
    }

    func toggleTimeline() {
        finishGesture()
        showingTimeline.toggle()
        if showingTimeline && sequence == nil, let first = game.cutscenes.keys.sorted().first { sequenceName = first; sequenceTick = 0 }
    }

    var timelineName: String { poseTimelineClip ?? timeline.loop ?? sequenceName }
    var playhead: Int { poseTimelineClip != nil ? poseMode?.clipTick ?? 0 : timeline.loop == nil ? sequenceTick : timeline.loopTick }

    /// Move the playhead. A running sequence preview seeks through its simulation.
    func setPlayhead(_ tick: Int, dragging: Bool = false) {
        guard let doc = timelineDocument else { return }
        let t = max(0, min(doc.duration, tick))
        if poseTimelineClip != nil { setClipTick(t); return }
        if timeline.loop != nil { timeline.loopTick = t; return }
        if playing && game.playback != nil && !testingPhysics {
            previewSequence(at: t, paused: resumeAfterSeek.map { !$0 } ?? (game.playback?.paused ?? true), dragging: dragging)
        } else { sequenceTick = t }
    }

    /// Editing ends a sequence preview, restoring the authored scene.
    func stopPreviewForEditing() -> Bool {
        if testingPhysics { return false }
        if playing { togglePlay() }
        return !playing
    }

    /// Store a document without recording; callers sit inside `edit` or a gesture.
    func storeTimeline(_ doc: TimelineDocument) throws {
        if let name = poseTimelineClip, let clip = game.poseClips[name] { try game.setPoseClip(clip.storing(doc), named: name); return }
        if let name = timeline.loop {
            if let tracks = doc.tracks, !tracks.isEmpty {
                try game.setLoop(SceneLoop(duration: doc.duration, tracks: tracks, offset: game.animations[name]?.offset), named: name)
                timeline.draft = nil
            } else {
                // The last track went: keep editing the empty loop as a draft.
                try game.setLoop(nil, named: name)
                timeline.draft = TimelineState.LoopDraft(name: name, duration: doc.duration)
            }
            return
        }
        do { try game.setCutscene(doc.storingPoses(), named: sequenceName) }
        catch SceneError.invalidSnapshot(let reason) {
            throw StudioError.message(reason ?? "Keep keys inside the sequence, the first camera key at the start and captions in order.")
        } catch SceneError.invalidEntity(let id, let reason) {
            throw StudioError.message(reason.map { "“\(id)”: \($0)." }
                ?? "Check “\(id)” and its children. Only visual actors without colliders can be staged.")
        }
    }

    /// Replace the document as one undo step. Returns false if nothing changed or the edit failed.
    @discardableResult func editTimeline(_ label: String, select: Set<KeyRef>? = nil,
                                         _ change: (TimelineDocument) throws -> TimelineDocument) -> Bool {
        guard stopPreviewForEditing(), let doc = timelineDocument else { return false }
        let next: TimelineDocument
        do { next = try change(doc) } catch { report(error); return false }
        guard next != doc else { return false }
        let before = history.undo.count
        edit(label) { _ in try storeTimeline(next) }
        guard history.undo.count != before || pending != nil else { return false }
        if let select { timeline.selection = select }
        pruneSelection()
        return true
    }

    func pruneSelection() {
        guard let doc = timelineDocument else { timeline.selection = []; return }
        let lanes = Set(doc.lanes)
        timeline.selection = timeline.selection.filter { lanes.contains($0.lane) && doc.ticks(in: $0.lane).contains($0.tick) }
    }

    /// Selected keys that may change: not on a locked or read-only track.
    var editableSelection: Set<KeyRef> {
        timeline.selection.filter { !$0.lane.readOnly && !timeline.locked.contains($0.lane.trackID) }
    }

    // MARK: Drags

    func beginTimelineDrag() {
        guard timelineOrigin == nil, stopPreviewForEditing(), let doc = timelineDocument else { return }
        beginGesture()
        guard pending != nil else { return }
        timelineOrigin = (doc, timeline.selection)
    }

    /// Recompute the document from the drag's origin. A step that would be
    /// invalid is skipped, so the last valid state stays on screen.
    func dragTimeline(_ apply: (TimelineDocument, Set<KeyRef>) throws -> (TimelineDocument, Set<KeyRef>)) {
        guard pending != nil, let origin = timelineOrigin,
              let (doc, selection) = try? apply(origin.doc, origin.selection),
              doc.withinDuration else { return }
        do { try storeTimeline(doc) } catch { return }
        timeline.selection = selection
        objectWillChange.send()
        invalidate()
    }

    func endTimelineDrag(_ label: String, cancel: Bool = false) {
        guard let origin = timelineOrigin else { return }
        timelineOrigin = nil
        finishGesture(cancel: cancel, label: label)
        if cancel { timeline.selection = origin.selection }
        pruneSelection()
    }

    // MARK: Key operations

    func moveKeys(by delta: Double) {
        guard delta != 0 else { return }
        moveSelectedKeys { $0 + delta }
    }

    func stepKeys(by frames: Int) {
        let rate = timeline.rate
        moveSelectedKeys { rate.step($0, by: frames) }
    }

    private func moveSelectedKeys(_ newTime: (Double) -> Double) {
        let keys = editableSelection
        guard !keys.isEmpty else { return }
        var selection = keys
        editTimeline("Move keys") { doc in
            let (next, moved) = try doc.retimed(keys, map: newTime)
            selection = moved
            return next
        }
        timeline.selection = selection
    }

    /// Scale selected key times about the playhead, snapping each to a frame.
    func scaleKeys(by factor: Double) {
        let keys = editableSelection, pivot = Double(playhead), rate = timeline.rate
        guard !keys.isEmpty else { return }
        var selection = keys
        editTimeline("Scale keys") { doc in
            guard factor > 0, factor.isFinite else { throw KeyEditError("Scale keys by a positive factor.") }
            let (next, moved) = try doc.retimed(keys, stretch: factor) { rate.snap(pivot + ($0 - pivot) * factor) }
            selection = moved
            return next
        }
        timeline.selection = selection
    }

    func deleteKeys() {
        let keys = editableSelection
        guard !keys.isEmpty else { return }
        if editTimeline("Delete keys", { try $0.deleting(keys) }) { timeline.selection = [] }
    }

    func copyKeys() {
        guard let doc = timelineDocument, let clip = doc.copying(timeline.selection) else { return }
        keyClipboard = clip
    }

    func pasteKeys() {
        guard let clip = keyClipboard else { return }
        let at = Double(playhead)
        var selection = Set<KeyRef>()
        editTimeline("Paste keys") { doc in
            let (next, pasted) = try doc.pasting(clip, at: at)
            selection = pasted.filter { !timeline.locked.contains($0.lane.trackID) }
            return next
        }
        if !selection.isEmpty { timeline.selection = selection }
    }

    func duplicateKeys() {
        let keys = editableSelection
        guard let last = keys.map(\.tick).max() else { return }
        let at = Double(playhead)
        let step = timeline.rate.step(last, by: 1) - last
        var selection = Set<KeyRef>()
        editTimeline("Duplicate keys") { doc in
            let (next, copies) = try doc.duplicating(keys, to: at, step: step)
            selection = copies
            return next
        }
        if !selection.isEmpty { timeline.selection = selection }
    }

    func selectAllKeys() {
        guard let doc = timelineDocument else { return }
        timeline.selection = Set(doc.lanes.filter { !$0.readOnly }.flatMap { lane in doc.ticks(in: lane).map { KeyRef(lane: lane, tick: $0) } })
    }

    /// Insert keys on the shown curves at the playhead, keeping each curve's shape.
    func insertKeysOnCurves(at tick: Double? = nil) {
        guard let doc = timelineDocument else { return }
        let lanes = Set(graphLanes(in: doc).filter { !timeline.locked.contains($0.trackID) })
        guard !lanes.isEmpty else { return }
        let t = tick ?? Double(playhead)
        var added = Set<KeyRef>()
        editTimeline("Insert keys") { doc in
            let (next, keys) = doc.insertingKey(on: lanes, at: t)
            added = keys
            return next
        }
        if !added.isEmpty { timeline.selection = added }
    }

    /// Channels the graph shows: those of the picked rows, or of every track.
    func graphLanes(in doc: TimelineDocument) -> [KeyLane] {
        let channels = doc.lanes.filter { $0.track != nil }
        let rows = TimelineRows.build(doc, expanded: timeline.expanded.union(timeline.rows))
            .filter { timeline.rows.contains($0.id) }
        guard !rows.isEmpty else { return channels }
        let picked = Set(rows.flatMap(\.lanes))
        return channels.filter(picked.contains)
    }

    // MARK: Graph settings

    func setInterpolation(_ shape: CurveInterpolation, easing: CurveEasing? = nil) {
        let keys = editableSelection
        let label = easing.map { "Ease \($0.rawValue)" } ?? "Interpolation \(shape.rawValue)"
        editTimeline(label) { $0.setting(shape, easing: easing, on: keys) }
    }

    func setHandleMode(_ mode: HandleMode) {
        let keys = editableSelection
        editTimeline("Handles \(mode.rawValue)") { $0.setting(mode, on: keys) }
    }

    func setExtrapolation(before: Extrapolation? = nil, after: Extrapolation? = nil) {
        guard let doc = timelineDocument else { return }
        var lanes = Set(editableSelection.map(\.lane))
        if lanes.isEmpty { lanes = Set(graphLanes(in: doc)) }
        lanes = lanes.filter { $0.track != nil && !timeline.locked.contains($0.trackID) }
        editTimeline("Extrapolation") { $0.setting(before: before, after: after, on: lanes) }
    }

    func setKey(_ ref: KeyRef, tick: Double, value: Double) {
        guard !timeline.locked.contains(ref.lane.trackID) else { return }
        var moved = ref
        editTimeline("Edit key") { doc in
            let (next, key) = try doc.settingKey(ref, tick: tick, value: value)
            moved = key
            return next
        }
        timeline.selection = [moved]
    }

    // MARK: Sequences and loops

    func chooseSequenceTimeline(_ name: String) {
        if poseTimelineClip != nil { setPoseTarget(.sequence) }
        timeline.loop = nil
        timeline.selection = []
        timeline.rows = []
        if game.cutscenes[name] != nil { sequenceName = name; sequenceTick = 0 }
    }

    func chooseLoop(_ name: String) {
        guard game.animations[name] != nil || timeline.draft?.name == name else { return }
        if playing && !testingPhysics { togglePlay() }
        timeline.loop = name
        timeline.loopTick = min(timeline.loopTick, timelineDocument?.duration ?? 0)
        timeline.selection = []
        timeline.rows = []
    }

    /// Name a new loop. It is stored when its first key is set.
    func newLoop(_ proposed: String, seconds: Double) {
        let name = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 160 else { message = "Choose a loop name up to 160 characters long."; return }
        guard game.animations[name] == nil else { message = "That loop name is already in use."; return }
        let ticks = Int((seconds * 60).rounded())
        guard (1...5_184_000).contains(ticks) else { message = "Use a loop length from one tick to one day."; return }
        timeline.draft = TimelineState.LoopDraft(name: name, duration: ticks)
        timeline.loop = name
        timeline.loopTick = 0
        timeline.selection = []
        timeline.rows = []
    }

    func renameLoop(to proposed: String) {
        guard let old = timeline.loop else { return }
        let name = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != old, name.count <= 160 else { return }
        guard game.animations[name] == nil else { message = "That loop name is already in use."; return }
        if let loop = game.animations[old] {
            edit("Rename loop") { game in
                try game.setLoop(nil, named: old)
                try game.setLoop(loop, named: name)
            }
            guard game.animations[name] != nil else { return }
        } else { timeline.draft?.name = name }
        timeline.loop = name
    }

    /// Undo and redo can rename or remove the chosen loop. Follow a rename by
    /// content; a loop that lost its last track stays open as a draft.
    func followLoop(from loops: [String: SceneLoop]) {
        if let draft = timeline.draft, game.animations[draft.name] != nil { timeline.draft = nil }
        guard let name = timeline.loop, game.animations[name] == nil, timeline.draft?.name != name else { return }
        if let old = loops[name] {
            if let renamed = game.animations.keys.sorted().first(where: { loops[$0] == nil && game.animations[$0] == old }) {
                timeline.loop = renamed
            } else { timeline.draft = TimelineState.LoopDraft(name: name, duration: old.duration) }
        } else { timeline.loop = nil }
        timeline.loopTick = min(timeline.loopTick, timelineDocument?.duration ?? 0)
        pruneSelection()
    }

    func setLoopTiming(duration: Int? = nil, offset: Int? = nil) {
        guard let name = timeline.loop else { return }
        guard var loop = game.animations[name] else {
            if let duration { timeline.draft?.duration = max(1, min(5_184_000, duration)) }
            return
        }
        if let duration { loop.duration = duration }
        if let offset { loop.offset = offset == 0 ? nil : offset }
        guard loop != game.animations[name] else { return }
        edit("Loop timing") { try $0.setLoop(loop, named: name) }
        timeline.loopTick = min(timeline.loopTick, game.animations[name]?.duration ?? 0)
    }

    func deleteLoop() {
        guard let name = timeline.loop else { return }
        if game.animations[name] != nil { edit("Delete loop \(name)") { try $0.setLoop(nil, named: name) } }
        guard game.animations[name] == nil else { return }
        if timeline.draft?.name == name { timeline.draft = nil }
        timeline.loop = nil
        timeline.selection = []
    }

    // MARK: Sequence markers, mute, solo and lock (session only)

    var markers: [TimelineMarker] { timeline.markers[timelineName] ?? [] }

    func toggleMarker() {
        let tick = playhead
        var list = markers
        if let i = list.firstIndex(where: { $0.tick == tick }) { list.remove(at: i) }
        else { list.append(TimelineMarker(tick: tick, name: "M\(list.count + 1)")); list.sort { $0.tick < $1.tick } }
        timeline.markers[timelineName] = list.isEmpty ? nil : list
    }

    func jumpToMarker(forward: Bool) {
        let tick = playhead
        let next = forward ? markers.first { $0.tick > tick } : markers.last { $0.tick < tick }
        if let next { setPlayhead(next.tick) }
    }

    func toggle(_ flag: WritableKeyPath<TimelineState, Set<String>>, _ trackID: String) {
        if timeline[keyPath: flag].remove(trackID) == nil { timeline[keyPath: flag].insert(trackID) }
        if flag == \.locked { timeline.selection = timeline.selection.filter { $0.lane.trackID != trackID } }
        invalidate()
    }

    /// Replace legacy keys with curves of the same timing.
    func convertToCurves(_ lane: KeyLane) {
        guard timeline.loop == nil, sequence != nil, stopPreviewForEditing() else { return }
        let name = sequenceName
        switch lane {
        case .camera: edit("Convert camera keys") { try $0.convertCameraKeys(in: name) }
        case .actor(let id): edit("Convert \(id) keys") { try $0.convertActorKeys(in: name, actor: id) }
        default: return
        }
        timeline.selection = []
    }
}

extension Cutscene {
    /// Cheap bounds every drag step must satisfy before it is stored.
    var withinDuration: Bool {
        let span = 0...Double(duration)
        let curves = (tracks ?? []).allSatisfy { $0.channels.allSatisfy { $0.keys.allSatisfy { span.contains($0.tick) } } }
        let director = cameras.first.map { $0.tick == 0 } != false && cameras.allSatisfy { $0.tick <= duration }
            && (actors ?? [:]).values.allSatisfy { $0.first?.tick == 0 && $0.allSatisfy { $0.tick <= duration } }
            && (clips ?? [:]).values.allSatisfy { $0.allSatisfy { $0.tick < duration && $0.tick >= 0 } }
            && (sky ?? []).first.map { $0.tick == 0 } != false && (sky ?? []).allSatisfy { $0.tick <= duration }
        return curves && director
    }
}
#endif
