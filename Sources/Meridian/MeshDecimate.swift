import Foundation

public struct MeshDecimateOptions: Sendable, Equatable {
    /// Stop once the mesh has at most this many triangles.
    public var targetTriangles: Int?
    /// Never collapse an edge whose quadric error exceeds this distance in
    /// meters: the root mean square distance of the new point from the
    /// planes of every original triangle it stands for.
    public var maximumError: Float?
    /// Edges whose faces meet at more than this angle in degrees are kept as
    /// features even when their normals are smooth. Nil keeps only real
    /// discontinuities: boundaries, UV seams and split normals.
    public var sharpAngle: Float?
    /// Keep every boundary vertex where it is, for pieces that must still fit their neighbors.
    public var lockBoundaries = false

    public init(targetTriangles: Int? = nil, maximumError: Float? = nil, sharpAngle: Float? = nil, lockBoundaries: Bool = false) {
        self.targetTriangles = targetTriangles
        self.maximumError = maximumError
        self.sharpAngle = sharpAngle
        self.lockBoundaries = lockBoundaries
    }
}

public struct MeshDecimateResult: Sendable {
    public let mesh: Mesh
    public let trianglesBefore, trianglesAfter: Int
    public let verticesBefore, verticesAfter: Int
    public let collapses: Int
    /// Largest quadric error of any collapse made, in meters.
    public let error: Float
    /// False when features, topology or the error bound stopped the reduction first.
    public let reachedTarget: Bool
}

public extension Mesh {
    /// Quadric-error edge collapse. Boundaries, UV seams and hard edges are
    /// features: they collapse only along themselves and their corners stay
    /// put, so charts keep their outline and creases stay creased. So does a
    /// point where attributes fan out with no seam through it. A collapse
    /// that would flip a face, in space or in the texture, fold the surface
    /// or make it non-manifold is skipped. Interior vertices move to the point of least error and blend
    /// their UVs and normals; everything else keeps surviving vertices as
    /// they were.
    func decimated(_ options: MeshDecimateOptions) throws -> MeshDecimateResult {
        try validateDecimate(options)
        var state = try MeshDecimation(self, options)
        state.run(target: options.targetTriangles ?? 0, bound: options.maximumError.map(Double.init))
        let mesh = state.mesh()
        return MeshDecimateResult(mesh: mesh, trianglesBefore: indices.count / 3, trianglesAfter: mesh.indices.count / 3,
                                  verticesBefore: vertices.count, verticesAfter: mesh.vertices.count, collapses: state.collapses,
                                  error: Float(state.worst), reachedTarget: mesh.indices.count / 3 <= (options.targetTriangles ?? 0))
    }
}

extension Mesh {
    /// Decimate while keeping marked edges (sharp, crease, seam) as feature lines,
    /// returning the reduced mesh and surviving marks as reduced vertex index pairs.
    func decimatedWithMarks(_ options: MeshDecimateOptions,
                            marks: [(UInt32, UInt32, EdgeFlags)]) throws -> (mesh: Mesh, marks: [(Int, Int, EdgeFlags)]) {
        try validateDecimate(options)
        var state = try MeshDecimation(self, options, marks: marks)
        state.run(target: options.targetTriangles ?? 0, bound: options.maximumError.map(Double.init))
        return state.meshAndMarks()
    }

    private func validateDecimate(_ options: MeshDecimateOptions) throws {
        guard options.targetTriangles != nil || options.maximumError != nil else {
            throw ModelingError("Give decimation a target triangle count or an error bound")
        }
        if let target = options.targetTriangles, !(0...Int(Int32.max)).contains(target) {
            throw ModelingError("Expected a target of 0...\(Int32.max) triangles")
        }
        if let bound = options.maximumError, !(bound.isFinite && (0...1_000_000).contains(bound)) {
            throw ModelingError("Expected an error bound in 0...1000000 meters")
        }
        if let angle = options.sharpAngle, !(angle.isFinite && (0...180).contains(angle)) {
            throw ModelingError("Expected a sharp angle in 0...180 degrees")
        }
        for vertex in vertices {
            guard vertex.uv.x.isFinite, vertex.uv.y.isFinite, dot(vertex.normal, vertex.normal).isFinite else {
                throw ModelingError("Mesh has non-finite normals or texture coordinates")
            }
        }
    }
}

