import Foundation

extension ImageLayers {
    /// Only explicitly managed renders opt into new header bytes. The grade's
    /// display view is intentionally absent from this scene-linear interchange.
    public mutating func markLinearBeauty(grade: CompositeStack?, input: InputColorSpace? = nil) {
        let active = grade?.isEnabled == true ? grade : nil
        let plates = active?.graph?.activeNodes.filter { $0.inputColor != nil || $0.ocio != nil } ?? []
        guard input != nil || active?.workingSpace != nil || !plates.isEmpty else { return }
        attributes["meridian:sceneSpace"] = InputColorSpace.linearRec709.rawValue
        attributes["meridian:workingSpace"] = (active?.workingSpace ?? .rec709).rawValue
        if let input { attributes["meridian:sourceEncoding"] = input.rawValue }
        let bakes = plates.compactMap { $0.ocio?.digest }
        if !bakes.isEmpty { attributes["meridian:ocioDigests"] = bakes.joined(separator: ",") }
    }
}

/// Storage for a resolved frame. Deep authors supply counts and per-sample
/// channels to EXRPart instead of treating the beauty or passes as samples.
public enum EXRLayout: String, Codable, CaseIterable, Sendable {
    case scanline, tiled, multipart, tiledMultipart

    var isMultipart: Bool { self == .multipart || self == .tiledMultipart }
    var tiles: EXRTileSize? { self == .tiled || self == .tiledMultipart ? EXRTileSize() : nil }
}

extension RenderJobPlan {
    public var exrLayout: EXRLayout { item.exrLayout ?? .scanline }

    func writeEXR(_ layers: ImageLayers, to url: URL) throws {
        guard exrLayout.isMultipart else {
            return try layers.writeEXR(to: url, compression: compression, tiles: exrLayout.tiles)
        }

        // Reuse the pass channel definitions. Names and Cryptomatte metadata
        // agree with the original layered image and with separate pass files.
        var parts = [EXRPart](), remaining = Set(layers.channels.keys)
        func add(_ name: String, _ channels: [String], attributes: [String: String] = [:]) throws {
            var image = ImageLayers(width: layers.width, height: layers.height)
            for channel in channels {
                guard let plane = layers.channels[channel], remaining.remove(channel) != nil else {
                    throw EXRFailure.malformed("missing or repeated channel \(channel) in \(name)")
                }
                image.set(channel, plane)
            }
            image.half = layers.half.intersection(channels)
            image.attributes = attributes
            // OpenEXR requires shared chromaticities across all parts, even
            // when Cryptomatte attributes are carried in the object part.
            for (key, value) in layers.attributes where key.hasPrefix("meridian:") {
                image.attributes[key] = value
            }
            parts.append(EXRPart(image, name: name, tiles: exrLayout.tiles, compression: compression))
        }
        try add("beauty", ["R", "G", "B"], attributes: passes.contains(.object) ? [:] : layers.attributes)
        for pass in passes {
            try add(pass.rawValue, pass.channels, attributes: pass == .object ? layers.attributes : [:])
        }
        guard remaining.isEmpty else { throw EXRFailure.unsupported("unassigned multipart channels \(remaining.sorted())") }
        try OpenEXR.write(parts, to: url)
    }
}
