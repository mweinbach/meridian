import Foundation

/// Offsets are 60 Hz ticks from the start of a take (or pinned shot) at sync zero.
/// IDs belong to the group. Reordering takes never changes a switch or the master.
/// In a flattened audio link, offset is the signed difference between the two source clocks.
public struct EditAngle: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var sequence: String?
    public var shot: String?
    public var video: String?
    public var offset: Int

    public init(id: String, sequence: String, shot: String? = nil, offset: Int = 0) {
        self.id = id
        self.sequence = sequence
        self.shot = shot
        self.offset = offset
    }

    public init(id: String, video: String, offset: Int = 0) {
        self.id = id
        self.video = video
        self.offset = offset
    }

    var clip: EditClip {
        if let video { return EditClip(video: video) }
        return EditClip(sequence: sequence ?? "", shot: shot)
    }

    func bounds(_ sequences: [String: Cutscene], _ videos: [String: VideoInfo]) throws -> Range<Int> {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id.count <= 160,
              (-5_184_000...5_184_000).contains(offset) else { throw TrackError("Invalid angle ID or sync offset") }
        if let video {
            guard sequence == nil, shot == nil, let info = videos[video] else {
                throw TrackError("Angle \(id) needs a registered movie or a sequence and optional shot")
            }
            return 0..<info.ticks
        }
        guard let sequence, let take = sequences[sequence] else { throw TrackError("Missing sequence for angle \(id)") }
        if let shot {
            guard let pin = take.shot(named: shot) else { throw TrackError("Missing shot \(shot) for angle \(id)") }
            return pin.range
        }
        return 0..<take.duration
    }
}

public struct EditMulticam: Codable, Equatable, Sendable {
    public struct Switch: Codable, Equatable, Sendable {
        /// Group source tick, before trims. The first decision is always at zero.
        public var tick: Int
        public var angle: String

        public init(tick: Int, angle: String) {
            self.tick = tick
            self.angle = angle
        }
    }

    public var angles: [EditAngle]
    public var master: String
    public var switches: [Switch]

    public init(angles: [EditAngle], master: String, switches: [Switch]) {
        self.angles = angles
        self.master = master
        self.switches = switches
    }

    public func angle(at tick: Int) -> String? {
        switches.last { $0.tick <= tick }?.angle
    }

    /// Replace the decision at this point, keeping every subsequent cut.
    public mutating func switchAngle(to id: String, at tick: Int) throws {
        guard angles.contains(where: { $0.id == id }), tick >= 0 else { throw TrackError("Unknown angle or invalid switch time") }
        switches.removeAll { $0.tick == tick }
        let slot = switches.firstIndex { $0.tick > tick } ?? switches.count
        switches.insert(Switch(tick: tick, angle: id), at: slot)
    }

    /// Require coverage from every take, including angles not currently on air.
    func duration(_ sequences: [String: Cutscene], _ videos: [String: VideoInfo]) throws -> Int {
        guard (2...32).contains(angles.count), (1...Edit.maximumClips).contains(switches.count) else {
            throw TrackError("Multicam needs 2...32 angles and 1...\(Edit.maximumClips) switches")
        }
        let ids = Set(angles.map(\.id))
        guard ids.count == angles.count, ids.contains(master) else { throw TrackError("Give each angle a unique ID and select an existing audio master") }
        let length = try angles.map { angle in
            let bounds = try angle.bounds(sequences, videos)
            if angle.id == master, let key = angle.video, videos[key]?.hasAudio != true {
                throw TrackError("Movie \(key) has no linked sound. Select a take with sound as the audio master.")
            }
            guard (0..<bounds.count).contains(angle.offset) else { throw TrackError("Sync offset outside take \(angle.id)") }
            return bounds.count - angle.offset
        }.min() ?? 0
        var previous = -1
        for cut in switches {
            guard (previous >= 0 || cut.tick == 0), cut.tick > previous, cut.tick < length, ids.contains(cut.angle) else {
                throw TrackError("Multicam switches must start at zero and increase within the synchronized range, using known angles")
            }
            previous = cut.tick
        }
        return length
    }
}

