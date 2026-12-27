#if os(macOS)
import CoreGraphics
import Foundation
import Meridian

/// What an edge drag does: ripple changes one clip's length and moves
/// everything after it; roll moves a cut, trading ticks between neighbours;
/// slip moves a clip's source range under a fixed length.
enum EditDragMode: String, CaseIterable, Sendable { case ripple = "Ripple", roll = "Roll", slip = "Slip" }

enum EditTransition: String, CaseIterable, Sendable { case cut = "Cut", dissolve = "Dissolve", fadeIn = "Fade in", fadeOut = "Fade out" }

/// Edits of `Edit` values. Every operation returns a new edit that resolves
/// against the sequences, or throws the core's reason. Times are 60 Hz ticks,
/// rounded to the edit's frame grid so cuts conform exactly.
struct EditOperations {
    let sequences: [String: Cutscene]
    let videos: [String: VideoInfo]
    let edits: [String: Edit]

    init(sequences: [String: Cutscene], videos: [String: VideoInfo] = [:], edits: [String: Edit] = [:]) {
        self.sequences = sequences
        self.videos = videos
        self.edits = edits
    }

    func checked(_ edit: Edit) throws -> Edit {
        do { _ = try edit.timeline(sequences, videos: videos, edits: edits); return edit } catch let error as TrackError { throw StudioError.message(error.message) }
    }

    func authored(_ edit: Edit) throws -> EditTimeline {
        try edit.resolved(sequences, videos: videos, edits: edits).authored
    }

    func spans(_ edit: Edit) throws -> [EditTimeline.Span] { try authored(edit).spans }

    /// A clip of a shot, or of a whole sequence without shots, appended or inserted.
    func inserting(_ clip: EditClip, into edit: Edit?, at index: Int? = nil) throws -> Edit {
        var next = edit ?? Edit(clips: [], fps: 24)
        next.clips.insert(clip, at: min(index ?? next.clips.count, next.clips.count))
        if next.clips.first?.dissolve != nil { next.clips[0].dissolve = nil }
        return try checked(next)
    }

    func removing(_ index: Int, from edit: Edit) throws -> Edit? {
        var next = edit
        next.clips.remove(at: index)
        if next.clips.isEmpty { return nil }
        if next.clips.first?.dissolve != nil { next.clips[0].dissolve = nil }
        return try checked(next)
    }

    func moving(_ index: Int, to target: Int, in edit: Edit) throws -> Edit {
        var next = edit
        let clip = next.clips.remove(at: index)
        next.clips.insert(clip, at: max(0, min(target, next.clips.count)))
        if next.clips.first?.dissolve != nil { next.clips[0].dissolve = nil }
        return try checked(next)
    }

