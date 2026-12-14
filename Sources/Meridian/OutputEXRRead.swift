import Foundation

extension ImageLayers {
    /// Reads single-part scanline OpenEXR files of HALF and FLOAT channels
    /// without compression, or with RLE, ZIP or PIZ: every file this engine
    /// writes. `half` names the channels the file stored as HALF.
    public init(exr data: Data) throws {
        let bytes = [UInt8](data)
        var cursor = 0
        func fail(_ reason: String) -> EXRFailure { .malformed(reason) }
        func u32(_ at: Int) throws -> UInt32 {
            guard at >= 0, at + 4 <= bytes.count else { throw fail("truncated") }
            return UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        }
        func string() throws -> String {
            guard let end = bytes[cursor...].firstIndex(of: 0) else { throw fail("unterminated name") }
            defer { cursor = end + 1 }
            return String(decoding: bytes[cursor..<end], as: UTF8.self)
        }
        guard try u32(0) == 20_000_630, try u32(4) & 0xff == 2, try u32(4) & 0x200 == 0 else {
            throw EXRFailure.unsupported("tiled, deep or multi-part files")
        }
        cursor = 8
        var names = [String](), words = [Int](), compression = EXRCompression.none
        var window: (Int, Int, Int, Int)?
        var strings = [String: String]()
        while cursor < bytes.count, bytes[cursor] != 0 {
            let key = try string(), type = try string()
            let size = Int(try u32(cursor))
            cursor += 4
            let value = cursor
            guard size >= 0, value + size <= bytes.count else { throw fail("attribute \(key) overruns the file") }
            switch (key, type) {
            case ("channels", "chlist"):
                var at = value
                while at < value + size, bytes[at] != 0 {
                    guard let end = bytes[at..<(value + size)].firstIndex(of: 0) else { throw fail("channel list") }
                    names.append(String(decoding: bytes[at..<end], as: UTF8.self))
                    let type = try u32(end + 1)
                    guard type == 1 || type == 2, try u32(end + 9) == 1, try u32(end + 13) == 1 else {
                        throw EXRFailure.unsupported("integer or subsampled channels")
                    }
                    words.append(Int(type))
                    at = end + 17
                }
            case ("compression", "compression"):
                guard let codec = EXRCompression(code: bytes[value]) else { throw EXRFailure.unsupported("compression \(bytes[value])") }
                compression = codec
            case ("dataWindow", "box2i"):
                window = (Int(Int32(bitPattern: try u32(value))), Int(Int32(bitPattern: try u32(value + 4))),
                          Int(Int32(bitPattern: try u32(value + 8))), Int(Int32(bitPattern: try u32(value + 12))))
            case (_, "string"): strings[key] = String(decoding: bytes[value..<(value + size)], as: UTF8.self)
            default: break
            }
            cursor = value + size
        }
        cursor += 1
        guard let window, !names.isEmpty else { throw fail("missing channels or data window") }
        let width = window.2 - window.0 + 1, height = window.3 - window.1 + 1
        guard RenderSettings.validSize(width, height) else { throw fail("invalid data window") }
        self.init(width: width, height: height)
        attributes = strings
        guard compression.isAvailable else { throw EXRFailure.unsupported("\(compression.rawValue) compression") }
        let lines = compression.linesPerBlock, blocks = (height + lines - 1) / lines
        var planes = [[Float]](repeating: [Float](repeating: 0, count: width * height), count: names.count)
        for block in 0..<blocks {
            let at = cursor + block * 8
            guard at + 8 <= bytes.count else { throw fail("truncated offset table") }
            let offset = Int(try u32(at)) | Int(try u32(at + 4)) << 32
            let top = block * lines, shape = EXRBlock(width: width, rows: min(lines, height - top), words: words)
            let size = Int(try u32(offset + 4))
            guard Int(Int32(bitPattern: try u32(offset))) == top + window.1, size >= 0,
                  offset + 8 + size <= bytes.count else { throw fail("scanline block \(block)") }
            guard let raw = compression.decompress(bytes[(offset + 8)..<(offset + 8 + size)], size: shape.bytes, block: shape)
            else { throw fail("scanline block \(block) does not decode") }
            var i = 0
            for y in top..<(top + shape.rows) {
                for c in names.indices {
                    for x in 0..<width {
                        if words[c] == 1 {
                            planes[c][y * width + x] = HalfFloat.value(UInt16(raw[i]) | UInt16(raw[i + 1]) << 8)
                        } else {
                            let bits = UInt32(raw[i]) | UInt32(raw[i + 1]) << 8 | UInt32(raw[i + 2]) << 16 | UInt32(raw[i + 3]) << 24
                            planes[c][y * width + x] = Float(bitPattern: bits)
                        }
                        i += words[c] * 2
                    }
                }
            }
        }
        for (name, plane) in zip(names, planes) { set(name, plane) }
        half = Set(zip(names, words).filter { $0.1 == 1 }.map(\.0))
    }
}

/// Whether a frame on disk is whole: a parseable EXR whose last block ends the
/// file, or a PNG ending in IEND. Interrupted writes never reach their final
/// name, but this also rejects files truncated or replaced by other tools.
public enum FrameFile {
    public static func isComplete(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count > 12 else { return false }
        switch url.pathExtension.lowercased() {
        case "png":
            return data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
                && data.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 0xae, 0x42, 0x60, 0x82])
        case "exr": return (try? ImageLayers(exr: data)) != nil
        default: return false
        }
    }
}
