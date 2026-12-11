enum TexturePPM {
    static func decode(_ bytes: UnsafeBufferPointer<UInt8>, sRGB: Bool) throws -> Texture2D.Level {
        let binary = bytes[1] == 54
        var index = 2

        func space(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }

        func skipSeparators() {
            while index < bytes.count {
                if bytes[index] == 35 {
                    while index < bytes.count, bytes[index] != 10, bytes[index] != 13 { index += 1 }
                } else if space(bytes[index]) {
                    index += 1
                } else {
                    break
                }
            }
        }

        func number() throws -> Int {
            let before = index
            skipSeparators()
            guard index != before, index < bytes.count, (48...57).contains(bytes[index])
            else { throw TextureError.invalidPPM }
            var value = 0
            while index < bytes.count, (48...57).contains(bytes[index]) {
                value = value * 10 + Int(bytes[index] - 48)
                guard value <= 65535 else { throw TextureError.invalidPPM }
                index += 1
            }
            return value
        }

        let width = try number(), height = try number(), maximum = try number()
        try Texture2D.Level.checkSize(width, height)
        guard maximum > 0 else { throw TextureError.invalidPPM }
        let count = width * height
        let wide = maximum > 255
        if binary {
            // Consume only the raster delimiter. A space, LF or '#' can itself
            // be a channel value. Resolve CRLF using the exact raster length.
            let size = count * (wide ? 6 : 3)
            guard index < bytes.count, space(bytes[index]) else { throw TextureError.invalidPPM }
            index += 1
            if bytes.count - index == size + 1, bytes[index - 1] == 13, bytes[index] == 10 {
                index += 1
            }
            guard bytes.count - index == size else { throw TextureError.invalidPPM }
        } else {
            // At least one separator and one decimal digit per component.
            guard bytes.count - index >= count * 6 else { throw TextureError.invalidPPM }
        }

        if binary, maximum == 255, count >= Texture2D.Level.packingThreshold {
            let packed = (0..<count).map { i in
                let start = index + 3 * i
                return SIMD4(bytes[start], bytes[start + 1], bytes[start + 2], 255)
            }
            return Texture2D.Level(validatedWidth: width, height: height, storage: .rgba8(packed, sRGB: sRGB))
        }
        let transfer = TextureTransfer(maximum: maximum, sRGB: sRGB)
        func component() throws -> Float {
            let value: Int
            if binary {
                if wide {
                    value = Int(bytes[index]) << 8 | Int(bytes[index + 1])
                    index += 2
                } else {
                    value = Int(bytes[index])
                    index += 1
                }
            } else {
                value = try number()
            }
            guard value <= maximum else { throw TextureError.invalidPPM }
            return transfer.color(value)
        }

        var pixels = [V4]()
        pixels.reserveCapacity(count)
        for _ in 0..<count {
            pixels.append(try V4(component(), component(), component(), 1))
        }
        if !binary {
            skipSeparators()
            guard index == bytes.count else { throw TextureError.invalidPPM }
        }
        return Texture2D.Level(validatedWidth: width, height: height, pixels: pixels)
    }
}
