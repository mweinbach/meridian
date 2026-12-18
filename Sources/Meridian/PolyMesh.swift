import Foundation

/// An editable, manifold polygon surface with n-gon faces, open boundaries and
/// any number of shells. Faces are runs of corners; corner `h` is also the
/// half-edge from its vertex to the next corner's vertex, so face, twin, edge
/// and vertex-fan queries are constant time. Values are immutable snapshots:
/// every edit builds and validates a new mesh.
public struct PolyMesh: Sendable, Equatable {
    /// Triangles after n-gon triangulation. Edits and stacks fail rather than exceed it.
    public static let maximumTriangles = 2_097_152

    public private(set) var positions: [V3] { didSet { digestBox = DigestBox() } }
    /// Corner range of face `f` is `faceStart[f]..<faceStart[f + 1]`.
    public let faceStart: [Int]
    /// Vertex at each corner. Corners wind counterclockwise seen from outside.
    public let corners: [Int]
    /// Texture coordinates per corner; a UV seam is simply a mismatch across an edge.
    public let uvs: [V2]
    /// Material and smoothing group per face. Normals never smooth across parts.
    public let parts: [Int]
    /// Subdivision crease per edge in 0...1; 1 is infinitely sharp and
    /// smaller values stay sharp for `10 * crease` subdivision levels.
    public let creases: [Float]
    /// Hard shading edges. Rendering splits normals here.
    public let sharp: [Bool]
    /// Texture seams per edge: where `unwrap` and `uvUnwrap` cut by default. Saved only when marked.
    public let seams: [Bool]
    /// Opposite half-edge, or -1 on an open boundary.
    public let twins: [Int]
    public let cornerFaces: [Int]
    /// Undirected edge of each half-edge, numbered by first appearance.
    public let edges: [Int]
    /// The lower-numbered half-edge of each edge.
    public let edgeCorners: [Int]
    /// The first outgoing half-edge of a vertex fan; on a boundary, the one
    /// whose own edge is open, so rotating from it visits the whole fan.
    public let vertexCorners: [Int]
    /// Selections saved by name with `selection` stack entries (see `PolyGroup`).
    public internal(set) var groups: [PolyGroup] = [] { didSet { digestBox = DigestBox() } }
    /// Face weighting of shading normals set by `weightedNormals`; nil weighs by corner angle.
    public internal(set) var normalWeighting: PolyNormalWeighting? { didSet { digestBox = DigestBox() } }
    /// Cached content digest shared by unmutated copies; replaced whenever a mutable field changes.
    var digestBox = DigestBox()

    public static func == (lhs: PolyMesh, rhs: PolyMesh) -> Bool {
        if lhs.digestBox === rhs.digestBox { return true }
        return lhs.positions == rhs.positions && lhs.faceStart == rhs.faceStart && lhs.corners == rhs.corners
            && lhs.uvs == rhs.uvs && lhs.parts == rhs.parts && lhs.creases == rhs.creases
            && lhs.sharp == rhs.sharp && lhs.seams == rhs.seams && lhs.twins == rhs.twins
            && lhs.cornerFaces == rhs.cornerFaces && lhs.edges == rhs.edges && lhs.edgeCorners == rhs.edgeCorners
            && lhs.vertexCorners == rhs.vertexCorners && lhs.groups == rhs.groups
            && lhs.normalWeighting == rhs.normalWeighting
    }

    public var vertexCount: Int { positions.count }
    public var faceCount: Int { parts.count }
    public var edgeCount: Int { edgeCorners.count }
    public var cornerCount: Int { corners.count }
    public var triangleCount: Int { corners.count - 2 * parts.count }

    init(positions: [V3], faceStart: [Int], corners: [Int], uvs: [V2], parts: [Int], creases: [Float],
         sharp: [Bool], seams: [Bool], twins: [Int], cornerFaces: [Int], edges: [Int], edgeCorners: [Int], vertexCorners: [Int]) {
        self.positions = positions
        self.faceStart = faceStart
        self.corners = corners
        self.uvs = uvs
        self.parts = parts
        self.creases = creases
        self.sharp = sharp
        self.seams = seams
        self.twins = twins
        self.cornerFaces = cornerFaces
        self.edges = edges
        self.edgeCorners = edgeCorners
        self.vertexCorners = vertexCorners
    }

