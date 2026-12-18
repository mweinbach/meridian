import Foundation

/// The quad skin of a sampled field before it becomes a `PolyMesh`. Each
/// vertex belongs to one lattice cell the surface crosses and each quad to one
/// lattice edge it crosses, so the skin is the boundary of the inside points
/// with its corners moved onto the surface.
struct VoxelSkin: Sendable {
    var positions: [V3] = []
    /// Where each vertex was first fitted, and the middle of its cell: places a vertex may fall back to.
    var fitted: [V3] = []
    var centres: [V3] = []
    /// Vertices fitted to a crease or corner, which smoothing leaves in place.
    var feature: [Bool] = []
    /// With `sharpAngle`: the plane of each vertex on one face, and the
    /// direction of each vertex on a feature line; zero otherwise.
    var planes: [V3] = [], lines: [V3] = []
    var cells: [SIMD3<Int32>] = []
    var quads: [SIMD4<Int32>] = []
    /// Lattice axis each quad crosses, 0...2, plus 3 when the outside lies toward the lower end.
    var axes: [UInt8] = []
    /// Mirror image of every vertex under symmetry, or empty.
    var mirror: [Int32] = []
}

/// Rebuilds a triangle soup as a voxel skin.
struct VoxelRemesher: Sendable {
    let soup: VoxelSoup
    let options: VoxelRemeshOptions
    let tree: SurfaceTree
    /// Winding number of the skins around volumes, or of every piece without a shell.
    let winding: SurfaceWinding?
    /// The skins and the open sheets apart, when there is a shell and both kinds.
    let skins: SurfaceTree?, sheets: SurfaceTree?
    /// When set, inside is where the signed winding number of the pieces as
    /// they are wound exceeds this, which joins (0.5), cuts (0.5, with the
    /// cutter wound inward) or crosses (1.5) closed skins. Nil takes any winding as inside.
    let level: Float?

    init(_ soup: VoxelSoup, _ options: VoxelRemeshOptions, level: Float? = nil) throws {
        guard !soup.triangles.isEmpty else { throw ModelingError("There is no surface to remesh") }
        var soup = soup
        if !soup.rims.isEmpty { soup.classify(gap: Self.gap(soup, options), threads: options.threads) }
        self.soup = soup
        self.options = options
        self.level = level
        tree = SurfaceTree(positions: soup.positions, triangles: soup.triangles)
        let sheeted = options.shell == 0 ? 0 : soup.sheet.reduce(0) { $0 + ($1 ? 1 : 0) }
        if sheeted == 0 {
            (winding, skins, sheets) = (SurfaceWinding(tree), nil, nil)
        } else if sheeted == soup.triangles.count {
            (winding, skins, sheets) = (nil, nil, tree)
        } else {
            let skin = SurfaceTree(positions: soup.positions, triangles: soup.triangles.indices.filter { !soup.sheet[$0] }.map { soup.triangles[$0] })
            winding = SurfaceWinding(skin)
            skins = skin
            sheets = SurfaceTree(positions: soup.positions, triangles: soup.triangles.indices.filter { soup.sheet[$0] }.map { soup.triangles[$0] })
        }
    }

