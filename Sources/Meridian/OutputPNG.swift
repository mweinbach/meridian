import Foundation

extension HDRFrame {
    /// Lossless sRGB PNG. Pass `compress: true` to zlib-compress the scanlines when
    /// `zlib` is available; the default writes uncompressed blocks for speed.
    public func png(settings: RenderSettings, compress: Bool = false) -> Data {
        let width = settings.width, height = settings.height
        let row = 3 * width
        let rgb = [UInt8](unsafeUninitializedCapacity: row * height) { buffer, initialized in
            encode(settings, into: buffer, components: 3)
            initialized = buffer.count
        }
        return Self.png(width: width, height: height, rgb: rgb, compress: compress)
    }

    /// Encode packed 8-bit sRGB triples in top-to-bottom row order. Dimensions must
    /// be valid render sizes and the buffer must contain exactly one triple per pixel.
    public static func png(width: Int, height: Int, rgb: [UInt8], compress: Bool = false) -> Data {
        precondition(RenderSettings.validSize(width, height) && rgb.count == width * height * 3)
        let output = PNGScanlines(width: width, height: height, format: .rgb, compress: compress)
        output.append(rgb)
        return output.finish()
    }

    static func png(width: Int, height: Int, components: Int, bytes: [UInt8]) -> Data {
        let output = PNGScanlines(width: width, height: height, format: components == 4 ? .rgba : .rgb)
        output.append(bytes)
        return output.finish()
    }
}

/// Build one PNG in scanline order. Material baking, painting and map export
/// can discard each band as soon as these bytes have been written.
final class PNGScanlines {
    enum Format: Int { case gray8 = 1, gray16 = 2, rgb = 3, rgba = 4, rgb16 = 6 }

    private let row, height: Int
    private var idatOffset = 0
    private var data = Data([137, 80, 78, 71, 13, 10, 26, 10])
    private var y = 0
    private var a: UInt64 = 1, b: UInt64 = 0
    #if canImport(zlib)
    private let compressor: TextureDeflate?
    #endif

    init(width: Int, height: Int, format: Format, compress: Bool = false, view: DisplayTransform? = nil) {
        self.height = height
        row = format.rawValue * width
        #if canImport(zlib)
        compressor = compress ? TextureDeflate(stride: format.rawValue) : nil
        #endif
        data.reserveCapacity(63 + (row + 6) * height)
        word(13)
        data.append(contentsOf: "IHDR".utf8)
        word(UInt32(width))
        word(UInt32(height))
        let type: UInt8 = format == .gray16 || format == .gray8 ? 0 : (format == .rgba ? 6 : 2)
        data.append(contentsOf: [format == .gray16 || format == .rgb16 ? 16 : 8, type, 0, 0, 0])
        checksum(from: 12)
        // Leave historical Filmic, untagged textures and data maps byte-identical.
        if let view, view != .filmic, view.isSDR {
            if view.signal.transfer == .sRGB {
                word(1)
                let start = data.count
                data.append(contentsOf: "sRGB".utf8)
                data.append(0)
                checksum(from: start)
            } else {
                word(4)
                let gamma = data.count
                data.append(contentsOf: "gAMA".utf8)
                word(41667) // 1 / 2.4
                checksum(from: gamma)
                word(32)
                let chroma = data.count
                data.append(contentsOf: "cHRM".utf8)
                let xy = view.signal.primaries.chromaticities
                for i in [6, 7, 0, 1, 2, 3, 4, 5] { word(UInt32((xy[i] * 100000).rounded())) }
                checksum(from: chroma)
            }
        }
        idatOffset = data.count
        word(0) // IDAT length is known when the last scanline arrives.
        data.append(contentsOf: "IDAT".utf8)
        #if canImport(zlib)
        if compressor != nil { return }
        #endif
        data.append(contentsOf: [0x78, 0x01])
    }

    private func word(_ value: UInt32) {
        withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
    }

    private func checksum(from start: Int) {
        let crc = data.withUnsafeBytes { bytes in
            TexturePNG.checksum(bytes.bindMemory(to: UInt8.self), start..<bytes.count)
        }
        word(crc)
    }

