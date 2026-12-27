import Foundation

/// One event of an edit: a shot or tick range of a sequence, trimmed, with
/// an optional transition in, fades, speed factor and per-clip grade. Times are 60 Hz ticks.
public struct EditClip: Codable, Equatable, Sendable {
    public static let speedRange: ClosedRange<Double> = 0.1...16.0
    public var name: String?
    private var sequenceKey: String?
    public var sequence: String {
        get { sequenceKey ?? "" }
        set { sequenceKey = newValue }
    }
    /// A registered movie instead of a sequence. Its first video sample is source tick zero.
    public var video: String?
    /// Named primary cut or synchronized camera set, mutually exclusive with sequence and video.
    public var nestedEdit: String?
    public var multicam: EditMulticam?
    /// Flattened switches keep a sound source locked to picture source time.
    public var masterAudio: EditAngle?
    /// A slice of an already resolved 60 Hz timeline must keep its exact tick boundaries.
    public var exactTicks: Bool?
    /// Linear gain of linked source sound, including embedded movie audio. Zero mutes.
    public var gain: Float?
    /// A shot of the sequence. Its camera and look hold through trims and transitions.
    public var shot: String?
    /// Source range in sequence ticks when there is no shot, default the whole sequence.
    public var start, end: Int?
    /// Ticks removed from the head and tail of the shot or range.
    public var trimStart, trimEnd: Int?
    /// Cross-dissolve from the previous clip, which plays on past its out point.
    public var dissolve: Int?
    /// Fade from black at the head and to black at the tail.
    public var fadeIn, fadeOut: Int?
    /// Playback speed multiplier in 0.1...16.0; nil means 1.0. Mutually exclusive with `speedCurve`.
    public var speed: Double?
    /// Optional speed ramp curve over clip-local record ticks in 0.1...16.0; mutually exclusive with `speed`.
    public var speedCurve: Curve?
    /// Optional per-clip compositing and color grading stack applied before blending.
    public var grade: CompositeStack?

    public init(sequence: String, shot: String? = nil, start: Int? = nil, end: Int? = nil,
                speed: Double? = nil, speedCurve: Curve? = nil, grade: CompositeStack? = nil) {
        self.sequenceKey = sequence
        self.shot = shot
        self.start = start
        self.end = end
        self.speed = speed
        self.speedCurve = speedCurve
        self.grade = grade
    }

    public init(video: String, start: Int? = nil, end: Int? = nil, speed: Double? = nil, gain: Float? = nil) {
        self.video = video
        self.start = start
        self.end = end
        self.speed = speed
        self.gain = gain
    }

    enum CodingKeys: String, CodingKey {
        case nestedEdit, multicam, masterAudio, exactTicks
        case sequenceKey = "sequence", video, gain, name, shot, start, end, trimStart, trimEnd
        case dissolve, fadeIn, fadeOut, speed, speedCurve, grade
    }

    public var label: String {
        if let name { return name }
        if let nestedEdit { return nestedEdit }
        if multicam != nil { return "Multicam" }
        return video ?? shot ?? sequence
    }
    public var effectiveSpeed: Double { speed ?? 1.0 }
}

/// Anchor point of an edit overlay relative to its normalized position.
public enum EditOverlayAnchor: String, Codable, CaseIterable, Sendable {
    case center, topLeft, topRight, bottomLeft, bottomRight
}

/// Kind of display overlay drawn on top of an edit's graded picture.
public enum EditOverlayKind: String, Codable, CaseIterable, Sendable {
    case text, image
}

/// A timed text title or image graphic composited over an edit in display space.
public struct EditOverlay: Codable, Equatable, Sendable {
    public static let maximumCount = 128
    public static let maximumTextLength = 500
    public static let fontSizeRange: ClosedRange<Float> = 8...256
    public static let paddingRange: ClosedRange<Float> = 0...64
    public static let scaleRange: ClosedRange<Float> = 0.01...4.0
    public static let trackRange: ClosedRange<Int> = 0...63

    public var name: String?
    public var kind: EditOverlayKind
    /// First record tick and length in 60 Hz record ticks.
    public var start: Int
    public var duration: Int
    /// Optional z-order lane in 0...63; higher tracks draw over lower tracks. Nil means 0.
    public var track: Int? = nil
    public var fadeIn: Int?
    public var fadeOut: Int?
    /// Peak opacity in 0...1, default 1.0.
    public var opacity: Float?
    /// Normalized [x, y] position in 0...1 (top-left origin).
    public var position: [Float]?
    public var anchor: EditOverlayAnchor?
    /// Text overlay properties (used when `kind == .text`).
    public var text: String?
    /// Font height in pixels at a 1080p reference height, scaled with frame height.
    public var fontSize: Float?
    /// sRGB text color in 0...1, default white.
    public var color: V3?
    /// Optional sRGB background pill tint in 0...1.
    public var background: V3?
    /// Background pill opacity in 0...1, default 0.0.
    public var backgroundOpacity: Float?
    /// Padding around text at a 1080p reference height in 0...64, default 0.
    public var padding: Float?
    /// Image overlay properties (used when `kind == .image`).
    public var texture: String?
    /// Height of the image as a fraction of frame height in 0.01...4.0, default 0.25.
    public var scale: Float?

