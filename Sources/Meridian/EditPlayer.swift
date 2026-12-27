import Foundation

/// Plays an edit on the 60 Hz clock. Every clip runs on its own fork of the
/// base game: its sequence starts at tick zero, its shot is pinned, and the
/// fork steps to the clip's first source tick. A clip therefore looks the
/// same in any edit and in a shot render, and the base game never changes.
public final class EditPlayer {
    final class Source {
        let game: Game
        var sound = GameSound()
        var tick: Int
        /// Dedicated monotonic audio fork and rendered 60 Hz stereo chunks used only for speed-ramped clips.
        var audioGame: Game?
        var audioTick = 0
        var audioChunks: [Int: [Float]] = [:]
        init(_ game: Game, tick: Int = 0) {
            self.game = game
            self.tick = tick
        }

        /// Game state, mixing history and the independent ramp cursor all belong
        /// to the same instant. Never advance a saved fork in place.
        func snapshot() throws -> Source {
            let copy = Source(try game.fork(), tick: tick)
            // Restoring a seek checkpoint continues the same mix. A fresh
            // generation would clear its voices and reverb on the next tick.
            copy.game.soundGeneration = game.soundGeneration
            copy.sound = sound
            if let audioGame {
                copy.audioGame = try audioGame.fork()
                copy.audioGame?.soundGeneration = audioGame.soundGeneration
            }
            copy.audioTick = audioTick
            copy.audioChunks = audioChunks
            return copy
        }
    }

    public let edit: Edit
    public let timeline: EditTimeline
    public private(set) var tick = 0
    /// Ticks of sound mixed and discarded before a clip starts, so reverb
    /// and looping emitters are already running at its first frame.
    public let warmup: Int
    private let base: Game
    let media: EditMedia
    private var sources: [Int: Source] = [:]
    private let mixer: EditBusMixer?
    private var renderedSound: [Float]?
    private var previewSound = false
    private var checkpoints: [(tick: Int, sources: [Int: Source], audio: EditAudioHistory?)] = []
    /// Offline renderers never retain extra game forks. Studio opts in on open.
    public var keepsSeekCheckpoints = false {
        didSet { if !keepsSeekCheckpoints { checkpoints.removeAll() } }
    }
    package var checkpointTicks: [Int] { checkpoints.map(\.tick) }
    package private(set) var lastSeekSteps = 0
    /// Simulation caches by sequence. A clip whose first tick is cached
    /// starts there instead of stepping from the sequence's start.
    public var caches: [String: SimulationCachePlayer] = [:] {
        didSet { checkpoints.removeAll() }
    }
    private var ahead: [Int: Pending] = [:]
    private let passTracer = PassTracer()

    public init(_ base: Game, edit: Edit, warmup: Int = 30) throws {
        let cut = try edit.resolved(base.cutscenes, videos: base.videos, edits: base.edits)
        self.edit = cut.edit
        timeline = cut.timeline
        if cut.edit.audioMix != nil {
            for track in cut.edit.audioTracks ?? [] where base.sound(track.audio) == nil {
                throw TrackError("Missing mixer input \(track.audio)")
            }
        }
        mixer = cut.edit.audioMix.map(EditBusMixer.init)
        media = EditMedia(base)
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
        guard timeline.allSpans.indices.contains(clip), timeline.allSpans[clip].clip.video == nil else {
            throw TrackError("Clip \(clip + 1) has no simulated scene")
        }
        guard let layer = (timeline.layers(at: tick).map { ($0.clip, $0.tick) } + timeline.audio(at: tick).map { ($0.clip, $0.tick) })
            .first(where: { $0.0 == clip }) else { throw TrackError("Clip \(clip + 1) is not playing at edit tick \(tick)") }
        return try source(clip, at: layer.1).game
    }

