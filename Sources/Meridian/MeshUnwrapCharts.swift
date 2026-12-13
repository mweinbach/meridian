import Foundation

/// One connected piece of surface flattened on its own.
struct MeshUnwrapChart {
    /// Triangles of the mesh, ascending.
    var faces: [Int32]
    /// Three chart-local vertices per face. A point on a seam has one per side.
    var corners: [Int32] = []
    /// The welded point behind each local vertex.
    var points: [Int32] = []
    /// Border edges as local vertex pairs.
    var boundary: [SIMD2<Int32>] = []
    var uv: [D2] = []
    var area = 0.0
    var size = D2.zero
}

/// The mesh as unwrapping sees it: welded connectivity, face frames and the
/// edges that separate charts.
struct MeshUnwrapSurface {
    let topology: MeshRepairTopology
    let position: [D3]
    let normal: [D3]
    let area: [Double]
    let centroid: [D3]
    /// The slot across each uncut two-sided edge, or -1.
    private(set) var mate: [Int32]
    private(set) var seamEdges = 0
    /// Scratch: the chart-local index of a face, -1 outside the chart at hand.
    private var local: [Int32]

    var faceCount: Int { topology.triangleCount }

    init(_ mesh: Mesh) throws {
        topology = try MeshRepairTopology(mesh)
        position = topology.positions.map { D3($0) }
        var normal: [D3] = [], area: [Double] = [], centroid: [D3] = []
        var flat = 0
        for t in 0..<topology.triangleCount {
            let a = position[Int(topology.corners[t * 3])], b = position[Int(topology.corners[t * 3 + 1])], c = position[Int(topology.corners[t * 3 + 2])]
            let u = b - a, v = c - a, n = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            let doubled = (n * n).sum().squareRoot()
            // Too thin to carry a frame: its height is lost against its own edges.
            let longest = max((u * u).sum(), (v * v).sum(), ((c - b) * (c - b)).sum())
            if topology.isDegenerate(t) || !(doubled > 1e-12 * longest) { flat += 1 }
            normal.append(doubled > 0 ? n / doubled : .zero)
            area.append(doubled / 2)
            centroid.append((a + b + c) / 3)
        }
        guard flat == 0 else { throw ModelingError("Mesh has \(flat) zero-area triangles. Repair it before unwrapping.") }
        (self.normal, self.area, self.centroid) = (normal, area, centroid)
        mate = [Int32](repeating: -1, count: topology.corners.count)
        local = [Int32](repeating: -1, count: topology.triangleCount)
        for edge in 0..<topology.edgeCount {
            let row = topology.slots(of: edge)
            guard row.count == 2 else { continue }
            let a = Int(row[row.startIndex]), b = Int(row[row.startIndex + 1])
            guard topology.isForward(a) != topology.isForward(b) else { continue }
            mate[a] = Int32(b)
            mate[b] = Int32(a)
        }
    }

    /// Separate the two faces of an edge. False when it was already a border.
    @discardableResult
    mutating func cut(slot: Int) -> Bool {
        let other = mate[slot]
        guard other >= 0 else { return false }
        mate[slot] = -1
        mate[Int(other)] = -1
        seamEdges += 1
        return true
    }

    /// Cut every edge whose faces meet at more than `angle` radians.
    mutating func cut(angle: Double) {
        let limit = cos(angle)
        for slot in mate.indices where mate[slot] > Int32(slot) && (normal[slot / 3] * normal[Int(mate[slot]) / 3]).sum() < limit {
            cut(slot: slot)
        }
    }

    /// Cut the edges between the given vertex pairs.
    mutating func cut(seams: [SIMD2<UInt32>], vertexCount: Int) throws {
        guard !seams.isEmpty else { return }
        var slotOfEdge: [UInt64: Int32] = [:]
        for slot in topology.corners.indices where topology.edgeOfSlot[slot] != MeshRepairTopology.none {
            let a = UInt64(topology.corners[slot]), b = UInt64(topology.corners[topology.next(slot)])
            let key = min(a, b) << 32 | max(a, b)
            if slotOfEdge[key] == nil { slotOfEdge[key] = Int32(slot) }
        }
        for seam in seams {
            guard Int(seam.x) < vertexCount, Int(seam.y) < vertexCount else {
                throw ModelingError("Seam (\(seam.x), \(seam.y)) names a vertex outside 0..<\(vertexCount)")
            }
            let a = UInt64(topology.pointOfVertex[Int(seam.x)]), b = UInt64(topology.pointOfVertex[Int(seam.y)])
            guard let slot = slotOfEdge[min(a, b) << 32 | max(a, b)] else {
                throw ModelingError("Seam (\(seam.x), \(seam.y)) is not an edge of the mesh")
            }
            cut(slot: Int(slot))
        }
    }

