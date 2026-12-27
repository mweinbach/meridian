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

    /// A single flat part. Omit tiles for the original scanline layout.
    public func writeEXR(to url: URL, compression: EXRCompression = .preferred, tiles: EXRTileSize? = nil) throws {
        try OpenEXR.write([EXRPart(self, tiles: tiles, compression: compression)], to: url)
    }
}

public enum EXRFailure: Error, LocalizedError, Equatable, Sendable {
    case unsupported(String), malformed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let feature): "Meridian cannot read or write OpenEXR \(feature)."
        case .malformed(let reason): "Malformed OpenEXR file: \(reason)."
        }
    }
}
