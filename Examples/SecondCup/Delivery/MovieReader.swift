import AVFoundation

/// Validate only what a new reader can recover from the final, muxed URL.
/// Separate passes keep the decoder from buffering one track behind the other.
enum MovieReader {
    static func verify(_ url: URL, against expected: MovieContract) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let videos = try await asset.loadTracks(withMediaType: .video)
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        let tracks = try await asset.load(.tracks)
        guard tracks.count == 2, videos.count == 1, sounds.count == 1,
              let video = videos.first, let audio = sounds.first else {
            throw DeliveryFailure("Expected exactly one video and one audio track, found \(videos.count) video, \(sounds.count) audio, \(tracks.count) total")
        }

        let end = CMTime(value: Int64(expected.frames.count), timescale: 30)
        let duration = try await asset.load(.duration)
        guard duration == end else {
            throw DeliveryFailure("Expected \(expected.frames.count) frames / \(end.seconds) s, found \(duration.seconds) s")
        }
        for track in [video, audio] {
            let range = try await track.load(.timeRange)
            guard range.start == .zero, range.duration == end else {
                throw DeliveryFailure("\(track.mediaType.rawValue) track spans \(range.start.seconds)...\(range.end.seconds) s, expected 0...\(end.seconds) s")
            }
        }

        let (size, rate, transform, formats) = try await video.load(.naturalSize, .nominalFrameRate, .preferredTransform, .formatDescriptions)
        guard formats.count == 1, let format = formats.first, CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_AppleProRes422HQ else {
            throw DeliveryFailure("Expected ProRes 422 HQ (apch), found \(formats.map(subtype))")
        }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        guard dimensions.width == expected.width, dimensions.height == expected.height,
              size == CGSize(width: expected.width, height: expected.height), transform.isIdentity, rate == 30 else {
            throw DeliveryFailure("Expected \(expected.width)×\(expected.height) upright at 30 fps, got \(dimensions.width)×\(dimensions.height), size \(size), transform \(transform), \(rate) fps")
        }
        let tags = CMFormatDescriptionGetExtensions(format) as? [String: Any]
        let rec709 = [
            (kCMFormatDescriptionExtension_ColorPrimaries, AVVideoColorPrimaries_ITU_R_709_2),
            (kCMFormatDescriptionExtension_TransferFunction, AVVideoTransferFunction_ITU_R_709_2),
            (kCMFormatDescriptionExtension_YCbCrMatrix, AVVideoYCbCrMatrix_ITU_R_709_2)
        ]
        for (key, value) in rec709 {
            let tag = tags?[key as String] as? String
            guard tag == value else { throw DeliveryFailure("Expected Rec. 709 \(key), found \(tag ?? "untagged")") }
        }
        let audioFormats = try await audio.load(.formatDescriptions)
        guard audioFormats.count == 1, let stream = audioFormats.first?.audioStreamBasicDescription,
              stream.mFormatID == kAudioFormatMPEG4AAC, stream.mSampleRate == 48_000, stream.mChannelsPerFrame == 2 else {
            throw DeliveryFailure("Expected stereo AAC at 48000 Hz, got \(audioFormats.map(subtype)), \(String(describing: audioFormats.first?.audioStreamBasicDescription))")
        }

        print("Decoding \(url.lastPathComponent), \(expected.width)×\(expected.height) apch/709, 30 fps, stereo AAC 48 kHz")
        var picture = try await PictureCheck(expected)
        try read(asset, video, settings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]) {
            try picture.consume($0)
        }
        try picture.finish()
        var mix = SoundCheck(expected)
        try read(asset, audio, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false
        ]) { try mix.consume($0) }
        try mix.finish()
    }

    private static func subtype(_ description: CMFormatDescription) -> String {
        let code = CMFormatDescriptionGetMediaSubType(description)
        return String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, as: UTF8.self)
    }

    private static func read(_ asset: AVAsset, _ track: AVAssetTrack, settings: [String: Any],
                             consume: (CMSampleBuffer) throws -> Void) throws {
        try Task.checkCancellation()
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw DeliveryFailure("Cannot decode \(track.mediaType.rawValue)") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? DeliveryFailure("Cannot start \(track.mediaType.rawValue) decoder") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let sample = output.copyNextSampleBuffer() else { return false }
            try consume(sample)
            return true
        }) {}
        guard reader.status == .completed else { throw reader.error ?? DeliveryFailure("Incomplete \(track.mediaType.rawValue) decode") }
    }
}

