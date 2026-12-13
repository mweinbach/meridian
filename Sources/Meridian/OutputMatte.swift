import Foundation

/// Cryptomatte identities (Psyop specification 1.2): MurmurHash3_x86_32 of the
/// entity ID with seed 0, nudged so the bits never form a denormal, NaN or
/// infinity when stored as a float32 channel value.
public enum ObjectMatte {
    public static let layer = "CryptoObject"

    public static func hash(_ name: String) -> UInt32 {
        var h: UInt32 = 0
        let bytes = Array(name.utf8)
        let c1: UInt32 = 0xcc9e2d51, c2: UInt32 = 0x1b873593
        let blocks = bytes.count / 4
        for i in 0..<blocks {
            var k = UInt32(bytes[4 * i]) | UInt32(bytes[4 * i + 1]) << 8
                | UInt32(bytes[4 * i + 2]) << 16 | UInt32(bytes[4 * i + 3]) << 24
            k = (k &* c1).rotateLeft(15) &* c2
            h = ((h ^ k).rotateLeft(13)) &* 5 &+ 0xe6546b64
        }
        var k: UInt32 = 0
        let tail = blocks * 4
        switch bytes.count & 3 {
        case 3: k ^= UInt32(bytes[tail + 2]) << 16; fallthrough
        case 2: k ^= UInt32(bytes[tail + 1]) << 8; fallthrough
        case 1:
            k ^= UInt32(bytes[tail])
            h ^= (k &* c1).rotateLeft(15) &* c2
        default: break
        }
        h ^= UInt32(truncatingIfNeeded: bytes.count)
        h ^= h >> 16
        h = h &* 0x85ebca6b
        h ^= h >> 13
        h = h &* 0xc2b2ae35
        return h ^ (h >> 16)
    }

    /// The bit pattern a Cryptomatte reader decodes as this object's ID.
    public static func id(_ name: String) -> UInt32 {
        let h = hash(name)
        let exponent = h >> 23 & 255
        return exponent == 0 || exponent == 255 ? h ^ (1 << 23) : h
    }

    /// Readers key metadata by the first seven hex digits of the layer name's hash.
    public static var key: String { String(String(hash(layer), radix: 16).leftPadded(8).prefix(7)) }

    /// JSON object mapping names to eight-digit hexadecimal IDs, in sorted order.
    public static func manifest(_ names: some Sequence<String>) -> String {
        let entries = Set(names).sorted().map { name -> String in
            let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\":\"\(String(id(name), radix: 16).leftPadded(8))\""
        }
        return "{" + entries.joined(separator: ",") + "}"
    }

    static func tag(_ draws: inout [Draw], from first: Int, entity: String) {
        guard first < draws.count else { return }
        let value = id(entity)
        for i in first..<draws.count where draws[i].object == 0 { draws[i].object = value }
    }
}

extension UInt32 {
    @inline(__always) fileprivate func rotateLeft(_ n: UInt32) -> UInt32 { self << n | self >> (32 - n) }
}

extension String {
    func leftPadded(_ width: Int) -> String { count >= width ? self : String(repeating: "0", count: width - count) + self }
}
