import Foundation

extension HDRFrame {
    /// OpenEXR v2, uncompressed scanlines, linear 32-bit RGB. Streams rows to a sibling
    /// temporary file so even a 16K export needs only a row and the offset table in RAM.
    public func writeEXR(to url: URL) throws {
        let destination = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        var header = Data()
        func append(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) }
        }
        func string(_ value: String) {
            header.append(contentsOf: value.utf8)
            header.append(0)
        }
        func attribute(_ key: String, _ type: String, _ size: UInt32) {
            string(key)
            string(type)
            append(size)
        }
        append(20_000_630)
        append(2)
        attribute("channels", "chlist", 55)
        for channel in ["B", "G", "R"] {
            string(channel)
            append(2) // FLOAT
            append(0) // pLinear and padding
            append(1)
            append(1)
        }
        header.append(0)
        attribute("compression", "compression", 1)
        header.append(0)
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
        header.append(0)
        let bytes = width * 12
        let firstRow = header.count + height * 8
        for y in 0..<height {
            let offset = UInt64(firstRow + y * (bytes + 8))
            withUnsafeBytes(of: offset.littleEndian) { header.append(contentsOf: $0) }
        }
        try header.write(to: destination, options: .withoutOverwriting)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: destination) }
        let handle = try FileHandle(forWritingTo: destination)
        try handle.seekToEnd()
        var row = Data(count: bytes + 8)
        for y in 0..<height {
            row.withUnsafeMutableBytes { storage in
                let words = storage.bindMemory(to: UInt32.self)
                words[0] = UInt32(y).littleEndian
                words[1] = UInt32(bytes).littleEndian
                for x in 0..<width {
                    let rgb = pixels[y * width + x]
                    words[2 + x] = rgb.z.bitPattern.littleEndian
                    words[2 + width + x] = rgb.y.bitPattern.littleEndian
                    words[2 + 2 * width + x] = rgb.x.bitPattern.littleEndian
                }
            }
            try handle.write(contentsOf: row)
        }
        try handle.close()
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: destination)
        } else {
            try fm.moveItem(at: destination, to: url)
        }
    }
}
