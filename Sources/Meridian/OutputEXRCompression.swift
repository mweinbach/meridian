import Foundation
#if canImport(zlib)
import zlib
#endif

/// Lossless OpenEXR codecs. RLE and PIZ are pure Swift and available
/// on every platform; ZIP needs the system zlib, which Apple platforms and Linux provide.
public enum EXRCompression: String, Codable, CaseIterable, Sendable {
    case none, rle, zip, piz, zips

    var code: UInt8 {
        switch self {
        case .none: 0
        case .rle: 1
        case .zips: 2
        case .zip: 3
        case .piz: 4
        }
    }

    init?(code: UInt8) {
        switch code {
        case 0: self = .none
        case 1: self = .rle
        case 2: self = .zips
        case 3: self = .zip
        case 4: self = .piz
        default: return nil
        }
    }

    public var linesPerBlock: Int {
        switch self {
        case .none, .rle, .zips: 1
        case .zip: 16
        case .piz: 32
        }
    }

    public var isAvailable: Bool {
        #if canImport(zlib)
        true
        #else
        self != .zip && self != .zips
        #endif
    }

    /// The best lossless codec available on this platform.
    public static var preferred: Self { Self.zip.isAvailable ? .zip : .rle }

    /// Returns nil when the codec would not make the block smaller. OpenEXR then
    /// stores the block raw, signalled only by its unchanged length. PIZ needs
    /// the block's shape; the byte codecs do not.
    func compress(_ raw: [UInt8], block: EXRBlock? = nil) -> [UInt8]? {
        guard self != .none, raw.count > 1 else { return nil }
        let packed: [UInt8]?
        switch self {
        case .none: packed = nil
        case .rle: packed = Self.rle(Self.predict(Self.interleave(raw)))
        case .zip, .zips: packed = Self.deflate(Self.predict(Self.interleave(raw)))
        case .piz: packed = block.flatMap { EXRPiz.compress(raw, block: $0) }
        }
        guard let packed, packed.count < raw.count else { return nil }
        return packed
    }

    func decompress(_ data: ArraySlice<UInt8>, size: Int, block: EXRBlock? = nil) -> [UInt8]? {
        if data.count == size { return Array(data) }
        let prepared: [UInt8]?
        switch self {
        case .none: return nil
        case .rle: prepared = Self.unrle(data, size: size)
        case .zip, .zips: prepared = Self.inflate(data, size: size)
        case .piz:
            guard let block, block.bytes == size else { return nil }
            return EXRPiz.decompress(data, block: block)
        }
        guard let prepared, prepared.count == size else { return nil }
        return Self.deinterleave(Self.unpredict(prepared))
    }

    // Separate even and odd bytes, so the high bytes of neighbouring floats sit together.
    static func interleave(_ raw: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: raw.count)
        let half = (raw.count + 1) / 2
        for i in raw.indices { out[(i & 1) == 0 ? i / 2 : half + i / 2] = raw[i] }
        return out
    }

    static func deinterleave(_ data: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: data.count)
        let half = (data.count + 1) / 2
        for i in out.indices { out[i] = data[(i & 1) == 0 ? i / 2 : half + i / 2] }
        return out
    }

    static func predict(_ data: [UInt8]) -> [UInt8] {
        guard var previous = data.first else { return data }
        var out = data
        for i in 1..<data.count {
            out[i] = UInt8(truncatingIfNeeded: Int(data[i]) - Int(previous) + 384)
            previous = data[i]
        }
        return out
    }

    static func unpredict(_ data: [UInt8]) -> [UInt8] {
        var out = data
        for i in out.indices.dropFirst() { out[i] = UInt8(truncatingIfNeeded: Int(out[i - 1]) + Int(out[i]) - 128) }
        return out
    }

    // A literal port of OpenEXR's rleCompress: runs of three or more identical
    // bytes, otherwise literal spans, each at most 127 long.
    static func rle(_ input: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(input.count + input.count / 64 + 2)
        let end = input.count
        var start = 0, run = 1
        while start < end {
            while run < end && input[start] == input[run] && run - start - 1 < 127 { run += 1 }
            if run - start >= 3 {
                out.append(UInt8(run - start - 1))
                out.append(input[start])
                start = run
            } else {
                while run < end && (run + 1 >= end || input[run] != input[run + 1]
                                    || run + 2 >= end || input[run + 1] != input[run + 2]) && run - start < 127 {
                    run += 1
                }
                out.append(UInt8(bitPattern: Int8(start - run)))
                out.append(contentsOf: input[start..<run])
                start = run
            }
            run += 1
        }
        return out
    }

    static func unrle(_ input: ArraySlice<UInt8>, size: Int) -> [UInt8]? {
        var out = [UInt8]()
        out.reserveCapacity(size)
        var i = input.startIndex
        while i < input.endIndex {
            let count = Int(Int8(bitPattern: input[i]))
            i += 1
            if count < 0 {
                guard i - count <= input.endIndex else { return nil }
                out.append(contentsOf: input[i..<(i - count)])
                i -= count
            } else {
                guard i < input.endIndex else { return nil }
                out.append(contentsOf: repeatElement(input[i], count: count + 1))
                i += 1
            }
            if out.count > size { return nil }
        }
        return out
    }

    static func deflate(_ input: [UInt8]) -> [UInt8]? {
        #if canImport(zlib)
        var length = compressBound(uLong(input.count))
        var out = [UInt8](repeating: 0, count: Int(length))
        let status = out.withUnsafeMutableBufferPointer { o in
            input.withUnsafeBufferPointer { compress2(o.baseAddress!, &length, $0.baseAddress!, uLong(input.count), 6) }
        }
        guard status == Z_OK else { return nil }
        out.removeSubrange(Int(length)...)
        return out
        #else
        return nil
        #endif
    }

    static func inflate(_ input: ArraySlice<UInt8>, size: Int) -> [UInt8]? {
        #if canImport(zlib)
        var length = uLong(size)
        var out = [UInt8](repeating: 0, count: size)
        let source = Array(input)
        let status = out.withUnsafeMutableBufferPointer { o in
            source.withUnsafeBufferPointer { uncompress(o.baseAddress!, &length, $0.baseAddress!, uLong(source.count)) }
        }
        return status == Z_OK && Int(length) == size ? out : nil
        #else
        return nil
        #endif
    }
}
