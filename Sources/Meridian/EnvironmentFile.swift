import Foundation

extension Texture2D {
    /// A 2:1 equirectangular OpenEXR panorama with R, G and B channels, HALF
    /// or FLOAT. Like a Radiance file, values are kept within 0...65504 and a
    /// panorama wider than 8192 pixels is halved while it loads.
    convenience init(environmentEXR data: Data) throws {
        let layers = try ImageLayers(exr: data)
        guard let r = layers.channels["R"], let g = layers.channels["G"], let b = layers.channels["B"] else {
            throw ModelingError("An EXR environment needs R, G and B channels")
        }
        let w = layers.width, h = layers.height
        guard w == 2 * h else { throw ModelingError("Use a 2:1 equirectangular EXR panorama") }
        func value(_ v: Float) -> Float { v.isFinite ? min(65504, max(0, v)) : 0 }
        let halve = w > 8192
        guard !halve || h.isMultiple(of: 2) else { throw ModelingError("Use an even height for an EXR panorama wider than 8192") }
        let outW = halve ? w / 2 : w, outH = halve ? h / 2 : h
        var pixels = [V4](repeating: .zero, count: outW * outH)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let p = V4(value(r[i]), value(g[i]), value(b[i]), 1)
                if halve { pixels[(y / 2) * outW + x / 2] += p * 0.25 } else { pixels[i] = p }
            }
        }
        self.init(base: Level(validatedWidth: outW, height: outH, pixels: pixels))
    }
}

extension EnvironmentRecipe {
    /// Write a generated or captured panorama: Radiance RGBE for `.hdr`, or
    /// OpenEXR with HALF (the default) or FLOAT channels for `.exr`.
    public static func encode(_ image: HDRFrame, exr: Bool, pixelType: EXRPixelType? = nil) throws -> Data {
        guard exr else { return image.radiance() }
        var layers = ImageLayers(width: image.width, height: image.height)
        layers.set(rgb: nil, image.pixels)
        layers.store(pixelType ?? .half)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-" + UUID().uuidString + ".exr")
        defer { try? FileManager.default.removeItem(at: url) }
        try layers.writeEXR(to: url)
        return try Data(contentsOf: url)
    }
}