    /// Open sides this close together are joined: about one voxel, known
    /// before any trial. A face target uses the size its first guess takes.
    static func gap(_ soup: VoxelSoup, _ options: VoxelRemeshOptions) -> Float {
        if let size = options.size { return size }
        var low = soup.positions[0], high = low
        for p in soup.positions {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        if let a = options.symmetryAxis { (low[a], high[a]) = (-max(abs(low[a]), abs(high[a])), max(abs(low[a]), abs(high[a]))) }
        let longest = max(high.x - low.x, high.y - low.y, high.z - low.z, 1e-6)
        if let resolution = options.resolution { return longest / Float(resolution) }
        guard let faces = options.faces else { return longest / Float(VoxelRemeshOptions.defaultResolution) }
        var area = 0.0
        for t in soup.triangles {
            let a = soup.positions[Int(t.x)], b = soup.positions[Int(t.y)], c = soup.positions[Int(t.z)]
            area += Double(length(cross(b - a, c - a))) * 0.5
        }
        return max(Float((1.5 * area / Double(faces)).squareRoot()), longest / Float(VoxelRemeshOptions.maximumResolution - 8))
    }

    var bounds: (low: V3, high: V3) {
        var low = soup.positions[0], high = low
        for p in soup.positions {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        return (low, high)
    }

    var longestSide: Float {
        var (low, high) = bounds
        if let a = options.symmetryAxis { (low[a], high[a]) = (-max(abs(low[a]), abs(high[a])), max(abs(low[a]), abs(high[a]))) }
        return max(high.x - low.x, high.y - low.y, high.z - low.z, 1e-6)
    }

    /// The voxel size the options ask for. A face target is met by a trial at about 40000 faces, scaled.
    func size() throws -> Float {
        if let size = options.size { return size }
        if let resolution = options.resolution { return longestSide / Float(resolution) }
        guard let faces = options.faces else { return longestSide / Float(VoxelRemeshOptions.defaultResolution) }
        var area = 0.0
        for t in soup.triangles {
            let a = soup.positions[Int(t.x)], b = soup.positions[Int(t.y)], c = soup.positions[Int(t.z)]
            area += Double(length(cross(b - a, c - a))) * 0.5
        }
        // About 1.5 lattice edges cross each square voxel of a surface.
        let guess = Float((1.5 * area / Double(faces)).squareRoot())
        let trial = max(guess, guess * Float((Double(faces) / 40_000).squareRoot()), longestSide / 1024)
        let counted = try field(cell: trial, repair: false).crossings()
        guard counted > 0 else { return guess }
        return max(trial * Float((Double(counted) / Double(faces)).squareRoot()), longestSide / Float(VoxelRemeshOptions.maximumResolution - 8))
    }

    var shellThickness: (Float) -> Float {
        { cell in
            guard let shell = options.shell else { return 1.5 * cell }
            return shell == 0 ? 0 : max(shell, 1.5 * cell)
        }
    }

    /// Sample the field at one voxel size, made manifold unless only counting.
    func field(cell: Float, repair: Bool) throws -> VoxelRemeshField {
        let shell = shellThickness(cell), reach = 1.25 * cell + shell * 0.5
        let (low, high) = bounds
        let lattice = try VoxelLattice(low: low, high: high, cell: cell, margin: reach + 2 * cell, symmetry: options.symmetryAxis)
        let sampler = VoxelSampler(tree: tree, winding: winding, skins: skins, sheets: sheets, lattice: lattice, shellHalf: shell * 0.5,
                                   reach: reach, threads: options.threads, level: level)
        var table = [Int32](repeating: VoxelField.outside, count: lattice.blockCount)
        let near = sampler.nearBlocks()
        for b in near { table[b] = 0 }
        var blocks = near + sampler.classify(&table)
        blocks.sort()
        for (i, b) in blocks.enumerated() { table[b] = Int32(i) }
        let values = sampler.sample(blocks)
        var field = VoxelField(lattice: lattice, table: table, near: blocks.map(Int32.init), inside: values.inside,
                               distance: values.distance, reach: reach, shelled: values.shelled)
        var result = VoxelRemeshField(field: field, shell: shell, threads: options.threads)
        if repair {
            result.repair()
            field = result.field
        }
        return result
    }

    func plan() throws -> VoxelRemeshPlan {
        let cell = try size()
        // Count at a voxel size that keeps the trial near 40000 faces, then scale by area.
        let coarse = try field(cell: cell, repair: false)
        var trial = cell, counted = 0
        let lattice = coarse.field.lattice
        if coarse.field.near.count <= 2048 { counted = coarse.crossings() }
        else {
            trial = cell * Float((Double(coarse.field.near.count) / 2048).squareRoot())
            counted = try field(cell: trial, repair: false).crossings()
        }
        let faces = Int((Double(counted) * Double(trial / cell) * Double(trial / cell)).rounded())
        let vertices = faces + 2
        // Positions, corners, UVs, twins, half-edge maps and edges of a quad mesh, and its render mesh.
        let polygonBytes = vertices * 24 + faces * 16 + 4 * faces * 40 + 2 * faces * 13
        return VoxelRemeshPlan(size: cell, cells: [lattice.points.x, lattice.points.y, lattice.points.z].map { Int($0) - 1 },
                               faces: faces, vertices: vertices, polygonBytes: polygonBytes,
                               meshBytes: vertices * MemoryLayout<Vertex>.stride + 2 * faces * 12)
    }

    func run() throws -> VoxelRemeshResult {
        let cell = try size()
        let made = try field(cell: cell, repair: true)
        var skin = made.extract(sharp: options.sharpAngle, tree: tree)
        guard !skin.quads.isEmpty else {
            throw ModelingError("Nothing is inside the surface at this voxel size: use smaller voxels, or a shell for open sheets")
        }
        guard skin.quads.count * 2 <= PolyMesh.maximumTriangles else {
            throw ModelingError("The remesh would have \(skin.quads.count) quads; the most is \(PolyMesh.maximumTriangles / 2). Use larger voxels")
        }
        let finish = VoxelFinish(tree: tree, cell: cell, axis: options.symmetryAxis, lattice: made.field.lattice,
                                 threads: options.threads, flipped: level == nil && soup.isInsideOut)
        finish.symmetrize(&skin.positions, skin)
        skin.fitted = skin.positions
        if options.smooth > 0 {
            let neighbours = VoxelNeighbours(skin)
            for _ in 0..<options.smooth { finish.smooth(&skin, neighbours) }
        }
        if options.project > 0 { finish.project(&skin, amount: options.project) }
        var merged = 0, held = 0
        if let sharpAngle = options.sharpAngle {
            let moved = finish.unfoldFeatures(&skin)
            held = moved.reduce(0) { $0 + ($1 ? 1 : 0) }
            _ = finish.evenFeatures(&skin, held: moved, sharpAngle: sharpAngle)
        } else {
            held = finish.unfold(&skin)
        }
        if options.adaptivity > 0 { merged = VoxelAdaptive(finish: finish).merge(&skin, adaptivity: options.adaptivity) }
        let mesh = try finish.polygons(skin, sharpAngle: options.sharpAngle)
        let lattice = made.field.lattice
        return VoxelRemeshResult(mesh: mesh, size: cell, cells: [lattice.points.x, lattice.points.y, lattice.points.z].map { Int($0) - 1 },
                                 shell: made.field.shelled > 0 ? made.shell : nil, filledPoints: made.filled, heldVertices: held,
                                 mergedFaces: merged, joinedPieces: soup.joinedPieces)
    }
}

extension VoxelSoup {
    /// The soup encloses negative volume: its skins face inward as a whole.
    var isInsideOut: Bool {
        var sum = 0.0
        let o = positions.first ?? .zero
        for t in triangles {
            let a = D3(positions[Int(t.x)] - o), b = D3(positions[Int(t.y)] - o), c = D3(positions[Int(t.z)] - o)
            sum += a.x * (b.y * c.z - b.z * c.y) + a.y * (b.z * c.x - b.x * c.z) + a.z * (b.x * c.y - b.y * c.x)
        }
        return sum < 0
    }
}

/// A sampled field with what was done to make its boundary manifold.
struct VoxelRemeshField: Sendable {
    var field: VoxelField
    let shell: Float
    let threads: Int
    /// Points turned inside by `repair`.
    var filled = 0

    init(field: VoxelField, shell: Float, threads: Int) {
        self.field = field
        self.shell = shell
        self.threads = threads
    }

    /// Offsets of a cell's eight corners among 9 × 9 × 9 gathered points.
    static let offsets = [0, 1, 9, 10, 81, 82, 90, 91]

    /// Blocks within one block of a near block, ascending: every cell the surface can cross is owned by one.
    func cellBlocks() -> [Int] {
        let lattice = field.lattice
        var marks = [Bool](repeating: false, count: lattice.blockCount)
        for b in field.near {
            let at = lattice.block(Int(b))
            for dz in Int32(-1)...1 { for dy in Int32(-1)...1 { for dx in Int32(-1)...1 {
                let n = at &+ SIMD3(dx, dy, dz)
                if lattice.contains(n) { marks[lattice.blockIndex(n)] = true }
            } } }
        }
        return marks.indices.filter { marks[$0] }
    }

    /// Inside flags and distances of a block's 9 × 9 × 9 points, the eighth row borrowed from its neighbours.
    func gather(_ block: Int, inside: inout [Bool], distance: inout [Float]) {
        let base = field.lattice.block(block) &* VoxelLattice.side
        var k = 0
        for z in Int32(0)...8 { for y in Int32(0)...8 { for x in Int32(0)...8 {
            let p = base &+ SIMD3(x, y, z)
            inside[k] = field.isInside(p)
            distance[k] = field.magnitude(p)
            k += 1
        } } }
    }

    /// Lattice edges the boundary crosses: the quad count before repair.
    func crossings() -> Int {
        let blocks = cellBlocks(), jobs = (blocks.count + 15) / 16
        return formParallelMap(jobs, threads: threads) { job -> Int in
            var inside = [Bool](repeating: false, count: 729), distance = [Float](repeating: 0, count: 729), count = 0
            for i in job * 16..<min(blocks.count, (job + 1) * 16) {
                gather(blocks[i], inside: &inside, distance: &distance)
                for z in 0..<8 { for y in 0..<8 { for x in 0..<8 {
                    let k = x + 9 * (y + 9 * z)
                    if inside[k] != inside[k + 1] { count += 1 }
                    if inside[k] != inside[k + 9] { count += 1 }
                    if inside[k] != inside[k + 81] { count += 1 }
                } } }
            }
            return count
        }.reduce(0, +)
    }

    /// Turn outside points inside until no face of four points holds only a
    /// diagonal pair and no cube of eight holds only an opposite pair, of
    /// either kind. Such a lattice is well composed: the boundary of its
    /// inside points is a 2-manifold, so every skin vertex has one fan. Each
    /// fix takes the candidate point nearest the surface, so the skin moves
    /// as little as possible; points are only ever added, so it ends.
    mutating func repair() {
        let lattice = field.lattice, n = lattice.points
        var dirty = cellBlocks()
        var rounds = 0
        while !dirty.isEmpty && rounds < 10_000 {
            rounds += 1
            let blocks = dirty, snapshot = self
            let found = formParallelMap((blocks.count + 15) / 16, threads: threads) { job -> [Int] in
                var inside = [Bool](repeating: false, count: 729), distance = [Float](repeating: 0, count: 729), out: [Int] = []
                for i in job * 16..<min(blocks.count, (job + 1) * 16) {
                    let base = lattice.block(blocks[i]) &* VoxelLattice.side
                    snapshot.gather(blocks[i], inside: &inside, distance: &distance)
                    for z in 0..<8 { for y in 0..<8 { for x in 0..<8 {
                        let k = x + 9 * (y + 9 * z)
                        @inline(__always) func corner(_ c: Int) -> Int { k + VoxelRemeshField.offsets[c] }
                        func global(_ c: Int) -> Int {
                            let p = base &+ SIMD3(Int32(x + (c & 1)), Int32(y + (c >> 1 & 1)), Int32(z + (c >> 2)))
                            return Int(p.x) + Int(n.x) * (Int(p.y) + Int(n.y) * Int(p.z))
                        }
                        /// The candidate corner nearest the surface; ties go to the lower point.
                        func nearest(_ options: [Int]) -> Int {
                            var best = options[0]
                            for c in options.dropFirst() {
                                let a = distance[corner(c)], b = distance[corner(best)]
                                if a < b || (a == b && global(c) < global(best)) { best = c }
                            }
                            return global(best)
                        }
                        var mask = 0
                        for c in 0..<8 where inside[corner(c)] { mask |= 1 << c }
                        guard mask != 0 && mask != 255 else { continue }
                        for face in [[0, 2, 6, 4], [0, 1, 5, 4], [0, 1, 3, 2]] {
                            let s = face.map { mask >> $0 & 1 }
                            guard s[0] == s[2], s[1] == s[3], s[0] != s[1] else { continue }
                            out.append(nearest(s[0] == 0 ? [face[0], face[2]] : [face[1], face[3]]))
                        }
                        let count = mask.nonzeroBitCount
                        for c in 0..<4 {
                            let pair = 1 << c | 1 << (7 - c)
                            if count == 2 && mask == pair { out.append(nearest((0..<8).filter { mask >> $0 & 1 == 0 })) }
                            if count == 6 && mask == 255 ^ pair { out.append(nearest([c, 7 - c])) }
                        }
                    } } }
                }
                return out
            }
            var points = found.flatMap { $0 }
            if let a = lattice.symmetry {
                points += points.map { p in
                    var c = [p % Int(n.x), p / Int(n.x) % Int(n.y), p / (Int(n.x) * Int(n.y))]
                    c[a] = Int(n[a]) - 1 - c[a]
                    return c[0] + Int(n.x) * (c[1] + Int(n.y) * c[2])
                }
            }
            points.sort()
            var touched: [Int] = []
            var last = -1
            for p in points where p != last {
                last = p
                let at = SIMD3(Int32(p % Int(n.x)), Int32(p / Int(n.x) % Int(n.y)), Int32(p / (Int(n.x) * Int(n.y))))
                let block = lattice.blockIndex(at &>> 3)
                let t = field.materialize(block), slot = t * VoxelLattice.volume + VoxelLattice.local(at)
                if field.inside[slot] == 0 {
                    field.inside[slot] = 1
                    field.distance[slot] = 0
                    filled += 1
                }
                // A point changes the cells it is a corner of; a newly sampled block widens the cells to scan.
                for dz in Int32(-1)...1 { for dy in Int32(-1)...1 { for dx in Int32(-1)...1 {
                    let b = (at &>> 3) &+ SIMD3(dx, dy, dz)
                    if lattice.contains(b) { touched.append(lattice.blockIndex(b)) }
                } } }
            }
            touched.sort()
            dirty = []
            for b in touched where dirty.last != b { dirty.append(b) }
        }
    }

    /// Fit one vertex in every cell the boundary crosses and one quad across
    /// every crossed lattice edge.
    func extract(sharp: Float?, tree: SurfaceTree) -> VoxelSkin {
        let lattice = field.lattice, blocks = cellBlocks(), h = lattice.cell
        var cellTable = [Int32](repeating: -1, count: lattice.blockCount)
        for (i, b) in blocks.enumerated() { cellTable[b] = Int32(i) }
        let corners = (0..<8).map { (c: Int) -> V3 in
            let x = Float(c & 1), y = Float(c >> 1 & 1), z = Float(c >> 2)
            return V3(x, y, z)
        }
        let cubeEdges = FormCube.edgeCorners
        let limit = sharp.map { cosf($0) }
        struct Made: Sendable {
            var cells: [UInt16] = []
            var positions: [V3] = [], centres: [V3] = []
            var feature: [Bool] = []
            var fits: [VoxelFeatureFit] = []
        }
        let portion = 16, jobs = (blocks.count + portion - 1) / portion
        let made = formParallelMap(jobs, threads: threads) { job -> [Made] in
            var inside = [Bool](repeating: false, count: 729), distance = [Float](repeating: 0, count: 729)
            var normals = [V3](repeating: .zero, count: 12), points = [V3](repeating: .zero, count: 12)
            var out: [Made] = []
            for i in job * portion..<min(blocks.count, (job + 1) * portion) {
                gather(blocks[i], inside: &inside, distance: &distance)
                let base = lattice.block(blocks[i]) &* VoxelLattice.side
                var block = Made()
                for z in Int32(0)..<8 { for y in Int32(0)..<8 { for x in Int32(0)..<8 {
                    let k = Int(x + 9 * (y + 9 * z))
                    @inline(__always) func slot(_ c: Int) -> Int { k + VoxelRemeshField.offsets[c] }
                    var mask = 0
                    for c in 0..<8 where inside[slot(c)] { mask |= 1 << c }
                    guard mask != 0 && mask != 255 else { continue }
                    let low = lattice.world(base &+ SIMD3(x, y, z)), high = low + V3(repeating: h)
                    var sum = V3.zero, count: Float = 0, found = 0
                    for (a, b) in cubeEdges where (mask >> a & 1) != (mask >> b & 1) {
                        let fa = inside[slot(a)] ? -distance[slot(a)] : distance[slot(a)]
                        let fb = inside[slot(b)] ? -distance[slot(b)] : distance[slot(b)]
                        let t = fa == fb ? 0.5 : min(1, max(0, fa / (fa - fb)))
                        let pa = low + corners[a] * h, pb = low + corners[b] * h
                        var point = pa + (pb - pa) * t
                        sum += point
                        count += 1
                        guard limit != nil else { continue }
                        // The outward direction along this edge orients the face's normal.
                        let outward = (pb - pa) * (inside[slot(a)] ? 1 : -1)
                        var normal = normalized(outward)
                        // Where the edge meets the input, or from a point turned inside by repair, the nearest point.
                        if let hit = tree.raycast(from: pa, direction: pb - pa, within: h) {
                            (point, normal) = (hit.position, hit.normal)
                        } else if let hit = tree.closest(to: point, within: 2 * h) {
                            (point, normal) = (hit.position, hit.normal)
                        }
                        if dot(normal, outward) < 0 { normal = -normal }
                        if normal == .zero { normal = normalized(outward) }
                        points[found] = point
                        normals[found] = normal
                        found += 1
                    }
                    if let limit {
                        block.cells.append(UInt16(x | y << 3 | z << 6))
                        block.centres.append(low + V3(repeating: 0.5 * h))
                        block.fits.append(VoxelFeatureFit.fit(points, normals, found, low: low, cell: h, limit: limit))
                        continue
                    }
                    let margin = 0.05 * h
                    let position = pointwiseMin(pointwiseMax(sum / count, low + V3(repeating: margin)), high - V3(repeating: margin))
                    block.cells.append(UInt16(x | y << 3 | z << 6))
                    block.positions.append(position)
                    block.centres.append(low + V3(repeating: 0.5 * h))
                    block.feature.append(false)
                } } }
                out.append(block)
            }
            return out
        }.flatMap { $0 }
        var skin = VoxelSkin(), fits: [VoxelFeatureFit] = []
        var cellVertex = [Int32](repeating: -1, count: blocks.count * VoxelLattice.volume)
        for (i, block) in made.enumerated() {
            let base = lattice.block(blocks[i]) &* VoxelLattice.side, first = skin.cells.count
            for (k, c) in block.cells.enumerated() {
                cellVertex[i * VoxelLattice.volume + Int(c)] = Int32(first + k)
                skin.cells.append(base &+ SIMD3(Int32(c & 7), Int32(c >> 3 & 7), Int32(c >> 6)))
            }
            skin.positions += block.positions
            skin.centres += block.centres
            skin.feature += block.feature
            fits += block.fits
        }
        if limit != nil {
            VoxelFeatureFit.settle(&fits, centres: skin.centres, origin: lattice.origin, cell: h)
            skin.positions = fits.map(\.position)
            skin.feature = fits.map { $0.kind != .face }
            skin.planes = fits.map(\.plane)
            skin.lines = fits.map(\.line)
        }
        let cellTableCopy = cellTable, cellVertexCopy = cellVertex
        @Sendable func vertex(_ c: SIMD3<Int32>) -> Int32 {
            let cellTable = cellTableCopy, cellVertex = cellVertexCopy
            let b = c &>> 3
            guard lattice.contains(b) else { return -1 }
            let t = cellTable[lattice.blockIndex(b)]
            return t < 0 ? -1 : cellVertex[Int(t) * VoxelLattice.volume + VoxelLattice.local(c)]
        }
        let quads = formParallelMap(jobs, threads: threads) { job -> ([SIMD4<Int32>], [UInt8]) in
            var inside = [Bool](repeating: false, count: 729), distance = [Float](repeating: 0, count: 729)
            var quads: [SIMD4<Int32>] = [], axes: [UInt8] = []
            for i in job * portion..<min(blocks.count, (job + 1) * portion) {
                gather(blocks[i], inside: &inside, distance: &distance)
                let base = lattice.block(blocks[i]) &* VoxelLattice.side
                for z in Int32(0)..<8 { for y in Int32(0)..<8 { for x in Int32(0)..<8 {
                    let k = Int(x + 9 * (y + 9 * z)), p = base &+ SIMD3(x, y, z)
                    for a in 0..<3 {
                        let step = [1, 9, 81][a]
                        guard inside[k] != inside[k + step] else { continue }
                        var eb = SIMD3<Int32>.zero, ec = SIMD3<Int32>.zero
                        eb[(a + 1) % 3] = 1
                        ec[(a + 2) % 3] = 1
                        var ring = SIMD4(vertex(p &- eb &- ec), vertex(p &- ec), vertex(p), vertex(p &- eb))
                        if !inside[k] { ring = SIMD4(ring.w, ring.z, ring.y, ring.x) }
                        quads.append(ring)
                        axes.append(UInt8(a + (inside[k] ? 0 : 3)))
                    }
                } } }
            }
            return (quads, axes)
        }
        for (q, a) in quads {
            skin.quads += q
            skin.axes += a
        }
        if let axis = lattice.symmetry {
            let last = lattice.points[axis] - 2
            skin.mirror = skin.cells.map { c in
                var m = c
                m[axis] = last - c[axis]
                return vertex(m)
            }
        }
        return skin
    }
}