    /// Cut wherever two neighbors carry different labels.
    mutating func cut(between label: [Int32]) {
        for slot in mate.indices where mate[slot] > Int32(slot) && label[slot / 3] != label[Int(mate[slot]) / 3] { cut(slot: slot) }
    }

    /// Number each connected piece in order of its first face.
    func components() -> (label: [Int32], count: Int) {
        var label = [Int32](repeating: -1, count: faceCount), count = 0
        var stack: [Int32] = []
        for seed in 0..<faceCount where label[seed] < 0 {
            label[seed] = Int32(count)
            stack.append(Int32(seed))
            while let face = stack.popLast() {
                for i in 0..<3 {
                    let other = mate[Int(face) * 3 + i]
                    guard other >= 0, label[Int(other) / 3] < 0 else { continue }
                    label[Int(other) / 3] = Int32(count)
                    stack.append(other / 3)
                }
            }
            count += 1
        }
        return (label, count)
    }

    /// Give every corner of a chart its local vertex: corners that meet
    /// across an uncut edge are one vertex, so a seam that ends inside the
    /// chart opens up without separating it.
    mutating func chart(_ faces: [Int32]) -> MeshUnwrapChart {
        var chart = MeshUnwrapChart(faces: faces)
        for (i, face) in faces.enumerated() { local[Int(face)] = Int32(i) }
        var sets = MeshRepairSets(count: faces.count * 3)
        for (i, face) in faces.enumerated() {
            chart.area += area[Int(face)]
            for k in 0..<3 {
                let other = mate[Int(face) * 3 + k]
                guard other >= 0, local[Int(other) / 3] >= 0 else { continue }
                let j = Int(local[Int(other) / 3]), m = Int(other) % 3
                sets.union(i * 3 + k, j * 3 + (m + 1) % 3)
                sets.union(i * 3 + (k + 1) % 3, j * 3 + m)
            }
        }
        var vertex = [Int32](repeating: -1, count: faces.count * 3)
        chart.corners.reserveCapacity(faces.count * 3)
        for (i, face) in faces.enumerated() {
            for k in 0..<3 {
                let root = sets.find(i * 3 + k)
                if vertex[root] < 0 {
                    vertex[root] = Int32(chart.points.count)
                    chart.points.append(Int32(topology.corners[Int(face) * 3 + k]))
                }
                chart.corners.append(vertex[root])
            }
        }
        for (i, face) in faces.enumerated() {
            for k in 0..<3 {
                let other = mate[Int(face) * 3 + k]
                if other < 0 || local[Int(other) / 3] < 0 { chart.boundary.append(SIMD2(chart.corners[i * 3 + k], chart.corners[i * 3 + (k + 1) % 3])) }
            }
        }
        for face in faces { local[Int(face)] = -1 }
        return chart
    }

