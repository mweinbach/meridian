#if canImport(AVFoundation)
@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo

/// One monotonic presentation cursor per active clip. Keep the picture on
/// screen and one sample of lookahead, regardless of track length or frame rate.
final class VideoPictures {
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let range: CMTimeRange
    private let orientation: CGAffineTransform
    private let color: VideoColor
    private var format = kCVPixelFormatType_64ARGB
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var current, next: CMSampleBuffer?
    private var cached: HDRFrame?
    private var tableTransfer: VideoColor.Transfer?
    private var table = [Float]()
    private(set) var starts = 0

    init(asset: AVURLAsset, color: VideoColor?) throws {
        self.asset = asset
        let stream = try readMedia {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw TrackError("no video stream") }
            let (range, orientation) = try await track.load(.timeRange, .preferredTransform)
            return (track, try await track.pictureRange(range), orientation)
        }
        (track, range, orientation) = stream
        self.color = color ?? VideoColor(transfer: .sRGB, primaries: .rec709, sourceRange: .unspecified, matrix: nil)
    }

    deinit { reader?.cancelReading() }

    private func open(at start: CMTime) throws {
        reader?.cancelReading()
        current = nil
        next = nil
        cached = nil
        let made = try AVAssetReader(asset: asset)
        made.timeRange = CMTimeRange(start: start, end: range.end)
        let pictures = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: format
        ])
        pictures.alwaysCopiesSampleData = false
        guard made.canAdd(pictures) else { throw TrackError("cannot decode \(color.transfer.rawValue) movie pictures") }
        made.add(pictures)
        guard made.startReading() else { throw made.error ?? TrackError("cannot start movie reader") }
        reader = made
        output = pictures
        starts += 1
    }

    private func read() throws -> CMSampleBuffer? {
        try autoreleasepool {
            if let sample = output?.copyNextSampleBuffer() {
                guard sample.presentationTimeStamp.isNumeric else { throw TrackError("missing picture presentation time") }
                return sample
            }
            if let error = reader?.error { throw error }
            return nil
        }
    }

    private func seek(_ time: CMTime) throws {
        // Start just before a jump. If this lands *inside* a long VFR hold and
        // the reader omits its leading sample, back up until we find the PTS.
        var lead = CMTime(value: 1, timescale: 1)
        while true {
            let start = max(range.start, time - lead)
            try open(at: start)
            next = try read()
            if start == range.start || (next.map { $0.presentationTimeStamp <= time } ?? false) { return }
            lead = lead + lead
        }
    }

    private func select(_ time: CMTime) throws -> CMSampleBuffer {
        if let current, current.presentationTimeStamp <= time,
           next == nil || next!.presentationTimeStamp > time { return current }
        if current == nil || current!.presentationTimeStamp > time || time.seconds - current!.presentationTimeStamp.seconds > 1 {
            try seek(time)
        }
        while let sample = next, sample.presentationTimeStamp <= time || current == nil {
            current = sample
            cached = nil
            next = try read()
        }
        guard let current else { throw TrackError("no picture at \(time.seconds)s") }
        return current
    }

    func picture(tick: Double, width: Int, height: Int) throws -> HDRFrame {
        guard tick.isFinite, (0...5_184_000).contains(tick), RenderSettings.validSize(width, height) else {
            throw TrackError("invalid source tick or picture dimensions")
        }
        let time = range.start + CMTime(seconds: tick / 60, preferredTimescale: 600_000)
        let sample: CMSampleBuffer
        do { sample = try select(time) }
        catch {
            // Older SDR codecs may only negotiate BGRA. Never demote a wide
            // gamut or HDR track or mask errors partway through a stream.
            guard format == kCVPixelFormatType_64ARGB, color.permitsByteFallback, current == nil, table.isEmpty else { throw error }
            format = kCVPixelFormatType_32BGRA
            sample = try select(time)
        }
        if let cached, cached.width == width, cached.height == height { return cached }
        guard let buffer = CMSampleBufferGetImageBuffer(sample) else { throw TrackError("no video image buffer") }
        // A decoded sample can supply tags omitted from the track header.
        // Abort if a conversion stripped a known HDR transfer function.
        let decoded = try VideoColor(format: CMSampleBufferGetFormatDescription(sample), fallback: color)
        guard (format == kCVPixelFormatType_64ARGB || decoded.permitsByteFallback),
              (color.transfer != .pq && color.transfer != .hlg) || color.transfer == decoded.transfer else {
            throw TrackError("Decoder changed the movie's \(color.transfer.rawValue) encoding")
        }
        if tableTransfer != decoded.transfer {
            let maximum = format == kCVPixelFormatType_64ARGB ? 65535 : 255
            table = (0...maximum).map { decoded.transfer.decode(Float($0) / Float(maximum)) }
            tableTransfer = decoded.transfer
        }
        let frame = try Self.linearFrame(buffer, width: width, height: height, transform: orientation,
                                         primaries: decoded.primaries, table: table)
        cached = frame
        return frame
    }

    /// AVFoundation applies the source Y'CbCr matrix and video/full-range
    /// expansion exactly once on output to full-range RGB. The samples still
    /// carry the encoded transfer and original primaries. 64ARGB is big-endian.
    static func linearFrame(_ buffer: CVPixelBuffer, width: Int, height: Int, transform: CGAffineTransform,
                            primaries: VideoColor.Primaries, table: [Float]) throws -> HDRFrame {
        let format = CVPixelBufferGetPixelFormatType(buffer), deep = format == kCVPixelFormatType_64ARGB
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard RenderSettings.validSize(width, height), (deep || format == kCVPixelFormatType_32BGRA),
              table.count == (deep ? 65536 : 256),
              RenderSettings.validSize(w, h), row >= w * (deep ? 8 : 4),
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            throw TrackError("unsupported or inaccessible video pixel buffer")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw TrackError("missing video pixels") }
        // Map output pixel centers back through the track matrix in top-left
        // raster coordinates. Normalize the bounding box even for mirrors.
        let bounds = CGRect(x: 0, y: 0, width: w, height: h).applying(transform)
        let inverse = transform.inverted()
        let stepX = bounds.width / CGFloat(width), stepY = bounds.height / CGFloat(height)
        let first = CGPoint(x: bounds.minX + stepX / 2, y: bounds.minY + stepY / 2).applying(inverse)
        nonisolated(unsafe) let input = UnsafeRawPointer(base)
        let pixels = [V3](unsafeUninitializedCapacity: width * height) { storage, count in
            nonisolated(unsafe) let dst = storage
            CompositeOps.parallelRows(height: height) { rows in
                @inline(__always) func read(_ x: Int, _ y: Int) -> V3 {
                    let line = input.advanced(by: y * row)
                    if deep {
                        let p = line.assumingMemoryBound(to: UInt16.self).advanced(by: x * 4)
                        return V3(table[Int(UInt16(bigEndian: p[1]))], table[Int(UInt16(bigEndian: p[2]))],
                                  table[Int(UInt16(bigEndian: p[3]))]) * (Float(UInt16(bigEndian: p[0])) / 65535)
                    }
                    let p = line.assumingMemoryBound(to: UInt8.self).advanced(by: x * 4)
                    return V3(table[Int(p[2])], table[Int(p[1])], table[Int(p[0])]) * (Float(p[3]) / 255)
                }
                for y in rows {
                    let left = first.x + CGFloat(y) * stepY * inverse.c - 0.5
                    let top = first.y + CGFloat(y) * stepY * inverse.d - 0.5
                    for x in 0..<width {
                        let u = min(CGFloat(w - 1), max(0, left + CGFloat(x) * stepX * inverse.a))
                        let v = min(CGFloat(h - 1), max(0, top + CGFloat(x) * stepX * inverse.b))
                        let x0 = Int(u), y0 = Int(v)
                        let dx = Float(u - CGFloat(x0)), dy = Float(v - CGFloat(y0))
                        var c = read(x0, y0)
                        if dx != 0 || dy != 0 {
                            let x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
                            c = mix(mix(c, read(x1, y0), dx), mix(read(x0, y1), read(x1, y1), dx), dy)
                        }
                        dst[y * width + x] = primaries.rec709(c)
                    }
                }
            }
            count = storage.count
        }
        return HDRFrame(width: width, height: height, pixels: pixels)
    }
}
#endif
