#if os(macOS)
import Foundation
import Meridian

extension EditOperations {
    /// A split is two views of one source. Keep angle decisions in group
    /// coordinates, including decisions hidden beyond the new edit points.
    func splitting(_ index: Int, at tick: Int, in edit: Edit) throws -> Edit {
        let primary = try spans(edit)
        guard primary.indices.contains(index) else { throw StudioError.message("Select a clip to split.") }
        let span = primary[index]
        guard span.clip.isCompound, span.record.contains(tick), tick > span.record.lowerBound else {
            throw StudioError.message("Place the playhead inside the selected group.")
        }
        let point = span.source.lowerBound + tick - span.record.lowerBound
        var left = span.clip, right = span.clip
        left.end = point
        left.trimEnd = nil
        right.start = point
        right.trimStart = nil
        var next = edit
        next.clips.replaceSubrange(index...index, with: [left, right])
        return try checked(next)
    }

    /// Preserve the selected take's in point, shot pin, sound level and record
    /// duration. Reject an undersized second take instead of shortening the cut.
    func grouping(_ index: Int, with other: EditAngle, in edit: Edit) throws -> Edit {
        let primary = try spans(edit)
        guard primary.indices.contains(index) else { throw StudioError.message("Select a take to synchronize.") }
        let span = primary[index], clip = span.clip
        guard !clip.isCompound, clip.masterAudio == nil, !span.isRetimed, clip.grade == nil,
              clip.dissolve == nil, clip.fadeIn == nil, clip.fadeOut == nil, span.length == span.source.count else {
            throw StudioError.message("Start with a normal-speed take with hard cuts, no clip grade and no external master.")
        }
        let offset = span.source.lowerBound - (clip.shot == nil ? 0 : span.available.lowerBound)
        let first: EditAngle
        if let video = clip.video { first = EditAngle(id: "A", video: video, offset: offset) }
        else { first = EditAngle(id: "A", sequence: clip.sequence, shot: clip.shot, offset: offset) }
        var second = other
        second.id = "B"
        let master = first.video.flatMap { videos[$0]?.hasAudio } == false ? second.id : first.id
        let group = EditMulticam(angles: [first, second], master: master, switches: [.init(tick: 0, angle: first.id)])
        var replacement = EditClip(multicam: group, end: span.length)
        replacement.gain = master == first.id ? clip.gain : nil
        replacement.name = clip.name
        var next = edit
        next.clips[index] = replacement
        return try checked(next)
    }

    func switching(_ index: Int, to angle: String, at tick: Int, in edit: Edit) throws -> Edit {
        let primary = try spans(edit)
        guard primary.indices.contains(index), primary[index].record.contains(tick),
              var group = edit.clips[index].multicam else {
            throw StudioError.message("Place the playhead in the selected multicam clip.")
        }
        let span = primary[index]
        try group.switchAngle(to: angle, at: span.source.lowerBound + tick - span.record.lowerBound)
        var next = edit
        next.clips[index].multicam = group
        return try checked(next)
    }
}

extension Editor {
    /// Keep every group change on the normal document snapshot / undo path.
    func splitGroup(_ index: Int) {
        updateEdit("Split group") { try editOperations.splitting(index, at: shots.editTick, in: $0) }
    }

    func flattenGroup(_ index: Int) {
        updateEdit("Flatten group") {
            try $0.flattening(index, sequences: game.cutscenes, videos: game.videos, edits: game.edits)
        }
    }

    func flattenGroupInCopy(_ index: Int) {
        guard let source = openEdit else { return }
        do {
            let copy = try source.flattening(index, sequences: game.cutscenes, videos: game.videos, edits: game.edits)
            saveGroupCut(copy, label: "Flatten group in a copy")
        } catch { report(error) }
    }

    func switchCamera(_ id: String, on index: Int) {
        updateEdit("Cut to angle \(id)") { try editOperations.switching(index, to: id, at: shots.editTick, in: $0) }
    }

    func changeMulticam(_ index: Int, label: String, _ change: (inout EditMulticam) -> Void) {
        updateEdit(label) { current in
            guard current.clips.indices.contains(index), var group = current.clips[index].multicam else { return current }
            change(&group)
            var next = current
            next.clips[index].multicam = group
            return next
        }
    }

    /// Insert another instance, or create a parent at the child's rate.
    func insertNest(_ name: String, newParent: Bool = false) {
        guard let child = game.edits[name] else { return }
        let instance = EditClip(nestedEdit: name)
        if !newParent, openEdit != nil { appendPicture(instance); return }
        let parent = Edit(clips: [instance], fps: child.fps, fpsDenominator: child.fpsDenominator)
        saveGroupCut(parent, label: "New parent of \(name)")
    }

    private func saveGroupCut(_ cut: Edit, label: String) {
        var n = game.edits.count + 1
        while game.edits["Edit \(n)"] != nil { n += 1 }
        let parent = "Edit \(n)"
        edit(label) { try $0.setEdit(cut, named: parent) }
        if game.edits[parent] != nil { openEditNamed(parent) }
    }
}
#endif
