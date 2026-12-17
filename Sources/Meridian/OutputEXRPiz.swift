import Foundation

/// The shape of one scanline block. PIZ transforms each channel as an image,
/// so it needs more than the block's bytes.
struct EXRBlock {
    let width, rows: Int
    /// 16-bit words per sample of each channel in file order: 1 for HALF, 2 for FLOAT.
    let words: [Int]

    var bytes: Int { width * rows * words.reduce(0, +) * 2 }
}

/// OpenEXR's PIZ codec, lossless and usually the smallest for noisy renders:
/// the 16-bit words of a block are renumbered to close the gaps between the
/// values in use, each channel goes through a Haar wavelet, and the result
/// is Huffman coded.
enum EXRPiz {
    private static let bitmapSize = 8192

    static func compress(_ raw: [UInt8], block: EXRBlock) -> [UInt8]? {
        guard raw.count == block.bytes, raw.count > 0 else { return nil }
        var data = planar(raw, block: block)
        var bitmap = [UInt8](repeating: 0, count: bitmapSize)
        for word in data { bitmap[Int(word >> 3)] |= 1 << UInt8(word & 7) }
        // Zero is always in the table, so its bit is never stored.
        bitmap[0] &= ~1
        let low = bitmap.firstIndex { $0 != 0 } ?? bitmapSize - 1, high = bitmap.lastIndex { $0 != 0 } ?? 0
        var table = [UInt16](repeating: 0, count: 1 << 16)
        let maximum = values(bitmap) { value, rank in table[value] = UInt16(rank) }
        for i in data.indices { data[i] = table[Int(data[i])] }
        wavelet(&data, block: block, maximum: maximum, forward: true)
        guard let packed = EXRHuffman.compress(data) else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(8 + bitmapSize + packed.count)
        for value in [low, high] { out += [UInt8(value & 0xff), UInt8(value >> 8)] }
        if low <= high { out += bitmap[low...high] }
        withUnsafeBytes(of: UInt32(packed.count).littleEndian) { out.append(contentsOf: $0) }
        return out + packed
    }

    static func decompress(_ input: ArraySlice<UInt8>, block: EXRBlock) -> [UInt8]? {
        let start = input.startIndex
        guard input.count >= 8 else { return nil }
        let low = Int(input[start]) | Int(input[start + 1]) << 8, high = Int(input[start + 2]) | Int(input[start + 3]) << 8
        var bitmap = [UInt8](repeating: 0, count: bitmapSize), at = start + 4
        if low <= high {
            guard high < bitmapSize, at + high - low + 5 <= input.endIndex else { return nil }
            bitmap.replaceSubrange(low...high, with: input[at...(at + high - low)])
            at += high - low + 1
        }
        let length = Int(input[at]) | Int(input[at + 1]) << 8 | Int(input[at + 2]) << 16 | Int(input[at + 3]) << 24
        guard at + 4 + length <= input.endIndex,
              var data = EXRHuffman.decompress(input[(at + 4)..<(at + 4 + length)], count: block.bytes / 2) else { return nil }
        var table = [UInt16](repeating: 0, count: 1 << 16)
        let maximum = values(bitmap) { value, rank in table[rank] = UInt16(value) }
        wavelet(&data, block: block, maximum: maximum, forward: false)
        for i in data.indices { data[i] = table[Int(data[i])] }
        return scanlines(data, block: block)
    }

    /// Visit each value the bitmap holds with its rank among them. Returns the highest rank.
    private static func values(_ bitmap: [UInt8], _ visit: (Int, Int) -> Void) -> Int {
        var rank = 0
        for value in 0..<(1 << 16) where value == 0 || bitmap[value >> 3] & (1 << UInt8(value & 7)) != 0 {
            visit(value, rank)
            rank += 1
        }
        return rank - 1
    }

    /// Scanline order is row, then channel; the wavelet wants each channel's rows together.
    private static func planar(_ raw: [UInt8], block: EXRBlock) -> [UInt16] {
        var out = [UInt16](repeating: 0, count: raw.count / 2)
        var starts = [Int](), next = 0
        for words in block.words {
            starts.append(next)
            next += block.width * block.rows * words
        }
        var i = 0
        for y in 0..<block.rows {
            for (c, words) in block.words.enumerated() {
                let row = starts[c] + y * block.width * words
                for k in 0..<(block.width * words) {
                    out[row + k] = UInt16(raw[i]) | UInt16(raw[i + 1]) << 8
                    i += 2
                }
            }
        }
        return out
    }

