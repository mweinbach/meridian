import Foundation

/// Plays an edit on the 60 Hz clock. Every clip runs on its own fork of the
/// base game: its sequence starts at tick zero, its shot is pinned, and the
/// fork steps to the clip's first source tick. A clip therefore looks the
/// same in any edit and in a shot render, and the base game never changes.
public final class EditPlayer {
    final class Source {
        let game: Game
        var sound = GameSound()
        init(_ game: Game) { self.game = game }
    }

    public let timeline: EditTimeline
    public private(set) var tick = 0
    /// Ticks of sound mixed and discarded before a clip starts, so reverb
    /// and looping emitters are already running at its first frame.
    public let warmup: Int
    private let base: Game
    private var sources: [Int: Source] = [:]
    /// Simulation caches by sequence. A clip whose first tick is cached
    /// starts there instead of stepping from the sequence's start.
    public var caches: [String: SimulationCachePlayer] = [:]

    public init(_ base: Game, edit: Edit, warmup: Int = 30) throws {
        timeline = try edit.timeline(base.cutscenes)
        self.base = base
        self.warmup = warmup
    }

    public convenience init(_ base: Game, edit name: String, warmup: Int = 30) throws {
        guard let edit = base.edits[name] else { throw SceneError.missingAsset(name) }
        try self.init(base, edit: edit, warmup: warmup)
    }

    public var duration: Int { timeline.duration }
    public var finished: Bool { tick >= timeline.duration }
    public var layers: [EditTimeline.Layer] { timeline.layers(at: tick) }

    /// The source game of a clip, positioned at its current source tick.
    public func game(clip: Int) throws -> Game {
        guard let layer = (timeline.layers(at: tick).map { ($0.clip, $0.tick) } + timeline.audio(at: tick).map { ($0.clip, $0.tick) })
            .first(where: { $0.0 == clip }) else { throw TrackError("Clip \(clip + 1) is not playing at edit tick \(tick)") }
        return try source(clip, at: layer.1).game
    }

    /// The clip with the most picture weight, for a single-view preview.
    public var primary: (clip: Int, game: Game)? {
        guard let layer = layers.max(by: { $0.weight < $1.weight }), let game = try? game(clip: layer.clip) else { return nil }
        return (layer.clip, game)
    }

    /// Exposure of the shot a clip shows, in stops.
    public func exposure(clip: Int) -> Float {
        let span = timeline.spans[clip]
        guard let shot = span.clip.shot else { return 0 }
        return base.cutscenes[span.clip.sequence]?.shot(named: shot)?.exposure ?? 0
    }

    /// Fork, start the clip's sequence, pin its shot and step to the tick.
    static func prepare(_ base: Game, span: EditTimeline.Span, at tick: Int,
                        each: ((Game, Int) -> Void)? = nil) throws -> Game {
        let game = try base.fork()
        try game.playCutscene(span.clip.sequence)
        if let shot = span.clip.shot { try game.pinShot(shot) }
        for t in 0..<tick {
            each?(game, t)
            game.step(Input())
        }
        return game
    }

    private func source(_ clip: Int, at sourceTick: Int) throws -> Source {
        if let live = sources[clip] { return live }
        let span = timeline.spans[clip]
        var mixer = GameSound()
        let warm = max(0, sourceTick - warmup)
        let game: Game
        if let cache = caches[span.clip.sequence], sourceTick < cache.frames {
            game = try cache.seek(sourceTick).fork()
            if game.playback?.shot != span.clip.shot { try game.pinShot(span.clip.shot) }
        } else {
            game = try Self.prepare(base, span: span, at: sourceTick) { game, t in
                guard t >= warm else { return }
                mixer.update(game)
                _ = mixer.render(frames: 800)
            }
        }
        let created = Source(game)
        created.sound = mixer
        sources[clip] = created
        return created
    }

    /// Mixed scene-linear picture at the current tick. Shot exposure is a
    /// display gain, applied only when `display` is true (PNG and movies).
    public func picture(_ renderer: FrameRenderer, settings: RenderSettings, display: Bool) throws -> HDRFrame {
        var pixels: [V3]?
        for layer in layers where layer.weight > 0 {
            let game = try source(layer.clip, at: layer.tick).game
            let image = try renderer.render(game.frameScene(indirect: renderer.indirect, aspect: settings.renderAspect),
                                            settings, FrameRenderer.seed(tick: layer.tick))
            let gain = Float(layer.weight) * (display ? exp2f(exposure(clip: layer.clip)) : 1)
            if pixels == nil { pixels = image.pixels.map { $0 * gain } }
            else { for i in pixels!.indices { pixels![i] += image.pixels[i] * gain } }
        }
        return HDRFrame(width: settings.renderWidth, height: settings.renderHeight,
                        pixels: pixels ?? [V3](repeating: .zero, count: settings.renderWidth * settings.renderHeight))
    }

    /// 800 stereo frames at 48 kHz for the current tick. Call once per tick.
    public func sound() throws -> [Float] {
        var mix = [Float](repeating: 0, count: 1600)
        for voice in timeline.audio(at: tick) {
            let source = try self.source(voice.clip, at: voice.tick)
            source.sound.update(source.game)
            let samples = source.sound.render(frames: 800)
            let (a, b) = voice.gain
            guard a > 0 || b > 0 else { continue }
            for frame in 0..<800 {
                let gain = Float(a + (b - a) * (Double(frame) + 0.5) / 800)
                mix[frame * 2] += samples[frame * 2] * gain
                mix[frame * 2 + 1] += samples[frame * 2 + 1] * gain
            }
        }
        return mix
    }

    /// Clips whose source must keep its shutter: a change of clips is a cut.
    struct Pose {
        let clips: [Int: MoviePose]
        func continues(into player: EditPlayer) -> Bool {
            let next = Set(player.layers.filter { $0.weight > 0 }.map(\.clip))
            guard next == Set(clips.keys) else { return false }
            return clips.allSatisfy { clip, pose in player.sources[clip].map { pose.continues(into: $0.game) } ?? false }
        }
    }

    var pose: Pose {
        Pose(clips: Dictionary(uniqueKeysWithValues: layers.filter { $0.weight > 0 }.compactMap { layer in
            sources[layer.clip].map { (layer.clip, MoviePose($0.game)) }
        }))
    }

    /// Advance without running any clip, for held stills.
    public func skip() {
        tick += 1
        sources.removeAll()
    }

    /// Advance one tick. Clips that stay on screen or in the mix step their
    /// own sources; finished clips are released.
    public func step() throws {
        let live = Set(timeline.layers(at: tick).map(\.clip) + timeline.audio(at: tick).map(\.clip))
        tick += 1
        let next = Set(timeline.layers(at: tick).map(\.clip) + timeline.audio(at: tick).map(\.clip))
        for clip in sources.keys.sorted() {
            if live.contains(clip) && next.contains(clip) { sources[clip]?.game.step(Input()) }
            else { sources[clip] = nil }
        }
    }
}
