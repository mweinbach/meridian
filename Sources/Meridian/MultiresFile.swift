import Foundation

/// Per-page content digests for a `MultiresSculpt`, so recomputing `contentKey()`
/// after a stroke hashes only the pages that changed.
struct MultiresDigests: Sendable {
    var cage: StackDigest?
    var levels: [[StackDigest?]] = []
    var mask: StackDigest?
    var groups: StackDigest?

    private static let zeroDispPageDigest: StackDigest = {
        var d = StackDigest()
        d.mix(0x5A45_524F_4449_5350)
        return d
    }()

    mutating func resize(levels count: Int) {
        if levels.count > count {
            levels.removeSubrange(count..<levels.count)
        } else {
            while levels.count < count { levels.append([]) }
        }
    }

    mutating func markDisplacements(level: Int, pages: [Int]) {
        let i = level - 1
        guard i >= 0 && i < levels.count, !levels[i].isEmpty else { return }
        for p in pages where p < levels[i].count { levels[i][p] = nil }
    }

    mutating func all(_ m: MultiresSculpt) -> StackDigest {
        if cage == nil {
            var plain = m.cage
            plain.groups = []
            cage = StackDigest(plain)
        }
        var digest = StackDigest()
        digest.mix(0x4D52_444E_4D52_4553)
        digest.mix(m.maxLevel)
        digest.mix(m.activeLevel)
        digest.mix(cage!)
        resize(levels: m.maxLevel)
        let zero = MultiresOffset.zeroPage
        for k in 0..<m.maxLevel {
            let store = m.displacements[k]
            if levels[k].count != store.pages.count {
                levels[k] = [StackDigest?](repeating: nil, count: store.pages.count)
            }
            var stale: [Int] = []
            for p in 0..<store.pages.count where levels[k][p] == nil {
                if store.pages[p] === zero {
                    levels[k][p] = Self.zeroDispPageDigest
                } else {
                    stale.append(p)
                }
            }
            if !stale.isEmpty {
                let staleCopy = stale
                let fresh = formParallelMap(staleCopy.count, threads: staleCopy.count > 64 ? ProcessInfo.processInfo.activeProcessorCount : 1) { i in
                    SculptDigest.words(store.bytes(staleCopy[i]))
                }
                for (i, p) in staleCopy.enumerated() { levels[k][p] = fresh[i] }
            }
            digest.mix(store.count)
            for p in 0..<store.pages.count { digest.mix(levels[k][p]!) }
        }
        if mask == nil {
            mask = Self.sparseDigest(m.masks, zero: MultiresSculpt.zeroMaskPage)
        }
        let hasMask = m.masks.pages.contains { $0 !== MultiresSculpt.zeroMaskPage }
        digest.mix(hasMask ? m.maskLevel : -1)
        if hasMask { digest.mix(mask!) }
        if groups == nil {
            groups = Self.sparseDigest(m.groups, zero: MultiresSculpt.zeroGroupPage)
        }
        let hasGroups = m.groups.pages.contains { $0 !== MultiresSculpt.zeroGroupPage }
        digest.mix(hasGroups ? m.groupLevel : -1)
        if hasGroups { digest.mix(groups!) }
        return digest
    }

    private static func sparseDigest<T: BitwiseCopyable & Sendable>(_ store: SculptPages<T>,
                                                                     zero: SculptPages<T>.Page) -> StackDigest {
        var d = StackDigest()
        d.mix(store.count)
        let dirty = (0..<store.pages.count).filter { store.pages[$0] !== zero }
        d.mix(dirty.count)
        guard !dirty.isEmpty else { return d }
        let hashes = formParallelMap(dirty.count, threads: dirty.count > 64 ? ProcessInfo.processInfo.activeProcessorCount : 1) { i in
            SculptDigest.words(store.bytes(dirty[i]))
        }
        for (i, p) in dirty.enumerated() {
            d.mix(p)
            d.mix(hashes[i])
        }
        return d
    }
}

