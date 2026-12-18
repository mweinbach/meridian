import Foundation

/// How `voxelRemeshed` rebuilds a surface. Give at most one of `size`,
/// `resolution` and `faces`; with none, the longest side gets
/// `defaultResolution` voxels. Distances are metres and angles radians.
public struct VoxelRemeshOptions: Codable, Sendable, Equatable {
    /// Voxel edge length.
    public var size: Float?
    /// Voxels along the longest side of the input's bounds.
    public var resolution: Int?
    /// About this many quads: the voxel size is solved from a coarse trial.
    public var faces: Int?
    /// Keep edges bent more than this crisp by placing their vertices on the
    /// fitted planes. Nil gives a smooth skin for sculpting.
    public var sharpAngle: Float?
    /// Pull each vertex this far, 0...1, toward the nearest point of the input that faces the same way.
    public var project: Float = 0
    /// Rounds of volume-keeping smoothing, 0...100.
    public var smooth = 0
    /// 0...1: merge quads in flat areas into larger quads. 0 keeps every quad one voxel wide.
    public var adaptivity: Float = 0
    /// x, y or z: the result mirrors exactly across that plane through the origin; the positive side is kept.
    public var symmetry: String?
    /// Thickness given to open sheets, which have no inside. A piece joined by
    /// shared edges is a sheet when its holes, as discs, cover a fifth of its
    /// area or more; a piece with smaller holes is a skin, and they close.
    /// Nil chooses one and a half voxels; other values below that are raised
    /// to it; 0 treats every piece as a skin, so flat sheets vanish.
    public var shell: Float?
    /// Worker threads. The result does not depend on it.
    public var threads = 1

    public static let defaultResolution = 128
    public static let maximumResolution = 2048
    /// Most lattice blocks of eight points a side the bounds may span.
    static let maximumBlocks = 24_000_000

    public init(size: Float? = nil, resolution: Int? = nil, faces: Int? = nil, sharpAngle: Float? = nil, project: Float = 0,
                smooth: Int = 0, adaptivity: Float = 0, symmetry: String? = nil, shell: Float? = nil, threads: Int = 1) {
        self.size = size
        self.resolution = resolution
        self.faces = faces
        self.sharpAngle = sharpAngle
        self.project = project
        self.smooth = smooth
        self.adaptivity = adaptivity
        self.symmetry = symmetry
        self.shell = shell
        self.threads = threads
    }

    /// Ranges that need no mesh.
    public func validate() throws {
        guard [size != nil, resolution != nil, faces != nil].filter({ $0 }).count <= 1 else {
            throw ModelingError("Voxel remesh takes one of size, resolution or faces")
        }
        if let size, !(size.isFinite && size >= 1e-5 && size <= 1e5) {
            throw ModelingError("Voxel size must be within 0.00001...100000 metres")
        }
        if let resolution, !(4...Self.maximumResolution).contains(resolution) {
            throw ModelingError("Voxel resolution must be within 4...\(Self.maximumResolution) voxels")
        }
        if let faces, !(8...PolyMesh.maximumTriangles / 2).contains(faces) {
            throw ModelingError("Voxel remesh faces must be within 8...\(PolyMesh.maximumTriangles / 2)")
        }
        if let sharpAngle, !(sharpAngle.isFinite && sharpAngle >= 0 && sharpAngle <= .pi) {
            throw ModelingError("Voxel remesh sharp angle must be within 0...π radians")
        }
        guard project.isFinite, (0...1).contains(project) else { throw ModelingError("Voxel remesh project must be within 0...1") }
        guard (0...100).contains(smooth) else { throw ModelingError("Voxel remesh smooth must be within 0...100 passes") }
        guard adaptivity.isFinite, (0...1).contains(adaptivity) else {
            throw ModelingError("Voxel remesh adaptivity must be within 0...1")
        }
        if let symmetry, !["x", "y", "z"].contains(symmetry) {
            throw ModelingError("Voxel remesh symmetry must be x, y or z")
        }
        if let shell, !(shell.isFinite && shell >= 0 && shell <= 1e5) {
            throw ModelingError("Voxel remesh shell must be within 0...100000 metres")
        }
        guard (1...64).contains(threads) else { throw ModelingError("Voxel remesh threads must be within 1...64") }
    }