/// Aggregate one AAC packet at a time. A loud track with arbitrary noise or a
/// misplaced effect must not pass on peak level alone.
struct SoundCheck {
    let expected: MovieContract
    private var cursor = 0
    private var peak = SIMD2<Float>.zero
    private struct Match {
        var dot = 0.0, reference = 0.0, decoded = 0.0
        var correlation: Double { dot / max(1e-12, sqrt(reference * decoded)) }
    }
    // Compare with the same waveform one simulation tick early and late.
    // An effect that rings across several frames can still be out of sync.
    private var matches: [[Match]]

    init(_ expected: MovieContract) {
        self.expected = expected
        matches = Array(repeating: [Match(), Match(), Match()], count: expected.sounds.count)
    }

    mutating func consume(_ buffer: CMSampleBuffer) throws {
        let pts = buffer.presentationTimeStamp
        guard pts.isNumeric, let block = buffer.dataBuffer, buffer.numSamples > 0 else {
            throw DeliveryFailure("Invalid PCM at sample \(cursor)")
        }
        let count = buffer.numSamples
        let bytes = count * 2 * MemoryLayout<Float>.size
        guard CMBlockBufferGetDataLength(block) == bytes else {
            throw DeliveryFailure("Expected \(bytes) bytes of interleaved stereo Float PCM at \(pts.seconds) s")
        }
        var pcm = [Float](repeating: 0, count: count * 2)
        let status = pcm.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!)
        }
        guard status == noErr else { throw DeliveryFailure("Cannot read PCM at \(pts.seconds) s (status \(status))") }
        try consume(pcm, pts: pts)
    }

    mutating func consume(_ pcm: [Float], pts: CMTime) throws {
        let stamp = CMTimeConvertScale(pts, timescale: 48_000, method: .roundHalfAwayFromZero)
        let start = Int(stamp.value), end = start + pcm.count / 2
        // AAC may return decoder preroll and a padded last packet. Only count
        // media on the verified track interval. Never close gaps by concatenation.
        guard pts == stamp, start >= -2_112, end <= expected.sampleCount + 1_024,
              max(0, start) == cursor else {
            throw DeliveryFailure("PCM discontinuity at \(cursor)/48000 s, got \(pts.seconds) s through sample \(end)")
        }
        let stop = min(end, expected.sampleCount)
        guard stop > cursor else { return }
        for index in ((cursor - start) * 2)..<((stop - start) * 2) {
            guard pcm[index].isFinite else { throw DeliveryFailure("Non-finite PCM at sample \(start + index / 2)") }
            let channel = index % 2
            peak[channel] = max(peak[channel], abs(pcm[index]))
        }
        for (index, cue) in expected.sounds.enumerated() {
            let onset = cue.tick * 800 - expected.frames.lowerBound * 1_600
            for position in 0..<3 {
                let origin = onset + (position - 1) * 800
                let lo = max(cursor, origin), hi = min(stop, origin + cue.reference.count)
                guard hi > lo else { continue }
                var match = matches[index][position]
                for sample in lo..<hi {
                    let i = (sample - start) * 2
                    let actual = Double(pcm[i] + pcm[i + 1]) * 0.5
                    let reference = Double(cue.reference[sample - origin])
                    match.dot += reference * actual
                    match.reference += reference * reference
                    match.decoded += actual * actual
                }
                matches[index][position] = match
            }
        }
        cursor = stop
    }

    func finish() throws {
        guard cursor == expected.sampleCount else {
            throw DeliveryFailure("Decoded \(cursor) stereo sample frames, expected \(expected.sampleCount) at 48 kHz")
        }
        for (cue, probes) in zip(expected.sounds, matches) {
            let early = probes[0].correlation, score = probes[1].correlation, late = probes[2].correlation
            print(String(format: "  %@ tick %d, correlation at −1/0/+1 tick %.3f / %.3f / %.3f", cue.name, cue.tick, early, score, late))
            guard score >= 0.35, score > max(early, late), probes[1].decoded > 0.00001 else {
                throw DeliveryFailure("Missing or mistimed \(cue.name) at record tick \(cue.tick) (\(cue.tick - expected.frames.lowerBound * 2) ticks into file). Expected correlation ≥ 0.35 and higher than at either neighbouring tick. Check cue, gain and AAC alignment.")
            }
        }
        if !matches.isEmpty, min(peak.x, peak.y) < 0.0001 {
            throw DeliveryFailure("An expected stereo channel is silent. L/R peaks \(peak.x), \(peak.y)")
        }
        print("  \(cursor) stereo sample frames, L/R peaks \(peak.x), \(peak.y), \(matches.count) matched cues")
    }
}
