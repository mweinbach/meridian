import Foundation
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo

extension AVAssetTrack {
    /// The track can start with an empty edit before its first visible picture.
    func pictureRange(_ range: CMTimeRange) async throws -> CMTimeRange {
        let segments = try await load(.segments)
        guard let first = segments.first(where: { !$0.isEmpty }) else { return range }
        return CMTimeRange(start: max(range.start, first.timeMapping.target.start), end: range.end)
    }
}
#endif

/// Metadata only. Neither snapshots nor simulation forks carry decoded frames.
public struct VideoInfo: Codable, Equatable, Sendable {
    public let width, height, ticks: Int
    public let fps: Double
    public let hasAudio: Bool
    public internal(set) var color: VideoColor?
}

extension Game {
    public var videos: [String: VideoInfo] { assets.videos.mapValues(\.info) }
}

struct VideoFile: Sendable {
    let url: URL
    let info: VideoInfo
    let origin: Double
    let stamp: VideoStamp

    init(_ url: URL) throws {
        self.url = url
        stamp = try VideoStamp(url)
        #if canImport(AVFoundation)
        let result: (VideoInfo, Double) = try readMedia {
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw TrackError("no video stream") }
            let (size, transform, rate, extent) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate, .timeRange)
            let range = try await track.pictureRange(extent)
            let shape = CGRect(origin: .zero, size: size).applying(transform)
            guard (0...86_400).contains(range.duration.seconds), range.duration.seconds > 0,
                  range.start.seconds.isFinite, (1...16384).contains(shape.width), (1...16384).contains(shape.height),
                  rate.isFinite, rate >= 0 else { throw TrackError("invalid dimensions or duration (maximum 24 hours)") }
            let audio = try await asset.loadTracks(withMediaType: .audio).first != nil
            let format = try await track.load(.formatDescriptions).first
            // Round the exact track time up once. A floating conversion can
            // add a spurious blank tick at an integral out point.
            let ticks = Int(range.duration.convertScale(60, method: .roundAwayFromZero).value)
            return (VideoInfo(width: Int(shape.width.rounded()), height: Int(shape.height.rounded()), ticks: ticks,
                              fps: Double(rate), hasAudio: audio, color: try VideoColor(format: format)), range.start.seconds)
        }
        info = result.0
        origin = result.1
        #else
        throw TrackError("Video requires AVFoundation on an Apple platform")
        #endif
    }
}

#if canImport(AVFoundation)
/// Edit playback has synchronous frame and sound callbacks. Keep AVFoundation's
/// asynchronous loads off the caller's actor, including when Studio is scrubbing.
private final class MediaResult<T>: @unchecked Sendable {
    var value: Result<T, Error>?
}

func readMedia<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
    let box = MediaResult<T>(), done = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.value = .success(try await work()) } catch { box.value = .failure(error) }
        done.signal()
    }
    done.wait()
    return try box.value!.get()
}

/// A decoder belongs to one playing clip. Pictures use presentation times,
/// including variable frame rates, rotation metadata and nonzero track starts.
private final class VideoDecoder {
    let media: VideoFile
    let asset: AVURLAsset
    private var frames: VideoPictures?
    private var audio = [Int: [Float]]()

    init(_ media: VideoFile) {
        self.media = media
        asset = AVURLAsset(url: media.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    }

    func picture(tick: Double, width: Int, height: Int) throws -> HDRFrame {
        let live = try frames ?? VideoPictures(asset: asset, color: media.info.color)
        frames = live
        return try live.picture(tick: tick, width: width, height: height)
    }

    /// Decode one second of stereo PCM surrounding a request. Index by sample
    /// presentation time so gaps and a delayed sound track stay on the movie clock.
    func chunks(from first: Int, through last: Int) throws -> [Int: [Float]] {
        if audio[first] != nil, audio[last] != nil { return audio }
        let begin = max(0, first - 1), end = min(media.info.ticks, max(begin + 60, last + 1))
        let origin = media.origin
        audio = try readMedia { [asset] in
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [:] }
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: origin + Double(begin) / 60, preferredTimescale: 48_000),
                                           duration: CMTime(value: Int64(end - begin), timescale: 60))
            let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false
            ])
            guard reader.canAdd(output) else { throw TrackError("cannot decode source sound") }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? TrackError("cannot start source sound") }
            var pcm = [Float](repeating: 0, count: (end - begin) * 1600)
            while let sample = output.copyNextSampleBuffer() {
                guard let block = sample.dataBuffer else { throw TrackError("no PCM data in movie") }
                let pts = sample.presentationTimeStamp.seconds
                guard pts.isFinite else { throw TrackError("missing audio presentation time") }
                let stamp = Int(((pts - origin) * 48_000).rounded()) - begin * 800
                let lo = max(0, stamp), hi = min(pcm.count / 2, stamp + sample.numSamples)
                if hi <= lo { continue }
                let status = pcm.withUnsafeMutableBytes { raw in
                    CMBlockBufferCopyDataBytes(block, atOffset: (lo - stamp) * 8, dataLength: (hi - lo) * 8,
                                               destination: raw.baseAddress!.advanced(by: lo * 8))
                }
                guard status == noErr else { throw TrackError("incomplete PCM data in movie") }
            }
            if let error = reader.error { throw error }
            return Dictionary(uniqueKeysWithValues: (begin..<end).map { i in
                let offset = (i - begin) * 1600
                return (i, Array(pcm[offset..<(offset + 1600)]))
            })
        }
        return audio
    }
}
#endif

