import Foundation

/// Counts describe the file actually written. In particular, a flattened
/// reference has one event and the picture out may be on an upper lane.
public struct EditExchangeFile: Sendable {
    public let data: Data
    public let events, frames: Int
    public let warnings: [String]
}

public enum EditExchangeFormat: Sendable {
    case otio
    case edl
    /// Link an existing full-length render, starting at source timecode zero.
    case referenceEDL(URL)
}

extension EditExport {
    /// One rate admission point for file exchange. Frame conversion and
    /// absolute boundary rounding belong to EditFrameGrid.
    static func exchangeGrid(_ fps: PictureRate) throws -> EditFrameGrid {
        guard fps.supported else { throw TrackError("fps must be one of \(PictureRate.options)") }
        return EditFrameGrid(fps)
    }

    /// Exchange never decodes or renders media. Only already registered
    /// sources and the supplied render pattern participate in the conform.
    public static func exchange(_ edit: Edit, game: Game, assetRoot: URL, conform: EditConform,
                                format: EditExchangeFormat) throws -> EditExchangeFile {
        var cut = edit
        cut.pictureRate = conform.pictureRate
        cut.handles = conform.handles
        if cut.clips.contains(where: { $0.isCompound || $0.masterAudio != nil }) {
            guard case .referenceEDL = format else {
                throw TrackError("Use a rendered reference EDL for nested cuts or linked master audio, or flatten and unlink before conforming.")
            }
        }
        let timeline = try cut.timeline(game.cutscenes, videos: game.videos, edits: game.edits)
        switch format {
        case .otio:
            let links = try movieLinks(cut, game: game, root: assetRoot)
            let plan = try EditOTIO(edit, sequences: game.cutscenes, conform: conform, timeline: timeline,
                                    videos: game.videos, moviePaths: links)
            return try plan.write { key in
                guard let clip = game.sound(key) else { throw TrackError("Missing audio asset '\(key)'") }
                return (clip, try fileLink(key, game: game, root: assetRoot))
            }
        case .edl:
            let text = try edl(cut, sequences: game.cutscenes, conform: conform)
            var warnings = ["CMX describes the primary picture cut only. Audio and compositing are excluded."]
            if cut.clips.contains(where: { $0.speedCurve != nil }) {
                warnings.append("CMX lists speed ramps in comments only. Use OTIO for the authored curve.")
            }
            return EditExchangeFile(data: Data(text.utf8), events: timeline.spans.count,
                                    frames: EditFrameGrid(conform.pictureRate).frame(timeline.duration), warnings: warnings)
        case .referenceEDL(let movie):
            let info = try movie.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard movie.isFileURL, FileManager.default.isReadableFile(atPath: movie.path),
                  info.isRegularFile == true, (info.fileSize ?? 0) > 0 else {
                throw TrackError("Choose an existing, nonempty rendered movie for the reference EDL")
            }
            guard let count = EditFrameGrid(conform.pictureRate).boundary(timeline.duration) else {
                throw TrackError("The edit ends between frames. Snap picture out before exporting a reference EDL.")
            }
            let rate = conform.pictureRate
            let out = rate.timecode(count), recordOut = rate.timecode(count + rate.hour)
            let title = conform.title.components(separatedBy: .newlines).joined(separator: " ")
            let text = """
            TITLE: \(title)
            FCM: \(rate.dropFrame ? "DROP FRAME" : "NON-DROP FRAME")

            001  AX       V     C        \(rate.timecode(0)) \(out) \(rate.timecode(rate.hour)) \(recordOut)
            * FROM CLIP NAME: \(title)
            * SOURCE FILE: \(movie.absoluteString)

            """
            let warning = "One flattened picture event links the supplied reference. Check its duration, fps and zero source timecode. Audio and editable layers are excluded."
            return EditExchangeFile(data: Data(text.utf8), events: 1, frames: count, warnings: [warning])
        }
    }

