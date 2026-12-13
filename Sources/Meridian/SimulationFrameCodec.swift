import Foundation
#if canImport(zlib)
import zlib
#endif

/// One cached tick as bytes. A key frame stands alone; any other frame is
/// XORed value for value against the frame before it, so whatever did not
/// change becomes zero. Each column is split into byte planes before
/// compression, which puts the unchanged sign and exponent bytes together.
/// With `floatBits` set, a Float that changed keeps only that many mantissa
/// bits: a quantized delta for particles and vertices. Values that did not
/// change, and every value of a key frame, stay exact.
enum SimulationFrameCodec {
    enum Codec: UInt8 { case raw = 0, rle = 1, zlib = 2 }

    static var preferred: Codec {
        #if canImport(zlib)
        .zlib
        #else
        .rle
        #endif
    }

    /// The columns a decoder will reconstruct, and the payload that rebuilds
    /// them from `previous`. The encoder keeps the returned columns as its
    /// next `previous`, so lossy frames chain exactly as they decode.
    static func encode(_ current: SimulationColumns, previous: SimulationColumns?, floatBits: Int?)
        -> (payload: [UInt8], decoded: SimulationColumns) {
        var decoded = current
        if let floatBits, let previous {
            let keep = 23 - floatBits, half: UInt32 = keep > 0 ? 1 << (keep - 1) : 0, mask = ~((UInt32(1) << keep) - 1)
            let old = previous.floats
            decoded.floats.withUnsafeMutableBufferPointer { f in
                for i in f.indices where i >= old.count || f[i] != old[i] {
                    let bits = f[i]
                    // Exponent all ones is infinity or NaN; leave it alone.
                    guard keep > 0, bits & 0x7f80_0000 != 0x7f80_0000 else { continue }
                    let rounded = (bits &+ half) & mask
                    f[i] = rounded & 0x7f80_0000 == 0x7f80_0000 ? bits & mask : rounded
                }
            }
        }
        var out = [UInt8]()
        out.reserveCapacity(decoded.byteCount / 2 + 64)
        let shape: (mode: UInt8, bytes: ArraySlice<UInt8>, prefix: Int, suffix: Int)
        if let previous {
            if previous.shape == decoded.shape { shape = (1, [], 0, 0) }
            else {
                let a = previous.shape, b = decoded.shape
                var prefix = 0
                while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
                var suffix = 0
                while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
                shape = (2, b[prefix..<(b.count - suffix)], prefix, suffix)
            }
        } else { shape = (0, decoded.shape[...], 0, 0) }
        out.append(shape.mode)
        for n in [shape.prefix, shape.suffix, shape.bytes.count, decoded.floats.count, decoded.doubles.count,
                  decoded.ints.count, decoded.bytes.count] {
            SimulationColumns.appendVarint(n, to: &out)
        }
        out.append(contentsOf: shape.bytes)
        planes(decoded.floats, previous?.floats ?? [], into: &out)
        planes(decoded.doubles, previous?.doubles ?? [], into: &out)
        planes(decoded.ints, previous?.ints ?? [], into: &out)
        let oldBytes = previous?.bytes ?? []
        for (i, b) in decoded.bytes.enumerated() { out.append(i < oldBytes.count ? b ^ oldBytes[i] : b) }
        return (out, decoded)
    }

    static func decode(_ payload: [UInt8], previous: SimulationColumns?, limits: SimulationCacheLimits) throws -> SimulationColumns {
        var i = 0
        guard !payload.isEmpty, let mode = Optional(payload[0]), mode <= 2 else { throw SimulationCacheError.corrupt("unknown frame layout") }
        i = 1
        var n = [Int]()
        for _ in 0..<7 { n.append(try SimulationColumns.readVarint(payload, &i)) }
        let (prefix, suffix, shapeCount, floats, doubles, ints, bytes) = (n[0], n[1], n[2], n[3], n[4], n[5], n[6])
        let needed = shapeCount + floats * 4 + doubles * 8 + ints * 8 + bytes
        guard needed == payload.count - i else { throw SimulationCacheError.corrupt("frame sizes disagree with its payload") }
        guard floats + doubles + ints <= limits.maximumValues else {
            throw SimulationCacheError.limit("a frame holds \(floats + doubles + ints) values; the limit is \(limits.maximumValues)")
        }
        var c = SimulationColumns()
        switch mode {
        case 0:
            c.shape = Array(payload[i..<(i + shapeCount)])
        case 1:
            guard let previous, shapeCount == 0 else { throw SimulationCacheError.corrupt("a delta frame has no frame before it") }
            c.shape = previous.shape
        default:
            guard let previous, prefix + suffix <= previous.shape.count else {
                throw SimulationCacheError.corrupt("a delta frame does not fit the frame before it")
            }
            c.shape = Array(previous.shape[..<prefix]) + payload[i..<(i + shapeCount)]
                + previous.shape[(previous.shape.count - suffix)...]
        }
        i += shapeCount
        c.floats = unplanes(payload, &i, count: floats, previous: previous?.floats ?? [])
        c.doubles = unplanes(payload, &i, count: doubles, previous: previous?.doubles ?? [])
        c.ints = unplanes(payload, &i, count: ints, previous: previous?.ints ?? [])
        let oldBytes = previous?.bytes ?? []
        c.bytes = (0..<bytes).map { k in k < oldBytes.count ? payload[i + k] ^ oldBytes[k] : payload[i + k] }
        return c
    }

