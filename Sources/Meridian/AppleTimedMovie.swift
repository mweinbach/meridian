#if os(macOS)
import AVFoundation
import CoreMedia
import CoreVideo

/// Movie export at exact frame times: pictures from `RenderTimed` or
/// `TimedEdit` (a cache or stepping, blended between ticks, shutter integrated
/// from stratified samples) and the soundtrack from a copy of the clips stepped
/// on the 60 Hz clock, since sound is mixed from the live simulation's events.
@available(macOS 26, *)
public enum AppleTimedMovie {
    /// One rendered frame and what it took.
    typealias Picture = (image: HDRFrame, renders: Int, samples: Int)

    /// A sequence or a shot. Runs on the caller's thread, like the other movie
    /// writers, so an editor can encode in the background.
    @discardableResult
    nonisolated(nonsending) public static func export(_ plan: RenderJobPlan, game: Game, ticks: Int, base: URL, to url: URL, frames: FrameRenderer,
                              progress: (Int, Int) -> Void = { _, _ in }) async throws -> AppleMovie.Report {
        let shot = plan.item.sequence.flatMap { game.cutscenes[$0] }.flatMap { s in plan.item.shot.flatMap { s.shot(named: $0) } }
        let env = game.currentEnvironment
        let settings = try plan.settings(for: shot), transform = plan.transform(for: shot, environment: env)
        let activeGrade = plan.grade(for: shot, environment: env)
        if let activeGrade { try activeGrade.validate() }
        let lutRoot = Compositor.jobAssetRoot(scene: plan.item.scene, base: base)
        let neededPasses = activeGrade?.requiredPasses ?? []
        let passTracer = neededPasses.isEmpty ? nil : PassTracer()
        let entityNames = neededPasses.isEmpty ? [] : game.entities.keys.sorted()
        // The soundtrack's simulation is copied before the picture source starts stepping.
        let listener = plan.audio ? try soundGame(plan, game: game) : nil
        let source = try RenderTimed.source(plan, game: game, ticks: ticks, base: base)
        let pictures = try TimedBeauty(plan, source: source, game: game, renderer: frames, settings: plan.settings)
        var mixer = GameSound()
        let sound: ((Int) throws -> [Float])? = listener.map { listener in
            { _ in
                mixer.update(listener)
                defer { listener.step(Input()) }
                return mixer.render(frames: 800)
            }
        }
        var report = try await write(plan, to: url, settings: settings, transform: transform, ticks: ticks, sound: sound, picture: { frame in
            let extra = try pictures.prepare(frame, tracedPasses: [])
            var passData: PassFrame?
            let sampling = plan.passSampling(grade: activeGrade)
            var guides: PassSamples?
            var each: ((RenderScene, Double, UInt32, Int) -> Void)?
            if let passTracer, let n = sampling.samples {
                let into = PassSamples(width: plan.settings.width, height: plan.settings.height,
                                       passes: neededPasses, policy: sampling.policy)
                guides = into
                each = { scene, _, seed, count in
                    into.add(passTracer, scene: scene, previous: nil, samples: max(1, n / count), seed: seed)
                }
            } else if let passTracer {
                let open = min(plan.sampler.open(frame), Double(ticks - 1))
                let now = try source.present(at: open).frameScene(indirect: frames.indirect, aspect: plan.settings.renderAspect)
                passData = passTracer.render(now, previous: nil, width: plan.settings.width, height: plan.settings.height,
                                             passes: neededPasses, matteSamples: plan.matteSamples, names: entityNames)
            }
            let made = try pictures.frame(frame, each: each)
            passData = guides?.frame(names: entityNames) ?? passData
            let image: HDRFrame
            if let activeGrade {
                image = try Compositor.applyIfActive(activeGrade, to: made.image, settings: plan.settings,
                                                     passes: passData, frameIndex: frame, assetRoot: lutRoot)
            } else {
                image = made.image
            }
            return (image, made.renders + extra, made.renders)
        }, progress: progress)
        report.temporal = pictures.temporal?.report
        return report
    }

