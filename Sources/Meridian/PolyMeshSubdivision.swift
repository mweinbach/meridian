import Foundation

extension PolyMesh {
    /// Catmull-Clark subdivision. Open boundaries and edges with crease 1 use
    /// the cubic B-spline crease rules; a vertex with three or more such edges,
    /// or a corner of a single face, stays put. Fractional creases are
    /// semi-sharp, losing 0.1 per level. Texture coordinates are smoothed with
    /// the same rules inside each UV chart and along chart borders, which act as
    /// creases, so seams never open and chart corners stay fixed.
    public func subdivided(levels: Int) throws -> PolyMesh {
        guard (0...6).contains(levels) else { throw ModelingError("Expected 0...6 subdivision levels") }
        // Level one makes a quad per corner; each later level quadruples them.
        if levels > 0, Double(cornerCount) * 2 * pow(4, Double(levels - 1)) > Double(PolyMesh.maximumTriangles) {
            throw ModelingError("Subdividing \(levels) levels exceeds \(PolyMesh.maximumTriangles) triangles")
        }
        var mesh = self
        for _ in 0..<levels { mesh = try mesh.catmullClark() }
        return mesh
    }

    /// Edge sharpness in subdivision levels; infinite on open boundaries.
    func sharpness(_ e: Int) -> Float {
        isBoundary(edge: e) || creases[e] >= 1 ? .infinity : 10 * creases[e]
    }

    private struct VertexRule {
        enum Kind { case smooth, crease, corner }
        var kind = Kind.smooth
        var weight: Float = 0
        var creased: [Int] = []
    }

    private func vertexRule(_ v: Int) -> VertexRule {
        let around = vertexEdges(v)
        let creased = around.filter { sharpness($0) > 0 }
        var rule = VertexRule(creased: creased)
        if creased.count < 2 { return rule }
        rule.kind = creased.count == 2 && vertexFaces(v).count > 1 ? .crease : .corner
        let values = creased.map(sharpness)
        rule.weight = values.contains(.infinity) ? 1 : min(1, values.reduce(0, +) / Float(values.count))
        return rule
    }