    /// The clip with the most picture weight, for a single-view preview.
    public var primary: (clip: Int, game: Game)? {
        guard let layer = layers.max(by: { $0.weight < $1.weight }), let game = try? game(clip: layer.clip) else { return nil }
        return (layer.clip, game)
    }

    /// The caption of the clip with the most picture weight. Inside a dissolve
    /// it switches at the midpoint; fully faded clips show none.
    public var caption: String? {
        guard let layer = layers.filter({ $0.weight > 0 }).max(by: { $0.weight < $1.weight }) else { return nil }
        return base.cutscenes[timeline.allSpans[layer.clip].clip.sequence]?.caption(at: layer.tick)
    }

    /// Exposure of the shot a clip shows, in stops.
    public func exposure(clip: Int) -> Float {
        let span = timeline.allSpans[clip]
        guard let shot = span.clip.shot else { return 0 }
        return base.cutscenes[span.clip.sequence]?.shot(named: shot)?.exposure ?? 0
    }

    /// Fork, start the clip's sequence and pin its shot.
    static func start(_ base: Game, span: EditTimeline.Span) throws -> Game {
        let game = try base.fork()
        try game.playCutscene(span.clip.sequence)
        if let shot = span.clip.shot { try game.pinShot(shot) }
        return game
    }

    /// A started clip stepped to a source tick.
    static func prepare(_ base: Game, span: EditTimeline.Span, at tick: Int) throws -> Game {
        let game = try start(base, span: span)
        for _ in 0..<tick { game.step(Input()) }
        return game
    }

    /// A clip's source on its way to a source tick, warming its mix over the
    /// last `warmup` ticks. A cold start runs it to the end at once; looking
    /// ahead runs the same steps in slices before the clip starts.
    final class Pending {
        let source: Source
        let target, warm: Int
        private(set) var stepped: Int
        init(_ source: Source, target: Int, warm: Int, stepped: Int = 0) {
            self.source = source
            self.target = target
            self.warm = warm
            self.stepped = stepped
        }

        var ready: Bool { stepped == target }

        func advance(_ steps: Int) {
            for _ in 0..<max(0, min(steps, target - stepped)) {
                if stepped >= warm {
                    source.sound.update(source.game)
                    _ = source.sound.render(frames: 800)
                }
                source.game.step(Input())
                stepped += 1
                source.tick = stepped
            }
        }
    }

    /// The cache that holds a clip's source tick, if one is attached.
    private func cache(_ span: EditTimeline.Span, at sourceTick: Int) -> SimulationCachePlayer? {
        caches[span.clip.sequence].flatMap { sourceTick < $0.frames ? $0 : nil }
    }

    private func pending(_ clip: Int, at sourceTick: Int) throws -> Pending {
        let span = timeline.allSpans[clip], warm = max(0, sourceTick - warmup)
        // A cached start is already at its tick: nothing to step, and its mix starts cold.
        if let cache = cache(span, at: sourceTick) {
            let game = try cache.seek(sourceTick).fork()
            if game.playback?.shot != span.clip.shot { try game.pinShot(span.clip.shot) }
            return Pending(Source(game, tick: sourceTick), target: sourceTick, warm: warm, stepped: sourceTick)
        }
        return Pending(Source(try Self.start(base, span: span), tick: 0), target: sourceTick, warm: warm)
    }

    private func source(_ clip: Int, at sourceTick: Int) throws -> Source {
        if let live = sources[clip] {
            if live.tick < sourceTick {
                while live.tick < sourceTick {
                    live.game.step(Input())
                    live.tick += 1
                }
            } else if live.tick > sourceTick {
                let made = try pending(clip, at: sourceTick)
                made.advance(made.target - made.stepped)
                sources[clip] = made.source
                return made.source
            }
            return live
        }
        let early = ahead.removeValue(forKey: clip).flatMap { $0.target == sourceTick ? $0 : nil }
        let made = try early ?? pending(clip, at: sourceTick)
        made.advance(made.target - made.stepped)
        sources[clip] = made.source
        return made.source
    }

