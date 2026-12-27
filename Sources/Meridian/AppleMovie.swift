#if os(macOS)
import Accelerate
import AVFoundation
import CoreMedia
import CoreVideo

/// Offline capture runs on the simulation clock. The encoder provides
/// backpressure, so slow shots take longer to export without losing frames.
@available(macOS 26, *)
public enum AppleMovie {
    public enum Failure: Error { case invalidSettings, unavailableEncoder, missingBuffer, conversionFailed, incomplete }

    public struct Report: Sendable {
        public let frames, integratedFrames, renderedPoses: Int
        public var temporal: TemporalDenoiseReport? = nil
        /// Light levels measured from the frames, when the export was asked to.
        public var light: ContentLight? = nil
    }

    /// Capture a copy and atomically publish it after the video and audio
    /// encoders have both drained. Zero degrees preserves point sampling.
    /// A nonzero shutter must cover at least one 60 Hz simulation interval.
    @discardableResult @MainActor
    public static func export(_ source: Game, to url: URL, renderer: AppleRenderer,
                              settings: RenderSettings, ticks: Int, fps: Int = 30, fpsDenominator: Int = 1,
                              shutter: Double = 0, hud: Bool = true, audio: Bool = true,
                              codec: MovieCodec = .h264, transform: DisplayTransform = .filmic,
                              grade: CompositeStack? = nil, assetRoot: URL? = nil,
                              input: (Int, Game) throws -> Input = { _, _ in Input() }) async throws -> Report {
        let frames = FrameRenderer(name: renderer.name, indirect: true) { scene, settings, _ in
            try renderer.render(scene, settings: settings)
        }
        return try await export(source, to: url, frames: frames, settings: settings, ticks: ticks, fps: fps,
                                fpsDenominator: fpsDenominator,
                                shutter: shutter, hud: hud, audio: audio, codec: codec, transform: transform,
                                grade: grade, assetRoot: assetRoot, input: input)
    }