    var symmetryAxis: Int? { symmetry.map { ["x": 0, "y": 1, "z": 2][$0]! } }
}

/// A rebuilt surface and what it took.
public struct VoxelRemeshResult: Sendable {
    public let mesh: PolyMesh
    /// Voxel edge length used.
    public let size: Float
    /// Lattice cells along x, y and z.
    public let cells: [Int]
    /// The thickness open sheets were given, when the input had any.
    public let shell: Float?
    /// Lattice points turned inside so that every vertex and edge of the skin is manifold.
    public let filledPoints: Int
    /// Vertices held back from smoothing, projection or fitting so that no quad folds.
    public let heldVertices: Int
    /// Quads merged away by adaptivity.
    public let mergedFaces: Int
    /// Separate pieces classed as one because their open sides run within a voxel of each other.
    public let joinedPieces: Int
}

/// What a remesh will cost, from a coarse trial run.
public struct VoxelRemeshPlan: Sendable, Equatable {
    public let size: Float
    public let cells: [Int]
    public let faces: Int
    public let vertices: Int
    /// Memory of the polygon result, and of the render mesh made from it.
    public let polygonBytes: Int
    public let meshBytes: Int
}

extension PolyMesh {
    /// Rebuild the surface as one even, all-quad, closed manifold skin by
    /// sampling its signed distance on a voxel lattice. Overlapping shells
    /// fuse, holes close, flipped faces are wound with their neighbours, and
    /// open sheets get a thickness. Attributes are not carried; see
    /// `transferringAttributes(from:)`.
    public func voxelRemeshed(_ options: VoxelRemeshOptions = .init()) throws -> VoxelRemeshResult {
        try options.validate()
        let surface = SurfaceTree(self)
        return try VoxelRemesher(VoxelSoup([(surface.positions, surface.triangles)]), options).run()
    }

    /// Fuse any number of placed meshes into one remeshed skin.
    public static func voxelRemeshed(_ meshes: [Mesh], _ options: VoxelRemeshOptions = .init()) throws -> VoxelRemeshResult {
        try options.validate()
        return try VoxelRemesher(VoxelSoup(meshes.map(VoxelSoup.triangles)), options).run()
    }

    /// The voxel size, lattice and predicted size of a remesh, without making it.
    public func voxelRemeshPlan(_ options: VoxelRemeshOptions = .init()) throws -> VoxelRemeshPlan {
        try options.validate()
        let surface = SurfaceTree(self)
        return try VoxelRemesher(VoxelSoup([(surface.positions, surface.triangles)]), options).plan()
    }

    public static func voxelRemeshPlan(_ meshes: [Mesh], _ options: VoxelRemeshOptions = .init()) throws -> VoxelRemeshPlan {
        try options.validate()
        return try VoxelRemesher(VoxelSoup(meshes.map(VoxelSoup.triangles)), options).plan()
    }
}

extension Mesh {
    /// `PolyMesh.voxelRemeshed` of this render mesh's triangles.
    public func voxelRemeshed(_ options: VoxelRemeshOptions = .init()) throws -> VoxelRemeshResult {
        try PolyMesh.voxelRemeshed([self], options)
    }
}

/// The triangles to rebuild: welded where positions match exactly, and wound
/// consistently within each piece joined by manifold edges, the way most of
/// each piece's area already faces.
struct VoxelSoup: Sendable {
    var positions: [V3] = []
    var triangles: [SIMD3<Int32>] = []
    /// Per triangle, whether its piece is an open sheet rather than a skin
    /// around a volume: one whose holes, taken as discs as long around as
    /// each loop of open sides, cover at least a fifth of its area.
    var sheet: [Bool] = []
    /// Pieces joined to others across hairline gaps by `classify(gap:threads:)`.
    var joinedPieces = 0
    /// Each triangle's piece, each piece's area, and the open sides as their two ends and their triangle.
    var piece: [Int32] = [], areas: [Double] = []
    var rims: [(Int32, Int32, Int32)] = []

    static func triangles(_ mesh: Mesh) -> ([V3], [SIMD3<Int32>]) {
        let index = mesh.indices
        return (mesh.vertices.map(\.position), stride(from: 0, to: index.count, by: 3).map {
            SIMD3(Int32(index[$0]), Int32(index[$0 + 1]), Int32(index[$0 + 2]))
        })
    }

