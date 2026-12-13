import Foundation

extension PolyMesh {
    /// Insert `cuts` evenly spaced vertices on each selected edge; touching faces gain corners.
    func splittingEdges(_ chosen: [Bool], cuts: Int) throws -> PolyMesh {
        var builder = PolyBuilder(self), inserted = EdgeInsertions(edges: edgeCount)
        let ts = (1...cuts).map { Float($0) / Float(cuts + 1) }
        for e in 0..<edgeCount where chosen[e] { inserted.insert(ts, on: e, of: self, into: &builder) }
        for f in 0..<faceCount {
            let polygon = expanded(f, inserted)
            builder.face(polygon.vertices, polygon.uvs, part: parts[f])
        }
        return try builder.build()
    }

    /// Cut `count` loops through the quad rings of the selected edges. `amount`
    /// slides the cuts toward one side of the ring (-1...1), measured from the
    /// side that holds each seed edge's first vertex.
    func loopCut(_ seeds: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let cuts = edit.count ?? 1, slide = edit.amount ?? 0
        let ring = rings(PolySelection(.edge, seeds)).mask
        var side = [Int](repeating: -1, count: edgeCount), strip = [Int](repeating: -1, count: faceCount)
        var queue: [Int] = []
        for e in 0..<edgeCount where seeds[e] && side[e] < 0 {
            side[e] = edgeVertices(e).0
            queue.append(e)
            var head = queue.count - 1
            while head < queue.count {
                let e = queue[head]
                head += 1
                for h in [edgeCorners[e], twins[edgeCorners[e]]] where h >= 0 {
                    let f = cornerFaces[h]
                    guard face(f).count == 4, strip[f] < 0 else { continue }
                    let o = next(next(h))
                    guard ring[edges[o]] else { continue }
                    if ring[edges[next(h)]] { throw ModelingError("Loop cuts cross in face \(f)") }
                    strip[f] = h
                    // The vertex beside this edge's side vertex stays on the same side.
                    let s = side[e] == corners[h] ? target(o) : corners[o]
                    if side[edges[o]] < 0 {
                        side[edges[o]] = s
                        queue.append(edges[o])
                    }
                }
            }
        }
        var ts = (1...cuts).map { Float($0) / Float(cuts + 1) }
        let shift = slide * (slide > 0 ? 1 - ts[cuts - 1] : ts[0])
        ts = ts.map { $0 + shift }
        var builder = PolyBuilder(self), inserted = EdgeInsertions(edges: edgeCount)
        for e in 0..<edgeCount where side[e] >= 0 {
            let forward = side[e] == edgeVertices(e).0
            inserted.insert(forward ? ts : ts.map { 1 - $0 }, on: e, of: self, into: &builder)
        }
        for f in 0..<faceCount {
            let polygon = expanded(f, inserted)
            guard strip[f] >= 0 else { builder.face(polygon.vertices, polygon.uvs, part: parts[f]); continue }
            // Rotate so the strip's first ring edge leaves corner 0.
            let start = strip[f] - faceStart[f], m = polygon.vertices.count
            let first = polygon.corner[start], third = polygon.corner[(start + 2) % 4]
            func at(_ i: Int) -> Int { (first + i) % m }
            let opposite = (third - first + m) % m
            for j in 0...cuts {
                let ids = [at(j), at(j + 1), at(opposite + cuts - j), at(opposite + cuts + 1 - j)]
                builder.face(ids.map { polygon.vertices[$0] }, ids.map { polygon.uvs[$0] }, part: parts[f])
            }
        }
        return try builder.build()
    }

    /// Cut selected faces with the plane through `point` along `normal`.
    /// `above` and `below` keep one side of the cut faces; `fill` caps the
    /// open loops that lie on the plane.
    func bisecting(_ faces: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let origin = edit.point ?? .zero, n = normalized(edit.normal!)
        let (low, high) = bounds, epsilon = 1e-6 * max(1, length(high - low))
        var distance = positions.map { dot($0 - origin, n) }
        for v in distance.indices where abs(distance[v]) <= epsilon { distance[v] = 0 }
        var builder = PolyBuilder(self), inserted = EdgeInsertions(edges: edgeCount)
        for e in 0..<edgeCount where edgeFaces(e).contains(where: { faces[$0] }) {
            let (a, b) = edgeVertices(e), da = distance[a], db = distance[b]
            if (da < 0 && db > 0) || (da > 0 && db < 0) {
                inserted.insert([da / (da - db)], on: e, of: self, into: &builder)
            }
        }
        var side = distance + [Float](repeating: 0, count: builder.positions.count - vertexCount)
        let keep = edit.kind == "knife" ? "split" : edit.mode ?? "split"
        for f in 0..<faceCount {
            let polygon = expanded(f, inserted)
            var pieces = [(polygon.vertices, polygon.uvs)]
            if faces[f] {
                let direction = cross(n, faceNormal(f))
                var k = 0
                while k < pieces.count {
                    let (vs, cs) = pieces[k]
                    let on = vs.indices.filter { side[vs[$0]] == 0 }
                        .sorted { dot(builder.positions[vs[$0]], direction) < dot(builder.positions[vs[$1]], direction) }
                    let pair = stride(from: 0, to: on.count - 1, by: 2).map { (on[$0], on[$0 + 1]) }.first { i, j in
                        let gap = (j - i + vs.count) % vs.count
                        return gap > 1 && gap < vs.count - 1
                    }
                    guard let (i, j) = pair else { k += 1; continue }
                    let (a, b) = (min(i, j), max(i, j))
                    pieces[k] = (Array(vs[a...b]), Array(cs[a...b]))
                    pieces.append((Array(vs[b...] + vs[...a]), Array(cs[b...] + cs[...a])))
                }
            }
            for (vs, cs) in pieces {
                if faces[f] && keep != "split" {
                    let values = vs.map { side[$0] }
                    if keep == "above" ? values.allSatisfy({ $0 <= 0 }) : values.allSatisfy({ $0 >= 0 }) { continue }
                }
                builder.face(vs, cs, part: parts[f])
            }
        }
        side += [Float](repeating: 0, count: max(0, builder.positions.count - side.count))
        var result = try builder.build(keepingUnused: true, splittingFans: true)
        if edit.fill == true {
            let flat = (0..<result.vertexCount).map { $0 < side.count && side[$0] == 0 }
            let loops = result.boundaryLoops().filter { $0.allSatisfy { flat[result.corners[$0]] } }
            result = try result.filling(loops: loops)
        }
        return try PolyBuilder(result, faces: true).build()
    }
}
