import Foundation

/// Radiance RGBE scanlines. Both axes can be flipped. Plain pixels and
/// modern per-channel run lengths share the same scanline buffer.
private struct RGBEReader {
    let bytes: UnsafeBufferPointer<UInt8>
    var cursor = 0
    let malformed = ModelingError("Invalid Radiance RGBE panorama")

    mutating func line() throws -> String {
        guard let end = bytes[cursor...].firstIndex(of: 10), end - cursor < 4096 else { throw malformed }
        defer { cursor = end + 1 }
        return String(decoding: bytes[cursor..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    mutating func decode() throws -> Texture2D.Level {
        let header = try line()
        guard header == "#?RADIANCE" || header == "#?RGBE" else { throw malformed }
        var rgb = false
        while true {
            let field = try line()
            if field.isEmpty { break }
            if field == "FORMAT=32-bit_rle_rgbe" { rgb = true }
        }
        let size = try line().split(whereSeparator: \.isWhitespace)
        guard rgb, size.count == 4, size[0] == "-Y" || size[0] == "+Y", size[2] == "+X" || size[2] == "-X",
              let h = Int(size[1]), let w = Int(size[3]), w > 0, h > 0, w <= 16384, h <= 8192 else { throw malformed }
        // Panoramas wider than a texture's limit are halved while they load.
        let halve = w > 8192 || h > 4096
        guard !halve || (w.isMultiple(of: 2) && h.isMultiple(of: 2)) else { throw malformed }
        let flipX = size[2] == "-X", flipY = size[0] == "+Y"
        let outW = halve ? w / 2 : w, outH = halve ? h / 2 : h
        var pixels = [V4](repeating: halve ? .zero : V4(0, 0, 0, 1), count: outW * outH)
        var row = [UInt8](repeating: 0, count: w * 4)
        let scale = (0...255).map { $0 == 0 ? Float.zero : Float(sign: .plus, exponent: $0 - 136, significand: 1) }
        for y in 0..<h {
            guard cursor + 4 <= bytes.count else { throw malformed }
            if w >= 8 && bytes[cursor] == 2 && bytes[cursor + 1] == 2 && bytes[cursor + 2] < 128 {
                guard Int(bytes[cursor + 2]) * 256 + Int(bytes[cursor + 3]) == w else { throw malformed }
                cursor += 4
                for plane in 0..<4 {
                    var i = plane * w
                    let end = i + w
                    while i < end {
                        guard cursor < bytes.count else { throw malformed }
                        let packet = Int(bytes[cursor])
                        cursor += 1
                        let run = packet > 128, length = run ? packet - 128 : packet
                        let consumed = run ? 1 : length
                        guard length > 0, i + length <= end, cursor + consumed <= bytes.count else { throw malformed }
                        if run {
                            let value = bytes[cursor]
                            for k in i..<(i + length) { row[k] = value }
                        } else {
                            for k in 0..<length { row[i + k] = bytes[cursor + k] }
                        }
                        cursor += consumed
                        i += length
                    }
                }
            } else {
                guard cursor + w * 4 <= bytes.count else { throw malformed }
                for x in 0..<w {
                    for c in 0..<4 { row[c * w + x] = bytes[cursor + x * 4 + c] }
                }
                cursor += w * 4
            }
            let line = flipY ? h - 1 - y : y
            for x in 0..<w {
                let k = scale[Int(row[3 * w + x])]
                let r = min(65504, Float(row[x]) * k)
                let g = min(65504, Float(row[x + w]) * k)
                let b = min(65504, Float(row[x + 2 * w]) * k)
                let column = flipX ? w - 1 - x : x
                if halve { pixels[(line / 2) * outW + column / 2] += V4(r, g, b, 1) * 0.25 }
                else { pixels[line * w + column] = V4(r, g, b, 1) }
            }
        }
        return Texture2D.Level(validatedWidth: outW, height: outH, pixels: pixels)
    }
}

public extension Texture2D {
    convenience init(radiance data: Data) throws {
        let level = try data.withUnsafeBytes { raw -> Level in
            var reader = RGBEReader(bytes: raw.bindMemory(to: UInt8.self))
            return try reader.decode()
        }
        self.init(base: level)
    }
}
