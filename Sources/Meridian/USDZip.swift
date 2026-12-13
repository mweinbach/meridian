import Foundation

/// USDZ is an uncompressed zip whose entry data starts on 64-byte boundaries.
/// The first entry is the root layer.
enum USDZip {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return ~crc
    }

    static func archive(_ entries: [(name: String, data: Data)]) throws -> Data {
        var out = Data(), directory = Data()
        func u16(_ v: Int, _ d: inout Data) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        func u32(_ v: UInt32, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        for (name, data) in entries {
            let nameBytes = Data(name.utf8)
            guard data.count < Int(UInt32.max), out.count < Int(UInt32.max), nameBytes.count < 0xFFFF
            else { throw Failure(description: "USDZ entries are limited to 4 GiB") }
            let offset = out.count, crc = crc32(data)
            let start = offset + 30 + nameBytes.count + 4
            let padding = (64 - start % 64) % 64
            u32(0x0403_4B50, &out); u16(10, &out); u16(0, &out); u16(0, &out); u16(0, &out); u16(0x21, &out)
            u32(crc, &out); u32(UInt32(data.count), &out); u32(UInt32(data.count), &out)
            u16(nameBytes.count, &out); u16(4 + padding, &out)
            out.append(nameBytes)
            // An unknown extra-field record carries the alignment padding.
            u16(0x1986, &out); u16(padding, &out)
            out.append(Data(count: padding))
            out.append(data)
            u32(0x0201_4B50, &directory); u16(10, &directory); u16(10, &directory); u16(0, &directory)
            u16(0, &directory); u16(0, &directory); u16(0x21, &directory)
            u32(crc, &directory); u32(UInt32(data.count), &directory); u32(UInt32(data.count), &directory)
            u16(nameBytes.count, &directory); u16(0, &directory); u16(0, &directory); u16(0, &directory)
            u16(0, &directory); u32(0, &directory); u32(UInt32(offset), &directory)
            directory.append(nameBytes)
        }
        let start = out.count
        out.append(directory)
        u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(entries.count, &out); u16(entries.count, &out)
        u32(UInt32(directory.count), &out); u32(UInt32(start), &out); u16(0, &out)
        return out
    }

    /// Stored entries in archive order. USDZ forbids compression.
    static func entries(_ data: Data) throws -> [(name: String, data: Data)] {
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> Int { i + 2 <= bytes.count ? Int(bytes[i]) | Int(bytes[i + 1]) << 8 : -1 }
        func u32(_ i: Int) -> Int { i + 4 <= bytes.count ? u16(i) | u16(i + 2) << 16 : -1 }
        var end = bytes.count - 22
        while end >= 0 && u32(end) != 0x0605_4B50 { end -= 1 }
        guard end >= 0 else { throw Failure(description: "Not a zip archive") }
        let count = u16(end + 10)
        var cursor = u32(end + 16)
        var result: [(String, Data)] = []
        for _ in 0..<count {
            guard u32(cursor) == 0x0201_4B50 else { throw Failure(description: "Corrupt USDZ directory") }
            let method = u16(cursor + 10), size = u32(cursor + 20)
            let nameLength = u16(cursor + 28), extra = u16(cursor + 30), comment = u16(cursor + 32)
            let local = u32(cursor + 42)
            guard nameLength >= 0, cursor + 46 + nameLength <= bytes.count,
                  let name = String(bytes: bytes[(cursor + 46)..<(cursor + 46 + nameLength)], encoding: .utf8)
            else { throw Failure(description: "Corrupt USDZ directory") }
            guard method == 0 else { throw Failure(description: "Compressed USDZ entry \(name) is not allowed") }
            guard u32(local) == 0x0403_4B50 else { throw Failure(description: "Corrupt USDZ entry \(name)") }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard size >= 0, start + size <= bytes.count else { throw Failure(description: "Truncated USDZ entry \(name)") }
            result.append((name, Data(bytes[start..<(start + size)])))
            cursor += 46 + nameLength + extra + comment
        }
        return result
    }
}
