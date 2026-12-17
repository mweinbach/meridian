import Foundation
import Meridian
#if os(macOS)
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
#endif

extension Catalog {
    static let movieReport = Operation("Open a finished movie and report its size, frame rate, frame count, length, codec and sound level, with a contact sheet of its decoded frames. Use it to check a delivered file. macOS only.", required: ["path"], [
        "path": "project .mp4 or .mov to read", "frames": "evenly spaced frames on the sheet, 1...24, default 6",
        "at": "seconds of the one frame to show instead of a sheet", "png": "also save the picture here",
        "width": "width of each frame on the sheet in pixels, 64...1920, default 426, or 1280 with at",
    ])
}

struct MovieReport: Encodable, Sendable {
    struct Sound: Encodable, Sendable {
        var codec: String, sampleRate: Double, channels: Int
        /// Loudest sample in dBFS, or nil if every sample is zero.
        var peak: Double?
    }
    var path: String, codec: String, width: Int, height: Int
    var fps: Double, frames: Int, seconds: Double
    var sound: Sound?
    /// Times of the frames shown, left to right and then down.
    var shown: [Double]
}

#if os(macOS)
private final class Answer<T: Sendable>: @unchecked Sendable { var result: Result<T, Error>? }
#endif

extension AgentSession {
    func movieReport(_ a: Arguments) throws -> any Encodable {
        #if os(macOS)
        let path = try expanded(a.string("path"))
        let url = try project().resolve(path)
        guard ["mp4", "mov"].contains(url.pathExtension.lowercased()) else { throw Fault("Expected .mp4 or .mov") }
        guard FileManager.default.fileExists(atPath: url.path) else { throw Fault("No movie at \(path)", code: "notFound") }
        let count = try a.integer("frames", default: 6)
        guard (1...24).contains(count) else { throw Fault("frames must be 1...24") }
        let moment = try a.fields["at"] == nil ? nil : a.double("at", default: 0, in: 0...86400)
        guard moment == nil || a.fields["frames"] == nil else { throw Fault("Give at or frames, not both") }
        let width = try a.integer("width", default: moment == nil ? 426 : 1280)
        guard (64...1920).contains(width) else { throw Fault("width must be 64...1920") }
        let output = try a.optionalString("png").map { try file($0, suffix: ".png") }
        let (report, picture) = try waiting { try await Self.read(url, path: path, count: count, at: moment, width: width) }
        try output.map { try picture.write(to: $0, options: .atomic) }
        onPicture?(picture)
        return report
        #else
        throw Fault("movieReport requires macOS")
        #endif
    }

    #if os(macOS)
    /// The session answers one request at a time, so it waits here for AVFoundation.
    private func waiting<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
        let box = Answer<T>(), done = DispatchSemaphore(value: 0)
        Task.detached {
            do { box.result = .success(try await body()) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.result!.get()
    }

    private static func code(_ formats: [CMFormatDescription]) -> String {
        guard let format = formats.first else { return "unknown" }
        let value = format.mediaSubType.rawValue
        return String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    private static func read(_ url: URL, path: String, count: Int, at moment: Double?, width: Int) async throws -> (MovieReport, Data) {
        let asset = AVURLAsset(url: url)
        guard let video = try? await asset.loadTracks(withMediaType: .video).first else { throw Fault("\(path) holds no video this Mac can read") }
        let (size, transform, rate, formats, range) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions, .timeRange)
        let shape = size.applying(transform), seconds = range.duration.seconds
        guard seconds > 0, shape.width != 0, shape.height != 0 else { throw Fault("\(path) has no frames") }
        if let moment, moment >= seconds { throw Fault("at is past the end. The movie lasts \(seconds) s") }
        let reader = try AVAssetReader(asset: asset), samples = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        reader.add(samples)
        reader.startReading()
        var frames = 0
        while let sample = samples.copyNextSampleBuffer() { frames += sample.numSamples }
        guard reader.status == .completed, frames > 0 else { throw Fault("\(path) is incomplete or damaged") }

        let times = moment.map { [$0] } ?? (0..<count).map { (Double($0) + 0.5) / Double(count) * seconds }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let cell = CGSize(width: width, height: max(1, Int((Double(width) * abs(shape.height / shape.width)).rounded())))
        let columns = times.count <= 2 ? times.count : times.count <= 4 ? 2 : times.count <= 9 ? 3 : 4
        let rows = (times.count + columns - 1) / columns
        guard let sheet = CGContext(data: nil, width: Int(cell.width) * columns, height: Int(cell.height) * rows, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw Fault("Could not make the contact sheet")
        }
        sheet.interpolationQuality = .high
        var shown: [Double] = []
        for (i, time) in times.enumerated() {
            let (image, actual) = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 60_000))
            shown.append((actual.seconds * 1000).rounded() / 1000)
            sheet.draw(image, in: CGRect(origin: CGPoint(x: Int(cell.width) * (i % columns), y: Int(cell.height) * (rows - 1 - i / columns)), size: cell))
        }
        let data = NSMutableData()
        guard let image = sheet.makeImage(),
              let file = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw Fault("Could not make the contact sheet") }
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else { throw Fault("Could not make the contact sheet") }
        return (MovieReport(path: path, codec: code(formats), width: Int(abs(shape.width)), height: Int(abs(shape.height)), fps: Double(rate),
                            frames: frames, seconds: seconds, sound: try await sound(asset), shown: shown), data as Data)
    }

    private static func sound(_ asset: AVAsset) async throws -> MovieReport.Sound? {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let formats = try await track.load(.formatDescriptions)
        guard let basic = formats.first?.audioStreamBasicDescription else { return nil }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(output)
        reader.startReading()
        var peak: Float = 0
        while let sample = output.copyNextSampleBuffer() {
            guard let bytes = try? sample.dataBuffer?.dataBytes() else { continue }
            bytes.withUnsafeBytes { raw in
                for value in raw.bindMemory(to: Float.self) { peak = max(peak, abs(value)) }
            }
        }
        return .init(codec: code(formats), sampleRate: basic.mSampleRate, channels: Int(basic.mChannelsPerFrame),
                     peak: peak > 0 ? (200 * log10(Double(peak))).rounded() / 10 : nil)
    }
    #endif
}
