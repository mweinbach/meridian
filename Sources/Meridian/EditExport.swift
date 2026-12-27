import Foundation

/// How an edit's clips map onto rendered shot media for conforming in an
/// editor. Shot clips point at shot renders that include `handles`; clips
/// with a tick range point at a render of their whole sequence.
public struct EditConform: Sendable {
    public var title: String
    public var fps: Int
    public var fpsDenominator: Int?
    public var pictureRate: PictureRate {
        PictureRate(fps, denominator: fpsDenominator ?? 1)
    }
    public var handles: Int
    /// A render output pattern with `{sequence}`, `{shot}` and `{edit}`,
    /// such as `renders/{shot}.####.exr` or `renders/{shot}.mov`.
    public var media: String
    /// Number of the first file in an image sequence, as the render's `firstFrame`.
    public var firstFrame: Int

    public init(title: String, fps: Int = 24, fpsDenominator: Int? = nil, handles: Int = 0,
                media: String = "renders/{sequence}/{shot}.mov", firstFrame: Int = 1) {
        self.title = title
        self.fps = fps
        self.fpsDenominator = fpsDenominator
        self.handles = handles
        self.media = media
        self.firstFrame = firstFrame
    }

    var sequenceMedia: Bool { media.contains("#") }

    public init(title: String, edit: Edit) {
        self.init(title: title, fps: edit.fps ?? 24, fpsDenominator: edit.fpsDenominator, handles: edit.handles ?? 0)
    }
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
        let fps = conform.pictureRate
        guard fps.supported else { throw TrackError("fps must be one of \(PictureRate.options)") }
        var cut = edit
        cut.pictureRate = fps
        let timeline = try cut.timeline(sequences)
        let grid = EditFrameGrid(fps)
        func frames(_ ticks: Int, _ what: @autoclosure () -> String) throws -> Int {
            guard let value = grid.boundary(ticks) else {
                throw TrackError("\(what()) is \(ticks) ticks, between frames at \(fps) fps; snap to the nearest frame (\(grid.tick(grid.frame(ticks))) ticks)")
            }
            return value
        }
        guard (0...216_000).contains(conform.handles) else { throw TrackError("handles must be 0...216000 ticks") }
        _ = try frames(conform.handles, "handles")
        let first = conform.sequenceMedia ? conform.firstFrame : 0
        let events = try timeline.spans.map { span in
            let label = "clip \(span.index + 1) (\(span.clip.label))"
            guard let sequence = sequences[span.clip.sequence] else { throw TrackError("\(label): no sequence") }
            let media: Range<Int>
            if let name = span.clip.shot, let shot = sequence.shot(named: name) {
                media = grid.padded(shot, handles: conform.handles, duration: sequence.duration)
            } else { media = 0..<sequence.duration }
            let path = RenderJobItem(output: conform.media)
                .naming(sequence: span.clip.sequence, shot: span.clip.shot ?? span.clip.sequence, edit: conform.title).output
            let mediaStart = try frames(media.lowerBound, "\(label) media start")
            let mediaEnd = grid.boundary(media.upperBound) ?? fps.covering(media.upperBound)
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

    /// Whole-rate timecode. Use PictureRate.timecode(_:) for fractional clocks.
    public static func timecode(_ frame: Int, fps: Int) -> String {
        PictureRate(fps).timecode(frame)
    }

    /// A CMX 3600 EDL. Record timecode starts at 01:00:00:00. Sources use the
    /// `AX` reel with clip-name and source-file comments, as file-based
    /// conforms in Resolve and Premiere expect; black is `BL`.
    public static func edl(_ edit: Edit, sequences: [String: Cutscene], conform: EditConform) throws -> String {
        let events = try self.events(edit, sequences: sequences, conform: conform)
        let fps = conform.pictureRate
        func tc(_ frame: Int) -> String { fps.timecode(frame) }
        func rec(_ frame: Int) -> String { fps.timecode(frame + fps.hour) }
        var lines = ["TITLE: \(conform.title)", fps.dropFrame ? "FCM: DROP FRAME" : "FCM: NON-DROP FRAME", ""]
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
        func notes(_ e: ConformEvent, from: ConformEvent? = nil, fadeIn: Bool = false) -> [String] {
            var rows = [String]()
            if let speed = e.speed {
                rows.append(String(format: "M2   AX       %.3f   ", fps.value * speed) + tc(e.sourceIn))
            }
            if let from { rows.append("* FROM CLIP NAME: \(from.name)") }
            rows.append(from != nil || fadeIn ? "* TO CLIP NAME: \(e.name)" : "* FROM CLIP NAME: \(e.name)")
            rows.append("* SOURCE FILE: \(e.path)")
            if let speed = e.speed { rows.append(String(format: "* SPEED: %.4gx", speed)) }
            if let curve = e.speedCurve { rows.append("* SPEED RAMP: \(curve.keys.count) keys") }
            return rows
        }
        for (i, e) in events.enumerated() {
            let tail = e.fadeOut ?? 0
            let outSource = e.sourceOut - Int((Double(tail) * (e.speed ?? 1)).rounded())
            let outRecord = e.recordOut - tail
            if let d = e.dissolve, i > 0 {
                let a = events[i - 1]
                event([cut("AX", a.sourceOut, a.sourceOut, e.recordIn, e.recordIn),
                       dissolve("AX", d, e.sourceIn, outSource, e.recordIn, outRecord)], notes(e, from: a))
            } else if let f = e.fadeIn {
                event([cut("BL", 0, 0, e.recordIn, e.recordIn), dissolve("AX", f, e.sourceIn, outSource, e.recordIn, outRecord)],
                      notes(e, fadeIn: true))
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

    /// Resolve scene keys at the project root, independently of the export
    /// directory. Audio registered only in memory has no file to link.
    public static func otio(_ edit: Edit, game: Game, assetRoot: URL, conform: EditConform) throws -> Data {
        try otio(edit, sequences: game.cutscenes, conform: conform) { key in
            guard let sound = game.sound(key) else { return nil }
            let url = try game.assets.files[key].map { try SceneAsset.resolve($0.path, root: assetRoot) }
            return (sound, url)
        }
    }

    /// An OpenTimelineIO timeline with one video track. Dissolves and fades
    /// are SMPTE dissolve transitions; a fade dissolves to or from a gap.
    public static func otio(_ edit: Edit, sequences: [String: Cutscene], conform: EditConform,
                            audioSource: (String) throws -> (clip: AudioClip, url: URL?)? = { _ in nil }) throws -> Data {
        let events = try self.events(edit, sequences: sequences, conform: conform)
        let rate = conform.pictureRate, fps = rate.value
        // Audio is sample-accurate. Preserve subframe offsets and trims.
        func audioRange(_ start: Double, _ duration: Double) -> [String: Any] {
            func sample(_ seconds: Double) -> [String: Any] {
                ["OTIO_SCHEMA": "RationalTime.1", "rate": EditAudioMixer.sampleRate, "value": (seconds * EditAudioMixer.sampleRate).rounded()]
            }
            return ["OTIO_SCHEMA": "TimeRange.1", "start_time": sample(start), "duration": sample(duration)]
        }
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
            var meta: [String: Any] = ["sequence": e.sequence, "shot": e.shot ?? NSNull(), "clip": e.clip + 1]
            // OTIO lays clips out using source_range.duration, without
            // applying the speed effect. Keep the true media out for relinking.
            clip["source_range"] = range(e.sourceIn, e.recordOut - e.recordIn)
            if e.speed != nil || e.speedCurve != nil {
                meta["sourceOut"] = e.sourceOut
            }
            clip["metadata"] = ["meridian": meta]
            clip["media_references"] = ["DEFAULT_MEDIA": reference(e)]
            clip["active_media_reference_key"] = "DEFAULT_MEDIA"
            if let speed = e.speed {
                clip["effects"] = [[
                    "OTIO_SCHEMA": "LinearTimeWarp.1", "name": "Speed",
                    "effect_name": "LinearTimeWarp", "time_scalar": speed,
                    "metadata": [String: Any]()
                ] as [String: Any]]
            } else if let curve = e.speedCurve {
                let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(curve))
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
        if let audio = edit.audioTracks, !audio.isEmpty, let last = events.last {
            let end = Double(rate.sample(last.recordOut)) / EditAudioMixer.sampleRate
            let audioGrid = EditFrameGrid(rate), editDuration = audioGrid.tick(last.recordOut)
            // A track is sequential. Fill silence with gaps and put simultaneous
            // sounds on separate tracks, reusing a lane once it is free.
            var lanes = [(end: Double, children: [[String: Any]])]()
            for (index, a) in audio.enumerated().sorted(by: { $0.element.start < $1.element.start }) {
                let firstSample = audioGrid.sample(at: a.start)
                let start = Double(firstSample) / EditAudioMixer.sampleRate
                guard start < end else { continue }
                let source = try audioSource(a.audio)
                let trim = a.trimStart ?? 0
                let length: Double
                if let clip = source?.clip {
                    length = EditAudioMixer.durationTicks(a, clip: clip, trim: trim, editDuration: editDuration, rate: rate) / 60
                } else if let ticks = a.duration, a.loop != true {
                    let lastSample = audioGrid.sample(at: audioGrid.offset(a.start, by: ticks))
                    length = Double(lastSample - firstSample) / EditAudioMixer.sampleRate
                } else {
                    throw TrackError("Audio \(a.audio) needs its source to resolve duration or looping")
                }
                let period = source?.clip.duration ?? (trim + length)
                var offset = a.loop == true ? trim.truncatingRemainder(dividingBy: period) : trim
                let audible = min(length, end - start, a.loop == true ? length : period - offset)
                guard audible > 0 else { continue }
                var remaining = audible
                let lane = lanes.firstIndex { $0.end <= start + 1e-10 } ?? lanes.count
                if lane == lanes.count { lanes.append((0, [])) }
                if start > lanes[lane].end + 1e-10 {
                    var silence = gap()
                    silence["source_range"] = audioRange(0, start - lanes[lane].end)
                    lanes[lane].children.append(silence)
                }
                let authored = try JSONSerialization.jsonObject(with: JSONEncoder().encode(a))
                var meta: [String: Any] = ["audio": a.audio, "startTick": a.start, "track": index + 1, "settings": authored]
                if let gain = a.gain { meta["gain"] = gain }
                if let loop = a.loop { meta["loop"] = loop }
                var ref: [String: Any] = ["OTIO_SCHEMA": "MissingReference.1", "name": a.audio,
                                          "available_range": NSNull(), "available_image_bounds": NSNull(), "metadata": [String: Any]()]
                if let url = source?.url {
                    ref["OTIO_SCHEMA"] = "ExternalReference.1"
                    ref["target_url"] = url.absoluteString
                }
                if source != nil { ref["available_range"] = audioRange(0, period) }
                // OTIO has no portable loop flag. Each pass is a real trimmed
                // clip, including a short final pass at the picture out point.
                while remaining > 1e-10 {
                    guard lanes[lane].children.count < 100_000 else {
                        throw TrackError("Audio \(a.audio) has too many loop iterations for OTIO; render a longer source")
                    }
                    let duration = min(remaining, period - offset)
                    var sound = item("Clip.2", a.label)
                    sound["metadata"] = ["meridian": meta]
                    sound["source_range"] = audioRange(offset, duration)
                    sound["media_references"] = ["DEFAULT_MEDIA": ref]
                    sound["active_media_reference_key"] = "DEFAULT_MEDIA"
                    lanes[lane].children.append(sound)
                    remaining -= duration
                    offset = 0
                }
                lanes[lane].end = start + audible
            }
            for (i, lane) in lanes.enumerated() {
                var sound = item("Track.1", "A\(i + 1)")
                sound["kind"] = "Audio"
                sound["source_range"] = NSNull()
                sound["children"] = lane.children
                tracks.append(sound)
            }
        }
        var stack = item("Stack.1", "tracks")
        stack["source_range"] = NSNull()
        stack["children"] = tracks
        var metadata = ["fps": rate.numerator, "handles": conform.handles]
        if rate.denominator != 1 { metadata["fpsDenominator"] = rate.denominator }
        let timeline: [String: Any] = ["OTIO_SCHEMA": "Timeline.1", "name": conform.title,
                                       "metadata": ["meridian": metadata],
                                       "global_start_time": time(rate.hour), "tracks": stack]
        return try JSONSerialization.data(withJSONObject: timeline, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