extension EditClip {
    public init(nestedEdit: String, start: Int? = nil, end: Int? = nil) {
        self.nestedEdit = nestedEdit
        self.start = start
        self.end = end
    }

    public init(multicam: EditMulticam, start: Int? = nil, end: Int? = nil) {
        self.multicam = multicam
        self.start = start
        self.end = end
    }

    public var isCompound: Bool { nestedEdit != nil || multicam != nil }

    func validateCompound() throws {
        guard (nestedEdit == nil) != (multicam == nil), sequence.isEmpty, video == nil, shot == nil, masterAudio == nil,
              grade == nil, speed == nil, speedCurve == nil, dissolve == nil, fadeIn == nil, fadeOut == nil,
              gain == nil || multicam != nil else {
            throw TrackError("\(label) needs one group source and hard cuts. Apply retimes, transitions and grades to individual clips.")
        }
    }

    /// Keep shot pins, source look and linked sound even for a partial shot.
    func sliced(_ range: Range<Int>, within bounds: Range<Int>) -> EditClip {
        var copy = self
        copy.exactTicks = true
        copy.trimStart = nil
        copy.trimEnd = nil
        if shot != nil {
            if range.lowerBound > bounds.lowerBound { copy.trimStart = range.lowerBound - bounds.lowerBound }
            if range.upperBound < bounds.upperBound { copy.trimEnd = bounds.upperBound - range.upperBound }
        } else {
            copy.start = range.lowerBound
            copy.end = range.upperBound
        }
        return copy
    }
}

extension EditTimeline {
    /// Splitting a nest inside one take creates two slices, but no new sound cut.
    private static func continues(_ a: Span, _ b: Span) -> Bool {
        a.clip.exactTicks == true && b.clip.exactTicks == true && !a.isRetimed && !b.isRetimed
            && a.clip.masterAudio == nil && b.clip.masterAudio == nil
            && a.clip.dissolve == nil && b.clip.dissolve == nil && a.clip.fadeIn == nil && b.clip.fadeIn == nil
            && a.clip.fadeOut == nil && b.clip.fadeOut == nil && a.clip.gain == b.clip.gain
            && a.clip.sequence == b.clip.sequence && a.clip.video == b.clip.video && a.clip.shot == b.clip.shot
            && a.source.upperBound == b.source.lowerBound
    }

    /// Append one sound-only span for each continuous master run. A picture
    /// switch never restarts its simulation, reader, mix history or cut gain.
    static func linkMasters(in spans: inout [Span], primary: Int, sequences: [String: Cutscene],
                            videos: [String: VideoInfo]) throws -> [Int: Int] {
        var links = [Int: Int]()
        for i in 0..<spans.count {
            let span = spans[i]
            let master: EditAngle
            if let selected = span.clip.masterAudio {
                master = selected
            } else if i < primary, (i > 0 && continues(spans[i - 1], span))
                        || (i + 1 < primary && continues(span, spans[i + 1])) {
                if let key = span.clip.video {
                    guard videos[key]?.hasAudio == true else { continue }
                    master = EditAngle(id: "Source", video: key)
                } else {
                    master = EditAngle(id: "Source", sequence: span.clip.sequence, shot: span.clip.shot)
                }
            } else { continue }
            guard i < primary, !span.clip.isCompound, !span.isRetimed, span.clip.exactTicks == true,
                  span.clip.dissolve == nil, span.clip.fadeIn == nil, span.clip.fadeOut == nil else {
                throw TrackError("Linked master sound requires a normal-speed primary hard cut")
            }
            let bounds = try master.bounds(sequences, videos)
            if let key = master.video, videos[key]?.hasAudio != true {
                throw TrackError("Linked master movie \(key) has no sound")
            }
            // A flattened link stores a signed delta from picture source zero.
            let first = span.source.lowerBound + master.offset
            guard first >= bounds.lowerBound, first + span.length <= bounds.upperBound else {
                throw TrackError("Master \(master.id) does not cover \(span.clip.label)")
            }
            var start = first, record = span.record, index = spans.count
            if i > 0, let prior = links[i - 1] {
                let previous = spans[prior]
                if previous.source.upperBound == first, previous.clip.gain == span.clip.gain,
                   previous.clip.sequence == (master.sequence ?? ""), previous.clip.shot == master.shot,
                   previous.clip.video == master.video {
                    index = prior
                    start = previous.source.lowerBound
                    record = previous.record.lowerBound..<record.upperBound
                }
            }
            var sound = master.clip
            sound.gain = span.clip.gain
            let source = start..<(first + span.length)
            let duration = master.video.flatMap { videos[$0]?.ticks } ?? sequences[sound.sequence]?.duration ?? bounds.upperBound
            let linked = Span(index: index, clip: sound.sliced(source, within: bounds), source: source, record: record,
                              available: bounds, sequenceDuration: duration, speedRamp: nil, videoTrack: nil, grid: span.grid)
            if index == spans.count { spans.append(linked) } else { spans[index] = linked }
            links[i] = index
        }
        return links
    }
}

