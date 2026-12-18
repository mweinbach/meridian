import Foundation

/// One piece of surface being laid flat: its points, triangles over them and the
/// undistorted shape of each triangle. Points are corners joined where the surface is
/// joined, so a seam that ends inside the piece opens up without separating it.
struct UVPatch {
    /// The corners behind each point and the corner that speaks for it.
    var members: [[Int]] = []
    var triangles: [Int32] = []
    /// Each triangle laid flat at its true size: first corner at the origin, second on +X.
    var rest: [(D2, D2, D2)] = []
    var area: [Double] = []
    var fixed: [Bool] = []

    var count: Int { members.count }
}

extension PolyMesh {
    /// Points and triangles of the given faces, joining corners across the half-edge
    /// pairs `joined` accepts. Faces are visited in order, so numbering is stable.
    func patch(_ faces: [Int], triangles tc: [Int], joined: (Int, Int) -> Bool) -> (UVPatch, point: [Int: Int]) {
        var inside = Set(faces), sets = MeshRepairSets(count: cornerCount)
        for f in faces {
            for h in face(f) {
                let t = twins[h]
                guard t >= 0, inside.contains(cornerFaces[t]), joined(h, t) else { continue }
                sets.union(h, next(t))
                sets.union(next(h), t)
            }
        }
        inside.removeAll()
        var patch = UVPatch(), point: [Int: Int] = [:], byRoot: [Int: Int] = [:]
        for f in faces {
            for h in face(f) {
                let root = sets.find(h)
                if let known = byRoot[root] { patch.members[known].append(h); point[h] = known }
                else {
                    byRoot[root] = patch.count
                    point[h] = patch.count
                    patch.members.append([h])
                }
            }
            for t in (faceStart[f] - 2 * f)..<(faceStart[f + 1] - 2 * (f + 1)) {
                let k = (0..<3).map { tc[3 * t + $0] }
                patch.triangles += k.map { Int32(point[$0]!) }
                let a = d3(corners[k[0]]), u = d3(corners[k[1]]) - a, v = d3(corners[k[2]]) - a
                let span = (u * u).sum().squareRoot(), cross = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
                let doubled = (cross * cross).sum().squareRoot()
                patch.area.append(doubled / 2)
                patch.rest.append(span > 0 ? (.zero, D2(span, 0), D2((u * v).sum() / span, doubled / span)) : (.zero, .zero, .zero))
            }
        }
        patch.fixed = [Bool](repeating: false, count: patch.count)
        return (patch, point)
    }

