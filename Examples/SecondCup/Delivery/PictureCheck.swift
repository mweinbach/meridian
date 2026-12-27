import AppKit
import AVFoundation

/// A small, independent typesetting reference for Meridian's SDR subtitle band.
/// Compare white strokes with the spaces between them, ignoring the moving
/// background, antialiasing fringe and the absolute brightness of the shot.
private struct Lettering {
    let text: String
    private let ink, gaps: [SIMD2<Int>]

    @MainActor init(text: String, width: Int, height: Int) throws {
        self.text = text
        let outer = max(1, CGFloat(height) / 650)
        let scale = min(outer, CGFloat(width) / 530, CGFloat(height) / 320)
        let span = min(CGFloat(width) / scale - 88, 720)
        let strip = Int(ceil(scale * 96))
        guard strip <= height, let canvas = CGContext(data: nil, width: width, height: strip,
              bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let pixels = canvas.data else {
            throw DeliveryFailure("Could not create the \(width)×\(strip) caption reference")
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
        canvas.scaleBy(x: scale, y: scale)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let style: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 17, weight: .medium), .foregroundColor: NSColor.white, .paragraphStyle: paragraph
        ]
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let line = text as NSString
        let size = line.boundingRect(with: CGSize(width: span, height: CGFloat(height) / scale * 0.5),
                                     options: options, attributes: style).size
        line.draw(with: CGRect(x: (CGFloat(width) / scale - span) / 2, y: 53, width: span, height: ceil(size.height)),
                  options: options, attributes: style)

        canvas.flush()
        let mask = pixels.assumingMemoryBound(to: UInt8.self)
        let margin = max(0, (width - Int(ceil(size.width * scale))) / 2)
        var strokes = [SIMD2<Int>](), spaces = [SIMD2<Int>]()
        for y in 0..<strip {
            let row = y * width * 4
            let xs = margin..<(width - margin)
            guard xs.contains(where: { mask[row + $0 * 4] >= 190 }) else { continue }
            for x in xs {
                let value = mask[row + x * 4]
                if value >= 190 { strokes.append(.init(x, height - strip + y)) }
                if value <= 15 { spaces.append(.init(x, height - strip + y)) }
            }
        }
        guard strokes.count > 20, spaces.count > 20 else { throw DeliveryFailure("No readable lettering for '\(text)'") }
        func thin(_ points: [SIMD2<Int>]) -> [SIMD2<Int>] {
            stride(from: 0, to: points.count, by: max(1, points.count / 512)).map { points[$0] }
        }
        ink = thin(strokes)
        gaps = thin(spaces)
    }

    func contrast(_ pixels: UnsafePointer<UInt8>, row: Int) -> Double {
        func green(_ points: [SIMD2<Int>]) -> Double {
            var sum = 0
            for p in points { sum += Int(pixels[p.y * row + p.x * 4 + 1]) }
            return Double(sum) / Double(points.count * 255)
        }
        return green(ink) - green(gaps)
    }
}

struct PictureCheck {
    let expected: MovieContract
    private let lettering: [Lettering]
    private var count = 0, peakBytes = 0
    private var previous = [UInt8]()
    private var differences = [Double]()
    private var minimumContrast = 1.0

    @MainActor init(_ expected: MovieContract) throws {
        self.expected = expected
        lettering = try expected.captions.map {
            try Lettering(text: $0.text, width: expected.width, height: expected.height)
        }
    }