    /// Grow charts whose faces lean at most `cone` radians from a common
    /// direction, then let each chart re-center on its mean normal and grow
    /// again, a few times. Flat and gently curved regions become one chart
    /// each; creases become borders.
    func grow(cone: Double) -> [Int32] {
        let limit = 1 - cos(cone)
        var label = [Int32](repeating: -1, count: faceCount)
        var proxies: [D3] = [], seeds: [Int32] = []
        for round in 0..<5 {
            for i in label.indices { label[i] = -1 }
            var heap = MeshUnwrapHeap(), next = 0
            for (chart, seed) in seeds.enumerated() { heap.push(-1, seed, Int32(chart)) }
            while true {
                while let entry = heap.pop() {
                    let face = Int(entry.face)
                    guard label[face] < 0, entry.cost <= limit else { continue }
                    label[face] = entry.owner
                    for i in 0..<3 {
                        let other = mate[face * 3 + i]
                        guard other >= 0, label[Int(other) / 3] < 0 else { continue }
                        heap.push(1 - (normal[Int(other) / 3] * proxies[Int(entry.owner)]).sum(), other / 3, entry.owner)
                    }
                }
                // Whatever no chart could reach starts its own.
                while next < faceCount && label[next] >= 0 { next += 1 }
                guard next < faceCount else { break }
                heap.push(-1, Int32(next), Int32(proxies.count))
                proxies.append(normal[next])
                seeds.append(Int32(next))
            }
            guard round < 4 else { break }
            // Re-center: mean normal, and the face that best represents it nearest the middle.
            var sum = [D3](repeating: .zero, count: proxies.count), middle = sum, weight = [Double](repeating: 0, count: proxies.count)
            for face in 0..<faceCount {
                let chart = Int(label[face])
                sum[chart] += normal[face] * area[face]
                middle[chart] += centroid[face] * area[face]
                weight[chart] += area[face]
            }
            var reach = [Double](repeating: 0, count: proxies.count)
            for chart in proxies.indices {
                let size = (sum[chart] * sum[chart]).sum().squareRoot()
                if size > 1e-9 * weight[chart] { proxies[chart] = sum[chart] / size }
                middle[chart] /= weight[chart]
            }
            for face in 0..<faceCount {
                let chart = Int(label[face]), d = centroid[face] - middle[chart]
                reach[chart] = max(reach[chart], (d * d).sum())
            }
            var best = [Double](repeating: .infinity, count: proxies.count)
            for face in 0..<faceCount {
                let chart = Int(label[face]), d = centroid[face] - middle[chart]
                let score = 1 - (normal[face] * proxies[chart]).sum() + (reach[chart] > 0 ? 0.1 * (d * d).sum() / reach[chart] : 0)
                if score < best[chart] {
                    best[chart] = score
                    seeds[chart] = Int32(face)
                }
            }
        }
        return label
    }

    /// Halve a chart that could not be flattened as it is. The two halves
    /// grow from its far ends along the surface, slowed where faces fold, so
    /// the new border prefers creases. Returns the faces of each half.
    mutating func halve(_ faces: [Int32]) -> ([Int32], [Int32]) {
        for (i, face) in faces.enumerated() { local[Int(face)] = Int32(i) }
        defer { for face in faces { local[Int(face)] = -1 } }
        var owner = [Int32](repeating: -1, count: faces.count)
        /// Dijkstra over the chart's faces. Returns the last face reached.
        func spread(_ sources: [Int32]) -> Int32 {
            for i in owner.indices { owner[i] = -1 }
            var heap = MeshUnwrapHeap(), last = sources[0]
            for (i, source) in sources.enumerated() { heap.push(0, source, Int32(i)) }
            while let entry = heap.pop() {
                let i = Int(local[Int(entry.face)])
                guard owner[i] < 0 else { continue }
                owner[i] = entry.owner
                last = entry.face
                let face = Int(entry.face)
                for k in 0..<3 {
                    let other = mate[face * 3 + k]
                    guard other >= 0, local[Int(other) / 3] >= 0, owner[Int(local[Int(other) / 3])] < 0 else { continue }
                    let g = Int(other) / 3, d = centroid[g] - centroid[face]
                    let fold = 1 - (normal[face] * normal[g]).sum()
                    heap.push(entry.cost + (d * d).sum().squareRoot() * (1 + 3 * fold), Int32(g), entry.owner)
                }
            }
            return last
        }
        let far = spread([faces[0]]), opposite = spread([far])
        _ = spread([far, opposite])
        var first: [Int32] = [], second: [Int32] = []
        for (i, face) in faces.enumerated() {
            if owner[i] == 1 { second.append(face) } else { first.append(face) }
            for k in 0..<3 {
                let other = mate[Int(face) * 3 + k]
                if other >= 0, local[Int(other) / 3] >= 0, owner[Int(local[Int(other) / 3])] != owner[i] { cut(slot: Int(face) * 3 + k) }
            }
        }
        return (first, second)
    }
}
