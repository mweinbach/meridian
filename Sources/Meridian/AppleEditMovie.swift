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
                              grade: CompositeStack? = nil, assetRoot: URL? = nil,
                              frameRange: ClosedRange<Int>? = nil,
                              progress: (Int, Int) -> Void = { _, _ in }) async throws -> AppleMovie.Report {
        let w = settings.width, h = settings.height, ticks = player.duration
        guard url.isFileURL, ["mp4", "mov"].contains(url.pathExtension.lowercased()), player.tick == 0,
              w.isMultiple(of: 2), h.isMultiple(of: 2), (1...216000).contains(ticks),
              [24, 25, 30, 60].contains(fps), transform != .linear, !transform.isHDR || codec.supportsHDR, !(hud && transform.isHDR),
              !codec.requiresMOV || url.pathExtension.lowercased() == "mov", hdr == nil || transform.isHDR
        else { throw AppleMovie.Failure.invalidSettings }
        let meter = hdr?.measure == true ? LightMeter(transform) : nil
        let masterGrade = Compositor.activeEditGrade(item: grade, edit: player.edit.grade)
        if let masterGrade { try masterGrade.validate() }
        let masterNeeded = masterGrade?.requiredPasses ?? []
        let hasOverlays = player.edit.overlays?.isEmpty == false
        let uniformOutput = settings.scale != 1 && player.hasAnyGrade(jobGrade: grade)
        try MovieShutter.validate(shutter, fps: fps)
        let schedule = MovieShutter(ticks: ticks, fps: fps, degrees: animatic ? 0 : shutter)
        let activeRange: Range<Int>
        if let frameRange {
            guard schedule.frames > 0, frameRange.lowerBound >= 0, frameRange.upperBound < schedule.frames else {
                throw AppleMovie.Failure.invalidSettings
            }
            activeRange = frameRange.lowerBound..<(frameRange.upperBound + 1)
        } else {
            activeRange = 0..<schedule.frames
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
        let stills = animatic ? try RenderEdit.stills(player, base: base, renderer: frames, settings: settings,
                                                      display: true, grade: grade, assetRoot: assetRoot) : nil
        var masterTracer: PassTracer?
        var frame = 0, written = 0, integrated = 0, renders = stills?.count ?? 0
        var exposure = MovieExposure(), previous: EditPlayer.Pose?, masterPassData: PassFrame?
        var overlay: MissionOverlay.Snapshot?
        let end = frameRange == nil
            ? CMTime(value: Int64(ticks), timescale: 60)
            : CMTime(value: Int64(max(1, endSample - startSample)), timescale: 48_000)
        do {
            try writer.start()
            try soundtrack?.start()
            writer.startSession(atSourceTime: .zero)
            soundtrack?.startSession(atSourceTime: .zero)
            guard let pool = pictures.pixelBufferPool else { throw AppleMovie.Failure.missingBuffer }
            let lastAudioTick = sound == nil ? 0 : (endSample + 799) / 800
            for tick in 0..<ticks {
                if frame >= activeRange.upperBound && (sound == nil || tick >= lastAudioTick) { break }
                try Task.checkCancellation()
                var mixed: HDRFrame?
                while frame < activeRange.upperBound, schedule[frame].first <= tick {
                    let window = schedule[frame], inRange = activeRange.contains(frame)
                    if previous?.continues(into: player) != false {
                        if inRange {
                            if exposure.samples == 0 {
                                if hud { overlay = player.caption.map { MissionOverlay.Snapshot(caption: $0) } }
                                if !masterNeeded.isEmpty {
                                    masterPassData = try player.traceMasterPasses(for: masterNeeded, settings: settings,
                                                                                  indirect: frames.indirect, tracer: &masterTracer)
                                }
                            }
                            if mixed == nil {
                                if let stills { mixed = RenderEdit.held(stills, player.layers, timeline: player.timeline, settings: settings) }
                                else {
                                    mixed = try autoreleasepool {
                                        try player.picture(frames, settings: settings, display: true,
                                                           grade: grade, frameIndex: frame, assetRoot: assetRoot,
                                                           applyMasterGrade: false)
                                    }
                                    renders += player.layers.filter { $0.weight > 0 }.count
                                }
                            }
                            let sample = uniformOutput && mixed!.width != settings.width ? mixed!.resampled(to: settings) : mixed!
                            exposure.add(sample, weight: window.weight(at: tick))
                        }
                        if tick < window.last {
                            if inRange { previous = player.pose }
                            break
                        }
                    }
                    if inRange {
                        let image: HDRFrame
                        if let masterGrade {
                            image = try autoreleasepool {
                                try Compositor.applyIfActive(masterGrade, to: exposure.image, settings: settings,
                                                             passes: masterPassData, frameIndex: frame, assetRoot: assetRoot)
                            }
                        } else {
                            image = exposure.image
                        }
                        let pixels: CVReadOnlyPixelBuffer
                        if deep {
                            var heads: (plain: [UInt8], drawn: [UInt8])?
                            if let overlay { heads = try await AppleMovie.deepHeads(overlay, image, settings: settings, transform: transform) }
                            pixels = try autoreleasepool {
                                if hasOverlays {
                                    return try deepBuffer(pool, image, hud: heads, overlays: player.edit.overlays,
                                                          overlayTick: window.first, texture: base.texture,
                                                          settings: settings, transform: transform, meter: meter)
                                }
                                return try AppleMovie.deepBuffer(pool, image, hud: heads, settings: settings, transform: transform, meter: meter)
                            }
                        } else {
                            var rgba = image.rgba8(settings: settings)
                            if hasOverlays {
                                EditOverlayRenderer.apply(player.edit.overlays, at: window.first, toRGBA8: &rgba,
                                                          width: w, height: h, transform: transform, texture: base.texture)
                            }
                            if let overlay { rgba = try await AppleMovie.heads(overlay, over: rgba, settings: settings) }
                            pixels = try autoreleasepool { try AppleMovie.pixelBuffer(pool, rgba: &rgba, width: w, height: h) }
                        }
                        let outIndex = frame - activeRange.lowerBound
                        try await pictures.append(pixels, with: CMTime(value: Int64(outIndex), timescale: Int32(fps)))
                        written += 1
                        progress(outIndex, activeRange.count)
                        if exposure.samples > 1 { integrated += 1 }
                    }
                    exposure = MovieExposure()
                    previous = nil
                    overlay = nil
                    masterPassData = nil
                    frame += 1
                }
                if let sound, tick < lastAudioTick {
                    let samples = try player.sound()
                    if frameRange == nil {
                        try await sound.append(AppleMovie.audioBuffer(samples, format: pcm, tick: tick))
                    } else {
                        try await appendTrimmedAudio(samples, tick: tick, startSample: startSample, endSample: endSample,
                                                     format: pcm, to: sound)
                    }
                }
                if stills != nil && sound == nil { player.skip() } else { try player.step() }
                if tick.isMultiple(of: 6) { await Task.yield() }
            }
            guard frame == activeRange.upperBound else { throw AppleMovie.Failure.incomplete }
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
        return AppleMovie.Report(frames: written, integratedFrames: integrated, renderedPoses: renders, light: meter?.light)
    }

    /// Append the slice of one 800-frame stereo 48 kHz tick buffer overlapping `[startSample, endSample)`.
    nonisolated(nonsending) static func appendTrimmedAudio(
        _ samples: [Float], tick: Int, startSample: Int, endSample: Int,
        format: CMAudioFormatDescription, to receiver: AVAssetWriterInput.SampleBufferReceiver
    ) async throws {
        let tickStart = tick * 800
        let lo = max(startSample, tickStart)
        let hi = min(endSample, tickStart + 800)
        guard lo < hi else { return }
        let slice = Array(samples[((lo - tickStart) * 2)..<((hi - tickStart) * 2)])
        let data = try CMBlockBuffer(length: slice.count * MemoryLayout<Float>.stride)
        try slice.withUnsafeBytes { try data.replaceDataBytes(with: $0) }
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                        presentationTimeStamp: CMTime(value: Int64(lo - startSample), timescale: 48_000),
                                        decodeTimeStamp: .invalid)
        let sample = try CMSampleBuffer(dataBuffer: data, formatDescription: format, numSamples: slice.count / 2,
                                        sampleTimings: [timing], sampleSizes: [8])
        try await receiver.append(CMReadySampleBuffer(unsafeBuffer: sample))
    }

    /// 16-bit big-endian ARGB with display transform, edit overlays and optional HUD applied.
    static func deepBuffer(_ pool: CVMutablePixelBuffer.Pool, _ image: HDRFrame,
                           hud: (plain: [UInt8], drawn: [UInt8])?,
                           overlays: [EditOverlay]?, overlayTick: Int,
                           texture: (String) -> Texture2D?,
                           settings: RenderSettings, transform: DisplayTransform,
                           meter: LightMeter? = nil) throws -> CVReadOnlyPixelBuffer {
        let w = settings.width, h = settings.height
        var rgb = transform.rgb16(image, settings: settings)
        EditOverlayRenderer.apply(overlays, at: overlayTick, toRGB16: &rgb,
                                  width: w, height: h, transform: transform, texture: texture)
        meter?.add(rgb)
        if let (plain, rgba) = hud {
            for p in 0..<(plain.count / 4) where rgba[p * 4..<p * 4 + 3] != plain[p * 4..<p * 4 + 3] {
                for c in 0..<3 { rgb[p * 3 + c] = UInt16(rgba[p * 4 + c]) * 257 }
            }
        }
        var output = try pool.makeMutablePixelBuffer()
        try output.accessUnsafeMutableRawPlaneBytes { planes in
            guard let plane = planes.first else { throw AppleMovie.Failure.missingBuffer }
            let row = plane.properties.bytesPerRow
            for y in 0..<h {
                let line = plane.bytes.baseAddress!.advanced(by: y * row).assumingMemoryBound(to: UInt16.self)
                for x in 0..<w {
                    let i = (y * w + x) * 3
                    line[x * 4] = UInt16(65535).bigEndian
                    line[x * 4 + 1] = rgb[i].bigEndian
                    line[x * 4 + 2] = rgb[i + 1].bigEndian
                    line[x * 4 + 3] = rgb[i + 2].bigEndian
                }
            }
        }
        return CVReadOnlyPixelBuffer(output)
    }
}
#endif
