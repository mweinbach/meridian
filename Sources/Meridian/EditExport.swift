import Foundation

/// How an edit's clips map onto rendered shot media for conforming in an
/// editor. Shot clips point at shot renders that include `handles`; clips
/// with a tick range point at a render of their whole sequence.
public struct EditConform: Sendable {
    public var title: String
    public var fps: Int
    public var handles: Int
    /// A render output pattern with `{sequence}`, `{shot}` and `{edit}`,
    /// such as `renders/{shot}.####.exr` or `renders/{shot}.mov`.
    public var media: String
    /// Number of the first file in an image sequence, as the render's `firstFrame`.
    public var firstFrame: Int

    public init(title: String, fps: Int = 24, handles: Int = 0, media: String = "renders/{sequence}/{shot}.mov", firstFrame: Int = 1) {
        self.title = title
        self.fps = fps
        self.handles = handles
        self.media = media
        self.firstFrame = firstFrame
    }

    var sequenceMedia: Bool { media.contains("#") }
}

/// One clip placed on the conform timeline, in whole frames.
public struct ConformEvent: Sendable, Equatable {
    public let clip: Int
    public let name, path, sequence: String
    public let shot: String?
    /// Frame numbers in the media file and on the record timeline.
    public let sourceIn, sourceOut, recordIn, recordOut: Int
    /// The media file's first frame number and length.
    public let mediaStart, mediaFrames: Int
    public let dissolve, fadeIn, fadeOut: Int?
    /// Playback speed multiplier when different from 1.0.
    public let speed: Double?
    /// Optional speed ramp curve when authored on the clip.
    public let speedCurve: Curve?
}

public enum EditExport {
    /// Place every clip on whole frames. Cuts, trims, transitions and handles
    /// must land on the frame grid so the conform matches the render exactly.
    public static func events(_ edit: Edit, sequences: [String: Cutscene], conform: EditConform) throws -> [ConformEvent] {
        guard edit.videoTracks?.isEmpty != false, !edit.clips.contains(where: { $0.video != nil }) else {
            throw TrackError("This conform supports sequence cuts only. Render the edit to include movies and independent picture tracks.")
        }
        let timeline = try edit.timeline(sequences)
        let fps = conform.fps
        guard [24, 25, 30, 60].contains(fps) else { throw TrackError("fps must be 24, 25, 30 or 60") }
        let grid = 60 / gcd(60, fps)
        func frames(_ ticks: Int, _ what: @autoclosure () -> String) throws -> Int {
            guard ticks % grid == 0 else {
                throw TrackError("\(what()) is \(ticks) ticks, between frames at \(fps) fps; use a multiple of \(grid) ticks")
            }
            return ticks * fps / 60
        }
        _ = try frames(conform.handles, "handles")
        let first = conform.sequenceMedia ? conform.firstFrame : 0
        let events = try timeline.spans.map { span in
            let label = "clip \(span.index + 1) (\(span.clip.label))"
            guard let sequence = sequences[span.clip.sequence] else { throw TrackError("\(label): no sequence") }
            let media: Range<Int>
            if let name = span.clip.shot, let shot = sequence.shot(named: name) {
                media = max(0, shot.start - conform.handles)..<min(sequence.duration, shot.end + conform.handles)
            } else { media = 0..<sequence.duration }
            let path = RenderJobItem(output: conform.media)
                .naming(sequence: span.clip.sequence, shot: span.clip.shot ?? span.clip.sequence, edit: conform.title).output
            let mediaStart = try frames(media.lowerBound, "\(label) media start")
            let mediaEnd = (media.upperBound * fps + 59) / 60
            let sourceIn = try frames(span.source.lowerBound, "\(label) in point") - mediaStart + first
            let sourceOut = try frames(span.source.upperBound, "\(label) out point") - mediaStart + first
            return ConformEvent(clip: span.index, name: span.clip.label, path: path, sequence: span.clip.sequence,
                                shot: span.clip.shot, sourceIn: sourceIn, sourceOut: sourceOut,
                                recordIn: try frames(span.record.lowerBound, "\(label) record in"),
                                recordOut: try frames(span.record.upperBound, "\(label) record out"),
                                mediaStart: first, mediaFrames: mediaEnd - mediaStart,
                                dissolve: try span.clip.dissolve.map { try frames($0, "\(label) dissolve") },
                                fadeIn: try span.clip.fadeIn.map { try frames($0, "\(label) fadeIn") },
                                fadeOut: try span.clip.fadeOut.map { try frames($0, "\(label) fadeOut") },
                                speed: span.clip.speed.flatMap { $0 == 1.0 ? nil : $0 },
                                speedCurve: span.clip.speedCurve)
        }
        // A dissolve plays the outgoing clip past its out point: the media must hold it.
        if let (a, b, ticks) = timeline.dissolveHandles.first(where: { $0.ticks > conform.handles }) {
            throw TrackError("\(a.clip.label) needs \(events[b.index].dissolve ?? 0) frames after its out for the dissolve into "
                             + "\(b.clip.label); raise handles to at least \(ticks) ticks")
        }
        return events
    }