    /// The next clip to start whose source is not ready, the steps it still
    /// needs and the ticks until it starts. Nil when nothing is left to prepare.
    public var upcoming: (clip: Int, steps: Int, startsIn: Int)? {
        guard ahead.values.filter(\.ready).count < 2 else { return nil }
        for span in timeline.simulationStarts where span.record.lowerBound >= tick && sources[span.index] == nil {
            let early = ahead[span.index]
            if early?.ready == true { continue }
            let stepping = cache(span, at: span.source.lowerBound) == nil ? span.source.lowerBound - (early?.stepped ?? 0) : 0
            return (span.index, stepping + (early == nil ? 1 : 0), span.record.lowerBound - tick)
        }
        return nil
    }

    /// Spend up to `steps` ticks of stepping on the next clip before it starts,
    /// so starting it costs no more than a normal tick. Forking counts as one
    /// step. The source is the one a cold start prepares; only the work moves.
    public func prepareAhead(steps: Int) throws {
        guard steps > 0, let clip = upcoming?.clip else { return }
        var budget = steps
        let early: Pending
        if let started = ahead[clip] { early = started } else {
            early = try pending(clip, at: timeline.allSpans[clip].source.lowerBound)
            ahead[clip] = early
            budget -= 1
        }
        early.advance(budget)
    }

    /// Mixed scene-linear picture at the current tick. Shot exposure is a
    /// display gain, applied only when `display` is true (PNG and movies).
    /// `view` adjusts each clip's camera, as a viewport widens it to its frame.
    /// A fresh frame traces its indirect light from this state alone, so a
    /// render repeats; a live preview passes false and keeps refining it.
    /// Per-clip grades run before linear-HDR blending; the winning master grade
    /// (`grade > edit.grade`) runs once on top when `applyMasterGrade` is true.
    public func picture(_ renderer: FrameRenderer, settings: RenderSettings, display: Bool, fresh: Bool = true,
                        grade: CompositeStack? = nil, frameIndex: Int? = nil, assetRoot: URL? = nil,
                        applyMasterGrade: Bool = true,
                        view: (Camera) -> Camera = { $0 }) throws -> HDRFrame {
        let master = applyMasterGrade ? Compositor.activeEditGrade(item: grade, edit: edit.grade) : nil
        let source = EditPassSource(settings, master: master, tracer: passTracer)
        let sample = try self.sample(renderer, settings: settings, display: display, forRender: false, fresh: fresh,
                                     grade: grade, frameIndex: frameIndex ?? tick, assetRoot: assetRoot, passes: source, view: view)
        var data = EditPassExposure(master: master)
        data.add(sample.layers, weight: 1)
        _ = data.finish()
        return try data.grade(sample.image, settings: settings, frameIndex: frameIndex ?? tick, assetRoot: assetRoot)
    }

