import Foundation

/// The triangles a paint document covers, gathered from one or more model
/// parts that share a UV layout. Vertices split at seams stay split.
public struct PaintSurface: Sendable {
    public let positions: [V3]
    public let normals: [V3]
    public let uvs: [V2]
    public let triangles: [SIMD3<Int32>]
    /// The model part each triangle came from.
    public let parts: [Int32]

    /// Parts as (part number, rest mesh). UVs must lie in 0...1.
    public init(parts: [(index: Int, mesh: Mesh)]) throws {
        var positions: [V3] = [], normals: [V3] = [], uvs: [V2] = [], triangles: [SIMD3<Int32>] = [], owner: [Int32] = []
        for (index, mesh) in parts {
            let first = Int32(positions.count)
            for v in mesh.vertices {
                guard (-0.001...1.001).contains(v.uv.x), (-0.001...1.001).contains(v.uv.y) else {
                    throw ModelingError("Part \(index) has UVs outside 0...1. Give it a texture layout first, for example with unwrapMesh")
                }
                positions.append(v.position)
                normals.append(length(v.normal) > 0 ? normalized(v.normal) : V3(0, 1, 0))
                uvs.append(v.uv)
            }
            let index32 = Int32(index), i = mesh.indices
            for t in stride(from: 0, to: i.count - 2, by: 3) {
                triangles.append(SIMD3(first + Int32(i[t]), first + Int32(i[t + 1]), first + Int32(i[t + 2])))
                owner.append(index32)
            }
        }
        guard !triangles.isEmpty else { throw ModelingError("The surface to paint has no triangles") }
        guard triangles.count <= PolyMesh.maximumTriangles else { throw ModelingError("The surface to paint has more than \(PolyMesh.maximumTriangles) triangles") }
        self.positions = positions
        self.normals = normals
        self.uvs = uvs
        self.triangles = triangles
        self.parts = owner
    }

    /// Lowest and highest corner.
    public var bounds: (low: V3, high: V3) {
        var low = positions[0], high = low
        for p in positions {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        return (low, high)
    }

    /// A digest of every position, normal, UV and triangle. Equal surfaces give equal digests on every platform.
    public var fingerprint: UInt64 {
        var hash = PaintHash()
        hash.add(positions.count)
        for p in positions { hash.add(p) }
        for n in normals { hash.add(n) }
        for uv in uvs { hash.add(V3(uv.x, uv.y, 0)) }
        for t in triangles { hash.add(Int(t.x)); hash.add(Int(t.y)); hash.add(Int(t.z)) }
        for p in parts { hash.add(Int(p)) }
        return hash.value
    }

    public func tree() -> SurfaceTree { SurfaceTree(positions: positions, triangles: triangles) }
}

/// FNV-1a over the bytes of values, little-endian on every platform.
struct PaintHash {
    private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func add(_ byte: UInt8) {
        value ^= UInt64(byte)
        value &*= 0x0000_0100_0000_01b3
    }

    mutating func add(_ word: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) { add(UInt8(truncatingIfNeeded: word >> UInt32(shift))) }
    }

    mutating func add(_ v: Int) { add(UInt32(truncatingIfNeeded: v)); add(UInt32(truncatingIfNeeded: v >> 32)) }
    mutating func add(_ f: Float) { add(f.bitPattern) }
    mutating func add(_ v: V3) { add(v.x); add(v.y); add(v.z) }
    mutating func add(_ data: Data) { for byte in data { add(byte) } }
}

/// One 3D box; empty when `low` exceeds `high`.
struct PaintBox: Sendable {
    var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)

    var isEmpty: Bool { low.x > high.x }

    mutating func include(_ p: V3) {
        low = pointwiseMin(low, p)
        high = pointwiseMax(high, p)
    }

    func reaches(_ p: V3, _ radius: Float) -> Bool {
        guard !isEmpty else { return false }
        let d = pointwiseMax(pointwiseMax(low - p, p - high), .zero)
        return dot(d, d) <= radius * radius
    }
}

