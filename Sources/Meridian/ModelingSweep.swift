import Foundation

extension ShapeRecipe {
    func sweep() throws -> Mesh {
        guard let path = spine, (2...1024).contains(path.count),
              path.allSatisfy({ abs($0.x) <= 1e6 && abs($0.y) <= 1e6 && abs($0.z) <= 1e6 }) else {
            throw ModelingError("A sweep needs 2...1024 points in meters within ±1000000")
        }
        let widths = radii ?? [Float](repeating: radius, count: path.count)
        let end = path.count - 1, closed = path[0] == path[end]
        guard widths.count == path.count, widths.allSatisfy({ (0.0001...1e6).contains($0) }),
              !closed || (end >= 3 && widths[0] == widths[end]) else {
            throw ModelingError("Use one positive radius per point and matching radii at a closed seam")
        }
        var distances: [Float] = [0], edges: [V3] = []
        for i in 0..<end {
            let delta = path[i + 1] - path[i], d = length(delta)
            guard d > 1e-6 else { throw ModelingError("Adjacent sweep points must be distinct") }
            distances.append(distances[i] + d)
            edges.append(delta / d)
        }
        var axes: [V3] = [], frames: [V3] = []
        for i in 0...end {
            let incoming = edges[i == 0 ? (closed ? end - 1 : 0) : i - 1]
            let outgoing = edges[i == end ? (closed ? 0 : end - 1) : i]
            guard dot(incoming, outgoing) > -0.9999 else {
                throw ModelingError("A sweep cannot immediately double back")
            }
            let tangent = normalized(incoming + outgoing)
            let u: V3
            if let prev = axes.last, let x = frames.last {
                // Transport across the edge in two half turns. This works on
                // straight sections and through inflections without frame flips.
                let via = x - (prev + incoming) * (dot(x, incoming) / (1 + dot(prev, incoming)))
                u = normalized(via - (incoming + tangent) * (dot(via, tangent) / (1 + dot(incoming, tangent))))
            } else {
                let ref = abs(tangent.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0)
                u = normalized(cross(ref, tangent))
            }
            axes.append(tangent)
            frames.append(u)
        }
        let twist = closed ? atan2f(dot(cross(frames[end], frames[0]), axes[0]), dot(frames[end], frames[0])) : 0
        let step = segments + 1
        var mesh = MeshBuilder(vertices: step * (path.count + 2), triangles: segments * (end + 1) * 2)
        for i in 0...end {
            let v = distances[i] / distances[end]
            let left = (closed && i == end) ? frames[0] : frames[i]
            let up = cross(axes[i], left)
            let p = i > 0 ? i - 1 : (closed ? end - 1 : i)
            let n = i < end ? i + 1 : (closed ? 1 : i)
            let slope = (widths[n] - widths[p]) / (length(path[n] - path[i]) + length(path[i] - path[p]))
            for j in 0...segments {
                let u = Float(j) / Float(segments)
                let phase = (j == segments ? 0 : u * 2 * .pi) + (i == end ? 0 : twist * v)
                let spoke = left * cosf(phase) + up * sinf(phase)
                mesh.vertices.append(Vertex(position: path[i] + spoke * widths[i],
                                            normal: normalized(spoke - axes[i] * slope), uv: V2(u, v)))
                if i > 0 && j > 0 {
                    let k = UInt32(i * step + j), a = k - UInt32(step)
                    mesh.quad(a - 1, a, k, k - 1)
                }
            }
        }
        if !closed {
            for i in [0, end] {
                let base = UInt32(mesh.vertices.count), normal = i == 0 ? -axes[i] : axes[i]
                mesh.vertices.append(Vertex(position: path[i], normal: normal, uv: V2(repeating: 0.5)))
                for j in 0..<segments {
                    let phase = Float(j) * 2 * .pi / Float(segments)
                    let xy = V2(cosf(phase), sinf(phase)) * 0.5 + 0.5
                    let point = mesh.vertices[i * step + j].position
                    mesh.vertices.append(Vertex(position: point, normal: normal, uv: xy))
                    let a = base + 1 + UInt32(j), b = base + 1 + UInt32((j + 1) % segments)
                    if i == 0 { mesh.triangle(base, b, a) } else { mesh.triangle(base, a, b) }
                }
            }
        }
        return mesh.build()
    }
}
