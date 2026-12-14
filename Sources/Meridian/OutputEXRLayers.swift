import Foundation

/// Planar float32 channels of one image, named in OpenEXR layer.channel form,
/// plus string attributes such as Cryptomatte metadata. Rows run top to bottom.
public struct ImageLayers: Sendable {
    public let width, height: Int
    public private(set) var channels: [String: [Float]] = [:]
    public var attributes: [String: String] = [:]
    /// Channels a file stores as 16-bit HALF. The rest are 32-bit FLOAT.
    public var half: Set<String> = []

    public init(width: Int, height: Int) {
        precondition(RenderSettings.validSize(width, height))
        self.width = width
        self.height = height
    }

    public mutating func set(_ name: String, _ values: [Float]) {
        precondition(values.count == width * height && !name.isEmpty && name.utf8.count < 256)
        channels[name] = values
    }

    /// RGB channels, either bare (beauty) or as layer.R/G/B.
    public mutating func set(rgb layer: String?, _ pixels: [V3]) {
        let prefix = layer.map { $0 + "." } ?? ""
        set(prefix + "R", pixels.map(\.x))
        set(prefix + "G", pixels.map(\.y))
        set(prefix + "B", pixels.map(\.z))
    }

    /// OpenEXR 2 single-part scanline file of HALF and FLOAT channels, sorted by
    /// name as the format requires. Writes a sibling temporary file and renames
    /// it, so a path that exists is always a complete image.
    public func writeEXR(to url: URL, compression: EXRCompression = .preferred) throws {
        guard compression.isAvailable else { throw EXRFailure.unsupported("\(compression.rawValue) compression") }
        let names = channels.keys.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
        var header = Data()
        func append(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) } }
        func string(_ value: String) {
            header.append(contentsOf: value.utf8)
            header.append(0)
        }
        func attribute(_ key: String, _ type: String, _ size: Int) {
            string(key)
            string(type)
            append(UInt32(size))
        }
        append(20_000_630)
        append(2)
        attribute("channels", "chlist", names.reduce(1) { $0 + $1.utf8.count + 17 })
        for name in names {
            string(name)
            append(half.contains(name) ? 1 : 2) // HALF or FLOAT
            append(0) // pLinear and reserved
            append(1)
            append(1)
        }
        header.append(0)
        attribute("compression", "compression", 1)
        header.append(compression.code)
        for window in ["dataWindow", "displayWindow"] {
            attribute(window, "box2i", 16)
            append(0)
            append(0)
            append(UInt32(width - 1))
            append(UInt32(height - 1))
        }
        attribute("lineOrder", "lineOrder", 1)
        header.append(0)
        attribute("pixelAspectRatio", "float", 4)
        append(Float(1).bitPattern)
        attribute("screenWindowCenter", "v2f", 8)
        append(0)
        append(0)
        attribute("screenWindowWidth", "float", 4)
        append(Float(1).bitPattern)
        for key in attributes.keys.sorted() {
            let value = attributes[key]!
            attribute(key, "string", value.utf8.count)
            header.append(contentsOf: value.utf8)
        }
        header.append(0)

        let lines = compression.linesPerBlock
        let blocks = (height + lines - 1) / lines
        let planes = names.map { channels[$0]! }, words = names.map { half.contains($0) ? 1 : 2 }
        var chunks = [[UInt8]]()
        chunks.reserveCapacity(blocks)
        for block in 0..<blocks {
            let top = block * lines, shape = EXRBlock(width: width, rows: min(lines, height - top), words: words)
            var raw = [UInt8]()
            raw.reserveCapacity(shape.bytes)
            for y in top..<(top + shape.rows) {
                for (plane, words) in zip(planes, words) {
                    for x in 0..<width {
                        let value = plane[y * width + x]
                        if words == 1 { withUnsafeBytes(of: HalfFloat.bits(value).littleEndian) { raw.append(contentsOf: $0) } }
                        else { withUnsafeBytes(of: value.bitPattern.littleEndian) { raw.append(contentsOf: $0) } }
                    }
                }
            }
            chunks.append(compression.compress(raw, block: shape) ?? raw)
        }
        var offset = UInt64(header.count + blocks * 8)
        for chunk in chunks {
            withUnsafeBytes(of: offset.littleEndian) { header.append(contentsOf: $0) }
            offset += UInt64(8 + chunk.count)
        }
        let destination = url.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString + ".partial")
        let files = FileManager.default
        try header.write(to: destination, options: .withoutOverwriting)
        defer { try? files.removeItem(at: destination) }
        let handle = try FileHandle(forWritingTo: destination)
        try handle.seekToEnd()
        for (block, chunk) in chunks.enumerated() {
            var prefix = Data()
            withUnsafeBytes(of: Int32(block * lines).littleEndian) { prefix.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(chunk.count).littleEndian) { prefix.append(contentsOf: $0) }
            try handle.write(contentsOf: prefix + chunk)
        }
        try handle.close()
        if files.fileExists(atPath: url.path) { _ = try files.replaceItemAt(url, withItemAt: destination) }
        else { try files.moveItem(at: destination, to: url) }
    }
}

public enum EXRFailure: Error, LocalizedError, Equatable, Sendable {
    case unsupported(String), malformed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let feature): "This platform cannot write or read OpenEXR \(feature)."
        case .malformed(let reason): "Malformed OpenEXR file: \(reason)."
        }
    }
}