/// Where every texel of a paint document lies on the surface. Texels are
/// stored in 64 × 64 tiles, tile after tile, so the work of a dab stays in
/// the few tiles it covers. Each covered texel keeps its triangle and two
/// barycentric weights; its point and normal follow from them. Texels a
/// pixel or so outside a chart are covered too, with the nearest point of
/// the chart's edge, so filtering across a seam reads true surface values.
/// Every other texel copies the nearest covered texel, which keeps mip
/// levels free of seams.
final class PaintAtlas: @unchecked Sendable {
    static let tile = 64, block = 8
    static let tileTexels = tile * tile
    static let blocksPerTile = (tile / block) * (tile / block)

    let width, height, tilesX, tilesY, tileCount: Int
    let surface: PaintSurface
    /// Per texel, tile order: triangle number, or -1 when uncovered.
    let triangle: UnsafeMutableBufferPointer<Int32>
    /// Per texel: weights of the triangle's second and third corner, out of 65535.
    let weights: UnsafeMutableBufferPointer<SIMD2<UInt16>>
    /// Per texel: the covered texel it copies, itself when covered, -1 when the image has none.
    let source: UnsafeMutableBufferPointer<Int32>
    let tileBoxes: [PaintBox]
    let blockBoxes: [PaintBox]
    /// For each tile, the other tiles whose near uncovered texels copy from it.
    let dependents: [[Int32]]
    /// Uncovered texels farther than `margin` from every chart, one bit each
    /// in tile order. They are filled only when the maps are written, so a
    /// dab never has to touch the wide empty parts of the image.
    let far: [UInt64]
    /// Tiles holding at least one far texel.
    let farTiles: [Int32]
    static let margin = 16
    /// Tiles holding at least one covered texel.
    let coveredTiles: [Int32]
    let coveredTexels: Int
    /// Per triangle: object-space change per UV unit along u and along v.
    let alongU, alongV: [V3]
    /// Per triangle: metres one texel spans, on average.
    let texelMeters: [Float]
    /// A typical texel size over the whole surface, for converting metres to texels.
    let medianTexelMeters: Float

    deinit {
        triangle.deallocate()
        weights.deallocate()
        source.deallocate()
    }

    @inline(__always) func index(_ x: Int, _ y: Int) -> Int { Self.index(x, y, tilesX) }

    @inline(__always) static func index(_ x: Int, _ y: Int, _ tilesX: Int) -> Int {
        ((y >> 6) * tilesX + (x >> 6)) << 12 | (y & 63) << 6 | (x & 63)
    }

    @inline(__always) func coordinates(_ i: Int) -> (x: Int, y: Int) {
        let t = i >> 12, local = i & 4095
        return ((t % tilesX) << 6 | (local & 63), (t / tilesX) << 6 | (local >> 6))
    }

    /// Point, outward normal, UV and triangle of a covered texel.
    @inline(__always) func texel(_ i: Int) -> (position: V3, normal: V3, uv: V2, triangle: Int) {
        Self.texel(surface, Int(triangle[i]), weights[i])
    }

    @inline(__always) static func texel(_ surface: PaintSurface, _ t: Int, _ w: SIMD2<UInt16>) -> (position: V3, normal: V3, uv: V2, triangle: Int) {
        let s = Float(w.x) / 65535, r = Float(w.y) / 65535, q = 1 - s - r
        let corners = surface.triangles[t]
        let a = Int(corners.x), b = Int(corners.y), c = Int(corners.z)
        let p = surface.positions[a] * q + surface.positions[b] * s + surface.positions[c] * r
        let n = surface.normals[a] * q + surface.normals[b] * s + surface.normals[c] * r
        let uv = surface.uvs[a] * q + surface.uvs[b] * s + surface.uvs[c] * r
        let l = length(n)
        return (p, l > 1e-12 ? n / l : V3(0, 1, 0), uv, t)
    }