/// Binary file format (`MRDNMRES`, version 1) for `MultiresSculpt`. Little-endian.
///
/// Header (48 bytes, content key at the same offset `32..<48` as `MRDNSCLP`):
/// - `0..8`:   `"MRDNMRES"`
/// - `8..12`:  `UInt32` version (1)
/// - `12..16`: `UInt32` flags: 1 UVs, 2 parts, 4 creases, 8 sharp, 16 seams, 32 mask, 64 face groups, 128 normal weighting
/// - `16..20`: `UInt32` maxLevel (0...8)
/// - `20..24`: `UInt32` activeLevel (0...maxLevel)
/// - `24..28`: `UInt32` cage vertex count
/// - `28..32`: `UInt32` cage face count
/// - `32..48`: 16-byte content key (`StackDigest`)
///
/// Body:
/// - Cage: `corners: UInt32`, `positions: V × 3 Float32`, `faceSizes: F × UInt32`, `corners: C × UInt32`,
///   then optional UVs (`C × 2 Float32`), parts (`F × UInt16`, padded to 4 bytes), creases (`count`, `(a, b, c)`),
///   sharp (`count`, `(a, b)`), seams (`count`, `(a, b)`), normalWeighting (`mode: UInt32`, `weight: Float32`).
/// - For each level `1...maxLevel`: sparse page block: `pageCount: UInt32`, `indices: pageCount × UInt32`
///   (strictly ascending), then `range(p).count × 3 Float32` per listed page.
/// - Optional mask (flag 32): `maskLevel: UInt32`, then sparse page block of `Float32`.
/// - Optional face groups (flag 64): `groupLevel: UInt32`, then sparse page block of `Int32`.
extension MultiresSculpt {
    /// Bytes `fileData()` would have, without building them.
    public var fileByteCount: Int {
        let layout = encodePlan()
        return layout.totalBytes
    }

    private struct EncodePlan {
        let flags: UInt32
        let hasUVs, hasParts, hasCreases, hasSharp, hasSeams, hasMask, hasGroups, hasWeighting: Bool
        let creased: [(UInt32, UInt32, UInt32)]
        let sharp: [(UInt32, UInt32)]
        let seams: [(UInt32, UInt32)]
        let dispPages: [[Int]]
        let maskPages: [Int]
        let groupPages: [Int]
        let totalBytes: Int
    }

    private func encodePlan() -> EncodePlan {
        let hasUVs = cage.uvs.contains { $0 != .zero }
        let hasParts = cage.parts.contains { $0 != 0 }
        var creased: [(UInt32, UInt32, UInt32)] = []
        var sharp: [(UInt32, UInt32)] = []
        var seams: [(UInt32, UInt32)] = []
        for e in 0..<cage.edgeCount {
            let c = cage.creases[e], sh = cage.sharp[e], se = cage.seams[e]
            guard c != 0 || sh || se else { continue }
            let (a, b) = cage.edgeVertices(e)
            if c != 0 { creased.append((UInt32(a), UInt32(b), c.bitPattern)) }
            if sh { sharp.append((UInt32(a), UInt32(b))) }
            if se { seams.append((UInt32(a), UInt32(b))) }
        }
        let hasCreases = !creased.isEmpty, hasSharp = !sharp.isEmpty, hasSeams = !seams.isEmpty
        let hasWeighting = cage.normalWeighting != nil
        let zeroD = MultiresOffset.zeroPage
        let dispPages = displacements.map { store in (0..<store.pages.count).filter { store.pages[$0] !== zeroD } }
        let zeroM = Self.zeroMaskPage
        let maskPages = (0..<masks.pages.count).filter { masks.pages[$0] !== zeroM }
        let zeroG = Self.zeroGroupPage
        let groupPages = (0..<groups.pages.count).filter { groups.pages[$0] !== zeroG }
        let hasMask = !maskPages.isEmpty, hasGroups = !groupPages.isEmpty

        var flags: UInt32 = 0
        if hasUVs { flags |= 1 }
        if hasParts { flags |= 2 }
        if hasCreases { flags |= 4 }
        if hasSharp { flags |= 8 }
        if hasSeams { flags |= 16 }
        if hasMask { flags |= 32 }
        if hasGroups { flags |= 64 }
        if hasWeighting { flags |= 128 }

        var total = Self.fileHeader + 4 // cornerCount
        total += cage.vertexCount * 12 + cage.faceCount * 4 + cage.cornerCount * 4
        if hasUVs { total += cage.cornerCount * 8 }
        if hasParts { total += (cage.faceCount * 2 + 3) & ~3 }
        if hasCreases { total += 4 + creased.count * 12 }
        if hasSharp { total += 4 + sharp.count * 8 }
        if hasSeams { total += 4 + seams.count * 8 }
        if hasWeighting { total += 8 }
        for (k, pages) in dispPages.enumerated() {
            total += 4 + pages.count * 4
            for p in pages { total += displacements[k].range(p).count * 12 }
        }
        if hasMask {
            total += 4 + 4 + maskPages.count * 4
            for p in maskPages { total += masks.range(p).count * 4 }
        }
        if hasGroups {
            total += 4 + 4 + groupPages.count * 4
            for p in groupPages { total += groups.range(p).count * 4 }
        }
        return EncodePlan(flags: flags, hasUVs: hasUVs, hasParts: hasParts, hasCreases: hasCreases,
                          hasSharp: hasSharp, hasSeams: hasSeams, hasMask: hasMask, hasGroups: hasGroups,
                          hasWeighting: hasWeighting, creased: creased, sharp: sharp, seams: seams,
                          dispPages: dispPages, maskPages: maskPages, groupPages: groupPages, totalBytes: total)
    }

