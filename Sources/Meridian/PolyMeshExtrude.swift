import Foundation

extension PolyMesh {
    /// Region number per selected face (-1 otherwise): edge-connected
    /// components, or one region per face when `individual`.
    func regions(_ faces: [Bool], individual: Bool) -> [Int] {
        var region = [Int](repeating: -1, count: faceCount), count = 0
        for seed in 0..<faceCount where faces[seed] && region[seed] < 0 {
            region[seed] = count
            var stack = individual ? [] : [seed]
            while let f = stack.popLast() {
                for h in face(f) where twins[h] >= 0 {
                    let g = cornerFaces[twins[h]]
                    if faces[g] && region[g] < 0 {
                        region[g] = count
                        stack.append(g)
                    }
                }
            }
            count += 1
        }
        return region
    }

    func isRegionBorder(_ h: Int, _ region: [Int]) -> Bool {
        twins[h] < 0 || region[cornerFaces[twins[h]]] != region[cornerFaces[h]]
    }

    /// Detach each region along its border, give border vertices a copy at
    /// `move(region, vertex)`, move interior vertices in place, and stitch the
    /// gap with one quad per border edge. `inner` gives the region's new corner
    /// UVs; `wall` the UVs of a stitch quad's lifted side.
    func lifting(_ region: [Int], move: (Int, Int) -> V3, inner: (Int, V3) -> V2,
                 wall: (Int, V2, V2) -> (V2, V2)) throws -> PolyMesh {
        var builder = PolyBuilder(self), copies: [Int: Int] = [:], moved = [Bool](repeating: false, count: vertexCount)
        let n = vertexCount
        for f in 0..<faceCount where region[f] >= 0 {
            for h in face(f) where isRegionBorder(h, region) {
                for v in [corners[h], target(h)] where copies[region[f] * n + v] == nil {
                    copies[region[f] * n + v] = builder.vertex(move(region[f], v))
                }
            }
        }
        for f in 0..<faceCount where region[f] >= 0 {
            for v in faceVertices(f) where copies[region[f] * n + v] == nil && !moved[v] {
                builder.positions[v] = move(region[f], v)
                moved[v] = true
            }
        }
        for f in 0..<faceCount {
            guard region[f] >= 0 else { builder.copy(f, of: self); continue }
            let r = region[f]
            func lifted(_ v: Int) -> Int { copies[r * n + v] ?? v }
            builder.face(face(f).map { lifted(corners[$0]) }, face(f).map { inner($0, builder.positions[lifted(corners[$0])]) },
                         part: parts[f])
            builder.sources[builder.faceCount - 1] = f
            for h in face(f) {
                let a = corners[h], b = target(h)
                builder.inherit(a, b, to: lifted(a), lifted(b))
                guard isRegionBorder(h, region) else { continue }
                let ua = uvs[h], ub = uvs[next(h)]
                let top = wall(h, inner(h, builder.positions[lifted(a)]), inner(next(h), builder.positions[lifted(b)]))
                builder.face([a, b, lifted(b), lifted(a)], [ua, ub, top.1, top.0], part: parts[f])
            }
        }
        return try builder.build()
    }

    /// Lift faces along their region's mean normal by `amount`, or by `offset`.
    func extruding(_ faces: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let region = regions(faces, individual: edit.mode == "individual")
        var normals = [V3](repeating: .zero, count: (region.max() ?? -1) + 1)
        for f in 0..<faceCount where region[f] >= 0 { normals[region[f]] += faceArea(vector: f) }
        let shift = normals.map { edit.offset ?? normalized($0) * (edit.amount ?? 0) }
        return try lifting(region, move: { positions[$1] + shift[$0] }, inner: { h, _ in uvs[h] }) { h, a, b in
            // Continue the texture down the wall at the edge's own texel density.
            let d = uvs[next(h)] - uvs[h], span = length(positions[target(h)] - positions[corners[h]])
            guard span > 0, d != .zero else { return (a, b) }
            let lift = V2(d.y, -d.x) * (length(shift[region[cornerFaces[h]]]) / span)
            return (a + lift, b + lift)
        }
    }