    public init(kind: EditOverlayKind, start: Int, duration: Int, name: String? = nil,
                text: String? = nil, texture: String? = nil, track: Int? = nil) {
        self.kind = kind
        self.start = start
        self.duration = duration
        self.name = name
        self.text = text
        self.texture = texture
        self.track = track
    }

    public var label: String {
        if let name, !name.isEmpty { return name }
        switch kind {
        case .text: return text?.split(separator: "\n").first.map(String.init) ?? "Text"
        case .image: return texture ?? "Image"
        }
    }

    public var effectiveOpacity: Float { opacity ?? 1.0 }
    public var effectiveTrack: Int { track ?? 0 }
    public var effectiveAnchor: EditOverlayAnchor { anchor ?? .center }
    public var effectiveFontSize: Float { fontSize ?? 48.0 }
    public var effectiveColor: V3 { color ?? V3(1, 1, 1) }
    public var effectiveBackground: V3 { background ?? .zero }
    public var effectiveBackgroundOpacity: Float { backgroundOpacity ?? 0.0 }
    public var effectivePadding: Float { padding ?? 0.0 }
    public var effectiveScale: Float { scale ?? 0.25 }
    public var effectivePosition: V2 {
        if let position, position.count == 2 { return V2(position[0], position[1]) }
        return kind == .text ? V2(0.5, 0.85) : V2(0.5, 0.5)
    }

    /// Effective opacity including fade-in and fade-out at a 60 Hz record tick.
    public func opacity(at tick: Int) -> Float {
        guard tick >= start, tick < start + duration else { return 0 }
        let local = Double(tick - start) + 0.5
        var gain = Double(effectiveOpacity)
        if let fi = fadeIn, fi > 0 { gain *= min(1, max(0, local / Double(fi))) }
        if let fo = fadeOut, fo > 0 { gain *= min(1, max(0, (Double(duration) - local) / Double(fo))) }
        return Float(gain)
    }

    func validate(index: Int, assets: Assets? = nil) throws {
        func fail(_ message: String) -> TrackError { TrackError("overlay \(index + 1) (\(label)): \(message)") }
        guard name.map({ !$0.isEmpty && $0.count <= 160 }) != false else { throw fail("names are 1...160 characters") }
        guard (0...5_184_000).contains(start) else { throw fail("start must be 0...5184000 ticks") }
        guard (1...5_184_000).contains(duration) else { throw fail("duration must be 1...5184000 ticks") }
        if let track {
            guard Self.trackRange.contains(track) else {
                throw fail("track must be \(Self.trackRange.lowerBound)...\(Self.trackRange.upperBound)")
            }
        }
        let fi = fadeIn ?? 0, fo = fadeOut ?? 0
        guard fi >= 0, fo >= 0 else { throw fail("fadeIn and fadeOut must be >= 0") }
        guard fi + fo <= duration else { throw fail("fadeIn + fadeOut (\(fi + fo)) exceeds duration (\(duration))") }
        if let opacity {
            guard opacity.isFinite, (0...1).contains(opacity) else { throw fail("opacity must be finite in 0...1") }
        }
        if let position {
            guard position.count == 2, position.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
                throw fail("position must be [x, y] with finite values in 0...1")
            }
        }
        func checkColor(_ c: V3, _ field: String) throws {
            guard c.x.isFinite && c.y.isFinite && c.z.isFinite
                && (0...1).contains(c.x) && (0...1).contains(c.y) && (0...1).contains(c.z) else {
                throw fail("\(field) must be [r, g, b] with finite values in 0...1")
            }
        }
        switch kind {
        case .text:
            guard let text, (1...Self.maximumTextLength).contains(text.count) else {
                throw fail("text overlay requires text of 1...\(Self.maximumTextLength) characters")
            }
            guard texture == nil && scale == nil else { throw fail("text overlay cannot set texture or scale") }
            if let fontSize {
                guard fontSize.isFinite, Self.fontSizeRange.contains(fontSize) else {
                    throw fail("fontSize must be finite in 8...256")
                }
            }
            if let color { try checkColor(color, "color") }
            if let background { try checkColor(background, "background") }
            if let backgroundOpacity {
                guard backgroundOpacity.isFinite, (0...1).contains(backgroundOpacity) else {
                    throw fail("backgroundOpacity must be finite in 0...1")
                }
            }
            if let padding {
                guard padding.isFinite, Self.paddingRange.contains(padding) else {
                    throw fail("padding must be finite in 0...64")
                }
            }
        case .image:
            guard let texture, !texture.isEmpty else { throw fail("image overlay requires a nonempty texture key") }
            guard text == nil && fontSize == nil && color == nil && background == nil && backgroundOpacity == nil && padding == nil else {
                throw fail("image overlay cannot set text fields")
            }
            if let scale {
                guard scale.isFinite, Self.scaleRange.contains(scale) else {
                    throw fail("scale must be finite in 0.01...4.0")
                }
            }
            if let assets, assets.textures[texture] == nil {
                throw fail("no texture asset named \(texture)")
            }
        }
    }
}