    /// Keep each layer's data with the picture until all shutters using this tick have sampled it.
    func sample(_ renderer: FrameRenderer, settings: RenderSettings, display: Bool, forRender: Bool, fresh: Bool = true,
                grade: CompositeStack?, frameIndex frameIdx: Int, assetRoot: URL?, passes: EditPassSource,
                view: (Camera) -> Camera = { $0 }) throws -> EditPicture {
        let activeLayers = layers.filter { $0.weight > 0 }
        var resolved: [(layer: EditTimeline.Layer, game: Game?, clipGrade: CompositeStack?)] = []
        resolved.reserveCapacity(activeLayers.count)
        var anyClipGraded = false
        for layer in activeLayers {
            let span = timeline.allSpans[layer.clip]
            if span.clip.video != nil {
                let look = Compositor.activeClipGrade(item: grade, clip: span.clip.grade, shot: nil, environment: nil)
                if look != nil { anyClipGraded = true }
                resolved.append((layer, nil, look))
                continue
            }
            let game = try source(layer.clip, at: layer.tick).game
            let shot = span.clip.shot.flatMap { game.cutscenes[span.clip.sequence]?.shot(named: $0) }
            let clipGrade = Compositor.activeClipGrade(item: grade, clip: span.clip.grade,
                                                       shot: shot?.grade, environment: game.currentEnvironment.grade)
            if clipGrade != nil { anyClipGraded = true }
            resolved.append((layer, game, clipGrade))
        }
        let outW = anyClipGraded ? settings.width : settings.renderWidth
        let outH = anyClipGraded ? settings.height : settings.renderHeight
        var pixels = [V3](repeating: .zero, count: outW * outH)
        var contributions = [EditPassLayer]()
        for entry in resolved {
            let layer = entry.layer, span = timeline.allSpans[layer.clip]
            guard let game = entry.game else {
                let image = try media.frame(span, at: layer.sourceTick, settings: settings, grade: entry.clipGrade,
                                            frameIndex: frameIdx, assetRoot: assetRoot, outputSize: anyClipGraded)
                span.composite(image, weight: layer.weight, into: &pixels)
                if !passes.needed.isEmpty {
                    contributions.append(.init(nil, Float(layer.weight), track: span.videoTrack))
                }
                continue
            }
            if fresh { game.forgetLighting() }
            let renderScene = game.scene(indirect: renderer.indirect, from: view(game.viewCamera),
                                         aspect: settings.renderAspect, forRender: forRender)
            var (image, data) = try passes.render(renderScene, game: game, renderer: renderer,
                                                  seed: FrameRenderer.seed(tick: layer.tick), clip: layer.clip,
                                                  grade: entry.clipGrade)
            if !passes.needed.isEmpty {
                contributions.append(.init(data, Float(layer.weight), track: span.videoTrack))
            }
            if let clipGrade = entry.clipGrade {
                image = try Compositor.applyIfActive(clipGrade, to: image, settings: settings,
                                                     passes: data, frameIndex: frameIdx, assetRoot: assetRoot)
            } else if anyClipGraded {
                image = image.resampled(to: settings)
            }
            span.composite(image, weight: layer.weight, exposure: display ? exp2f(exposure(clip: layer.clip)) : 1, into: &pixels)
        }
        return EditPicture(image: HDRFrame(width: outW, height: outH, pixels: pixels), layers: contributions)
    }

    /// True when the current tick has an active per-clip or master grade.
    public func hasActiveGrade(jobGrade: CompositeStack? = nil) -> Bool {
        if Compositor.activeEditGrade(item: jobGrade, edit: edit.grade) != nil { return true }
        for layer in layers where layer.weight > 0 {
            let span = timeline.allSpans[layer.clip]
            if span.clip.video != nil {
                if Compositor.activeClipGrade(item: jobGrade, clip: span.clip.grade, shot: nil, environment: nil) != nil { return true }
                continue
            }
            let shot = span.clip.shot.flatMap { base.cutscenes[span.clip.sequence]?.shot(named: $0) }
            let env = (sources[layer.clip]?.game.currentEnvironment) ?? base.environment
            if Compositor.activeClipGrade(item: jobGrade, clip: span.clip.grade,
                                          shot: shot?.grade, environment: env.grade) != nil { return true }
        }
        return false
    }

    /// True when the edit (or any of its referenced shots/environment) carries a grade
    /// and output frames may mix graded and ungraded samples at `scale != 1`.
    func hasAnyGrade(jobGrade: CompositeStack? = nil) -> Bool {
        if Compositor.activeEditGrade(item: jobGrade, edit: edit.grade) != nil { return true }
        if jobGrade != nil { return false }
        if base.environment.grade?.isEnabled == true { return true }
        for span in timeline.allSpans {
            if span.clip.grade?.isEnabled == true { return true }
            if let shotName = span.clip.shot,
               base.cutscenes[span.clip.sequence]?.shot(named: shotName)?.grade?.isEnabled == true { return true }
        }
        return false
    }

