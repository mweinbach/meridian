import Foundation

/// What `transferringAttributes(from:)` carries from a source surface to a
/// target that covers it, such as a remeshed copy.
public struct AttributeTransferOptions: Codable, Sendable, Equatable {
    /// Each face takes the part of the source face under its centre.
    public var parts = true
    /// Each face takes UVs from one source chart, so no face spans a seam.
    public var uvs = true
    /// Edges lying along sharp or creased source edges take their flag and weight.
    public var edges = true
    /// Farthest a target point looks for the source, metres. Nil looks any distance.
    public var distance: Float?
    /// Source faces turned further than this from a target point's normal are
    /// passed over, radians in 0...π. Thin parts then take their own side.
    public var normalAngle: Float = .pi / 3
    /// Worker threads. The result does not depend on it.
    public var threads = 1

    public init(parts: Bool = true, uvs: Bool = true, edges: Bool = true, distance: Float? = nil,
                normalAngle: Float = .pi / 3, threads: Int = 1) {
        self.parts = parts
        self.uvs = uvs
        self.edges = edges
        self.distance = distance
        self.normalAngle = normalAngle
        self.threads = threads
    }

    public func validate() throws {
        if let distance, !(distance.isFinite && distance > 0 && distance <= 1e6) {
            throw ModelingError("Transfer distance must be within 0...1000000 metres")
        }
        guard normalAngle.isFinite, (0...Float.pi).contains(normalAngle) else {
            throw ModelingError("Transfer normal angle must be within 0...π radians")
        }
        guard (1...64).contains(threads) else { throw ModelingError("Transfer threads must be within 1...64") }
    }
}

/// A target with attributes from its source.
public struct AttributeTransferResult: Sendable {
    public let mesh: PolyMesh
    /// One array per channel given, a value per target vertex.
    public let values: [[Float]]
    /// Target points that found no source face turned their way and took the nearest one of any facing.
    public let unfacing: Int
    /// Target points with no source within `distance`; they keep what they had.
    public let unmatched: Int
    /// Target edges marked sharp, and given a crease weight.
    public let sharpEdges: Int
    public let creasedEdges: Int
}

extension PolyMesh {
    /// This mesh with parts, UVs, sharp edges and creases taken from the
    /// nearest part of `source` that faces the same way, and per-vertex
    /// `values` of the source (masks, face groups, skin weights; one array
    /// per channel, a value per source vertex) blended across the source
    /// triangle under each vertex.
    public func transferringAttributes(from source: PolyMesh, values: [[Float]] = [],
                                       _ options: AttributeTransferOptions = .init()) throws -> AttributeTransferResult {
        try options.validate()
        guard source.faceCount > 0 else { throw ModelingError("The transfer source has no faces") }
        for channel in values {
            guard channel.count == source.vertexCount else {
                throw ModelingError("Each transfer channel needs \(source.vertexCount) values, one per source vertex; got \(channel.count)")
            }
            guard channel.allSatisfy(\.isFinite) else { throw ModelingError("Transfer values must be finite") }
        }
        return AttributeTransfer(source: source, target: self, options: options).run(values)
    }
}

extension SurfaceTree {
    /// The nearest point on a triangle `accept` lets through.
    func closest(to p: V3, within reach: Float, where accept: (Int) -> Bool) -> Hit? {
        var limit = reach < 1e18 ? reach * reach : .greatestFiniteMagnitude
        var best = Float.infinity, found = -1, weights = V3.zero
        tree.visit(near: p, limit: &limit) { t, limit in
            guard accept(t) else { return }
            let (a, b, c) = corners(t)
            let (w, distance) = TriangleGrid.closest(p, a, b, c)
            guard distance <= reach, distance < best || (distance == best && t < found) else { return }
            (best, found, weights) = (distance, t, w)
            limit = min(limit, distance * distance * (1 + 4 * Float.ulpOfOne))
        }
        return found < 0 ? nil : hit(found, weights, best)
    }
}

struct AttributeTransfer: Sendable {
    let source: PolyMesh, target: PolyMesh, options: AttributeTransferOptions
    let tree: SurfaceTree
    /// Source corners of each triangle of `tree`, for UVs.
    let triangleCorners: [SIMD3<Int32>]
    /// Unit normal of each triangle of `tree`, and the UV chart of each source face.
    let normals: [V3]
    let charts: [Int32]
    let reach: Float, facing: Float
    /// How much farther than the nearest point a facing or same-chart point may lie: a fiftieth of the source's diagonal.
    let slack: Float

