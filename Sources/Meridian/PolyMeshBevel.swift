import Foundation

/// A superellipse arc from `a` to `b` around the corner `v`, affinely mapped:
/// profile 0 is the straight chamfer, 0.5 a circular fillet, toward 1 the corner.
func bevelProfile(_ a: V3, _ b: V3, corner v: V3, step j: Int, of n: Int, profile: Float) -> V3 {
    let r = 1 / (1 - min(profile, 0.99)), phi = Float.pi / 2 * (1 - Float(j) / Float(n))
    let x = 1 - powf(max(0, cosf(phi)), 2 / r), y = 1 - powf(max(0, sinf(phi)), 2 / r)
    return v + (a - v) * x + (b - v) * y
}

extension PolyMesh {
    /// Replace selected interior edges with strips `amount` wide (default
    /// 0.1 m) of `count` segments shaped by `profile`. Each face slides its
    /// corners off the beveled edges within its own plane; where three or more
    /// strips meet, the hole is capped with one polygon. Edges that were sharp
    /// keep hard borders on a single-segment chamfer.
    func bevelingEdges(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let width = edit.amount ?? 0.1, segments = edit.count ?? 1, profile = edit.profile ?? 0.5
        guard width > 0 else { throw ModelingError("Bevel width must be positive") }
        for e in 0..<edgeCount where chosen[e] && isBoundary(edge: e) {
            throw ModelingError("Bevel needs interior edges; edge \(e) is open")
        }
        func endpoint(_ e: Int, _ v: Int) -> Int { 2 * e + (edgeVertices(e).0 == v ? 0 : 1) }
        func unit(_ h: Int, toward w: Int) -> V3 { normalized(positions[w] - positions[corners[h]]) }
        func sine(_ h: Int) -> Float { max(0.05, sinf(cornerAngle(h))) }
        var builder = PolyBuilder(self)
        var slid = [Int: Int](), replace = [[Int]](repeating: [], count: cornerCount)
        var corner = [[V2]](repeating: [], count: cornerCount)
        let touched = (0..<vertexCount).map { v in vertexEdges(v).contains { chosen[$0] } }
        // One point per unbeveled edge beside a strip, at the mean of the distances its faces ask for.
        for v in 0..<vertexCount where touched[v] {
            var wanted: [Int: [Float]] = [:]
            for h in outgoing(v) {
                let out = edges[h], into = edges[prev(h)]
                if chosen[out] && !chosen[into] { wanted[into, default: []].append(width / sine(h)) }
                if chosen[into] && !chosen[out] { wanted[out, default: []].append(width / sine(h)) }
            }
            for e in vertexEdges(v) {
                guard let ds = wanted[e] else { continue }
                let (a, b) = edgeVertices(e), other = a == v ? b : a
                let d = min(ds.reduce(0, +) / Float(ds.count), 0.45 * edgeLength(e))
                let p = builder.vertex(positions[v] + normalized(positions[other] - positions[v]) * d)
                slid[endpoint(e, v)] = p
                builder.inherit(v, other, to: p, other)
            }
            for h in outgoing(v) {
                let out = edges[h], into = edges[prev(h)], f = cornerFaces[h]
                if chosen[out] && chosen[into] {
                    let bisector = normalized(unit(h, toward: target(h)) + unit(h, toward: corners[prev(h)]))
                    replace[h] = [builder.vertex(positions[v] + bisector * (width / max(0.05, sinf(cornerAngle(h) / 2))))]
                } else if chosen[into] {
                    replace[h] = [slid[endpoint(out, v)] ?? v]
                } else if chosen[out] {
                    replace[h] = [slid[endpoint(into, v)] ?? v]
                } else {
                    let before = slid[endpoint(into, v)], after = slid[endpoint(out, v)]
                    replace[h] = before == nil && after == nil ? [v] : [before ?? v, after ?? v]
                }
                corner[h] = replace[h].map { $0 == v ? uvs[h] : uv(in: f, at: builder.positions[$0]) }
            }
        }
        for f in 0..<faceCount {
            var vs: [Int] = [], cs: [V2] = []
            for h in face(f) {
                if replace[h].isEmpty { vs.append(corners[h]); cs.append(uvs[h]) }
                else { vs += replace[h]; cs += corner[h] }
            }
            builder.face(vs, cs, part: parts[f])
        }
        // Strips, with profile rows shared by the caps.
        var rows: [Int: [Int]] = [:]
        for e in 0..<edgeCount where chosen[e] {
            let h = edgeCorners[e], t = twins[h], a = corners[h], b = target(h)
            let left = (replace[h].last!, replace[next(h)].first!), right = (replace[next(t)].first!, replace[t].last!)
            let uvLeft = (corner[h].last!, corner[next(h)].first!), uvRight = (corner[next(t)].first!, corner[t].last!)
            func row(_ start: Int, _ end: Int, _ v: Int) -> [Int] {
                [start] + (1..<max(1, segments)).map { j in
                    builder.vertex(bevelProfile(builder.positions[start], builder.positions[end], corner: positions[v],
                                                step: j, of: segments, profile: profile))
                } + [end]
            }
            let ra = row(left.0, right.0, a), rb = row(left.1, right.1, b)
            rows[2 * e] = ra
            rows[2 * e + 1] = rb
            for j in 0..<segments {
                let s0 = Float(j) / Float(segments), s1 = Float(j + 1) / Float(segments)
                builder.face([rb[j], ra[j], ra[j + 1], rb[j + 1]],
                             [V2.lerp(uvLeft.1, uvRight.1, s0), V2.lerp(uvLeft.0, uvRight.0, s0),
                              V2.lerp(uvLeft.0, uvRight.0, s1), V2.lerp(uvLeft.1, uvRight.1, s1)], part: parts[cornerFaces[h]])
            }
            if sharp[e] && segments == 1 {
                builder.setFlag(ra[0], rb[0], EdgeFlags(sharp: true))
                builder.setFlag(ra[1], rb[1], EdgeFlags(sharp: true))
            }
        }
        // Caps: walk each interior fan, reversing every face's new corners and
        // threading the strip rows between them.
        for v in 0..<vertexCount where touched[v] && !isBoundary(vertex: v) {
            let fan = outgoing(v)
            var loop: [Int] = [], cs: [V2] = []
            for (i, h) in fan.enumerated() {
                loop += replace[h].reversed()
                cs += corner[h].reversed()
                let e = edges[fan[(i + 1) % fan.count]]
                guard chosen[e], let row = rows[endpoint(e, v)], segments > 1 else { continue }
                let inner = Array(row[1..<segments]), fromLeft = cornerFaces[h] == cornerFaces[edgeCorners[e]]
                loop += fromLeft ? inner : inner.reversed()
                cs += [V2](repeating: corner[h].first!, count: inner.count)
            }
            var vs: [Int] = [], uv: [V2] = []
            for (i, p) in loop.enumerated() where vs.last != p && !(i == loop.count - 1 && p == vs.first) {
                vs.append(p)
                uv.append(cs[i])
            }
            if vs.count >= 3 { builder.face(vs, uv, part: parts[cornerFaces[fan[0]]]) }
        }
        return try builder.build(splittingFans: true)
    }