    /// Move a clip's head (`tail` false) or tail by `delta` ticks on the record timeline.
    func trimming(_ index: Int, tail: Bool, by delta: Int, mode: EditDragMode, in edit: Edit) throws -> Edit {
        let spans = try spans(edit), grid = EditFrameGrid(edit.pictureRate)
        var next = edit
        // Shot clips trim inside their shot; range clips move their own start and end.
        func setHead(_ i: Int, in point: Int) {
            let available = spans[i].available
            if next.clips[i].exactTicks == true, next.clips[i].shot != nil {
                next.clips[i].trimStart = max(0, point - available.lowerBound)
                return
            }
            if next.clips[i].shot == nil {
                next.clips[i].start = max(0, point)
                next.clips[i].trimStart = nil
                return
            }
            let value = max(0, grid.duration(from: available.lowerBound, to: point))
            next.clips[i].trimStart = value == 0 ? nil : value
        }
        func setTail(_ i: Int, out point: Int) {
            let available = spans[i].available
            if next.clips[i].exactTicks == true, next.clips[i].shot != nil {
                next.clips[i].trimEnd = max(0, available.upperBound - point)
                return
            }
            if next.clips[i].shot == nil {
                next.clips[i].end = min(spans[i].sequenceDuration, point)
                next.clips[i].trimEnd = nil
                return
            }
            let value = max(0, grid.duration(from: point, to: available.upperBound))
            next.clips[i].trimEnd = value == 0 ? nil : value
        }
        // A frame move must be applied to the original boundary's frame
        // number. Adding a rounded tick delta repeatedly would drift.
        let frames = grid.frame(delta)
        func move(_ i: Int, tail: Bool, by frames: Int) {
            let span = spans[i]
            if span.clip.isCompound || span.clip.exactTicks == true {
                let edge = tail ? span.record.upperBound : span.record.lowerBound
                let shift = grid.shifted(edge, by: tail ? frames : -frames) - edge
                if tail { setTail(i, out: span.source.upperBound + shift) }
                else { setHead(i, in: span.source.lowerBound + shift) }
                return
            }
            let boundary = tail ? span.source.upperBound : span.source.lowerBound
            let change: Int
            if let ramp = span.speedRamp {
                let target = max(0, ramp.duration + Double(frames) * grid.rate.ticksPerFrame)
                change = grid.frame(Int((ramp.sourceOffset(at: target) - ramp.sourceCount).rounded()))
            } else {
                change = Int((Double(frames) * span.clip.effectiveSpeed).rounded())
            }
            if tail { setTail(i, out: grid.shifted(boundary, by: change)) }
            else { setHead(i, in: grid.shifted(boundary, by: -change)) }
        }
        let cut = tail ? index : index - 1
        if mode == .roll, cut >= 0, cut + 1 < spans.count {
            let shift = tail ? frames : -frames
            move(cut, tail: true, by: shift)
            move(cut + 1, tail: false, by: -shift)
        } else {
            move(index, tail: tail, by: frames)
        }
        return try checked(next)
    }

    /// A slip keeps the source frame count even when the new pair of
    /// boundaries occupies a different number of 60 Hz ticks.
    func slipping(_ index: Int, by delta: Int, in edit: Edit) throws -> Edit {
        let span = try spans(edit)[index], grid = EditFrameGrid(edit.pictureRate)
        let bounds = span.clip.shot == nil ? 0..<span.sequenceDuration : span.available
        if span.clip.isCompound || span.clip.exactTicks == true {
            let point = grid.shifted(span.source.lowerBound, by: grid.frame(delta))
            let start = max(bounds.lowerBound, min(bounds.upperBound - span.length, point))
            let end = start + span.length
            var next = edit
            if span.clip.shot == nil {
                next.clips[index].start = start
                next.clips[index].end = end
                next.clips[index].trimStart = nil
                next.clips[index].trimEnd = nil
            } else {
                next.clips[index].trimStart = start - bounds.lowerBound
                next.clips[index].trimEnd = bounds.upperBound - end
            }
            return try checked(next)
        }
        let length = grid.frame(span.source.upperBound) - grid.frame(span.source.lowerBound)
        let first = grid.frame(bounds.lowerBound), last = grid.frame(bounds.upperBound) - length
        let frame = max(first, min(last, grid.frame(span.source.lowerBound) + grid.frame(delta)))
        let start = max(bounds.lowerBound, grid.tick(frame)), end = min(bounds.upperBound, grid.tick(frame + length))
        var next = edit
        if span.clip.shot == nil {
            next.clips[index].start = start
            next.clips[index].end = end
            next.clips[index].trimStart = nil
            next.clips[index].trimEnd = nil
        } else {
            next.clips[index].trimStart = start == bounds.lowerBound ? nil : grid.duration(from: bounds.lowerBound, to: start)
            next.clips[index].trimEnd = end == bounds.upperBound ? nil : grid.duration(from: end, to: bounds.upperBound)
        }
        return try checked(next)
    }

    /// Set a clip's transition: a dissolve from the previous clip, a fade from or to black, or a cut.
    func setting(_ kind: EditTransition, ticks: Int, on index: Int, in edit: Edit) throws -> Edit {
        var next = edit
        let grid = EditFrameGrid(edit.pictureRate)
        let length = grid.tick(max(1, grid.frame(ticks)))
        switch kind {
        case .cut: next.clips[index].dissolve = nil; next.clips[index].fadeIn = nil
        case .dissolve:
            guard index > 0 else { throw StudioError.message("The first clip fades in; it has nothing to dissolve from.") }
            next.clips[index].fadeIn = nil
            next.clips[index - 1].fadeOut = nil
            next.clips[index].dissolve = length
        case .fadeIn: next.clips[index].dissolve = nil; next.clips[index].fadeIn = length
        case .fadeOut:
            next.clips[index].fadeOut = ticks <= 0 ? nil : length
            if index + 1 < next.clips.count { next.clips[index + 1].dissolve = nil }
        }
        return try checked(next)
    }
}

