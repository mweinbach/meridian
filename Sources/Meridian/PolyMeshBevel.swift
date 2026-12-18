import Foundation

/// A superellipse arc from `a` to `b` around the corner `v`, affinely mapped:
/// profile 0 is the straight chamfer, 0.5 a circular fillet, toward 1 the corner.
func bevelProfile(_ a: V3, _ b: V3, corner v: V3, step j: Int, of n: Int, profile: Float) -> V3 {
    let r = 1 / (1 - min(profile, 0.99)), phi = Float.pi / 2 * (1 - Float(j) / Float(n))
    let x = 1 - powf(max(0, cosf(phi)), 2 / r), y = 1 - powf(max(0, sinf(phi)), 2 / r)
    return v + (a - v) * x + (b - v) * y
}

private enum CapPatch {
    case polygon([Int])
    case fan(pole: Int, vs: [Int], poleAtStart: Bool)
    case triangles([(Int, Int, Int)])
}

/// Newell area vector in double precision shifted to the first vertex,
/// avoiding cancellation on small bevels far from the origin.
private func polygonAreaVector(_ positions: [V3], _ indices: [Int]) -> V3 {
    guard indices.count >= 3 else { return .zero }
    let origin = D3(positions[indices[0]])
    var sum = D3.zero
    for i in indices.indices {
        let a = D3(positions[indices[i]]) - origin
        let b = D3(positions[indices[(i + 1) % indices.count]]) - origin
        sum += D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }
    return V3(sum * 0.5)
}