    /// The bytes of the file. Equal multires sculpts produce equal bytes.
    public func fileData() -> Data {
        var copy = self
        return copy.encodeFile()
    }

    /// The same, caching the computed content key.
    public mutating func encodeFile() -> Data {
        let digest = digests.all(self)
        let plan = encodePlan()
        var data = Data(count: plan.totalBytes)
        let cage = cage, displacements = displacements, masks = masks, groups = groups
        let maxLevel = maxLevel, activeLevel = activeLevel, maskLevel = maskLevel, groupLevel = groupLevel
        data.withUnsafeMutableBytes { raw in
            let out = raw.baseAddress!
            Self.fileMagic.withUnsafeBytes { out.copyMemory(from: $0.baseAddress!, byteCount: 8) }
            out.storeBytes(of: UInt32(1).littleEndian, toByteOffset: 8, as: UInt32.self)
            out.storeBytes(of: plan.flags.littleEndian, toByteOffset: 12, as: UInt32.self)
            out.storeBytes(of: UInt32(maxLevel).littleEndian, toByteOffset: 16, as: UInt32.self)
            out.storeBytes(of: UInt32(activeLevel).littleEndian, toByteOffset: 20, as: UInt32.self)
            out.storeBytes(of: UInt32(cage.vertexCount).littleEndian, toByteOffset: 24, as: UInt32.self)
            out.storeBytes(of: UInt32(cage.faceCount).littleEndian, toByteOffset: 28, as: UInt32.self)
            out.storeBytes(of: digest.a.littleEndian, toByteOffset: 32, as: UInt64.self)
            out.storeBytes(of: digest.b.littleEndian, toByteOffset: 40, as: UInt64.self)

            var at = Self.fileHeader
            func putU32(_ v: UInt32) {
                out.storeBytes(of: v.littleEndian, toByteOffset: at, as: UInt32.self)
                at += 4
            }
            putU32(UInt32(cage.cornerCount))
            for p in cage.positions {
                putU32(p.x.bitPattern); putU32(p.y.bitPattern); putU32(p.z.bitPattern)
            }
            for f in 0..<cage.faceCount { putU32(UInt32(cage.face(f).count)) }
            for c in cage.corners { putU32(UInt32(c)) }
            if plan.hasUVs {
                for uv in cage.uvs { putU32(uv.x.bitPattern); putU32(uv.y.bitPattern) }
            }
            if plan.hasParts {
                for part in cage.parts {
                    out.storeBytes(of: UInt16(part).littleEndian, toByteOffset: at, as: UInt16.self)
                    at += 2
                }
                while at & 3 != 0 {
                    out.storeBytes(of: UInt8(0), toByteOffset: at, as: UInt8.self)
                    at += 1
                }
            }
            if plan.hasCreases {
                putU32(UInt32(plan.creased.count))
                for (a, b, c) in plan.creased { putU32(a); putU32(b); putU32(c) }
            }
            if plan.hasSharp {
                putU32(UInt32(plan.sharp.count))
                for (a, b) in plan.sharp { putU32(a); putU32(b) }
            }
            if plan.hasSeams {
                putU32(UInt32(plan.seams.count))
                for (a, b) in plan.seams { putU32(a); putU32(b) }
            }
            if let w = cage.normalWeighting {
                let code: UInt32 = w.mode == "area" ? 0 : w.mode == "angle" ? 1 : 2
                putU32(code)
                putU32(w.weight.bitPattern)
            }
            func writeSparse<T: BitwiseCopyable & Sendable>(_ store: SculptPages<T>, _ pages: [Int]) {
                putU32(UInt32(pages.count))
                for p in pages { putU32(UInt32(p)) }
                let width = MemoryLayout<T>.stride
                var offsets = [Int](repeating: 0, count: pages.count)
                var cursor = at
                for (i, p) in pages.enumerated() {
                    offsets[i] = cursor
                    cursor += store.range(p).count * width
                }
                let finalOffsets = offsets
                nonisolated(unsafe) let target = out
                sculptParallel(pages.count, grain: 32) { i in
                    let bytes = store.bytes(pages[i])
                    (target + finalOffsets[i]).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
                }
                at = cursor
            }
            for k in 0..<maxLevel { writeSparse(displacements[k], plan.dispPages[k]) }
            if plan.hasMask {
                putU32(UInt32(maskLevel))
                writeSparse(masks, plan.maskPages)
            }
            if plan.hasGroups {
                putU32(UInt32(groupLevel))
                writeSparse(groups, plan.groupPages)
            }
        }
        return data
    }

