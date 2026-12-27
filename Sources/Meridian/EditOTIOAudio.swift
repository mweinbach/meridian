import Foundation

/// OTIO has no portable loop switch. Both writing and conforming use these
/// audible passes, so removing or moving a loop in another editor is detected.
struct OTIOAudio {
    let period, start, end: Double
    let passes: [(offset: Double, duration: Double)]

    init(_ sound: EditAudioClip, source: AudioClip?, pictureTicks: Int, pictureSeconds: Double, grid: EditFrameGrid) throws {
        let trim = sound.trimStart ?? 0
        let length: Double
        if let source {
            length = EditAudioMixer.durationTicks(sound, clip: source, trim: trim, editDuration: pictureTicks, rate: grid.rate) / 60
        } else if let ticks = sound.duration, sound.loop != true {
            length = Double(grid.sample(at: grid.offset(sound.start, by: ticks)) - grid.sample(at: sound.start)) / EditAudioMixer.sampleRate
        } else {
            throw TrackError("Audio \(sound.audio) needs its source to resolve duration or looping")
        }
        let period = source?.duration ?? (trim + length)
        guard period > 0 else { throw TrackError("Audio \(sound.audio) has no samples") }
        let start = Double(EditAudioMixer.startSample(sound, rate: grid.rate)) / EditAudioMixer.sampleRate
        var offset = sound.loop == true ? trim.truncatingRemainder(dividingBy: period) : trim
        let audible = max(0, min(length, pictureSeconds - start, sound.loop == true ? length : period - offset))
        var remaining = audible
        var passes = [(offset: Double, duration: Double)]()
        while remaining > 1e-10 {
            guard passes.count < 100_000 else {
                throw TrackError("Audio \(sound.audio) has too many loop passes for OTIO. Render a longer source.")
            }
            let duration = min(remaining, period - offset)
            passes.append((offset, duration))
            remaining -= duration
            offset = 0
        }
        self.period = period
        self.start = start
        end = start + audible
        self.passes = passes
    }
}

extension OTIOReader {
    /// A Meridian audio item can expand to several OTIO passes. Reassemble
    /// only if the passes still match. Plain external cuts are separate voices.
    func readAudio(_ tracks: [OTIOObject], metadata: OTIOObject, duration: Int, grid: EditFrameGrid,
                   warnings: inout [String]) throws -> [EditAudioClip]? {
        let settings = try Self.decode(metadata["audioTracks"], as: [EditAudioClip].self)
        guard (settings?.count ?? 0) <= EditAudioClip.maximumCount else {
            throw TrackError("OTIO has more than \(EditAudioClip.maximumCount) authored audio items")
        }
        let end = Double(grid.sample(at: duration)) / EditAudioMixer.sampleRate
        // The exact picture edge can fall just beyond its rounded 48 kHz sample.
        let pictureOut = grid.boundary(duration).map { Double($0) / grid.rate.value } ?? end
        var plans = [OTIOAudio]()
        for (index, voice) in (settings ?? []).enumerated() {
            try voice.validate(index: index)
            guard let source = sound(voice.audio) else { throw TrackError("Missing audio asset '\(voice.audio)'. Register the sound before importing.") }
            plans.append(try OTIOAudio(voice, source: source, pictureTicks: duration, pictureSeconds: end, grid: grid))
        }
        var played = Array(repeating: 0, count: plans.count)
        var extras = [EditAudioClip]()
        // Sample comparisons allow only floating point conversion noise.
        func matches(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-8 }
        func pictureTick(_ seconds: Double) -> Int? {
            let frame = seconds * grid.rate.value
            let index = Int(frame.rounded())
            // OTIO can express the same edge in frames or whole audio samples.
            guard abs(frame - Double(index)) < 1e-6 ||
                matches(seconds, Double(grid.rate.sample(index)) / EditAudioMixer.sampleRate) else { return nil }
            return grid.tick(index)
        }
        func ticks(_ seconds: Double) throws -> Int {
            let at = seconds * 60
            guard abs(at - at.rounded()) < 1e-6 else { throw TrackError("OTIO audio placement or duration is between edit ticks") }
            return Int(at.rounded())
        }
        for track in tracks {
            var cursor = 0.0
            for child in try track.children() {
                try child.checkItem()
                guard let range = child["source_range"] as? OTIOObject else {
                    throw TrackError("Unsupported audio item \(child.otioName). Audio transitions and nested tracks require a mixdown.")
                }
                let length = try Self.value(range["duration"], rate: 1)
                defer { cursor += length }
                if child.otioSchema == "Gap.1" { continue }
                guard ["Clip.1", "Clip.2"].contains(child.otioSchema), length > 0 else {
                    throw TrackError("Unsupported or empty audio item '\(child.otioName)'")
                }
                let ref = try child.reference()
                guard ["ExternalReference.1", "MissingReference.1"].contains(ref.otioSchema) else {
                    throw TrackError("Unsupported audio reference \(ref.otioSchema)")
                }
                let meta = child.meridian
                let key = try asset(ref, key: meta["audio"] as? String, movie: false, warnings: &warnings)
                let offset = try Self.value(range["start_time"], rate: 1)
                if let settings, let number = meta["track"] as? Int {
                    guard number > 0, number <= settings.count else { throw TrackError("Invalid audio clip index \(number)") }
                    let index = number - 1, plan = plans[index], voice = settings[index]
                    guard key == voice.audio, plan.passes.indices.contains(played[index]),
                          try Self.decode(meta["settings"], as: EditAudioClip.self) == voice else {
                        throw TrackError("OTIO sound '\(key)' conflicts with the Meridian mix settings")
                    }
                    let pass = plan.passes[played[index]]
                    let elapsed = played[index] == 0 ? 0 : Double(played[index]) * plan.period - plan.passes[0].offset
                    guard matches(cursor, plan.start + elapsed), matches(offset, pass.offset), matches(length, pass.duration) else {
                        throw TrackError("OTIO timing of '\(key)' differs from its loop, trim or gain settings. Import discrete clips without the Meridian audio metadata.")
                    }
                    played[index] += 1
                } else {
                    let out = cursor + length
                    guard let source = sound(key), offset + length <= source.duration + 1e-8,
                          out <= max(end, pictureOut) + 1e-8 else { throw TrackError("Audio '\(key)' exceeds its source or picture out") }
                    let start, span: Int
                    if let first = pictureTick(cursor), let last = pictureTick(out) {
                        start = first
                        span = grid.duration(from: first, to: last)
                    } else {
                        start = try ticks(cursor)
                        span = try ticks(length)
                    }
                    var voice = EditAudioClip(audio: key, start: start, trimStart: offset, duration: span)
                    if let legacy = try Self.decode(meta["settings"], as: EditAudioClip.self) {
                        guard legacy.loop != true, legacy.audio == key, legacy.start == voice.start else {
                            throw TrackError("Cannot resolve the original audio passes of '\(key)' without timeline settings")
                        }
                        voice = legacy
                    }
                    extras.append(voice)
                }
            }
        }
        for (plan, count) in zip(plans, played) where plan.passes.count != count {
            throw TrackError("Missing OTIO audio clips. The audible passes no longer match the mix settings.")
        }
        if settings == nil, extras.isEmpty { return nil }
        return (settings ?? []) + extras
    }
}