    private static func planes<T: FixedWidthInteger & UnsignedInteger>(_ values: [T], _ old: [T], into out: inout [UInt8]) {
        let width = MemoryLayout<T>.size, count = values.count, base = out.count
        out.append(contentsOf: repeatElement(0, count: count * width))
        out.withUnsafeMutableBufferPointer { o in
            values.withUnsafeBufferPointer { v in
                old.withUnsafeBufferPointer { p in
                    for k in 0..<count {
                        let x = k < p.count ? v[k] ^ p[k] : v[k]
                        for b in 0..<width { o[base + b * count + k] = UInt8(truncatingIfNeeded: x >> (8 * b)) }
                    }
                }
            }
        }
    }

    private static func unplanes<T: FixedWidthInteger & UnsignedInteger>(_ payload: [UInt8], _ i: inout Int, count: Int,
                                                                         previous: [T]) -> [T] {
        let width = MemoryLayout<T>.size
        var values = [T](repeating: 0, count: count)
        payload.withUnsafeBufferPointer { src in
            values.withUnsafeMutableBufferPointer { v in
                for k in 0..<count {
                    var x: T = 0
                    for b in 0..<width { x |= T(src[i + b * count + k]) << (8 * b) }
                    v[k] = k < previous.count ? x ^ previous[k] : x
                }
            }
        }
        i += count * width
        return values
    }

    static func compress(_ raw: [UInt8], codec: Codec) -> (Codec, [UInt8]) {
        switch codec {
        case .raw: return (.raw, raw)
        case .rle:
            let packed = EXRCompression.rle(raw)
            return packed.count < raw.count ? (.rle, packed) : (.raw, raw)
        case .zlib:
            #if canImport(zlib)
            var length = compressBound(uLong(raw.count))
            var out = [UInt8](repeating: 0, count: Int(length))
            let status = out.withUnsafeMutableBufferPointer { o in
                raw.withUnsafeBufferPointer { compress2(o.baseAddress!, &length, $0.baseAddress!, uLong(raw.count), 1) }
            }
            guard status == Z_OK, Int(length) < raw.count else { return (.raw, raw) }
            out.removeSubrange(Int(length)...)
            return (.zlib, out)
            #else
            return compress(raw, codec: .rle)
            #endif
        }
    }

    /// Never produces more than `size` bytes, whatever the input claims.
    static func decompress(_ stored: [UInt8], codec: Codec, size: Int) throws -> [UInt8] {
        switch codec {
        case .raw:
            guard stored.count == size else { throw SimulationCacheError.corrupt("stored frame has the wrong length") }
            return stored
        case .rle:
            guard let out = EXRCompression.unrle(stored[...], size: size), out.count == size else {
                throw SimulationCacheError.corrupt("run-length frame does not decode")
            }
            return out
        case .zlib:
            #if canImport(zlib)
            var length = uLong(size)
            var out = [UInt8](repeating: 0, count: size)
            let status = out.withUnsafeMutableBufferPointer { o in
                stored.withUnsafeBufferPointer { uncompress(o.baseAddress!, &length, $0.baseAddress!, uLong(stored.count)) }
            }
            guard status == Z_OK, Int(length) == size else { throw SimulationCacheError.corrupt("zlib frame does not decode") }
            return out
            #else
            throw SimulationCacheError.unsupported("this cache is zlib-compressed and zlib is unavailable on this platform")
            #endif
        }
    }
}
