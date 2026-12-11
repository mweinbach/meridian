import Foundation

/// The input may be split at every UV seam. Weld exact positions for
/// topology only, without modifying the draw meshes or their indices.
struct RitzGeometry {
    let positions: [D3]
    let triangles: [SIMD3<Int>]
    let center, origin, halfSize: D3
    let size: V3
    let area: Double
    let thickness: Double?
    let axes: [D3]

    init(_ meshes: [Mesh], scale: D3, thickness: Double?) throws {
        let count = meshes.reduce(0) { $0 + $1.indices.count / 3 }
        guard (1...MeshModes.maximumTriangles).contains(count) else {
            throw ModelingError("Modal analysis requires 1...131072 triangles. Supply a connected physics proxy.")
        }
        var vertices = [D3](), lookup = [V3: Int]()
        var faces = [SIMD3<Int>]()
        var low = D3(repeating: .infinity), high = -low
        faces.reserveCapacity(count)
        for mesh in meshes {
            for k in stride(from: 0, to: mesh.indices.count, by: 3) {
                if k.isMultiple(of: 12_288) { try Task.checkCancellation() }
                var face = SIMD3<Int>.zero
                for i in 0..<3 {
                    let v = mesh.vertices[Int(mesh.indices[k+i])].position
                    if let index = lookup[v] { face[i] = index; continue }
                    let point = D3(v) * scale
                    guard point.inWorld else { throw ModelingError("Nonfinite or oversized analysis vertex") }
                    face[i] = vertices.count
                    lookup[v] = vertices.count
                    vertices.append(point)
                    low = pointwiseMin(low, point)
                    high = pointwiseMax(high, point)
                }
                faces.append(face)
            }
        }
        try Self.checkTopology(faces, vertices: vertices.count, solid: thickness == nil)
        // Integrate the surface covariance about a nearby origin. Center
        // before multiplying, including meshes with large authored pivots.
        let pivot = 0.5 * (low + high)
        var total = 0.0, first = D3.zero
        var covariance = RitzMatrix(3)
        for f in faces {
            let a = vertices[f.x] - pivot, b = vertices[f.y] - pivot, c = vertices[f.z] - pivot
            let weight = 0.5 * (b-a).crossed(with: c-a).norm
            guard weight > 0, weight.isFinite else { throw ModelingError("Degenerate analysis triangle") }
            total += weight
            let s = a + b + c
            first += (weight / 3) * s
            for i in 0..<3 {
                for j in 0...i {
                    let q = a[i]*a[j] + b[i]*b[j] + c[i]*c[j] + s[i]*s[j]
                    covariance[i,j] += weight * (q / 12)
                }
            }
        }
        first /= total
        for i in 0..<3 {
            for j in 0...i {
                covariance[i,j] = covariance[i,j] / total - first[i] * first[j]
                covariance[j,i] = covariance[i,j]
            }
        }
        let frame = try covariance.eigenvectors().reversed().map { axis in
            D3(axis.vector[0], axis.vector[1], axis.vector[2])
        }
        let ref = pivot + first
        var width = D3.zero
        for p in vertices {
            let q = p - ref
            for i in 0..<3 { width[i] = max(width[i], abs(frame[i].projected(on: q))) }
        }
        width += D3(repeating: 0.5 * (thickness ?? 0))
        guard width.min() > 0, width.inWorld else {
            throw ModelingError("Zero volume. Give a planar midsurface a positive wall thickness.")
        }
        self.positions = vertices
        self.triangles = faces
        self.thickness = thickness
        self.center = pivot
        self.size = pointwiseMax(V3(high - low), V3(repeating: Float(thickness ?? 0)))
        self.origin = ref
        self.area = total
        self.halfSize = width
        self.axes = frame
    }

    /// Track each corner's face fan in addition to face connectivity.
    /// This rejects two pieces pinched together at a vertex, multi-sheet
    /// edges, duplicate faces and disjoint meshes sharing no weld.
    private static func checkTopology(_ faces: [SIMD3<Int>], vertices: Int, solid: Bool) throws {
        let n = faces.count * 3
        var parent = Array(0..<(n + faces.count))
        func root(_ input: Int) -> Int {
            var i = input
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        func join(_ a: Int, _ b: Int) {
            let x = root(a), y = root(b)
            if x != y { parent[max(x,y)] = min(x,y) }
        }
        func next(_ index: Int) -> Int { index % 3 == 2 ? index - 2 : index + 1 }
        func vertex(_ index: Int) -> Int { faces[index / 3][index % 3] }
        var edges = [UInt64: Int]()
        for i in 0..<n {
            let a = vertex(i), b = vertex(next(i))
            guard a != b else { throw ModelingError("A modal triangle has a collapsed edge") }
            let key = UInt64(min(a,b)) << 32 | UInt64(max(a,b))
            guard let other = edges[key] else { edges[key] = i; continue }
            guard other >= 0, vertex(next(next(i))) != vertex(next(next(other))) else {
                throw ModelingError("Duplicate face or nonmanifold edge in modal mesh")
            }
            let aligned = vertex(other) == a
            if solid && aligned { throw ModelingError("A solid requires consistently oriented triangles") }
            join(i, aligned ? other : next(other))
            join(next(i), aligned ? next(other) : other)
            join(n + i / 3, n + other / 3)
            edges[key] = -1
        }
        if solid && edges.values.contains(where: { $0 >= 0 }) {
            throw ModelingError("Open boundary. Specify wall thickness to analyze a midsurface.")
        }
        var fan = Array(repeating: -1, count: vertices)
        for i in 0..<n {
            let id = vertex(i), representative = root(i)
            if fan[id] == -1 { fan[id] = representative }
            guard fan[id] == representative, root(n + i / 3) == n else {
                throw ModelingError("Analyze one connected manifold at a time")
            }
        }
    }
}
