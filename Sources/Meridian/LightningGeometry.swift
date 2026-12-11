import Foundation

extension LightningStrike {
    /// Displace the midpoint of each segment recursively. The seed belongs
    /// to the discharge so its channel stays put while the light decays.
    func draw(camera: Camera, at now: Int) -> Draw? {
        let strength = brightness(at: now)
        guard strength > 0.045 else { return nil }
        let distance = Float((position - camera.position).norm)
        guard distance < camera.far + 300 else { return nil }
        var rng = SceneryRandom(seed)
        var mesh = MeshBuilder(vertices: 880, triangles: 820)
        func channel(_ start: V3, _ end: V3, steps: Int) -> [V3] {
            var points = [start, end]
            for _ in 0..<steps {
                var next = [V3]()
                next.reserveCapacity(points.count * 2)
                for i in 0..<(points.count - 1) {
                    let a = points[i], b = points[i + 1]
                    let jitter = V3(rng.signed(), rng.signed() * 0.35, rng.signed())
                    next.append(a)
                    next.append((a + b) * 0.5 + jitter * (length(a - b) * 0.16))
                }
                next.append(end)
                points = next
            }
            return points
        }
        func stroke(_ points: [V3], width: Float, taper: Float) {
            for (i, p) in points.enumerated() {
                let t = Float(i) / Float(points.count - 1)
                let previous = points[max(0, i - 1)], next = points[min(points.count - 1, i + 1)]
                let side = normalized(cross(next - previous, camera.forward)) * (width * (1 - taper * t))
                let base = UInt32(mesh.vertices.count)
                mesh.vertices.append(Vertex(position: p - side, normal: -camera.forward, uv: V2(0, t)))
                mesh.vertices.append(Vertex(position: p + side, normal: -camera.forward, uv: V2(1, t)))
                if i > 0 { mesh.quad(base - 2, base - 1, base + 1, base) }
            }
        }
        let main = channel(V3(42 * rng.signed(), 228, 53 * rng.signed()), .zero, steps: 7)
        let radius = max(0.044, min(0.54, distance * 0.00053))
        stroke(main, width: radius, taper: 0.36)
        for i in [31, 54, 73, 91, 101] {
            let tip = V3(44 * rng.signed(), -min(main[i].y * 0.58, 36), 37 * rng.signed())
            stroke(channel(main[i], main[i] + tip, steps: 5), width: radius * 0.58, taper: 0.94)
        }
        let material = Material(color: .zero, roughness: 1, emission: V3(48, 58, 86) * strength, kind: .rain)
        return Draw(mesh: mesh.build(), material: material, offset: V3(position - camera.position))
    }
}
