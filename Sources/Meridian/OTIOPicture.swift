import Foundation

/// OTIO transitions straddle a cut without advancing the record cursor.
/// Meridian supports an outgoing tail or a fade through black, not a
/// centred dissolve or a nested, trimmed composition.
struct OTIOPicture {
    let item, reference: OTIOObject
    let record: Range<Int>
    let sourceIn: Int
    var fadeIn, fadeOut, dissolve: Int?
    var speed: Double?
    var ramp: Curve?

    var metadata: OTIOObject { item.meridian }
    var mediaSchema: String { reference.otioSchema }

    static func read(_ items: [OTIOObject], rate: Double, linked: Bool = false) throws -> [OTIOPicture] {
        var clips = [OTIOPicture]()
        var cursor = 0, fade: Int?, dissolve: Int?
        for (index, item) in items.enumerated() {
            try item.checkItem(effects: item.otioSchema.hasPrefix("Clip."))
            if item.otioSchema == "Transition.1" {
                guard index > 0, index + 1 < items.count, item["transition_type"] as? String == "SMPTE_Dissolve" else {
                    throw TrackError("Expected an SMPTE dissolve between two OTIO items")
                }
                let before = items[index - 1].otioSchema, after = items[index + 1].otioSchema
                let head = try OTIOReader.whole(item["in_offset"], rate: rate)
                let tail = try OTIOReader.whole(item["out_offset"], rate: rate)
                // On the linked track a silent picture is a real gap. It
                // still participates in the picture's one-sided dissolve.
                if linked, item.meridian["kind"] as? String == "dissolve", head == 0, tail > 0 {
                    if after.hasPrefix("Clip.") { dissolve = tail }
                } else if linked, before == "Gap.1", after == "Gap.1" {
                    continue
                } else if before == "Gap.1", after.hasPrefix("Clip."), head == 0, tail > 0 {
                    fade = tail
                } else if before.hasPrefix("Clip."), after == "Gap.1", head > 0, tail == 0, !clips.isEmpty {
                    clips[clips.count - 1].fadeOut = head
                } else if before.hasPrefix("Clip."), after.hasPrefix("Clip."), head == 0, tail > 0 {
                    dissolve = tail
                } else { throw TrackError("Unsupported OTIO transition '\(item.otioName)'. Use a one-sided dissolve or a fade to a gap.") }
                continue
            }
            guard let range = item["source_range"] as? OTIOObject, range.otioSchema == "TimeRange.1" else {
                throw TrackError("OTIO \(item.otioName) needs an explicit source_range")
            }
            let length = try OTIOReader.whole(range["duration"], rate: rate)
            guard Double(cursor + length) / rate <= 86_400 else { throw TrackError("Picture track exceeds 24 hours") }
            defer { cursor += length }
            if item.otioSchema == "Gap.1" { continue }
            guard ["Clip.1", "Clip.2"].contains(item.otioSchema), length > 0 else {
                throw TrackError("Unsupported OTIO item \(item.otioName) (\(item.otioSchema)) or zero duration")
            }
            let ref = try item.reference()
            guard ["ExternalReference.1", "ImageSequenceReference.1"].contains(ref.otioSchema) else {
                throw TrackError("Missing or unsupported picture reference '\(item.otioName)' (\(ref.otioSchema))")
            }
            let start = try OTIOReader.whole(range["start_time"], rate: rate)
            var picture = OTIOPicture(item: item, reference: ref, record: cursor..<(cursor + length),
                                      sourceIn: start, fadeIn: fade, dissolve: dissolve)
            for effect in item["effects"] as? [OTIOObject] ?? [] {
                try effect.checkItem()
                guard picture.speed == nil, picture.ramp == nil else { throw TrackError("Multiple effects on '\(item.otioName)'") }
                switch effect.otioSchema {
                case "LinearTimeWarp.1":
                    guard let speed = effect["time_scalar"] as? Double, EditClip.speedRange.contains(speed) else {
                        throw TrackError("Unsupported OTIO playback rate on '\(item.otioName)'")
                    }
                    picture.speed = speed
                case "TimeEffect.1" where effect["effect_name"] as? String == "TimeWarp":
                    guard let curve = try OTIOReader.decode(effect.meridian["speedCurve"], as: Curve.self) else {
                        throw TrackError("Missing Meridian speedCurve for '\(item.otioName)'")
                    }
                    picture.ramp = curve
                default: throw TrackError("Unsupported OTIO effect \(effect.otioSchema) on '\(item.otioName)'")
                }
            }
            clips.append(picture)
            fade = nil
            dissolve = nil
        }
        guard linked || (clips.last?.record.upperBound ?? 0) == cursor else { throw TrackError("Trailing video gaps are unsupported") }
        return clips
    }

