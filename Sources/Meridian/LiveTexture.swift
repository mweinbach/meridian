import Foundation

/// One square page of a live texture level: `LiveTexture.pageSide` texels
/// a side, row by row, four bytes each. Pages at the right and bottom of a
/// level hold texels past its edge, which nothing reads.
final class LiveTexturePage: @unchecked Sendable {
    let texels: UnsafeMutableBufferPointer<SIMD4<UInt8>>

    init(filling value: SIMD4<UInt8>) {
        texels = .allocate(capacity: LiveTexture.pageTexels)
        texels.initialize(repeating: value)
    }

    /// A page whose texels are about to be overwritten.
    init() {
        texels = .allocate(capacity: LiveTexture.pageTexels)
        texels.initialize(repeating: .zero)
    }

    init(copying other: LiveTexturePage) {
        texels = .allocate(capacity: LiveTexture.pageTexels)
        _ = texels.initialize(from: other.texels)
    }

    deinit { texels.deallocate() }
}

/// One level of a live texture at one moment: its pages and the version of
/// each. A renderer that has seen a page's version holds those texels.
public final class LiveTexturePages: @unchecked Sendable {
    let identity: LiveTexture.Identity
    let width, height: Int
    /// Pages a row.
    let across: Int
    let pages: [LiveTexturePage]
    let versions: [UInt64]
    public let sRGB: Bool

    init(identity: LiveTexture.Identity, width: Int, height: Int, pages: [LiveTexturePage], versions: [UInt64], sRGB: Bool) {
        self.identity = identity
        self.width = width
        self.height = height
        across = (width + LiveTexture.pageSide - 1) / LiveTexture.pageSide
        self.pages = pages
        self.versions = versions
        self.sRGB = sRGB
    }

    /// The bytes of the texel at a row-major index of the level.
    @inline(__always) subscript(index: Int) -> SIMD4<UInt8> {
        let x = index % width, y = index / width, side = LiveTexture.pageSide
        return pages[(y / side) * across + x / side].texels[(y % side) * side + x % side]
    }

    /// The texels of the level, rows top to bottom.
    var rows: [SIMD4<UInt8>] { (0..<(width * height)).map { self[$0] } }

    /// A page's pixel rectangle within the level: x, y, width, height.
    func rectangle(_ page: Int) -> (x: Int, y: Int, width: Int, height: Int) {
        let side = LiveTexture.pageSide, x = (page % across) * side, y = (page / across) * side
        return (x, y, min(side, width - x), min(side, height - y))
    }
}

/// A texture that changes a tile at a time many times a second, such as the
/// maps of a surface being painted. Each mip level is kept in pages of
/// 64 by 64 texels, each with a version. Writing tiles of the top level
/// remakes the levels below them for those tiles only and gives the pages
/// new versions. `texture` is the texture as it is, made without copying a
/// texel: the Metal renderers keep a copy of the pages for each submission
/// in flight and upload only pages whose version that copy has not seen,
/// and the software renderer reads the pages in place.
public final class LiveTexture: @unchecked Sendable {
    public static let pageSide = 64
    static let pageTexels = pageSide * pageSide

    /// Hands out versions, so two states of one texture never give a page the same version.
    final class Identity: @unchecked Sendable {
        private let lock = NSLock()
        private var last: UInt64 = 0

