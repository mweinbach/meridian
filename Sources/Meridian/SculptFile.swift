import Foundation

/// The binary file of a sculpt: a 48 byte header, then plain arrays in the
/// sculpt's own order, little-endian as on every platform the engine builds for.
///
///     0   8 bytes   "MRDNSCLP"
///     8   UInt32    version, 1
///     12  UInt32    flags: 1 parts, 2 texture coordinates, 4 a saved base that differs from the form
///     16  UInt64    vertices
///     24  UInt64    faces
///     32  16 bytes  content key
///     48  vertices × 4 Float32   x, y, z, mask
///         faces × 4 Int32        corners, the fourth -1 for a triangle
///         faces × Int32          groups
///         faces × UInt16         parts, padded to a multiple of 4 bytes (flag 1)
///         faces × 4 × 2 Float32  texture coordinates per corner (flag 2)
///         vertices × 4 Float32   the saved base (flag 4)
///
/// Normals, connections and the search tree are rebuilt on load. The key is
/// computed again from what was read, so a file that was cut short or changed
/// is refused.
extension Sculpt {
    public static let fileExtension = "sculpt"
    static let fileMagic = Array("MRDNSCLP".utf8)
    public static let fileHeader = 48

    var storesBase: Bool {
        for p in 0..<pageCount where base.pages[p] !== vertices.pages[p] {
            let a = base.bytes(p), b = vertices.bytes(p)
            if memcmp(a.baseAddress!, b.baseAddress!, a.count) != 0 { return true }
        }
        return false
    }

    /// The bytes of the file. Equal sculpts give equal bytes.
    public func fileData() -> Data {
        var copy = self
        return copy.encodeFile()
    }

    /// The same, remembering the content key it computed.
    public mutating func encodeFile() -> Data {
        if dynamic != nil {
            var plain = (try? compacted()) ?? Sculpt(topology: .empty, vertices: SculptPages(count: 0, repeating: .zero), groups: SculptPages(count: 0, repeating: 0))
            let data = plain.encodeFile()
            digests.fileKey = plain.contentKey()
            return data
        }
        let n = vertexCount, m = faceCount, t = topology
        let digest = digests.all(self), kept = storesBase
        let flags: UInt32 = (t.parts.count > 0 ? 1 : 0) | (t.uvs.count > 0 ? 2 : 0) | (kept ? 4 : 0)
        let partBytes = t.parts.count > 0 ? (2 * m + 3) & ~3 : 0
        let total = Self.fileHeader + 16 * n + 16 * m + 4 * m + partBytes + (t.uvs.count > 0 ? 32 * m : 0) + (kept ? 16 * n : 0)
        var data = Data(count: total)
        let vertices = vertices, groups = groups, base = base
        data.withUnsafeMutableBytes { raw in
            let out = raw.baseAddress!
            Self.fileMagic.withUnsafeBytes { out.copyMemory(from: $0.baseAddress!, byteCount: 8) }
            out.storeBytes(of: UInt32(1), toByteOffset: 8, as: UInt32.self)
            out.storeBytes(of: flags, toByteOffset: 12, as: UInt32.self)
            out.storeBytes(of: UInt64(n), toByteOffset: 16, as: UInt64.self)
            out.storeBytes(of: UInt64(m), toByteOffset: 24, as: UInt64.self)
            out.storeBytes(of: digest.a, toByteOffset: 32, as: UInt64.self)
            out.storeBytes(of: digest.b, toByteOffset: 40, as: UInt64.self)
            nonisolated(unsafe) let target = out
            func pages<T>(_ store: SculptPages<T>, at offset: Int) {
                let width = MemoryLayout<T>.stride
                sculptParallel(store.pages.count, grain: 64) { p in
                    let bytes = store.bytes(p)
                    (target + offset + (p << SculptPages<T>.shift) * width).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
                }
            }
            var at = Self.fileHeader
            pages(vertices, at: at)
            at += 16 * n
            (out + at).copyMemory(from: t.faces.bytes.baseAddress!, byteCount: 16 * m)
            at += 16 * m
            pages(groups, at: at)
            at += 4 * m
            if t.parts.count > 0 {
                (out + at).copyMemory(from: t.parts.bytes.baseAddress!, byteCount: 2 * m)
                at += partBytes
            }
            if t.uvs.count > 0 {
                (out + at).copyMemory(from: t.uvs.bytes.baseAddress!, byteCount: 32 * m)
                at += 32 * m
            }
            if kept { pages(base, at: at) }
        }
        return data
    }

    /// Content key matching the header `encodeFile()` writes (for dynamic sculpts, the compacted v1 file key).
    mutating func savedFileKey() -> String {
        guard dynamic != nil else { return contentKey() }
        if let kept = digests.fileKey { return kept }
        guard var plain = try? compacted() else { return contentKey() }
        let key = plain.contentKey()
        digests.fileKey = key
        return key
    }

    /// The content key a file names in its header, or nil when the bytes are not a sculpt file.
    public static func fileKey(_ header: Data) -> String? {
        guard header.count >= fileHeader, header.prefix(8).elementsEqual(fileMagic) else { return nil }
        var digest = StackDigest()
        (digest.a, digest.b) = header.withUnsafeBytes { raw in
            (raw.loadUnaligned(fromByteOffset: 32, as: UInt64.self), raw.loadUnaligned(fromByteOffset: 40, as: UInt64.self))
        }
        return SculptDigests.text(digest)
    }