    init(surface: PaintSurface, width: Int, height: Int, threads: Int) {
        self.surface = surface
        self.width = width
        self.height = height
        tilesX = (width + Self.tile - 1) / Self.tile
        tilesY = (height + Self.tile - 1) / Self.tile
        tileCount = tilesX * tilesY
        let count = tileCount * Self.tileTexels
        triangle = .allocate(capacity: count)
        triangle.initialize(repeating: -1)
        weights = .allocate(capacity: count)
        weights.initialize(repeating: .zero)
        source = .allocate(capacity: count)
        source.initialize(repeating: -1)

        // Per triangle measures, and which tiles each triangle's texels can reach.
        let size = V2(Float(width), Float(height))
        var alongU: [V3] = [], alongV: [V3] = [], meters: [Float] = []
        var bins = [[Int32]](repeating: [], count: tileCount)
        alongU.reserveCapacity(surface.triangles.count)
        for (t, corners) in surface.triangles.enumerated() {
            let a = surface.positions[Int(corners.x)], b = surface.positions[Int(corners.y)], c = surface.positions[Int(corners.z)]
            let ua = surface.uvs[Int(corners.x)], ub = surface.uvs[Int(corners.y)], uc = surface.uvs[Int(corners.z)]
            let e1 = b - a, e2 = c - a, d1 = ub - ua, d2 = uc - ua
            let det = d1.x * d2.y - d1.y * d2.x
            if abs(det) > 1e-14 {
                alongU.append((e1 * d2.y - e2 * d1.y) / det)
                alongV.append((e2 * d1.x - e1 * d2.x) / det)
            } else {
                alongU.append(.zero)
                alongV.append(.zero)
            }
            let area3 = length(cross(e1, e2)) * 0.5, areaTexels = abs(det) * 0.5 * size.x * size.y
            meters.append(areaTexels > 1e-12 ? (area3 / areaTexels).squareRoot() : 0)
            guard areaTexels > 1e-12 else { continue }
            let p = ua * size - 0.5, q = ub * size - 0.5, r = uc * size - 0.5
            let x0 = max(0, Int((min(p.x, q.x, r.x) - 1.5).rounded(.up))), x1 = min(width - 1, Int((max(p.x, q.x, r.x) + 1.5).rounded(.down)))
            let y0 = max(0, Int((min(p.y, q.y, r.y) - 1.5).rounded(.up))), y1 = min(height - 1, Int((max(p.y, q.y, r.y) + 1.5).rounded(.down)))
            guard x0 <= x1, y0 <= y1 else { continue }
            for ty in (y0 >> 6)...(y1 >> 6) {
                for tx in (x0 >> 6)...(x1 >> 6) { bins[ty * tilesX + tx].append(Int32(t)) }
            }
        }
        self.alongU = alongU
        self.alongV = alongV
        texelMeters = meters
        let sorted = meters.filter { $0 > 0 }.sorted()
        medianTexelMeters = sorted.isEmpty ? 1 : sorted[sorted.count / 2]

        // Rasterize each tile from its own triangles in ascending order. A
        // texel inside a triangle takes the first such triangle; a texel only
        // near one takes the nearest, so tiles do not depend on each other.
        let tilesX = tilesX, tileBins = bins, tileCount = tileCount
        nonisolated(unsafe) let triangle = triangle, weights = weights
        var boxes = [PaintBox](repeating: PaintBox(), count: tileCount * Self.blocksPerTile)
        boxes.withUnsafeMutableBufferPointer { blockBoxes in
            nonisolated(unsafe) let blockBoxes = blockBoxes
            TextureWork.rows(tileCount, threads: threads) { tileIndex in
                let bin = tileBins[tileIndex]
                guard !bin.isEmpty else { return }
                let ox = (tileIndex % tilesX) << 6, oy = (tileIndex / tilesX) << 6
                let base = tileIndex << 12
                var gap = [Float](repeating: .infinity, count: Self.tileTexels)
                for t32 in bin {
                    let t = Int(t32), corners = surface.triangles[t]
                    let p = surface.uvs[Int(corners.x)] * size - 0.5, q = surface.uvs[Int(corners.y)] * size - 0.5
                    let r = surface.uvs[Int(corners.z)] * size - 0.5
                    let u = q - p, v = r - p, area = u.x * v.y - u.y * v.x
                    let x0 = max(ox, Int((min(p.x, q.x, r.x) - 1.5).rounded(.up))), x1 = min(min(width, ox + 64) - 1, Int((max(p.x, q.x, r.x) + 1.5).rounded(.down)))
                    let y0 = max(oy, Int((min(p.y, q.y, r.y) - 1.5).rounded(.up))), y1 = min(min(height, oy + 64) - 1, Int((max(p.y, q.y, r.y) + 1.5).rounded(.down)))
                    guard x0 <= x1, y0 <= y1 else { continue }
                    let P = V3(p.x, p.y, 0), Q = V3(q.x, q.y, 0), R = V3(r.x, r.y, 0)
                    for y in y0...y1 {
                        for x in x0...x1 {
                            let local = (y - oy) << 6 | (x - ox)
                            let d = V2(Float(x), Float(y)) - p
                            let s = (d.x * v.y - d.y * v.x) / area, w = (u.x * d.y - u.y * d.x) / area
                            var bary: V2, distance: Float
                            if s >= -1e-5, w >= -1e-5, s + w <= 1.00001 {
                                bary = V2(max(0, s), max(0, w))
                                distance = 0
                            } else {
                                let nearest = TriangleGrid.closest(V3(Float(x), Float(y), 0), P, Q, R)
                                guard nearest.distance <= 1.5 else { continue }
                                bary = V2(nearest.weights.y, nearest.weights.z)
                                distance = nearest.distance
                            }
                            guard distance < gap[local] else { continue }
                            gap[local] = distance
                            let sum = bary.x + bary.y
                            if sum > 1 { bary /= sum }
                            triangle[base + local] = t32
                            weights[base + local] = SIMD2(UInt16((bary.x * 65535).rounded()), UInt16((bary.y * 65535).rounded()))
                        }
                    }
                }
            }
            // Boxes of each 8 × 8 block of covered texels.
            TextureWork.rows(tileCount, threads: threads) { tileIndex in
                let base = tileIndex << 12
                for local in 0..<Self.tileTexels where triangle[base + local] >= 0 {
                    let blockIndex = tileIndex * Self.blocksPerTile + (local >> 9) * 8 + ((local & 63) >> 3)
                    blockBoxes[blockIndex].include(Self.texel(surface, Int(triangle[base + local]), weights[base + local]).position)
                }
            }
        }
        blockBoxes = boxes
        var tileBoxes = [PaintBox](repeating: PaintBox(), count: tileCount)
        var covered: [Int32] = []
        for t in 0..<tileCount {
            for b in 0..<Self.blocksPerTile where !boxes[t * Self.blocksPerTile + b].isEmpty {
                tileBoxes[t].include(boxes[t * Self.blocksPerTile + b].low)
                tileBoxes[t].include(boxes[t * Self.blocksPerTile + b].high)
            }
            if !tileBoxes[t].isEmpty { covered.append(Int32(t)) }
        }
        self.tileBoxes = tileBoxes
        coveredTiles = covered

        // Nearest covered texel for the rest, by a breadth-first sweep from
        // every chart edge in scanline order, so ties settle the same way.
        let source = source
        func index(_ x: Int, _ y: Int) -> Int { Self.index(x, y, tilesX) }
        var queue = [Int32](), steps = [UInt8](), coveredCount = 0
        queue.reserveCapacity(width * height / 4)
        steps.reserveCapacity(width * height / 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = index(x, y)
                guard triangle[i] >= 0 else { continue }
                coveredCount += 1
                source[i] = Int32(i)
                let edge = (x > 0 && triangle[index(x - 1, y)] < 0) || (x + 1 < width && triangle[index(x + 1, y)] < 0)
                    || (y > 0 && triangle[index(x, y - 1)] < 0) || (y + 1 < height && triangle[index(x, y + 1)] < 0)
                if edge {
                    queue.append(Int32(y * width + x))
                    steps.append(0)
                }
            }
        }
        coveredTexels = coveredCount
        var head = 0
        var dependents = [Set<Int32>](repeating: [], count: tileCount)
        var far = [UInt64](repeating: 0, count: tileCount * 64), farTiles = Set<Int32>()
        while head < queue.count {
            let packed = Int(queue[head]), x = packed % width, y = packed / width, step = steps[head] &+ (steps[head] < 255 ? 1 : 0)
            head += 1
            let from = source[index(x, y)]
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < width && ny < height {
                let j = index(nx, ny)
                guard source[j] < 0 else { continue }
                source[j] = from
                queue.append(Int32(ny * width + nx))
                steps.append(step)
                let owner = Int32(from) >> 12, tile = Int32(j >> 12)
                if Int(step) > Self.margin {
                    far[j >> 6] |= 1 << UInt64(j & 63)
                    farTiles.insert(tile)
                } else if owner != tile { dependents[Int(owner)].insert(tile) }
            }
        }
        self.dependents = dependents.map { $0.sorted() }
        self.far = far
        self.farTiles = farTiles.sorted()
    }

    /// Whether an uncovered texel lies farther than `margin` from every chart.
    @inline(__always) func isFar(_ i: Int) -> Bool { far[i >> 6] & (1 << UInt64(i & 63)) != 0 }

    /// Tiles and the blocks within them that a sphere reaches, in ascending order.
    func reach(_ center: V3, _ radius: Float) -> [(tile: Int, blocks: UInt64)] {
        var result: [(Int, UInt64)] = []
        for t32 in coveredTiles {
            let t = Int(t32)
            guard tileBoxes[t].reaches(center, radius) else { continue }
            var mask: UInt64 = 0
            for b in 0..<Self.blocksPerTile where blockBoxes[t * Self.blocksPerTile + b].reaches(center, radius) { mask |= 1 << UInt64(b) }
            if mask != 0 { result.append((t, mask)) }
        }
        return result
    }

    /// A tile's pixel rectangle in the image: x, y, width, height.
    func rectangle(_ tile: Int) -> (x: Int, y: Int, width: Int, height: Int) {
        let x = (tile % tilesX) << 6, y = (tile / tilesX) << 6
        return (x, y, min(64, width - x), min(64, height - y))
    }

    /// The tile and its eight neighbors that exist.
    func ring(_ tile: Int) -> [Int] {
        let tx = tile % tilesX, ty = tile / tilesX
        var result: [Int] = []
        for y in max(0, ty - 1)...min(tilesY - 1, ty + 1) {
            for x in max(0, tx - 1)...min(tilesX - 1, tx + 1) { result.append(y * tilesX + x) }
        }
        return result
    }

    /// Object-space travel turned into a UV offset on a triangle's plane.
    @inline(__always) func uvOffset(_ travel: V3, triangle t: Int) -> V2 {
        let u = alongU[t], v = alongV[t]
        let uu = dot(u, u), uv = dot(u, v), vv = dot(v, v), det = uu * vv - uv * uv
        guard abs(det) > 1e-20 else { return .zero }
        let a = dot(travel, u), b = dot(travel, v)
        return V2((a * vv - b * uv) / det, (b * uu - a * uv) / det)
    }

    /// The texel holding a UV place, clamped to the image.
    @inline(__always) func texelIndex(_ uv: V2) -> Int {
        let x = min(width - 1, max(0, Int((uv.x * Float(width)).rounded(.down))))
        let y = min(height - 1, max(0, Int((uv.y * Float(height)).rounded(.down))))
        return index(x, y)
    }
}