/// An extra audio clip placed on the edit's record timeline (music bed, voiceover or SFX).
public struct EditAudioClip: Codable, Equatable, Sendable {
    public static let maximumCount = 64
    public static let gainRange: ClosedRange<Float> = 0...4.0

    public var name: String?
    /// Registered sound asset key in `Game`.
    public var audio: String
    /// Start position in 60 Hz record ticks.
    public var start: Int
    /// Offset into the source audio clip in seconds, default 0.
    public var trimStart: Double?
    /// Length in 60 Hz record ticks; nil uses the remainder of the clip (or the edit end when looping).
    public var duration: Int?
    public var fadeIn: Int?
    public var fadeOut: Int?
    /// Base linear gain multiplier in 0...4, default 1.0.
    public var gain: Float?
    /// Optional curve evaluated over clip-local ticks 0...duration multiplying `gain`, clamped 0...4.
    public var gainCurve: Curve?
    /// Stereo balance (-1 left, +1 right). The optional curve adds a clip-local offset.
    public var pan: Float?
    public var panCurve: Curve?
    /// Destination and optional second, post-fader feed. Nil follows the edit's default bus.
    public var bus: String?
    public var send: EditAudioSend?
    /// Wrap to the start of the source clip when reaching its end, default false.
    public var loop: Bool?

    public init(audio: String, start: Int, name: String? = nil, trimStart: Double? = nil,
                duration: Int? = nil, fadeIn: Int? = nil, fadeOut: Int? = nil,
                gain: Float? = nil, gainCurve: Curve? = nil, loop: Bool? = nil,
                pan: Float? = nil, panCurve: Curve? = nil, bus: String? = nil, send: EditAudioSend? = nil) {
        self.audio = audio
        self.start = start
        self.name = name
        self.trimStart = trimStart
        self.duration = duration
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.gain = gain
        self.gainCurve = gainCurve
        self.loop = loop
        self.pan = pan
        self.panCurve = panCurve
        self.bus = bus
        self.send = send
    }

    public var label: String { (name?.isEmpty == false ? name! : audio) }

    func validate(index: Int, assets: Assets? = nil) throws {
        func fail(_ message: String) -> TrackError { TrackError("audioTrack \(index + 1) (\(label)): \(message)") }
        guard name.map({ !$0.isEmpty && $0.count <= 160 }) != false else { throw fail("names are 1...160 characters") }
        guard !audio.isEmpty else { throw fail("audio must be a nonempty sound asset key") }
        guard (0...5_184_000).contains(start) else { throw fail("start must be 0...5184000 ticks") }
        if let trimStart {
            guard trimStart.isFinite, trimStart >= 0, trimStart <= 86_400 else {
                throw fail("trimStart must be finite and >= 0 seconds")
            }
        }
        if let duration {
            guard (1...5_184_000).contains(duration) else { throw fail("duration must be 1...5184000 ticks") }
        }
        let fi = fadeIn ?? 0, fo = fadeOut ?? 0
        guard fi >= 0, fo >= 0, fi <= 5_184_000, fo <= 5_184_000 else {
            throw fail("fadeIn and fadeOut must be 0...5184000 ticks")
        }
        if let duration, fi + fo > duration {
            throw fail("fadeIn + fadeOut (\(fi + fo)) exceeds duration (\(duration))")
        }
        if let gain {
            guard gain.isFinite, Self.gainRange.contains(gain) else { throw fail("gain must be finite in 0...4") }
        }
        if let gainCurve, let problem = gainCurve.problem {
            throw fail("gainCurve: \(problem)")
        }
        if let pan, !(-1...1).contains(pan) { throw fail("pan must be in -1...1") }
        if let problem = panCurve?.problem { throw fail("panCurve: \(problem)") }
        if let assets, assets.sounds[audio] == nil {
            throw fail("no audio asset named \(audio)")
        }
    }
}

