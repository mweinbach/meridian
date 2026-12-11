import Foundation

extension Game {
    func appendJointDraws(to draws: inout [Draw], eye: D3) {
        for name in joints.keys.sorted() {
            guard let joint = joints[name], let radius = joint.wireRadius, let a = worldEntity(joint.a) else { continue }
            let start = a.position + Basis(a).rotate(joint.anchorA)
            let end: D3
            if let id = joint.b {
                guard let b = worldEntity(id) else { continue }
                end = b.position + Basis(b).rotate(joint.anchorB)
            } else { end = joint.anchorB }
            let axis = V3(end - start)
            guard length(axis) > 0.00001 else { continue }
            let mesh: Mesh
            if let cached = jointMeshes[name], cached.axis == axis { mesh = cached.mesh }
            else {
                mesh = joint.wire(axis: axis, radius: radius)
                jointMeshes[name] = (axis, mesh)
            }
            let rope = joint.mode == .rope
            let material = Material(color: joint.wireColor ?? (rope ? V3(0.41, 0.23, 0.09) : V3(0.34, 0.39, 0.42)),
                                    metallic: rope ? 0 : 0.78, roughness: rope ? 0.78 : 0.32)
            draws.append(Draw(mesh: mesh, material: material, offset: V3(start - eye)))
        }
    }
}

extension DistanceJoint {
    private func centerline(_ axis: V3, _ radius: Float) -> [V3] {
        let frame = RayFrame(normalized(axis)), span = Meridian.length(axis)
        switch mode {
        case .rod: return [.zero, axis]
        case .spring:
            let amplitude = min(3.6 * radius, span * 0.095)
            return (0...84).map { i in
                let t = Float(i) / 84
                let angle = t * 14 * .pi
                let taper = min(1, min(t, 1 - t) * 14)
                return axis * t + (frame.x * cosf(angle) + frame.y * sinf(angle)) * (taper * amplitude)
            }
        case .rope:
            guard Float(length) > span + 0.0001 else { return [.zero, axis] }
            let gravity = V3(0, -1, 0)
            let bend = gravity - frame.z * dot(gravity, frame.z)
            let down = dot(bend, bend) > 0.00001 ? normalized(bend) : frame.x
            // Solve for sag using the arc length of the actual sampled cord.
            func point(_ i: Int, _ sag: Float) -> V3 {
                let t = Float(i) / 16
                return axis * t + down * (4 * sag * t * (1 - t))
            }
            var lo: Float = 0, hi = Float(length) * 0.5
            for _ in 0..<14 {
                let mid = (lo + hi) * 0.5
                var total: Float = 0
                for i in 1...16 { total += Meridian.length(point(i, mid) - point(i - 1, mid)) }
                if total > Float(length) { hi = mid } else { lo = mid }
            }
            return (0...16).map { point($0, (lo + hi) * 0.5) }
        }
    }

    fileprivate func wire(axis: V3, radius: Float) -> Mesh {
        let centers = centerline(axis, radius), sides = 8
        var tube = SceneryMesh()
        var u = RayFrame(normalized(centers[1] - centers[0])).x
        var distance: Float = 0
        for i in centers.indices {
            if i > 0 { distance += Meridian.length(centers[i] - centers[i - 1]) }
            let forward = normalized(centers[min(i + 1, centers.count - 1)] - centers[max(0, i - 1)])
            let v = normalized(cross(forward, u))
            u = v == .zero ? RayFrame(forward).x : cross(v, forward)
            let side = cross(forward, u)
            let first = UInt32(tube.vertices.count)
            for j in 0...sides {
                let angle = Float(j % sides) * (2 * .pi / Float(sides))
                let n = u * cosf(angle) + side * sinf(angle)
                tube.vertices.append(Vertex(position: centers[i] + n * radius, normal: n,
                                            uv: V2(Float(j) / Float(sides), distance)))
                if i > 0 && j > 0 {
                    let b = first + UInt32(j), a = b - UInt32(sides + 1)
                    tube.quad(a - 1, a, b, b - 1)
                }
            }
        }
        return Mesh(vertices: tube.vertices, indices: tube.indices)
    }
}