/// Working state of one decimation. Adjacency lives on welded points;
/// attributes live on wedges, the render vertices around each point.
struct MeshDecimation {
    var vertices: [Vertex]
    let center: D3
    let scale: Double
    var position: [D3]
    var moved: [Bool]
    var quadric: [MeshDecimateQuadric]
    /// Triangles around each point. Dead ones are swept out on use.
    var faces: [[Int32]]
    /// Per corner: its wedge and its point.
    var wedge: [UInt32]
    var point: [Int32]
    var alive: [Bool]
    var removed: [Bool]
    var stamp: [UInt32]
    /// Feature edges by endpoint pair, and how many meet at each point.
    var feature = Set<UInt64>()
    var featureDegree: [Int32]
    /// Marked edges (sharp, crease, seam) tracked along collapses (subset of `feature`).
    var marks: [UInt64: EdgeFlags] = [:]
    var markDegree: [Int32]
    var locked: [Bool]
    var queue = MeshDecimateQueue()
    var batch = MeshDecimateBatch()
    var batchFloor = 0.0
    var batchCeiling = -1.0
    var triangles = 0, collapses = 0
    var worst = 0.0

    /// Normalized RMS distance floor matching Float32 vertex rounding after plane projection.
    static let flatError = 1e-6
    /// Step-wise relative quadric-cost gap for clustering near-equal collapses across scales.
    static let relativeCostTie = 1e-4
    /// Upper bound on a single chained tie cluster relative to its lowest cost.
    static let maxCostTie = 2e-3

    @inline(__always) static func cleanCost(_ raw: Double, weight: Double) -> Double {
        let floor = flatError * flatError * weight
        return raw <= floor ? 0 : raw - floor
    }

    @inline(__always) static func costTolerance(_ cost: Double, weight: Double) -> Double {
        flatError * flatError * weight + relativeCostTie * cost
    }

    @inline(__always) static func maxCostTolerance(_ cost: Double, weight: Double) -> Double {
        flatError * flatError * weight + maxCostTie * cost
    }

    @inline(__always) static func key(_ a: Int32, _ b: Int32) -> UInt64 {
        UInt64(UInt32(min(a, b))) << 32 | UInt64(UInt32(max(a, b)))
    }

