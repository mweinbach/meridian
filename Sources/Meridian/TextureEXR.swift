import Foundation

/// OpenEXR as a texture: the float maps `generateTexture` writes for emission
/// and height, or a single flat scanline or tiled file of HALF or FLOAT channels.
/// Values are scene-linear and keep their range, so an emission map above 1
/// reaches the renderers as written.
enum TextureEXR {
    static let magic: [UInt8] = [0x76, 0x2f, 0x31, 0x01]

    /// R, G and B give a colour and A its alpha. A lone Y (or a lone R) gives
    /// a grey map, which is how a height map is stored.
    static func decode(_ data: Data) throws -> Texture2D.Level {
        let layers: ImageLayers
        do { layers = try ImageLayers(exr: data) } catch { throw TextureError.invalidEXR }
        let width = layers.width, height = layers.height
        try Texture2D.Level.checkSize(width, height)
        // GPU uploads use half floats; keep every value inside their range.
        func value(_ v: Float) -> Float { v.isFinite ? min(65504, max(-65504, v)) : 0 }
        let count = width * height
        var pixels = [V4]()
        pixels.reserveCapacity(count)
        if let r = layers.channels["R"], let g = layers.channels["G"], let b = layers.channels["B"] {
            let a = layers.channels["A"]
            for i in 0..<count {
                pixels.append(V4(value(r[i]), value(g[i]), value(b[i]), a.map { saturate(value($0[i])) } ?? 1))
            }
        } else if let y = layers.channels["Y"] ?? layers.channels["R"] {
            for i in 0..<count {
                let v = value(y[i])
                pixels.append(V4(v, v, v, 1))
            }
        } else {
            throw TextureError.invalidEXR
        }
        return Texture2D.Level(validatedWidth: width, height: height, pixels: pixels)
    }
}
