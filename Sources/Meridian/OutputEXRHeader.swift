import Foundation

/// A bounded slice. A bad attribute length cannot consume bytes from the next
/// attribute, and all offsets and deep sizes are checked before conversion to Int.
struct EXRCursor {
    var bytes: ArraySlice<UInt8>

    mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= bytes.count else { throw EXRFailure.malformed("truncated field") }
        defer { bytes = bytes.dropFirst(count) }
        return bytes.prefix(count)
    }

    mutating func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let field = try take(MemoryLayout<T>.size)
        return field.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(as: T.self)) }
    }

    mutating func int() throws -> Int { Int(try integer(Int32.self)) }

    mutating func size() throws -> Int {
        let value = try integer(UInt64.self)
        guard let n = Int(exactly: value) else { throw EXRFailure.malformed("invalid offset or size") }
        return n
    }

    mutating func string() throws -> String {
        guard let end = bytes.prefix(256).firstIndex(of: 0),
              let value = String(bytes: bytes[..<end], encoding: .utf8) else {
            throw EXRFailure.malformed("invalid or unterminated name")
        }
        bytes = bytes[(end + 1)...]
        return value
    }

    mutating func header(multi: Bool, tiled: Bool, nonImage: Bool) throws -> EXRHeader {
        var fields = [String: (type: String, data: ArraySlice<UInt8>)]()
        while true {
            let key = try string()
            if key.isEmpty { break }
            let type = try string(), length = try int()
            guard fields[key] == nil else { throw EXRFailure.malformed("duplicate attribute \(key)") }
            fields[key] = (type, try take(length))
        }
        func field(_ key: String, _ type: String, _ size: Int? = nil) throws -> EXRCursor {
            guard let value = fields[key], value.type == type, size == nil || value.data.count == size else {
                throw EXRFailure.malformed("missing or invalid \(key)")
            }
            return EXRCursor(bytes: value.data)
        }
        func window(_ key: String) throws -> [Int] {
            var box = try field(key, "box2i", 16)
            return try (0..<4).map { _ in try box.int() }
        }
        func number(_ key: String) throws -> Int {
            var value = try field(key, "int", 4)
            return try value.int()
        }
        let box = try window("dataWindow"), display = try window("displayWindow")
        guard display[0] <= display[2], display[1] <= display[3] else { throw EXRFailure.malformed("display window") }
        let width = box[2] - box[0] + 1, height = box[3] - box[1] + 1
        let lineOrder = try field("lineOrder", "lineOrder", 1).bytes.first!
        guard lineOrder <= 2 else { throw EXRFailure.unsupported("line order \(lineOrder)") }
        _ = try field("pixelAspectRatio", "float", 4)
        _ = try field("screenWindowCenter", "v2f", 8)
        _ = try field("screenWindowWidth", "float", 4)
        var list = try field("channels", "chlist")
        var names = [String](), half = Set<String>()
        while true {
            let name = try list.string()
            if name.isEmpty { break }
            let kind = try list.int()
            _ = try list.take(4)
            guard kind == 1 || kind == 2, try list.int() == 1, try list.int() == 1 else {
                throw EXRFailure.unsupported("integer or subsampled channels")
            }
            if let previous = names.last, !EXRHeader.precedes(previous, name) {
                throw EXRFailure.malformed("channel list order")
            }
            if kind == 1 { half.insert(name) }
            names.append(name)
        }
        guard list.bytes.isEmpty else { throw EXRFailure.malformed("channel list terminator") }
        let codec = try field("compression", "compression", 1).bytes.first!
        guard let compression = EXRCompression(code: codec) else { throw EXRFailure.unsupported("compression \(codec)") }
        var strings = [String: String]()
        for (key, value) in fields where value.type == "string" {
            guard let text = String(bytes: value.data, encoding: .utf8) else { throw EXRFailure.unsupported("non-UTF8 strings") }
            strings[key] = text
        }
        let type = strings.removeValue(forKey: "type"), name = strings.removeValue(forKey: "name")
        if multi && name == nil { throw EXRFailure.malformed("unnamed multipart image") }
        let deep = type == "deepscanline" || type == "deeptile"
        if multi || nonImage {
            guard let type, ["deepscanline", "deeptile", "scanlineimage", "tiledimage"].contains(type) else {
                throw EXRFailure.unsupported("missing or unknown part type")
            }
        }
        if deep {
            guard try number("version") == 1 else { throw EXRFailure.unsupported("deep data version") }
        }
        var tiles: EXRTileSize?
        if type == "tiledimage" || type == "deeptile" || tiled {
            var desc = try field("tiles", "tiledesc", 9)
            tiles = try EXRTileSize(width: desc.int(), height: desc.int())
            let mode = try desc.integer(UInt8.self)
            guard mode == 0 || mode == 0x10 else { throw EXRFailure.unsupported("mipmapped or ripmapped tiles") }
        } else if fields["tiles"] != nil {
            throw EXRFailure.malformed("tile descriptor on a scanline part")
        }
        let header = EXRHeader(width: width, height: height, names: names, half: half, attributes: strings, compression: compression,
                               tiles: tiles, name: name, deep: deep, x: box[0], y: box[1], displayWindow: display)
        try header.validate()
        if let type, type != header.type { throw EXRFailure.unsupported("part type \(type)") }
        if multi || deep || fields["chunkCount"] != nil {
            guard try number("chunkCount") == header.chunkCount else { throw EXRFailure.malformed("incorrect chunk count") }
        }
        return header
    }
}