    init(_ mesh: Mesh, _ options: MeshDecimateOptions, marks inputMarks: [(UInt32, UInt32, EdgeFlags)] = []) throws {
        let topology = try MeshRepairTopology(mesh)
        vertices = mesh.vertices
        // Vertices at the same point matching in extra channel, UV and normal
        // within Float32 rounding share one wedge, so 1-2 ULP interpolation
        // drift across scales does not invent spurious feature seams.
        let count = topology.positions.count
        var firstWedge = [UInt32](repeating: .max, count: count)
        var nextWedge = [UInt32](repeating: .max, count: vertices.count)
        var wedgeOfVertex = [UInt32](repeating: 0, count: vertices.count)
        for (i, v) in vertices.enumerated() {
            let p = Int(topology.pointOfVertex[i])
            let uvTol = 1e-6 * max(Float(1), abs(v.uv.x), abs(v.uv.y))
            var match = UInt32.max, j = firstWedge[p]
            while j != .max {
                let u = vertices[Int(j)]
                if u.liquid == v.liquid,
                   max(abs(u.uv.x - v.uv.x), abs(u.uv.y - v.uv.y)) <= uvTol,
                   max(abs(u.normal.x - v.normal.x), abs(u.normal.y - v.normal.y), abs(u.normal.z - v.normal.z)) <= 1e-6 {
                    if j < match { match = j }
                }
                j = nextWedge[Int(j)]
            }
            if match != .max {
                wedgeOfVertex[i] = match
            } else {
                nextWedge[i] = firstWedge[p]
                firstWedge[p] = UInt32(i)
                wedgeOfVertex[i] = UInt32(i)
            }
        }
        var low = D3(repeating: .infinity), high = -low
        for p in topology.positions {
            low = pointwiseMin(low, D3(p))
            high = pointwiseMax(high, D3(p))
        }
        let middle = topology.positions.isEmpty ? D3.zero : (low + high) / 2
        let span = high - low
        let extent = topology.positions.isEmpty ? 0 : max(span.x, span.y, span.z)
        center = middle
        scale = extent > 0 ? extent : 1
        let inverse = 1.0 / scale
        position = topology.positions.map { (D3($0) - middle) * inverse }
        moved = [Bool](repeating: false, count: count)
        quadric = [MeshDecimateQuadric](repeating: .init(), count: count)
        faces = [[Int32]](repeating: [], count: count)
        wedge = mesh.indices.map { wedgeOfVertex[Int($0)] }
        point = topology.corners.map { Int32($0) }
        alive = (0..<topology.triangleCount).map { !topology.isDegenerate($0) }
        removed = [Bool](repeating: false, count: count)
        stamp = [UInt32](repeating: 0, count: count)
        featureDegree = [Int32](repeating: 0, count: count)
        markDegree = [Int32](repeating: 0, count: inputMarks.isEmpty ? 0 : count)
        locked = [Bool](repeating: false, count: count)

        var normals = [D3](repeating: .zero, count: alive.count)
        for t in alive.indices where alive[t] {
            triangles += 1
            let a = position[Int(point[t * 3])], n = Self.cross(position[Int(point[t * 3 + 1])] - a, position[Int(point[t * 3 + 2])] - a)
            let doubled = (n * n).sum().squareRoot()
            for i in 0..<3 { faces[Int(point[t * 3 + i])].append(Int32(t)) }
            guard doubled > 0 else { continue }
            normals[t] = n / doubled
            let plane = MeshDecimateQuadric(normal: normals[t], point: a, weight: doubled / 2)
            for i in 0..<3 { quadric[Int(point[t * 3 + i])] = quadric[Int(point[t * 3 + i])] + plane }
        }
        var requested: [UInt64: EdgeFlags] = [:]
        if !inputMarks.isEmpty {
            requested.reserveCapacity(inputMarks.count)
            for (r0, r1, flags) in inputMarks where !flags.isPlain {
                let a = Int32(topology.pointOfVertex[Int(r0)]), b = Int32(topology.pointOfVertex[Int(r1)])
                if a != b {
                    let edgeKey = Self.key(a, b)
                    requested[edgeKey] = requested[edgeKey].map { $0.merged(with: flags) } ?? flags
                }
            }
        }
        var firstMark = [EdgeFlags?](repeating: nil, count: requested.isEmpty ? 0 : count)
        var markMismatch = [Bool](repeating: false, count: requested.isEmpty ? 0 : count)
        let sharp = options.sharpAngle.map { cos(Double($0) * .pi / 180) }
        for edge in 0..<topology.edgeCount {
            let row = topology.slots(of: edge), first = Int(row[row.startIndex])
            let a = point[first], b = point[topology.next(first)]
            var isFeature = row.count != 2
            if row.count == 2 {
                let second = Int(row[row.startIndex + 1])
                // A seam splits the wedges at both ends. A split at one end only
                // fans out from that point, as at the pole of a sphere: the edge
                // is smooth and the point is a corner that stays put.
                let splitA = wedge[first] != wedge[topology.next(second)], splitB = wedge[topology.next(first)] != wedge[second]
                isFeature = topology.isForward(first) == topology.isForward(second) || (splitA && splitB)
                if let sharp, (normals[first / 3] * normals[second / 3]).sum() < sharp - 1e-6 { isFeature = true }
                if !isFeature && splitA != splitB { locked[Int(splitA ? a : b)] = true }
            }
            let edgeKey = Self.key(a, b)
            let edgeMark = requested[edgeKey]
            if edgeMark != nil { isFeature = true }
            guard isFeature else { continue }
            feature.insert(edgeKey)
            featureDegree[Int(a)] += 1
            featureDegree[Int(b)] += 1
            if let edgeMark {
                marks[edgeKey] = edgeMark
                for p in [Int(a), Int(b)] {
                    markDegree[p] += 1
                    if let existing = firstMark[p] {
                        if existing != edgeMark { markMismatch[p] = true }
                    } else {
                        firstMark[p] = edgeMark
                    }
                }
            }
            if row.count > 2 || (row.count == 1 && options.lockBoundaries) {
                locked[Int(a)] = true
                locked[Int(b)] = true
            }
            // Planes through the edge, square to each face, hold the feature line in place.
            let along = position[Int(b)] - position[Int(a)], span = (along * along).sum()
            for slot in row {
                let side = Self.cross(along, normals[Int(slot) / 3]), length = (side * side).sum().squareRoot()
                guard length > 0 else { continue }
                let plane = MeshDecimateQuadric(normal: side / length, point: position[Int(a)], weight: 2 * span)
                quadric[Int(a)] = quadric[Int(a)] + plane
                quadric[Int(b)] = quadric[Int(b)] + plane
            }
        }
        // Keep marked-edge endpoints, junctions and attribute changes anchored so chains simplify only along themselves.
        if !marks.isEmpty {
            for p in 0..<count where markDegree[p] != 0 && (markDegree[p] != 2 || markMismatch[p]) { locked[p] = true }
        }
        seed()
    }

