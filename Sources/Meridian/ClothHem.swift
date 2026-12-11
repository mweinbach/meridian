import Foundation

/// One render mesh around the simulated mid-surface. The two faces share
/// boundary vertices with a four-segment semicircular hem. Only the perimeter
/// needs extra samples. Indices and UVs survive every pose.
struct ClothHem {
    let rest: Mesh
    let mask: Texture2D?
    private let border: [Int]
    private let scale: V3
    private let radius: Float

    init(_ sheet: Mesh, segments n: Int, scale: V3, thickness: Float, mask: Texture2D?) {
        self.scale = scale
        self.mask = mask
        let radius = thickness * 0.5
        self.radius = radius
        let count = sheet.vertices.count, side = n + 1
        // Walk the front's boundary in triangle winding order. Each corner
        // belongs to one strip, including where the loop closes at vertex 0.
        var rim = [Int]()
        for j in 0..<n { rim.append(j * side) }
        for j in 0..<n { rim.append(n * side + j) }
        for j in 0..<n { rim.append((n - j) * side + n) }
        for j in 0..<n { rim.append(n - j) }
        border = rim

        var mesh = MeshBuilder(vertices: 2 * count + 3 * rim.count,
                               triangles: 2 * sheet.indices.count / 3 + 8 * rim.count)
        let (lower, upper) = Self.margins(mask)
        let face = sheet.vertices.map { source in
            var vertex = source
            vertex.uv = lower + source.uv * (V2(repeating: 1) - lower - upper)
            return vertex
        }
        mesh.vertices.append(contentsOf: face)
        mesh.vertices.append(contentsOf: face)
        let span = (sheet.vertices[count - 1].position - sheet.vertices[0].position) * scale
        func band(_ size: Float, texels: Int?) -> Float {
            let quarterArc = radius * (.pi / 2) / size
            // Keep the return within the edge texel on a cutout. Opaque
            // cloth wraps a strip of the weave onto each side of the hem.
            return min(quarterArc, texels.map { 0.125 / Float($0) } ?? (0.45 / Float(n)))
        }
        let du = band(span.x, texels: mask?.levels.first?.width)
        let dv = band(span.z, texels: mask?.levels.first?.height)
        for fraction: Float in [0.5, 1, 0.5] {
            for i in rim {
                var vertex = face[i]
                let uv = sheet.vertices[i].uv
                if uv.x == 0 { vertex.uv.x += du * fraction }
                if uv.x == 1 { vertex.uv.x -= du * fraction }
                if uv.y == 0 { vertex.uv.y += dv * fraction }
                if uv.y == 1 { vertex.uv.y -= dv * fraction }
                mesh.vertices.append(vertex)
            }
        }

        mesh.indices.append(contentsOf: sheet.indices)
        let back = UInt32(count)
        for k in stride(from: 0, to: sheet.indices.count, by: 3) {
            mesh.triangle(back + sheet.indices[k], back + sheet.indices[k + 2], back + sheet.indices[k + 1])
        }
        func index(_ row: Int, _ j: Int) -> UInt32 {
            if row == 0 { return UInt32(rim[j]) }
            if row == 4 { return back + UInt32(rim[j]) }
            return UInt32(2 * count + (row - 1) * rim.count + j)
        }
        // The rim runs left, bottom, right, top. Two fully clear texel rows
        // leave no material to roll. Skipping that strip prevents coarse mip
        // filtering from painting dots in empty space below the tassels.
        var clear = [false, false, false, false]
        if let level = mask?.levels.first {
            let x = 0.5 / Float(level.width), y = 0.5 / Float(level.height)
            clear = [lower.x > x, upper.y > y, upper.x > x, lower.y > y]
        }
        for row in 0..<4 {
            for j in rim.indices where !clear[j / n] {
                let next = (j + 1) % rim.count
                mesh.quad(index(row, j), index(row + 1, j), index(row + 1, next), index(row, next))
            }
        }
        Self.pose(sheet.vertices, rim: rim, scale: scale, radius: radius, into: &mesh.vertices)
        rest = mesh.build()
    }

    /// Repeat addressing can blend an opaque collar across V = 1 into the
    /// cut fringe. Leave the outer texel center as a minimum guard. Where the
    /// artwork already has a transparent gutter, use up to four clear rows
    /// for filtering without cropping a single visible thread.
    private static func margins(_ mask: Texture2D?) -> (V2, V2) {
        guard let level = mask?.levels.first else { return (.zero, .zero) }
        let w = level.width, h = level.height
        func margin(_ extent: Int, _ span: Int, alpha: (Int, Int) -> Float) -> Float {
            guard extent > 1 else { return 0 }
            var clear = 0
            for i in 0..<min(4, extent / 2) {
                if (0..<span).contains(where: { alpha(i, $0) > 0 }) { break }
                clear += 1
            }
            return max(0.5, Float(clear) - 0.5) / Float(extent)
        }
        let left = margin(w, h) { x, y in level[y * w + x].w }
        let right = margin(w, h) { x, y in level[y * w + (w - 1 - x)].w }
        let top = margin(h, w) { y, x in level[y * w + x].w }
        let bottom = margin(h, w) { y, x in level[(h - 1 - y) * w + x].w }
        return (V2(left, top), V2(right, bottom))
    }

    func deform(_ surface: [Vertex]) -> Mesh {
        var vertices = rest.vertices
        Self.pose(surface, rim: border, scale: scale, radius: radius, into: &vertices)
        return Mesh(deforming: rest, vertices: vertices)
    }

    private static func pose(_ surface: [Vertex], rim: [Int], scale: V3, radius: Float, into vertices: inout [Vertex]) {
        let count = surface.count
        // Work in scaled metres. Transform the offsets and the normals back
        // separately so inherited nonuniform scale cannot flatten the edge.
        let offset = V3(repeating: radius) / scale
        for (i, v) in surface.enumerated() {
            let d = normalized(v.normal / scale) * offset
            vertices[i].position = v.position + d
            vertices[i].normal = v.normal
            vertices[i + count].position = v.position - d
            vertices[i + count].normal = -v.normal
        }
        for (j, i) in rim.enumerated() {
            let v = surface[i], normal = normalized(v.normal / scale)
            let previous = surface[rim[(j + rim.count - 1) % rim.count]].position
            let next = surface[rim[(j + 1) % rim.count]].position
            let incoming = normalized((v.position - previous) * scale)
            let outgoing = normalized((next - v.position) * scale)
            var outward = normalized(cross(incoming + outgoing, normal))
            if outward == .zero { outward = normalized(cross(outgoing, normal)) }
            if outward == .zero {
                // Coincident neighbors can occur when a capsule first pushes
                // through a seam. Keep a finite frame until the grid unfolds.
                let axis = abs(normal.x) < 0.9 ? V3(1, 0, 0) : V3(0, 0, 1)
                outward = normalized(cross(axis, normal))
            }
            let start = 2 * count + j
            func write(_ row: Int, _ direction: V3) {
                let k = start + row * rim.count
                vertices[k].position = v.position + direction * offset
                vertices[k].normal = normalized(direction * scale)
            }
            write(0, normalized(normal + outward))
            write(1, outward)
            write(2, normalized(outward - normal))
        }
    }
}
