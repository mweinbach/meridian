import Foundation

extension ImageLayers {
    /// Read a single flat scanline or tiled image. Select parts explicitly via
    /// OpenEXR.read for multipart files, and keep deep counts and samples intact.
    public init(exr data: Data) throws {
        var reader = EXRReader(bytes: Array(data))
        self = try reader.read(flatOnly: true)[0].imageLayers()
    }
}

struct EXRReader {
    let bytes: [UInt8]
    // All parts stay resident. Bound decoded storage independently of the
    // compressed file size, including deep tables, before allocating planes.
    private var remaining = 4 * 1024 * 1024 * 1024

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func read(flatOnly: Bool = false) throws -> [EXRPart] {
        var input = EXRCursor(bytes: bytes[...])
        guard try input.int() == 20_000_630 else { throw EXRFailure.malformed("incorrect magic number") }
        let flags = try input.int()
        guard flags & ~0x1e00 == 2 else { throw EXRFailure.unsupported("version or flags") }
        let multi = flags & 0x1000 != 0, deep = flags & 0x800 != 0, tiled = flags & 0x200 != 0
        if flatOnly && (multi || deep) {
            throw EXRFailure.unsupported("multipart or deep data as ImageLayers. Use OpenEXR.read to access all parts and samples")
        }
        guard !(tiled && (multi || deep)) else { throw EXRFailure.malformed("inconsistent file flags") }
        var headers = [EXRHeader]()
        repeat {
            headers.append(try input.header(multi: multi, tiled: tiled, nonImage: deep))
        } while multi && input.bytes.first != 0
        if multi {
            _ = try input.take(1)
            guard Set(headers.compactMap(\.name)).count == headers.count,
                  headers.allSatisfy({ $0.displayWindow == headers[0].displayWindow }) else {
                throw EXRFailure.malformed("duplicate names or different multipart display windows")
            }
        }
        guard deep == headers.contains(where: { $0.deep }) else { throw EXRFailure.malformed("inconsistent deep flag") }
        let endOfTables = input.bytes.startIndex + headers.reduce(0) { $0 + $1.chunkCount * 8 }
        guard endOfTables <= bytes.count else { throw EXRFailure.malformed("truncated offset table") }
        var parts = [EXRPart]()
        for (part, h) in headers.enumerated() {
            let table = try input.take(h.chunkCount * 8)
            let index: Int? = multi ? part : nil
            parts.append(try decode(h, table: table, index: index, firstChunk: endOfTables))
        }
        return parts
    }

    private mutating func allocate(_ count: Int, bytesPerValue: Int) throws {
        guard count <= remaining / bytesPerValue else { throw EXRFailure.unsupported("more than 4 GiB of decoded planes or counts") }
        remaining -= count * bytesPerValue
    }