    @inline(__always) static func cross(_ u: D3, _ v: D3) -> D3 {
        D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
    }

    /// The surviving vertices in their original order, at their new positions.
    func mesh() -> Mesh {
        var remap = [UInt32](repeating: .max, count: vertices.count), used = [Bool](repeating: false, count: vertices.count)
        for t in alive.indices where alive[t] { for i in 0..<3 { used[Int(wedge[t * 3 + i])] = true } }
        var kept: [Vertex] = [], indices: [UInt32] = []
        for i in vertices.indices where used[i] {
            remap[i] = UInt32(kept.count)
            kept.append(vertices[i])
        }
        indices.reserveCapacity(triangles * 3)
        for t in alive.indices where alive[t] {
            for i in 0..<3 {
                let p = Int(point[t * 3 + i]), index = remap[Int(wedge[t * 3 + i])]
                if moved[p] { kept[Int(index)].position = V3(position[p] * scale + center) }
                indices.append(index)
            }
        }
        return Mesh(vertices: kept, indices: indices)
    }

    /// The surviving mesh together with surviving marked edges in sorted point order.
    func meshAndMarks() -> (mesh: Mesh, marks: [(Int, Int, EdgeFlags)]) {
        var remap = [UInt32](repeating: .max, count: vertices.count), used = [Bool](repeating: false, count: vertices.count)
        for t in alive.indices where alive[t] { for i in 0..<3 { used[Int(wedge[t * 3 + i])] = true } }
        var kept: [Vertex] = [], indices: [UInt32] = []
        for i in vertices.indices where used[i] {
            remap[i] = UInt32(kept.count)
            kept.append(vertices[i])
        }
        var vertexOfPoint = [Int](repeating: -1, count: position.count)
        indices.reserveCapacity(triangles * 3)
        for t in alive.indices where alive[t] {
            for i in 0..<3 {
                let p = Int(point[t * 3 + i]), index = remap[Int(wedge[t * 3 + i])]
                if moved[p] { kept[Int(index)].position = V3(position[p] * scale + center) }
                if vertexOfPoint[p] < 0 { vertexOfPoint[p] = Int(index) }
                indices.append(index)
            }
        }
        var pairs: [(Int, Int, EdgeFlags)] = []
        pairs.reserveCapacity(marks.count)
        for key in marks.keys.sorted() {
            let a = vertexOfPoint[Int(key >> 32)], b = vertexOfPoint[Int(UInt32(truncatingIfNeeded: key))]
            if a >= 0, b >= 0, a != b, let flag = marks[key] { pairs.append((a, b, flag)) }
        }
        return (Mesh(vertices: kept, indices: indices), pairs)
    }
}