    init(_ pieces: [([V3], [SIMD3<Int32>])]) throws {
        var raw: [V3] = [], faces: [SIMD3<Int32>] = []
        for (points, triangles) in pieces {
            let base = Int32(raw.count)
            for t in triangles {
                guard t.x >= 0, t.y >= 0, t.z >= 0, Int(max(t.x, t.y, t.z)) < points.count else {
                    throw ModelingError("A triangle names a vertex the mesh does not have")
                }
                faces.append(t &+ base)
            }
            raw += points
        }
        guard raw.allSatisfy(PolyBuilder.valid), raw.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else {
            throw ModelingError("Positions must be finite and within ±1000000 meters")
        }
        guard raw.count < Int(Int32.max), faces.count < Int(Int32.max) / 3 else { throw ModelingError("Too many triangles to remesh") }
        // Weld identical positions: equal points get equal keys, and runs of equal keys are compared exactly.
        var keyed = raw.indices.map { i -> (UInt64, UInt32) in
            let p = raw[i] + V3.zero
            var h = UInt64(p.x.bitPattern) &* 0x9E37_79B9_7F4A_7C15
            h ^= UInt64(p.y.bitPattern) &* 0xC2B2_AE3D_27D4_EB4F
            h ^= UInt64(p.z.bitPattern) &* 0x1656_67B1_9E37_79F9
            return (h, UInt32(i))
        }
        radixSort(&keyed)
        var weld = [Int32](repeating: -1, count: raw.count)
        var run = 0
        while run < keyed.count {
            var end = run + 1
            while end < keyed.count && keyed[end].0 == keyed[run].0 { end += 1 }
            for k in run..<end {
                let i = Int(keyed[k].1)
                weld[i] = Int32(i)
                for j in run..<k where raw[Int(keyed[j].1)] == raw[i] {
                    weld[i] = weld[Int(keyed[j].1)]
                    break
                }
            }
            run = end
        }
        var map = [Int32](repeating: -1, count: raw.count)
        for i in raw.indices where weld[i] == Int32(i) {
            map[i] = Int32(positions.count)
            positions.append(raw[i])
        }
        triangles.reserveCapacity(faces.count)
        for t in faces {
            let a = map[Int(weld[Int(t.x)])], b = map[Int(weld[Int(t.y)])], c = map[Int(weld[Int(t.z)])]
            if a != b && b != c && c != a { triangles.append(SIMD3(a, b, c)) }
        }
        orient()
    }