    /// Read a file written by `fileData()`. Every count, index and number is
    /// checked before it is used, and the content must match the key in the header.
    public init(file data: Data) throws {
        func damaged(_ reason: String) -> ModelingError { ModelingError("The sculpt file is damaged: \(reason)") }
        guard data.count >= Self.fileHeader, data.prefix(8).elementsEqual(Self.fileMagic) else {
            if data.count >= 8, data.prefix(8).elementsEqual(MultiresSculpt.fileMagic) {
                throw ModelingError("This is a multiresolution sculpt file; load it with MultiresSculpt(file:)")
            }
            throw ModelingError("This is not a sculpt file: it does not begin with MRDNSCLP")
        }
        let (version, flags, n64, m64) = data.withUnsafeBytes { raw in
            (raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self), raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self),
             raw.loadUnaligned(fromByteOffset: 16, as: UInt64.self), raw.loadUnaligned(fromByteOffset: 24, as: UInt64.self))
        }
        guard version == 1 else { throw ModelingError("The sculpt file is version \(version); this build reads version 1") }
        guard flags < 8 else { throw damaged("its header has flags this version does not know") }
        guard n64 >= 3, n64 <= UInt64(Self.maximumVertices), m64 >= 1, m64 <= UInt64(2 * Self.maximumVertices) else {
            throw damaged("it claims \(n64) vertices and \(m64) faces; a sculpt holds 3...\(Self.maximumVertices) vertices")
        }
        let n = Int(n64), m = Int(m64)
        let partBytes = flags & 1 != 0 ? (2 * m + 3) & ~3 : 0
        let total = Self.fileHeader + 16 * n + 16 * m + 4 * m + partBytes + (flags & 2 != 0 ? 32 * m : 0) + (flags & 4 != 0 ? 16 * n : 0)
        guard data.count == total else {
            throw damaged("it is \(data.count) bytes long, and \(n) vertices with \(m) faces need \(total)")
        }
        self = try data.withUnsafeBytes { raw -> Sculpt in
            nonisolated(unsafe) let bytes = raw.baseAddress!
            func checked(_ offset: Int, _ what: String) throws -> SculptPages<V4> {
                let pages = SculptPages<V4>(count: n, padding: .zero) { (bytes + offset + 16 * $0).loadUnaligned(as: V4.self) }
                let sound = formParallelMap(pages.pages.count, threads: SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount) { p in
                    pages.range(p).allSatisfy { i in
                        let v = pages[i]
                        return abs(v.x) <= 1e6 && abs(v.y) <= 1e6 && abs(v.z) <= 1e6 && v.w >= 0 && v.w <= 1
                    }
                }
                guard !sound.contains(false) else { throw damaged("\(what) holds a position beyond ±1000000 meters or a mask outside 0...1") }
                return pages
            }
            var at = Self.fileHeader
            let vertices = try checked(at, "its form")
            at += 16 * n
            let faces = [SIMD4<Int32>](unsafeUninitializedCapacity: m) { buffer, count in
                UnsafeMutableRawPointer(buffer.baseAddress!).copyMemory(from: bytes + at, byteCount: 16 * m)
                count = m
            }
            at += 16 * m
            var last: Int32 = 0
            for c in faces {
                let triangle = c.w == -1
                guard c.x >= 0, c.y >= 0, c.z >= 0, c.x < n, c.y < n, c.z < n, triangle || (c.w >= 0 && c.w < n),
                      c.x != c.y, c.y != c.z, c.x != c.z, triangle || (c.w != c.x && c.w != c.y && c.w != c.z) else {
                    throw damaged("a face names a vertex that does not exist, or the same vertex twice")
                }
                let low = SculptTopology.lowest(c)
                guard low >= last else { throw damaged("its faces are out of order") }
                last = low
            }
            let groupsAt = at
            let groups = SculptPages<Int32>(count: m, padding: 0) { (bytes + groupsAt + 4 * $0).loadUnaligned(as: Int32.self) }
            at += 4 * m
            var parts: [UInt16] = [], uvs: [V2] = []
            if flags & 1 != 0 {
                parts = [UInt16](unsafeUninitializedCapacity: m) { buffer, count in
                    UnsafeMutableRawPointer(buffer.baseAddress!).copyMemory(from: bytes + at, byteCount: 2 * m)
                    count = m
                }
                guard parts.contains(where: { $0 != 0 }) else { throw damaged("it claims parts and holds none") }
                at += partBytes
            }
            if flags & 2 != 0 {
                uvs = [V2](unsafeUninitializedCapacity: 4 * m) { buffer, count in
                    UnsafeMutableRawPointer(buffer.baseAddress!).copyMemory(from: bytes + at, byteCount: 32 * m)
                    count = 4 * m
                }
                guard uvs.allSatisfy({ abs($0.x) <= 1e6 && abs($0.y) <= 1e6 }), uvs.contains(where: { $0 != .zero }) else {
                    throw damaged("a texture coordinate is beyond ±1000000, or it claims coordinates and holds none")
                }
                at += 32 * m
            }
            let base = flags & 4 != 0 ? try checked(at, "its saved base") : nil
            let topology: SculptTopology
            do { topology = try SculptTopology(positions: vertices, faces: faces, parts: parts, uvs: uvs) }
            catch { throw damaged("its faces do not join into a clean skin") }
            return Sculpt(topology: topology, vertices: vertices, groups: groups, base: base)
        }
        let named = Self.fileKey(data)
        guard contentKey() == named else { throw damaged("its content does not match the key in its header") }
    }
}