    static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }

    /// Non-drop-frame timecode for a frame count.
    public static func timecode(_ frame: Int, fps: Int) -> String {
        let f = frame % fps, s = frame / fps
        return String(format: "%02d:%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60, f)
    }

    /// A CMX 3600 EDL. Record timecode starts at 01:00:00:00. Sources use the
    /// `AX` reel with clip-name and source-file comments, as file-based
    /// conforms in Resolve and Premiere expect; black is `BL`.
    public static func edl(_ edit: Edit, sequences: [String: Cutscene], conform: EditConform) throws -> String {
        let events = try self.events(edit, sequences: sequences, conform: conform)
        let fps = conform.fps, hour = 3600 * fps
        func tc(_ frame: Int) -> String { timecode(frame, fps: fps) }
        func rec(_ frame: Int) -> String { timecode(frame + hour, fps: fps) }
        var lines = ["TITLE: \(conform.title)", "FCM: NON-DROP FRAME", ""]
        var number = 0
        func event(_ rows: [String], _ notes: [String]) {
            number += 1
            for row in rows { lines.append(String(format: "%03d  ", number) + row) }
            lines.append(contentsOf: notes)
            lines.append("")
        }
        func cut(_ reel: String, _ a: Int, _ b: Int, _ r0: Int, _ r1: Int) -> String {
            "\(reel.padding(toLength: 8, withPad: " ", startingAt: 0)) V     C        \(tc(a)) \(tc(b)) \(rec(r0)) \(rec(r1))"
        }
        func dissolve(_ reel: String, _ d: Int, _ a: Int, _ b: Int, _ r0: Int, _ r1: Int) -> String {
            "\(reel.padding(toLength: 8, withPad: " ", startingAt: 0)) V     D    \(String(format: "%03d", d)) \(tc(a)) \(tc(b)) \(rec(r0)) \(rec(r1))"
        }
        func notes(_ e: ConformEvent, from: ConformEvent? = nil) -> [String] {
            var rows = (from.map { ["* FROM CLIP NAME: \($0.name)", "* TO CLIP NAME: \(e.name)"] } ?? ["* FROM CLIP NAME: \(e.name)"])
                + ["* SOURCE FILE: \(e.path)"]
            if let speed = e.speed { rows.append(String(format: "* SPEED: %.4gx", speed)) }
            if let curve = e.speedCurve { rows.append("* SPEED RAMP: \(curve.keys.count) keys") }
            return rows
        }
        for (i, e) in events.enumerated() {
            let tail = e.fadeOut ?? 0
            let outSource = e.sourceOut - tail, outRecord = e.recordOut - tail
            if let d = e.dissolve, i > 0 {
                let a = events[i - 1]
                event([cut("AX", a.sourceOut, a.sourceOut, e.recordIn, e.recordIn),
                       dissolve("AX", d, e.sourceIn, outSource, e.recordIn, outRecord)], notes(e, from: a))
            } else if let f = e.fadeIn {
                event([cut("BL", 0, 0, e.recordIn, e.recordIn), dissolve("AX", f, e.sourceIn, outSource, e.recordIn, outRecord)],
                      ["* TO CLIP NAME: \(e.name)", "* SOURCE FILE: \(e.path)"])
            } else {
                event([cut("AX", e.sourceIn, outSource, e.recordIn, outRecord)], notes(e))
            }
            if tail > 0 {
                event([cut("AX", outSource, outSource, outRecord, outRecord), dissolve("BL", tail, 0, tail, outRecord, e.recordOut)],
                      ["* FROM CLIP NAME: \(e.name)", "* SOURCE FILE: \(e.path)"])
            }
        }
        return lines.joined(separator: "\n")
    }

    /// An OpenTimelineIO timeline with one video track. Dissolves and fades
    /// are SMPTE dissolve transitions; a fade dissolves to or from a gap.
    public static func otio(_ edit: Edit, sequences: [String: Cutscene], conform: EditConform) throws -> Data {
        let events = try self.events(edit, sequences: sequences, conform: conform)
        let fps = Double(conform.fps)
        func time(_ frames: Int) -> [String: Any] { ["OTIO_SCHEMA": "RationalTime.1", "rate": fps, "value": Double(frames)] }
        func range(_ start: Int, _ duration: Int) -> [String: Any] {
            ["OTIO_SCHEMA": "TimeRange.1", "start_time": time(start), "duration": time(duration)]
        }
        func item(_ schema: String, _ name: String) -> [String: Any] {
            ["OTIO_SCHEMA": schema, "name": name, "metadata": [String: Any](), "enabled": true, "effects": [Any](), "markers": [Any]()]
        }
        func gap() -> [String: Any] {
            var gap = item("Gap.1", "")
            gap["source_range"] = range(0, 0)
            return gap
        }
        func transition(_ inOffset: Int, _ outOffset: Int, _ kind: String) -> [String: Any] {
            ["OTIO_SCHEMA": "Transition.1", "name": kind, "transition_type": "SMPTE_Dissolve",
             "in_offset": time(inOffset), "out_offset": time(outOffset), "metadata": ["meridian": ["kind": kind]]]
        }
        func reference(_ e: ConformEvent) -> [String: Any] {
            let available = range(e.mediaStart, e.mediaFrames)
            let url = URL(fileURLWithPath: e.path)
            guard conform.sequenceMedia, let digits = RenderJobPlan.digits(e.path),
                  let hashes = e.path.range(of: String(repeating: "#", count: digits)) else {
                return ["OTIO_SCHEMA": "ExternalReference.1", "name": url.lastPathComponent, "target_url": e.path,
                        "available_range": available, "available_image_bounds": NSNull(), "metadata": [String: Any]()]
            }
            let prefix = String(e.path[..<hashes.lowerBound]), suffix = String(e.path[hashes.upperBound...])
            let slash = prefix.lastIndex(of: "/").map { prefix.index(after: $0) } ?? prefix.startIndex
            return ["OTIO_SCHEMA": "ImageSequenceReference.1", "name": url.lastPathComponent,
                    "target_url_base": String(prefix[..<slash]), "name_prefix": String(prefix[slash...]), "name_suffix": suffix,
                    "start_frame": e.mediaStart, "frame_step": 1, "rate": fps, "frame_zero_padding": digits,
                    "missing_frame_policy": "error", "available_range": available, "available_image_bounds": NSNull(),
                    "metadata": [String: Any]()]
        }
        var children = [[String: Any]]()
        for (i, e) in events.enumerated() {
            if let d = e.dissolve, i > 0 { children.append(transition(0, d, "dissolve")) }
            else if let f = e.fadeIn {
                children.append(gap())
                children.append(transition(0, f, "fadeIn"))
            }
            var clip = item("Clip.2", e.name)
            clip["metadata"] = ["meridian": ["sequence": e.sequence, "shot": e.shot ?? NSNull(), "clip": e.clip + 1] as [String: Any]]
            clip["source_range"] = range(e.sourceIn, e.sourceOut - e.sourceIn)
            clip["media_references"] = ["DEFAULT_MEDIA": reference(e)]
            clip["active_media_reference_key"] = "DEFAULT_MEDIA"
            if let speed = e.speed {
                clip["effects"] = [[
                    "OTIO_SCHEMA": "LinearTimeWarp.1", "name": "Speed",
                    "effect_name": "LinearTimeWarp", "time_scalar": speed,
                    "metadata": [String: Any]()
                ] as [String: Any]]
            } else if let curve = e.speedCurve {
                let encoded = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(curve))) ?? [:]
                clip["effects"] = [[
                    "OTIO_SCHEMA": "TimeEffect.1", "name": "SpeedRamp",
                    "effect_name": "TimeWarp",
                    "metadata": ["meridian": ["speedCurve": encoded]]
                ] as [String: Any]]
            }
            children.append(clip)
            if let f = e.fadeOut {
                children.append(transition(f, 0, "fadeOut"))
                children.append(gap())
            }
        }
        var track = item("Track.1", "V1")
        track["kind"] = "Video"
        track["source_range"] = NSNull()
        track["children"] = children
        var tracks: [[String: Any]] = [track]
        if let audioTracks = edit.audioTracks, !audioTracks.isEmpty {
            var audioChildren = [[String: Any]]()
            for (i, a) in audioTracks.sorted(by: { $0.start < $1.start }).enumerated() {
                var aClip = item("Clip.2", a.label)
                var meta: [String: Any] = ["audio": a.audio, "startTick": a.start, "track": i + 1]
                if let gain = a.gain { meta["gain"] = gain }
                if let loop = a.loop { meta["loop"] = loop }
                aClip["metadata"] = ["meridian": meta]
                let startFrames = Int(((a.trimStart ?? 0) * fps).rounded())
                let durFrames = max(1, (a.duration ?? 60) * conform.fps / 60)
                aClip["source_range"] = range(startFrames, durFrames)
                let ref: [String: Any] = ["OTIO_SCHEMA": "ExternalReference.1", "name": a.audio, "target_url": a.audio,
                                          "available_range": NSNull(), "available_image_bounds": NSNull(), "metadata": [String: Any]()]
                aClip["media_references"] = ["DEFAULT_MEDIA": ref]
                aClip["active_media_reference_key"] = "DEFAULT_MEDIA"
                audioChildren.append(aClip)
            }
            var audioTrack = item("Track.1", "A2")
            audioTrack["kind"] = "Audio"
            audioTrack["source_range"] = NSNull()
            audioTrack["children"] = audioChildren
            tracks.append(audioTrack)
        }
        var stack = item("Stack.1", "tracks")
        stack["source_range"] = NSNull()
        stack["children"] = tracks
        let timeline: [String: Any] = ["OTIO_SCHEMA": "Timeline.1", "name": conform.title,
                                       "metadata": ["meridian": ["fps": conform.fps, "handles": conform.handles]],
                                       "global_start_time": time(3600 * conform.fps), "tracks": stack]
        return try JSONSerialization.data(withJSONObject: timeline, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