    init(source: PolyMesh, target: PolyMesh, options: AttributeTransferOptions) {
        self.source = source
        self.target = target
        self.options = options
        tree = SurfaceTree(source)
        var corners: [SIMD3<Int32>] = []
        corners.reserveCapacity(tree.triangles.count)
        for f in 0..<source.faceCount {
            var list: [Int32] = []
            source.triangulate(f, normal: source.faceNormal(f)) { list.append(Int32($0)) }
            for t in stride(from: 0, to: list.count, by: 3) { corners.append(SIMD3(list[t], list[t + 1], list[t + 2])) }
        }
        triangleCorners = corners
        let tree = tree
        normals = tree.triangles.indices.map { t in
            let (a, b, c) = tree.corners(t)
            return normalized(cross(b - a, c - a))
        }
        charts = Self.charts(source)
        reach = options.distance ?? .greatestFiniteMagnitude
        facing = cosf(options.normalAngle)
        slack = tree.bounds.map { 0.02 * length($0.high - $0.low) } ?? 0
    }

    /// Faces joined across edges whose UVs agree on both sides share a chart, named by its lowest face.
    static func charts(_ mesh: PolyMesh) -> [Int32] {
        var root = Array(Int32(0)..<Int32(mesh.faceCount))
        func find(_ f: Int32) -> Int32 {
            var f = f
            while root[Int(f)] != f {
                root[Int(f)] = root[Int(root[Int(f)])]
                f = root[Int(f)]
            }
            return f
        }
        for h in 0..<mesh.cornerCount {
            let g = mesh.twins[h]
            guard g > h, mesh.uvs[h] == mesh.uvs[mesh.next(g)], mesh.uvs[mesh.next(h)] == mesh.uvs[g] else { continue }
            let a = find(Int32(mesh.cornerFaces[h])), b = find(Int32(mesh.cornerFaces[g]))
            if a != b { root[Int(max(a, b))] = min(a, b) }
        }
        return (0..<Int32(mesh.faceCount)).map(find)
    }

    /// The nearest source point facing within the angle of `normal`, else the
    /// nearest of any facing; the flag says the fallback was taken. With a
    /// chart, only that chart's faces count and there is no fallback. Points
    /// more than four times the nearest distance plus `slack` away are not
    /// looked at, which keeps a search with nothing to find short.
    func nearest(_ p: V3, _ normal: V3, chart: Int32? = nil) -> (SurfaceTree.Hit, Bool)? {
        guard let any = tree.closest(to: p, within: reach) else { return nil }
        let faces = tree.faces, normals = normals, charts = charts, facing = facing
        let fits = { (t: Int) in chart == nil || charts[Int(faces[t])] == chart }
        if fits(any.triangle), dot(normals[any.triangle], normal) >= facing { return (any, false) }
        let radius = min(reach, 4 * any.distance + slack)
        if let hit = tree.closest(to: p, within: radius, where: { fits($0) && dot(normals[$0], normal) >= facing }) { return (hit, false) }
        guard chart != nil else { return (any, true) }
        return tree.closest(to: p, within: radius, where: fits).map { ($0, true) }
    }

    func run(_ values: [[Float]]) -> AttributeTransferResult {
        let target = target, threads = options.threads
        // Vertex normals from the faces around, weighted by area.
        var vertexNormals = [V3](repeating: .zero, count: target.vertexCount)
        let faceNormals = formParallelMap(target.faceCount, threads: threads) { target.faceArea(vector: $0) }
        for f in 0..<target.faceCount { for h in target.face(f) { vertexNormals[target.corners[h]] += faceNormals[f] } }
        vertexNormals = vertexNormals.map { length($0) > 0 ? normalized($0) : $0 }
        var unfacing = 0, unmatched = 0
        // Per-vertex values, blended across the source triangle under each vertex.
        var channels = values.map { _ in [Float](repeating: 0, count: target.vertexCount) }
        if !values.isEmpty {
            let normals = vertexNormals
            let hits = formParallelMap(target.vertexCount, threads: threads) { nearest(target.positions[$0], normals[$0]) }
            for (v, found) in hits.enumerated() {
                guard let (hit, fallback) = found else {
                    unmatched += 1
                    continue
                }
                if fallback { unfacing += 1 }
                let corners = tree.triangles[hit.triangle]
                for c in values.indices {
                    let channel = values[c]
                    channels[c][v] = hit.weights.x * channel[Int(corners.x)] + hit.weights.y * channel[Int(corners.y)]
                        + hit.weights.z * channel[Int(corners.z)]
                }
            }
        }
        // Faces: part and chart from the source under each centre, then UVs corner by corner within that chart.
        var parts = target.parts, uvs = target.uvs
        if options.parts || options.uvs {
            let unit = faceNormals.map { length($0) > 0 ? normalized($0) : $0 }
            let faces = formParallelMap(target.faceCount, threads: threads) { f -> (Int?, [V2]?, Int, Int) in
                guard let (hit, fallback) = nearest(target.faceCenter(f), unit[f]) else { return (nil, nil, 0, 1) }
                let face = Int(tree.faces[hit.triangle])
                guard options.uvs else { return (source.parts[face], nil, fallback ? 1 : 0, 0) }
                // A corner takes the UV of the nearest point in the chart, unless that lies
                // across a seam of the same chart: then it carries on from the centre's triangle.
                let centre = uv(at: hit.position, on: hit.triangle)
                var corners: [V2] = []
                for h in target.face(f) {
                    let p = target.positions[target.corners[h]], carried = uv(at: p, on: hit.triangle)
                    guard let (corner, _) = nearest(p, unit[f], chart: charts[face]) else {
                        corners.append(carried)
                        continue
                    }
                    let near = uv(at: p, on: corner.triangle), step = carried - centre, jump = near - carried
                    corners.append((jump * jump).sum() <= max((step * step).sum(), 1e-12) ? near : carried)
                }
                return (source.parts[face], corners, (fallback ? 1 : 0), 0)
            }
            for (f, (part, corners, fallback, missed)) in faces.enumerated() {
                unfacing += fallback
                unmatched += missed
                if options.parts, let part { parts[f] = part }
                if let corners { for (i, h) in target.face(f).enumerated() { uvs[h] = corners[i] } }
            }
        }
        // Edges along sharp or creased source edges.
        var sharp = target.sharp, creases = target.creases, seams = target.seams
        if options.edges { transferEdges(&sharp, &creases, &seams) }
        let mesh = PolyMesh(positions: target.positions, faceStart: target.faceStart, corners: target.corners, uvs: uvs, parts: parts,
                            creases: creases, sharp: sharp, seams: seams, twins: target.twins, cornerFaces: target.cornerFaces,
                            edges: target.edges,
                            edgeCorners: target.edgeCorners, vertexCorners: target.vertexCorners)
        return AttributeTransferResult(mesh: mesh, values: channels, unfacing: unfacing, unmatched: unmatched,
                                       sharpEdges: sharp.filter { $0 }.count, creasedEdges: creases.filter { $0 > 0 }.count)
    }