    func append(_ bytes: [UInt8]) {
        precondition(bytes.count.isMultiple(of: row) && y + bytes.count / row <= height)
        #if canImport(zlib)
        if let compressor {
            y += bytes.count / row
            compressor.add(bytes, row: row, last: y == height, into: &data)
            return
        }
        #endif
        // Stored DEFLATE blocks are portable and preserve previous asset bytes.
        // Split a scanline at 65,535 bytes when it cannot fit in one block.
        for start in stride(from: 0, to: bytes.count, by: row) {
            y += 1
            var i = start
            while i < start + row {
                let filter = i == start ? 1 : 0
                let count = min(65535, start + row - i + filter)
                let lo = UInt8(truncatingIfNeeded: count), hi = UInt8(count >> 8)
                let end = i + count - filter
                let final = y == height && end == start + row
                data.append(contentsOf: [final ? 1 : 0, lo, hi, ~lo, ~hi])
                if filter == 1 { data.append(0) }
                data.append(contentsOf: bytes[i..<end])
                i = end
            }
            b += a // filter byte = 0
            for byte in bytes[start..<(start + row)] { a += UInt64(byte); b += a }
            a %= 65521
            b %= 65521
        }
    }

    func finish() -> Data {
        precondition(y == height)
        #if canImport(zlib)
        if compressor == nil { word(UInt32(b << 16 | a)) }
        #else
        word(UInt32(b << 16 | a))
        #endif
        withUnsafeBytes(of: UInt32(data.count - idatOffset - 8).bigEndian) {
            data.replaceSubrange(idatOffset..<(idatOffset + 4), with: $0)
        }
        checksum(from: idatOffset + 4)
        word(0)
        data.append(contentsOf: "IEND".utf8)
        checksum(from: data.count - 4)
        return data
    }
}

#if canImport(zlib)
import zlib

/// Keep a single zlib stream across bands. Filtering against the preceding
/// pixel works across arbitrary band boundaries with one row of history.
private final class TextureDeflate {
    private let stream: UnsafeMutablePointer<z_stream>
    private let pixelStride: Int
    private var output = [UInt8](repeating: 0, count: 65_536)

    init?(stride: Int) {
        pixelStride = stride
        let state = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        state.initialize(to: z_stream())
        guard deflateInit_(state, Z_BEST_SPEED, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            state.deinitialize(count: 1)
            state.deallocate()
            return nil
        }
        stream = state
    }

    deinit {
        deflateEnd(stream)
        stream.deinitialize(count: 1)
        stream.deallocate()
    }

    func add(_ bytes: [UInt8], row: Int, last: Bool, into png: inout Data) {
        let rows = bytes.count / row
        var filtered = [UInt8](repeating: 0, count: bytes.count + rows)
        for y in 0..<rows {
            let i = y * row, j = i + y
            filtered[j] = 1 // Sub
            for x in 0..<pixelStride { filtered[j + x + 1] = bytes[i + x] }
            for x in pixelStride..<row { filtered[j + x + 1] = bytes[i + x] &- bytes[i + x - pixelStride] }
        }
        filtered.withUnsafeMutableBufferPointer { buffer in
            stream.pointee.next_in = buffer.baseAddress!
            stream.pointee.avail_in = UInt32(buffer.count)
            output.withUnsafeMutableBufferPointer { scratch in
                repeat {
                    stream.pointee.next_out = scratch.baseAddress!
                    stream.pointee.avail_out = UInt32(scratch.count)
                    let status = deflate(stream, last ? Z_FINISH : Z_NO_FLUSH)
                    precondition(status == Z_OK || status == Z_STREAM_END)
                    png.append(scratch.baseAddress!, count: scratch.count - Int(stream.pointee.avail_out))
                    if status == Z_STREAM_END { break }
                } while last || stream.pointee.avail_in > 0
            }
        }
    }
}
#endif

public extension Texture2D {
    /// Export the original level, including cutout alpha. Data maps are linear.
    func png(sRGB: Bool = true) -> Data {
        let level = levels[0]
        let gray = !sRGB && level.isGray16
        let hasAlpha = !gray && (0..<level.count).contains { level[$0].w < 1 }
        let format: PNGScanlines.Format = gray ? .gray16 : (hasAlpha ? .rgba : .rgb)
        let output = PNGScanlines(width: level.width, height: level.height, format: format,
                                  compress: level.count > Level.packingThreshold)
        var row = [UInt8]()
        row.reserveCapacity(level.width * format.rawValue)
        for y in 0..<level.height {
            row.removeAll(keepingCapacity: true)
            for x in 0..<level.width {
                let p = level[y * level.width + x]
                if gray {
                    let code = UInt16((p.x * 65535).rounded())
                    row.append(UInt8(code >> 8))
                    row.append(UInt8(truncatingIfNeeded: code))
                } else {
                    row.append(pngByte(p.x, sRGB: sRGB))
                    row.append(pngByte(p.y, sRGB: sRGB))
                    row.append(pngByte(p.z, sRGB: sRGB))
                    if hasAlpha { row.append(pngByte(p.w)) }
                }
            }
            output.append(row)
        }
        return output.finish()
    }
}