    private static func scanlines(_ data: [UInt16], block: EXRBlock) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: data.count * 2)
        var starts = [Int](), next = 0
        for words in block.words {
            starts.append(next)
            next += block.width * block.rows * words
        }
        var i = 0
        for y in 0..<block.rows {
            for (c, words) in block.words.enumerated() {
                let row = starts[c] + y * block.width * words
                for k in 0..<(block.width * words) {
                    out[i] = UInt8(data[row + k] & 0xff)
                    out[i + 1] = UInt8(data[row + k] >> 8)
                    i += 2
                }
            }
        }
        return out
    }

    /// Each half of a FLOAT sample is its own image, interleaved with the other half.
    private static func wavelet(_ data: inout [UInt16], block: EXRBlock, maximum: Int, forward: Bool) {
        data.withUnsafeMutableBufferPointer { buffer in
            var start = 0
            for words in block.words {
                for word in 0..<words {
                    haar(buffer.baseAddress! + start + word, nx: block.width, ox: words, ny: block.rows,
                         oy: block.width * words, narrow: maximum < 1 << 14, forward: forward)
                }
                start += block.width * block.rows * words
            }
        }
    }

    /// OpenEXR's wav2Encode and wav2Decode: averages and differences of 2×2
    /// cells, repeated on the averages at double the spacing. The inverse
    /// walks the levels backwards with the two axes of a cell exchanged.
    private static func haar(_ p: UnsafeMutablePointer<UInt16>, nx: Int, ox: Int, ny: Int, oy: Int, narrow: Bool, forward: Bool) {
        @inline(__always) func pair(_ a: UInt16, _ b: UInt16) -> (UInt16, UInt16) {
            switch (forward, narrow) {
            case (true, true): encode14(a, b)
            case (true, false): encode16(a, b)
            case (false, true): decode14(a, b)
            case (false, false): decode16(a, b)
            }
        }
        var levels = [Int](), level = 1
        while level * 2 <= min(nx, ny) {
            levels.append(level)
            level *= 2
        }
        for p1 in forward ? levels : levels.reversed() {
            let p2 = p1 * 2, ox1 = ox * p1, oy1 = oy * p1
            let u = forward ? ox1 : oy1, v = forward ? oy1 : ox1
            var py = 0
            while py <= oy * (ny - p2) {
                var px = py
                while px <= py + ox * (nx - p2) {
                    let a = pair(p[px], p[px + u]), b = pair(p[px + v], p[px + u + v])
                    (p[px], p[px + v]) = pair(a.0, b.0)
                    (p[px + u], p[px + u + v]) = pair(a.1, b.1)
                    px += ox * p2
                }
                // A column or row left without a partner is transformed along the other axis alone.
                if nx & p1 != 0 { (p[px], p[px + oy1]) = pair(p[px], p[px + oy1]) }
                py += oy * p2
            }
            if ny & p1 != 0 {
                var px = py
                while px <= py + ox * (nx - p2) {
                    (p[px], p[px + ox1]) = pair(p[px], p[px + ox1])
                    px += ox * p2
                }
            }
        }
    }

    // With fewer than 2^14 values in use, sums and differences fit in 16 signed bits.
    @inline(__always) private static func encode14(_ a: UInt16, _ b: UInt16) -> (UInt16, UInt16) {
        let x = Int(Int16(bitPattern: a)), y = Int(Int16(bitPattern: b))
        return (UInt16(truncatingIfNeeded: (x + y) >> 1), UInt16(truncatingIfNeeded: x - y))
    }

    @inline(__always) private static func decode14(_ low: UInt16, _ high: UInt16) -> (UInt16, UInt16) {
        let l = Int(Int16(bitPattern: low)), h = Int(Int16(bitPattern: high))
        let a = l + (h & 1) + (h >> 1)
        return (UInt16(truncatingIfNeeded: a), UInt16(truncatingIfNeeded: a - h))
    }

    // Otherwise the arithmetic is modulo 2^16.
    @inline(__always) private static func encode16(_ a: UInt16, _ b: UInt16) -> (UInt16, UInt16) {
        let offset = (Int(a) + 0x8000) & 0xffff, difference = offset - Int(b)
        var mean = (offset + Int(b)) >> 1
        if difference < 0 { mean = (mean + 0x8000) & 0xffff }
        return (UInt16(mean), UInt16(difference & 0xffff))
    }

    @inline(__always) private static func decode16(_ low: UInt16, _ high: UInt16) -> (UInt16, UInt16) {
        let b = (Int(low) - Int(high) >> 1) & 0xffff
        return (UInt16((Int(high) + b - 0x8000) & 0xffff), UInt16(b))
    }
}
