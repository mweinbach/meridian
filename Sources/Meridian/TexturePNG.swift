#if canImport(zlib)
import zlib
#endif

extension UnsafeBufferPointer where Element == UInt8 {
    func pngUInt32(_ i: Int) -> UInt32 {
        let high = UInt32(self[i]) << 24 | UInt32(self[i + 1]) << 16
        return high | UInt32(self[i + 2]) << 8 | UInt32(self[i + 3])
    }

    fileprivate func pngUInt16(_ i: Int) -> Int { Int(self[i]) << 8 | Int(self[i + 1]) }
}

/// PNG color types 0, 2, 3, 4 and 6, including sub-byte samples, 16-bit
/// channels, color-key transparency and Adam7. The caller selects the transfer
/// function so that material data is independent of file color metadata.
enum TexturePNG {
    private struct Header {
        let width: Int
        let height: Int
        let depth: Int
        let type: UInt8
        let channels: Int
        let interlaced: Bool

        init(_ bytes: UnsafeBufferPointer<UInt8>) throws {
            guard bytes.count >= 33, bytes.pngUInt32(8) == 13, bytes.pngUInt32(12) == 0x49484452,
                  validCRC(bytes, 12..<29), bytes[26] == 0, bytes[27] == 0, bytes[28] <= 1
            else { throw TextureError.invalidPNG }
            guard let width = Int(exactly: bytes.pngUInt32(16)), let height = Int(exactly: bytes.pngUInt32(20))
            else { throw TextureError.invalidDimensions }
            try Texture2D.Level.checkSize(width, height)
            self.width = width
            self.height = height
            self.depth = Int(bytes[24])
            self.type = bytes[25]
            self.interlaced = bytes[28] == 1
            switch (type, depth) {
            case (0, 1), (0, 2), (0, 4), (0, 8), (0, 16),
                 (3, 1), (3, 2), (3, 4), (3, 8): channels = 1
            case (2, 8), (2, 16): channels = 3
            case (4, 8), (4, 16): channels = 2
            case (6, 8), (6, 16): channels = 4
            default: throw TextureError.invalidPNG
            }
        }
    }

    private static let crcTable: [UInt32] = (0..<256).map { value in
        var x = UInt32(value)
        for _ in 0..<8 { x = (x >> 1) ^ (x & 1 == 0 ? 0 : 0xedb88320) }
        return x
    }