/// A named cut of sequences and shots stored with the scene.
public struct Edit: Codable, Equatable, Sendable {
    public static let maximumClips = 1024
    public var clips: [EditClip]
    /// Conform frame rate for EDL and OpenTimelineIO, default 24.
    public var fps: Int?
    /// For fractional rates fps is the numerator, e.g. 30000 with denominator 1001.
    public var fpsDenominator: Int?
    public var pictureRate: PictureRate {
        get { PictureRate(fps ?? 24, denominator: fpsDenominator ?? 1) }
        set {
            fps = newValue.numerator
            fpsDenominator = newValue.denominator == 1 ? nil : newValue.denominator
        }
    }
    /// Extra source ticks rendered around every shot for conforming, default 0.
    public var handles: Int?
    /// Optional master compositing grade applied once after clip blending and before overlays.
    public var grade: CompositeStack?
    /// Timed text and image overlays composited on top of the graded picture.
    public var overlays: [EditOverlay]?
    /// Extra audio clips mixed into the edit's stereo 48 kHz soundtrack.
    public var audioTracks: [EditAudioClip]?
    /// Nil keeps the original direct sum and soft knee for existing cuts.
    public var audioMix: EditAudioMix?
    /// Independently placed picture clips, composited over the primary cut in lane order.
    public var videoTracks: [EditVideoClip]?

    /// All referenced sources, in stable clip-index order independent of z order.
    public var pictureClips: [EditClip] { clips + (videoTracks ?? []).map(\.clip) }

    public init(clips: [EditClip], fps: Int? = nil, fpsDenominator: Int? = nil, handles: Int? = nil,
                grade: CompositeStack? = nil, overlays: [EditOverlay]? = nil,
                audioTracks: [EditAudioClip]? = nil, videoTracks: [EditVideoClip]? = nil,
                audioMix: EditAudioMix? = nil) {
        self.clips = clips
        self.fps = fps
        self.fpsDenominator = fpsDenominator
        self.handles = handles
        self.grade = grade
        self.overlays = overlays
        self.audioTracks = audioTracks
        self.audioMix = audioMix
        self.videoTracks = videoTracks
    }

    enum CodingKeys: String, CodingKey {
        case clips, fps, fpsDenominator, handles, grade, overlays, audioTracks, videoTracks, audioMix
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clips, forKey: .clips)
        try c.encodeIfPresent(fps, forKey: .fps)
        try c.encodeIfPresent(fpsDenominator, forKey: .fpsDenominator)
        try c.encodeIfPresent(handles, forKey: .handles)
        try c.encodeIfPresent(grade, forKey: .grade)
        if let overlays, !overlays.isEmpty { try c.encode(overlays, forKey: .overlays) }
        if let audioTracks, !audioTracks.isEmpty { try c.encode(audioTracks, forKey: .audioTracks) }
        try c.encodeIfPresent(audioMix, forKey: .audioMix)
        if let videoTracks, !videoTracks.isEmpty { try c.encode(videoTracks, forKey: .videoTracks) }
    }

    /// Every shot of a sequence in order, or the whole sequence when it has none.
    public static func shots(of sequence: String, in timeline: Cutscene) -> Edit {
        guard let shots = timeline.shots, !shots.isEmpty else { return Edit(clips: [EditClip(sequence: sequence)]) }
        return Edit(clips: shots.map { EditClip(sequence: sequence, shot: $0.name) })
    }

    public func timeline(_ sequences: [String: Cutscene], videos: [String: VideoInfo] = [:],
                         edits: [String: Edit] = [:]) throws -> EditTimeline {
        try resolved(sequences, videos: videos, edits: edits).timeline
    }

    func validate(name: String, sequences: [String: Cutscene], assets: Assets? = nil, edits: [String: Edit] = [:]) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 160 else {
            throw TrackError("An edit needs a nonblank name of up to 160 characters")
        }
        do {
            _ = try timeline(sequences, videos: assets?.videos.mapValues(\.info) ?? [:], edits: edits)
            if let assets {
                for (i, overlay) in (overlays ?? []).enumerated() { try overlay.validate(index: i, assets: assets) }
                for (i, track) in (audioTracks ?? []).enumerated() { try track.validate(index: i, assets: assets) }
            }
        } catch let error as TrackError {
            throw TrackError("Edit \(name): \(error.message)")
        }
    }
}

/// An edit resolved against its sequences: where each clip sits on the record
/// timeline and which source ticks it plays.
public struct EditTimeline: Sendable {
    public struct Span: Sendable, Equatable {
        public let index: Int
        public let clip: EditClip
        /// Sequence ticks shown, and the edit ticks they occupy.
        public let source, record: Range<Int>
        /// The shot's full range, or the clip's untrimmed range.
        public let available: Range<Int>
        public let sequenceDuration: Int
        /// Integrated time-warp lookup table when `clip.speedCurve` is set; nil otherwise.
        public let speedRamp: EditSpeedRamp?
        public let videoTrack: EditVideoClip?
        public var length: Int { record.count }
        public var isRetimed: Bool { clip.speed != nil || speedRamp != nil }