    mutating func consume(_ sample: CMSampleBuffer) throws {
        let frame = expected.frames.lowerBound + count
        let pts = CMTime(value: Int64(count), timescale: 30)
        // AVAssetReader can omit duration on decompressed ProRes frames.
        // Consecutive PTS checks and the verified video track end still bound every frame.
        guard count < expected.frames.count, sample.numSamples == 1, sample.presentationTimeStamp == pts,
              !sample.duration.isValid || sample.duration == CMTime(value: 1, timescale: 30) else {
            throw DeliveryFailure("Record frame \(frame + 1) expected PTS \(count)/30 and duration 1/30 s, got \(sample.presentationTimeStamp.seconds) s for \(sample.duration.seconds) s")
        }
        guard let image = sample.imageBuffer, CVPixelBufferGetWidth(image) == expected.width,
              CVPixelBufferGetHeight(image) == expected.height,
              CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else {
            throw DeliveryFailure("Record frame \(frame + 1) is missing a readable \(expected.width)×\(expected.height) BGRA picture")
        }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let data = CVPixelBufferGetBaseAddress(image) else { throw DeliveryFailure("No pixels at frame \(frame + 1)") }
        let row = CVPixelBufferGetBytesPerRow(image)
        peakBytes = max(peakBytes, CVPixelBufferGetDataSize(image))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        try checkCaption(frame, pixels: pixels, row: row)

        // The top three quarters exclude captions. Hold only the previous RGB
        // grid and one scalar change per frame, regardless of master resolution.
        var grid = [UInt8]()
        grid.reserveCapacity(96 * 40 * 3)
        for y in 0..<40 {
            let line = pixels.advanced(by: (y * 2 + 1) * expected.height / 108 * row)
            for x in 0..<96 {
                let offset = (x * 2 + 1) * expected.width / 192 * 4
                grid.append(line[offset])
                grid.append(line[offset + 1])
                grid.append(line[offset + 2])
            }
        }
        if expected.cuts.contains(frame) || expected.cuts.contains(frame + 1) {
            // A switch to black or a dropped picture can have a large delta too.
            let green = stride(from: 1, to: grid.count, by: 3).map { grid[$0] }
            if let lo = green.min(), let hi = green.max(), Int(hi) - Int(lo) < 12 {
                throw DeliveryFailure("Nearly flat picture beside a cut at record frame \(frame + 1), green channel spans \(lo)...\(hi)")
            }
        }
        var change = 0
        for i in previous.indices { change += abs(Int(previous[i]) - Int(grid[i])) }
        differences.append(Double(change) / Double(grid.count * 255))
        previous = grid
        count += 1
    }

    private mutating func checkCaption(_ frame: Int, pixels: UnsafePointer<UInt8>, row: Int) throws {
        let wanted = expected.captions.first { $0.frames.contains(frame) }?.text
        var best = 0.0, observed: String?
        for stencil in lettering {
            let contrast = stencil.contrast(pixels, row: row)
            if contrast > best {
                best = contrast
                observed = stencil.text
            }
        }
        if best < 0.40 { observed = nil }
        guard observed == wanted else {
            throw DeliveryFailure("Caption mismatch at record frame \(frame + 1) (\(frame * 2)/60 s). Expected '\(wanted ?? "none")', decoded '\(observed ?? "none")', best glyph contrast \(best)")
        }
        if wanted != nil { minimumContrast = min(minimumContrast, best) }
    }

    func finish() throws {
        guard count == expected.frames.count else {
            throw DeliveryFailure("Decoded \(count) pictures for record frames \(expected.frames), expected \(expected.frames.count)")
        }
        for cut in expected.cuts {
            let i = cut - expected.frames.lowerBound
            guard i >= 2, i + 1 < count else { throw DeliveryFailure("Need both neighbours of cut at frame \(cut + 1)") }
            let change = differences[i], neighbour = max(differences[i - 1], differences[i + 1])
            guard change > max(0.018, 2 * neighbour) else {
                throw DeliveryFailure("No distinct cut at frame \(cut + 1). RGB change \(change), adjacent motion \(neighbour). Check shot order, camera and frame timing.")
            }
            print(String(format: "  Cut at record frame %d, RGB change %.3f (adjacent %.3f)", cut + 1, change, neighbour))
        }
        print("  \(count) decoded frames on the 30 fps grid, largest pixel buffer \(peakBytes) bytes")
        let windows = expected.captions.filter { $0.frames.overlaps(expected.frames) }.count
        if windows > 0 {
            print(String(format: "  %d caption windows matched frame by frame, minimum contrast %.3f", windows, minimumContrast))
        }
    }
}