/// Clips, cuts and transition handles of an edit on a time axis, in points.
struct EditLayout {
    enum Hit: Equatable { case clip(Int), head(Int), tail(Int), dissolve(Int), fadeIn(Int), fadeOut(Int) }
    static let ruler = 22.0, track = 58.0, audio = 30.0
    let spans: [EditTimeline.Span]
    let axis: TimeAxis

    func rect(_ i: Int) -> CGRect {
        let r = spans[i].record
        return CGRect(x: axis.x(Double(r.lowerBound)), y: Self.ruler + 4, width: axis.x(Double(r.upperBound)) - axis.x(Double(r.lowerBound)),
                      height: Self.track)
    }

    var audioBand: CGRect { CGRect(x: 0, y: Self.ruler + Self.track + 10, width: 1e6, height: Self.audio) }

    /// Transition handles sit on the clip's top edge where the transition ends.
    func handles(_ i: Int) -> [(Hit, CGPoint)] {
        let r = spans[i].record, top = Self.ruler + 8
        var result = [(Hit, CGPoint)]()
        if let d = spans[i].dissolveTicks { result.append((.dissolve(i), CGPoint(x: axis.x(Double(r.lowerBound + d)), y: top))) }
        if let f = spans[i].fadeInTicks { result.append((.fadeIn(i), CGPoint(x: axis.x(Double(r.lowerBound + f)), y: top))) }
        if let f = spans[i].fadeOutTicks { result.append((.fadeOut(i), CGPoint(x: axis.x(Double(r.upperBound - f)), y: top))) }
        return result
    }

    /// Handles win over edges, edges over bodies. Edges are a few points either side of a cut.
    func hit(_ p: CGPoint, edge: Double = 5) -> Hit? {
        guard p.y >= Self.ruler else { return nil }
        if let handle = Picking.nearest(spans.indices.flatMap(handles), to: p, within: 6) { return handle }
        guard p.y <= Self.ruler + 4 + Self.track else { return nil }
        // Each side of a cut belongs to its own clip; the outer ends get slack beyond the track.
        let x = Double(p.x)
        for i in spans.indices {
            let r = rect(i), low = Double(r.minX), high = Double(r.maxX)
            let before = i == 0 ? edge : 0, after = i == spans.count - 1 ? edge : 0
            if x >= low - before && x < min(low + edge, (low + high) / 2) { return .head(i) }
            if x > max(high - edge, (low + high) / 2) && x <= high + after { return .tail(i) }
            if low <= x && x < high { return .clip(i) }
        }
        return nil
    }

    /// The clip index a dragged clip lands before, from the pointer's x.
    func slot(at x: Double) -> Int {
        spans.firstIndex { axis.x(Double($0.record.lowerBound + $0.record.count / 2)) > x } ?? spans.count
    }
}

extension EditTimeline {
    /// Equal-power gains of every clip across the edit, for drawing the audio row.
    func gains(samples: Int) -> [Int: [(tick: Double, gain: Double)]] {
        var result = [Int: [(tick: Double, gain: Double)]]()
        guard duration > 0 else { return result }
        let step = max(1, duration / max(1, samples))
        for tick in stride(from: 0, to: duration, by: step) {
            for voice in audio(at: tick) { result[voice.clip, default: []].append((Double(tick), voice.gain.0)) }
        }
        return result
    }
}

extension EditExport {
    /// Record timecode from 01:00:00:00 at the edit's rate.
    static func record(_ tick: Int, fps: Int) -> String { record(tick, rate: PictureRate(fps)) }
    static func record(_ tick: Int, rate: PictureRate) -> String {
        rate.timecode(EditFrameGrid(rate).display(tick) + rate.hour)
    }
}
#endif
