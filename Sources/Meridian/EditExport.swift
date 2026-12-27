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
            throw TrackError("CMX supports one sequence cut. Use OpenTimelineIO for movies and independent tracks, or supply a rendered reference for a flattened EDL.")
        }
        let fps = conform.pictureRate
        guard fps.supported else { throw TrackError("fps must be one of \(PictureRate.options)") }
        var cut = edit
        cut.pictureRate = fps
        let timeline = try cut.timeline(sequences)
        return try pictureEvents(timeline, sequences: sequences, conform: conform, moviePaths: [:])
    }

    static func pictureEvents(_ timeline: EditTimeline, sequences: [String: Cutscene],
                              conform: EditConform, moviePaths: [String: String]) throws -> [ConformEvent] {
        let fps = conform.pictureRate
        let grid = try exchangeGrid(fps)
        func frames(_ ticks: Int, _ what: @autoclosure () -> String) throws -> Int {
            guard let value = grid.boundary(ticks) else {
                throw TrackError("\(what()) is \(ticks) ticks, between frames at \(fps) fps; snap to the nearest frame (\(grid.tick(grid.frame(ticks))) ticks)")
            }
            return value
        }
        guard (0...216_000).contains(conform.handles) else { throw TrackError("handles must be 0...216000 ticks") }
        _ = try frames(conform.handles, "handles")
        if conform.sequenceMedia, !(0...9_999_999).contains(conform.firstFrame) {
            throw TrackError("firstFrame must be 0...9999999")
        }
        let events = try timeline.allSpans.map { span in
            let label = "clip \(span.index + 1) (\(span.clip.label))"
            let media: Range<Int>
            let path: String
            if let key = span.clip.video {
                guard let url = moviePaths[key] else { throw TrackError("\(label): missing video file '\(key)'") }
                path = url
                media = 0..<span.sequenceDuration
            } else {
                guard let sequence = sequences[span.clip.sequence] else { throw TrackError("\(label): no sequence") }
                if let name = span.clip.shot, let shot = sequence.shot(named: name) {
                    media = grid.padded(shot, handles: conform.handles, duration: sequence.duration)
                } else { media = 0..<sequence.duration }
                path = RenderJobItem(output: conform.media)
                    .naming(sequence: span.clip.sequence, shot: span.clip.shot ?? span.clip.sequence, edit: conform.title).output
            }
            let first = span.clip.video == nil && conform.sequenceMedia ? conform.firstFrame : 0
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
        try exchange(edit, game: game, assetRoot: assetRoot, conform: conform, format: .otio).data
    }

    /// An OpenTimelineIO timeline with rendered sources. Dissolves and fades
    /// are SMPTE dissolve transitions; a fade dissolves to or from a gap.
    public static func otio(_ edit: Edit, sequences: [String: Cutscene], conform: EditConform,
                            audioSource: (String) throws -> (clip: AudioClip, url: URL?)? = { _ in nil }) throws -> Data {
        try EditOTIO(edit, sequences: sequences, conform: conform).write(audioSource: audioSource).data
    }
}