    /// Strictly validated polygons. Each face lists distinct vertex indices
    /// counterclockwise seen from outside. UVs default to zero, parts to 0.
    public init(positions: [V3], faces: [[Int]], uvs: [[V2]]? = nil, parts: [Int]? = nil) throws {
        guard uvs == nil || uvs?.count == faces.count, parts == nil || parts?.count == faces.count else {
            throw ModelingError("Expected one UV list and one part per face")
        }
        var builder = PolyBuilder(positions: positions)
        for (f, face) in faces.enumerated() {
            let corners = uvs?[f] ?? [V2](repeating: .zero, count: face.count)
            guard corners.count == face.count else { throw ModelingError("Face \(f) needs one UV per corner") }
            try builder.addChecked(face, corners, part: parts?[f] ?? 0)
        }
        self = try builder.build(keepingUnused: true)
    }

    /// Replace positions only; the topology and attributes are unchanged.
    public func moving(_ positions: [V3]) throws -> PolyMesh {
        guard positions.count == self.positions.count, positions.allSatisfy(PolyBuilder.valid) else {
            throw ModelingError("Expected \(self.positions.count) finite positions within ±1000000 meters")
        }
        var copy = self
        copy.positions = positions
        return copy
    }

    // MARK: Adjacency

    public func face(_ f: Int) -> Range<Int> { faceStart[f]..<faceStart[f + 1] }
    public func faceVertices(_ f: Int) -> [Int] { Array(corners[face(f)]) }
    public func next(_ h: Int) -> Int { h + 1 == faceStart[cornerFaces[h] + 1] ? faceStart[cornerFaces[h]] : h + 1 }
    public func prev(_ h: Int) -> Int { h == faceStart[cornerFaces[h]] ? faceStart[cornerFaces[h] + 1] - 1 : h - 1 }
    /// The vertex a half-edge points to.
    public func target(_ h: Int) -> Int { corners[next(h)] }
    public func edgeVertices(_ e: Int) -> (Int, Int) { (corners[edgeCorners[e]], target(edgeCorners[e])) }
    public func isBoundary(edge e: Int) -> Bool { twins[edgeCorners[e]] < 0 }
    public func edgeFaces(_ e: Int) -> [Int] {
        let h = edgeCorners[e], t = twins[h]
        return t < 0 ? [cornerFaces[h]] : [cornerFaces[h], cornerFaces[t]]
    }

    /// Outgoing half-edges in fan order. Each step crosses the edge before the corner.
    public func outgoing(_ v: Int) -> [Int] {
        let start = vertexCorners[v]
        guard start >= 0 else { return [] }
        var result = [start], h = twins[prev(start)]
        while h >= 0 && h != start {
            result.append(h)
            h = twins[prev(h)]
        }
        return result
    }

    public func isBoundary(vertex v: Int) -> Bool { vertexCorners[v] >= 0 && twins[vertexCorners[v]] < 0 }

    /// Edges around a vertex in fan order, including both boundary edges.
    public func vertexEdges(_ v: Int) -> [Int] {
        let fan = outgoing(v)
        var result = fan.map { edges[$0] }
        if let last = fan.last, twins[prev(last)] < 0 { result.append(edges[prev(last)]) }
        return result
    }

    public func vertexFaces(_ v: Int) -> [Int] { outgoing(v).map { cornerFaces[$0] } }

    public func neighbors(_ v: Int) -> [Int] {
        vertexEdges(v).map { e in
            let (a, b) = edgeVertices(e)
            return a == v ? b : a
        }
    }

    // MARK: Geometry

    /// Newell normal: robust for concave and slightly nonplanar n-gons.
    public func faceNormal(_ f: Int) -> V3 { normalized(faceArea(vector: f)) }

    /// Double-precision normalized Newell normal for scale-invariant boolean triangulation.
    func unitFaceNormal(_ f: Int) -> V3 { V3(faceNormalDouble(f)) }

