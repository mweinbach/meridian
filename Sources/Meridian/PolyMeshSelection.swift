import Foundation

public enum PolyElement: String, Codable, Sendable, CaseIterable {
    case vertex, edge, face
}

/// A resolved set of vertices, edges or faces of one mesh.
public struct PolySelection: Sendable, Equatable {
    public let element: PolyElement
    public internal(set) var mask: [Bool]
    public var indices: [Int] { mask.indices.filter { mask[$0] } }
    public var count: Int { mask.reduce(0) { $1 ? $0 + 1 : $0 } }
    public var isEmpty: Bool { !mask.contains(true) }

    public init(_ element: PolyElement, _ mask: [Bool]) {
        self.element = element
        self.mask = mask
    }
}

extension PolyMesh {
    public func count(of element: PolyElement) -> Int {
        switch element {
        case .vertex: vertexCount
        case .edge: edgeCount
        case .face: faceCount
        }
    }

    /// Element position: vertex, edge midpoint or face centroid.
    public func position(of element: PolyElement, _ i: Int) -> V3 {
        switch element {
        case .vertex: positions[i]
        case .edge: edgeMidpoint(i)
        case .face: faceCenter(i)
        }
    }

    func selection(_ element: PolyElement, where test: (Int) -> Bool) -> PolySelection {
        PolySelection(element, (0..<count(of: element)).map(test))
    }

    /// Element conversion as in common modeling tools: raising (vertex to edge
    /// or face, edge to face) needs every vertex or edge selected; lowering
    /// takes every vertex or edge of the selection.
    public func converting(_ s: PolySelection, to element: PolyElement) -> PolySelection {
        if s.element == element { return s }
        switch (s.element, element) {
        case (.vertex, .edge):
            return selection(.edge) { let (a, b) = edgeVertices($0); return s.mask[a] && s.mask[b] }
        case (.vertex, .face):
            return selection(.face) { face($0).allSatisfy { s.mask[corners[$0]] } }
        case (.edge, .face):
            return selection(.face) { face($0).allSatisfy { s.mask[edges[$0]] } }
        case (.edge, .vertex):
            var mask = [Bool](repeating: false, count: vertexCount)
            for e in s.indices {
                let (a, b) = edgeVertices(e)
                mask[a] = true
                mask[b] = true
            }
            return PolySelection(.vertex, mask)
        case (.face, .vertex), (.face, .edge):
            var mask = [Bool](repeating: false, count: count(of: element))
            for f in s.indices { for h in face(f) { mask[element == .vertex ? corners[h] : edges[h]] = true } }
            return PolySelection(element, mask)
        default:
            return s
        }
    }

    /// One ring of growth through shared vertices, then back to the element.
    func grown(_ s: PolySelection) -> PolySelection {
        let vertices = converting(s, to: .vertex)
        var mask = vertices.mask
        for v in vertices.indices { for w in neighbors(v) { mask[w] = true } }
        if s.element == .face {
            // Faces touching the selection, as a face-mode grow does.
            return selection(.face) { face($0).contains { vertices.mask[corners[$0]] } }
        }
        return converting(PolySelection(.vertex, mask), to: s.element)
    }

    /// Drop elements on the selection's border.
    func shrunk(_ s: PolySelection) -> PolySelection {
        switch s.element {
        case .face:
            let keep = (0..<vertexCount).map { v in
                vertexFaces(v).allSatisfy { s.mask[$0] }
            }
            return PolySelection(.face, s.mask.indices.map { f in s.mask[f] && face(f).allSatisfy { keep[corners[$0]] } })
        default:
            let vertices = converting(s, to: .vertex)
            let keep = (0..<vertexCount).map { v in
                vertices.mask[v] && neighbors(v).allSatisfy { vertices.mask[$0] }
            }
            var result = converting(PolySelection(.vertex, keep), to: s.element)
            for i in result.mask.indices where !s.mask[i] { result.mask[i] = false }
            return result
        }
    }

    /// Everything edge-connected to the selection.
    func linked(_ s: PolySelection) -> PolySelection {
        let shell = shells()
        var hit = Set<Int>()
        let seeds = converting(s, to: .face)
        for f in seeds.indices { hit.insert(shell[f]) }
        if s.element != .face {
            for v in converting(s, to: .vertex).indices { for f in vertexFaces(v) { hit.insert(shell[f]) } }
        }
        let faces = PolySelection(.face, shell.map { hit.contains($0) })
        return s.element == .face ? faces : converting(converting(faces, to: .vertex), to: s.element)
    }

    func valence(_ v: Int) -> Int { vertexEdges(v).count }

    /// Edge loops: straight through four-edge vertices, around open boundaries.
    func loops(_ seeds: PolySelection) -> PolySelection {
        var mask = [Bool](repeating: false, count: edgeCount)
        for e in seeds.indices where !mask[e] {
            mask[e] = true
            let h = edgeCorners[e]
            for start in [h, twins[h] >= 0 ? twins[h] : -1] where start >= 0 {
                var h = start
                while true {
                    let v = target(h)
                    var step: Int
                    if twins[h] < 0 {
                        step = next(h)
                        while twins[step] >= 0 { step = next(twins[step]) }
                    } else {
                        guard valence(v) == 4, !isBoundary(vertex: v) else { break }
                        step = next(twins[next(h)])
                    }
                    if mask[edges[step]] { break }
                    mask[edges[step]] = true
                    h = step
                }
            }
        }
        return PolySelection(.edge, mask)
    }

    /// Edge rings: across opposite sides of quads until a non-quad or a boundary.
    func rings(_ seeds: PolySelection) -> PolySelection {
        var mask = [Bool](repeating: false, count: edgeCount)
        for e in seeds.indices {
            mask[e] = true
            for start in [edgeCorners[e], twins[edgeCorners[e]]] where start >= 0 {
                var h = start
                while face(cornerFaces[h]).count == 4 {
                    let opposite = next(next(h))
                    if mask[edges[opposite]] { break }
                    mask[edges[opposite]] = true
                    h = twins[opposite]
                    if h < 0 { break }
                }
            }
        }
        return PolySelection(.edge, mask)
    }

    /// Flood across edges whose faces bend less than `angle`.
    func coplanar(_ seeds: PolySelection, angle: Float) -> PolySelection {
        var mask = seeds.mask, stack = seeds.indices
        let limit = cosf(angle)
        while let f = stack.popLast() {
            for h in face(f) where twins[h] >= 0 {
                let g = cornerFaces[twins[h]]
                if !mask[g] && dot(faceNormal(f), faceNormal(g)) >= limit {
                    mask[g] = true
                    stack.append(g)
                }
            }
        }
        return PolySelection(.face, mask)
    }
}
