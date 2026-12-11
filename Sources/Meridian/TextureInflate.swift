#if canImport(zlib)
import zlib
#endif

/// RFC 1950/1951 decoder for the already CRC-checked consecutive PNG IDAT
/// chunks. The bit reader crosses chunk boundaries without joining their data.
struct TextureInflate {
    private let chunks: UnsafeBufferPointer<UInt8>
    private var nextChunk = 0
    private var cursor = 0
    private var end = 0
    private var bits = 0
    private var available = 0

    init(chunks: UnsafeBufferPointer<UInt8>) { self.chunks = chunks }

    private mutating func hasByte() -> Bool {
        while cursor == end {
            guard nextChunk < chunks.count else { return false }
            cursor = nextChunk + 8
            end = cursor + Int(chunks.pngUInt32(nextChunk))
            nextChunk = end + 4
        }
        return true
    }

    @inline(__always)
    private mutating func peek(_ n: Int) throws -> Int {
        while available < n {
            guard hasByte() else { throw TextureError.invalidCompressedData }
            bits |= Int(chunks[cursor]) << available
            cursor += 1
            available += 8
        }
        return bits & ((1 << n) - 1)
    }

    @inline(__always)
    private mutating func read(_ n: Int) throws -> Int {
        let value = try peek(n)
        bits >>= n
        available -= n
        return value
    }

    /// Canonical codes are sent most-significant bit first in an otherwise
    /// little-endian bitstream. Resolve common codes with a short reversed
    /// prefix table and retain the canonical list for 10...15 bit codes.
    private struct Alphabet: Sendable {
        let prefixBits: Int
        let table: [Int]
        let counts: [Int]
        let ordered: [Int]

        init(_ lengths: [Int], requireComplete: Bool = false) throws {
            let longest = lengths.max() ?? 0
            var counts = [Int](repeating: 0, count: longest + 1)
            for n in lengths where n > 0 { counts[n] += 1 }
            var unused = 1
            for count in counts.dropFirst() {
                unused = 2 * unused - count
                guard unused >= 0 else { throw TextureError.invalidCompressedData }
            }
            // A lone symbol has a one-bit code. An empty distance alphabet
            // is legal only if there is never a back-reference to decode.
            guard unused == 0 || (!requireComplete && longest <= 1)
            else { throw TextureError.invalidCompressedData }

            let width = min(longest, 9)
            var table = [Int](repeating: 0, count: 1 << width)
            var ordered = [Int]()
            ordered.reserveCapacity(lengths.count)
            var code = 0
            for n in counts.indices.dropFirst() {
                code <<= 1
                for symbol in lengths.indices where lengths[symbol] == n {
                    ordered.append(symbol)
                    if n <= width {
                        var reversed = 0
                        for bit in 0..<n { reversed = (reversed << 1) | ((code >> bit) & 1) }
                        for i in stride(from: reversed, to: table.count, by: 1 << n) {
                            table[i] = (symbol << 4) | n
                        }
                    }
                    code += 1
                }
            }
            self.prefixBits = width
            self.table = table
            self.counts = counts
            self.ordered = ordered
        }
    }

    @inline(__always)
    private mutating func symbol(_ alphabet: Alphabet) throws -> Int {
        let entry = alphabet.table[try peek(alphabet.prefixBits)]
        if entry != 0 {
            let size = entry & 15
            available -= size
            bits >>= size
            return entry >> 4
        }
        var code = 0, offset = 0
        for count in alphabet.counts.dropFirst() {
            code = (code << 1) | (try read(1))
            if code < count { return alphabet.ordered[offset + code] }
            code -= count
            offset += count
        }
        throw TextureError.invalidCompressedData
    }

    // These immutable code lengths are prescribed by RFC 1951 section 3.2.6.
    private static let fixedLiterals = try! Alphabet((0..<288).map {
        switch $0 {
        case 0...143: 8
        case 144...255: 9
        case 256...279: 7
        default: 8
        }
    })
    private static let fixedDistances = try! Alphabet([Int](repeating: 5, count: 32))
    private static let lengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    private mutating func dynamicAlphabets() throws -> (Alphabet, Alphabet) {
        let literalCount = try read(5) + 257
        let distanceCount = try read(5) + 1
        let codeCount = try read(4) + 4
        guard literalCount <= 286 else { throw TextureError.invalidCompressedData }
        var codes = [Int](repeating: 0, count: 19)
        for i in 0..<codeCount { codes[Self.lengthOrder[i]] = try read(3) }
        let alphabet = try Alphabet(codes, requireComplete: true)
        var lengths = [Int]()
        let total = literalCount + distanceCount
        lengths.reserveCapacity(total)
        while lengths.count < total {
            let item = try symbol(alphabet)
            let count: Int, length: Int
            switch item {
            case 16:
                guard let previous = lengths.last else { throw TextureError.invalidCompressedData }
                count = try read(2) + 3
                length = previous
            case 17:
                count = try read(3) + 3
                length = 0
            case 18:
                count = try read(7) + 11
                length = 0
            default:
                count = 1
                length = item
            }
            guard count <= total - lengths.count else { throw TextureError.invalidCompressedData }
            lengths.append(contentsOf: repeatElement(length, count: count))
        }
        guard lengths[256] != 0 else { throw TextureError.invalidCompressedData }
        return try (Alphabet(Array(lengths.prefix(literalCount))), Alphabet(Array(lengths.suffix(distanceCount))))
    }