    func mediaStart(_ rate: Double) throws -> Int {
        guard let available = reference["available_range"] as? OTIOObject else { return 0 }
        let first = try OTIOReader.whole(available["start_time"], rate: rate)
        let count = try OTIOReader.value(available["duration"], rate: rate)
        guard sourceIn >= first, Double(sourceIn - first) < count else { throw TrackError("Source in outside the available range for \(item.otioName)") }
        return first
    }

    func verify(_ event: ConformEvent, rate: Double) throws {
        let origin = try mediaStart(rate)
        let expectedIn = event.sourceIn - event.mediaStart + origin
        let expectedOut = event.sourceOut - event.mediaStart + origin
        guard record == (event.recordIn..<event.recordOut), sourceIn == expectedIn,
              event.dissolve == dissolve, event.fadeIn == fadeIn, event.fadeOut == fadeOut,
              event.speed == speed, event.speedCurve == ramp else {
            throw TrackError("OTIO timing or retime for '\(item.otioName)' conflicts with the registered source or authored settings")
        }
        if let out = metadata["sourceOut"] as? Int, expectedOut != out {
            throw TrackError("OTIO source out changed on retimed clip '\(item.otioName)'")
        }
        if let available = reference["available_range"] as? OTIOObject {
            let count = try OTIOReader.value(available["duration"], rate: rate)
            guard Double(expectedOut - origin) <= count + 1e-6 else { throw TrackError("Trim of '\(item.otioName)' exceeds available media") }
        }
    }

    func verifyLinked(_ sound: OTIOPicture) throws {
        let pictureSettings = try OTIOReader.decode(metadata["settings"], as: EditClip.self)
        let soundSettings = try OTIOReader.decode(sound.metadata["settings"], as: EditClip.self)
        guard record == sound.record, sourceIn == sound.sourceIn, fadeIn == sound.fadeIn, fadeOut == sound.fadeOut,
              dissolve == sound.dissolve, speed == sound.speed, ramp == sound.ramp,
              reference["target_url"] as? String == sound.reference["target_url"] as? String,
              metadata["clip"] as? Int == sound.metadata["clip"] as? Int,
              pictureSettings == soundSettings else {
            throw TrackError("Linked sound for '\(item.otioName)' was edited independently. Import it as a separate audio asset.")
        }
    }
}

