#if os(macOS)
import Foundation
import Meridian

/// The polygon mesh edit mode shows, with the lookups a viewport needs every frame.
struct MeshGeometry {
    let mesh: PolyMesh
    let triangles: PolyTriangles
    /// Both vertices of each edge.
    let ends: [SIMD2<Int32>]

    init(_ mesh: PolyMesh) {
        self.mesh = mesh
        triangles = mesh.triangles()
        ends = (0..<mesh.edgeCount).map { e in
            let (a, b) = mesh.edgeVertices(e)
            return SIMD2(Int32(a), Int32(b))
        }
    }
}

/// The edited mesh as one camera sees it: its vertices in view space and on screen, and a
/// depth and face buffer rasterized on the CPU. The overlay and every element pick read the
/// same buffer, so what can be picked is exactly what is drawn. Nothing here needs a window.
struct MeshProjection {
    /// View size in points and buffer pixels per point.
    let size: V2
    let scale: Float
    let width, height: Int
    let near, far: Float
    private let orthographic: Bool
    private let focal: Float
    /// Vertices in view space: x right, y up, z forward.
    let view: [V3]
    /// Vertices in buffer pixels. Meaningless behind the near plane.
    let pixels: [V2]
    /// Reciprocal view depth of the nearest surface per pixel; zero where the mesh is absent.
    private(set) var inverse: [Float]
    /// Face per pixel, or -1.
    private(set) var faces: [Int32]

    /// Relative depth slack between a point and the surface it lies on.
    static let bias: Float = 0.002

    init(_ geometry: MeshGeometry, pose: Pose, camera: Camera, size: V2, scale: Float = 1) {
        self.size = size
        self.scale = scale
        width = max(1, Int((size.x * scale).rounded(.up)))
        height = max(1, Int((size.y * scale).rounded(.up)))
        near = camera.near
        far = camera.far
        let orthographic = camera.isOrthographic
        self.orthographic = orthographic
        let focal = 0.5 * size.y / camera.verticalExtent * scale
        self.focal = focal
        let axes = [D3(camera.right), D3(camera.up), D3(camera.forward)]
        let columns = [pose.rotation.x * pose.scale.x, pose.rotation.y * pose.scale.y, pose.rotation.z * pose.scale.z]
        let offset = pose.position - camera.position
        let rows = axes.map { a in V3(Float((a * columns[0]).sum()), Float((a * columns[1]).sum()), Float((a * columns[2]).sum())) }
        let shift = V3(Float((axes[0] * offset).sum()), Float((axes[1] * offset).sum()), Float((axes[2] * offset).sum()))
        let half = V2(size.x, size.y) * (scale / 2)
        let view = geometry.mesh.positions.map { p in V3(dot(rows[0], p), dot(rows[1], p), dot(rows[2], p)) + shift }
        self.view = view
        pixels = view.map { v in
            let z: Float = orthographic ? 1 : max(v.z, 1e-6)
            return V2(half.x + v.x * focal / z, half.y - v.y * focal / z)
        }
        inverse = [Float](repeating: 0, count: width * height)
        faces = [Int32](repeating: -1, count: width * height)
        rasterize(geometry.triangles)
    }

    /// A view-space point in buffer pixels.
    func project(_ v: V3) -> V2 {
        let z: Float = orthographic ? 1 : max(v.z, 1e-6)
        return V2(size.x * scale / 2 + v.x * focal / z, size.y * scale / 2 - v.y * focal / z)
    }

