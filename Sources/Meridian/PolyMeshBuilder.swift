import Foundation

struct EdgeKey: Hashable {
    let a, b: Int
    init(_ a: Int, _ b: Int) { (self.a, self.b) = a < b ? (a, b) : (b, a) }
}

struct EdgeFlags: Equatable {
    var crease: Float = 0
    var sharp = false
    /// A texture seam: where unwrapping cuts by default.
    var seam = false
    var isPlain: Bool { crease == 0 && !sharp && !seam }

    func merged(with other: EdgeFlags) -> EdgeFlags {
        EdgeFlags(crease: max(crease, other.crease), sharp: sharp || other.sharp, seam: seam || other.seam)
    }
}

/// Collects polygons for a new `PolyMesh`. Edge attributes are keyed by vertex
/// pair, so an edit only restates the edges it creates or splits. Dictionaries
/// are only probed, never iterated into output, which keeps results bitwise stable.
struct PolyBuilder {
    var positions: [V3]
    var corners: [Int] = []
    var uvs: [V2] = []
    var faceStart = [0]
    var parts: [Int] = []
    var flags: [EdgeKey: EdgeFlags] = [:]
    /// Saved selections and normal weighting of the source mesh, and the source face of each face (-1 when new).
    var groups: [PolyGroup] = []
    var weighting: PolyNormalWeighting?
    var sources: [Int] = []

    static func valid(_ p: V3) -> Bool { abs(p.x) <= 1e6 && abs(p.y) <= 1e6 && abs(p.z) <= 1e6 }

    init(positions: [V3]) { self.positions = positions }

    /// Start from the mesh's vertices and edge attributes, optionally with all its faces.
    init(_ mesh: PolyMesh, faces: Bool = false) {
        positions = mesh.positions
        groups = mesh.groups
        weighting = mesh.normalWeighting
        for e in 0..<mesh.edgeCount where mesh.creases[e] != 0 || mesh.sharp[e] || mesh.seams[e] {
            let (a, b) = mesh.edgeVertices(e)
            flags[EdgeKey(a, b)] = mesh.edgeFlags(e)
        }
        if faces {
            corners = mesh.corners
            uvs = mesh.uvs
            faceStart = mesh.faceStart
            parts = mesh.parts
            sources = Array(0..<mesh.faceCount)
        }
    }

    var faceCount: Int { parts.count }

    mutating func vertex(_ p: V3) -> Int {
        positions.append(p)
        return positions.count - 1
    }

    mutating func face(_ vertices: [Int], _ corners: [V2], part: Int) {
        self.corners.append(contentsOf: vertices)
        uvs.append(contentsOf: corners)
        faceStart.append(self.corners.count)
        parts.append(part)
        sources.append(-1)
    }

    /// Copy face `f` of a mesh, optionally remapping vertices and reversing it.
    mutating func copy(_ f: Int, of mesh: PolyMesh, reversed: Bool = false, map: (Int) -> Int = { $0 }) {
        var vs = mesh.face(f).map { map(mesh.corners[$0]) }, cs = Array(mesh.uvs[mesh.face(f)])
        if reversed {
            vs.reverse()
            cs.reverse()
        }
        face(vs, cs, part: mesh.parts[f])
        sources[sources.count - 1] = f
    }

    mutating func addChecked(_ vertices: [Int], _ corners: [V2], part: Int) throws {
        guard vertices.count >= 3 else { throw ModelingError("Face \(faceCount) has fewer than three corners") }
        guard (0...65535).contains(part) else { throw ModelingError("Face \(faceCount) part must be 0...65535") }
        for v in vertices where !positions.indices.contains(v) {
            throw ModelingError("Face \(faceCount) uses missing vertex \(v)")
        }
        face(vertices, corners, part: part)
    }

    func flag(_ a: Int, _ b: Int) -> EdgeFlags { flags[EdgeKey(a, b)] ?? EdgeFlags() }

    mutating func setFlag(_ a: Int, _ b: Int, _ value: EdgeFlags) {
        flags[EdgeKey(a, b)] = value.isPlain ? nil : value
    }

    mutating func mergeFlag(_ a: Int, _ b: Int, _ value: EdgeFlags) {
        guard !value.isPlain else { return }
        let key = EdgeKey(a, b)
        flags[key] = flags[key].map { $0.merged(with: value) } ?? value
    }

    /// Carry an edge's crease and sharpness to a piece of it.
    mutating func inherit(_ a: Int, _ b: Int, to c: Int, _ d: Int) {
        let value = flag(a, b)
        if !value.isPlain { setFlag(c, d, value) }
    }

    func corner(_ f: Int, _ i: Int) -> Int { corners[faceStart[f] + i] }