    /// The content key named in the 48-byte header of a multires file, or nil if the header is not `MRDNMRES`.
    public static func fileKey(_ header: Data) -> String? {
        guard header.count >= fileHeader, header.prefix(8).elementsEqual(fileMagic) else { return nil }
        var digest = StackDigest()
        (digest.a, digest.b) = header.withUnsafeBytes { raw in
            (UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 32, as: UInt64.self)),
             UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 40, as: UInt64.self)))
        }
        return SculptDigests.text(digest)
    }

    /// Whether `header` begins with the multires file magic `MRDNMRES`.
    public static func isMultiresFile(_ header: Data) -> Bool {
        header.count >= 8 && header.prefix(8).elementsEqual(fileMagic)
    }

    /// Decode and validate a file written by `fileData()`.
    public init(file data: Data) throws {
        try self.init(file: data, checkingCounts: nil)
    }

    /// Recovery can reject the combined working set before building either
    /// hierarchy or decoding sparse layers. Ordinary file loads are unchanged.
    init(file data: Data, checkingCounts: (([MultiresCounts]) throws -> Void)?) throws {
        func damaged(_ reason: String) -> ModelingError { ModelingError("The multires sculpt file is damaged: \(reason)") }
        guard data.count >= Self.fileHeader, data.prefix(8).elementsEqual(Self.fileMagic) else {
            throw ModelingError("This is not a multires sculpt file: it does not begin with MRDNMRES")
        }
        let (version, flags, maxL, activeL, cageV, cageF) = data.withUnsafeBytes { raw in
            (UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self)),
             UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self)),
             UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self)),
             UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 20, as: UInt32.self)),
             UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 24, as: UInt32.self)),
             UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 28, as: UInt32.self)))
        }
        guard version == 1 else { throw ModelingError("The multires sculpt file is version \(version); this build reads version 1") }
        guard flags < 256 else { throw damaged("its header has flags this version does not know") }
        guard maxL <= UInt32(Self.maximumLevel), activeL <= maxL else {
            throw damaged("it claims maxLevel \(maxL) and activeLevel \(activeL)")
        }
        guard cageV >= 3, cageF >= 1, cageV <= UInt32(Self.maximumVertices), cageF <= UInt32(PolyMesh.maximumTriangles) else {
            throw damaged("its cage claims \(cageV) vertices and \(cageF) faces")
        }
        let nV = Int(cageV), nF = Int(cageF), maxLevel = Int(maxL), activeLevel = Int(activeL)

        var built: MultiresSculpt?
        try data.withUnsafeBytes { raw in
            let base = raw.baseAddress!, total = raw.count
            var at = Self.fileHeader
            func need(_ bytes: Int) throws {
                guard bytes >= 0, bytes <= total - at else {
                    throw damaged("it ends before its data is complete (need \(bytes) more bytes at offset \(at) of \(total))")
                }
            }
            func needCount(_ count: Int, stride: Int) throws {
                guard count >= 0 else { throw damaged("negative count") }
                let (bytes, overflow) = count.multipliedReportingOverflow(by: stride)
                guard !overflow else { throw damaged("count overflows file size") }
                try need(bytes)
            }
            func u32() throws -> UInt32 {
                try need(4)
                let v = UInt32(littleEndian: (base + at).loadUnaligned(as: UInt32.self))
                at += 4
                return v
            }
            let nC = Int(try u32())
            guard nC >= 3 * nF, nC <= 6 * PolyMesh.maximumTriangles else {
                throw damaged("its cage claims \(nC) corners for \(nF) faces")
            }
            try needCount(nV, stride: 12)
            var positions: [V3] = []
            positions.reserveCapacity(nV)
            for _ in 0..<nV {
                let x = Float(bitPattern: try u32()), y = Float(bitPattern: try u32()), z = Float(bitPattern: try u32())
                let p = V3(x, y, z)
                guard PolyBuilder.valid(p) else { throw damaged("a cage position is beyond ±1000000 meters") }
                positions.append(p)
            }
            try needCount(nF, stride: 4)
            var sizes = [Int](repeating: 0, count: nF), sumSizes = 0
            for f in 0..<nF {
                let s = Int(try u32())
                guard s >= 3, s <= nC - sumSizes else { throw damaged("cage face sizes do not match its corner count") }
                sizes[f] = s
                sumSizes += s
            }
            guard sumSizes == nC else { throw damaged("cage face sizes do not match its corner count") }
            try needCount(nC, stride: 4)
            var corners = [Int](repeating: 0, count: nC)
            for i in 0..<nC {
                let c = Int(try u32())
                guard c >= 0, c < nV else { throw damaged("a cage corner names a vertex that does not exist") }
                corners[i] = c
            }
            var uvs: [V2] = []
            if flags & 1 != 0 {
                try needCount(nC, stride: 8)
                uvs.reserveCapacity(nC)
                var any = false
                for _ in 0..<nC {
                    let u = Float(bitPattern: try u32()), v = Float(bitPattern: try u32())
                    guard abs(u) <= 1e6 && abs(v) <= 1e6 else { throw damaged("a cage UV is beyond ±1000000") }
                    if u != 0 || v != 0 { any = true }
                    uvs.append(V2(u, v))
                }
                guard any else { throw damaged("it claims UVs and holds none") }
            }
            var parts: [Int] = []
            if flags & 2 != 0 {
                try need((nF * 2 + 3) & ~3)
                parts.reserveCapacity(nF)
                var any = false
                for _ in 0..<nF {
                    let p = Int(UInt16(littleEndian: (base + at).loadUnaligned(as: UInt16.self)))
                    at += 2
                    if p != 0 { any = true }
                    parts.append(p)
                }
                while at & 3 != 0 { at += 1 }
                guard any else { throw damaged("it claims parts and holds none") }
            }
            var builder = PolyBuilder(positions: positions)
            var cursor = 0
            for f in 0..<nF {
                let s = sizes[f]
                let fVerts = Array(corners[cursor..<(cursor + s)])
                let fUVs = uvs.isEmpty ? [V2](repeating: .zero, count: s) : Array(uvs[cursor..<(cursor + s)])
                do { try builder.addChecked(fVerts, fUVs, part: parts.isEmpty ? 0 : parts[f]) }
                catch { throw damaged("its cage is invalid: \(error)") }
                cursor += s
            }
            if flags & 4 != 0 {
                let count = Int(try u32())
                try needCount(count, stride: 12)
                for _ in 0..<count {
                    let a = Int(try u32()), b = Int(try u32()), c = Float(bitPattern: try u32())
                    guard a < nV, b < nV, a != b, c > 0, c <= 1 else { throw damaged("a cage crease is out of range") }
                    var fl = builder.flag(a, b); fl.crease = c; builder.setFlag(a, b, fl)
                }
            }
            if flags & 8 != 0 {
                let count = Int(try u32())
                try needCount(count, stride: 8)
                for _ in 0..<count {
                    let a = Int(try u32()), b = Int(try u32())
                    guard a < nV, b < nV, a != b else { throw damaged("a sharp edge is out of range") }
                    var fl = builder.flag(a, b); fl.sharp = true; builder.setFlag(a, b, fl)
                }
            }
            if flags & 16 != 0 {
                let count = Int(try u32())
                try needCount(count, stride: 8)
                for _ in 0..<count {
                    let a = Int(try u32()), b = Int(try u32())
                    guard a < nV, b < nV, a != b else { throw damaged("a seam edge is out of range") }
                    var fl = builder.flag(a, b); fl.seam = true; builder.setFlag(a, b, fl)
                }
            }
            var cage: PolyMesh
            do { cage = try builder.build(keepingUnused: true) }
            catch { throw damaged("its cage does not form a clean surface: \(error)") }
            let flagged = (0..<cage.edgeCount).filter { cage.creases[$0] != 0 || cage.sharp[$0] || cage.seams[$0] }.count
            guard flagged == builder.flags.count else { throw damaged("an edge attribute names vertices that share no edge") }
            if flags & 128 != 0 {
                let code = try u32()
                let weight = Float(bitPattern: try u32())
                guard code <= 2, weight.isFinite, (1...100).contains(weight) else { throw damaged("invalid normal weighting") }
                let mode = code == 0 ? "area" : code == 1 ? "angle" : "areaAngle"
                cage.normalWeighting = PolyNormalWeighting(mode: mode, weight: weight)
            }

            let counts = try MultiresHierarchy.predictCounts(cage: cage, upTo: maxLevel)
            try checkingCounts?(counts)
            let hierarchy = try MultiresHierarchy(cage: cage)

            func readSparseIndices(maxPages: Int) throws -> [Int] {
                let count = Int(try u32())
                guard count <= maxPages else { throw damaged("it lists \(count) pages for a layer of \(maxPages)") }
                try needCount(count, stride: 4)
                var list = [Int](repeating: 0, count: count), last = -1
                for i in 0..<count {
                    let p = Int(try u32())
                    guard p > last, p < maxPages else { throw damaged("its page indices are out of order or out of range") }
                    list[i] = p
                    last = p
                }
                return list
            }

            var displacements: [SculptPages<MultiresOffset>] = []
            if maxLevel > 0 {
                for k in 1...maxLevel {
                    let count = counts[k].vertices
                    let maxPages = SculptPages<MultiresOffset>.pageCount(count)
                    let indices = try readSparseIndices(maxPages: maxPages)
                    var offsets = [Int](repeating: 0, count: indices.count)
                    for (i, p) in indices.enumerated() {
                        offsets[i] = at
                        let elems = min(256, count - (p << 8))
                        try need(elems * 12)
                        at += elems * 12
                    }
                    let finalOffsets = offsets
                    nonisolated(unsafe) let ptr = base
                    let loaded = formParallelMap(indices.count, threads: indices.count > 32 ? ProcessInfo.processInfo.activeProcessorCount : 1) { i -> SculptPages<MultiresOffset>.Page? in
                        let p = indices[i], elems = min(256, count - (p << 8)), off = finalOffsets[i]
                        let page = SculptPages<MultiresOffset>.Page(.zero)
                        var any = false
                        for j in 0..<elems {
                            let x = Float(bitPattern: UInt32(littleEndian: (ptr + off + j * 12).loadUnaligned(as: UInt32.self)))
                            let y = Float(bitPattern: UInt32(littleEndian: (ptr + off + j * 12 + 4).loadUnaligned(as: UInt32.self)))
                            let z = Float(bitPattern: UInt32(littleEndian: (ptr + off + j * 12 + 8).loadUnaligned(as: UInt32.self)))
                            guard abs(x) <= 2e6 && abs(y) <= 2e6 && abs(z) <= 2e6 else { return nil }
                            if x != 0 || y != 0 || z != 0 { any = true }
                            page.base[j] = MultiresOffset(x: x, y: y, z: z)
                        }
                        return any ? page : nil
                    }
                    var store = SculptPages<MultiresOffset>(count: count, shared: MultiresOffset.zeroPage)
                    for (i, p) in indices.enumerated() {
                        guard let page = loaded[i] else {
                            throw damaged("a displacement at level \(k) is out of range or a listed page is all zero")
                        }
                        store.replace(p, with: page)
                    }
                    displacements.append(store)
                }
            }

            var maskLevel = 0
            var masks = SculptPages<Float>(count: counts[0].vertices, shared: Self.zeroMaskPage)
            if flags & 32 != 0 {
                let ml = Int(try u32())
                guard ml <= maxLevel else { throw damaged("maskLevel \(ml) exceeds maxLevel \(maxLevel)") }
                maskLevel = ml
                let count = counts[ml].vertices
                let indices = try readSparseIndices(maxPages: SculptPages<Float>.pageCount(count))
                guard !indices.isEmpty else { throw damaged("it claims a mask and holds none") }
                masks = SculptPages<Float>(count: count, shared: Self.zeroMaskPage)
                for p in indices {
                    let elems = min(256, count - (p << 8))
                    try need(elems * 4)
                    let page = SculptPages<Float>.Page(0)
                    var any = false
                    for j in 0..<elems {
                        let w = Float(bitPattern: try u32())
                        guard w >= 0 && w <= 1 else { throw damaged("a mask value is outside 0...1") }
                        if w != 0 { any = true }
                        page.base[j] = w == 0 ? 0 : w
                    }
                    guard any else { throw damaged("a listed mask page is all zero") }
                    masks.replace(p, with: page)
                }
            }

            var groupLevel = 0
            var groups = SculptPages<Int32>(count: counts[0].sculptFaces, shared: Self.zeroGroupPage)
            if flags & 64 != 0 {
                let gl = Int(try u32())
                guard gl <= maxLevel else { throw damaged("groupLevel \(gl) exceeds maxLevel \(maxLevel)") }
                groupLevel = gl
                let count = counts[gl].sculptFaces
                let indices = try readSparseIndices(maxPages: SculptPages<Int32>.pageCount(count))
                guard !indices.isEmpty else { throw damaged("it claims face groups and holds none") }
                groups = SculptPages<Int32>(count: count, shared: Self.zeroGroupPage)
                for p in indices {
                    let elems = min(256, count - (p << 8))
                    try need(elems * 4)
                    let page = SculptPages<Int32>.Page(0)
                    var any = false
                    for j in 0..<elems {
                        let g = Int32(bitPattern: try u32())
                        guard g >= 0 else { throw damaged("a face group is negative") }
                        if g != 0 { any = true }
                        page.base[j] = g
                    }
                    guard any else { throw damaged("a listed face group page is all zero") }
                    groups.replace(p, with: page)
                }
            }

            guard at == total else { throw damaged("it has \(total - at) trailing bytes") }
            built = MultiresSculpt(cage: cage, hierarchy: hierarchy, activeLevel: activeLevel,
                                   displacements: displacements, maskLevel: maskLevel, masks: masks,
                                   groupLevel: groupLevel, groups: groups)
        }
        guard var decoded = built else { throw damaged("incomplete") }
        let named = Self.fileKey(data)
        guard decoded.contentKey() == named else { throw damaged("its content does not match the key in its header") }
        self = decoded
    }
}