        let grid: EditFrameGrid
        // Resolve transition durations in the phase of the record cut. A
        // single film frame can take two or three simulation ticks.
        package var dissolveTicks: Int? { clip.dissolve.map { grid.offset(record.lowerBound, by: $0) - record.lowerBound } }
        package var fadeInTicks: Int? { clip.fadeIn.map { grid.offset(record.lowerBound, by: $0) - record.lowerBound } }
        package var fadeOutTicks: Int? { clip.fadeOut.map { record.upperBound - grid.offset(record.upperBound, by: -$0) } }

        func sourceTail(for transition: Int) -> Int {
            let needed = EditTimeline.sourceTail(recordTicks: transition, speed: clip.speed, ramp: speedRamp)
            return grid.offset(source.upperBound, by: needed) - source.upperBound
        }
    }

    /// One source visible at an edit tick. Weights already include fades.
    public struct Layer: Sendable, Equatable {
        public let clip: Int
        public let tick: Int
        /// Exact fractional source tick for retimed clips (equals `Double(tick)` at speed 1).
        public let sourceTick: Double
        public let weight: Double

        public init(clip: Int, tick: Int, sourceTick: Double? = nil, weight: Double) {
            self.clip = clip
            self.tick = tick
            self.sourceTick = sourceTick ?? Double(tick)
            self.weight = weight
        }
    }

    /// Primary cut only, used for edge drags, conform and cross-dissolve neighbours.
    public let spans: [Span]
    /// Picture spans followed by continuous sound-only sources, indexed by layer or voice.
    public let allSpans: [Span]
    public let videoSpans: [Span]
    private let soundLinks: [Int: Int]
    let simulationStarts: [Span]
    public let duration: Int

