import Foundation

extension PolyMesh {
    /// Merge faces that share a group number (>= 0) into polygons. Edges are
    /// visited in index order; two faces merge across an edge when it is plain
    /// (not sharp or creased), their UVs agree at both ends and the merged
    /// boundary is still one simple loop, so a region with a hole keeps the
    /// few edges that bridge it. Then a vertex in `removable` that is left with
    /// two straight edges, and lies on its faces' UV lines, drops out.
    func mergingGroups(_ group: [Int], removable: [Bool], straightness: Float = 1e-4) throws -> PolyMesh {
        var loops = (0..<faceCount).map { Array(face($0)) }
        var parent = Array(0..<faceCount)
        func find(_ f: Int) -> Int {
            var f = f
            while parent[f] != f { parent[f] = parent[parent[f]]; f = parent[f] }
            return f
        }
        let box = bounds, span = D3(box.high) - D3(box.low)
        let extent2 = max(1e-300, (span * span).sum())
        let scale2 = max(extent2, (D3(box.low) * D3(box.low)).sum(), (D3(box.high) * D3(box.high)).sum())
        func sameUV(_ a: Int, _ b: Int) -> Bool {
            let d = uvs[a] - uvs[b]
            return max(abs(d.x), abs(d.y)) <= 1e-5 * max(1, abs(uvs[a].x), abs(uvs[a].y))
        }
        // A join refused early, because the pieces then touched at a point, can succeed once more of the face has merged.
        var joined = true
        while joined {
            joined = false
            for e in 0..<edgeCount {
                let h = edgeCorners[e], t = twins[h]
                guard t >= 0, !sharp[e], !seams[e], creases[e] == 0 else { continue }
                let f = cornerFaces[h], g = cornerFaces[t]
                guard group[f] >= 0, group[f] == group[g], sameUV(h, next(t)), sameUV(next(h), t) else { continue }
                let rf = find(f), rg = find(g)
                guard rf != rg, let merged = Self.joinLoops(loops[rf], loops[rg], at: h, t, corners: corners) else { continue }
                parent[rg] = rf
                loops[rf] = merged
                loops[rg] = []
                joined = true
            }
        }
        var builder = PolyBuilder(self), drop = [Bool](repeating: false, count: vertexCount)
        if removable.contains(true) {
            // Count the distinct edges still in use around each vertex.
            var neighbors = [[Int]](repeating: [], count: vertexCount)
            for f in 0..<faceCount where find(f) == f {
                let loop = loops[f]
                for (i, h) in loop.enumerated() {
                    let v = corners[h], w = corners[loop[(i + 1) % loop.count]]
                    if !neighbors[v].contains(w) { neighbors[v].append(w) }
                    if !neighbors[w].contains(v) { neighbors[w].append(v) }
                }
            }
            let straight2 = Double(straightness) * Double(straightness), minEdge2 = 1e-14 * extent2
            for v in 0..<vertexCount where removable[v] && neighbors[v].count == 2 {
                let a = D3(positions[neighbors[v][0]]), b = D3(positions[neighbors[v][1]]), p = D3(positions[v])
                let u = p - a, w = b - p, ab = b - a
                let lu2 = (u * u).sum(), lw2 = (w * w).sum()
                let c = D3(u.y * w.z - u.z * w.y, u.z * w.x - u.x * w.z, u.x * w.y - u.y * w.x)
                let c2 = (c * c).sum()
                // Also accept points within Float32 rounding of the segment line so short cut edges agree across scales.
                let straight = c2 <= straight2 * lu2 * lw2 || c2 <= 1e-12 * scale2 * (ab * ab).sum()
                guard lu2 > minEdge2, lw2 > minEdge2, straight, (u * w).sum() > 0,
                      builder.flag(neighbors[v][0], v) == builder.flag(v, neighbors[v][1]) else { continue }
                drop[v] = true
            }
        }
        // A vertex stays wherever any of its faces would collapse or bend its texture line.
        var changed = drop.contains(true)
        while changed {
            changed = false
            for f in 0..<faceCount where find(f) == f {
                let loop = loops[f]
                guard loop.contains(where: { drop[corners[$0]] }) else { continue }
                let kept = loop.filter { !drop[corners[$0]] }.count
                let straightUV = kept > 0 && loop.indices.allSatisfy { i in
                    guard drop[corners[loop[i]]] else { return true }
                    var j = i, k = i
                    repeat { j = (j + loop.count - 1) % loop.count } while drop[corners[loop[j]]]
                    repeat { k = (k + 1) % loop.count } while drop[corners[loop[k]]]
                    let a = D3(positions[corners[loop[j]]]), b = D3(positions[corners[loop[k]]]), p = D3(positions[corners[loop[i]]])
                    let pa = p - a, ba = b - a
                    let s = Float(((pa * pa).sum() / max(1e-300, (ba * ba).sum())).squareRoot())
                    let d = V2.lerp(uvs[loop[j]], uvs[loop[k]], s) - uvs[loop[i]]
                    let e = uvs[loop[k]] - uvs[loop[j]]
                    return max(abs(d.x), abs(d.y)) <= 1e-4 * max(1, abs(e.x), abs(e.y))
                }
                guard kept < 3 || !straightUV else { continue }
                for h in loop where drop[corners[h]] { drop[corners[h]] = false }
                changed = true
            }
        }
        for f in 0..<faceCount where find(f) == f {
            var vs: [Int] = [], cs: [V2] = []
            let loop = loops[f]
            for (i, h) in loop.enumerated() {
                let v = corners[h]
                if drop[v] {
                    let before = corners[loop[(i + loop.count - 1) % loop.count]]
                    var k = (i + 1) % loop.count
                    while drop[corners[loop[k]]] { k = (k + 1) % loop.count }
                    builder.inherit(before, v, to: vs.last ?? before, corners[loop[k]])
                    continue
                }
                vs.append(v)
                cs.append(uvs[h])
            }
            guard vs.count >= 3 else { throw ModelingError("Merging collapsed face \(f)") }
            builder.face(vs, cs, part: parts[f])
        }
        return try builder.build()
    }

