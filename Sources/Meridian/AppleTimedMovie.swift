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
        let settings = try plan.settings(for: shot), transform = plan.transform(for: shot)
        // The soundtrack's simulation is copied before the picture source starts stepping.
        let listener = plan.audio ? try soundGame(plan, game: game) : nil
        let source = try RenderTimed.source(plan, game: game, ticks: ticks, base: base)
        var mixer = GameSound()
        let sound: ((Int) throws -> [Float])? = listener.map { listener in
            { _ in
                mixer.update(listener)
                defer { listener.step(Input()) }
                return mixer.render(frames: 800)
            }
        }
        return try await write(plan, to: url, settings: settings, transform: transform, ticks: ticks, sound: sound, picture: { frame in
            let made = try RenderTimed.frame(plan, source: source, game: game, frame: frame, renderer: frames, settings: plan.settings)
            return (made.image, made.renders, made.renders)
        }, progress: progress)
    }

    /// An edit: its clips mixed at every shutter sample, with the edit's own soundtrack.
    @discardableResult
    nonisolated(nonsending) public static func export(_ edit: TimedEdit, to url: URL, frames: FrameRenderer,
                              progress: (Int, Int) -> Void = { _, _ in }) async throws -> AppleMovie.Report {
        let plan = edit.plan, player = plan.audio ? try edit.soundPlayer() : nil
        let sound: ((Int) throws -> [Float])? = player.map { player in
            { _ in
                let mix = try player.sound()
                try player.step()
                return mix
            }
        }
        return try await write(plan, to: url, settings: plan.settings, transform: plan.transform, ticks: edit.timeline.duration,
                               sound: sound, picture: { try edit.frame($0, renderer: frames, settings: plan.settings, display: true) },
                               progress: progress)
    }

    /// Encode `picture` for every frame, then `sound` for every tick, and publish the movie at `url`.
    nonisolated(nonsending) static func write(_ plan: RenderJobPlan, to url: URL, settings: RenderSettings, transform: DisplayTransform, ticks: Int,
                      sound: ((Int) throws -> [Float])?, picture: (Int) throws -> Picture,
                      progress: (Int, Int) -> Void) async throws -> AppleMovie.Report {
        let codec = plan.codec, fps = plan.fps, w = settings.width, h = settings.height, audio = sound != nil
        guard url.isFileURL, ["mp4", "mov"].contains(url.pathExtension.lowercased()), w.isMultiple(of: 2), h.isMultiple(of: 2),
              (1...216000).contains(ticks), !plan.hud, plan.hdr == nil || transform.isHDR
        else { throw AppleMovie.Failure.invalidSettings }
        let meter = plan.hdr?.measure == true ? LightMeter(transform) : nil
        let count = MovieShutter(ticks: ticks, fps: fps, degrees: plan.shutter).frames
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
        let end = CMTime(value: Int64(ticks), timescale: 60)
        var renders = 0, integrated = 0
        do {
            try writer.start()
            writer.startSession(atSourceTime: .zero)
            guard let pool = pictures.pixelBufferPool else { throw AppleMovie.Failure.missingBuffer }
            for frame in 0..<count {
                try Task.checkCancellation()
                let made = try autoreleasepool { try picture(frame) }
                renders += made.renders
                if made.samples > 1 { integrated += 1 }
                let pixels = try autoreleasepool {
                    if deep {
                        return try AppleMovie.deepBuffer(pool, made.image, hud: nil, settings: settings, transform: transform, meter: meter)
                    }
                    var rgba = made.image.rgba8(settings: settings)
                    return try AppleMovie.pixelBuffer(pool, rgba: &rgba, width: w, height: h)
                }
                try await pictures.append(pixels, with: CMTime(value: Int64(frame), timescale: Int32(fps)))
                progress(frame, count)
                await Task.yield()
            }
            writer.endSession(atSourceTime: end)
            pictures.finish()
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? AppleMovie.Failure.incomplete }
            if let sound {
                try await soundtrack(ticks: ticks, to: audioURL, end: end, mix: sound)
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
        return AppleMovie.Report(frames: count, integratedFrames: integrated, renderedPoses: renders, light: meter?.light)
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
    nonisolated(nonsending) static func soundtrack(ticks: Int, to url: URL, end: CMTime, mix: (Int) throws -> [Float]) async throws {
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
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        do {
            for tick in 0..<ticks {
                try Task.checkCancellation()
                try await sound.append(AppleMovie.audioBuffer(mix(tick), format: pcm, tick: tick))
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
