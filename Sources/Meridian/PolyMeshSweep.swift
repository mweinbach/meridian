import Foundation

/// Rodrigues rotation of `p` about the unit `axis` through the origin.
func rotate(_ p: V3, about axis: V3, angle: Float) -> V3 {
    let c = cosf(angle), s = sinf(angle)
    return p * c + cross(axis, p) * s + axis * (dot(axis, p) * (1 - c))
}

/// The direction of travel and a side direction at each point of `path`. The
/// side is carried from point to point by double reflection, so it never
/// twists about the path. It starts along `side` when given, otherwise along
/// whichever of X and Y is further from the first direction of travel.
func transportedFrames(_ path: [D3], side: D3? = nil, named what: String) throws -> [(D3, D3)] {
    var tangents: [D3] = []
    func unit(_ v: D3) -> D3 { let l = (v * v).sum().squareRoot(); return l > 0 ? v / l : .zero }
    for k in path.indices {
        let t = unit(k == 0 ? path[1] - path[0] : k == path.count - 1 ? path[k] - path[k - 1] : unit(path[k + 1] - path[k]) + unit(path[k] - path[k - 1]))
        guard t != .zero else { throw ModelingError("\(what) has repeated points at \(k)") }
        tangents.append(t)
    }
    // Double-reflection frames carry a reference direction along the path without twisting it.
    let helper = side ?? (abs(tangents[0].x) < 0.6 ? D3(1, 0, 0) : D3(0, 1, 0))
    var r = unit(helper - tangents[0] * (helper * tangents[0]).sum()), frames = [(tangents[0], r)]
    for k in 1..<path.count {
        let v1 = path[k] - path[k - 1], c1 = (v1 * v1).sum()
        let rl = r - v1 * (2 / c1 * (v1 * r).sum()), tl = tangents[k - 1] - v1 * (2 / c1 * (v1 * tangents[k - 1]).sum())
        let v2 = tangents[k] - tl, c2 = (v2 * v2).sum()
        r = c2 > 1e-24 ? rl - v2 * (2 / c2 * (v2 * rl).sum()) : rl
        frames.append((tangents[k], unit(r)))
    }
    return frames
}

extension PolyMesh {
    /// Ring transforms: `spin` turns about `normal` through `pivot`; `extrudeAlong`
    /// follows `path` with a rotation-minimizing frame, twisting by `sweep`
    /// and scaling toward `amount`. Each takes a region centroid and a point.
    private func sweepSteps(_ edit: PolyEdit) throws -> (steps: [(V3, V3) -> V3], closed: Bool) {
        if edit.kind == "spin" || edit.kind == "screw" {
            let axis = normalized(edit.normal ?? V3(0, 1, 0)), pivot = edit.pivot ?? .zero
            let sweep = edit.modifier.sweep ?? 2 * .pi, count = edit.count ?? (edit.kind == "screw" ? 16 : 12)
            guard sweep != 0 else { throw ModelingError("\(edit.kind) sweep must not be zero") }
            // A screw also rises along the axis, `amount` per full turn, so it closes only without rise.
            let rise = edit.kind == "screw" ? edit.amount ?? 0 : 0
            let closed = abs(abs(sweep) - 2 * .pi) < 1e-5 && rise == 0
            let steps = (1...count).map { k -> (V3, V3) -> V3 in
                let angle = sweep * Float(k) / Float(count), lift = axis * (rise * abs(angle) / (2 * .pi))
                return { _, p in pivot + rotate(p - pivot, about: axis, angle: angle) + lift }
            }
            return (steps, closed)
        }
        let path = edit.modifier.path!.map { D3($0) }
        let frames = try transportedFrames(path, named: "extrudeAlong path")
        var length = [0.0]
        for k in 1..<path.count { let d = path[k] - path[k - 1]; length.append(length[k - 1] + (d * d).sum().squareRoot()) }
        let total = max(length.last!, 1e-30), twist = Double(edit.modifier.sweep ?? 0), taper = Double(edit.amount ?? 1)
        guard taper > 0 else { throw ModelingError("extrudeAlong end scale must be positive") }
        let (t0, r0) = frames[0], b0 = D3(t0.y * r0.z - t0.z * r0.y, t0.z * r0.x - t0.x * r0.z, t0.x * r0.y - t0.y * r0.x)
        let steps = (1..<path.count).map { k -> (V3, V3) -> V3 in
            let (t, rk) = frames[k], bk = D3(t.y * rk.z - t.z * rk.y, t.z * rk.x - t.x * rk.z, t.x * rk.y - t.y * rk.x)
            let s = length[k] / total, angle = twist * s, scale = 1 + (taper - 1) * s
            let c = cos(angle), sn = sin(angle)
            return { center, p in
                let d = D3(p - center)
                // Coordinates in the starting frame, twisted about the tangent, then placed in this frame.
                let x = (d * t0).sum(), y = (d * r0).sum(), z = (d * b0).sum()
                let y2 = y * c - z * sn, z2 = y * sn + z * c
                let moved = (t * x + rk * y2 + bk * z2) * scale + path[k] - path[0]
                return center + V3(moved)
            }
        }
        return (steps, false)
    }