extension OTIOReader {
    func source(_ item: OTIOPicture, grid: EditFrameGrid, handles: Int, warnings: inout [String]) throws -> EditClip {
        let metadata = item.metadata
        let settings = try Self.decode(metadata["settings"], as: EditClip.self)
        let sequence = metadata["sequence"] as? String ?? ""
        let shot = metadata["shot"] as? String
        var clip: EditClip
        var mediaStart = 0
        if !sequence.isEmpty {
            guard let source = sequences[sequence] else { throw TrackError("Missing sequence '\(sequence)' for OTIO picture \(item.item.otioName)") }
            if let shot {
                guard let resolved = source.shot(named: shot) else { throw TrackError("Missing shot '\(sequence)/\(shot)'") }
                let range = grid.padded(resolved, handles: handles, duration: source.duration)
                guard let start = grid.boundary(range.lowerBound) else { throw TrackError("Shot \(shot) starts between frames") }
                mediaStart = start
            }
            let pattern: String
            if item.mediaSchema == "ImageSequenceReference.1" {
                guard item.reference["frame_step"] as? Int == 1, item.reference["rate"] as? Double == Double(grid.fps),
                      let base = item.reference["target_url_base"] as? String,
                      let prefix = item.reference["name_prefix"] as? String, let suffix = item.reference["name_suffix"] as? String,
                      let padding = item.reference["frame_zero_padding"] as? Int, (1...32).contains(padding),
                      item.reference["start_frame"] as? Int == (try item.mediaStart(Double(grid.fps))) else {
                    throw TrackError("Image sequences need a matching available range, padding and unit frame steps at the timeline rate")
                }
                pattern = base + prefix + String(repeating: "#", count: padding) + suffix
            } else if let path = item.reference["target_url"] as? String, !path.isEmpty { pattern = path }
            else { throw TrackError("Missing render reference for sequence '\(sequence)'") }
            if let authored = metadata["renderPath"] as? String, authored != pattern {
                throw TrackError("OTIO render for '\(item.item.otioName)' changed. Restore \(authored) or update the sequence reference.")
            }
            clip = EditClip(sequence: sequence, shot: shot)
        } else {
            guard item.mediaSchema == "ExternalReference.1" else { throw TrackError("Image sequence needs a registered sequence key") }
            let key = try asset(item.reference, key: metadata["video"] as? String, movie: true, warnings: &warnings)
            clip = EditClip(video: key)
            if metadata["video"] == nil, videos[key]?.hasAudio == true {
                warnings.append("External picture '\(key)' has embedded sound. Meridian enables it with the movie. Check the mix for duplicate audio.")
            }
        }
        if let settings {
            guard settings.sequence == sequence, settings.video == clip.video, settings.shot == shot else {
                throw TrackError("OTIO source identity conflicts with the settings for '\(item.item.otioName)'")
            }
            clip = settings
        } else {
            // Plain ExternalReference cuts and earlier Meridian shot exports.
            // Reconstruct the source trim from actual OTIO times, never record ticks.
            let origin = try item.mediaStart(Double(grid.fps))
            let first = item.sourceIn - origin + mediaStart
            let last: Int
            if let out = metadata["sourceOut"] as? Int, (0...100_000_000).contains(out) {
                last = out - origin + mediaStart
            } else {
                guard item.ramp == nil, let offset = Int(exactly: Double(item.record.count) * (item.speed ?? 1)) else {
                    throw TrackError("Retime of '\(item.item.otioName)' needs an exact sourceOut")
                }
                last = first + offset
            }
            guard last > first else { throw TrackError("Invalid source range for \(item.item.otioName)") }
            if let shot, let resolved = sequences[sequence]?.shot(named: shot) {
                let head = first - grid.frame(resolved.start), tail = grid.frame(resolved.end) - last
                guard head >= 0, tail >= 0 else { throw TrackError("Trim is outside shot \(shot)") }
                clip.trimStart = head > 0 ? grid.tick(head) : nil
                clip.trimEnd = tail > 0 ? grid.tick(tail) : nil
            } else {
                clip.start = grid.tick(first)
                clip.end = grid.tick(last)
            }
            clip.speed = item.speed
            clip.speedCurve = item.ramp
        }
        if !item.item.otioName.isEmpty, item.item.otioName != clip.label { clip.name = item.item.otioName }
        clip.fadeIn = item.fadeIn.map(grid.tick)
        clip.fadeOut = item.fadeOut.map(grid.tick)
        clip.dissolve = item.dissolve.map(grid.tick)
        return clip
    }
}
