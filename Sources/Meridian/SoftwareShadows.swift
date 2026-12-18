import Foundation

/// Orthographic, world-anchored cascades. Depth increases toward the sun.
/// Both camera passes query the same maps, including off-screen casters.
struct SoftwareShadows: Sendable {
    let origin: D3
    private let close, distant: ShadowMap

    init?(_ scene: RenderScene, resolution: Int) {
        guard scene.sunColor != .zero, scene.sunDirection != .zero, !scene.allDraws.isEmpty else { return nil }
        origin = scene.camera.position
        let sun = normalized(scene.sunDirection)
        let right = normalized(cross(abs(sun.y) < 0.99 ? V3(0, 1, 0) : V3(0, 0, 1), sun))
        let up = cross(sun, right)
        close = ShadowMap(scene, sun, right, up, radius: scene.shadowRadius ?? 44, size: min(1536, max(256, resolution)))
        distant = ShadowMap(scene, sun, right, up, radius: scene.effects?.farShadowRadius ?? 640,
                            size: min(1280, max(192, resolution)))
    }

    func visibility(_ p: V3, normal: V3) -> Float {
        let blend = close.coverage(p)
        if blend >= 1 { return close.visibility(p, normal) }
        let farWeight = distant.coverage(p)
        let far = farWeight > 0 ? 1 + (distant.visibility(p, normal) - 1) * farWeight : 1
        return blend == 0 ? far : far + (close.visibility(p, normal) - far) * blend
    }
}

private struct ShadowMap {
    let sun, right, up: V3
    let size: Int
    let texel: Float
    let offset: V2
    let depth: [Float]
    let spread: Float

    init(_ scene: RenderScene, _ sun: V3, _ right: V3, _ up: V3, radius: Float, size: Int) {
        self.sun = sun
        self.right = right
        self.up = up
        self.size = size
        spread = tanf(scene.effects?.sunAngle ?? 0)
        let spacing = 2 * radius / Float(size)
        texel = spacing
        // Keep the grid stationary as the eye translates. Only the fractional
        // residual enters float math, even thousands of km from the origin.
        let eye = scene.camera.position
        let focus = scene.shadowRadius == radius ? scene.camera.lens?.focusDistance : nil
        let ahead = scene.camera.forward * (focus ?? radius * 0.57)
        func snapped(_ axis: V3) -> Float {
            let target = Double(dot(ahead, axis)) / Double(spacing)
            let center = (eye * D3(axis)).sum() / Double(spacing) + target
            return Float(size - 1) * 0.5 + Float(center - center.rounded() - target)
        }
        let bias = V2(snapped(right), snapped(up))
        offset = bias
        let xAxis = right / spacing, yAxis = up / spacing
        var buffer = [Float](repeating: -.infinity, count: size * size)
        buffer.withUnsafeMutableBufferPointer { pixels in
            var points = [V3]()
            for source in scene.allDraws where source.material.kind.castsShadow {
                let r = source.radius / spacing
                let x = dot(source.offset, xAxis) + bias.x, y = dot(source.offset, yAxis) + bias.y
                if x < -r || y < -r || x > Float(size) + r || y > Float(size) + r { continue }
                let draw = scene.shadowCaster(source, texel: spacing)
                points.removeAll(keepingCapacity: true)
                points.reserveCapacity(draw.mesh.vertices.count)
                for vertex in draw.mesh.vertices {
                    let p = draw.transform(vertex.position)
                    points.append(V3(dot(p, xAxis) + bias.x, dot(p, yAxis) + bias.y, dot(p, sun)))
                }
                let indices = draw.mesh.indices
                let cutout = draw.material.alphaCutoff > 0 ? draw.material.albedo : nil
                for i in stride(from: 0, to: indices.count, by: 3) {
                    let ia = Int(indices[i]), ib = Int(indices[i + 1]), ic = Int(indices[i + 2])
                    let a = points[ia], b = points[ib], c = points[ic]
                    let left = max(0, min(a.x, b.x, c.x).rounded(.up))
                    let rightEdge = min(Float(size - 1), max(a.x, b.x, c.x).rounded(.down))
                    let top = max(0, min(a.y, b.y, c.y).rounded(.up))
                    let bottom = min(Float(size - 1), max(a.y, b.y, c.y).rounded(.down))
                    guard left <= rightEdge, top <= bottom else { continue }
                    let u = b - a, v = c - a
                    let det = u.x * v.y - u.y * v.x
                    guard abs(det) > 0.000001 else { continue }
                    let dx = V2(v.y, -u.y) / det, dy = V2(-v.x, u.x) / det
                    var uv = V2.zero, du = V2.zero, dv = V2.zero
                    var lod: Float = 0
                    if let texture = cutout {
                        uv = draw.mesh.vertices[ia].uv
                        du = draw.mesh.vertices[ib].uv - uv
                        dv = draw.mesh.vertices[ic].uv - uv
                        lod = texture.softwareLOD(du * dx.x + dv * dx.y, du * dy.x + dv * dy.y)
                    }
                    let start = dx * (left - a.x)
                    for row in Int(top)...Int(bottom) {
                        var w = start + dy * (Float(row) - a.y)
                        let base = row * size
                        for col in Int(left)...Int(rightEdge) {
                            if w.x >= 0 && w.y >= 0 && w.x + w.y <= 1 {
                                let z = a.z + u.z * w.x + v.z * w.y
                                if z > pixels[base + col] {
                                    if let texture = cutout {
                                        let sample = texture.sample(uv + du * w.x + dv * w.y, lod: lod)
                                        if sample.w >= draw.material.alphaCutoff { pixels[base + col] = z }
                                    } else {
                                        pixels[base + col] = z
                                    }
                                }
                            }
                            w += dx
                        }
                    }
                }
            }
        }
        depth = buffer
    }