    /// Cut selected vertices off: points `amount` along every edge (at most
    /// 45% of it), each face corner rounded through `count` segments of
    /// `profile`, and the interior hole capped with one polygon.
    func bevelingVertices(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let width = edit.amount ?? 0.1, segments = edit.count ?? 1, profile = edit.profile ?? 0.5
        guard width > 0 else { throw ModelingError("Bevel width must be positive") }
        var builder = PolyBuilder(self), on = [Int: Int](), replace = [[Int]](repeating: [], count: cornerCount)
        var corner = [[V2]](repeating: [], count: cornerCount)
        for v in 0..<vertexCount where chosen[v] {
            for e in vertexEdges(v) {
                let (a, b) = edgeVertices(e), other = a == v ? b : a
                let p = builder.vertex(positions[v] + normalized(positions[other] - positions[v]) * min(width, 0.45 * edgeLength(e)))
                on[e * 2 + (a == v ? 0 : 1)] = p
                builder.inherit(v, other, to: p, other)
            }
            for h in outgoing(v) {
                let into = edges[prev(h)], out = edges[h]
                let a = on[into * 2 + (edgeVertices(into).0 == v ? 0 : 1)]!, b = on[out * 2 + (edgeVertices(out).0 == v ? 0 : 1)]!
                replace[h] = [a] + (1..<segments).map { j in
                    builder.vertex(bevelProfile(builder.positions[a], builder.positions[b], corner: positions[v],
                                                step: j, of: segments, profile: profile))
                } + [b]
                corner[h] = replace[h].map { uv(in: cornerFaces[h], at: builder.positions[$0]) }
            }
        }
        for f in 0..<faceCount {
            var vs: [Int] = [], cs: [V2] = []
            for h in face(f) {
                if replace[h].isEmpty { vs.append(corners[h]); cs.append(uvs[h]) }
                else { vs += replace[h]; cs += corner[h] }
            }
            builder.face(vs, cs, part: parts[f])
        }
        for v in 0..<vertexCount where chosen[v] && !isBoundary(vertex: v) {
            var vs: [Int] = [], cs: [V2] = []
            for h in outgoing(v) {
                for (p, uv) in zip(replace[h].reversed(), corner[h].reversed()) where vs.last != p {
                    vs.append(p)
                    cs.append(uv)
                }
            }
            if vs.first == vs.last { vs.removeLast(); cs.removeLast() }
            builder.face(vs, cs, part: parts[cornerFaces[vertexCorners[v]]])
        }
        return try builder.build(splittingFans: true)
    }
}
