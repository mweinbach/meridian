import Foundation

/// The single-resolution tiles used by a tiled part. Edge tiles are clipped to the data window.
public struct EXRTileSize: Equatable, Sendable {
    public let width, height: Int
    public init(width: Int = 64, height: Int = 64) {
        self.width = width
        self.height = height
    }
}

/// One OpenEXR part. Flat channels have one value per pixel. Deep channels have one
/// value per sample, in row-major pixel order, in the caller's order within a pixel.
public struct EXRPart: Sendable {
    let header: EXRHeader
    public let channels: [String: [Float]]
    /// nil for flat images. A deep pixel may contain zero, one or many samples.
    public let sampleCounts: [Int]?

    public var name: String? { header.name }
    public var width: Int { header.width }
    public var height: Int { header.height }
    public var origin: (x: Int, y: Int) { (header.x, header.y) }
    public var half: Set<String> { header.half }
    public var attributes: [String: String] { header.attributes }
    public var compression: EXRCompression { header.compression }
    public var tiles: EXRTileSize? { header.tiles }

    public init(_ image: ImageLayers, name: String? = nil, tiles: EXRTileSize? = nil, compression: EXRCompression = .preferred) {
        header = EXRHeader(width: image.width, height: image.height, names: image.channels.keys.sorted(by: EXRHeader.precedes), half: image.half,
                           attributes: image.attributes, compression: compression, tiles: tiles, name: name, deep: false)
        channels = image.channels
        sampleCounts = nil
    }

    /// Each channel must contain exactly the sum of the counts. No depth sort or compositing is performed.
    public init(width: Int, height: Int, sampleCounts: [Int], channels: [String: [Float]], half: Set<String> = [],
                attributes: [String: String] = [:], name: String = "deep", tiles: EXRTileSize? = nil,
                compression: EXRCompression = .none) throws {
        let header = EXRHeader(width: width, height: height, names: channels.keys.sorted(by: EXRHeader.precedes), half: half,
                               attributes: attributes, compression: compression, tiles: tiles, name: name, deep: true)
        try header.validate()
        guard sampleCounts.count == width * height else { throw EXRFailure.malformed("expected a sample count for each pixel") }
        var total = 0
        for n in sampleCounts {
            guard n >= 0, n <= Int(Int32.max) - total else { throw EXRFailure.malformed("invalid deep sample count") }
            total += n
        }
        guard channels.values.allSatisfy({ $0.count == total }) else {
            throw EXRFailure.malformed("each deep channel needs \(total) samples")
        }
        self.init(header: header, channels: channels, sampleCounts: sampleCounts)
    }

    init(header: EXRHeader, channels: [String: [Float]], sampleCounts: [Int]?) {
        self.header = header
        self.channels = channels
        self.sampleCounts = sampleCounts
    }

    /// Convert an explicitly selected flat part. A deep image needs a deliberate compositing operation.
    public func imageLayers() throws -> ImageLayers {
        guard sampleCounts == nil else { throw EXRFailure.unsupported("deep samples as flat ImageLayers") }
        var layers = ImageLayers(width: width, height: height)
        for (name, plane) in channels { layers.set(name, plane) }
        layers.half = half
        layers.attributes = attributes
        return layers
    }
}

/// Read and write complete files without losing named parts or deep samples.
public enum OpenEXR {
    public static func read(_ data: Data) throws -> [EXRPart] {
        var reader = EXRReader(bytes: Array(data))
        return try reader.read()
    }

    public static func write(_ parts: [EXRPart], to url: URL) throws {
        let destination = url.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString + ".partial")
        let files = FileManager.default
        try Data().write(to: destination, options: .withoutOverwriting)
        defer { try? files.removeItem(at: destination) }
        let handle = try FileHandle(forWritingTo: destination)
        do { try EXRWriter.write(parts, to: handle) }
        catch { try? handle.close(); throw error }
        try handle.close()
        try files.install(destination, at: url)
    }
}

/// Shared geometry for chunk tables, clipped tiles and scanline blocks.
struct EXRHeader: Sendable {
    static let reserved: Set<String> = [
        "channels", "compression", "dataWindow", "displayWindow", "lineOrder", "pixelAspectRatio", "screenWindowCenter",
        "screenWindowWidth", "tiles", "name", "type", "version", "chunkCount", "maxSamplesPerPixel"
    ]
    static func precedes(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }
    let width, height: Int
    let names: [String]
    let half: Set<String>
    let attributes: [String: String]
    let compression: EXRCompression
    let tiles: EXRTileSize?
    let name: String?
    let deep: Bool
    var x = 0, y = 0
    var displayWindow: [Int]?
    var words: [Int] { names.map { half.contains($0) ? 1 : 2 } }
    var type: String {
        if deep { return tiles == nil ? "deepscanline" : "deeptile" }
        return tiles == nil ? "scanlineimage" : "tiledimage"
    }

    func validate() throws {
        guard RenderSettings.validSize(width, height), !names.isEmpty, Set(names).count == names.count,
              half.isSubset(of: names) else { throw EXRFailure.malformed("invalid dimensions or channel list") }
        for key in names + Array(attributes.keys) + [name].compactMap({ $0 }) {
            guard (1...255).contains(key.utf8.count), !key.utf8.contains(0) else {
                throw EXRFailure.malformed("invalid channel, attribute or part name")
            }
        }
        if let tiles, !((1...16384).contains(tiles.width) && (1...16384).contains(tiles.height)) {
            throw EXRFailure.unsupported("tile dimensions outside 1...16384")
        }
        guard compression.isAvailable else { throw EXRFailure.unsupported("\(compression.rawValue) compression") }
        if deep && compression.linesPerBlock != 1 {
            throw EXRFailure.unsupported("deep \(compression.rawValue) compression (use none, rle or zips)")
        }
    }

    var chunkWidth: Int { tiles?.width ?? width }
    var chunkHeight: Int { tiles?.height ?? compression.linesPerBlock }
    var columns: Int { (width + chunkWidth - 1) / chunkWidth }
    var chunkCount: Int { columns * ((height + chunkHeight - 1) / chunkHeight) }

    func chunk(_ index: Int) -> EXRChunk {
        let dx = index % columns, dy = index / columns
        let left = dx * chunkWidth, top = dy * chunkHeight
        return EXRChunk(left: left, top: top, width: min(chunkWidth, width - left), rows: min(chunkHeight, height - top),
                        coordinates: tiles == nil ? [y + top] : [dx, dy, 0, 0])
    }
}

struct EXRChunk {
    let left, top, width, rows: Int
    let coordinates: [Int]

    func pixels(row: Int, stride: Int) -> Range<Int> {
        let start = (top + row) * stride + left
        return start..<(start + width)
    }

    /// The count table is cumulative within each row of a chunk. In memory
    /// offsets run across the entire image so channels stay contiguous.
    func samples(row: Int, stride: Int, offsets: [Int]?) -> Range<Int> {
        let range = pixels(row: row, stride: stride)
        guard let offsets else { return range }
        return offsets[range.lowerBound]..<offsets[range.upperBound]
    }
}