    /// Motion compares a clip with its own prior pose, never with the other camera.
    func motionScenes(settings: RenderSettings) throws -> [Int: RenderScene] {
        var scenes = [Int: RenderScene]()
        for layer in layers where layer.weight > 0 {
            let span = timeline.allSpans[layer.clip]
            if span.clip.video != nil { continue }
            let next = timeline.layers(at: tick + 1).first { $0.clip == layer.clip }
            guard let next, next.weight > 0 else { continue }
            if span.clip.shot == nil, let sequence = base.cutscenes[span.clip.sequence],
               sequence.shotIndex(at: layer.tick) != sequence.shotIndex(at: next.tick) { continue }
            let game = try source(layer.clip, at: layer.tick).game
            scenes[layer.clip] = game.frameScene(indirect: false, aspect: settings.renderAspect)
        }
        return scenes
    }

    /// Peaks of the most recently rendered block, reset on a seek.
    public var masterMeter: EditAudioMeter? { mixer?.masterMeter }
    public func busMeter(_ name: String) -> EditAudioMeter? { mixer?.meter(name) }

    /// Post-insert, post-fader and post-mute/solo, before the master.
    /// Read after sound() or soundtrackTail() and before advancing the player.
    public func stem(_ name: String) -> [Float]? {
        guard renderedSound != nil else { return nil }
        return mixer?.stem(name)
    }

    /// 800 stereo frames at 48 kHz. Repeated reads of a tick reuse its mix
    /// so reading a stem or repainting a meter cannot advance DSP twice.
    public func sound() throws -> [Float] {
        if previewSound != media.preview && !media.videos.isEmpty {
            // A proxy mix and its filter history cannot be reused for final output.
            previewSound = media.preview
            renderedSound = nil
            checkpoints.removeAll()
            mixer?.restore(nil, at: 0)
        }
        if finished { return [Float](repeating: 0, count: EditAudioMixer.framesPerTick * 2) }
        if let renderedSound { return renderedSound }
        if let mixer, mixer.needsHistory, mixer.nextTick != tick {
            // A picture-only step or skip did not consume the preceding audio.
            try position(to: tick)
        }
        let block = try sound(scrubbing: false)
        renderedSound = block
        return block
    }

