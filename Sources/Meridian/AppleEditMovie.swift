#if os(macOS)
import AVFoundation
import CoreMedia
import CoreVideo

/// Movie export of an edit: clips mixed in scene-linear light, then tone
/// mapped once per frame; the soundtrack carries each clip's own mix.
@available(macOS 26, *)
public enum AppleEditMovie {
    /// Runs on the caller's actor, so a host can encode off the main thread.
    /// `hud` burns in the caption of the clip with the most picture weight.
    @discardableResult
    nonisolated(nonsending) public static func export(_ player: EditPlayer, base: Game, to url: URL, frames: FrameRenderer, settings: RenderSettings,
                              fps: Int = 24, shutter: Double = 0, hud: Bool = false, audio: Bool = true, codec: MovieCodec = .h264,
                              transform: DisplayTransform = .filmic, hdr: MovieHDR? = nil, animatic: Bool = false,
                              progress: (Int, Int) -> Void = { _, _ in }) async throws -> AppleMovie.Report {
        let w = settings.width, h = settings.height, ticks = player.duration
        guard url.isFileURL, ["mp4", "mov"].contains(url.pathExtension.lowercased()), player.tick == 0,
              w.isMultiple(of: 2), h.isMultiple(of: 2), (1...216000).contains(ticks),
              [24, 25, 30, 60].contains(fps), transform != .linear, !transform.isHDR || codec.supportsHDR, !(hud && transform.isHDR),
              !codec.requiresMOV || url.pathExtension.lowercased() == "mov", hdr == nil || transform.isHDR
        else { throw AppleMovie.Failure.invalidSettings }
        let meter = hdr?.measure == true ? LightMeter(transform) : nil
        try MovieShutter.validate(shutter, fps: fps)
        let schedule = MovieShutter(ticks: ticks, fps: fps, degrees: animatic ? 0 : shutter)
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
        let soundtrack = try audio ? AVAssetWriter(outputURL: audioURL, fileType: .mov) : nil
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: AppleMovie.videoSettings(codec, transform, w, h, fps, hdr: hdr))
        guard writer.canAdd(video) else { throw AppleMovie.Failure.unavailableEncoder }
        let deep = codec != .h264 || transform != .filmic
        let format = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: deep ? kCVPixelFormatType_64ARGB : kCVPixelFormatType_32BGRA),
            size: CVImageSize(width: w, height: h))
        let pictures = writer.inputPixelBufferReceiver(for: video, pixelBufferAttributes: format)
        let sound: AVAssetWriterInput.SampleBufferReceiver?
        if let soundtrack {
            let track = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192000
            ])
            guard soundtrack.canAdd(track) else { throw AppleMovie.Failure.unavailableEncoder }
            sound = soundtrack.inputReceiver(for: track)
        } else { sound = nil }
        let stream = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8,
            mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        let pcm = try CMAudioFormatDescription(audioStreamBasicDescription: stream)
        let stills = animatic ? try RenderEdit.stills(player, base: base, renderer: frames, settings: settings, display: true) : nil
        var frame = 0, integrated = 0, renders = stills?.count ?? 0
        var exposure = MovieExposure(), previous: EditPlayer.Pose?
        var overlay: MissionOverlay.Snapshot?
        let end = CMTime(value: Int64(ticks), timescale: 60)
        do {
            try writer.start()
            try soundtrack?.start()
            writer.startSession(atSourceTime: .zero)
            soundtrack?.startSession(atSourceTime: .zero)
            guard let pool = pictures.pixelBufferPool else { throw AppleMovie.Failure.missingBuffer }
            for tick in 0..<ticks {
                try Task.checkCancellation()
                var mixed: HDRFrame?
                while frame < schedule.frames, schedule[frame].first <= tick {
                    let window = schedule[frame]
                    if previous?.continues(into: player) != false {
                        if hud && exposure.samples == 0 { overlay = player.caption.map { MissionOverlay.Snapshot(caption: $0) } }
                        if mixed == nil {
                            if let stills { mixed = RenderEdit.held(stills, player.layers, settings: settings) }
                            else {
                                mixed = try autoreleasepool { try player.picture(frames, settings: settings, display: true) }
                                renders += player.layers.filter { $0.weight > 0 }.count
                            }
                        }
                        exposure.add(mixed!, weight: window.weight(at: tick))
                        if tick < window.last {
                            previous = player.pose
                            break
                        }
                    }
                    let image = exposure.image
                    let pixels: CVReadOnlyPixelBuffer
                    if deep {
                        var heads: (plain: [UInt8], drawn: [UInt8])?
                        if let overlay { heads = try await AppleMovie.deepHeads(overlay, image, settings: settings, transform: transform) }
                        pixels = try autoreleasepool {
                            try AppleMovie.deepBuffer(pool, image, hud: heads, settings: settings, transform: transform, meter: meter)
                        }
                    } else {
                        var rgba = image.rgba8(settings: settings)
                        if let overlay { rgba = try await AppleMovie.heads(overlay, over: rgba, settings: settings) }
                        pixels = try autoreleasepool { try AppleMovie.pixelBuffer(pool, rgba: &rgba, width: w, height: h) }
                    }
                    try await pictures.append(pixels, with: CMTime(value: Int64(frame), timescale: Int32(fps)))
                    progress(frame, schedule.frames)
                    if exposure.samples > 1 { integrated += 1 }
                    exposure = MovieExposure()
                    previous = nil
                    overlay = nil
                    frame += 1
                }
                if let sound { try await sound.append(AppleMovie.audioBuffer(player.sound(), format: pcm, tick: tick)) }
                if stills != nil && sound == nil { player.skip() } else { try player.step() }
                if tick.isMultiple(of: 6) { await Task.yield() }
            }
            guard frame == schedule.frames else { throw AppleMovie.Failure.incomplete }
            writer.endSession(atSourceTime: end)
            soundtrack?.endSession(atSourceTime: end)
            pictures.finish()
            sound?.finish()
            await writer.finishWriting()
            await soundtrack?.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? AppleMovie.Failure.incomplete }
            if let soundtrack {
                guard soundtrack.status == .completed else { throw soundtrack.error ?? AppleMovie.Failure.incomplete }
                try await AppleMovie.combine(video: videoURL, audio: audioURL, end: end, destination: temp, type: movie ? .mov : .mp4)
            }
        } catch {
            if soundtrack?.status == .writing { soundtrack?.cancelWriting() }
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
        try Task.checkCancellation()
        if let meter { try await AppleMovie.stamp(temp, light: meter.light) }
        if files.fileExists(atPath: url.path) { _ = try files.replaceItemAt(url, withItemAt: temp) }
        else { try files.moveItem(at: temp, to: url) }
        return AppleMovie.Report(frames: frame, integratedFrames: integrated, renderedPoses: renders, light: meter?.light)
    }
}
#endif