extension MultiresSculpt: Equatable {
    /// 32 hexadecimal digits naming the exact content (cage, active level, displacements, masks and groups).
    public mutating func contentKey() -> String { SculptDigests.text(digests.all(self)) }

    public var key: String {
        var copy = self
        return copy.contentKey()
    }

    public static func == (a: MultiresSculpt, b: MultiresSculpt) -> Bool { a.key == b.key }
}

/// Recent `MultiresSculpt` states held in memory so scenes restored without an asset folder
/// (undo checkpoints, draft forks) resolve them by content key, matching `SculptShelf`.
final class MultiresShelf: @unchecked Sendable {
    static let shared = MultiresShelf()
    var budget = 1 << 30
    private let lock = NSLock()
    private var states: [String: (multires: MultiresSculpt, cost: Int)] = [:]
    private var order: [String] = []
    private var total = 0
    private var latest: MultiresSculpt?

    func keep(_ multires: MultiresSculpt, key: String) {
        let trimmed = multires.trimmedForStorage()
        lock.lock()
        defer { lock.unlock() }
        if states[key] != nil {
            order.removeAll { $0 == key }
            order.append(key)
            return
        }
        let cost = latest.map { trimmed.changedBytes(from: $0) }
            ?? (trimmed.levelInfos().reduce(0) { $0 + $1.displacementBytes } + trimmed.cage.vertexCount * 32 + 1024)
        states[key] = (trimmed, cost)
        order.append(key)
        total += cost
        latest = trimmed
        while total > budget, order.count > 4 {
            total -= states.removeValue(forKey: order.removeFirst())?.cost ?? 0
        }
    }

    func find(_ key: String) -> MultiresSculpt? {
        lock.lock()
        defer { lock.unlock() }
        return states[key]?.multires
    }
}
