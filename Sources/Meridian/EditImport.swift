import Foundation

/// A conform is validated before the caller names it or changes the scene.
public struct EditImport: Sendable {
    public let title: String
    public let edit: Edit
    public let warnings: [String]

    /// Import a flat OTIO stack against sources already registered in the project.
    /// A URL in the document never authorizes loading a new asset.
    public static func otio(_ data: Data, game: Game, assetRoot: URL) throws -> EditImport {
        let videos = game.videos
        let paths = game.assets.files.mapValues(\.path)
        let reader = OTIOReader(sequences: game.cutscenes, videos: videos, paths: paths, root: assetRoot,
                                sound: game.sound)
        let result = try reader.read(data)
        try result.edit.validate(name: "Imported timeline", sequences: game.cutscenes, assets: game.assets)
        return result
    }
}

typealias OTIOObject = [String: Any]

extension Dictionary where Key == String, Value == Any {
    var otioSchema: String { self["OTIO_SCHEMA"] as? String ?? "" }
    var meridian: OTIOObject { (self["metadata"] as? OTIOObject)?["meridian"] as? OTIOObject ?? [:] }
    var otioName: String { self["name"] as? String ?? otioSchema }

    func children() throws -> [OTIOObject] {
        guard let items = self["children"] as? [OTIOObject] else { throw TrackError("OTIO \(otioName) needs children") }
        return items
    }

    func reference() throws -> OTIOObject {
        if otioSchema == "Clip.1", let ref = self["media_reference"] as? OTIOObject { return ref }
        guard let refs = self["media_references"] as? [String: OTIOObject], refs.count == 1,
              let key = self["active_media_reference_key"] as? String, let ref = refs[key] else {
            throw TrackError("OTIO \(otioName) needs one active media reference")
        }
        return ref
    }

    func checkItem(effects: Bool = false, trimmed: Bool = true) throws {
        guard self["enabled"] as? Bool != false else { throw TrackError("Disabled OTIO item '\(otioName)' is unsupported") }
        if let raw = self["effects"] {
            guard let list = raw as? [OTIOObject], effects || list.isEmpty else {
                throw TrackError("Unsupported OTIO effects on '\(otioName)'")
            }
        }
        if !trimmed, let range = self["source_range"], !(range is NSNull) {
            throw TrackError("Trimmed tracks and stacks are unsupported (\(otioName))")
        }
    }
}

/// Read the actual tracks, gaps, references and ranges. The optional authored
/// clip settings recover source trims and effects which OTIO cannot express.
/// Check them against the resolved conform before accepting an edit.
struct OTIOReader {
    let sequences: [String: Cutscene]
    var videos: [String: VideoInfo] = [:]
    var paths: [String: String] = [:]
    var root: URL?
    var sound: (String) -> AudioClip? = { _ in nil }