    /// Two corner loops joined across the half-edges `h` (in the first) and
    /// its twin `t`, with back-and-forth spurs removed; nil unless the result
    /// is a simple loop of at least three corners.
    static func joinLoops(_ first: [Int], _ second: [Int], at h: Int, _ t: Int, corners: [Int]) -> [Int]? {
        // Corners change as faces merge, so find the shared edge by its vertices.
        let a = corners[h], b = corners[t]
        guard let i = first.indices.first(where: { corners[first[$0]] == a && corners[first[($0 + 1) % first.count]] == b }),
              let j = second.indices.first(where: { corners[second[$0]] == b && corners[second[($0 + 1) % second.count]] == a })
        else { return nil }
        // first: ... h(a) → b ...; second: ... t(b) → a ...
        let fr = Array(first[(i + 1)...] + first[...i])          // starts at b, ends at a
        let gr = Array(second[(j + 1)...] + second[...j])        // starts at a, ends at b
        var loop = fr + gr.dropFirst().dropLast()
        var changed = true
        while changed && loop.count >= 3 {
            changed = false
            for k in loop.indices {
                let n = loop.count, before = loop[(k + n - 1) % n], after = loop[(k + 1) % n]
                if corners[before] == corners[after] {
                    // x, y, x: drop y and one x.
                    let remove = [(k + 1) % n, k].sorted(by: >)
                    for r in remove { loop.remove(at: r) }
                    changed = true
                    break
                }
            }
        }
        guard loop.count >= 3, Set(loop.map { corners[$0] }).count == loop.count else { return nil }
        return loop
    }

    /// Limited dissolve: merge neighboring selected faces of one part whose
    /// normals stay within `angle` of their region's first face, and drop
    /// vertices left on straight edges.
    func dissolvingLimited(_ faces: [Bool], angle: Float) throws -> PolyMesh {
        var group = [Int](repeating: -1, count: faceCount)
        let limit = cos(Double(angle)), normals = (0..<faceCount).map(faceNormalDouble)
        for seed in 0..<faceCount where faces[seed] && group[seed] < 0 {
            group[seed] = seed
            var stack = [seed]
            while let f = stack.popLast() {
                for h in face(f) where twins[h] >= 0 {
                    let g = cornerFaces[twins[h]]
                    guard faces[g], group[g] < 0, parts[g] == parts[seed], (normals[g] * normals[seed]).sum() >= limit,
                          (normals[g] * normals[f]).sum() >= limit else { continue }
                    group[g] = seed
                    stack.append(g)
                }
            }
        }
        var removable = [Bool](repeating: false, count: vertexCount)
        for v in 0..<vertexCount { removable[v] = !vertexFaces(v).isEmpty && vertexFaces(v).allSatisfy { faces[$0] } }
        return try mergingGroups(group, removable: removable, straightness: sinf(max(angle, 1e-4)))
    }
}