    /// Unwrap the chosen faces alone. Charts are cut at marked seams and at the edge of
    /// the choice; mode `charts` (the default when no edge is marked) also cuts where
    /// faces turn away from a chart's common facing. A chart with two or more pinned vertices is solved conformally with
    /// those held; one with fewer is unwrapped freely, at the texel density its faces had,
    /// centered where they were and with a lone pin put back in its place. Choosing every
    /// face with no pins packs the result into the unit square instead.
    func unwrappingUV(_ faces: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let chosen = (0..<faceCount).filter { faces[$0] }
        guard !chosen.isEmpty else { throw ModelingError("uvUnwrap selects no faces") }
        let pinned = try edit.uv.pins.map { try converting(select($0), to: .vertex).mask } ?? [Bool](repeating: false, count: vertexCount)
        let tc = triangleCorners()
        // Charts: chosen faces joined across uncut edges.
        var sets = MeshRepairSets(count: faceCount)
        for f in chosen {
            for h in face(f) where twins[h] >= 0 && faces[cornerFaces[twins[h]]] && !seams[edges[h]] { sets.union(f, cornerFaces[twins[h]]) }
        }
        var charts: [[Int]] = [], chartOf: [Int: Int] = [:]
        for f in chosen {
            let root = sets.find(f)
            if let c = chartOf[root] { charts[c].append(f) } else {
                chartOf[root] = charts.count
                charts.append([f])
            }
        }
        var surface = 0.0, texture = 0.0
        for f in chosen { surface += Double(faceArea(f)); texture += abs(uvArea(f)) }
        if texture == 0 {
            var outsideSurface = 0.0
            for f in 0..<faceCount where !faces[f] { outsideSurface += Double(faceArea(f)); texture += abs(uvArea(f)) }
            surface = outsideSurface
        }
        let density = texture > 0 && surface > 0 ? (texture / surface).squareRoot() : 1 / max(1e-30, Double(area).squareRoot())
        let packing = chosen.count == faceCount && !pinned.contains(true)
        // Without marked seams, charts grow by facing as `unwrap` does by default.
        let mode = edit.mode ?? (seams.contains(true) ? "seams" : "charts")
        let grow = mode == "charts", organic = mode == "organic"
        let totalChosenArea = chosen.reduce(0.0) { $0 + Double(faceArea($1)) }
        var out = uvs, split = [Bool](repeating: false, count: faceCount), triangleUV = [V2?](repeating: nil, count: tc.count)
        var islands: [[Int]] = []
        for chart in charts {
            var (patch, point) = patch(chart, triangles: tc) { h, _ in !seams[edges[h]] }
            var pins: [Int] = []
            for i in 0..<patch.count where pinned[corners[patch.members[i][0]]] {
                patch.fixed[i] = true
                pins.append(i)
            }
            let start = patch.members.map { D2(Double(uvs[$0[0]].x), Double(uvs[$0[0]].y)) }
            var oldSign = 0.0
            for f in chart { oldSign += uvArea(f) }
            if pins.count >= 2, var solved = conformal(patch, holding: start, mirrored: oldSign < 0), Self.unfolded(patch, solved, sign: oldSign < 0 ? -1 : 1) {
                if (edit.count ?? 0) > 0 { relaxSymmetric(patch, &solved, sign: oldSign < 0 ? -1 : 1, scale: 1, iterations: edit.count!) }
                for i in 0..<patch.count { for h in patch.members[i] { out[h] = V2(Float(solved[i].x), Float(solved[i].y)) } }
                islands.append(chart)
                continue
            }
            if organic {
                let laid = try unwrapOrganic(chart, triangles: tc, relaxIterations: edit.count ?? 0, totalArea: totalChosenArea)
                let placed = laid.uvs
                var a = D2(repeating: .infinity), b = -a, c = a, d = -a
                for f in chart { for h in face(f) { a = pointwiseMin(a, D2(uvs[h])); b = pointwiseMax(b, D2(uvs[h])) } }
                for p in placed { c = pointwiseMin(c, p * density); d = pointwiseMax(d, p * density) }
                let target = oldSign != 0 ? (a + b) / 2 : D2(0.5, 0.5)
                let shift = target - (c + d) / 2
                var t = 0
                for f in chart {
                    for tri in (faceStart[f] - 2 * f)..<(faceStart[f + 1] - 2 * (f + 1)) {
                        for k in 0..<3 {
                            let h = tc[3 * tri + k], p = placed[3 * t + k] * density + shift
                            out[h] = V2(Float(p.x), Float(p.y))
                        }
                        t += 1
                    }
                }
                islands.append(chart)
                continue
            }
            // Free: the existing unwrapper, which halves a chart that cannot lie flat as cut.
            var seamPairs: [SIMD2<UInt32>] = []
            for f in chart {
                for h in face(f) where seams[edges[h]] && twins[h] > h && chartOf[sets.find(cornerFaces[twins[h]])] == chartOf[sets.find(f)] {
                    seamPairs.append(SIMD2(UInt32(point[h]!), UInt32(point[next(h)]!)))
                }
            }
            let flatMesh = Mesh(vertices: patch.members.map { Vertex(position: positions[corners[$0[0]]], normal: V3(0, 1, 0), uv: .zero) },
                                indices: patch.triangles.map { UInt32($0) })
            let laid: MeshUnwrapResult
            do {
                // Facing charts are chosen per polygon here; the unwrapper then only halves what stays too stretched.
                if grow { seamPairs += try facingSeams(chart, flatMesh, seamPairs, point: point) }
                laid = try flatMesh.uvUnwrapped(MeshUnwrapOptions(method: grow ? .charts : .seams, seams: seamPairs, angle: grow ? 180 : 60,
                                                                  relaxIterations: 0, margin: 0))
            } catch { throw ModelingError("uvUnwrap chart from face \(chart[0]): \(error)") }
            var laidArea = 0.0, trueArea = 0.0, flat = [D2](repeating: .zero, count: patch.triangles.count)
            for t in 0..<patch.triangles.count / 3 {
                let w = (0..<3).map { D2(laid.mesh.vertices[Int(laid.mesh.indices[3 * t + $0])].uv) }
                for k in 0..<3 { flat[3 * t + k] = w[k] }
                laidArea += abs((w[1] - w[0]).cross(w[2] - w[0])) / 2
                trueArea += patch.area[t]
            }
            let scale = laidArea > 0 ? (trueArea / laidArea).squareRoot() : 1
            var low = D2(repeating: .infinity), high = -low
            for p in flat { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
            // Per point: the free layout, scaled to meters, before any polygon is found split.
            var free = [D2](repeating: .zero, count: patch.count)
            for k in patch.triangles.indices { free[Int(patch.triangles[k])] = (flat[k] - low) * scale }
            var placed = [D2](repeating: .zero, count: flat.count)
            for k in flat.indices { placed[k] = (flat[k] - low) * scale }
            if (edit.count ?? 0) > 0, Set(laid.chart).count == 1 {
                relaxSymmetric(patch, &free, sign: -1, scale: 1, iterations: edit.count!)
                for k in placed.indices { placed[k] = free[Int(patch.triangles[k])] }
            }
            // Where it goes: the old place and density, or the one pin's place.
            var target = D2(0.5, 0.5), centerNow = D2.zero
            var a = D2(repeating: .infinity), b = -a, c = a, d = -a
            for f in chart { for h in face(f) { a = pointwiseMin(a, D2(uvs[h])); b = pointwiseMax(b, D2(uvs[h])) } }
            for p in placed { c = pointwiseMin(c, p * density); d = pointwiseMax(d, p * density) }
            if oldSign != 0 { target = (a + b) / 2 }
            centerNow = (c + d) / 2
            var shift = target - centerNow
            if pins.count == 1 { shift = start[pins[0]] - free[pins[0]] * density }
            var t = 0
            for f in chart {
                let range = (faceStart[f] - 2 * f)..<(faceStart[f + 1] - 2 * (f + 1))
                var seen: [Int: V2] = [:]
                for tri in range {
                    for k in 0..<3 {
                        let h = tc[3 * tri + k], p = placed[3 * t + k] * density + shift, value = V2(Float(p.x), Float(p.y))
                        triangleUV[3 * tri + k] = value
                        if let known = seen[h], known != value { split[f] = true }
                        seen[h] = value
                        out[h] = value
                    }
                    t += 1
                }
            }
            islands.append(chart)
        }
        var result: PolyMesh
        if split.contains(true) {
            // A polygon that a forced cut crosses becomes triangles, as with `unwrap`.
            var builder = PolyBuilder(self)
            for f in 0..<faceCount {
                guard split[f] else { builder.face(faceVertices(f), face(f).map { out[$0] }, part: parts[f]); continue }
                for tri in (faceStart[f] - 2 * f)..<(faceStart[f + 1] - 2 * (f + 1)) {
                    let k = (0..<3).map { 3 * tri + $0 }
                    builder.face(k.map { corners[tc[$0]] }, k.map { triangleUV[$0]! }, part: parts[f])
                }
            }
            result = try builder.build(keepingUnused: true)
        } else { result = try withUVs(out) }
        if packing {
            var pack = PolyEdit(kind: "uvPack")
            pack.modifier.resolution = edit.modifier.resolution
            pack.modifier.margin = edit.modifier.margin
            if organic { pack.uv.rotate = "any" }
            result = try result.packingUV([Bool](repeating: true, count: result.faceCount), pack)
        }
        return result
    }

    /// Seams between charts of faces that lean at most 60 degrees from a common facing, decided per polygon:
    /// each polygon joins the chart most of its area fell in, then the chart of neighbours that hold more of
    /// its edges than its own does, if it faces within the cone of that chart's mean.
    /// Borders so follow polygon edges instead of cutting through polygons in steps.
    func facingSeams(_ chart: [Int], _ flatMesh: Mesh, _ seamPairs: [SIMD2<UInt32>], point: [Int: Int]) throws -> [SIMD2<UInt32>] {
        var surface = try MeshUnwrapSurface(flatMesh)
        try surface.cut(seams: seamPairs, vertexCount: flatMesh.vertices.count)
        let triangleLabel = surface.grow(cone: .pi / 3), limit = 0.5
        var label = [Int](repeating: 0, count: chart.count), normal = [D3](repeating: .zero, count: chart.count)
        var local: [Int: Int] = [:], t = 0, labels = 0
        for (i, f) in chart.enumerated() {
            local[f] = i
            var votes: [Int: Double] = [:]
            for _ in (faceStart[f] - 2 * f)..<(faceStart[f + 1] - 2 * (f + 1)) {
                votes[Int(triangleLabel[t]), default: 0] += surface.area[t]
                normal[i] += surface.normal[t] * surface.area[t]
                t += 1
            }
            label[i] = votes.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }!.key
            labels = max(labels, label[i] + 1)
        }
        guard labels > 1 else { return [] }
        for _ in 0..<8 {
            var mean = [D3](repeating: .zero, count: labels)
            for i in chart.indices { mean[label[i]] += normal[i] }
            for l in mean.indices { let size = (mean[l] * mean[l]).sum().squareRoot(); if size > 0 { mean[l] /= size } }
            var changed = false
            for (i, f) in chart.enumerated() {
                var tally: [Int: Int] = [:]
                for h in face(f) where twins[h] >= 0 && !seams[edges[h]] {
                    if let j = local[cornerFaces[twins[h]]] { tally[label[j], default: 0] += 1 }
                }
                let own = tally[label[i]] ?? 0
                guard let best = tally.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }),
                      best.key != label[i], best.value > own else { continue }
                let size = (normal[i] * normal[i]).sum().squareRoot()
                guard size > 0, 1 - (normal[i] * mean[best.key]).sum() / size <= limit else { continue }
                label[i] = best.key
                changed = true
            }
            if !changed { break }
        }
        var cuts: [SIMD2<UInt32>] = []
        for (i, f) in chart.enumerated() {
            for h in face(f) where twins[h] > h && !seams[edges[h]] {
                guard let j = local[cornerFaces[twins[h]]], label[j] != label[i] else { continue }
                cuts.append(SIMD2(UInt32(point[h]!), UInt32(point[next(h)]!)))
            }
        }
        return cuts
    }

    /// Least squares conformal map of a patch with its fixed points held at `start`.
    /// `mirrored` solves in a mirror image, for layouts wound clockwise. Nil without two fixed points.
    func conformal(_ patch: UVPatch, holding start: [D2], mirrored: Bool) -> [D2]? {
        let held = patch.fixed.indices.filter { patch.fixed[$0] }
        guard held.count >= 2 else { return nil }
        var system = MeshUnwrapSystem(count: patch.count, triangles: patch.triangles)
        for t in 0..<patch.triangles.count / 3 where patch.area[t] > 0 {
            let z = patch.rest[t], scale = 1 / (2 * patch.area[t])
            let w = [z.2 - z.1, z.0 - z.2, z.1 - z.0]
            for j in 0..<3 {
                for k in 0..<3 {
                    let same = (w[j].x * w[k].x + w[j].y * w[k].y) * scale, turn = (w[j].y * w[k].x - w[j].x * w[k].y) * scale
                    system.add(patch.triangles[3 * t + j], patch.triangles[3 * t + k], SIMD4(same, turn, -turn, same))
                }
            }
        }
        let flip = D2(1, mirrored ? -1 : 1)
        var uv = start.map { $0 * flip }
        for i in held { system.pinned[i] = true }
        // Start the free points from the held ones' mean, then solve.
        let mean = held.reduce(D2.zero) { $0 + uv[$1] } / Double(held.count)
        for i in uv.indices where !patch.fixed[i] { uv[i] = mean }
        system.solve(&uv, tolerance: 1e-10)
        return uv.map { $0 * flip }
    }

    /// Whether every triangle of the layout keeps the winding `sign` with some area.
    static func unfolded(_ patch: UVPatch, _ uv: [D2], sign: Double) -> Bool {
        for t in 0..<patch.triangles.count / 3 where patch.area[t] > 0 {
            let a = uv[Int(patch.triangles[3 * t])], b = uv[Int(patch.triangles[3 * t + 1])], c = uv[Int(patch.triangles[3 * t + 2])]
            guard sign * (b - a).cross(c - a) > 0 else { return false }
        }
        return true
    }

    /// Lower the symmetric Dirichlet energy of a layout, the sum over triangles of area
    /// times the squared size of the map and of its inverse, which is least for a copy at
    /// true size and grows without bound as a triangle collapses. Each round steps along
    /// the cotangent Laplacian's solution of the gradient, no further than keeps every
    /// triangle's winding, then backs off until the energy falls. `scale` is the texture
    /// size of a meter; fixed points stay. The layout must be unfolded to start.
    func relaxSymmetric(_ patch: UVPatch, _ uv: inout [D2], sign: Double, scale: Double, iterations: Int) {
        let triangles = patch.triangles.count / 3
        guard triangles > 0, Self.unfolded(patch, uv, sign: sign) else { return }
        let flip = D2(1, sign < 0 ? -1 : 1)
        var x = uv.map { $0 * flip }
        var system = MeshUnwrapSystem(count: patch.count, triangles: patch.triangles)
        var shapes: [(e: Double, f: Double, g: Double)] = []
        for t in 0..<triangles {
            let z = patch.rest[t]
            shapes.append((z.1.x * scale, z.2.x * scale, z.2.y * scale))
            guard patch.area[t] > 0 else { continue }
            let doubled = 2 * patch.area[t]
            let w = D3(((z.1 - z.0) * (z.2 - z.0)).sum(), ((z.2 - z.1) * (z.0 - z.1)).sum(), ((z.0 - z.2) * (z.1 - z.2)).sum()) / doubled
            for k in 0..<3 {
                let a = patch.triangles[3 * t + (k + 1) % 3], b = patch.triangles[3 * t + (k + 2) % 3], weight = SIMD4(w[k], 0, 0, w[k])
                system.add(a, a, weight)
                system.add(b, b, weight)
                system.add(a, b, -weight)
                system.add(b, a, -weight)
            }
        }
        var anyFixed = false
        for i in 0..<patch.count where patch.fixed[i] { system.pinned[i] = true; anyFixed = true }
        if !anyFixed { system.pinned[0] = true }
        let weight = patch.area.map { $0 * scale * scale }

        /// Energy, and its gradient when asked; infinite once any triangle folds.
        func energy(_ x: [D2], gradient: inout [D2]?) -> Double {
            var total = 0.0
            for t in 0..<triangles where weight[t] > 0 {
                let i = (0..<3).map { Int(patch.triangles[3 * t + $0]) }, (e, f, g) = shapes[t]
                let p = x[i[1]] - x[i[0]], q = x[i[2]] - x[i[0]]
                let c1 = p / e, c2 = (q - p * (f / e)) / g
                let det = c1.cross(c2)
                guard det > 0 else { return .infinity }
                let norm = (c1 * c1).sum() + (c2 * c2).sum()
                total += weight[t] * (norm + norm / (det * det))
                guard gradient != nil else { continue }
                let common = 2 * (1 + 1 / (det * det)), lift = 2 * norm / (det * det * det)
                let g1 = (c1 * common - D2(c2.y, -c2.x) * lift) * weight[t]
                let g2 = (c2 * common - D2(-c1.y, c1.x) * lift) * weight[t]
                let dp = g1 / e - g2 * (f / (e * g)), dq = g2 / g
                gradient![i[1]] += dp
                gradient![i[2]] += dq
                gradient![i[0]] -= dp + dq
            }
            return total
        }
        var none: [D2]? = nil
        for _ in 0..<iterations {
            var gradient: [D2]? = [D2](repeating: .zero, count: patch.count)
            let before = energy(x, gradient: &gradient)
            guard before.isFinite else { break }
            for i in 0..<patch.count { system.right[i] = -gradient![i] }
            var step = [D2](repeating: .zero, count: patch.count)
            system.solve(&step, tolerance: 1e-8, maximumIterations: 400)
            var slope = 0.0
            for i in 0..<patch.count { slope += (gradient![i] * step[i]).sum() }
            guard slope < 0 else { break }
            // The farthest step that keeps every winding.
            var reach = 1.0
            for t in 0..<triangles where weight[t] > 0 {
                let i = (0..<3).map { Int(patch.triangles[3 * t + $0]) }
                let p = x[i[1]] - x[i[0]], q = x[i[2]] - x[i[0]], dp = step[i[1]] - step[i[0]], dq = step[i[2]] - step[i[0]]
                let a = dp.cross(dq), b = dp.cross(q) + p.cross(dq), c = p.cross(q)
                for root in Self.positiveRoots(a, b, c) { reach = min(reach, 0.8 * root) }
            }
            var length = reach, moved = x, after = Double.infinity
            for _ in 0..<30 {
                for i in 0..<patch.count { moved[i] = x[i] + step[i] * length }
                after = energy(moved, gradient: &none)
                if after <= before + 1e-4 * length * slope { break }
                length /= 2
            }
            guard after < before else { break }
            x = moved
            if before - after < 1e-9 * before { break }
        }
        uv = x.map { $0 * flip }
    }

    /// Positive roots of a t² + b t + c.
    static func positiveRoots(_ a: Double, _ b: Double, _ c: Double) -> [Double] {
        if abs(a) < 1e-30 { return b != 0 && -c / b > 0 ? [-c / b] : [] }
        let disc = b * b - 4 * a * c
        guard disc >= 0 else { return [] }
        let root = disc.squareRoot(), q = -0.5 * (b + (b < 0 ? -root : root))
        return [q / a, q != 0 ? c / q : -.infinity].filter { $0 > 0 }
    }

    /// Relax the chosen faces' texture coordinates toward their true shapes, island by
    /// island at each island's own texel density, without folding any face. A point moves
    /// only when every corner of it lies on a chosen face and its vertex is not pinned. An
    /// island already folded is first laid flat conformally about its held points.
    func relaxingUV(_ faces: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let pinned = try edit.uv.pins.map { try converting(select($0), to: .vertex).mask } ?? [Bool](repeating: false, count: vertexCount)
        let (island, count) = uvIslands(), tc = triangleCorners()
        var groups = [[Int]](repeating: [], count: count)
        for f in 0..<faceCount where faces[f] { groups[island[f]].append(f) }
        guard groups.contains(where: { !$0.isEmpty }) else { throw ModelingError("uvRelax selects no faces") }
        var out = uvs
        for members in groups where !members.isEmpty {
            var (patch, _) = patch(members, triangles: tc) { h, _ in uvContinuous(h) }
            var texture = 0.0, surface = 0.0, sign = 0.0
            for f in members { texture += abs(uvArea(f)); sign += uvArea(f); surface += Double(faceArea(f)) }
            guard texture > 0, surface > 0 else { continue }
            let all = Set(members)
            for i in 0..<patch.count {
                let h = patch.members[i][0]
                let shared = outgoing(corners[h]).contains { uvs[$0] == uvs[h] && island[cornerFaces[$0]] == island[cornerFaces[h]] && !all.contains(cornerFaces[$0]) }
                patch.fixed[i] = pinned[corners[h]] || shared
            }
            var uv = patch.members.map { D2(Double(uvs[$0[0]].x), Double(uvs[$0[0]].y)) }
            let wind: Double = sign < 0 ? -1 : 1
            if !Self.unfolded(patch, uv, sign: wind) {
                guard let flat = conformal(patch, holding: uv, mirrored: sign < 0), Self.unfolded(patch, flat, sign: wind) else { continue }
                uv = flat
            }
            let start = patch.members.map { D2(Double(uvs[$0[0]].x), Double(uvs[$0[0]].y)) }
            relaxSymmetric(patch, &uv, sign: wind, scale: (texture / surface).squareRoot(), iterations: edit.count ?? 20)
            if !patch.fixed.contains(true) {
                // Nothing holds a free island: lay it back where it was, at its old size.
                var area = 0.0
                for t in stride(from: 0, to: patch.triangles.count, by: 3) {
                    let a = uv[Int(patch.triangles[t])], b = uv[Int(patch.triangles[t + 1])], c = uv[Int(patch.triangles[t + 2])]
                    area += abs((b - a).cross(c - a)) / 2
                }
                let fit = UVSimilarity(from: uv, to: start, scale: area > 0 ? (texture / area).squareRoot() : 1)
                uv = uv.map(fit.apply)
            }
            for i in 0..<patch.count where !patch.fixed[i] {
                for h in patch.members[i] { out[h] = V2(Float(uv[i].x), Float(uv[i].y)) }
            }
        }
        return try withUVs(out)
    }
}

extension SIMD2 where Scalar == Double {
    @inline(__always) func cross(_ o: Self) -> Double { x * o.y - y * o.x }
}
