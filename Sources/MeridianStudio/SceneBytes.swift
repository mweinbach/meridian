#if os(macOS)
import Foundation

/// Byte-level view of a saved scene. `Game.save()` writes sorted-key JSON, so two saves of the
/// same state are byte-identical. Undo compares everything except the entity list and the free
/// camera without decoding: an edit that changed only entities can then be stored as deltas.
enum SceneBytes {
    static let volatile: Set<String> = ["camera", "entities"]

    /// Value ranges of the named members of the top-level JSON object.
    static func ranges(of keys: Set<String>, in data: Data) -> [Range<Int>] {
        data.withUnsafeBytes { raw -> [Range<Int>] in
            let bytes = raw.bindMemory(to: UInt8.self)
            var found = [Range<Int>]()
            var depth = 0, i = 0, inString = false, escaped = false
            var keyStart: Int?, key: String?, valueStart: Int?
            let n = bytes.count
            while i < n {
                let c = bytes[i]
                if inString {
                    if escaped { escaped = false }
                    else if c == 0x5C { escaped = true }
                    else if c == 0x22 {
                        inString = false
                        if depth == 1, valueStart == nil, let start = keyStart {
                            key = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<i]), as: UTF8.self)
                            keyStart = nil
                        }
                    }
                    i += 1
                    continue
                }
                switch c {
                case 0x22:
                    inString = true
                    if depth == 1 && key == nil && valueStart == nil { keyStart = i + 1 }
                case 0x3A where depth == 1 && key != nil && valueStart == nil:
                    valueStart = i + 1
                case 0x7B, 0x5B: depth += 1
                case 0x7D, 0x5D, 0x2C:
                    if c != 0x2C { depth -= 1 }
                    if (depth == 1 && c == 0x2C) || depth == 0 {
                        if let name = key, let start = valueStart, keys.contains(name) { found.append(start..<i) }
                        key = nil
                        valueStart = nil
                    }
                default: break
                }
                i += 1
            }
            return found
        }
    }

    private static func segments(_ data: Data) -> [Range<Int>] {
        var result = [Range<Int>](), cursor = 0
        for range in ranges(of: volatile, in: data).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            result.append(cursor..<range.lowerBound)
            cursor = range.upperBound
        }
        result.append(cursor..<data.count)
        return result
    }

    /// True when two saves differ at most in their entities and camera.
    static func residualEqual(_ a: Data, _ b: Data) -> Bool {
        let x = segments(a), y = segments(b)
        guard x.count == y.count else { return false }
        let base = (a.startIndex, b.startIndex)
        return zip(x, y).allSatisfy { r, s in
            r.count == s.count && a[(base.0 + r.lowerBound)..<(base.0 + r.upperBound)]
                .elementsEqual(b[(base.1 + s.lowerBound)..<(base.1 + s.upperBound)])
        }
    }

    /// FNV-1a over the same residual bytes. Stable across processes.
    static func residualHash(_ data: Data) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for range in segments(data) {
                for byte in bytes[range] { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
                hash = (hash ^ 0xFF) &* 0x100_0000_01b3
            }
        }
        return hash
    }
}
#endif
