import Foundation

private extension Array where Element == UInt8 {
    mutating func little<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func exrString(_ value: String) {
        append(contentsOf: value.utf8)
        append(0)
    }

    mutating func attribute(_ name: String, _ type: String, _ body: (inout [UInt8]) -> Void) {
        exrString(name)
        exrString(type)
        var value = [UInt8]()
        body(&value)
        little(Int32(value.count))
        append(contentsOf: value)
    }
}

enum EXRWriter {
    static func write(_ parts: [EXRPart], to file: FileHandle) throws {
        guard !parts.isEmpty else { throw EXRFailure.malformed("no parts") }
        let multi = parts.count > 1, deep = parts.contains { $0.sampleCounts != nil }
        if multi && Set(parts.compactMap(\.name)).count != parts.count {
            throw EXRFailure.malformed("multipart output needs a unique name for every part")
        }
        let longNames = parts.contains { part in
            part.channels.keys.contains { $0.utf8.count > 31 } || part.attributes.keys.contains { $0.utf8.count > 31 }
        }
        let tiled = !multi && !deep && parts[0].tiles != nil
        var headers = [UInt8]()
        headers.little(UInt32(20_000_630))
        var flags: UInt32 = 2
        if tiled { flags |= 0x200 }
        if longNames { flags |= 0x400 }
        if deep { flags |= 0x800 }
        if multi { flags |= 0x1000 }
        headers.little(flags)
        let display = parts[0].header.displayWindow ?? [0, 0, parts.map(\.width).max()! - 1, parts.map(\.height).max()! - 1]
        var blocks = 0
        for part in parts {
            let header = part.header
            try header.validate()
            guard header.displayWindow == nil || header.displayWindow == display else {
                throw EXRFailure.unsupported("different display windows in one file")
            }
            try appendHeader(part, multi: multi, display: display, to: &headers)
            blocks += header.chunkCount
        }
        if multi { headers.append(0) }

        // Reserve every part's offset table up front, then stream one chunk at a time.
        // Fill in the tables only after every payload has reached the temporary file.
        try file.write(contentsOf: headers)
        var offset = headers.count + blocks * 8
        try file.seek(toOffset: UInt64(offset))
        var table = [UInt8]()
        table.reserveCapacity(blocks * 8)
        for (index, part) in parts.enumerated() {
            let h = part.header, words = h.words
            let planes = h.names.map { part.channels[$0]! }
            let offsets = part.sampleCounts.map { counts in
                var offsets = [0]
                offsets.reserveCapacity(counts.count + 1)
                for count in counts { offsets.append(offsets.last! + count) }
                return offsets
            }
            for i in 0..<h.chunkCount {
                table.little(UInt64(offset))
                let area = h.chunk(i)
                var prefix = [UInt8](), counts = [UInt8](), raw = [UInt8]()
                if multi { prefix.little(Int32(index)) }
                for n in area.coordinates { prefix.little(Int32(n)) }
                let block = EXRBlock(width: area.width, rows: area.rows, words: words)
                if offsets == nil { raw.reserveCapacity(block.bytes) }
                for row in 0..<area.rows {
                    if let offsets {
                        let pixels = area.pixels(row: row, stride: h.width)
                        for p in pixels { counts.little(Int32(offsets[p + 1] - offsets[pixels.lowerBound])) }
                    }
                    let samples = area.samples(row: row, stride: h.width, offsets: offsets)
                    for (plane, word) in zip(planes, words) {
                        if word == 1 {
                            for sample in samples { raw.little(HalfFloat.bits(plane[sample])) }
                        } else {
                            for sample in samples { raw.little(plane[sample].bitPattern) }
                        }
                    }
                }
                let packed = h.compression.compress(raw, block: block) ?? raw
                if h.deep {
                    // Match the reference library's uncompressed count buffer
                    // for partial deep tiles. Sample data always uses clipped rows.
                    if h.compression == .none && h.tiles != nil {
                        counts.append(contentsOf: repeatElement(0, count: h.chunkWidth * h.chunkHeight * 4 - counts.count))
                    }
                    let table = h.compression.compress(counts) ?? counts
                    prefix.little(UInt64(table.count))
                    prefix.little(UInt64(packed.count))
                    prefix.little(UInt64(raw.count))
                    prefix.append(contentsOf: table)
                } else {
                    guard let size = Int32(exactly: packed.count) else { throw EXRFailure.unsupported("chunk over 2 GiB") }
                    prefix.little(size)
                }
                try file.write(contentsOf: prefix)
                try file.write(contentsOf: packed)
                offset += prefix.count + packed.count
            }
        }
        try file.seek(toOffset: UInt64(headers.count))
        try file.write(contentsOf: table)
    }

    private static func appendHeader(_ part: EXRPart, multi: Bool, display: [Int], to bytes: inout [UInt8]) throws {
        let h = part.header
        bytes.attribute("channels", "chlist") { list in
            for (name, word) in zip(h.names, h.words) {
                list.exrString(name)
                list.little(Int32(word))
                list.little(Int32(0)) // pLinear and reserved
                list.little(Int32(1))
                list.little(Int32(1))
            }
            list.append(0)
        }
        bytes.attribute("compression", "compression") { $0.append(h.compression.code) }
        bytes.attribute("dataWindow", "box2i") {
            for v in [h.x, h.y, h.x + h.width - 1, h.y + h.height - 1] { $0.little(Int32(v)) }
        }
        bytes.attribute("displayWindow", "box2i") { data in
            for v in display { data.little(Int32(v)) }
        }
        bytes.attribute("lineOrder", "lineOrder") { $0.append(0) }
        bytes.attribute("pixelAspectRatio", "float") { $0.little(Float(1).bitPattern) }
        bytes.attribute("screenWindowCenter", "v2f") { $0.little(UInt64(0)) }
        bytes.attribute("screenWindowWidth", "float") { $0.little(Float(1).bitPattern) }
        if h.attributes["meridian:sceneSpace"] == InputColorSpace.linearRec709.rawValue,
           h.attributes["chromaticities"] == nil {
            bytes.attribute("chromaticities", "chromaticities") { data in
                for value in MasteringPrimaries.rec709.chromaticities { data.little(Float(value).bitPattern) }
            }
        }
        if let tile = h.tiles {
            bytes.attribute("tiles", "tiledesc") {
                $0.little(UInt32(tile.width))
                $0.little(UInt32(tile.height))
                $0.append(0) // ONE_LEVEL
            }
        }
        if let name = h.name { bytes.attribute("name", "string") { $0 += name.utf8 } }
        if multi || h.deep || h.name != nil {
            bytes.attribute("type", "string") { $0 += h.type.utf8 }
            bytes.attribute("chunkCount", "int") { $0.little(Int32(h.chunkCount)) }
        }
        if let counts = part.sampleCounts {
            bytes.attribute("version", "int") { $0.little(Int32(1)) }
            bytes.attribute("maxSamplesPerPixel", "int") { $0.little(Int32(counts.max() ?? 0)) }
        }
        for (key, value) in h.attributes.sorted(by: { $0.key < $1.key }) {
            guard !EXRHeader.reserved.contains(key) else { throw EXRFailure.malformed("reserved attribute \(key)") }
            guard value.utf8.count <= Int(Int32.max) else { throw EXRFailure.unsupported("attribute over 2 GiB") }
            bytes.attribute(key, "string") { $0 += value.utf8 }
        }
        bytes.append(0)
    }
}
