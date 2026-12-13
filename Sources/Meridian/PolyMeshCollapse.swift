import Foundation

extension PolyMesh {
    /// On a mesh of triangles, fold each `removable` point that sits on a
    /// straight border between groups into a neighbor along that border.
    /// The fans around it are planar pieces of one source face, so the
    /// collapse only reshapes them; it is skipped where any triangle would
    /// turn over or thin to nothing, or an edge would gain a third face.
    /// Returns the mesh and each face's group. Holes in a merged face are
    /// then bridged between the faces' own corners instead of cut points.
    func collapsingStraightPoints(_ group: [Int], removable: [Bool]) throws -> (mesh: PolyMesh, group: [Int]) {
        guard removable.contains(true), (0..<faceCount).allSatisfy({ face($0).count == 3 }) else { return (self, group) }
        var tri = (0..<faceCount).map { faceVertices($0) }, cuv = (0..<faceCount).map { Array(uvs[face($0)]) }
        var alive = [Bool](repeating: true, count: faceCount)
        var around = [[Int]](repeating: [], count: vertexCount)
        var directed: [Int: Int] = [:]
        let n = vertexCount
        for f in tri.indices { for i in 0..<3 { around[tri[f][i]].append(f); directed[tri[f][i] * n + tri[f][(i + 1) % 3]] = f } }
        var builder = PolyBuilder(self)
        let extent = max(1e-9, length(bounds.high - bounds.low))
        func area(_ t: [Int]) -> V3 { cross(positions[t[1]] - positions[t[0]], positions[t[2]] - positions[t[0]]) }
        func faces(_ a: Int, _ b: Int) -> [Int] { around[a].filter { alive[$0] && tri[$0].contains(b) } }
        func uvOf(_ v: Int, in f: Int) -> V2 { cuv[f][tri[f].firstIndex(of: v)!] }
        func isOutline(_ a: Int, _ b: Int) -> Bool {
            let pair = faces(a, b)
            guard pair.count == 2 else { return true }
            let (f, g) = (pair[0], pair[1])
            if group[f] != group[g] || !builder.flag(a, b).isPlain { return true }
            let d = uvOf(a, in: f) - uvOf(a, in: g), e = uvOf(b, in: f) - uvOf(b, in: g)
            return max(abs(d.x), abs(d.y), abs(e.x), abs(e.y)) > 1e-5
        }
        var changed = true
        while changed {
            changed = false
            for v in 0..<n where removable[v] {
                let fan = around[v].filter { alive[$0] }
                guard !fan.isEmpty else { continue }
                var neighbors: [Int] = []
                for f in fan { for w in tri[f] where w != v && !neighbors.contains(w) { neighbors.append(w) } }
                let border = neighbors.filter { isOutline(v, $0) }.sorted()
                guard border.count == 2, builder.flag(v, border[0]) == builder.flag(v, border[1]) else { continue }
                let p = positions[v], u = p - positions[border[0]], w = positions[border[1]] - p
                guard length(cross(u, w)) <= 1e-5 * length(u) * length(w), dot(u, w) > 0 else { continue }
                for target in border {
                    let dying = faces(v, target)
                    var reshaped: [(Int, [Int], [V2])] = [], valid = true
                    for f in fan where !dying.contains(f) {
                        let k = tri[f].firstIndex(of: v)!
                        var t = tri[f], c = cuv[f]
                        t[k] = target
                        guard let source = dying.first(where: { group[$0] == group[f] }) ?? dying.first else { valid = false; break }
                        c[k] = uvOf(target, in: source)
                        let before = area(tri[f]), after = area(t)
                        guard dot(before, after) > 0, length(after) > 1e-12 * extent * extent else { valid = false; break }
                        for i in 0..<3 where t[i] == target || t[(i + 1) % 3] == target {
                            if let other = directed[t[i] * n + t[(i + 1) % 3]], alive[other], other != f, !dying.contains(other) { valid = false }
                        }
                        reshaped.append((f, t, c))
                    }
                    guard valid else { continue }
                    for f in fan { for i in 0..<3 { directed[tri[f][i] * n + tri[f][(i + 1) % 3]] = nil } }
                    for f in dying { alive[f] = false }
                    for w in neighbors where w != target { builder.inherit(v, w, to: target, w) }
                    for (f, t, c) in reshaped {
                        tri[f] = t
                        cuv[f] = c
                        around[target].append(f)
                        for i in 0..<3 { directed[t[i] * n + t[(i + 1) % 3]] = f }
                    }
                    around[v] = []
                    changed = true
                    break
                }
            }
        }
        var kept: [Int] = []
        for f in tri.indices where alive[f] {
            builder.face(tri[f], cuv[f], part: parts[f])
            kept.append(group[f])
        }
        return (try builder.build(), kept)
    }
}
