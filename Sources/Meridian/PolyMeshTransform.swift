import Foundation

extension PolyMesh {
    /// Scale, rotate (about `pivot`, default the selection centroid) and then
    /// translate. With a `radius`, unselected vertices follow by a falloff of
    /// their distance to the nearest selected vertex. A whole-mesh reflection
    /// reverses every face so normals stay outward.
    func transformed(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        guard chosen.contains(true) else { return self }
        let pivot = edit.pivot ?? centroid(chosen), scale = edit.scale ?? V3(repeating: 1)
        let angles = edit.rotation ?? .zero, offset = edit.offset ?? .zero
        func moved(_ p: V3) -> V3 { pivot + rotate((p - pivot) * scale, by: angles) + offset }
        var weights = chosen.map { $0 ? Float(1) : 0 }
        if let radius = edit.radius {
            var cells: [SIMD3<Int64>: [Int]] = [:]
            func cell(_ p: V3) -> SIMD3<Int64> {
                SIMD3(Int64((p.x / radius).rounded(.down)), Int64((p.y / radius).rounded(.down)), Int64((p.z / radius).rounded(.down)))
            }
            for v in chosen.indices where chosen[v] { cells[cell(positions[v]), default: []].append(v) }
            for v in chosen.indices where !chosen[v] {
                var nearest = Float.infinity
                let home = cell(positions[v])
                for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                    for w in cells[home &+ SIMD3(Int64(dx), Int64(dy), Int64(dz))] ?? [] {
                        nearest = min(nearest, length(positions[w] - positions[v]))
                    }
                } } }
                let x = 1 - min(1, nearest / radius)
                switch edit.falloff ?? "smooth" {
                case "linear": weights[v] = x
                case "sharp": weights[v] = x * x
                case "root": weights[v] = x.squareRoot()
                case "constant": weights[v] = x > 0 ? 1 : 0
                default: weights[v] = x * x * (3 - 2 * x)
                }
            }
        }
        let result = try moving(positions.indices.map { v in
            weights[v] == 0 ? positions[v] : positions[v] + (moved(positions[v]) - positions[v]) * weights[v]
        })
        let reflected = (scale.x < 0) != ((scale.y < 0) != (scale.z < 0))
        guard reflected, !chosen.contains(false) else { return result }
        var builder = PolyBuilder(result)
        for f in 0..<faceCount { builder.copy(f, of: result, reversed: true) }
        return try builder.build(keepingUnused: true)
    }

    /// Move the vertices of selected edges along the neighboring edges on one
    /// side: positive amounts toward the faces left of each chain, negative right.
    func sliding(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let amount = edit.amount ?? 0
        guard amount != 0 else { return self }
        // Orient each chain of selected edges head to tail.
        var direction = [Int](repeating: -1, count: edgeCount)
        var outgoingChain = [Int](repeating: -1, count: vertexCount), incomingChain = outgoingChain
        for seed in 0..<edgeCount where chosen[seed] && direction[seed] < 0 {
            var stack = [edgeCorners[seed]]
            direction[seed] = edgeCorners[seed]
            while let h = stack.popLast() {
                for (v, leaving) in [(corners[h], false), (target(h), true)] {
                    for e in vertexEdges(v) where chosen[e] && direction[e] < 0 {
                        let g = edgeCorners[e]
                        // Continue the chain: leave v after arriving, arrive after leaving.
                        let forward = (corners[g] == v) == leaving
                        direction[e] = forward || twins[g] < 0 ? g : twins[g]
                        stack.append(direction[e])
                    }
                }
            }
        }
        for e in 0..<edgeCount where direction[e] >= 0 {
            let h = direction[e]
            outgoingChain[corners[h]] = h
            incomingChain[target(h)] = h
        }
        var result = positions
        for v in 0..<vertexCount where outgoingChain[v] >= 0 || incomingChain[v] >= 0 {
            var rail = -1
            if amount > 0 {
                if outgoingChain[v] >= 0 { rail = corners[prev(outgoingChain[v])] }
                else { rail = target(next(incomingChain[v])) }
            } else if outgoingChain[v] >= 0, twins[outgoingChain[v]] >= 0 {
                rail = target(next(twins[outgoingChain[v]]))
            } else if incomingChain[v] >= 0, twins[incomingChain[v]] >= 0 {
                rail = corners[prev(twins[incomingChain[v]])]
            }
            if rail >= 0 { result[v] = mix(positions[v], positions[rail], abs(amount)) }
        }
        return try moving(result)
    }

    /// Weld vertices: `distance` joins selected vertices within `amount`
    /// (default 0.0001 m) at the lowest index's position, `center` joins all
    /// at their centroid, `collapse` joins each edge-connected group at its centroid.
    func merging(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        var map = Array(0..<vertexCount), moved = positions
        switch edit.mode ?? "distance" {
        case "center":
            guard let first = chosen.firstIndex(of: true) else { return self }
            moved[first] = centroid(chosen)
            for v in chosen.indices where chosen[v] { map[v] = first }
        case "collapse":
            var group = [Int](repeating: -1, count: vertexCount)
            for seed in chosen.indices where chosen[seed] && group[seed] < 0 {
                var stack = [seed], members: [Int] = []
                group[seed] = seed
                while let v = stack.popLast() {
                    members.append(v)
                    for w in neighbors(v) where chosen[w] && group[w] < 0 {
                        group[w] = seed
                        stack.append(w)
                    }
                }
                var mask = [Bool](repeating: false, count: vertexCount)
                for v in members { mask[v] = true; map[v] = seed }
                moved[seed] = centroid(mask)
            }
        default:
            let threshold = edit.amount ?? 1e-4
            guard threshold >= 0 else { throw ModelingError("merge distance must be nonnegative") }
            map = weldMap(chosen, threshold: threshold)
        }
        return try remapped(map, positions: moved)
    }

    /// Lowest-index representative within `threshold` of each selected vertex.
    func weldMap(_ chosen: [Bool], threshold: Float) -> [Int] {
        var map = Array(0..<vertexCount), cells: [SIMD3<Int64>: [Int]] = [:]
        let size = Double(max(threshold, 1e-9)) * 2
        func cell(_ p: V3) -> SIMD3<Int64> {
            SIMD3(Int64((Double(p.x) / size).rounded(.down)), Int64((Double(p.y) / size).rounded(.down)),
                  Int64((Double(p.z) / size).rounded(.down)))
        }
        for v in chosen.indices where chosen[v] {
            let home = cell(positions[v])
            var match = v
            for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                for w in cells[home &+ SIMD3(Int64(dx), Int64(dy), Int64(dz))] ?? [] where w < match {
                    if length(positions[w] - positions[v]) <= threshold { match = w }
                }
            } } }
            if match == v { cells[home, default: []].append(v) }
            map[v] = match
        }
        return map
    }

    /// Rebuild with merged vertices: drop repeated corners, collapsed faces and
    /// face pairs that now cancel back to back; split any bowtie that results.
    func remapped(_ map: [Int], positions moved: [V3]) throws -> PolyMesh {
        var builder = PolyBuilder(positions: moved)
        (builder.groups, builder.weighting) = (mergedGroups(map), normalWeighting)
        for e in 0..<edgeCount where creases[e] != 0 || sharp[e] {
            let (a, b) = edgeVertices(e)
            if map[a] != map[b] { builder.setFlag(map[a], map[b], EdgeFlags(crease: creases[e], sharp: sharp[e])) }
        }
        var faces: [(vertices: [Int], uvs: [V2], part: Int)] = []
        var seen: [[Int]: Int] = [:]
        for f in 0..<faceCount {
            var vs: [Int] = [], cs: [V2] = []
            for h in face(f) where vs.last != map[corners[h]] {
                vs.append(map[corners[h]])
                cs.append(uvs[h])
            }
            while vs.count > 1 && vs.first == vs.last {
                vs.removeLast()
                cs.removeLast()
            }
            guard vs.count >= 3, Set(vs).count == vs.count else { continue }
            let start = vs.indices.min { vs[$0] < vs[$1] }!
            let key = Array(vs[start...] + vs[..<start])
            var reverse = Array(key.reversed())
            reverse = Array(reverse[(reverse.count - 1)...] + reverse[..<(reverse.count - 1)])
            if let other = seen[reverse] {
                faces[other].vertices = []
                continue
            }
            seen[key] = faces.count
            faces.append((vs, cs, parts[f]))
        }
        for face in faces where !face.vertices.isEmpty { builder.face(face.vertices, face.uvs, part: face.part) }
        return try builder.build(splittingFans: true)
    }

    /// Reflect a copy across the axis plane through `point`, sharing vertices
    /// within `amount` (default 0.0001 m) of the plane.
    func mirrored(_ edit: PolyEdit) throws -> PolyMesh {
        let k = ["x", "y", "z"].firstIndex(of: edit.axis!)!, plane = edit.point?[k] ?? 0
        let threshold = edit.amount ?? 1e-4
        var builder = PolyBuilder(self, faces: true), mirror = Array(0..<vertexCount)
        for v in 0..<vertexCount {
            if abs(positions[v][k] - plane) <= threshold {
                builder.positions[v][k] = plane
            } else {
                var p = positions[v]
                p[k] = 2 * plane - p[k]
                mirror[v] = builder.vertex(p)
            }
        }
        for e in 0..<edgeCount where creases[e] != 0 || sharp[e] {
            let (a, b) = edgeVertices(e)
            builder.setFlag(mirror[a], mirror[b], EdgeFlags(crease: creases[e], sharp: sharp[e]))
        }
        for f in 0..<faceCount { builder.copy(f, of: self, reversed: true) { mirror[$0] } }
        return try builder.build(splittingFans: true)
    }

    /// `count` copies (including the original), each one step further by
    /// `rotation` about `pivot` and then `offset`. With `amount`, open boundary
    /// vertices of neighboring copies within that distance are welded.
    func arrayed(_ edit: PolyEdit) throws -> PolyMesh {
        let count = edit.count!, pivot = edit.pivot ?? .zero
        let angles = edit.rotation ?? .zero, offset = edit.offset ?? .zero
        guard count > 1 else { return self }
        var builder = PolyBuilder(self, faces: true), copy = positions
        for _ in 1..<count {
            copy = copy.map { pivot + rotate($0 - pivot, by: angles) + offset }
            let base = builder.positions.count
            builder.positions += copy
            for e in 0..<edgeCount where creases[e] != 0 || sharp[e] {
                let (a, b) = edgeVertices(e)
                builder.setFlag(base + a, base + b, EdgeFlags(crease: creases[e], sharp: sharp[e]))
            }
            for f in 0..<faceCount { builder.copy(f, of: self) { base + $0 } }
        }
        let result = try builder.build(keepingUnused: true)
        guard let threshold = edit.amount, threshold > 0 else { return result }
        let open = (0..<result.vertexCount).map { result.isBoundary(vertex: $0) }
        return try result.remapped(result.weldMap(open, threshold: threshold), positions: result.positions)
    }
}