    private mutating func rasterize(_ list: PolyTriangles) {
        // Locals only inside the buffer closures: they hold exclusive access to self's arrays.
        let w = width, h = height, near = near, far = far, focal = focal, view = view, orthographic = orthographic
        let half = V2(size.x, size.y) * (scale / 2)
        func project(_ v: V3) -> V2 {
            let scale: Float = orthographic ? focal : focal / v.z
            return V2(half.x + v.x * scale, half.y - v.y * scale)
        }
        inverse.withUnsafeMutableBufferPointer { depth in
            faces.withUnsafeMutableBufferPointer { ids in
                func fill(_ a: V3, _ b: V3, _ c: V3, _ face: Int32) {
                    let p = project(a), q = project(b), r = project(c)
                    let area = (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
                    guard area != 0, area.isFinite else { return }
                    let low = pointwiseMin(pointwiseMin(p, q), r), high = pointwiseMax(pointwiseMax(p, q), r)
                    guard high.x >= 0, high.y >= 0, low.x < Float(w), low.y < Float(h) else { return }
                    let x0 = max(0, Int(low.x.rounded(.down))), x1 = min(w - 1, Int(high.x.rounded(.up)))
                    let y0 = max(0, Int(low.y.rounded(.down))), y1 = min(h - 1, Int(high.y.rounded(.up)))
                    let ia = 1 / a.z, ib = 1 / b.z, ic = 1 / c.z, k = 1 / Double(area)
                    // Barycentric weights step linearly across a row; doubles keep long rows exact.
                    let dx0 = Double(q.y - r.y) * k, dx1 = Double(r.y - p.y) * k
                    for y in y0...y1 {
                        let fy = Float(y) + 0.5, fx = Float(x0) + 0.5
                        var w0 = Double((q.x - fx) * (r.y - fy) - (q.y - fy) * (r.x - fx)) * k
                        var w1 = Double((r.x - fx) * (p.y - fy) - (r.y - fy) * (p.x - fx)) * k
                        var i = y * w + x0
                        for _ in x0...x1 {
                            let w2 = 1 - w0 - w1
                            if w0 >= -1e-6, w1 >= -1e-6, w2 >= -1e-6 {
                                let z: Float
                                if orthographic { z = 1 / (Float(w0) * a.z + Float(w1) * b.z + Float(w2) * c.z) }
                                else { z = Float(w0) * ia + Float(w1) * ib + Float(w2) * ic }
                                if z >= 1 / far && z > depth[i] {
                                    depth[i] = z
                                    ids[i] = face
                                }
                            }
                            w0 += dx0
                            w1 += dx1
                            i += 1
                        }
                    }
                }
                list.vertices.withUnsafeBufferPointer { index in
                    for t in 0..<list.count {
                        let a = view[Int(index[3 * t])], b = view[Int(index[3 * t + 1])], c = view[Int(index[3 * t + 2])]
                        let face = Int32(list.faces[t])
                        if a.z > near, b.z > near, c.z > near { fill(a, b, c, face); continue }
                        if a.z <= near, b.z <= near, c.z <= near { continue }
                        // Cut the triangle at the near plane; what remains is a triangle or a quad.
                        var kept: [V3] = []
                        let corners = [a, b, c]
                        for j in 0..<3 {
                            let u = corners[j], v = corners[(j + 1) % 3]
                            if u.z > near { kept.append(u) }
                            if (u.z > near) != (v.z > near) {
                                var cut = u + (v - u) * ((near - u.z) / (v.z - u.z))
                                cut.z = near * 1.0001
                                kept.append(cut)
                            }
                        }
                        guard kept.count >= 3 else { continue }
                        for j in 1..<(kept.count - 1) { fill(kept[0], kept[j], kept[j + 1], face) }
                    }
                }
            }
        }
    }

    /// True when nothing in the buffer hides a point at buffer pixel `p` and view depth `z`.
    /// The farthest surface within a pixel decides, so points on a steep surface still pass.
    func visible(_ p: V2, depth z: Float, slack: Float = MeshProjection.bias) -> Bool {
        guard z > near && z <= far else { return false }
        let x = Int(p.x.rounded(.down)), y = Int(p.y.rounded(.down))
        guard x >= 0, y >= 0, x < width, y < height else { return false }
        let limit = (1 / z) * (1 + slack)
        if inverse[y * width + x] <= limit { return true }
        for dy in -1...1 where y + dy >= 0 && y + dy < height {
            for dx in -1...1 where x + dx >= 0 && x + dx < width {
                if inverse[(y + dy) * width + x + dx] <= limit { return true }
            }
        }
        return false
    }

    func face(at point: V2) -> Int? {
        let x = Int((point.x * scale).rounded(.down)), y = Int((point.y * scale).rounded(.down))
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let face = faces[y * width + x]
        return face < 0 ? nil : Int(face)
    }

    func vertexVisible(_ v: Int) -> Bool { visible(pixels[v], depth: view[v].z) }

    /// A vertex in view points, or nil behind the camera.
    func point(_ v: Int) -> V2? { view[v].z > near && view[v].z <= far ? pixels[v] / scale : nil }

    /// View-space centroid of a face.
    func center(_ f: Int, of mesh: PolyMesh) -> V3 {
        var sum = V3.zero
        for h in mesh.face(f) { sum += view[mesh.corners[h]] }
        return sum / Float(mesh.face(f).count)
    }

    /// An edge's ends in view space, cut at the near plane; nil when wholly behind it.
    func segment(_ ends: SIMD2<Int32>) -> (V3, V3)? {
        var a = view[Int(ends.x)], b = view[Int(ends.y)]
        if a.z > far && b.z > far { return nil }
        if a.z > far { a += (b - a) * ((far - a.z) / (b.z - a.z)) }
        else if b.z > far { b += (a - b) * ((far - b.z) / (a.z - b.z)) }
        if a.z <= near && b.z <= near { return nil }
        if a.z <= near { a += (b - a) * ((near * 1.0001 - a.z) / (b.z - a.z)) }
        else if b.z <= near { b += (a - b) * ((near * 1.0001 - b.z) / (a.z - b.z)) }
        return (a, b)
    }
}
#endif
