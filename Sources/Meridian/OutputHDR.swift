import Foundation

extension HDRFrame {
    /// Portable FloatMap: unmodified linear RGB, little-endian Float32, bottom scanline first.
    public func pfm() -> Data {
        var data = Data("PF\n\(width) \(height)\n-1.0\n".utf8)
        let headerSize = data.count
        data.count += pixels.count * 12
        data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            var offset = headerSize
            for y in (0..<height).reversed() {
                let row = y * width
                for i in row..<(row + width) {
                    let color = pixels[i]
                    bytes.storeBytes(of: color.x.bitPattern.littleEndian, toByteOffset: offset, as: UInt32.self)
                    bytes.storeBytes(of: color.y.bitPattern.littleEndian, toByteOffset: offset + 4, as: UInt32.self)
                    bytes.storeBytes(of: color.z.bitPattern.littleEndian, toByteOffset: offset + 8, as: UInt32.self)
                    offset += 12
                }
            }
        }
        return data
    }

    /// Radiance .hdr in scene-linear RGBE, without exposure or tone mapping. Negative
    /// channels become zero; the shared exponent preserves the brightest channel's range.
    public func radiance() -> Data {
        var data = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y \(height) +X \(width)\n".utf8)
        data.reserveCapacity(data.count + pixels.count * 4)
        // The modern scanline marker is only valid for widths 8...32767.
        if width < 8 {
            for pixel in pixels {
                let value = Self.rgbe(pixel)
                data.append(value.x)
                data.append(value.y)
                data.append(value.z)
                data.append(value.w)
            }
            return data
        }

        var channels = [UInt8](repeating: 0, count: width * 4)
        for y in 0..<height {
            data.append(2)
            data.append(2)
            data.append(UInt8(width >> 8))
            data.append(UInt8(width & 255))
            for x in 0..<width {
                let value = Self.rgbe(pixels[y * width + x])
                channels[x] = value.x
                channels[width + x] = value.y
                channels[2 * width + x] = value.z
                channels[3 * width + x] = value.w
            }
            for channel in 0..<4 {
                let start = channel * width
                Self.encodeRuns(channels[start..<(start + width)], into: &data)
            }
        }
        return data
    }

    private static func rgbe(_ color: V3) -> SIMD4<UInt8> {
        // 255 × 2^119 is the largest RGBE channel. NaN has no RGBE representation.
        func channel(_ value: Float) -> Float { value > 0 ? min(value, 0x1.fep126) : 0 }
        let r = channel(color.x)
        let g = channel(color.y)
        let b = channel(color.z)
        let peak = max(r, g, b)
        guard peak > 0, peak.exponent >= -128 else { return .zero }
        let exponent = peak.exponent + 1
        // Double also covers the normalization factors for Float subnormals.
        let scale = Double(sign: .plus, exponent: 8 - exponent, significand: 1)
        return SIMD4(UInt8(Double(r) * scale), UInt8(Double(g) * scale),
                     UInt8(Double(b) * scale), UInt8(exponent + 128))
    }

    private static func encodeRuns(_ bytes: ArraySlice<UInt8>, into data: inout Data) {
        var i = bytes.startIndex
        while i < bytes.endIndex {
            // Literal packet: 1...128 bytes, stopping before a profitable run.
            let start = i
            let limit = min(i + 128, bytes.endIndex)
            while i < limit {
                if i + 3 < bytes.endIndex, bytes[i] == bytes[i + 1],
                   bytes[i] == bytes[i + 2], bytes[i] == bytes[i + 3] { break }
                i += 1
            }
            if i > start {
                data.append(UInt8(i - start))
                data.append(contentsOf: bytes[start..<i])
            } else {
                // Repeat packet: high bit set, length in the remaining seven bits.
                i += 4
                while i < bytes.endIndex && i - start < 127 && bytes[i] == bytes[start] { i += 1 }
                data.append(UInt8(128 + i - start))
                data.append(bytes[start])
            }
        }
    }
}