    /// An edit: its clips mixed at every shutter sample, with the edit's own soundtrack.
    @discardableResult
    nonisolated(nonsending) public static func export(_ edit: TimedEdit, to url: URL, frames: FrameRenderer,
                              progress: (Int, Int) -> Void = { _, _ in }) async throws -> AppleMovie.Report {
        let plan = edit.plan, player = plan.audio ? try edit.soundPlayer() : nil
        let transform = plan.transform(forEdit: edit.edit, environment: edit.scene.currentEnvironment)
        let sound: ((Int) throws -> [Float])? = player.map { player in
            { _ in
                let mix = try player.sound()
                try player.step()
                return mix
            }
        }
        let overlays = edit.edit.overlays
        let duration = edit.timeline.duration
        let frameRange = try plan.editClosedFrameRange(totalFrames: edit.frames)
        return try await write(plan, to: url, settings: plan.settings, transform: transform, ticks: duration,
                               frameRange: frameRange,
                               sound: sound, overlays: overlays, texture: edit.scene.texture,
                               overlayTick: { min(duration - 1, max(0, Int(plan.sampler.open($0).rounded(.down)))) },
                               picture: { try edit.frame($0, renderer: frames, settings: plan.settings, display: true) },
                               progress: progress)
    }

    /// Encode `picture` for every frame, then `sound` for every tick, and publish the movie at `url`.
    nonisolated(nonsending) static func write(_ plan: RenderJobPlan, to url: URL, settings: RenderSettings, transform: DisplayTransform, ticks: Int,
                      frameRange: ClosedRange<Int>? = nil,
                      sound: ((Int) throws -> [Float])?,
                      overlays: [EditOverlay]? = nil,
                      texture: ((String) -> Texture2D?)? = nil,
                      overlayTick: ((Int) -> Int)? = nil,
                      picture: (Int) throws -> Picture,
                      progress: (Int, Int) -> Void) async throws -> AppleMovie.Report {
        let codec = plan.codec, fps = plan.fps, w = settings.width, h = settings.height, audio = sound != nil
        guard url.isFileURL, ["mp4", "mov"].contains(url.pathExtension.lowercased()), w.isMultiple(of: 2), h.isMultiple(of: 2),
              (1...216000).contains(ticks), !plan.hud, plan.hdr == nil || transform.isHDR
        else { throw AppleMovie.Failure.invalidSettings }
        let meter = plan.hdr?.measure == true ? LightMeter(transform) : nil
        let count = plan.frames(ticks: ticks)
        let activeRange: Range<Int>
        if let frameRange {
            guard count > 0, frameRange.lowerBound >= 0, frameRange.upperBound < count else {
                throw AppleMovie.Failure.invalidSettings
            }
            activeRange = frameRange.lowerBound..<(frameRange.upperBound + 1)
        } else {
            activeRange = 0..<count
        }
        let startSample = activeRange.lowerBound * 48_000 / fps
        let endSample = min(ticks * 800, activeRange.upperBound * 48_000 / fps)
        let movie = url.pathExtension.lowercased() == "mov"
        let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
        let files = FileManager.default
        let videoURL = audio ? temp.deletingPathExtension().appendingPathExtension(codec.requiresMOV ? "video.mov" : "video.mp4") : temp
        let audioURL = temp.deletingPathExtension().appendingPathExtension("audio.mov")
        defer {
            try? files.removeItem(at: temp)
            if audio {
                try? files.removeItem(at: videoURL)
                try? files.removeItem(at: audioURL)
            }
        }
        let writer = try AVAssetWriter(outputURL: videoURL, fileType: codec.requiresMOV || (!audio && movie) ? .mov : .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: AppleMovie.videoSettings(codec, transform, w, h, fps, hdr: plan.hdr))
        guard writer.canAdd(video) else { throw AppleMovie.Failure.unavailableEncoder }
        let deep = codec != .h264 || transform != .filmic
        let format = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: deep ? kCVPixelFormatType_64ARGB : kCVPixelFormatType_32BGRA),
            size: CVImageSize(width: w, height: h))
        let pictures = writer.inputPixelBufferReceiver(for: video, pixelBufferAttributes: format)
        let end = frameRange == nil
            ? CMTime(value: Int64(ticks), timescale: 60)
            : CMTime(value: Int64(max(1, endSample - startSample)), timescale: 48_000)
        var renders = 0, integrated = 0
        do {
            try writer.start()
            writer.startSession(atSourceTime: .zero)
            guard let pool = pictures.pixelBufferPool else { throw AppleMovie.Failure.missingBuffer }
            for frame in activeRange {
                try Task.checkCancellation()
                let made = try autoreleasepool { try picture(frame) }
                renders += made.renders
                if made.samples > 1 { integrated += 1 }
                let hasOverlays = overlays?.isEmpty == false
                let pixels = try autoreleasepool {
                    if deep {
                        if hasOverlays, let texture, let overlayTick {
                            return try AppleEditMovie.deepBuffer(pool, made.image, hud: nil, overlays: overlays,
                                                                 overlayTick: overlayTick(frame), texture: texture,
                                                                 settings: settings, transform: transform, meter: meter)
                        }
                        return try AppleMovie.deepBuffer(pool, made.image, hud: nil, settings: settings, transform: transform, meter: meter)
                    }
                    var rgba = made.image.rgba8(settings: settings)
                    if hasOverlays, let texture, let overlayTick {
                        EditOverlayRenderer.apply(overlays, at: overlayTick(frame), toRGBA8: &rgba,
                                                  width: w, height: h, transform: transform, texture: texture)
                    }
                    return try AppleMovie.pixelBuffer(pool, rgba: &rgba, width: w, height: h)
                }
                let outIndex = frame - activeRange.lowerBound
                try await pictures.append(pixels, with: CMTime(value: Int64(outIndex), timescale: Int32(fps)))
                progress(outIndex, activeRange.count)
                await Task.yield()
            }
            writer.endSession(atSourceTime: end)
            pictures.finish()
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? AppleMovie.Failure.incomplete }
            if let sound {
                let sampleSlice = frameRange == nil ? nil : (startSample..<endSample)
                try await soundtrack(ticks: ticks, to: audioURL, end: end, sampleRange: sampleSlice, mix: sound)
                try await AppleMovie.combine(video: videoURL, audio: audioURL, end: end, destination: temp, type: movie ? .mov : .mp4)
            }
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
        try Task.checkCancellation()
        if let meter { try await AppleMovie.stamp(temp, light: meter.light) }
        if files.fileExists(atPath: url.path) { _ = try files.replaceItemAt(url, withItemAt: temp) }
        else { try files.moveItem(at: temp, to: url) }
        return AppleMovie.Report(frames: activeRange.count, integratedFrames: integrated, renderedPoses: renders, light: meter?.light)
    }

    /// A copy of the clip at its first tick, for sound.
    static func soundGame(_ plan: RenderJobPlan, game: Game) throws -> Game {
        guard plan.item.cache != nil else { return try game.fork() }
        let copy = try game.fork()
        if let sequence = plan.item.sequence {
            try copy.playCutscene(sequence)
            if let shot = plan.item.shot { try copy.pinShot(shot) }
        }
        copy.step(ticks: RenderTimed.clipStart(plan, game: game))
        return copy
    }

    /// `mix` returns 800 stereo frames at 48 kHz for each tick in turn.
    nonisolated(nonsending) static func soundtrack(ticks: Int, to url: URL, end: CMTime,
                                                   sampleRange: Range<Int>? = nil,
                                                   mix: (Int) throws -> [Float]) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let track = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192000
        ])
        guard writer.canAdd(track) else { throw AppleMovie.Failure.unavailableEncoder }
        let sound = writer.inputReceiver(for: track)
        let stream = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8,
            mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        let pcm = try CMAudioFormatDescription(audioStreamBasicDescription: stream)
        let limitTick = sampleRange.map { min(ticks, ($0.upperBound + 799) / 800) } ?? ticks
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        do {
            for tick in 0..<limitTick {
                try Task.checkCancellation()
                let samples = try mix(tick)
                if let sampleRange {
                    try await AppleEditMovie.appendTrimmedAudio(samples, tick: tick, startSample: sampleRange.lowerBound,
                                                                endSample: sampleRange.upperBound, format: pcm, to: sound)
                } else {
                    try await sound.append(AppleMovie.audioBuffer(samples, format: pcm, tick: tick))
                }
                if tick.isMultiple(of: 60) { await Task.yield() }
            }
            writer.endSession(atSourceTime: end)
            sound.finish()
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? AppleMovie.Failure.incomplete }
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
    }
}
#endif