/// Retain only live decoder state. The same asset may play from two different
/// in-points at the same time, so readers are keyed by clip, not asset name.
final class EditMedia {
    let videos: [String: VideoMedia]
    var preview = false
    #if canImport(AVFoundation)
    private var readers = [Int: VideoDecoder]()
    #endif

    init(_ game: Game) { videos = game.assets.videos }

    func release(except clips: Set<Int>) {
        #if canImport(AVFoundation)
        readers = readers.filter { clips.contains($0.key) }
        #endif
    }

    #if canImport(AVFoundation)
    private func decoder(_ span: EditTimeline.Span) throws -> VideoDecoder {
        guard let key = span.clip.video, let media = videos[key] else { throw TrackError("Missing video '\(span.clip.label)'") }
        let file = try media.file(forPreview: preview, key: key)
        if let existing = readers[span.index], existing.media.url == file.url { return existing }
        let made = VideoDecoder(file)
        readers[span.index] = made
        return made
    }
    #endif

    func picture(_ span: EditTimeline.Span, at tick: Double, width: Int, height: Int) throws -> HDRFrame {
        #if canImport(AVFoundation)
        do { return try decoder(span).picture(tick: tick, width: width, height: height) }
        catch { throw TrackError("Video \(span.clip.label) at source tick \(tick): \(error)") }
        #else
        throw TrackError("Video \(span.clip.label) requires AVFoundation")
        #endif
    }

    func frame(_ span: EditTimeline.Span, at tick: Double, settings: RenderSettings, grade: CompositeStack?,
               frameIndex: Int, assetRoot: URL?, outputSize: Bool) throws -> HDRFrame {
        let frame = try picture(span, at: tick, width: settings.renderWidth, height: settings.renderHeight)
        if let grade {
            guard grade.requiredPasses.isEmpty else {
                throw TrackError("Video \(span.clip.label) has no simulated render passes for this clip grade")
            }
            return try Compositor.applyIfActive(grade, to: frame, settings: settings, passes: nil,
                                                frameIndex: frameIndex, assetRoot: assetRoot)
        }
        return outputSize ? frame.resampled(to: settings) : frame
    }

    func mix(_ span: EditTimeline.Span, at tick: Int, gain: (Double, Double), into mix: inout [Float]) throws {
        #if canImport(AVFoundation)
        guard let key = span.clip.video, videos[key]?.info.hasAudio == true, gain.0 > 0 || gain.1 > 0 else { return }
        let tail = tick >= span.record.upperBound
        let local = Double(tick - (tail ? span.record.upperBound : span.record.lowerBound))
        let low = Double(tail ? span.source.upperBound : span.source.lowerBound)
        let high = Double(tail ? span.sequenceDuration : span.source.upperBound)
        guard low < high else { return }
        func position(_ offset: Double) -> Double {
            let x = local + offset
            let warp = span.speedRamp.map { tail ? $0.tailOffset(after: x) : $0.sourceOffset(at: x) }
            let halfSample = 0.5 / Double(EditAudioMixer.framesPerTick)
            return min(high - halfSample, max(low + halfSample, low + (warp ?? x * span.clip.effectiveSpeed)))
        }
        let first = max(Int(low), Int(position(0)) - 1), last = min(Int(high) - 1, Int(position(1)) + 1)
        do {
            let chunks = try decoder(span).chunks(from: first, through: last)
            EditAudioMixer.resample(chunks: chunks, sourceTick: { position((Double($0) + 0.5) / 800) },
                                    gain: gain, into: &mix)
        } catch { throw TrackError("Video \(key) sound at record tick \(tick): \(error)") }
        #endif
    }
}