    private static func validCRC(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> Bool {
        checksum(bytes, range) == bytes.pngUInt32(range.upperBound)
    }

    static func checksum(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> UInt32 {
        #if canImport(zlib)
        if range.count >= 65_536 {
            return UInt32(crc32(0, bytes.baseAddress! + range.lowerBound, UInt32(range.count)))
        }
        #endif
        var crc = UInt32.max
        for i in range {
            let index = UInt8(truncatingIfNeeded: crc) ^ bytes[i]
            crc = (crc >> 8) ^ crcTable[Int(index)]
        }
        return ~crc
    }

    private struct Chunks {
        var palette: Range<Int>?
        var transparency: Range<Int>?
        let compressed: Range<Int>

        init(_ bytes: UnsafeBufferPointer<UInt8>, header: Header) throws {
            var position = 33
            var firstData: Int?, endData = 0
            while bytes.count - position >= 12 {
                let length = bytes.pngUInt32(position)
                guard length <= 0x7fff_ffff, Int(length) <= bytes.count - position - 12
                else { throw TextureError.invalidPNG }
                let type = position + 4, start = position + 8, end = start + Int(length)
                for i in type..<start {
                    let letter = bytes[i] | 32
                    guard (97...122).contains(letter) else { throw TextureError.invalidPNG }
                }
                guard bytes[type + 2] & 32 == 0, validCRC(bytes, type..<end)
                else { throw TextureError.invalidPNG }
                switch bytes.pngUInt32(type) {
                case 0x504c5445: // PLTE
                    guard palette == nil, transparency == nil, firstData == nil,
                          header.type != 0, header.type != 4, (3...768).contains(length),
                          length.isMultiple(of: 3), header.type != 3 || length / 3 <= 1 << header.depth
                    else { throw TextureError.invalidPNG }
                    palette = start..<end
                case 0x74524e53: // tRNS
                    guard transparency == nil, firstData == nil else { throw TextureError.invalidPNG }
                    switch header.type {
                    case 0, 2:
                        guard Int(length) == header.channels * 2 else { throw TextureError.invalidPNG }
                        for i in stride(from: start, to: end, by: 2) {
                            guard bytes.pngUInt16(i) < 1 << header.depth else { throw TextureError.invalidPNG }
                        }
                    case 3:
                        guard let palette, length > 0, Int(length) <= palette.count / 3
                        else { throw TextureError.invalidPNG }
                    default: throw TextureError.invalidPNG
                    }
                    transparency = start..<end
                case 0x49444154: // IDAT
                    guard firstData == nil || endData == position, header.type != 3 || palette != nil
                    else { throw TextureError.invalidPNG }
                    if firstData == nil { firstData = position }
                    endData = end + 4
                case 0x49454e44: // IEND
                    guard let firstData, length == 0, end + 4 == bytes.count else { throw TextureError.invalidPNG }
                    compressed = firstData..<endData
                    return
                default:
                    // Only ancillary chunks may be safely ignored.
                    guard bytes[type] & 32 != 0 else { throw TextureError.invalidPNG }
                }
                position = end + 4
            }
            throw TextureError.invalidPNG
        }
    }

    private struct Colors {
        let header: Header
        let transfer: TextureTransfer
        let palette: [V4]
        let transparent: SIMD3<Int>?

        init(_ bytes: UnsafeBufferPointer<UInt8>, header: Header, chunks: Chunks, sRGB: Bool) {
            self.header = header
            let maximum = header.type == 3 ? 255 : (1 << header.depth) - 1
            let transfer = TextureTransfer(maximum: maximum, sRGB: sRGB)
            self.transfer = transfer
            if header.type == 3, let entries = chunks.palette {
                var colors = [V4]()
                colors.reserveCapacity(entries.count / 3)
                for i in stride(from: entries.lowerBound, to: entries.upperBound, by: 3) {
                    var alpha: Float = 1
                    if let range = chunks.transparency, colors.count < range.count {
                        alpha = transfer.alpha(Int(bytes[range.lowerBound + colors.count]))
                    }
                    colors.append(V4(transfer.color(Int(bytes[i])), transfer.color(Int(bytes[i + 1])),
                                     transfer.color(Int(bytes[i + 2])), alpha))
                }
                palette = colors
                transparent = nil
            } else {
                palette = []
                if let start = chunks.transparency?.lowerBound {
                    let red = bytes.pngUInt16(start)
                    transparent = header.type == 0 ? SIMD3(repeating: red)
                        : SIMD3(red, bytes.pngUInt16(start + 2), bytes.pngUInt16(start + 4))
                } else {
                    transparent = nil
                }
            }
        }

        func pixel(_ bytes: [UInt8], row: Int, x: Int) throws -> V4 {
            let depth = header.depth, first = x * header.channels
            @inline(__always)
            func sample(_ channel: Int) -> Int {
                let index = first + channel
                if depth == 8 { return Int(bytes[row + index]) }
                if depth == 16 {
                    let i = row + index * 2
                    return Int(bytes[i]) << 8 | Int(bytes[i + 1])
                }
                let bit = index * depth
                return (Int(bytes[row + bit / 8]) >> (8 - depth - bit % 8)) & ((1 << depth) - 1)
            }
            let red = sample(0)
            switch header.type {
            case 3:
                guard red < palette.count else { throw TextureError.invalidPNG }
                return palette[red]
            case 0, 4:
                let gray = transfer.color(red)
                let alpha: Float = header.type == 4 ? transfer.alpha(sample(1)) : (transparent?.x == red ? 0 : 1)
                return V4(gray, gray, gray, alpha)
            default:
                let green = sample(1), blue = sample(2)
                let alpha: Float = header.type == 6 ? transfer.alpha(sample(3))
                    : (transparent == SIMD3(red, green, blue) ? 0 : 1)
                return V4(transfer.color(red), transfer.color(green), transfer.color(blue), alpha)
            }
        }
    }

    private static func unfilter(
        _ bytes: inout [UInt8], row: Int, count: Int, stride: Int, first: Bool
    ) throws {
        let filter = bytes[row - 1], previous = row - count - 1
        switch filter {
        case 0: break
        case 1:
            for i in row + stride..<row + count { bytes[i] &+= bytes[i - stride] }
        case 2:
            if !first {
                for i in 0..<count { bytes[row + i] &+= bytes[previous + i] }
            }
        case 3, 4:
            for i in 0..<count {
                let left = i < stride ? 0 : Int(bytes[row + i - stride])
                let above = first ? 0 : Int(bytes[previous + i])
                let prediction: Int
                if filter == 3 {
                    prediction = (left + above) / 2
                } else {
                    let diagonal = first || i < stride ? 0 : Int(bytes[previous + i - stride])
                    let p = left + above - diagonal
                    let a = abs(p - left), b = abs(p - above), c = abs(p - diagonal)
                    prediction = a <= b && a <= c ? left : (b <= c ? above : diagonal)
                }
                bytes[row + i] &+= UInt8(prediction)
            }
        default: throw TextureError.invalidPNG
        }
    }

    private typealias Pass = (x: Int, y: Int, dx: Int, dy: Int)
    private static let standard: [Pass] = [(0, 0, 1, 1)]
    private static let adam7: [Pass] = [
        (0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4),
        (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2),
    ]

    static func decode(_ bytes: UnsafeBufferPointer<UInt8>, sRGB: Bool) throws -> Texture2D.Level {
        let header = try Header(bytes)
        let chunks = try Chunks(bytes, header: header)
        let bits = header.channels * header.depth
        let passes = header.interlaced ? adam7 : standard
        func columns(_ pass: Pass) -> Int { (header.width - pass.x + pass.dx - 1) / pass.dx }
        func rowBytes(_ pass: Pass) -> Int { (columns(pass) * bits + 7) / 8 }
        var size = 0
        for pass in passes where header.width > pass.x && header.height > pass.y {
            let rows = (header.height - pass.y + pass.dy - 1) / pass.dy
            size += rows * (1 + rowBytes(pass))
        }
        var inflater = TextureInflate(chunks: UnsafeBufferPointer(rebasing: bytes[chunks.compressed]))
        var raster = try inflater.decode(size: size)
        let count = header.width * header.height
        let compact = header.depth <= 8 && count >= Texture2D.Level.packingThreshold
        let colors = Colors(bytes, header: header, chunks: chunks, sRGB: !compact && sRGB)

        // Expand into the final representation directly. In particular, a
        // 67-million-texel byte map never passes through a 1 GiB float buffer.
        func unpack<Pixel>(_ zero: Pixel, _ decode: ([UInt8], Int, Int) throws -> Pixel) throws -> [Pixel] {
            var result = [Pixel](repeating: zero, count: count)
            var offset = 0
            for pass in passes where header.width > pass.x && header.height > pass.y {
                let width = columns(pass), length = rowBytes(pass)
                for y in stride(from: pass.y, to: header.height, by: pass.dy) {
                    let row = offset + 1
                    try unfilter(&raster, row: row, count: length, stride: (bits + 7) / 8, first: y == pass.y)
                    let base = y * header.width + pass.x
                    for x in 0..<width {
                        result[base + x * pass.dx] = try decode(raster, row, x)
                    }
                    offset = row + length
                }
            }
            return result
        }

        let storage: Texture2D.Level.Storage
        if compact {
            let packed = try unpack(SIMD4<UInt8>.zero) { raster, row, x in
                if header.type == 2 && chunks.transparency == nil || header.type == 6 {
                    let i = row + x * header.channels
                    return SIMD4(raster[i], raster[i + 1], raster[i + 2], header.type == 6 ? raster[i + 3] : 255)
                }
                let c = try colors.pixel(raster, row: row, x: x)
                return Texture2D.Level.encoded(c, sRGB: false)
            }
            storage = .rgba8(packed, sRGB: sRGB)
        } else if !sRGB && header.type == 0 && header.depth == 16 && chunks.transparency == nil {
            storage = .gray16(try unpack(UInt16.zero) { raster, row, x in
                let i = row + 2 * x
                return UInt16(raster[i]) << 8 | UInt16(raster[i + 1])
            })
        } else {
            storage = .linear(try unpack(V4.zero) { try colors.pixel($0, row: $1, x: $2) })
        }
        return Texture2D.Level(validatedWidth: header.width, height: header.height, storage: storage)
    }
}