    /// Shrink each region's border inward by `amount` within its faces and
    /// raise the region by `depth`; the ring between becomes quads.
    func inset(_ faces: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let region = regions(faces, individual: edit.mode == "individual")
        let thickness = edit.amount ?? 0, depth = edit.depth ?? 0, n = vertexCount
        var inward: [Int: [V3]] = [:], normal: [Int: V3] = [:]
        for f in 0..<faceCount where region[f] >= 0 {
            let fn = faceNormal(f)
            for h in face(f) {
                normal[region[f] * n + corners[h], default: .zero] += fn * cornerAngle(h)
                guard isRegionBorder(h, region) else { continue }
                let side = normalized(cross(fn, positions[target(h)] - positions[corners[h]]))
                inward[region[f] * n + corners[h], default: []].append(side)
                inward[region[f] * n + target(h), default: []].append(side)
            }
        }
        // Owner face of each lifted corner, so its UV extends that face's chart.
        var owner: [Int: Int] = [:]
        for f in 0..<faceCount where region[f] >= 0 { for h in face(f) where owner[region[f] * n + corners[h]] == nil {
            owner[region[f] * n + corners[h]] = f
        } }
        let result = try lifting(region, move: { r, v in
            let up = normalized(normal[r * n + v] ?? .zero) * depth
            guard let sides = inward[r * n + v] else { return positions[v] + up }
            let miter = normalized(sides.reduce(.zero, +))
            let cosine = max(0.25, sides.map { dot($0, miter) }.min() ?? 1)
            return positions[v] + miter * (thickness / cosine) + up
        }, inner: { h, p in uv(in: cornerFaces[h], at: p) }, wall: { _, a, b in (a, b) })
        return result
    }

    /// Pull open boundary edges out by `offset`, or by `amount` outward in their face's plane.
    func extrudingEdges(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        guard (0..<edgeCount).allSatisfy({ !chosen[$0] || isBoundary(edge: $0) }) else {
            throw ModelingError("Edge extrusion needs open boundary edges; extrude faces instead")
        }
        var outward = [V3](repeating: .zero, count: vertexCount)
        for e in 0..<edgeCount where chosen[e] {
            let h = edgeCorners[e], d = positions[target(h)] - positions[corners[h]]
            let side = normalized(cross(d, faceNormal(cornerFaces[h])))
            outward[corners[h]] += side
            outward[target(h)] += side
        }
        var builder = PolyBuilder(self, faces: true), copy = [Int](repeating: -1, count: vertexCount)
        for e in 0..<edgeCount where chosen[e] {
            let h = edgeCorners[e], a = corners[h], b = target(h)
            for v in [a, b] where copy[v] < 0 {
                copy[v] = builder.vertex(positions[v] + (edit.offset ?? normalized(outward[v]) * (edit.amount ?? 0)))
            }
            let ua = uvs[h], ub = uvs[next(h)], d = ub - ua, span = length(positions[b] - positions[a])
            let lift = span > 0 ? V2(-d.y, d.x) * (length(builder.positions[copy[a]] - positions[a]) / span) : .zero
            builder.face([b, a, copy[a], copy[b]], [ub, ua, ua + lift, ub + lift], part: parts[cornerFaces[h]])
            builder.inherit(a, b, to: copy[a], copy[b])
        }
        return try builder.build()
    }

    /// Thicken into a closed shell: an inner copy offset by `amount` (default
    /// 0.1 m) against the vertex normals, reversed, with rims on open boundaries.
    func solidified(_ edit: PolyEdit) throws -> PolyMesh {
        let thickness = edit.amount ?? 0.1
        var builder = PolyBuilder(self, faces: true)
        let base = vertexCount
        for v in 0..<vertexCount { _ = builder.vertex(positions[v] - vertexNormal(v) * thickness) }
        for e in 0..<edgeCount where creases[e] != 0 || sharp[e] {
            let (a, b) = edgeVertices(e)
            builder.setFlag(base + a, base + b, EdgeFlags(crease: creases[e], sharp: sharp[e]))
        }
        for f in 0..<faceCount { builder.copy(f, of: self, reversed: true) { base + $0 } }
        for h in corners.indices where twins[h] < 0 {
            let a = corners[h], b = target(h), ua = uvs[h], ub = uvs[next(h)]
            let d = ub - ua, span = length(positions[b] - positions[a])
            let lift = span > 0 ? V2(-d.y, d.x) * (abs(thickness) / span) : .zero
            builder.face([b, a, base + a, base + b], [ub, ua, ua + lift, ub + lift], part: parts[cornerFaces[h]])
        }
        return try builder.build()
    }
}
