import Foundation

extension MeshBooleanArrangement {
    /// Retriangulate every triangle the intersection touches. Points on a
    /// shared edge go to every triangle on that edge, so neighbors split it
    /// identically and the refined surface stays closed.
    func refine() throws {
        for side in 0..<2 {
            let topology = sides[side].topology
            let touched = sides[side].cuts.keys.sorted()
            for t in touched {
                let c = corners(side, Int(t))
                guard let (axis, _) = points.projection(c.x, c.y, c.z) else { continue }
                let unique = Set(sides[side].cuts[t]!.points).subtracting([c.x, c.y, c.z]).sorted()
                sides[side].cuts[t]!.points = unique
                for p in unique {
                    for i in 0..<3 where points.orient2d(c[i], c[(i + 1) % 3], p, dropping: axis) == 0 {
                        sides[side].edgePoints[topology.edgeOfSlot[Int(t) * 3 + i], default: []].append(p)
                    }
                }
            }
            var cut = Set(touched)
            for edge in sides[side].edgePoints.keys {
                for slot in topology.slots(of: Int(edge)) { cut.insert(Int32(slot / 3)) }
            }
            let count = topology.triangleCount
            sides[side].faceCorners.reserveCapacity(count * 3)
            for t in 0..<count {
                let c = corners(side, t)
                sides[side].faceCorners.append(contentsOf: [c.x, c.y, c.z])
            }
            sides[side].faceSource = Array(0..<Int32(count))
            sides[side].faceTags = [UInt8](repeating: 0, count: count * 3)
            for slot in 0..<count * 3 { sides[side].faceTags[slot] = UInt8(slot % 3) }
            sides[side].alive = (0..<count).map { !topology.isDegenerate($0) }
            for t in cut.sorted() { try triangulate(side, Int(t)) }
        }
        statistics.intersectionEdges = barriers.count
    }

    private func triangulate(_ side: Int, _ t: Int) throws {
        let topology = sides[side].topology, c = corners(side, t)
        guard var mesh = MeshBooleanTriangulation(points, corners: c) else {
            failurePoint = V3(points.approximate[Int(c.x)])
            throw ModelingError("Boolean operand has a zero-area triangle")
        }
        var inserted = Set(sides[side].cuts[Int32(t)]?.points ?? [])
        for i in 0..<3 { inserted.formUnion(sides[side].edgePoints[topology.edgeOfSlot[t * 3 + i]] ?? []) }
        inserted.subtract([c.x, c.y, c.z])
        var local: [Int32: Int32] = [c.x: 0, c.y: 1, c.z: 2]
        for p in inserted.sorted() {
            local[p] = Int32(mesh.ids.count)
            try mesh.insert(p)
        }
        let segments = Set(sides[side].cuts[Int32(t)]?.segments ?? []).sorted { a, b in
            if a.x != b.x { return a.x < b.x }
            return a.y < b.y
        }
        for segment in segments {
            guard let u = local[segment.x], let v = local[segment.y] else {
                throw ModelingError("Boolean constraint has an unknown end point")
            }
            do {
                try mesh.constrain(u, v)
            } catch {
                failurePoint = mesh.failurePoint ?? V3(points.approximate[Int(segment.x)])
                throw error
            }
        }
        mesh.relax()

        let base = Int32(sides[side].alive.count)
        sides[side].alive[t] = false
        sides[side].pieces[Int32(t)] = Int(base)..<Int(base) + mesh.triangles.count / 3
        for k in 0..<mesh.triangles.count / 3 {
            let face = base + Int32(k)
            sides[side].faceSource.append(Int32(t))
            sides[side].alive.append(true)
            for i in 0..<3 {
                let a = mesh.ids[Int(mesh.triangles[3 * k + i])], b = mesh.ids[Int(mesh.triangles[3 * k + (i + 1) % 3])]
                sides[side].faceCorners.append(a)
                sides[side].faceTags.append(mesh.tags[Int(mesh.triangles[3 * k + i])])
                if mesh.fixed[3 * k + i] { barriers.insert(Self.edgeKey(a, b)) }
                let neighbor = mesh.neighbors[3 * k + i]
                if neighbor > Int32(k), !mesh.fixed[3 * k + i] { sides[side].links.append(SIMD2(face, base + neighbor)) }
                if neighbor < 0 {
                    sides[side].borders[Int32(t * 3) + Int32(mesh.outline[3 * k + i]), default: []].append((Self.edgeKey(a, b), face))
                }
            }
        }
        statistics.cutTriangles += 1
        if side == 0 { statistics.intersectionPoints += inserted.count }
    }
}