/// Assign each triangle of a triangulated cap a sector from the boundary edges
/// so every sector stays connected across internal triangles of the dual tree.
private func assignTriangleSectors(_ tris: [(Int, Int, Int)], outer: [EdgeKey: Int]) -> [Int] {
    let count = tris.count
    let edgesOf = tris.map { [EdgeKey($0.0, $0.1), EdgeKey($0.1, $0.2), EdgeKey($0.2, $0.0)] }
    var owners: [EdgeKey: [Int]] = [:]
    for t in 0..<count { for key in edgesOf[t] { owners[key, default: []].append(t) } }
    var neighbors = [[Int]](repeating: [], count: count)
    for t in 0..<count {
        for key in edgesOf[t] {
            if let list = owners[key], list.count == 2 {
                neighbors[t].append(list[0] == t ? list[1] : list[0])
            }
        }
    }
    func subtreeSectors(from start: Int, blocked: Int) -> Set<Int> {
        var seen: Set<Int> = [blocked, start], stack = [start], found: Set<Int> = []
        while let cur = stack.popLast() {
            for key in edgesOf[cur] { if let s = outer[key] { found.insert(s) } }
            for nxt in neighbors[cur] where seen.insert(nxt).inserted { stack.append(nxt) }
        }
        return found
    }
    var result = [Int](repeating: 0, count: count)
    for t in 0..<count {
        if let first = edgesOf[t].compactMap({ outer[$0] }).min() {
            result[t] = first
            continue
        }
        var branchCount: [Int: Int] = [:], best = Int.max
        for nxt in neighbors[t] {
            for s in subtreeSectors(from: nxt, blocked: t) {
                branchCount[s, default: 0] += 1
                if s < best { best = s }
            }
        }
        result[t] = branchCount.filter { $0.value >= 2 }.keys.min() ?? (best == .max ? 0 : best)
    }
    return result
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
        func markSeam(_ a: Int, _ b: Int) {
            var value = builder.flag(a, b)
            value.seam = true
            builder.setFlag(a, b, value)
        }
        func markSharp(_ a: Int, _ b: Int) {
            var value = builder.flag(a, b)
            value.sharp = true
            builder.setFlag(a, b, value)
        }
        var slid = [Int: Int](), replace = [[Int]](repeating: [], count: cornerCount)
        var corner = [[V2]](repeating: [], count: cornerCount)
        let touched = (0..<vertexCount).map { v in vertexEdges(v).contains { chosen[$0] } }
        for v in 0..<vertexCount where touched[v] && !isBoundary(vertex: v) && outgoing(v).count < 3 {
            throw ModelingError("Bevel needs at least three faces around interior vertex \(v)")
        }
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
            }
            for h in outgoing(v) {
                let out = edges[h], into = edges[prev(h)], f = cornerFaces[h]
                if chosen[out] && chosen[into] {
                    let outDir = unit(h, toward: target(h)), inDir = unit(h, toward: corners[prev(h)])
                    let sum = outDir + inDir
                    let bisector = length(sum) > 1e-4 ? normalized(sum) : normalized(cross(faceNormal(f), outDir))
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
        // Preserve attributes on unbeveled edges shortened at one or both ends.
        // Keep sharpness on the short sub-segment back to a retained endpoint so
        // shading never smooths across a hard rim into a bevel end-cap.
        for e in 0..<edgeCount where !chosen[e] {
            let (a, b) = edgeVertices(e)
            let na = slid[endpoint(e, a)] ?? a, nb = slid[endpoint(e, b)] ?? b
            if na != a || nb != b { builder.inherit(a, b, to: na, nb) }
            if sharp[e] {
                if na != a { markSharp(a, na) }
                if nb != b { markSharp(nb, b) }
            }
        }
        for f in 0..<faceCount {
            var vs: [Int] = [], cs: [V2] = []
            for h in face(f) {
                if replace[h].isEmpty { vs.append(corners[h]); cs.append(uvs[h]) }
                else { vs += replace[h]; cs += corner[h] }
            }
            builder.face(vs, cs, part: parts[f])
            builder.sources[builder.faceCount - 1] = f
        }
        // Both ends of a side slide inward. Past the middle the face turns inside out.
        for h in 0..<cornerCount where !replace[h].isEmpty && !replace[next(h)].isEmpty {
            let a = positions[corners[h]], b = positions[target(h)], span = length(b - a)
            let left = dot(builder.positions[replace[next(h)].first!] - builder.positions[replace[h].last!], normalized(b - a))
            if left < -1e-4 * span {
                let limit = width * span / (span - left)
                throw ModelingError("Bevel \(width) m is too wide for a side \(span) m long. Use at most \(limit) m, or select fewer edges")
            }
        }
        // A bisector vertex on a narrow triangle can cross the shortened opposite side without failing the side projection.
        for f in 0..<faceCount where face(f).contains(where: { !replace[$0].isEmpty }) {
            let old = faceArea(vector: f), oldMag = length(old)
            guard oldMag > 0 else { continue }
            let new = polygonAreaVector(builder.positions, Array(builder.corners[builder.faceStart[f]..<builder.faceStart[f + 1]]))
            if dot(new, old) < -1e-6 * oldMag * oldMag {
                throw ModelingError("Bevel \(width) m is too wide for face \(f). Use a smaller amount, or select fewer edges")
            }
        }
        // Strips, with profile rows shared by the caps.
        var rows: [Int: [Int]] = [:], made: [EdgeKey: [Int]] = [:]
        for e in 0..<edgeCount where chosen[e] {
            let h = edgeCorners[e], t = twins[h], a = corners[h], b = target(h)
            let left = (replace[h].last!, replace[next(h)].first!), right = (replace[next(t)].first!, replace[t].last!)
            let uvLeft = (corner[h].last!, corner[next(h)].first!), uvRight = (corner[next(t)].first!, corner[t].last!)
            // Two strips whose ends run between the same pair of points share that row.
            func row(_ start: Int, _ end: Int, _ v: Int) -> [Int] {
                if let shared = made[EdgeKey(start, end)] { return shared.first == start ? shared : shared.reversed() }
                let row = [start] + (1..<max(1, segments)).map { j in
                    builder.vertex(bevelProfile(builder.positions[start], builder.positions[end], corner: positions[v],
                                                step: j, of: segments, profile: profile))
                } + [end]
                made[EdgeKey(start, end)] = row
                return row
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
            let split = segments / 2
            if sharp[e] && segments == 1 {
                markSharp(ra[0], rb[0])
                markSharp(ra[1], rb[1])
            }
            if seams[e] { markSeam(ra[split], rb[split]) }
        }
        // Caps: walk each interior fan, reversing every face's new corners and
        // threading the strip rows between them.
        var capLoops: [Int: [CapPatch]] = [:]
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
            for (p, c) in zip(loop, cs) {
                // Walking out along a shared row and straight back encloses nothing.
                if vs.last == p {
                    if p == v { uv[uv.count - 1] = c }
                    continue
                }
                if vs.count >= 2 && vs[vs.count - 2] == p { vs.removeLast(); uv.removeLast(); continue }
                vs.append(p)
                uv.append(c)
            }
            while vs.count >= 3 && (vs.first == vs.last || vs[1] == vs.last || vs.first == vs[vs.count - 2]) {
                if vs.first == vs.last { vs.removeLast(); uv.removeLast() }
                else if vs[1] == vs.last { vs.removeFirst(); uv.removeFirst() }
                else { vs.removeLast(); uv.removeLast() }
            }
            guard vs.count >= 3 else { continue }
            // Gaps of three or more unbeveled spokes keep `v` in the mesh between bevel clusters,
            // pinching the hole into separate simple petals that share only `v`.
            let visits = vs.indices.filter { vs[$0] == v }
            let petals: [(vs: [Int], uv: [V2], hasOrigin: Bool)]
            if visits.isEmpty {
                petals = [(vs, uv, false)]
            } else {
                petals = visits.indices.map { k in
                    let start = visits[k], end = visits[(k + 1) % visits.count]
                    var subV: [Int] = [], subU: [V2] = []
                    var i = start
                    repeat {
                        subV.append(vs[i])
                        subU.append(uv[i])
                        i = (i + 1) % vs.count
                    } while i != end
                    return (subV, subU, true)
                }
            }
            let surface = vertexNormal(v), part = parts[cornerFaces[fan[0]]]
            var patches: [CapPatch] = []
            for petal in petals where petal.vs.count >= 3 {
                patches.append(cap(&builder, petal.vs, petal.uv, around: positions[v], surface: surface,
                                   profile: profile, part: part, pinFirst: petal.hasOrigin))
            }
            if !patches.isEmpty { capLoops[v] = patches }
        }
        if seams.contains(true) {
            carryBevelSeams(&builder, touched: touched, chosen: chosen, replace: replace, rows: rows,
                            segments: segments, split: segments / 2, capLoops: capLoops)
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
        for e in 0..<edgeCount {
            let (a, b) = edgeVertices(e)
            let na = on[e * 2] ?? a, nb = on[e * 2 + 1] ?? b
            if na != a || nb != b { builder.inherit(a, b, to: na, nb) }
        }
        for f in 0..<faceCount {
            var vs: [Int] = [], cs: [V2] = []
            for h in face(f) {
                if replace[h].isEmpty { vs.append(corners[h]); cs.append(uvs[h]) }
                else { vs += replace[h]; cs += corner[h] }
            }
            builder.face(vs, cs, part: parts[f])
            builder.sources[builder.faceCount - 1] = f
        }
        var capLoops: [Int: [CapPatch]] = [:]
        for v in 0..<vertexCount where chosen[v] && !isBoundary(vertex: v) {
            var vs: [Int] = [], cs: [V2] = []
            for h in outgoing(v) {
                for (p, uv) in zip(replace[h].reversed(), corner[h].reversed()) where vs.last != p {
                    vs.append(p)
                    cs.append(uv)
                }
            }
            if vs.first == vs.last { vs.removeLast(); cs.removeLast() }
            guard vs.count >= 3 else { continue }
            let patch = cap(&builder, vs, cs, around: positions[v], surface: vertexNormal(v),
                            profile: profile, part: parts[cornerFaces[vertexCorners[v]]], pinFirst: false)
            capLoops[v] = [patch]
        }
        if seams.contains(true) {
            carryBevelSeams(&builder, touched: chosen, chosen: [Bool](repeating: false, count: edgeCount),
                            replace: replace, rows: [:], segments: segments, split: segments / 2, capLoops: capLoops)
        }
        return try builder.build(splittingFans: true)
    }

    /// Connect seam chains across each beveled corner by partitioning the
    /// vertex's face fan into local sectors separated by input seams, assigning
    /// each strip sub-quad and cap face a sector, and marking every shared edge
    /// whose two sides belong to different sectors.
    private func carryBevelSeams(_ builder: inout PolyBuilder, touched: [Bool], chosen: [Bool], replace: [[Int]],
                                 rows: [Int: [Int]], segments: Int, split: Int,
                                 capLoops: [Int: [CapPatch]]) {
        func markSeam(_ a: Int, _ b: Int) {
            var value = builder.flag(a, b)
            value.seam = true
            builder.setFlag(a, b, value)
        }
        for v in 0..<vertexCount where touched[v] {
            let fan = outgoing(v)
            guard !fan.isEmpty else { continue }
            let boundary = isBoundary(vertex: v)
            var sectorOfFace: [Int: Int] = [:], sectorCount = 1
            if boundary {
                guard fan.dropFirst().contains(where: { seams[edges[$0]] }) else { continue }
                var s = 0
                for (i, h) in fan.enumerated() {
                    if i > 0 && seams[edges[h]] { s += 1 }
                    sectorOfFace[cornerFaces[h]] = s
                }
                sectorCount = s + 1
            } else {
                guard fan.filter({ seams[edges[$0]] }).count >= 2 else { continue }
                let start = fan.indices.first { seams[edges[fan[$0]]] }!
                var s = 0
                for k in 0..<fan.count {
                    let h = fan[(start + k) % fan.count]
                    if k > 0 && seams[edges[h]] { s += 1 }
                    sectorOfFace[cornerFaces[h]] = s
                }
                sectorCount = s + 1
            }
            var sides: [EdgeKey: [Int]] = [:], order: [EdgeKey] = []
            func attach(_ u: Int, _ w: Int, _ sector: Int) {
                guard u != w else { return }
                let key = EdgeKey(u, w)
                if sides[key] == nil { order.append(key) }
                sides[key, default: []].append(sector)
            }
            for h in fan {
                let rep = replace[h], s = sectorOfFace[cornerFaces[h]]!
                guard rep.count >= 2 else { continue }
                for k in 0..<(rep.count - 1) { attach(rep[k], rep[k + 1], s) }
            }
            for e in vertexEdges(v) where chosen[e] {
                let slot = 2 * e + (edgeVertices(e).0 == v ? 0 : 1)
                guard let row = rows[slot] else { continue }
                let eh = edgeCorners[e], et = twins[eh]
                let leftSec = sectorOfFace[cornerFaces[eh]]!, rightSec = sectorOfFace[cornerFaces[et]]!
                let cut = seams[e]
                for j in 0..<segments { attach(row[j], row[j + 1], (!cut || j < split) ? leftSec : rightSec) }
            }
            for patch in capLoops[v] ?? [] {
                switch patch {
                case .polygon(let vs):
                    let n = vs.count
                    guard n >= 3 else { continue }
                    var counts = [Int](repeating: 0, count: sectorCount)
                    for k in 0..<n {
                        if let s = sides[EdgeKey(vs[k], vs[(k + 1) % n])]?.first { counts[s] += 1 }
                    }
                    let owner = counts.indices.max { counts[$0] < counts[$1] || (counts[$0] == counts[$1] && $0 > $1) } ?? 0
                    for k in 0..<n { attach(vs[k], vs[(k + 1) % n], owner) }
                case .fan(let pole, let vs, let poleAtStart):
                    let n = vs.count
                    guard n >= 3 else { continue }
                    let range = poleAtStart ? 1..<(n - 1) : 0..<n
                    for k in range {
                        let a = vs[k], b = vs[(k + 1) % n]
                        guard let s = sides[EdgeKey(a, b)]?.first else { continue }
                        attach(a, b, s)
                        attach(pole, a, s)
                        attach(pole, b, s)
                    }
                case .triangles(let tris):
                    guard !tris.isEmpty else { continue }
                    var outer: [EdgeKey: Int] = [:]
                    for (a, b, c) in tris {
                        for key in [EdgeKey(a, b), EdgeKey(b, c), EdgeKey(c, a)] {
                            if let s = sides[key]?.first { outer[key] = s }
                        }
                    }
                    for (tri, s) in zip(tris, assignTriangleSectors(tris, outer: outer)) {
                        attach(tri.0, tri.1, s)
                        attach(tri.1, tri.2, s)
                        attach(tri.2, tri.0, s)
                    }
                }
            }
            for key in order {
                if let list = sides[key], list.count >= 2, list.contains(where: { $0 != list[0] }) {
                    markSeam(key.a, key.b)
                }
            }
        }
    }

    /// One polygon when the hole is flat and convex in its own plane; otherwise
    /// a non-folding fan (pinned to `vs[0]` when the original vertex stays on the
    /// loop, or around a pole lifted from the centroid or projected corner toward
    /// the old corner), falling back to planar ear-clipping for non-star loops.
    private func cap(_ builder: inout PolyBuilder, _ vs: [Int], _ cs: [V2], around v: V3, surface: V3,
                     profile: Float, part: Int, pinFirst: Bool) -> CapPatch {
        let ps = vs.map { builder.positions[$0] }, n = ps.count
        let centroid = ps.reduce(V3.zero, +) / Float(n)
        let normal = normalized(polygonAreaVector(ps, Array(0..<n)))
        let extent = ps.map { length($0 - centroid) }.max() ?? 0
        let flat = ps.allSatisfy { abs(dot($0 - centroid, normal)) <= 1e-4 * extent }
        let convex = (0..<n).allSatisfy { i in
            dot(cross(ps[i] - ps[(i + n - 1) % n], ps[(i + 1) % n] - ps[i]), normal) >= -1e-7 * extent * extent
        }
        guard n > 3, !(flat && convex) else {
            builder.face(vs, cs, part: part)
            return .polygon(vs)
        }
        let ref = normal == .zero ? surface : normal
        let checkSurface = surface != .zero && (normal == .zero || dot(normal, surface) > 0.02)
        let areaEps = 1e-12 * Double(extent * extent)
        func fits(_ center: V3, _ range: Range<Int>, against axis: V3, tolerance: Double = 1e-5) -> Bool {
            guard axis != .zero else { return true }
            let c = D3(center), r = D3(axis)
            for i in range {
                let a = D3(ps[i]) - c, b = D3(ps[(i + 1) % n]) - c
                let nrm = D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
                let area = (nrm * nrm).sum().squareRoot()
                guard area > areaEps else { continue }
                if (nrm * r).sum() <= tolerance * area { return false }
            }
            return true
        }
        // When the original vertex stays on the loop (index 0), fanning directly from it
        // preserves the vertex fan's orientation — including on steep cones where an uneven
        // boundary loop's Newell normal tilts away from valid faces on the opposite side.
        if pinFirst {
            let ok = checkSurface ? fits(ps[0], 1..<(n - 1), against: surface, tolerance: -1e-5)
                                  : fits(ps[0], 1..<(n - 1), against: ref)
            if ok {
                for i in 1..<(n - 1) {
                    builder.face([vs[0], vs[i], vs[i + 1]], [cs[0], cs[i], cs[i + 1]], part: part)
                }
                return .fan(pole: vs[0], vs: vs, poleAtStart: true)
            }
        }
        let mid = bevelProfile(V3(1, 0, 0), V3(0, 1, 0), corner: .zero, step: 1, of: 2, profile: profile)
        let bulge = max(0, 1 - mid.x - mid.y)
        let fromCentroid = centroid + (v - centroid) * bulge
        if !pinFirst {
            var candidates = [fromCentroid]
            if checkSurface {
                let projected = v - surface * dot(v - centroid, surface)
                candidates.append(projected + (v - projected) * bulge)
            }
            if normal != .zero {
                let projected = v - normal * dot(v - centroid, normal)
                candidates.append(projected + (v - projected) * bulge)
            }
            candidates.append(v)
            let checks: [(V3) -> Bool] = checkSurface ? [
                { fits($0, 0..<n, against: ref) && fits($0, 0..<n, against: surface, tolerance: -1e-5) },
                { fits($0, 0..<n, against: surface, tolerance: -1e-5) },
                { fits($0, 0..<n, against: ref) },
            ] : [
                { fits($0, 0..<n, against: ref) },
            ]
            for accept in checks {
                if let chosen = candidates.first(where: accept) {
                    let pole = builder.vertex(chosen)
                    let uv = cs.reduce(V2.zero, +) / Float(n)
                    for i in 0..<n { builder.face([pole, vs[i], vs[(i + 1) % n]], [uv, cs[i], cs[(i + 1) % n]], part: part) }
                    return .fan(pole: pole, vs: vs, poleAtStart: false)
                }
            }
        }
        for axis in (checkSurface ? [surface, ref] : [ref]) where axis != .zero {
            let helper = abs(axis.x) < 0.6 ? V3(1, 0, 0) : V3(0, 1, 0)
            let uAxis = normalized(cross(helper, axis))
            let u = D3(uAxis), w = D3(cross(axis, uAxis)), origin = D3(centroid)
            var polygon = (0..<n).map { i -> ProjectedCorner in
                let d = D3(ps[i]) - origin
                return ProjectedCorner(x: (d * u).sum(), y: (d * w).sum(), index: UInt32(i))
            }
            var indices: [UInt32] = []
            if (try? ProjectedCorner.triangulate(&polygon, into: &indices)) != nil, indices.count == 3 * (n - 2) {
                var tris: [(Int, Int, Int)] = []
                tris.reserveCapacity(n - 2)
                for k in stride(from: 0, to: indices.count, by: 3) {
                    let a = Int(indices[k]), b = Int(indices[k + 1]), c = Int(indices[k + 2])
                    builder.face([vs[a], vs[b], vs[c]], [cs[a], cs[b], cs[c]], part: part)
                    tris.append((vs[a], vs[b], vs[c]))
                }
                return .triangles(tris)
            }
        }
        if pinFirst {
            for i in 1..<(n - 1) {
                builder.face([vs[0], vs[i], vs[i + 1]], [cs[0], cs[i], cs[i + 1]], part: part)
            }
            return .fan(pole: vs[0], vs: vs, poleAtStart: true)
        }
        let pole = builder.vertex(fromCentroid)
        let uv = cs.reduce(V2.zero, +) / Float(n)
        for i in 0..<n { builder.face([pole, vs[i], vs[(i + 1) % n]], [uv, cs[i], cs[(i + 1) % n]], part: part) }
        return .fan(pole: pole, vs: vs, poleAtStart: false)
    }
}