    init(_ edit: Edit, sequences: [String: Cutscene], videos: [String: VideoInfo],
         compoundDurations: [Int: Int] = [:]) throws {
        let tracks = edit.videoTracks ?? []
        guard !edit.clips.isEmpty, edit.clips.count + tracks.count <= Edit.maximumClips else { throw TrackError("An edit needs 1...\(Edit.maximumClips) clips") }
        guard edit.fpsDenominator == nil || edit.fps != nil else { throw TrackError("fpsDenominator needs an explicit fps numerator") }
        guard edit.pictureRate.supported else { throw TrackError("fps must be one of \(PictureRate.options)") }
        guard (0...216_000).contains(edit.handles ?? 0) else { throw TrackError("handles must be 0...216000 ticks") }
        if let grade = edit.grade {
            do { try grade.validate() } catch let error as CompositeError { throw TrackError("grade: \(error.message)") }
        }
        if let overlays = edit.overlays {
            guard overlays.count <= EditOverlay.maximumCount else {
                throw TrackError("An edit can have at most \(EditOverlay.maximumCount) overlays")
            }
            for (i, overlay) in overlays.enumerated() { try overlay.validate(index: i) }
        }
        if let audioTracks = edit.audioTracks {
            guard audioTracks.count <= EditAudioClip.maximumCount else {
                throw TrackError("An edit can have at most \(EditAudioClip.maximumCount) audio tracks")
            }
            for (i, track) in audioTracks.enumerated() { try track.validate(index: i) }
        }
        try edit.audioMix?.validate(tracks: edit.audioTracks ?? [])
        if edit.audioMix == nil, edit.audioTracks?.contains(where: { $0.bus != nil || $0.send != nil }) == true {
            throw TrackError("An audio route needs an edit mixer")
        }
        let grid = EditFrameGrid(edit.pictureRate)
        var spans = [Span](), record = 0
        for (i, clip) in edit.pictureClips.enumerated() {
            func fail(_ message: String) -> TrackError { TrackError("clip \(i + 1) (\(clip.label)): \(message)") }
            let track = i < edit.clips.count ? nil : tracks[i - edit.clips.count]
            if let track { try track.validate() }
            let sequence = sequences[clip.sequence]
            let duration: Int
            if clip.isCompound {
                guard track == nil, let length = compoundDurations[i] else {
                    throw fail("nested and multicam clips need a resolved primary cut")
                }
                try clip.validateCompound()
                duration = length
            } else if let video = clip.video {
                guard !video.isEmpty, clip.sequence.isEmpty, clip.shot == nil else { throw fail("give video or a sequence and optional shot") }
                guard let media = videos[video] else { throw fail("missing video asset '\(video)'") }
                duration = media.ticks
            } else {
                guard let sequence else { throw fail("no sequence named \(clip.sequence)") }
                duration = sequence.duration
            }
            guard EditAudioClip.gainRange.contains(clip.gain ?? 1) else { throw fail("gain must be 0...4") }
            guard clip.name.map({ !$0.isEmpty && $0.count <= 160 }) != false else { throw fail("names are 1...160 characters") }
            if let speed = clip.speed {
                guard speed.isFinite, EditClip.speedRange.contains(speed) else {
                    throw fail("speed must be finite in 0.1...16.0")
                }
                guard clip.speedCurve == nil else {
                    throw fail("give speed or speedCurve, not both")
                }
            }
            if let grade = clip.grade {
                do { try grade.validate() } catch let error as CompositeError { throw fail("grade: \(error.message)") }
            }
            let available: Range<Int>
            if let name = clip.shot {
                guard let shot = sequence?.shot(named: name) else { throw fail("\(clip.sequence) has no shot \(name)") }
                guard clip.start == nil && clip.end == nil else { throw fail("give a shot or a start and end, not both") }
                available = shot.range
            } else {
                let start = clip.start ?? 0, end = clip.end ?? duration
                guard 0 <= start, start < end, end <= duration else {
                    throw fail("needs 0 ≤ start < end ≤ \(duration)")
                }
                available = start..<end
            }
            let head = clip.trimStart ?? 0, tail = clip.trimEnd ?? 0
            guard (0...available.count).contains(head), (0...available.count).contains(tail) else {
                throw fail("trims must leave at least one tick")
            }
            let exact = clip.isCompound || clip.exactTicks == true
            let start = exact ? available.lowerBound + head : grid.offset(available.lowerBound, by: head)
            let end = exact ? available.upperBound - tail : grid.offset(available.upperBound, by: -tail)
            guard start < end else { throw fail("trims must leave at least one tick") }
            let source = start..<end
            let ramp: EditSpeedRamp?
            if let curve = clip.speedCurve {
                do { ramp = try EditSpeedRamp(curve: curve, sourceCount: source.count) }
                catch let error as TrackError { throw fail(error.message) }
            } else {
                ramp = nil
            }
            // Resolve aligned cuts on the frame clock before projecting the
            // absolute record out to 60 Hz. Arbitrary tick edits still play.
            let ticks = ramp?.recordLength
                ?? clip.speed.map { max(1, Int((Double(source.count) / $0).rounded())) }
                ?? source.count
            let recordStart = track?.at ?? record
            let recordLength: Int
            let frameCount = ramp == nil
                ? grid.length(source).flatMap { Int(exactly: Double($0) / clip.effectiveSpeed) }
                : grid.boundary(ticks)
            if !exact, let length = frameCount, let first = grid.boundary(recordStart) {
                recordLength = grid.tick(first + length) - recordStart
            } else {
                recordLength = ticks
            }
            let span = Span(index: i, clip: clip, source: source, record: recordStart..<(recordStart + recordLength),
                            available: available, sequenceDuration: duration, speedRamp: ramp, videoTrack: track, grid: grid)
            guard [clip.dissolve, clip.fadeIn, clip.fadeOut].compactMap({ $0 }).allSatisfy({ (1...5_184_000).contains($0) }) else {
                throw fail("transition lengths must be 1...5184000 ticks")
            }
            let dissolve = span.dissolveTicks ?? 0, fadeIn = span.fadeInTicks ?? 0, fadeOut = span.fadeOutTicks ?? 0
            guard dissolve + fadeOut <= recordLength, fadeIn + fadeOut <= recordLength else {
                throw fail("transitions and fades are longer than the clip's \(recordLength) ticks")
            }
            if let transition = clip.dissolve {
                guard spans.last?.clip.isCompound != true, spans.last?.clip.masterAudio == nil else {
                    throw fail("flatten the preceding group and unlink its sound before adding a dissolve")
                }
                guard let previous = spans.last else { throw fail("the first clip cannot dissolve; use fadeIn") }
                guard fadeIn == 0 else { throw fail("a clip cannot both dissolve and fade in") }
                guard previous.clip.fadeOut == nil else { throw fail("the previous clip fades out, so it cannot dissolve into this one") }
                if let prevRamp = previous.speedRamp {
                    do { try prevRamp.validateTail(recordTicks: dissolve) }
                    catch let error as TrackError { throw fail("dissolve tail: \(error.message)") }
                }
                let neededTail = previous.sourceTail(for: transition)
                guard previous.source.upperBound + neededTail <= previous.sequenceDuration else {
                    throw fail("the dissolve needs \(neededTail) ticks of \(previous.clip.label) after its out point; its sequence ends \(previous.sequenceDuration - previous.source.upperBound) ticks later")
                }
            }
            spans.append(span)
            record = max(record, span.record.upperBound)
        }
        guard record <= 5_184_000 else { throw TrackError("An edit can run at most 5184000 ticks") }
        self.spans = Array(spans.prefix(edit.clips.count))
        soundLinks = try Self.linkMasters(in: &spans, primary: edit.clips.count, sequences: sequences, videos: videos)
        allSpans = spans
        simulationStarts = spans.filter { $0.clip.video == nil }.sorted {
            ($0.record.lowerBound, $0.index) < ($1.record.lowerBound, $1.index)
        }
        videoSpans = spans.dropFirst(edit.clips.count).prefix(tracks.count).sorted {
            ($0.videoTrack?.track ?? 0, $0.index) < ($1.videoTrack?.track ?? 0, $1.index)
        }
        duration = record
    }

