import Foundation

extension FormSurface {
    /// Count the separate closed pieces of the surface, and leave out those
    /// with fewer than `minimum` triangles: crumbs that noise breaks off, and
    /// bubbles in gaps thinner than a cell. The largest piece always stays.
    /// Pieces keep their order, so the result is the same on every run.
    mutating func dropShells(under minimum: Int) -> (shells: Int, dropped: Int) {
        var parent = [UInt32](unsafeUninitializedCapacity: positions.count) { buffer, count in
            for i in 0..<positions.count { buffer[i] = UInt32(i) }
            count = positions.count
        }
        func root(_ start: UInt32, _ parent: inout [UInt32]) -> UInt32 {
            var x = start
            while parent[Int(x)] != x {
                parent[Int(x)] = parent[Int(parent[Int(x)])]
                x = parent[Int(x)]
            }
            return x
        }
        for t in stride(from: 0, to: indices.count, by: 3) {
            let a = root(indices[t], &parent), b = root(indices[t + 1], &parent), c = root(indices[t + 2], &parent)
            let low = min(a, b, c)
            parent[Int(a)] = low
            parent[Int(b)] = low
            parent[Int(c)] = low
        }
        var size = [Int32](repeating: 0, count: positions.count), shells = 0, largest = 0
        for t in stride(from: 0, to: indices.count, by: 3) {
            let r = Int(root(indices[t], &parent))
            if size[r] == 0 { shells += 1 }
            size[r] += 1
            largest = max(largest, Int(size[r]))
        }
        let limit = min(minimum, largest)
        guard limit > 1, shells > 1 else { return (shells, 0) }
        var place = [UInt32](repeating: .max, count: positions.count), dropped = 0
        var kept = FormSurface()
        kept.blocks = blocks
        kept.cells = cells
        kept.thin = thin
        for r in 0..<positions.count where size[r] > 0 && size[r] < limit { dropped += 1 }
        for t in stride(from: 0, to: indices.count, by: 3) where Int(size[Int(root(indices[t], &parent))]) >= limit {
            for corner in t..<t + 3 {
                let v = Int(indices[corner])
                if place[v] == .max {
                    place[v] = UInt32(kept.positions.count)
                    kept.positions.append(positions[v])
                    kept.normals.append(normals[v])
                    if !sizes.isEmpty { kept.sizes.append(sizes[v]) }
                }
                kept.indices.append(place[v])
            }
            if !parts.isEmpty { kept.parts.append(parts[t / 3]) }
        }
        self = kept
        return (shells - dropped, dropped)
    }
}
