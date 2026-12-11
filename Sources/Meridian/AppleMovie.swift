#if os(macOS)
import Accelerate
import AVFoundation
import CoreMedia
import CoreVideo

/// Offline capture runs on the simulation clock. The encoder provides
/// backpressure, so slow shots take longer to export without losing frames.
@available(macOS 26, *)
@MainActor public enum AppleMovie {
    public enum Failure: Error { case invalidSettings, unavailableEncoder, missingBuffer, conversionFailed, incomplete }

    public struct Report: Sendable {
        public let frames, integratedFrames, renderedPoses: Int
    }

    /// Capture a copy and atomically publish it after the video and audio
    /// encoders have both drained. Zero degrees preserves point sampling.
    /// A nonzero shutter must cover at least one 60 Hz simulation interval.
    @discardableResult
    public static func export(_ source: Game, to url: URL, renderer: AppleRenderer,
                              settings: RenderSettings, ticks: Int, fps: Int = 30,
                              shutter: Double = 0, hud: Bool = true, audio: Bool = true,
                              input: (Int, Game) throws -> Input = { _, _ in Input() }) async throws -> Report {
        let w = settings.width, h = settings.height
        guard url.isFileURL, ["mp4", "mov"].contains(url.pathExtension.lowercased()),
              w.isMultiple(of: 2), h.isMultiple(of: 2), (1...216000).contains(ticks),
              [24, 25, 30, 60].contains(fps) else { throw Failure.invalidSettings }
        try MovieShutter.validate(shutter, fps: fps)
        let schedule = MovieShutter(ticks: ticks, fps: fps, degrees: shutter)
        let game = try source.fork()
        let movie = url.pathExtension.lowercased() == "mov"
        let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
        let files = FileManager.default
        let videoURL = audio ? temp.deletingPathExtension().appendingPathExtension("video.mp4") : temp
        let audioURL = temp.deletingPathExtension().appendingPathExtension("audio.mov")
        defer {
            try? files.removeItem(at: temp)
            if audio {
                try? files.removeItem(at: videoURL)
                try? files.removeItem(at: audioURL)
            }
        }
        // A single simulation cannot supply seconds of one track ahead of
        // another. Encode independently, then interleave compressed packets
        // with a passthrough export. The current pose and exposure stay resident.
        let writer = try AVAssetWriter(outputURL: videoURL, fileType: audio || !movie ? .mp4 : .mov)
        let soundtrack = try audio ? AVAssetWriter(outputURL: audioURL, fileType: .mov) : nil
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            // rgba8() has already applied the display transform. Carry
            // that transfer curve through H.264 and the audio remux.
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(1_000_000, min(80_000_000, w * h * fps / 3)),
                AVVideoExpectedSourceFrameRateKey: fps, AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ])
        guard writer.canAdd(video) else { throw Failure.unavailableEncoder }
        let format = CVPixelBufferCreationAttributes(pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
                                                      size: CVImageSize(width: w, height: h))
        let pictures = writer.inputPixelBufferReceiver(for: video, pixelBufferAttributes: format)
        let sound: AVAssetWriterInput.SampleBufferReceiver?
        if let soundtrack {
            let track = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192000
            ])
            guard soundtrack.canAdd(track) else { throw Failure.unavailableEncoder }
            sound = soundtrack.inputReceiver(for: track)
        } else { sound = nil }
        let stream = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8,
            mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        let pcm = try CMAudioFormatDescription(audioStreamBasicDescription: stream)
        var frame = 0, integrated = 0, renders = 0, mixer = GameSound()
        var exposure = MovieExposure()
        var previous: MoviePose?
        var overlay: MissionOverlay.Snapshot?
        let end = CMTime(value: Int64(ticks), timescale: 60)
        do {
            try writer.start()
            try soundtrack?.start()
            writer.startSession(atSourceTime: .zero)
            soundtrack?.startSession(atSourceTime: .zero)
            guard let pool = pictures.pixelBufferPool else { throw Failure.missingBuffer }
            for tick in 0..<ticks {
                try Task.checkCancellation()
                let control = try input(tick, game)
                // Adjacent windows can share a boundary pose. Render it once
                // and feed both exposures before stepping the simulation.
                var rendered: HDRFrame?
                while frame < schedule.frames, schedule[frame].first <= tick {
                    let window = schedule[frame]
                    if previous?.continues(into: game) != false {
                        if hud && exposure.samples == 0 { overlay = MissionOverlay.Snapshot(game) }
                        let image: HDRFrame
                        if let rendered { image = rendered }
                        else {
                            image = try autoreleasepool { try renderer.render(game.scene(aspect: settings.renderAspect), settings: settings) }
                            rendered = image
                            renders += 1
                        }
                        exposure.add(image, weight: window.weight(at: tick))
                        if tick < window.last {
                            previous = MoviePose(game)
                            break
                        }
                    }
                    // A cut closes the old shutter before the new pose can
                    // contribute. Tone mapping and UI run once per output.
                    let pixels = try autoreleasepool {
                        var rgba = exposure.image.rgba8(settings: settings)
                        if let overlay { _ = try MissionOverlay.composite(overlay, into: &rgba, settings: settings, movie: true) }
                        return try pixelBuffer(pool, rgba: &rgba, width: w, height: h)
                    }
                    try await pictures.append(pixels, with: CMTime(value: Int64(frame), timescale: Int32(fps)))
                    if exposure.samples > 1 { integrated += 1 }
                    exposure = MovieExposure()
                    previous = nil
                    frame += 1
                }
                if let sound {
                    mixer.update(game)
                    let buffer = try audioBuffer(mixer.render(frames: 800), format: pcm, tick: tick)
                    try await sound.append(buffer)
                }
                game.step(control)
                if tick.isMultiple(of: 6) { await Task.yield() }
            }
            guard frame == schedule.frames else { throw Failure.incomplete }
            writer.endSession(atSourceTime: end)
            soundtrack?.endSession(atSourceTime: end)
            pictures.finish()
            sound?.finish()
            await writer.finishWriting()
            await soundtrack?.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? Failure.incomplete }
            if let soundtrack {
                guard soundtrack.status == .completed else { throw soundtrack.error ?? Failure.incomplete }
                try await combine(video: videoURL, audio: audioURL, end: end, destination: temp, type: movie ? .mov : .mp4)
            }
        } catch {
            if soundtrack?.status == .writing { soundtrack?.cancelWriting() }
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
        try Task.checkCancellation()
        if files.fileExists(atPath: url.path) { _ = try files.replaceItemAt(url, withItemAt: temp) }
        else { try files.moveItem(at: temp, to: url) }
        return Report(frames: frame, integratedFrames: integrated, renderedPoses: renders)
    }

    private static func combine(video: URL, audio: URL, end: CMTime, destination: URL, type: AVFileType) async throws {
        let composition = AVMutableComposition()
        let range = CMTimeRange(start: .zero, end: end)
        for (url, mediaType) in [(video, AVMediaType.video), (audio, AVMediaType.audio)] {
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: mediaType).first,
                  let output = composition.addMutableTrack(withMediaType: mediaType, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw Failure.incomplete }
            try output.insertTimeRange(range, of: source, at: .zero)
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
        else { throw Failure.unavailableEncoder }
        try await export.export(to: destination, as: type)
    }

    private static func pixelBuffer(_ pool: CVMutablePixelBuffer.Pool, rgba: inout [UInt8],
                                    width: Int, height: Int) throws -> CVReadOnlyPixelBuffer {
        var output = try pool.makeMutablePixelBuffer()
        try output.accessUnsafeMutableRawPlaneBytes { planes in
            guard let plane = planes.first else { throw Failure.missingBuffer }
            try rgba.withUnsafeMutableBytes { source in
                var input = vImage_Buffer(data: source.baseAddress, height: UInt(height), width: UInt(width), rowBytes: width * 4)
                var destination = vImage_Buffer(data: plane.bytes.baseAddress, height: UInt(height), width: UInt(width),
                                                rowBytes: plane.properties.bytesPerRow)
                guard vImagePermuteChannels_ARGB8888(&input, &destination, [2, 1, 0, 3], vImage_Flags(kvImageNoFlags)) == kvImageNoError
                else { throw Failure.conversionFailed }
            }
        }
        return CVReadOnlyPixelBuffer(output)
    }

    private static func audioBuffer(_ samples: [Float], format: CMAudioFormatDescription, tick: Int) throws
        -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent> {
        let data = try CMBlockBuffer(length: samples.count * MemoryLayout<Float>.stride)
        try samples.withUnsafeBytes { try data.replaceDataBytes(with: $0) }
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000),
                                        presentationTimeStamp: CMTime(value: Int64(tick), timescale: 60),
                                        decodeTimeStamp: .invalid)
        let sample = try CMSampleBuffer(dataBuffer: data, formatDescription: format, numSamples: samples.count / 2,
                                        sampleTimings: [timing], sampleSizes: [8])
        return CMReadySampleBuffer(unsafeBuffer: sample)
    }
}
#endif