    private static let baseLengths = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
        35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
    ]

    private mutating func compressedBlock(
        _ literals: Alphabet, _ distances: Alphabet, window: Int, limit: Int, output: inout [UInt8]
    ) throws {
        while true {
            let item = try symbol(literals)
            if item == 256 { return }
            guard output.count < limit else { throw TextureError.invalidCompressedData }
            if item < 256 {
                output.append(UInt8(item))
                continue
            }
            guard item <= 285 else { throw TextureError.invalidCompressedData }
            let index = item - 257
            let extra = item == 285 ? 0 : max(0, index / 4 - 1)
            let length = Self.baseLengths[index] + (try read(extra))
            let code = try symbol(distances)
            guard code < 30 else { throw TextureError.invalidCompressedData }
            let distance: Int
            if code < 4 {
                distance = code + 1
            } else {
                let n = code / 2 - 1
                distance = ((2 + (code & 1)) << n) + 1 + (try read(n))
            }
            guard distance <= window, distance <= output.count, length <= limit - output.count
            else { throw TextureError.invalidCompressedData }
            // The source and destination may overlap, even for distance 1.
            for _ in 0..<length { output.append(output[output.count - distance]) }
        }
    }

    mutating func decode(size: Int) throws -> [UInt8] {
        let method = try read(8), flags = try read(8)
        guard method & 15 == 8, method >> 4 <= 7, flags & 32 == 0,
              (method * 256 + flags).isMultiple(of: 31),
              size / 1032 <= chunks.count // At most 258 output bytes per two coded bits.
        else { throw TextureError.invalidCompressedData }
        #if canImport(zlib)
        // Our high-resolution writer emits one IDAT. Inflate directly into
        // the unfilter buffer and require the entire stream in both directions.
        if size >= 1_048_576, Int(chunks.pngUInt32(0)) == chunks.count - 12 {
            var output = [UInt8](repeating: 0, count: size)
            var source = UInt(chunks.count - 12), destination = UInt(size)
            let result = uncompress2(&output, &destination, chunks.baseAddress! + 8, &source)
            guard result == Z_OK, destination == size, source == chunks.count - 12 else {
                throw TextureError.invalidCompressedData
            }
            return output
        }
        #endif
        let window = 1 << ((method >> 4) + 8)
        var output = [UInt8]()
        output.reserveCapacity(size)
        var final = false
        repeat {
            final = try read(1) == 1
            switch try read(2) {
            case 0:
                _ = try read(available % 8)
                let count = try read(16), complement = try read(16)
                guard count ^ complement == 65535, count <= size - output.count
                else { throw TextureError.invalidCompressedData }
                // LEN and NLEN end on a byte boundary. Copy stored rows
                // directly, skipping the framing of each intervening IDAT.
                var remaining = count
                while remaining > 0 {
                    guard hasByte() else { throw TextureError.invalidCompressedData }
                    let n = min(remaining, end - cursor)
                    output.append(contentsOf: chunks[cursor..<(cursor + n)])
                    remaining -= n
                    cursor += n
                }
            case 1:
                try compressedBlock(Self.fixedLiterals, Self.fixedDistances, window: window, limit: size, output: &output)
            case 2:
                let (literals, distances) = try dynamicAlphabets()
                try compressedBlock(literals, distances, window: window, limit: size, output: &output)
            default:
                throw TextureError.invalidCompressedData
            }
        } while !final
        guard output.count == size else { throw TextureError.invalidCompressedData }
        _ = try read(available % 8)
        var checksum: UInt32 = 0
        for _ in 0..<4 { checksum = (checksum << 8) | UInt32(try read(8)) }
        guard available == 0, !hasByte(), checksum == Self.adler32(output)
        else { throw TextureError.invalidCompressedData }
        return output
    }

    private static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        // 5552 is the maximum safe batch before a UInt32 sum could overflow.
        for start in stride(from: 0, to: bytes.count, by: 5552) {
            for i in start..<min(start + 5552, bytes.count) {
                a += UInt32(bytes[i])
                b += a
            }
            a %= 65521
            b %= 65521
        }
        return b << 16 | a
    }
}