    private mutating func decode(_ h: EXRHeader, table: ArraySlice<UInt8>, index: Int?, firstChunk: Int) throws -> EXRPart {
        let words = h.words, sampleBytes = words.reduce(0, +) * 2
        let pixels = h.width * h.height
        if !h.deep && h.compression == .none && pixels > (bytes.count - firstChunk) / sampleBytes {
            throw EXRFailure.malformed("truncated uncompressed image")
        }
        var offsets: [Int]?
        if h.deep {
            // Tiles can arrive in any physical order. Decode counts first, then
            // compute global prefix sums so edge tiles scatter to the right samples.
            try allocate(pixels + 1, bytesPerValue: MemoryLayout<Int>.stride)
            var starts = [Int](repeating: 0, count: pixels + 1)
            var cursor = EXRCursor(bytes: table)
            for i in 0..<h.chunkCount {
                let area = h.chunk(i)
                var chunk = try chunkCursor(&cursor, index: index, area: area, firstChunk: firstChunk)
                let countSize = try chunk.size(), packed = try chunk.size(), size = try chunk.size()
                guard countSize > 0, packed <= size, size == 0 || packed > 0,
                      h.compression != .none || size == packed else {
                    throw EXRFailure.malformed("invalid deep payload sizes")
                }
                let counts = try chunk.take(countSize)
                _ = try chunk.take(packed)
                let tableSize = area.width * area.rows * 4
                // OpenEXR can write the entire nominal tile's raw count buffer,
                // including padding beyond the clipped pixels at the right/bottom.
                let padded = h.chunkWidth * h.chunkHeight * 4
                var raw: EXRCursor
                if counts.count == padded {
                    raw = EXRCursor(bytes: counts.prefix(tableSize))
                } else {
                    guard let data = h.compression.decompress(counts, size: tableSize) else {
                        throw EXRFailure.malformed("deep count table does not decode")
                    }
                    raw = EXRCursor(bytes: data[...])
                }
                var samples = 0
                for row in 0..<area.rows {
                    var previous = 0
                    for p in area.pixels(row: row, stride: h.width) {
                        let end = try raw.int()
                        guard end >= previous else { throw EXRFailure.malformed("decreasing deep sample count") }
                        starts[p + 1] = end - previous
                        previous = end
                    }
                    samples += previous
                }
                guard samples <= Int(Int32.max), samples * sampleBytes == size else {
                    throw EXRFailure.malformed("sample counts disagree with deep data size")
                }
            }
            for i in 1...pixels {
                guard starts[i] <= Int(Int32.max) - starts[i - 1] else { throw EXRFailure.unsupported("over 2 billion samples") }
                starts[i] += starts[i - 1]
            }
            offsets = starts
        }
        let samples = offsets?.last ?? pixels
        try allocate(samples, bytesPerValue: h.names.count * MemoryLayout<Float>.stride)
        var planes = h.names.map { _ in [Float](repeating: 0, count: samples) }
        var cursor = EXRCursor(bytes: table)
        for i in 0..<h.chunkCount {
            let area = h.chunk(i)
            var chunk = try chunkCursor(&cursor, index: index, area: area, firstChunk: firstChunk)
            let shape = EXRBlock(width: area.width, rows: area.rows, words: words)
            let packed: Int, size: Int
            if h.deep {
                let countSize = try chunk.size()
                packed = try chunk.size()
                size = try chunk.size()
                _ = try chunk.take(countSize)
            } else {
                packed = try chunk.int()
                size = shape.bytes
            }
            let payload = try chunk.take(packed)
            guard packed <= size, size == 0 || packed > 0,
                  let raw = h.compression.decompress(payload, size: size, block: shape) else {
                throw EXRFailure.malformed("chunk \(i) does not decode")
            }
            var at = 0
            for row in 0..<area.rows {
                let samples = area.samples(row: row, stride: h.width, offsets: offsets)
                for c in h.names.indices {
                    if words[c] == 1 {
                        for p in samples {
                            planes[c][p] = HalfFloat.value(UInt16(raw[at]) | UInt16(raw[at + 1]) << 8)
                            at += 2
                        }
                    } else {
                        for p in samples {
                            let bits = UInt32(raw[at]) | UInt32(raw[at + 1]) << 8 | UInt32(raw[at + 2]) << 16 | UInt32(raw[at + 3]) << 24
                            planes[c][p] = Float(bitPattern: bits)
                            at += 4
                        }
                    }
                }
            }
        }
        let counts: [Int]?
        if var starts = offsets {
            offsets = nil
            for i in 0..<pixels { starts[i] = starts[i + 1] - starts[i] }
            starts.removeLast()
            counts = starts
        } else { counts = nil }
        return EXRPart(header: h, channels: Dictionary(uniqueKeysWithValues: zip(h.names, planes)), sampleCounts: counts)
    }

    private func chunkCursor(_ table: inout EXRCursor, index: Int?, area: EXRChunk, firstChunk: Int) throws -> EXRCursor {
        let offset = try table.size()
        guard (firstChunk..<bytes.count).contains(offset) else { throw EXRFailure.malformed("invalid chunk offset") }
        var cursor = EXRCursor(bytes: bytes[offset...])
        if let index, try cursor.int() != index { throw EXRFailure.malformed("chunk belongs to the wrong part") }
        for coordinate in area.coordinates {
            guard try cursor.int() == coordinate else { throw EXRFailure.malformed("incorrect chunk coordinates") }
        }
        return cursor
    }
}

/// Whether a frame on disk is whole: every part and chunk of an EXR decodes,
/// or a PNG ends in IEND. Interrupted writes never reach their final
/// name, but this also rejects files truncated or replaced by other tools.
public enum FrameFile {
    public static func isComplete(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count > 12 else { return false }
        switch url.pathExtension.lowercased() {
        case "png":
            return data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
                && data.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 0xae, 0x42, 0x60, 0x82])
        case "exr": return (try? OpenEXR.read(data)) != nil
        default: return false
        }
    }
}