    /// Double-precision normalized Newell normal, for checks that must not depend on size.
    func faceNormalDouble(_ f: Int) -> D3 {
        let a = faceAreaDouble(f)
        let l = (a * a).sum().squareRoot()
        return l > 0 ? a / l : .zero
    }
    public func faceArea(_ f: Int) -> Float { length(faceArea(vector: f)) }

    func faceArea(vector f: Int) -> V3 { V3(faceAreaDouble(f)) }

    private func faceAreaDouble(_ f: Int) -> D3 {
        var sum = D3.zero
        let range = face(f), origin = D3(positions[corners[range.lowerBound]])
        for h in range {
            let a = D3(positions[corners[h]]) - origin, b = D3(positions[target(h)]) - origin
            sum += D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        }
        return sum * 0.5
    }

    public func faceCenter(_ f: Int) -> V3 {
        var sum = D3.zero
        for h in face(f) { sum += D3(positions[corners[h]]) }
        return V3(sum / Double(face(f).count))
    }

    public func edgeMidpoint(_ e: Int) -> V3 {
        let (a, b) = edgeVertices(e)
        return (positions[a] + positions[b]) * 0.5
    }

    public func edgeLength(_ e: Int) -> Float {
        let (a, b) = edgeVertices(e)
        return length(positions[b] - positions[a])
    }

    /// Angle between the two face normals, zero when flat and nil on a boundary.
    public func dihedral(_ e: Int) -> Float? {
        let h = edgeCorners[e], t = twins[h]
        guard t >= 0 else { return nil }
        return acosf(min(1, max(-1, dot(faceNormal(cornerFaces[h]), faceNormal(cornerFaces[t])))))
    }

    /// Interior angle of a face at a corner.
    func cornerAngle(_ h: Int) -> Float {
        let p = D3(positions[corners[h]])
        let a = D3(positions[target(h)]) - p, b = D3(positions[corners[prev(h)]]) - p
        let c = D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        return Float(atan2((c * c).sum().squareRoot(), (a * b).sum()))
    }

    /// Corner-angle weighted, so the result does not depend on how n-gons split.
    public func vertexNormal(_ v: Int) -> V3 {
        var sum = V3.zero
        for h in outgoing(v) { sum += faceNormal(cornerFaces[h]) * cornerAngle(h) }
        return normalized(sum)
    }

    public var bounds: (low: V3, high: V3) {
        var low = positions.first ?? .zero, high = low
        for p in positions {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        return (low, high)
    }

    // MARK: Topology

    public var isClosed: Bool { !twins.contains(-1) }
    public var eulerCharacteristic: Int { vertexCount - edgeCount + faceCount }

    /// Shell number of every face, in order of each shell's first face.
    public func shells() -> [Int] {
        var shell = [Int](repeating: -1, count: faceCount), count = 0, stack: [Int] = []
        for seed in 0..<faceCount where shell[seed] < 0 {
            shell[seed] = count
            stack.append(seed)
            while let f = stack.popLast() {
                for h in face(f) where twins[h] >= 0 {
                    let g = cornerFaces[twins[h]]
                    if shell[g] < 0 {
                        shell[g] = count
                        stack.append(g)
                    }
                }
            }
            count += 1
        }
        return shell
    }

    /// Signed volume of the closed shells; open shells contribute their cone to the origin.
    public var volume: Float {
        var sum = 0.0
        for f in 0..<faceCount {
            let range = face(f), a = D3(positions[corners[range.lowerBound]])
            for h in (range.lowerBound + 1)..<(range.upperBound - 1) {
                let b = D3(positions[corners[h]]), c = D3(positions[corners[h + 1]])
                sum += (a.x * (b.y * c.z - b.z * c.y) + a.y * (b.z * c.x - b.x * c.z) + a.z * (b.x * c.y - b.y * c.x))
            }
        }
        return Float(sum / 6)
    }

    public var area: Float { (0..<faceCount).reduce(0) { $0 + faceArea($1) } }
}