extension EditOTIO {
    func write(audioSource: (String) throws -> (clip: AudioClip, url: URL?)?) throws -> EditExchangeFile {
        let rate = conform.pictureRate, fps = rate.value
        var warnings = self.warnings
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
            var available = range(e.mediaStart, e.mediaFrames)
            if let key = timeline.allSpans[e.clip].clip.video {
                // The last video sample can end between project frames.
                // Do not advertise a rounded-up extra handle for a real file.
                let duration = timeline.allSpans[e.clip].sequenceDuration
                if EditFrameGrid(rate).boundary(duration) == nil {
                    available["duration"] = ["OTIO_SCHEMA": "RationalTime.1", "rate": 60, "value": duration]
                }
                return ["OTIO_SCHEMA": "ExternalReference.1", "name": key, "target_url": e.path,
                        "available_range": available, "available_image_bounds": NSNull(), "metadata": ["meridian": ["video": key]]]
            }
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
        func pictureClip(_ e: ConformEvent) throws -> [String: Any] {
            var clip = item("Clip.2", e.name)
            var meta: [String: Any] = ["sequence": e.sequence, "shot": e.shot ?? NSNull(), "clip": e.clip + 1]
            let span = timeline.allSpans[e.clip]
            meta["settings"] = try Self.object(span.clip)
            if let key = span.clip.video { meta["video"] = key }
            else { meta["renderPath"] = e.path }
            if let placement = span.videoTrack {
                var transform = try Self.object(placement)
                transform["clip"] = nil
                meta["placement"] = transform
            }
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
            return clip
        }
        func embeddedSound(_ event: ConformEvent) -> Bool {
            let clip = timeline.allSpans[event.clip].clip
            guard let key = clip.video, clip.gain != 0 else { return false }
            return videos[key]?.hasAudio == true
        }
        func picture(_ events: [ConformEvent], linked: Bool = false) throws -> [[String: Any]] {
            var children = [[String: Any]]()
            var cursor = 0
            for e in events {
                if e.recordIn > cursor {
                    var space = gap()
                    space["source_range"] = range(0, e.recordIn - cursor)
                    children.append(space)
                }
                cursor = e.recordOut
                if let d = e.dissolve { children.append(transition(0, d, "dissolve")) }
                else if let f = e.fadeIn {
                    children.append(gap())
                    children.append(transition(0, f, "fadeIn"))
                }
                if linked && !embeddedSound(e) {
                    var silence = gap()
                    silence["source_range"] = range(0, e.recordOut - e.recordIn)
                    children.append(silence)
                } else {
                    children.append(try pictureClip(e))
                }
                if let f = e.fadeOut {
                    children.append(transition(f, 0, "fadeOut"))
                    children.append(gap())
                }
            }
            return children
        }
        var tracks = [[String: Any]]()
        let lanes = pictureLanes
        for (i, lane) in lanes.enumerated() {
            var track = item("Track.1", "V\(i + 1)")
            track["kind"] = "Video"
            track["source_range"] = NSNull()
            track["children"] = try picture(lane)
            tracks.append(track)
        }
        for (i, lane) in lanes.enumerated() where lane.contains(where: embeddedSound) {
            var track = item("Track.1", "V\(i + 1) sound")
            track["kind"] = "Audio"
            track["metadata"] = ["meridian": ["linkedPicture": i + 1]]
            track["source_range"] = NSNull()
            track["children"] = try picture(lane, linked: true)
            tracks.append(track)
        }
        if let audio = edit.audioTracks, !audio.isEmpty {
            let end = Double(rate.sample(frames)) / EditAudioMixer.sampleRate
            let editDuration = timeline.duration
            // A track is sequential. Fill silence with gaps and put simultaneous
            // sounds on separate tracks, reusing a lane once it is free.
            var lanes = [(end: Double, children: [[String: Any]])]()
            for (index, a) in audio.enumerated().sorted(by: { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }) {
                let source = try audioSource(a.audio)
                if source?.url == nil { warnings.append("Audio \(a.audio) has no file link. Relink the missing reference in the receiving editor.") }
                let resolved = try OTIOAudio(a, source: source?.clip, pictureTicks: editDuration, pictureSeconds: end, grid: EditFrameGrid(rate))
                guard !resolved.passes.isEmpty else {
                    warnings.append("Audio \(a.label) has no audible samples. Only the Meridian settings retain it.")
                    continue
                }
                let start = resolved.start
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
                if source != nil { ref["available_range"] = audioRange(0, resolved.period) }
                // OTIO has no portable loop flag. Each pass is a real trimmed
                // clip, including a short final pass at the picture out point.
                for pass in resolved.passes {
                    var sound = item("Clip.2", a.label)
                    sound["metadata"] = ["meridian": meta]
                    sound["source_range"] = audioRange(pass.offset, pass.duration)
                    sound["media_references"] = ["DEFAULT_MEDIA": ref]
                    sound["active_media_reference_key"] = "DEFAULT_MEDIA"
                    lanes[lane].children.append(sound)
                }
                lanes[lane].end = resolved.end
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
        var meta: [String: Any] = ["fps": conform.fps, "handles": conform.handles, "warnings": warnings]
        if rate.denominator != 1 { meta["fpsDenominator"] = rate.denominator }
        if edit.fps == nil { meta["defaultFPS"] = true }
        if edit.handles == nil { meta["defaultHandles"] = true }
        if conform.sequenceMedia { meta["firstFrame"] = conform.firstFrame }
        if let grade = edit.grade { meta["grade"] = try Self.object(grade) }
        if let overlays = edit.overlays { meta["overlays"] = try overlays.map(Self.object) }
        if let audio = edit.audioTracks { meta["audioTracks"] = try audio.map(Self.object) }
        if let mix = edit.audioMix { meta["audioMix"] = try Self.object(mix) }
        let document: [String: Any] = ["OTIO_SCHEMA": "Timeline.1", "name": conform.title,
                                       "metadata": ["meridian": meta], "global_start_time": time(rate.hour), "tracks": stack]
        let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return EditExchangeFile(data: data, events: events.count, frames: frames, warnings: warnings)
    }
}