    static func sourceTail(recordTicks: Int, speed: Double?, ramp: EditSpeedRamp? = nil) -> Int {
        if let ramp {
            return max(1, Int(ramp.tailOffset(after: Double(recordTicks)).rounded(.up)))
        }
        guard let speed else { return recordTicks }
        return max(1, Int((Double(recordTicks) * speed).rounded(.up)))
    }

    /// Map a clip-local record offset to its fractional source tick inside `span.source`.
    public func sourcePosition(in span: Span, local: Double, clampToSource: Bool) -> Double {
        if let ramp = span.speedRamp {
            let raw = Double(span.source.lowerBound) + ramp.sourceOffset(at: local)
            let hi = clampToSource ? Double(span.source.upperBound - 1) : Double(span.sequenceDuration - 1)
            return min(hi, max(Double(span.source.lowerBound), raw))
        }
        guard let speed = span.clip.speed else {
            let last = clampToSource ? span.source.upperBound : span.sequenceDuration
            return min(Double(last - 1), Double(span.source.lowerBound) + local)
        }
        let raw = Double(span.source.lowerBound) + local * speed
        let hi = clampToSource ? Double(span.source.upperBound - 1) : Double(span.sequenceDuration - 1)
        return min(hi, max(Double(span.source.lowerBound), raw))
    }

    /// Map a dissolve-tail record offset past `previous`'s out point to its fractional source tick.
    public func tailPosition(after previous: Span, local: Double) -> Double {
        if let ramp = previous.speedRamp {
            let raw = Double(previous.source.upperBound) + ramp.tailOffset(after: local)
            return min(Double(previous.sequenceDuration - 1), max(Double(previous.source.lowerBound), raw))
        }
        guard let speed = previous.clip.speed else {
            return min(Double(previous.sequenceDuration - 1), Double(previous.source.upperBound) + local)
        }
        let raw = Double(previous.source.upperBound) + local * speed
        return min(Double(previous.sequenceDuration - 1), max(Double(previous.source.lowerBound), raw))
    }

    /// Dissolves that play a shot past its end, with the handle ticks a render
    /// of that shot alone needs to hold them, as conform exports require.
    public var dissolveHandles: [(from: Span, to: Span, ticks: Int)] {
        zip(spans, spans.dropFirst()).compactMap { a, b in
            guard let dissolve = b.clip.dissolve, a.clip.shot != nil else { return nil }
            let needed = a.sourceTail(for: dissolve)
            let ticks = a.grid.duration(from: a.available.upperBound, to: a.source.upperBound + needed)
            return ticks > 0 ? (a, b, ticks) : nil
        }
    }

    /// Warnings for an edit whose dissolves need more handles than it has.
    public func handleWarnings(_ handles: Int) -> [String] {
        dissolveHandles.filter { $0.ticks > handles }.map {
            "\($0.to.clip.label) dissolves over \($0.ticks) ticks of \($0.from.clip.label) after its shot ends: renders play them, "
                + "but exportEdit and shot renders need handles of at least \($0.ticks)"
        }
    }