    static func decode<T: Decodable>(_ value: Any?, as type: T.Type) throws -> T? {
        guard let value, !(value is NSNull) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed))
        } catch { throw TrackError("Invalid Meridian OTIO \(type) metadata: \(error)") }
    }

    static func value(_ time: Any?, rate: Double) throws -> Double {
        guard let time = time as? OTIOObject, time.otioSchema == "RationalTime.1",
              let n = time["value"] as? Double, let scale = time["rate"] as? Double, scale > 0 else {
            throw TrackError("Expected an OTIO RationalTime with a positive rate")
        }
        let value = n / scale * rate
        guard value.isFinite, (0...100_000_000).contains(value) else {
            throw TrackError("OTIO time is negative or outside the supported range")
        }
        return value
    }

    static func whole(_ time: Any?, rate: Double) throws -> Int {
        let n = try value(time, rate: rate)
        guard abs(n - n.rounded()) < 1e-6 else { throw TrackError("OTIO point \(n) is between frames at \(rate) fps") }
        return Int(n.rounded())
    }

    func read(_ data: Data) throws -> EditImport {
        guard let document = try JSONSerialization.jsonObject(with: data) as? OTIOObject,
              document.otioSchema == "Timeline.1", let stack = document["tracks"] as? OTIOObject,
              stack.otioSchema == "Stack.1" else { throw TrackError("Expected an OTIO Timeline.1 with a flat track stack") }
        try stack.checkItem(trimmed: false)
        let meta = document.meridian
        let tracks = try stack.children()
        let start = document["global_start_time"] as? OTIOObject
        let video = tracks.first { $0["kind"] as? String == "Video" }
        let range = (video?["children"] as? [OTIOObject])?.compactMap { $0["source_range"] as? OTIOObject }.first
        let pictureRate = (range?["duration"] as? OTIOObject)?["rate"] as? Double
        let fps: PictureRate
        if let numerator = meta["fps"] as? Int {
            fps = PictureRate(numerator, denominator: meta["fpsDenominator"] as? Int ?? 1)
        } else if let requested = (start?["rate"] as? Double) ?? pictureRate,
                  let supported = PictureRate.choices.first(where: { abs($0.value - requested) < 1e-6 }) {
            fps = supported
        } else {
            throw TrackError("OTIO needs a supported picture rate in global_start_time or meridian.fps")
        }
        let rate = fps.value
        let handles = meta["handles"] as? Int ?? 0
        guard (0...216_000).contains(handles) else { throw TrackError("Invalid OTIO shot handles") }
        let grid = try EditExport.exchangeGrid(fps)
        var notes = meta["warnings"] as? [String] ?? []
        if meta["fps"] == nil, start == nil {
            notes.append("No timeline rate was supplied. Used the first picture range at \(fps) fps.")
        }
        if let start, abs(try Self.value(start, rate: rate) - Double(fps.hour)) > 1e-6 {
            notes.append("Meridian starts record timecode at 01:00:00:00. Clip positions remain relative to timeline start.")
        }
        var picture = [[OTIOPicture]](), audio = [OTIOObject]()
        var linked = [Int: [OTIOPicture]]()
        var hasMarkers = (stack["markers"] as? [Any])?.isEmpty == false
        for track in tracks {
            guard track.otioSchema == "Track.1" else { throw TrackError("Unsupported OTIO stack item \(track.otioSchema)") }
            try track.checkItem(trimmed: false)
            let items = try track.children()
            hasMarkers = hasMarkers || ([track] + items).contains { ($0["markers"] as? [Any])?.isEmpty == false }
            switch track["kind"] as? String {
            case "Video":
                let lane = try OTIOPicture.read(items, rate: rate)
                guard !lane.isEmpty else { throw TrackError("Empty video track '\(track.otioName)' has no editable picture") }
                picture.append(lane)
            case "Audio":
                if let number = track.meridian["linkedPicture"] as? Int {
                    guard linked[number] == nil else { throw TrackError("Duplicate linked movie sound for V\(number)") }
                    linked[number] = try OTIOPicture.read(items, rate: rate, linked: true)
                } else { audio.append(track) }
            default: throw TrackError("Unsupported OTIO track kind on '\(track.otioName)'")
            }
        }
        if hasMarkers { notes.append("Timeline markers cannot be imported into Meridian edits.") }
        guard let primary = picture.first, picture.joined().count <= Edit.maximumClips else {
            throw TrackError("OTIO needs a primary video cut and up to \(Edit.maximumClips) pictures")
        }
        let defaultRate = fps == PictureRate(24) && meta["defaultFPS"] as? Bool == true
        let defaultHandles = handles == 0 && (meta["handles"] == nil || meta["defaultHandles"] as? Bool == true)
        var edit = Edit(clips: [], fps: defaultRate ? nil : fps.numerator, fpsDenominator: fps.denominator == 1 ? nil : fps.denominator, handles: defaultHandles ? nil : handles)
        edit.grade = try Self.decode(meta["grade"], as: CompositeStack.self)
        edit.overlays = try Self.decode(meta["overlays"], as: [EditOverlay].self)
        var placements = [(order: Int, video: EditVideoClip, item: OTIOPicture)]()
        var referenceFrames = [Int]()
        for (lane, clips) in picture.enumerated() {
            for item in clips {
                let clip = try source(item, grid: grid, handles: handles, warnings: &notes)
                let origin = try item.mediaStart(rate)
                if item.mediaSchema == "ImageSequenceReference.1" { referenceFrames.append(origin) }
                if lane == 0 {
                    guard item.metadata["placement"] == nil else { throw TrackError("An independent layer cannot replace the primary cut") }
                    edit.clips.append(clip)
                } else {
                    var placement = EditVideoClip(clip: clip, at: grid.tick(item.record.lowerBound), track: lane)
                    if var properties = item.metadata["placement"] as? OTIOObject {
                        properties["clip"] = try EditOTIO.object(clip)
                        guard let authored = try Self.decode(properties, as: EditVideoClip.self) else {
                            throw TrackError("Invalid placement for \(clip.label)")
                        }
                        placement = authored
                        placement.at = grid.tick(item.record.lowerBound)
                    }
                    placements.append((item.metadata["clip"] as? Int ?? placements.count, placement, item))
                }
            }
        }
        // Independent lanes are exported in stack order. Restore stable edit
        // indices as well, without allowing stale indices to invert that stack.
        let authored = placements.sorted { $0.order < $1.order }
        let zOrder = authored.sorted { ($0.video.track, $0.order) < ($1.video.track, $1.order) }
        guard Set(placements.map(\.order)).count == placements.count,
              zOrder.map(\.order) == placements.map(\.order) else {
            throw TrackError("OTIO track order conflicts with Meridian lane metadata. Remove stale placement and clip indices to import by track order.")
        }
        if !authored.isEmpty { edit.videoTracks = authored.map(\.video) }
        let resolved = try edit.timeline(sequences, videos: videos)
        let first = meta["firstFrame"] as? Int ?? referenceFrames.first ?? 0
        guard referenceFrames.allSatisfy({ $0 == first }) else { throw TrackError("Mixed image sequence first frames are unsupported") }
        let conform = EditConform(title: document.otioName, fps: fps.numerator, fpsDenominator: edit.fpsDenominator, handles: handles,
                                  media: referenceFrames.isEmpty ? "render.mov" : "render.####.exr", firstFrame: first)
        let moviePaths = paths.filter { videos[$0.key] != nil }
        let events = try EditExport.pictureEvents(resolved, sequences: sequences, conform: conform, moviePaths: moviePaths)
        for (item, event) in zip(primary + authored.map(\.item), events) {
            try item.verify(event, rate: rate)
        }
        for (lane, clips) in picture.enumerated() {
            let expected = clips.filter { item in
                guard let key = item.metadata["video"] as? String else { return false }
                let settings = item.metadata["settings"] as? OTIOObject
                return videos[key]?.hasAudio == true && settings?["gain"] as? Double != 0
            }
            let actual = linked.removeValue(forKey: lane + 1) ?? []
            guard expected.count == actual.count else { throw TrackError("Missing or changed linked movie audio on V\(lane + 1)") }
            for (video, sound) in zip(expected, actual) { try video.verifyLinked(sound) }
        }
        guard linked.isEmpty else { throw TrackError("Linked movie audio refers to a missing picture track") }
        edit.audioTracks = try readAudio(audio, metadata: meta, duration: resolved.duration, grid: grid, warnings: &notes)
        edit.audioMix = try Self.decode(meta["audioMix"], as: EditAudioMix.self)
        _ = try edit.timeline(sequences, videos: videos)
        return EditImport(title: document.otioName, edit: edit, warnings: notes)
    }

    /// Match only project registrations. Never open a path supplied by an OTIO reference.
    func asset(_ reference: OTIOObject, key: String?, movie: Bool, warnings: inout [String]) throws -> String {
        let kind = movie ? "video" : "audio"
        let target = reference["target_url"] as? String
        func matches(_ path: String) -> Bool {
            if target == path { return true }
            guard let root, let target, let url = URL(string: target), url.isFileURL else { return false }
            return url.standardizedFileURL == root.appendingPathComponent(path).standardizedFileURL
        }
        let name: String
        if let key { name = key }
        else {
            let candidates = paths.filter { matches($0.value) && (movie ? videos[$0.key] != nil : sound($0.key) != nil) }
            guard candidates.count == 1, let match = candidates.first else {
                throw TrackError("Missing or ambiguous registered \(kind) for \(target ?? reference.otioName). Register the source first.")
            }
            name = match.key
        }
        let registered = movie ? videos[name] != nil : sound(name) != nil
        guard registered else {
            throw TrackError("Missing \(kind) asset '\(name)'. Register or relink it before importing.")
        }
        if let path = paths[name] {
            if let root {
                let url = try SceneAsset.resolve(path, root: root)
                guard FileManager.default.isReadableFile(atPath: url.path) else {
                    throw TrackError("Missing \(kind) '\(name)' at \(path). Restore or relink the file.")
                }
            }
            if !matches(path) {
                guard let target, let url = URL(string: target), url.isFileURL, url.path.hasSuffix("/" + path) else {
                    throw TrackError("OTIO reference for '\(name)' differs from \(path). Relink the registered source first.")
                }
                warnings.append("Relinked \(name) to \(path) under the current project root.")
            }
        } else if movie || target != nil {
            throw TrackError("Missing file registration for \(kind) '\(name)'")
        }
        return name
    }
}