extension Edit {
    var hasChildren: Bool { clips.contains { $0.nestedEdit != nil } }

    func usesSequence(_ name: String) -> Bool {
        pictureClips.contains { clip in
            clip.sequence == name || clip.masterAudio?.sequence == name
                || clip.multicam?.angles.contains(where: { $0.sequence == name }) == true
        }
    }

    mutating func renameShot(_ old: String, to new: String, in sequence: String) {
        func renamed(_ clip: EditClip) -> EditClip {
            var result = clip
            if clip.sequence == sequence, clip.shot == old { result.shot = new }
            if clip.masterAudio?.sequence == sequence, clip.masterAudio?.shot == old { result.masterAudio?.shot = new }
            if var group = clip.multicam {
                for i in group.angles.indices where group.angles[i].sequence == sequence && group.angles[i].shot == old {
                    group.angles[i].shot = new
                }
                result.multicam = group
            }
            return result
        }
        clips = clips.map(renamed)
        for (i, lane) in (videoTracks ?? []).enumerated() { videoTracks?[i].clip = renamed(lane.clip) }
    }
}

extension Game {
    /// Check the proposed library before committing any mutation. A child can
    /// still play alone yet invalidate an ancestor's source range or depth.
    func replaceEdits(_ next: [String: Edit]) throws {
        guard next.count <= 256 else { throw TrackError("At most 256 edits") }
        for (key, cut) in next.sorted(by: { $0.key < $1.key }) where cut.hasChildren || cut != edits[key] {
            try cut.validate(name: key, sequences: cutscenes, assets: assets, edits: next)
        }
        edits = next
    }

    public func renameEdit(_ old: String, to new: String) throws {
        guard let value = edits[old], edits[new] == nil else { throw TrackError("Choose an existing edit and an unused new name") }
        var next = edits
        next[old] = nil
        next[new] = value
        for (name, cut) in next {
            for i in cut.clips.indices where cut.clips[i].nestedEdit == old {
                next[name]?.clips[i].nestedEdit = new
            }
        }
        try replaceEdits(next)
    }

    /// Validate a shot rename with its new pins. No intermediate removal can
    /// invalidate a parent that depends on this edit.
    package func setCutscene(_ sequence: Cutscene, named name: String, renamingShot rename: (old: String, new: String)) throws {
        let original = edits
        for key in original.keys where original[key]?.usesSequence(name) == true {
            edits[key]?.renameShot(rename.old, to: rename.new, in: name)
        }
        do { try setCutscene(sequence, named: name) }
        catch { edits = original; throw error }
    }
}