    /// Validate and index. `splittingFans` repairs bowtie vertices by giving each
    /// separate fan its own vertex; edges shared by more than two faces, or by two
    /// faces winding the same way, always fail with the offending faces named.
    func build(keepingUnused: Bool = false, splittingFans: Bool = false) throws -> PolyMesh {
        guard positions.allSatisfy(Self.valid) else {
            throw ModelingError("Positions must be finite and within ±1000000 meters")
        }
        guard uvs.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 1e6 && abs($0.y) <= 1e6 }) else {
            throw ModelingError("UVs must be finite and within ±1000000")
        }
        guard corners.count - 2 * faceCount <= PolyMesh.maximumTriangles else {
            throw ModelingError("Polygon mesh exceeds \(PolyMesh.maximumTriangles) triangles")
        }
        var cornerFaces = [Int](repeating: 0, count: corners.count)
        for f in 0..<faceCount {
            let range = faceStart[f]..<faceStart[f + 1]
            guard range.count >= 3 else { throw ModelingError("Face \(f) has fewer than three corners") }
            for h in range {
                cornerFaces[h] = f
                for k in (h + 1)..<range.upperBound where corners[k] == corners[h] {
                    throw ModelingError("Face \(f) visits vertex \(corners[h]) twice")
                }
            }
        }
        var corners = self.corners, positions = self.positions, flags = self.flags, vertexMap: [Int]?
        if !keepingUnused {
            var map = [Int](repeating: -1, count: positions.count)
            for v in corners { map[v] = 0 }
            var count = 0
            for v in map.indices where map[v] == 0 {
                map[v] = count
                positions[count] = positions[v]
                count += 1
            }
            if count < positions.count {
                vertexMap = map
                positions.removeLast(positions.count - count)
                for h in corners.indices { corners[h] = map[corners[h]] }
                var moved: [EdgeKey: EdgeFlags] = [:]
                for (key, value) in flags where map[key.a] >= 0 && map[key.b] >= 0 {
                    moved[EdgeKey(map[key.a], map[key.b])] = value
                }
                flags = moved
            }
        }
        func next(_ h: Int) -> Int { h + 1 == faceStart[cornerFaces[h] + 1] ? faceStart[cornerFaces[h]] : h + 1 }
        func prev(_ h: Int) -> Int { h == faceStart[cornerFaces[h]] ? faceStart[cornerFaces[h] + 1] - 1 : h - 1 }
        let n = positions.count
        var directed: [Int: Int] = [:]
        directed.reserveCapacity(corners.count)
        for h in corners.indices {
            let key = corners[h] * n + corners[next(h)]
            if let other = directed.updateValue(h, forKey: key) {
                throw ModelingError("Edge \(corners[h])-\(corners[next(h)]) at \(positions[corners[h]]) is used in the same direction by faces \(cornerFaces[other]) and \(cornerFaces[h]): inconsistent winding or more than two faces on one edge")
            }
        }
        var twins = [Int](repeating: -1, count: corners.count)
        for h in corners.indices { twins[h] = directed[corners[next(h)] * n + corners[h]] ?? -1 }

        // Fans: rotate by crossing the edge before each outgoing corner.
        var vertexCorners = [Int](repeating: -1, count: n), fan = [Int](repeating: -1, count: corners.count)
        var outgoing = [[Int]](repeating: [], count: n)
        for h in corners.indices { outgoing[corners[h]].append(h) }
        var splits: [(vertex: Int, corners: [Int])] = []
        for v in 0..<n where !outgoing[v].isEmpty {
            var fans = 0
            for seed in outgoing[v] where fan[seed] < 0 {
                var start = seed
                while twins[start] >= 0 {
                    let back = next(twins[start])
                    if back == seed { break }
                    start = back
                }
                var members = [Int](), h = start
                repeat {
                    fan[h] = fans
                    members.append(h)
                    h = twins[prev(h)]
                } while h >= 0 && h != start
                if fans == 0 { vertexCorners[v] = start }
                else if splittingFans { splits.append((v, members)) }
                else {
                    throw ModelingError("Vertex \(v) at \(positions[v]) joins separate fans of faces (non-manifold)")
                }
                fans += 1
            }
        }
        if !splits.isEmpty {
            var copy = self
            copy.positions = positions
            copy.corners = corners
            copy.flags = flags
            copy.groups = groups.map { group in
                var moved = group
                moved.vertices = [Bool](repeating: false, count: positions.count)
                for (v, on) in group.vertices.enumerated() where on && v < self.positions.count {
                    let w = vertexMap.map { $0[v] } ?? v
                    if w >= 0 { moved.vertices[w] = true }
                }
                return moved
            }
            for (v, members) in splits {
                let clone = copy.vertex(positions[v])
                for g in copy.groups.indices where copy.groups[g].vertices[v] {
                    copy.groups[g].vertices += [Bool](repeating: false, count: clone + 1 - copy.groups[g].vertices.count)
                    copy.groups[g].vertices[clone] = true
                }
                for h in members {
                    copy.corners[h] = clone
                    let a = corners[next(h)], b = corners[prev(h)]
                    copy.inherit(v, a, to: clone, copy.corners[next(h)])
                    copy.inherit(v, b, to: clone, copy.corners[prev(h)])
                }
            }
            return try copy.build(keepingUnused: true)
        }
        var edges = [Int](repeating: -1, count: corners.count), edgeCorners: [Int] = []
        var creases: [Float] = [], sharp: [Bool] = [], seams: [Bool] = []
        for h in corners.indices where edges[h] < 0 {
            edges[h] = edgeCorners.count
            if twins[h] >= 0 { edges[twins[h]] = edgeCorners.count }
            edgeCorners.append(h)
            let value = flags[EdgeKey(corners[h], corners[next(h)])] ?? EdgeFlags()
            creases.append(value.crease)
            sharp.append(value.sharp)
            seams.append(value.seam)
        }
        var mesh = PolyMesh(positions: positions, faceStart: faceStart, corners: corners, uvs: uvs, parts: parts,
                            creases: creases, sharp: sharp, seams: seams, twins: twins, cornerFaces: cornerFaces, edges: edges,
                            edgeCorners: edgeCorners, vertexCorners: vertexCorners)
        mesh.normalWeighting = weighting
        if !groups.isEmpty { mesh.groups = carried(to: mesh, vertexMap: vertexMap) }
        return mesh
    }
}