    public func span(at tick: Int) -> Span? {
        guard let last = spans.last, (0..<last.record.upperBound).contains(tick) else { return nil }
        var lo = 0, hi = spans.count
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if spans[mid].record.lowerBound <= tick { lo = mid } else { hi = mid }
        }
        return spans[lo]
    }

    /// Picture sources at an edit tick, mixed in scene-linear light. Weights
    /// sum to one except inside a fade, where the remainder is black.
    public func layers(at tick: Int) -> [Layer] {
        let extra = videoLayers(time: Double(tick))
        guard let span = span(at: tick) else { return extra }
        let local = tick - span.record.lowerBound
        var weight = fade(span, at: Double(local) + 0.5)
        var layers = [Layer]()
        if let dissolve = span.dissolveTicks, local < dissolve {
            let mix = (Double(local) + 0.5) / Double(dissolve)
            let previous = spans[span.index - 1]
            let prevExact = tailPosition(after: previous, local: Double(local))
            let prevTick = !previous.isRetimed
                ? min(previous.sequenceDuration - 1, previous.source.upperBound + local)
                : min(previous.sequenceDuration - 1, max(previous.source.lowerBound, Int(prevExact.rounded())))
            layers.append(Layer(clip: previous.index, tick: prevTick, sourceTick: prevExact, weight: 1 - mix))
            weight *= mix
        }
        let exact = sourcePosition(in: span, local: Double(local), clampToSource: true)
        let whole = !span.isRetimed
            ? min(span.source.upperBound - 1, span.source.lowerBound + local)
            : min(span.source.upperBound - 1, max(span.source.lowerBound, Int(exact.rounded())))
        layers.append(Layer(clip: span.index, tick: whole, sourceTick: exact, weight: weight))
        return layers + extra
    }

    /// Sound sources at an edit tick with linear gains at the tick's start and
    /// end. Dissolves cross-fade at equal power. A hard cut overlaps the
    /// outgoing clip for one tick so the join never clicks.
    public func audio(at tick: Int) -> [(clip: Int, tick: Int, gain: (Double, Double))] {
        let voices = primaryAudio(at: tick) + videoSpans.compactMap { span -> (Int, Int, (Double, Double))? in
            guard span.record.contains(tick) else { return nil }
            let t = Double(tick - span.record.lowerBound)
            let source = sourcePosition(in: span, local: t, clampToSource: true)
            return (span.index, Int(source.rounded()), (fade(span, at: t), fade(span, at: t + 1)))
        }
        return voices.map { clip, tick, gain in
            let level = Double(allSpans[clip].clip.gain ?? 1)
            return (clip, tick, (gain.0 * level, gain.1 * level))
        }
    }

    private func primaryAudio(at tick: Int) -> [(clip: Int, tick: Int, gain: (Double, Double))] {
        guard let picture = span(at: tick) else { return [] }
        let span = allSpans[soundLinks[picture.index] ?? picture.index]
        let local = tick - span.record.lowerBound
        let a = Double(local), b = a + 1
        var result = [(clip: Int, tick: Int, gain: (Double, Double))]()
        var head = (0.0, 1.0)
        if span.record.lowerBound > 0, let prior = self.span(at: span.record.lowerBound - 1) {
            let previous = allSpans[soundLinks[prior.index] ?? prior.index]
            let overlap = span.dissolveTicks ?? (previous.clip.fadeOut == nil && span.clip.fadeIn == nil ? 1 : 0)
            if local < overlap {
                let d = Double(overlap)
                head = (min(1, a / d), min(1, b / d))
                let prevTick = !previous.isRetimed
                    ? min(previous.sequenceDuration - 1, previous.source.upperBound + local)
                    : min(previous.sequenceDuration - 1, max(previous.source.lowerBound, Int(tailPosition(after: previous, local: a).rounded())))
                result.append((previous.index, prevTick,
                               (cos(head.0 * .pi / 2), cos(head.1 * .pi / 2))))
                head = (sin(head.0 * .pi / 2), sin(head.1 * .pi / 2))
            } else { head = (1, 1) }
        } else { head = (1, 1) }
        let curTick = !span.isRetimed
            ? min(span.source.upperBound - 1, span.source.lowerBound + local)
            : min(span.source.upperBound - 1, max(span.source.lowerBound, Int(sourcePosition(in: span, local: a, clampToSource: true).rounded())))
        result.append((span.index, curTick, (head.0 * fade(span, at: a), head.1 * fade(span, at: b))))
        return result
    }

    /// Fade gain at a clip-local time.
    func fade(_ span: Span, at local: Double) -> Double {
        var gain = 1.0
        if let ticks = span.fadeInTicks { gain *= min(1, max(0, local / Double(ticks))) }
        if let ticks = span.fadeOutTicks { gain *= min(1, max(0, (Double(span.length) - local) / Double(ticks))) }
        return gain
    }
}

extension Game {
    /// Sound assets by name, sorted, for editors offering extra audio clips.
    public var soundNames: [String] { assets.sounds.keys.sorted() }

    /// Set a named edit, or remove it with nil.
    public func setEdit(_ edit: Edit?, named name: String) throws {
        var next = edits
        next[name] = edit
        try replaceEdits(next)
    }

    /// Edits must still resolve after a sequence changes.
    func validateEdits(replacing name: String, with sequence: Cutscene) throws {
        guard edits.values.contains(where: { $0.usesSequence(name) }) else { return }
        var sequences = cutscenes
        sequences[name] = sequence
        for (key, edit) in edits.sorted(by: { $0.key < $1.key }) where edit.usesSequence(name) || edit.hasChildren {
            try edit.validate(name: key, sequences: sequences, assets: assets, edits: edits)
        }
    }

    public func editTimeline(_ name: String) throws -> EditTimeline {
        guard let edit = edits[name] else { throw SceneError.missingAsset(name) }
        return try edit.timeline(cutscenes, videos: videos, edits: edits)
    }
}