    static func fileLink(_ key: String, game: Game, root: URL) throws -> URL? {
        guard let asset = game.assets.files[key] else { return nil }
        let url = try SceneAsset.resolve(asset.path, root: root)
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw TrackError("Missing source '\(key)' at \(asset.path). Restore the file or relink the asset.")
        }
        return url
    }

    static func movieLinks(_ edit: Edit, game: Game, root: URL) throws -> [String: String] {
        var links = [String: String]()
        let videos = game.videos
        for picture in edit.pictureClips {
            guard let key = picture.video, links[key] == nil else { continue }
            guard videos[key] != nil, let url = try fileLink(key, game: game, root: root) else {
                throw TrackError("Missing video asset '\(key)'. Register or relink the movie before conforming.")
            }
            links[key] = url.absoluteString
        }
        return links
    }
}

/// The OTIO track stack is independent of the single-track CMX event list.
/// Shared frame boundaries, render paths and shot handles come from pictureEvents.
struct EditOTIO {
    let edit: Edit
    let conform: EditConform
    let timeline: EditTimeline
    let events: [ConformEvent]
    let frames: Int
    let videos: [String: VideoInfo]

    init(_ edit: Edit, sequences: [String: Cutscene], conform: EditConform, timeline: EditTimeline? = nil,
         videos: [String: VideoInfo] = [:], moviePaths: [String: String] = [:]) throws {
        var cut = edit
        cut.pictureRate = conform.pictureRate
        cut.handles = conform.handles
        let resolved = try timeline ?? cut.timeline(sequences, videos: videos)
        let picture = try EditExport.pictureEvents(resolved, sequences: sequences, conform: conform, moviePaths: moviePaths)
        self.edit = edit
        self.conform = conform
        self.timeline = resolved
        self.videos = videos
        events = picture
        frames = picture.map(\.recordOut).max() ?? 0
    }

    /// OTIO tracks cannot overlap their own children. Preserve the compositor's
    /// stable (track, authored index) order even when two items share a track.
    var pictureLanes: [[ConformEvent]] {
        var lanes = [Array(events.prefix(edit.clips.count))]
        var lastTrack = 0
        for span in timeline.videoSpans {
            guard let placement = span.videoTrack else { continue }
            let event = events[span.index]
            if lastTrack != placement.track || (lanes.last?.last?.recordOut ?? 0) > event.recordIn {
                lanes.append([])
            }
            lanes[lanes.count - 1].append(event)
            lastTrack = placement.track
        }
        return lanes
    }

    var warnings: [String] {
        var notes = [String]()
        if edit.videoTracks?.contains(where: { $0.position != nil || $0.opacity != nil || $0.scale != nil }) == true {
            notes.append("Position, opacity and scale use Meridian placement metadata. Other editors may show full-frame pictures.")
        }
        if edit.grade != nil || edit.pictureClips.contains(where: { $0.grade != nil }) || edit.overlays?.isEmpty == false {
            notes.append("Grades and overlays use Meridian metadata. Render a reference for the finished look.")
        }
        if events.contains(where: { $0.speedCurve != nil }) {
            notes.append("Speed ramps use a TimeEffect with a Meridian speedCurve. Readers without ramp support see the record duration only.")
        }
        if edit.audioMix != nil {
            notes.append("Mixer routing, automation and effects use Meridian metadata. Export a WAV to share the processed mix.")
        } else if edit.audioTracks?.isEmpty == false || edit.pictureClips.contains(where: { $0.gain != nil }) {
            notes.append("Audio gain, envelopes and fades use Meridian metadata. The timeline does not contain a rendered mix.")
        }
        if edit.pictureClips.contains(where: { $0.video == nil }) {
            notes.append("Sequence references point at the requested renders. Live scene sound is not exported as separate stems.")
        }
        return notes
    }

    static func object(_ value: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TrackError("Expected an object for Meridian OTIO metadata")
        }
        return object
    }
}
