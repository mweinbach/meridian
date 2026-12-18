import Foundation

extension MeshBooleanArrangement {
    /// Decide for every face whether it is outside the other solid, inside
    /// it, or lies in its surface. Faces joined by edges off the
    /// intersection share one answer, so one exact ray per patch suffices.
    func classify() throws {
        for side in 0..<2 {
            let other = 1 - side, topology = sides[side].topology
            let count = sides[side].alive.count
            var standing = [MeshBooleanStanding](repeating: .outside, count: count)
            var surface = [Bool](repeating: false, count: count)

            // Faces in a plane shared with the other operand: a face is in
            // the other surface when its centroid is in a coplanar triangle.
            for t in sides[side].coplanar.keys.sorted() {
                let source = corners(side, Int(t))
                guard let (axis, _) = points.projection(source.x, source.y, source.z) else { continue }
                for face in sides[side].pieces[t] ?? Int(t)..<Int(t) + 1 where sides[side].alive[face] {
                    let c = sides[side].faceCorners
                    let probe = points.centroid(c[face * 3], c[face * 3 + 1], c[face * 3 + 2])
                    for partner in sides[side].coplanar[t]! {
                        let b = corners(other, Int(partner.triangle))
                        let sign = points.orient2d(b.x, b.y, b.z, dropping: axis)
                        guard (0..<3).allSatisfy({ points.orient2d(b[$0], b[($0 + 1) % 3], probe, dropping: axis) * sign >= 0 }) else { continue }
                        surface[face] = true
                        standing[face] = partner.same ? .shared : .opposed
                        break
                    }
                }
            }

            var patches = MeshRepairSets(count: count)
            for link in sides[side].links where !surface[Int(link.x)] && !surface[Int(link.y)] {
                patches.union(Int(link.x), Int(link.y))
            }
            var records: [(key: UInt64, face: Int32)] = []
            for edge in 0..<topology.edgeCount {
                let row = topology.slots(of: edge)
                if row.allSatisfy({ sides[side].alive[Int($0) / 3] }) {
                    // No intersection reaches an edge between uncut triangles.
                    let first = Int(row[row.startIndex]) / 3
                    for slot in row.dropFirst() where !surface[first] && !surface[Int(slot) / 3] { patches.union(first, Int(slot) / 3) }
                    continue
                }
                records.removeAll(keepingCapacity: true)
                for slot in row {
                    let t = Int(slot) / 3
                    if sides[side].alive[t] {
                        let c = sides[side].faceCorners
                        records.append((Self.edgeKey(c[Int(slot)], c[topology.next(Int(slot))]), Int32(t)))
                    } else {
                        records.append(contentsOf: sides[side].borders[Int32(slot)] ?? [])
                    }
                }
                records.sort { $0.key != $1.key ? $0.key < $1.key : $0.face < $1.face }
                var start = 0
                while start < records.count {
                    var end = start + 1
                    while end < records.count && records[end].key == records[start].key { end += 1 }
                    if !barriers.contains(records[start].key) {
                        let free = records[start..<end].filter { !surface[Int($0.face)] }
                        for record in free.dropFirst() { patches.union(Int(free[0].face), Int(record.face)) }
                    }
                    start = end
                }
            }

            // One probe per patch, preferring a face of input vertices whose centroid is cheap.
            var probes: [Int: Int] = [:], order: [Int] = []
            for face in 0..<count where sides[side].alive[face] && !surface[face] {
                let root = patches.find(face)
                let explicit = (0..<3).allSatisfy { Int(sides[side].faceCorners[face * 3 + $0]) < points.explicitCount }
                if let known = probes[root] {
                    let c = sides[side].faceCorners
                    if explicit, !(0..<3).allSatisfy({ Int(c[known * 3 + $0]) < points.explicitCount }) { probes[root] = face }
                } else {
                    probes[root] = face
                    order.append(root)
                }
            }
            let tree = MeshBooleanTree(low: sides[other].low, high: sides[other].high) { !sides[other].topology.isDegenerate($0) }
            var inside: [Int: Bool] = [:]
            for root in order {
                let face = probes[root]!, c = sides[side].faceCorners
                let probe = points.centroid(c[face * 3], c[face * 3 + 1], c[face * 3 + 2])
                inside[root] = try winding(of: other, around: probe, tree) != 0
            }
            statistics.patches += order.count
            for face in 0..<count where sides[side].alive[face] && !surface[face] {
                standing[face] = inside[patches.find(face)]! ? .inside : .outside
            }
            sides[side].standing = standing
        }
    }

    /// Winding number of an operand around a point off its surface: exits
    /// minus entries along a ray toward +X. The ray is displaced by an
    /// infinitesimal (ε, ε²) in Y and Z, so it never meets an edge or vertex
    /// and every triangle answers consistently without retries.
    private func winding(of side: Int, around probe: Int32, _ tree: MeshBooleanTree) throws -> Int {
        func turn(_ a: Int32, _ b: Int32) -> Int {
            let exact = points.orient2d(a, b, probe, dropping: 0)
            if exact != 0 { return exact }
            // The turn changes by (a.z − b.z)·ε + (b.y − a.y)·ε² under the displacement.
            let first = points.compare(a, b, axis: 2)
            return first != 0 ? first : points.compare(b, a, axis: 1)
        }
        var total = 0, touching = false
        tree.ahead(of: points.approximate[Int(probe)], slack: points.bound[Int(probe)] * 2 + 1e-290) { t in
            let c = corners(side, t)
            let facing = turn(c.x, c.y)
            guard facing != 0, turn(c.y, c.z) == facing, turn(c.z, c.x) == facing else { return }
            let above = points.orient3d(c.x, c.y, c.z, probe)
            if above == 0 { touching = true }
            else if facing > 0 && above < 0 { total += 1 }
            else if facing < 0 && above > 0 { total -= 1 }
        }
        guard !touching else {
            failurePoint = V3(points.approximate[Int(probe)])
            throw ModelingError("Boolean operand intersects itself or overlaps the other in an unresolved way. Repair it first.")
        }
        return total
    }
}