    private func sound(scrubbing: Bool) throws -> [Float] {
        var mix = [Float](repeating: 0, count: 1600)
        for voice in timeline.audio(at: tick) {
            let span = timeline.allSpans[voice.clip]
            if span.clip.video != nil {
                if !scrubbing { try media.mix(span, at: tick, gain: voice.gain, into: &mix) }
                continue
            }
            if let ramp = span.speedRamp {
                let (a, b) = voice.gain
                guard a > 0 || b > 0 else { continue }
                let source = try self.source(voice.clip, at: voice.tick)
                try renderRampedAudio(source: source, span: span, ramp: ramp, gain: (a, b), into: &mix)
                continue
            }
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
        if !scrubbing { mixTracks(into: &mix) }
        return mix
    }

    private func mixTracks(into buffer: inout [Float]) {
        if let mixer {
            mixer.render(edit.audioTracks, at: tick, duration: duration, rate: edit.pictureRate, into: &buffer, sound: base.sound)
        } else {
            EditAudioMixer.mix(edit.audioTracks, at: tick, editDuration: duration, rate: edit.pictureRate,
                               into: &buffer, sound: base.sound)
        }
    }

    /// A projected edit out can precede the exact picture out by up to 400
    /// samples. Continue the authored bed for that slice without simulating
    /// another pose or starting any new game voices.
    package func soundtrackTail() -> [Float] {
        if let renderedSound { return renderedSound }
        var buffer = Array(repeating: Float.zero, count: 1600)
        mixTracks(into: &buffer)
        renderedSound = buffer
        return buffer
    }

    private func renderRampedAudio(source: Source, span: EditTimeline.Span, ramp: EditSpeedRamp,
                                   gain: (Double, Double), into mix: inout [Float]) throws {
        let isTail = tick >= span.record.upperBound
        let baseLocal = isTail ? Double(tick - span.record.upperBound) : Double(tick - span.record.lowerBound)
        let maxTick = span.sequenceDuration
        let srcStart = isTail
            ? Double(span.source.upperBound) + ramp.tailOffset(after: baseLocal)
            : Double(span.source.lowerBound) + ramp.sourceOffset(at: baseLocal)
        let srcEnd = isTail
            ? Double(span.source.upperBound) + ramp.tailOffset(after: baseLocal + 1.0)
            : Double(span.source.lowerBound) + ramp.sourceOffset(at: baseLocal + 1.0)
        let firstNeeded = max(0, Int(srcStart.rounded(.down)) - 1)
        let lastNeeded = min(max(0, maxTick - 1), Int(srcEnd.rounded(.down)) + 1)

        if source.audioGame == nil || source.audioTick > firstNeeded && source.audioChunks[firstNeeded] == nil {
            let audioGame = try Self.start(base, span: span)
            let warm = max(0, firstNeeded - warmup)
            source.sound = GameSound()
            source.audioChunks.removeAll(keepingCapacity: true)
            for t in 0..<firstNeeded {
                if t >= warm {
                    source.sound.update(audioGame)
                    _ = source.sound.render(frames: 800)
                }
                audioGame.step(Input())
            }
            source.audioGame = audioGame
            source.audioTick = firstNeeded
        }
        let audioGame = source.audioGame!
        while source.audioTick < firstNeeded {
            source.sound.update(audioGame)
            _ = source.sound.render(frames: 800)
            audioGame.step(Input())
            source.audioTick += 1
        }
        while source.audioTick <= lastNeeded {
            source.sound.update(audioGame)
            source.audioChunks[source.audioTick] = source.sound.render(frames: 800)
            audioGame.step(Input())
            source.audioTick += 1
        }
        for key in source.audioChunks.keys.filter({ $0 < firstNeeded }) {
            source.audioChunks.removeValue(forKey: key)
        }
        let dMax = Double(maxTick)
        EditAudioMixer.resample(chunks: source.audioChunks, sourceTick: { frame in
            let local = baseLocal + (Double(frame) + 0.5) / Double(EditAudioMixer.framesPerTick)
            let raw = isTail
                ? Double(span.source.upperBound) + ramp.tailOffset(after: local)
                : Double(span.source.lowerBound) + ramp.sourceOffset(at: local)
            return min(dMax, max(0, raw))
        }, gain: gain, into: &mix)
    }

    /// Follow the same clips across a dissolve edge. A hard cut has no
    /// continuous clip, so the shutter must close on the previous pose.
    struct Pose {
        let clips: [Int: MoviePose]
        let footage: Set<Int>
        func continues(into player: EditPlayer) -> Bool {
            let next = Set(player.layers.filter { $0.weight > 0 }.map(\.clip))
            let continuing = next.intersection(clips.keys)
            guard !continuing.isEmpty || !next.isDisjoint(with: footage) else { return false }
            return continuing.allSatisfy { clip in
                guard let game = player.sources[clip]?.game, let pose = clips[clip] else { return false }
                return pose.continues(into: game)
            }
        }
    }

    var pose: Pose {
        Pose(clips: Dictionary(uniqueKeysWithValues: layers.filter { $0.weight > 0 }.compactMap { layer in
            sources[layer.clip].map { (layer.clip, MoviePose($0.game)) }
        }), footage: Set(layers.filter { $0.weight > 0 && timeline.allSpans[$0.clip].clip.video != nil }.map(\.clip)))
    }

    /// Silent, random-access move. Footage and beds are indexed by time.
    /// For a simulation replay from the latest preceding checkpoint, or the
    /// first record tick of the oldest still-active clip (including handles).
    public func seek(to requested: Int) throws {
        keepsSeekCheckpoints = true
        let target = max(0, min(requested, duration))
        lastSeekSteps = 0
        guard target != tick else { return }
        try position(to: target)
    }

    /// With EQ, delay or compression a preceding clip can still affect the target
    /// even across a hard cut. Replay all audio (including footage) from the
    /// closest valid simulation + filter snapshot. Dry edits keep fast seeks.
    private func position(to target: Int) throws {
        let history = mixer?.needsHistory == true
        let active = Set(timeline.layers(at: target).map(\.clip) + timeline.audio(at: target).map(\.clip))
        let cold = history ? 0 : active.map { timeline.allSpans[$0] }.filter { $0.clip.video == nil }
            .map(\.record.lowerBound).min() ?? target
        let best = checkpoints.filter { $0.tick >= cold && $0.tick <= target }.max { $0.tick < $1.tick }
        let cursor = tick + (renderedSound == nil ? 0 : 1)
        if tick > target || tick < max(cold, best?.tick ?? 0) || (history && mixer?.nextTick != cursor) {
            ahead.removeAll()
            sources = try best?.sources.mapValues { try $0.snapshot() } ?? [:]
            tick = best?.tick ?? cold
            mixer?.restore(best?.audio, at: tick)
            renderedSound = nil
        }
        media.release(except: active)
        while tick < target {
            if renderedSound == nil { _ = try sound(scrubbing: !history) }
            try step()
            lastSeekSteps += 1
        }
        if history { mixer?.clearMeters() }
        else { mixer?.restore(nil, at: target) }
    }

    /// Limit retained simulations even when many lanes overlap. Capture after
    /// stepping, before sound for the new tick has updated any emitter.
    private func checkpoint() throws {
        let history = mixer?.needsHistory == true
        guard keepsSeekCheckpoints, !sources.isEmpty || history, sources.count <= 4,
              !history || mixer?.nextTick == tick,
              tick.isMultiple(of: 120) || sources.keys.contains(where: { timeline.allSpans[$0].record.lowerBound + 1 == tick }),
              !checkpoints.contains(where: { $0.tick == tick }) else { return }
        if checkpoints.count == 6 { checkpoints.removeFirst() }
        checkpoints.append((tick, try sources.mapValues { try $0.snapshot() }, history ? mixer?.history : nil))
    }

    /// Advance without running any clip, for held stills.
    public func skip() {
        renderedSound = nil
        tick += 1
        sources.removeAll()
        media.release(except: [])
        ahead = ahead.filter { timeline.allSpans[$0.key].record.lowerBound >= tick }
    }

    /// Advance one tick. Clips that stay on screen or in the mix advance their
    /// own sources to their next source tick (handling retimed speed); finished
    /// clips are released.
    public func step() throws {
        renderedSound = nil
        let live = Set(timeline.layers(at: tick).map(\.clip) + timeline.audio(at: tick).map(\.clip))
        tick += 1
        var nextTicks = [Int: Int]()
        for layer in timeline.layers(at: tick) { nextTicks[layer.clip] = max(nextTicks[layer.clip] ?? 0, layer.tick) }
        for voice in timeline.audio(at: tick) { nextTicks[voice.clip] = max(nextTicks[voice.clip] ?? 0, voice.tick) }
        if !media.videos.isEmpty { media.release(except: Set(nextTicks.keys)) }
        for clip in sources.keys.sorted() {
            if live.contains(clip), let target = nextTicks[clip], let src = sources[clip] {
                if src.tick < target {
                    while src.tick < target {
                        src.game.step(Input())
                        src.tick += 1
                    }
                } else if src.tick > target {
                    sources[clip] = nil
                }
            } else {
                sources[clip] = nil
            }
        }
        try checkpoint()
    }
}