    /// UV at `p` from the plane of source triangle `t`, extended past its edges
    /// so a face corner beyond the chart's border carries on in the same chart.
    func uv(at p: V3, on t: Int) -> V2 {
        let (a, b, c) = tree.corners(t)
        let corners = triangleCorners[t]
        let ab = b - a, ac = c - a, ap = p - a
        let d00 = dot(ab, ab), d01 = dot(ab, ac), d11 = dot(ac, ac), d20 = dot(ap, ab), d21 = dot(ap, ac)
        let det = d00 * d11 - d01 * d01
        let ua = source.uvs[Int(corners.x)], ub = source.uvs[Int(corners.y)], uc = source.uvs[Int(corners.z)]
        guard det > 1e-30 * d00 * d11, det.isFinite else { return ua }
        let v = (d11 * d20 - d01 * d21) / det, w = (d00 * d21 - d01 * d20) / det
        return ua * (1 - v - w) + ub * v + uc * w
    }

    /// A target edge whose ends and middle all lie within a fifth of its
    /// length of a sharp, creased or seam source edge, and which runs along
    /// it, takes that edge's flag, crease and seam.
    func transferEdges(_ sharp: inout [Bool], _ creases: inout [Float], _ seams: inout [Bool]) {
        var segments: [SIMD3<Int32>] = [], owning: [Int] = []
        for e in 0..<source.edgeCount where source.sharp[e] || source.creases[e] > 0 || source.seams[e] {
            let (a, b) = source.edgeVertices(e)
            segments.append(SIMD3(Int32(a), Int32(b), Int32(b)))
            owning.append(e)
        }
        guard !segments.isEmpty else { return }
        let lines = SurfaceTree(positions: source.positions, triangles: segments)
        let target = target, source = source, owners = owning, reach = reach
        let along = cosf(.pi / 9)
        let found = formParallelMap(target.edgeCount, threads: options.threads) { e -> (Bool, Float, Bool)? in
            let (i, j) = target.edgeVertices(e)
            let p = target.positions[i], q = target.positions[j], span = length(q - p)
            guard span > 0 else { return nil }
            let tolerance = min(0.2 * span, reach)
            func near(_ point: V3, _ flag: (Int) -> Bool) -> Int? {
                let hit = lines.closest(to: point, within: tolerance) { flag(owners[$0]) }
                guard let hit else { return nil }
                let (a, b) = source.edgeVertices(owners[hit.triangle])
                let direction = source.positions[b] - source.positions[a]
                guard abs(dot(direction, q - p)) >= along * length(direction) * span else { return nil }
                return owners[hit.triangle]
            }
            func lies(_ flag: (Int) -> Bool) -> Int? {
                guard near(p, flag) != nil, near(q, flag) != nil else { return nil }
                return near((p + q) * 0.5, flag)
            }
            let hard = lies { source.sharp[$0] } != nil
            let crease = lies { source.creases[$0] > 0 }.map { source.creases[$0] } ?? 0
            let cut = lies { source.seams[$0] } != nil
            return hard || crease > 0 || cut ? (hard, crease, cut) : nil
        }
        for (e, value) in found.enumerated() {
            guard let (hard, crease, cut) = value else { continue }
            if hard { sharp[e] = true }
            if crease > 0 { creases[e] = crease }
            if cut { seams[e] = true }
        }
    }
}
