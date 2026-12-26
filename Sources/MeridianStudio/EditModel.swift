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

    init(sequences: [String: Cutscene], videos: [String: VideoInfo] = [:]) {
        self.sequences = sequences
        self.videos = videos
    }

    static func grid(_ edit: Edit) -> Int { 60 / gcd(60, edit.fps ?? 24) }
    private static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
    static func snap(_ ticks: Int, grid: Int) -> Int { Int((Double(ticks) / Double(grid)).rounded()) * grid }

    func checked(_ edit: Edit) throws -> Edit {
        do { _ = try edit.timeline(sequences, videos: videos); return edit } catch let error as TrackError { throw StudioError.message(error.message) }
    }

    func spans(_ edit: Edit) throws -> [EditTimeline.Span] { try edit.timeline(sequences, videos: videos).spans }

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
        let spans = try spans(edit), grid = Self.grid(edit)
        var next = edit
        // Shot clips trim inside their shot; range clips move their own start and end.
        func setHead(_ i: Int, in point: Int) {
            let available = spans[i].available, snapped = Self.snap(point, grid: grid)
            if next.clips[i].shot == nil {
                next.clips[i].start = max(0, snapped)
                next.clips[i].trimStart = nil
                return
            }
            let value = max(0, snapped - available.lowerBound)
            next.clips[i].trimStart = value == 0 ? nil : value
        }
        func setTail(_ i: Int, out point: Int) {
            let available = spans[i].available, snapped = Self.snap(point, grid: grid)
            if next.clips[i].shot == nil {
                next.clips[i].end = min(spans[i].sequenceDuration, snapped)
                next.clips[i].trimEnd = nil
                return
            }
            let value = max(0, available.upperBound - snapped)
            next.clips[i].trimEnd = value == 0 ? nil : value
        }
        let span = spans[index]
        func sourceDelta(for s: EditTimeline.Span, recordLengthDelta: Int) -> Int {
            if let ramp = s.speedRamp {
                let targetRecord = max(0.0, ramp.duration + Double(recordLengthDelta))
                return Int((ramp.sourceOffset(at: targetRecord) - ramp.sourceCount).rounded())
            }
            return s.clip.speed.map { Int((Double(recordLengthDelta) * $0).rounded()) } ?? recordLengthDelta
        }
        let sourceChange = sourceDelta(for: span, recordLengthDelta: delta)
        switch mode {
        case .ripple, .slip:
            if tail { setTail(index, out: span.source.upperBound + sourceChange) } else { setHead(index, in: span.source.lowerBound - sourceChange) }
        case .roll:
            // The cut after a tail, or before a head, moves; the neighbour gives or takes the ticks.
            let cut = tail ? index : index - 1
            guard cut >= 0, cut + 1 < spans.count else {
                if tail { setTail(index, out: span.source.upperBound + sourceChange) } else { setHead(index, in: span.source.lowerBound - sourceChange) }
                return try checked(next)
            }
            let snapped = Self.snap(spans[cut].record.upperBound + delta, grid: grid) - spans[cut].record.upperBound
            let leftDelta = sourceDelta(for: spans[cut], recordLengthDelta: snapped)
            let rightDelta = -sourceDelta(for: spans[cut + 1], recordLengthDelta: -snapped)
            setTail(cut, out: spans[cut].source.upperBound + leftDelta)
            setHead(cut + 1, in: spans[cut + 1].source.lowerBound + rightDelta)
        }
        return try checked(next)
    }

    /// Move the source range under a clip, keeping its length and place.
    func slipping(_ index: Int, by delta: Int, in edit: Edit) throws -> Edit {
        let span = try spans(edit)[index], grid = Self.grid(edit)
        if edit.clips[index].shot == nil {
            // A range clip slips through its whole sequence.
            let start = max(0, min(span.sequenceDuration - span.source.count, Self.snap(span.source.lowerBound + delta, grid: grid)))
            var next = edit
            next.clips[index].start = start
            next.clips[index].end = start + span.source.count
            next.clips[index].trimStart = nil
            next.clips[index].trimEnd = nil
            return try checked(next)
        }
        let start = Self.snap(span.source.lowerBound + delta, grid: grid)
        let shift = max(span.available.lowerBound, min(span.available.upperBound - span.source.count, start)) - span.source.lowerBound
        var next = edit
        let head = span.source.lowerBound + shift - span.available.lowerBound, tail = span.available.upperBound - span.source.upperBound - shift
        next.clips[index].trimStart = head == 0 ? nil : head
        next.clips[index].trimEnd = tail == 0 ? nil : tail
        return try checked(next)
    }

    /// Set a clip's transition: a dissolve from the previous clip, a fade from or to black, or a cut.
    func setting(_ kind: EditTransition, ticks: Int, on index: Int, in edit: Edit) throws -> Edit {
        var next = edit
        let length = max(Self.grid(edit), Self.snap(ticks, grid: Self.grid(edit)))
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
        let clip = spans[i].clip, r = spans[i].record, top = Self.ruler + 8
        var result = [(Hit, CGPoint)]()
        if let d = clip.dissolve { result.append((.dissolve(i), CGPoint(x: axis.x(Double(r.lowerBound + d)), y: top))) }
        if let f = clip.fadeIn { result.append((.fadeIn(i), CGPoint(x: axis.x(Double(r.lowerBound + f)), y: top))) }
        if let f = clip.fadeOut { result.append((.fadeOut(i), CGPoint(x: axis.x(Double(r.upperBound - f)), y: top))) }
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
    static func record(_ tick: Int, fps: Int) -> String { timecode(tick * fps / 60 + 3600 * fps, fps: fps) }
}
#endif