    /// Any frame source, including the path tracers. Each pose is rendered from
    /// a fresh accumulation with a seed derived from its clip tick. Runs on
    /// the caller's actor, so a host can encode off the main thread.
    @discardableResult
    nonisolated(nonsending) public static func export(_ source: Game, to url: URL, frames: FrameRenderer,
                              settings: RenderSettings, ticks: Int, fps: Int = 30, fpsDenominator: Int = 1, frameAligned: Bool = false,
                              shutter: Double = 0, hud: Bool = true, audio: Bool = true,
                              codec: MovieCodec = .h264, transform: DisplayTransform = .filmic, hdr: MovieHDR? = nil,
                              grade: CompositeStack? = nil, assetRoot: URL? = nil,
                              input: (Int, Game) throws -> Input = { _, _ in Input() },
                              progress: (Int, Int) -> Void = { _, _ in }) async throws -> Report {
        let w = settings.width, h = settings.height
        let rate = PictureRate(fps, denominator: fpsDenominator)
        guard url.isFileURL, ["mp4", "mov"].contains(url.pathExtension.lowercased()),
              w.isMultiple(of: 2), h.isMultiple(of: 2), (1...216000).contains(ticks),
              rate.supported, transform != .linear, !transform.isHDR || codec.supportsHDR,
              !(hud && transform.isHDR), !codec.requiresMOV || url.pathExtension.lowercased() == "mov",
              hdr == nil || transform.isHDR
        else { throw Failure.invalidSettings }
        let meter = hdr?.measure == true ? LightMeter(transform) : nil
        try MovieShutter.validate(shutter, fps: fps, fpsDenominator: fpsDenominator)
        let schedule = MovieShutter(ticks: ticks, fps: fps, fpsDenominator: fpsDenominator, degrees: shutter,
                                    frameAligned: frameAligned, origin: frameAligned ? source.playback?.tick ?? 0 : 0)
        let timing = MovieTiming(schedule, frames: 0..<schedule.frames)
        let game = try source.fork()
        let pinnedShot = game.playback?.shot != nil ? game.currentShot : nil
        let activeGrade = Compositor.activeGrade(item: grade, shot: pinnedShot?.grade, environment: game.currentEnvironment.grade)
        if let activeGrade { try activeGrade.validate() }
        let neededPasses = activeGrade?.requiredPasses ?? []
        let passTracer = neededPasses.isEmpty ? nil : PassTracer()
        let entityNames = neededPasses.isEmpty ? [] : game.entities.keys.sorted()
        let movie = url.pathExtension.lowercased() == "mov"
        let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
        let files = FileManager.default
        let videoURL = audio ? temp.deletingPathExtension().appendingPathExtension(codec.requiresMOV ? "video.mov" : "video.mp4") : temp
        let audioURL = temp.deletingPathExtension().appendingPathExtension("audio.mov")
        let deep = codec != .h264 || transform != .filmic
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
        let writer = try AVAssetWriter(outputURL: videoURL, fileType: codec.requiresMOV || (!audio && movie) ? .mov : .mp4)
        let soundtrack = try audio ? AVAssetWriter(outputURL: audioURL, fileType: .mov) : nil
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings(codec, transform, w, h, rate, hdr: hdr))
        writer.movieTimeScale = Int32(MovieTiming.scale)
        video.mediaTimeScale = Int32(MovieTiming.scale)
        soundtrack?.movieTimeScale = 48_000
        guard writer.canAdd(video) else { throw Failure.unavailableEncoder }
        let pixelType = deep ? kCVPixelFormatType_64ARGB : kCVPixelFormatType_32BGRA
        let format = CVPixelBufferCreationAttributes(pixelFormatType: CVPixelFormatType(rawValue: pixelType),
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
        var passData: PassFrame?
        let policy = activeGrade?.passPolicy ?? .surface
        let rays = activeGrade?.passSamples ?? (policy == .visible ? PassPolicy.defaultVisibleSamples : nil)
        var guides: PassSamples?
        let end = timing.end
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
                var renderScene: RenderScene?
                func currentScene() -> RenderScene {
                    if let renderScene { return renderScene }
                    let next = game.frameScene(indirect: frames.indirect, aspect: settings.renderAspect)
                    renderScene = next
                    return next
                }
                while frame < schedule.frames, schedule[frame].first <= tick {
                    let window = schedule[frame]
                    if previous?.continues(into: game) != false {
                        if exposure.samples == 0 {
                            if hud { overlay = MissionOverlay.Snapshot(game) }
                            if let passTracer, rays == nil {
                                passData = passTracer.render(currentScene(), previous: nil, width: w, height: h,
                                                             passes: neededPasses, matteSamples: 3, names: entityNames)
                            }
                        }
                        let image: HDRFrame
                        if let rendered { image = rendered }
                        else {
                            image = try autoreleasepool {
                                try frames.render(currentScene(), settings, FrameRenderer.seed(tick: tick))
                            }
                            rendered = image
                            renders += 1
                        }
                        let weight = window.weight(at: tick)
                        exposure.add(image, weight: weight)
                        if let passTracer, let rays {
                            if guides == nil { guides = PassSamples(width: w, height: h, passes: neededPasses, policy: policy) }
                            guides?.add(passTracer, scene: currentScene(), previous: nil, samples: rays,
                                        seed: FrameRenderer.seed(tick: tick), weight: weight)
                        }
                        if tick < window.last {
                            previous = MoviePose(game)
                            break
                        }
                    }
                    // A cut closes the old shutter before the new pose can
                    // contribute. Grading, tone mapping and UI run once per output.
                    let image: HDRFrame
                    if let activeGrade {
                        image = try autoreleasepool {
                            try Compositor.applyIfActive(activeGrade, to: exposure.image, settings: settings,
                                                         passes: guides?.frame(names: entityNames) ?? passData, frameIndex: frame, assetRoot: assetRoot)
                        }
                    } else {
                        image = exposure.image
                    }
                    let pixels: CVReadOnlyPixelBuffer
                    if deep {
                        var hud: (plain: [UInt8], drawn: [UInt8])?
                        if let overlay { hud = try await deepHeads(overlay, image, settings: settings, transform: transform) }
                        pixels = try autoreleasepool { try deepBuffer(pool, image, hud: hud, settings: settings, transform: transform, meter: meter) }
                    } else {
                        var rgba = image.rgba8(settings: settings)
                        if let overlay { rgba = try await heads(overlay, over: rgba, settings: settings) }
                        pixels = try autoreleasepool { try pixelBuffer(pool, rgba: &rgba, width: w, height: h) }
                    }
                    try await pictures.append(pixels, with: timing.presentation(frame))
                    progress(frame, schedule.frames)
                    if exposure.samples > 1 { integrated += 1 }
                    exposure = MovieExposure()
                    previous = nil
                    passData = nil
                    guides = nil
                    frame += 1
                }
                if let sound {
                    mixer.update(game)
                    try await AppleEditMovie.appendTrimmedAudio(mixer.render(frames: 800), tick: tick, startSample: 0,
                                                                endSample: timing.samples.upperBound, format: pcm, to: sound)
                }
                game.step(control)
                if tick.isMultiple(of: 6) { await Task.yield() }
            }
            guard frame == schedule.frames else { throw Failure.incomplete }
            if let sound, timing.samples.upperBound > ticks * 800 {
                try await AppleEditMovie.appendTrimmedAudio(mixer.render(frames: 800), tick: ticks, startSample: 0,
                                                            endSample: timing.samples.upperBound, format: pcm, to: sound)
            }
            writer.endSession(atSourceTime: end)
            soundtrack?.endSession(atSourceTime: timing.audioEnd)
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
        if let meter { try await stamp(temp, light: meter.light) }
        if files.fileExists(atPath: url.path) { _ = try files.replaceItemAt(url, withItemAt: temp) }
        else { try files.moveItem(at: temp, to: url) }
        return Report(frames: frame, integratedFrames: integrated, renderedPoses: renders, light: meter?.light)
    }

    static func combine(video: URL, audio: URL, end: CMTime, destination: URL, type: AVFileType) async throws {
        let composition = AVMutableComposition()
        for (url, mediaType) in [(video, AVMediaType.video), (audio, AVMediaType.audio)] {
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: mediaType).first,
                  let output = composition.addMutableTrack(withMediaType: mediaType, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw Failure.incomplete }
            // Audio is quantized to whole samples and may end just short of
            // the last picture boundary. Preserve the exact video duration.
            let limit = mediaType == .audio ? min(end, try await source.load(.timeRange).end) : end
            try output.insertTimeRange(CMTimeRange(start: .zero, end: limit), of: source, at: .zero)
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
        else { throw Failure.unavailableEncoder }
        try await export.export(to: destination, as: type)
    }

    static func pixelBuffer(_ pool: CVMutablePixelBuffer.Pool, rgba: inout [UInt8],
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

    static func audioBuffer(_ samples: [Float], format: CMAudioFormatDescription, startSample: Int) throws
        -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent> {
        let data = try CMBlockBuffer(length: samples.count * MemoryLayout<Float>.stride)
        try samples.withUnsafeBytes { try data.replaceDataBytes(with: $0) }
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000),
                                        presentationTimeStamp: CMTime(value: Int64(startSample), timescale: 48_000),
                                        decodeTimeStamp: .invalid)
        let sample = try CMSampleBuffer(dataBuffer: data, formatDescription: format, numSamples: samples.count / 2,
                                        sampleTimings: [timing], sampleSizes: [8])
        return CMReadySampleBuffer(unsafeBuffer: sample)
    }
}
#endif