        func next() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            last += 1
            return last
        }
    }

    public let width, height: Int
    /// Whether the bytes are sRGB-encoded colour, as a colour map's are.
    public let sRGB: Bool
    let identity = Identity()
    /// Per level: its size, pages and their versions.
    private var sizes: [(width: Int, height: Int)]
    private var pages: [[LiveTexturePage]]
    private var versions: [[UInt64]]
    private var memo: Texture2D?
    private let threads: Int

    /// A texture of one colour. Sizes are 1...16384 texels a side.
    public init(width: Int, height: Int, sRGB: Bool, filling value: SIMD4<UInt8> = SIMD4(0, 0, 0, 255),
                threads: Int? = nil) throws {
        try Texture2D.Level.checkSize(width, height)
        self.width = width
        self.height = height
        self.sRGB = sRGB
        self.threads = max(1, threads ?? TextureWork.defaultThreads)
        var sizes = [(width, height)]
        while sizes.last!.0 > 1 || sizes.last!.1 > 1 { sizes.append((max(1, sizes.last!.0 / 2), max(1, sizes.last!.1 / 2))) }
        self.sizes = sizes
        let version = identity.next()
        pages = sizes.map { size in
            let count = Self.pageCount(size.0, size.1)
            return (0..<count).map { _ in LiveTexturePage(filling: value) }
        }
        versions = pages.map { [UInt64](repeating: version, count: $0.count) }
    }

    static func pageCount(_ width: Int, _ height: Int) -> Int {
        ((width + pageSide - 1) / pageSide) * ((height + pageSide - 1) / pageSide)
    }

    /// Tiles of the top level: 64 by 64 texels, numbered row by row.
    public var tileCount: Int { pages[0].count }
    public var levelCount: Int { sizes.count }

    /// Write tiles of the top level and remake the levels below them.
    /// `write` is called once for each tile, possibly on several threads at
    /// once, with the tile's texels row by row to overwrite. Unknown tiles are skipped.
    public func update(tiles: [Int], write: @escaping @Sendable (_ tile: Int, _ texels: UnsafeMutableBufferPointer<SIMD4<UInt8>>) -> Void) {
        let tiles = Array(Set(tiles.filter { (0..<tileCount).contains($0) })).sorted()
        guard !tiles.isEmpty else { return }
        memo = nil
        let version = identity.next()
        // Pages a snapshot still shares are copied before they are written;
        // a top-level page is overwritten whole, so it needs only new memory.
        func own(_ level: Int, _ page: Int) {
            if !isKnownUniquelyReferenced(&pages[level][page]) {
                pages[level][page] = level == 0 ? LiveTexturePage() : LiveTexturePage(copying: pages[level][page])
            }
            versions[level][page] = version
        }
        for tile in tiles { own(0, tile) }
        nonisolated(unsafe) let top = pages[0].map(\.texels)
        TextureWork.rows(tiles.count, threads: tiles.count > 2 ? threads : 1) { k in write(tiles[k], top[tiles[k]]) }
        // Each level remakes the part of it the changed area of the level above covers.
        var regions = tiles.map { tile -> (x: Int, y: Int, width: Int, height: Int) in
            let across = (width + Self.pageSide - 1) / Self.pageSide
            return ((tile % across) * Self.pageSide, (tile / across) * Self.pageSide, Self.pageSide, Self.pageSide)
        }
        for level in 1..<sizes.count {
            let (w, h) = sizes[level], across = (w + Self.pageSide - 1) / Self.pageSide
            var next: [(x: Int, y: Int, width: Int, height: Int)] = []
            var seen = Set<Int>()
            for r in regions {
                let x0 = min(w - 1, r.x / 2), y0 = min(h - 1, r.y / 2)
                let x1 = min(w, max(x0 + 1, (r.x + r.width + 1) / 2)), y1 = min(h, max(y0 + 1, (r.y + r.height + 1) / 2))
                let key = y0 * w + x0
                guard seen.insert(key).inserted else { continue }
                next.append((x0, y0, x1 - x0, y1 - y0))
            }
            next.sort { ($0.y, $0.x) < ($1.y, $1.x) }
            var touched = Set<Int>()
            for r in next {
                for py in (r.y / Self.pageSide)...((r.y + r.height - 1) / Self.pageSide) {
                    for px in (r.x / Self.pageSide)...((r.x + r.width - 1) / Self.pageSide) { touched.insert(py * across + px) }
                }
            }
            for page in touched.sorted() { own(level, page) }
            // Raw page pointers, so reading a texel touches no reference count.
            nonisolated(unsafe) let source = pages[level - 1].map { UnsafePointer($0.texels.baseAddress!) }
            nonisolated(unsafe) let target = pages[level].map(\.texels)
            let above = sizes[level - 1], sRGB = self.sRGB, regionList = next
            TextureWork.rows(regionList.count, threads: regionList.count > 2 ? threads : 1) { k in
                Self.reduce(regionList[k], from: source, width: above.width, height: above.height, into: target, across: across, sRGB: sRGB)
            }
            regions = next
        }
    }

    /// Box-filter one region of a level from the level above it, given as page pointers.
    private static func reduce(_ r: (x: Int, y: Int, width: Int, height: Int), from source: [UnsafePointer<SIMD4<UInt8>>],
                               width: Int, height: Int, into target: [UnsafeMutableBufferPointer<SIMD4<UInt8>>], across: Int, sRGB: Bool) {
        let side = pageSide, decode = TextureTransfer.byte
        let lastX = width - 1, lastY = height - 1, sourceAcross = (width + side - 1) / side
        source.withUnsafeBufferPointer { pages in
            decode.withUnsafeBufferPointer { decode in
                @inline(__always) func texel(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
                    pages[(y / side) * sourceAcross + x / side][(y % side) * side + x % side]
                }
                for y in r.y..<(r.y + r.height) {
                    let ya = min(lastY, 2 * y), yb = min(lastY, 2 * y + 1)
                    for x in r.x..<(r.x + r.width) {
                        let xa = min(lastX, 2 * x), xb = min(lastX, 2 * x + 1)
                        let a = texel(xa, ya), b = texel(xb, ya), c = texel(xa, yb), d = texel(xb, yb)
                        var out: SIMD4<UInt8>
                        if sRGB {
                            // Short typed steps: Swift 6.3 cannot type-check these as one expression in time.
                            @inline(__always) func mean(_ k: Int) -> UInt8 {
                                // Summed in the same order as before, so the bytes do not change.
                                let ab: Float = decode[Int(a[k])] + decode[Int(b[k])]
                                let abc: Float = ab + decode[Int(c[k])]
                                return LiveTexture.encode(0.25 * (abc + decode[Int(d[k])]))
                            }
                            let alpha: Int = Int(a.w) + Int(b.w) + Int(c.w) + Int(d.w) + 2
                            out = SIMD4<UInt8>(mean(0), mean(1), mean(2), UInt8(alpha / 4))
                        } else {
                            let sum = SIMD4<UInt16>(truncatingIfNeeded: a) &+ SIMD4<UInt16>(truncatingIfNeeded: b)
                                &+ SIMD4<UInt16>(truncatingIfNeeded: c) &+ SIMD4<UInt16>(truncatingIfNeeded: d) &+ 2
                            out = SIMD4<UInt8>(truncatingIfNeeded: sum / 4)
                        }
                        target[(y / side) * across + x / side][(y % side) * side + x % side] = out
                    }
                }
            }
        }
    }

    /// sRGB bytes for every 16-bit step of 0...1, for encoding averaged linear values.
    private static let encoding: [UInt8] = (0...65535).map { pngByte(Float($0) / 65535, sRGB: true) }

    @inline(__always) static func encode(_ x: Float) -> UInt8 { encoding[Int(min(1, max(0, x)) * 65535 + 0.5)] }

    /// The texture as it is now. Each call after a change makes a new
    /// texture that shares every page; between changes it is the same one.
    public var texture: Texture2D {
        if let memo { return memo }
        let levels = sizes.indices.map { level in
            Texture2D.Level(validatedWidth: sizes[level].width, height: sizes[level].height,
                            storage: .tiled(LiveTexturePages(identity: identity, width: sizes[level].width, height: sizes[level].height,
                                                             pages: pages[level], versions: versions[level], sRGB: sRGB)))
        }
        let made = Texture2D(liveLevels: levels)
        memo = made
        return made
    }

    /// The bytes of one texel of the top level.
    public func texel(x: Int, y: Int) -> SIMD4<UInt8> {
        precondition(x >= 0 && y >= 0 && x < width && y < height, "texel out of range")
        return pages[0][(y / Self.pageSide) * ((width + Self.pageSide - 1) / Self.pageSide) + x / Self.pageSide]
            .texels[(y % Self.pageSide) * Self.pageSide + x % Self.pageSide]
    }
}

extension Texture2D {
    /// Whether this is a snapshot of a `LiveTexture`, read from pages.
    public var isLive: Bool {
        if case .tiled = levels.first?.storage { return true }
        return false
    }

    /// The pages of every level of a live texture, top first.
    var livePages: [LiveTexturePages]? {
        guard isLive else { return nil }
        return levels.map { level in
            guard case .tiled(let pages) = level.storage else { preconditionFailure("A live texture has only paged levels") }
            return pages
        }
    }
}