    private func project(_ p: V3) -> V2 {
        V2(dot(p, right), dot(p, up)) / texel + offset
    }

    func coverage(_ p: V3) -> Float {
        let q = project(p)
        let edge = min(q.x, q.y, Float(size - 1) - max(q.x, q.y))
        return saturate((edge - 1) * (12 / Float(size)))
    }

    func visibility(_ point: V3, _ normal: V3) -> Float {
        let cosine = dot(normal, sun)
        // Look up a little off the surface, as the Metal raster does, the
        // more so the further it turns from the sun. A smooth normal over a
        // faceted caster otherwise shades whole patches where the two part.
        let p = point + normal * (texel * (cosine < 0 ? -1.6 : 1.6) * max(0, 1 - cosine * cosine).squareRoot())
        let projected = project(p)
        // The step off the surface can carry a point that `coverage` let in
        // onto the last row or past it. Keep the four texels read below
        // inside the map; within the map this changes nothing.
        let limit = Float(size - 1)
        let q = V2(max(0, min(limit, projected.x)), max(0, min(limit, projected.y)))
        let x = min(size - 2, Int(q.x)), y = min(size - 2, Int(q.y)), index = y * size + x
        let fx = q.x - Float(x), fy = q.y - Float(y)
        // Receiver-plane depth at each PCF tap, not just the fragment at
        // the kernel center. This avoids striping on steeply sloped ground.
        let slope = -texel * cosine / max(0.2 * 0.2, cosine * cosine)
        let dx = dot(normal, right) * slope, dy = dot(normal, up) * slope
        let bias = texel * (0.10 + 0.45 * (1 - abs(cosine)))
        let z = dot(p, sun) + bias - fx * dx - fy * dy
        if spread > 0 {
            let reach = min(30, 1.4 + 126 * spread)
            var sum: Float = 0, count: Float = 0
            for i in 0..<12 {
                let d = LensFilter.disk[i] * (reach * Float(i) / 8)
                let u = max(0, min(size - 1, Int((q.x + d.x).rounded())))
                let v = max(0, min(size - 1, Int((q.y + d.y).rounded())))
                let plane = z + Float(u-x) * dx + Float(v-y) * dy
                let gap = (depth[v * size + u] - plane) / texel
                if gap > 0.2 && gap * spread + 1.15 > (d*d).sum().squareRoot() {
                    sum += min(gap, 45 / spread)
                    count += 1
                }
            }
            let radius = min(34, spread * sum / max(count, 1))
            if radius > 1 {
                var lit: Float = 0
                for tap in LensFilter.disk {
                    let u = min(size - 1, max(0, Int((q.x + tap.x * radius).rounded())))
                    let v = min(size - 1, max(0, Int((q.y + tap.y * radius).rounded())))
                    let plane = z + Float(u-x) * dx + Float(v-y) * dy
                    if plane >= depth[v * size + u] { lit += 1 }
                }
                return lit / Float(LensFilter.disk.count)
            }
        }
        let a: Float = z >= depth[index] ? 1 : 0
        let b: Float = z + dx >= depth[index + 1] ? 1 : 0
        let c: Float = z + dy >= depth[index + size] ? 1 : 0
        let d: Float = z + dx + dy >= depth[index + size + 1] ? 1 : 0
        return (a + (b - a) * fx) * (1 - fy) + (c + (d - c) * fx) * fy
    }
}