    /// Wind every piece the way most of its area faces. Pieces are joined only
    /// across edges two triangles share, so non-manifold fins stay apart.
    private mutating func orient() {
        let count = triangles.count
        sheet = [Bool](repeating: true, count: count)
        guard count > 1 else { return }
        var halves = [(UInt64, UInt32)](), index = 0
        halves.reserveCapacity(3 * count)
        for t in triangles {
            for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
                halves.append(((UInt64(UInt32(min(a, b))) << 32) | UInt64(UInt32(max(a, b))), UInt32(index)))
                index += 1
            }
        }
        radixSort(&halves)
        // Up to three neighbours per triangle, and whether reaching them keeps the winding.
        var links = [Int32](repeating: -1, count: 3 * count), same = [Bool](repeating: false, count: 3 * count)
        func start(_ h: UInt32) -> Int32 { triangles[Int(h) / 3][Int(h) % 3] }
        var run = 0, rims: [(Int32, Int32, Int32)] = []
        while run < halves.count {
            var end = run + 1
            while end < halves.count && halves[end].0 == halves[run].0 { end += 1 }
            if end - run == 1 {
                let h = Int(halves[run].1), t = triangles[h / 3]
                rims.append((t[h % 3], t[(h + 1) % 3], Int32(h / 3)))
            }
            if end - run == 2 {
                let h = halves[run].1, g = halves[run + 1].1, agree = start(h) != start(g)
                links[Int(h)] = Int32(g / 3)
                links[Int(g)] = Int32(h / 3)
                same[Int(h)] = agree
                same[Int(g)] = agree
            }
            run = end
        }
        var parity = [Int8](repeating: -1, count: count), queue: [Int32] = [], members: [Int32] = []
        var piece = [Int32](repeating: 0, count: count), areas: [Double] = []
        for seed in 0..<count where parity[seed] < 0 {
            parity[seed] = 0
            queue = [Int32(seed)]
            members = [Int32(seed)]
            var head = 0
            var area: (Double, Double) = (0, 0)
            while head < queue.count {
                let t = Int(queue[head])
                head += 1
                let i = triangles[t], size = Double(length(cross(positions[Int(i.y)] - positions[Int(i.x)], positions[Int(i.z)] - positions[Int(i.x)])))
                if parity[t] == 0 { area.0 += size } else { area.1 += size }
                for k in 0..<3 where links[3 * t + k] >= 0 {
                    let u = Int(links[3 * t + k])
                    guard parity[u] < 0 else { continue }
                    parity[u] = same[3 * t + k] ? parity[t] : 1 - parity[t]
                    queue.append(Int32(u))
                    members.append(Int32(u))
                }
            }
            let flip: Int8 = area.1 > area.0 ? 0 : 1
            for t in members {
                piece[Int(t)] = Int32(areas.count)
                guard parity[Int(t)] == flip else { continue }
                let i = triangles[Int(t)]
                triangles[Int(t)] = SIMD3(i.x, i.z, i.y)
            }
            areas.append((area.0 + area.1) * 0.5)
        }
        (self.piece, self.areas, self.rims) = (piece, areas, rims)
        classify(gap: 0, threads: 1)
    }

    /// Class each piece as a sheet or a skin. Open sides within `gap` of
    /// another open side running alongside them have a partner: pieces whose
    /// sides partner are wound alike and classed as one, and a hole counts
    /// only by the part of its border without a partner.
    mutating func classify(gap: Float, threads: Int) {
        let count = triangles.count
        guard count > 1 else { return }
        var covered = [Double](repeating: 0, count: rims.count), group = (0..<Int32(areas.count)).map { $0 }
        joinedPieces = 0
        if gap > 0 && !rims.isEmpty { (covered, group) = join(gap: gap, threads: threads) }
        // Join open sides into loops by their ends, then measure each loop against its piece.
        var parent = [Int32](repeating: -1, count: positions.count)
        func root(_ v: Int32) -> Int32 {
            var v = v
            while parent[Int(v)] >= 0 && parent[Int(v)] != v { v = parent[Int(v)] }
            return v
        }
        for (a, b, _) in rims {
            if parent[Int(a)] < 0 { parent[Int(a)] = a }
            if parent[Int(b)] < 0 { parent[Int(b)] = b }
            let (x, y) = (root(a), root(b))
            if x != y { parent[Int(max(x, y))] = min(x, y) }
        }
        var lengths = [Double](repeating: 0, count: positions.count), owner = [Int32](repeating: -1, count: positions.count)
        for (k, (a, b, t)) in rims.enumerated() {
            let r = Int(root(a))
            lengths[r] += max(0, Double(length(positions[Int(a)] - positions[Int(b)])) - covered[k])
            if owner[r] < 0 { owner[r] = group[Int(piece[Int(t)])] }
        }
        var holes = [Double](repeating: 0, count: areas.count), area = [Double](repeating: 0, count: areas.count)
        for r in lengths.indices where owner[r] >= 0 { holes[Int(owner[r])] += lengths[r] * lengths[r] / (4 * Double.pi) }
        for p in areas.indices { area[Int(group[p])] += areas[p] }
        for t in 0..<count {
            let g = Int(group[Int(piece[t])])
            sheet[t] = holes[g] >= 0.2 * area[g]
        }
    }
}

/// Least significant digit radix sort on the keys; equal keys keep their order.
func radixSort(_ items: inout [(UInt64, UInt32)]) {
    guard items.count > 1 else { return }
    var spare = items
    var high: UInt64 = 0
    for item in items { high |= item.0 }
    var shift: UInt64 = 0
    while shift < 64 && high >> shift != 0 {
        var counts = [Int](repeating: 0, count: 257)
        for item in items { counts[Int((item.0 >> shift) & 0xFF) + 1] += 1 }
        for i in 1..<257 { counts[i] += counts[i - 1] }
        for item in items {
            let digit = Int((item.0 >> shift) & 0xFF)
            spare[counts[digit]] = item
            counts[digit] += 1
        }
        swap(&items, &spare)
        shift += 8
    }
}