    /// Sweep selected face regions through the ring transforms: border
    /// vertices get one copy per step, walls join consecutive rings and the
    /// region itself ends at the last ring. Points a step does not move
    /// (on a spin axis) are shared, so their wall quads become triangles.
    func sweeping(faces chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let (steps, closed) = try sweepSteps(edit)
        let region = regions(chosen, individual: false), n = vertexCount
        guard region.contains(where: { $0 >= 0 }) else { throw ModelingError("\(edit.kind) needs selected faces or open edges") }
        var centers = [D3](repeating: .zero, count: (region.max() ?? 0) + 1), weights = [Double](repeating: 0, count: centers.count)
        for f in 0..<faceCount where region[f] >= 0 { for v in faceVertices(f) { centers[region[f]] += D3(positions[v]); weights[region[f]] += 1 } }
        let center = zip(centers, weights).map { V3($0 / max($1, 1)) }
        if closed, let f = (0..<faceCount).first(where: { region[$0] >= 0 && face($0).contains { isRegionBorder($0, region) && twins[$0] >= 0 } }) {
            throw ModelingError("A full \(edit.kind) meets the faces around region \(region[f]); sweep a separate profile, or less than a full turn")
        }
        var builder = PolyBuilder(self), ring: [Int: [Int]] = [:], travel: [Int: [Float]] = [:]
        func rings(_ r: Int, _ v: Int) -> [Int] {
            if let known = ring[r * n + v] { return known }
            var ids = [v], walked: [Float] = [0], last = positions[v]
            for (k, step) in steps.enumerated() {
                let p = step(center[r], positions[v])
                walked.append(walked[k] + length(p - last))
                last = p
                if closed && k == steps.count - 1 { ids.append(v) }
                else if length(p - positions[v]) <= 1e-6 * max(1, length(positions[v])) && edit.kind != "extrudeAlong" { ids.append(v) }
                else { ids.append(builder.vertex(p)) }
            }
            ring[r * n + v] = ids
            travel[r * n + v] = walked
            return ids
        }
        func emit(_ vs: [Int], _ cs: [V2], part: Int) {
            var v2: [Int] = [], c2: [V2] = []
            for (v, c) in zip(vs, cs) where v2.last != v && !(v2.first == v && v2.count == 3) { v2.append(v); c2.append(c) }
            if v2.count > 1 && v2.first == v2.last { v2.removeLast(); c2.removeLast() }
            if Set(v2).count >= 3 && Set(v2).count == v2.count { builder.face(v2, c2, part: part) }
        }
        // A region touching no other face is a loose profile: it gets a cap at each end, and its
        // faces turn round when the sweep leaves through their back, so the solid faces outward.
        var sheet = [Bool](repeating: true, count: center.count), lead = [Float](repeating: 0, count: center.count)
        for f in 0..<faceCount where region[f] >= 0 {
            let r = region[f], normal = faceArea(vector: f)
            if face(f).contains(where: { twins[$0] >= 0 && region[cornerFaces[twins[$0]]] < 0 }) { sheet[r] = false }
            for v in faceVertices(f) { lead[r] += dot(steps[0](center[r], positions[v]) - positions[v], normal) }
        }
        let flip = (0..<center.count).map { sheet[$0] && lead[$0] < 0 }
        func emit(_ vs: [Int], _ cs: [V2], part: Int, region r: Int) {
            flip[r] ? emit(Array(vs.reversed()), Array(cs.reversed()), part: part) : emit(vs, cs, part: part)
        }
        var moved = [Bool](repeating: false, count: n)
        for f in 0..<faceCount where region[f] >= 0 {
            for h in face(f) where sheet[region[f]] || isRegionBorder(h, region) { _ = rings(region[f], corners[h]); _ = rings(region[f], target(h)) }
        }
        for f in 0..<faceCount {
            let r = region[f]
            guard r >= 0 else { builder.copy(f, of: self); continue }
            for h in face(f) where isRegionBorder(h, region) {
                let a = corners[h], b = target(h), ra = rings(r, a), rb = rings(r, b)
                let ua = uvs[h], ub = uvs[next(h)], d = ub - ua, span = length(positions[b] - positions[a])
                let lift = span > 0 ? V2(d.y, -d.x) / span : .zero
                let ta = travel[r * n + a]!, tb = travel[r * n + b]!
                for k in 1...steps.count {
                    emit([ra[k - 1], rb[k - 1], rb[k], ra[k]], [ua + lift * ta[k - 1], ub + lift * tb[k - 1], ub + lift * tb[k], ua + lift * ta[k]],
                         part: parts[f], region: r)
                }
                builder.inherit(a, b, to: ra[steps.count], rb[steps.count])
            }
            guard !closed else { continue }
            var vs: [Int] = []
            for v in faceVertices(f) {
                if let ids = ring[r * n + v] { vs.append(ids[steps.count]); continue }
                if !moved[v] { builder.positions[v] = steps[steps.count - 1](center[r], positions[v]); moved[v] = true }
                vs.append(v)
            }
            emit(vs, Array(uvs[face(f)]), part: parts[f], region: r)
            if sheet[r] {
                emit(faceVertices(f).map { ring[r * n + $0]![0] }.reversed(), uvs[face(f)].reversed(), part: parts[f], region: r)
            }
        }
        return try builder.build()
    }