    private func catmullClark() throws -> PolyMesh {
        guard 2 * cornerCount <= Self.maximumTriangles else {
            throw ModelingError("Subdivision would exceed \(Self.maximumTriangles) triangles")
        }
        let facePoints = (0..<faceCount).map(faceCenter)
        let faceUVs = (0..<faceCount).map { f in face(f).reduce(V2.zero) { $0 + uvs[$1] } / Float(face(f).count) }
        var points = [V3](repeating: .zero, count: vertexCount + edgeCount + faceCount)
        let rules = (0..<vertexCount).map(vertexRule)
        for e in 0..<edgeCount {
            let (a, b) = edgeVertices(e), mid = (positions[a] + positions[b]) * 0.5
            let s = sharpness(e)
            if s >= 1 { points[vertexCount + e] = mid; continue }
            let pair = edgeFaces(e)
            let smooth = (positions[a] + positions[b] + facePoints[pair[0]] + facePoints[pair[1]]) * 0.25
            points[vertexCount + e] = mix(smooth, mid, s)
        }
        for v in 0..<vertexCount {
            let rule = rules[v], p = positions[v]
            let around = vertexEdges(v), n = Float(around.count)
            let faces = vertexFaces(v)
            let q = faces.reduce(V3.zero) { $0 + facePoints[$1] } / Float(faces.count)
            let r = around.reduce(V3.zero) { $0 + edgeMidpoint($1) } / n
            let smooth = isBoundary(vertex: v) ? p : (q + 2 * r + (n - 3) * p) / n
            var sharp = p
            if rule.kind == .crease {
                let ends = rule.creased.map { e -> V3 in let (a, b) = edgeVertices(e); return positions[a == v ? b : a] }
                sharp = (ends[0] + 6 * p + ends[1]) / 8
            }
            points[v] = rule.kind == .smooth ? smooth : mix(smooth, sharp, rule.weight)
        }
        for f in 0..<faceCount { points[vertexCount + edgeCount + f] = facePoints[f] }

        // Texture coordinates of every child corner.
        func seam(_ h: Int) -> Bool {
            let t = twins[h]
            return t < 0 || uvs[t] != uvs[next(h)] || uvs[next(t)] != uvs[h]
        }
        func edgeUV(_ h: Int) -> V2 {
            let mid = (uvs[h] + uvs[next(h)]) * 0.5, s = sharpness(edges[h])
            guard !seam(h), s < 1 else { return mid }
            let smooth = (uvs[h] + uvs[next(h)] + faceUVs[cornerFaces[h]] + faceUVs[cornerFaces[twins[h]]]) * 0.25
            return V2.lerp(smooth, mid, s)
        }
        var cornerUVs = uvs
        for v in 0..<vertexCount {
            let fan = outgoing(v), rule = rules[v]
            guard !fan.isEmpty, rule.kind != .corner || rule.weight < 1 else { continue }
            let closed = twins[prev(fan[fan.count - 1])] >= 0
            var breaks = fan.indices.filter { i in i + 1 < fan.count ? uvs[fan[i]] != uvs[fan[i + 1]] : closed && uvs[fan[i]] != uvs[fan[0]] }
            if closed && breaks.isEmpty {
                let uv = uvs[fan[0]], n = Float(fan.count)
                let q = fan.reduce(V2.zero) { $0 + faceUVs[cornerFaces[$1]] } / n
                let r = fan.reduce(V2.zero) { $0 + (uv + uvs[next($1)]) * 0.5 } / n
                let smooth = (q + 2 * r + (n - 3) * uv) / n
                var sharp = uv
                if rule.kind == .crease {
                    let ends = rule.creased.map { e in fan.first { edges[$0] == e }.map { uvs[next($0)] } ?? uv }
                    sharp = (ends[0] + 6 * uv + ends[1]) / 8
                }
                let value = rule.kind == .smooth ? smooth : V2.lerp(smooth, sharp, rule.weight)
                for h in fan { cornerUVs[h] = value }
                continue
            }
            // Open groups between UV breaks or mesh boundaries: crease along their borders.
            if !closed { breaks.append(fan.count - 1) }
            var begin = closed ? (breaks.last! + 1) % fan.count : 0
            for end in breaks {
                var group: [Int] = [], i = begin
                while true {
                    group.append(fan[i])
                    if i == end { break }
                    i = (i + 1) % fan.count
                }
                begin = (end + 1) % fan.count
                guard group.count > 1 else { continue }
                let uv = uvs[group[0]], first = uvs[next(group[0])], last = uvs[prev(group[group.count - 1])]
                let value = (first + 6 * uv + last) / 8
                for h in group { cornerUVs[h] = value }
            }
        }

        var builder = PolyBuilder(positions: points)
        let edgeBase = vertexCount, faceBase = vertexCount + edgeCount
        for f in 0..<faceCount {
            for h in face(f) {
                let p = prev(h)
                builder.face([corners[h], edgeBase + edges[h], faceBase + f, edgeBase + edges[p]],
                             [cornerUVs[h], edgeUV(h), faceUVs[f], edgeUV(p)], part: parts[f])
            }
        }
        for e in 0..<edgeCount where creases[e] > 0 || sharp[e] || seams[e] {
            let (a, b) = edgeVertices(e)
            let value = EdgeFlags(crease: creases[e] >= 1 ? 1 : max(0, creases[e] - 0.1), sharp: sharp[e], seam: seams[e])
            builder.setFlag(a, edgeBase + e, value)
            builder.setFlag(edgeBase + e, b, value)
        }
        var mesh = try builder.build(keepingUnused: true)
        // Named selections: a face's children, and new points whose parents are all selected.
        mesh.groups = groups.map { group in
            func on(_ v: Int) -> Bool { v < group.vertices.count && group.vertices[v] }
            let vertices = (0..<vertexCount).map(on) + (0..<edgeCount).map { e in let (a, b) = edgeVertices(e); return on(a) && on(b) }
                + (0..<faceCount).map { f in face(f).allSatisfy { on(corners[$0]) } }
            let faces = group.faces.map { mask in (0..<faceCount).flatMap { f in [Bool](repeating: f < mask.count && mask[f], count: face(f).count) } }
            return PolyGroup(name: group.name, element: group.element, vertices: vertices, faces: faces)
        }
        return mesh
    }
}
