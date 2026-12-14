#if os(macOS)
import AVFoundation
import CoreMedia
import CoreVideo

/// Movie export at exact frame times: pictures from `RenderTimed` (a cache
/// or stepping, blended between ticks, shutter integrated from stratified
/// samples) and the soundtrack from a copy of the clip stepped on the 60 Hz
/// clock, since sound is mixed from the live simulation's events.
@available(macOS 26, *)
@MainActor public enum AppleTimedMovie {
    @discardableResult
    public static func export(_ plan: RenderJobPlan, game: Game, ticks: Int, base: URL, to url: URL, frames: FrameRenderer,
                              progress: (Int, Int) -> Void = { _, _ in }) async throws -> AppleMovie.Report {
        let shot = plan.item.sequence.flatMap { game.cutscenes[$0] }.flatMap { s in plan.item.shot.flatMap { s.shot(named: $0) } }
        let settings = try plan.settings(for: shot), transform = plan.transform(for: shot)
        let codec = plan.codec, fps = plan.fps, w = settings.width, h = settings.height, audio = plan.audio
        guard url.isFileURL, ["mp4", "mov"].contains(url.pathExtension.lowercased()), w.isMultiple(of: 2), h.isMultiple(of: 2),
              (1...216000).contains(ticks), !plan.hud, plan.hdr == nil || transform.isHDR
        else { throw AppleMovie.Failure.invalidSettings }
        let meter = plan.hdr?.measure == true ? LightMeter(transform) : nil
        // The soundtrack's simulation is copied before the picture source starts stepping.
        let listener = audio ? try soundGame(plan, game: game) : nil
        let source = try RenderTimed.source(plan, game: game, ticks: ticks, base: base)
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
                let (image, samples) = try autoreleasepool {
                    try RenderTimed.frame(plan, source: source, game: game, frame: frame, renderer: frames, settings: plan.settings)
                }
                renders += samples
                if samples > 1 { integrated += 1 }
                let pixels = try autoreleasepool {
                    if deep {
                        return try AppleMovie.deepBuffer(pool, image, overlay: nil, settings: settings, transform: transform, meter: meter)
                    }
                    var rgba = image.rgba8(settings: settings)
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
            if let listener { try await soundtrack(listener, ticks: ticks, to: audioURL, end: end) }
            if audio {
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

    static func soundtrack(_ game: Game, ticks: Int, to url: URL, end: CMTime) async throws {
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
        var mixer = GameSound()
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        do {
            for tick in 0..<ticks {
                try Task.checkCancellation()
                mixer.update(game)
                try await sound.append(AppleMovie.audioBuffer(mixer.render(frames: 800), format: pcm, tick: tick))
                game.step(Input())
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