    /// Sweep open boundary edges into a surface, one row of quads per step.
    func sweeping(edges chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        guard (0..<edgeCount).allSatisfy({ !chosen[$0] || isBoundary(edge: $0) }) else {
            throw ModelingError("\(edit.kind) of edges needs open boundary edges; select faces instead")
        }
        guard chosen.contains(true) else { throw ModelingError("\(edit.kind) needs selected faces or open edges") }
        let (steps, closed) = try sweepSteps(edit)
        if closed { throw ModelingError("A full spin of open edges meets the faces they bound; spin a separate profile's faces, or less than a full turn") }
        var picked = [Bool](repeating: false, count: vertexCount)
        for e in 0..<edgeCount where chosen[e] { let (a, b) = edgeVertices(e); picked[a] = true; picked[b] = true }
        let center = centroid(picked)
        var builder = PolyBuilder(self, faces: true), ring: [Int: [Int]] = [:]
        func rings(_ v: Int) -> [Int] {
            if let known = ring[v] { return known }
            var ids = [v]
            for step in steps {
                let p = step(center, positions[v])
                ids.append(edit.kind != "extrudeAlong" && length(p - positions[v]) <= 1e-6 * max(1, length(positions[v])) ? v : builder.vertex(p))
            }
            ring[v] = ids
            return ids
        }
        for e in 0..<edgeCount where chosen[e] {
            let h = edgeCorners[e], a = corners[h], b = target(h), ra = rings(a), rb = rings(b)
            let ua = uvs[h], ub = uvs[next(h)], d = ub - ua, span = length(positions[b] - positions[a])
            let lift = span > 0 ? V2(-d.y, d.x) / span : .zero
            var walkedA: Float = 0, walkedB: Float = 0
            for k in 1...steps.count {
                let la = walkedA, lb = walkedB
                walkedA += length(builder.positions[ra[k]] - builder.positions[ra[k - 1]])
                walkedB += length(builder.positions[rb[k]] - builder.positions[rb[k - 1]])
                var vs = [rb[k - 1], ra[k - 1], ra[k], rb[k]], cs = [ub + lift * lb, ua + lift * la, ua + lift * walkedA, ub + lift * walkedB]
                var i = 0
                while i < vs.count && vs.count > 3 {
                    if vs[i] == vs[(i + 1) % vs.count] { vs.remove(at: i); cs.remove(at: i) } else { i += 1 }
                }
                if Set(vs).count == vs.count && vs.count >= 3 { builder.face(vs, cs, part: parts[cornerFaces[h]]) }
            }
            builder.inherit(a, b, to: ra[steps.count], rb[steps.count])
        }
        return try builder.build()
    }
}
