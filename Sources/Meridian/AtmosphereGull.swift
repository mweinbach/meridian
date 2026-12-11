import Foundation

/// Local +Z is tailward. A section through each wing has a round leading edge,
/// a cambered upper surface and a thin trailing edge. All birds share one draw.
struct AtmosphereGull {
    let position, direction: V3
    let bank, pitch, phase, effort: Float
    var spread: Float = 1
    var size: Float = 1

    // The first six texels form a continuous feather ramp. The bill and eyes
    // have their own vertices so they never interpolate through other swatches.
    static let material = Material(roughness: 0.78, albedo: try! Texture2D(width: 8, height: 1, pixels: [
        V4(0.92, 0.92, 0.88, 1), V4(0.68, 0.72, 0.75, 1), V4(0.35, 0.41, 0.50, 1),
        V4(0.14, 0.17, 0.21, 1), V4(0.034, 0.046, 0.057, 1), V4(0.005, 0.006, 0.009, 1),
        V4(0.92, 0.38, 0.025, 1), V4(0.89, 0.26, 0.015, 1),
    ]))

    private static func tint(_ value: Float) -> V2 { V2((value + 0.5) / 8, 0.5) }

    private static let body: Mesh = {
        var shape = SceneryMesh()
        let sections: [(z: Float, y: Float, width: Float, height: Float, slope: Float)] = [
            (-0.338, 0.060, 0.002, 0.005, -1.2), (-0.312, 0.074, 0.010, 0.010, -0.2),
            (-0.254, 0.073, 0.019, 0.017, -0.1), (-0.259, 0.074, 0.017, 0.016, -1.5),
            (-0.222, 0.076, 0.054, 0.055, -0.4), (-0.185, 0.069, 0.059, 0.062, 0.1),
            (-0.134, 0.037, 0.064, 0.068, -0.2), (-0.058, 0.005, 0.084, 0.089, -0.1),
            (0.042, 0.000, 0.085, 0.079, 0.1), (0.163, 0.011, 0.061, 0.050, 0.3),
            (0.221, 0.021, 0.044, 0.021, 0.3), (0.343, 0.042, 0.098, 0.005, 0.1),
        ]
        for (i, ring) in sections.enumerated() {
            let base = UInt32(shape.vertices.count)
            for j in 0..<8 {
                let angle = Float(j) * (.pi / 4), x = cosf(angle), y = sinf(angle)
                let p = V3(ring.width * x, ring.y + ring.height * y, ring.z)
                let n = normalized(V3(x, y * max(1, ring.width / ring.height), ring.slope))
                shape.vertices.append(Vertex(position: p, normal: n, uv: tint(i < 3 ? 6 : 0)))
                if i > 0 && i != 3 {
                    let a = base + UInt32(j), b = base + UInt32((j + 1) % 8)
                    shape.quad(a - 8, b - 8, b, a)
                }
            }
        }
        let tail = UInt32(shape.vertices.count) - 8
        for i: UInt32 in 1...6 {
            shape.indices.append(contentsOf: [0, i + 1, i, tail, tail + i, tail + i + 1])
        }
        for side: Float in [-1, 1] {
            let eye = V3(0.055 * side, 0.089, -0.213)
            let i = UInt32(shape.vertices.count)
            for j in 0..<4 {
                let a = Float(j) * (.pi / 2)
                let p = eye + V3(0, 0.008 * cosf(a), side * 0.009 * sinf(a))
                shape.vertices.append(Vertex(position: p, normal: V3(side, 0, 0), uv: tint(5)))
            }
            shape.quad(i, i + 1, i + 2, i + 3)
        }
        return Mesh(vertices: shape.vertices, indices: shape.indices)
    }()

    // Segment length, resting dihedral, leading edge, chord, upper feather tint.
    private static let sections: [(length: Float, bend: Float, z: Float, chord: Float, tone: Float)] = [
        (0.045, 0.10, -0.086, 0.211, 1.5), (0.135, 0.29, -0.076, 0.232, 1.8),
        (0.171, 0.19, -0.113, 0.229, 1.9), (0.126, -0.08, -0.119, 0.202, 2.0),
        (0.136, -0.33, -0.071, 0.158, 2.2), (0.108, -0.35, 0.007, 0.101, 4.1),
        (0.086, -0.18, 0.091, 0.050, 4.3), (0.046, 0.03, 0.156, 0.005, 3.6),
    ]
    static let vertexCount = body.vertices.count + 8 * sections.count

    static func topology(count: Int) -> [UInt32] {
        var shape = SceneryMesh()
        for bird in 0..<count {
            var base = UInt32(bird * vertexCount)
            for i in body.indices { shape.indices.append(base + i) }
            base += UInt32(body.vertices.count)
            for wing in 0..<2 {
                for _ in 1..<sections.count {
                    for k: UInt32 in 0..<4 {
                        let a = base + k, b = base + (k + 1) % 4
                        if wing == 0 { shape.quad(a, b, b + 4, a + 4) }
                        else { shape.quad(b, a, a + 4, b + 4) }
                    }
                    base += 4
                }
                shape.quad(base, base + 1, base + 2, base + 3)
                base += 4
            }
        }
        return shape.indices
    }

    func append(to vertices: inout [Vertex]) {
        let course = normalized(direction)
        let level = V3(-course.z, 0, course.x)
        let back = -course * cosf(pitch) - V3(0, sinf(pitch), 0)
        let vertical = cross(back, level)
        let right = level * cosf(bank) - vertical * sinf(bank)
        let up = vertical * cosf(bank) + level * sinf(bank)
        func rotate(_ v: V3) -> V3 { right * v.x + up * v.y + back * v.z }
        for v in Self.body.vertices {
            vertices.append(Vertex(position: position + rotate(v.position) * size,
                                   normal: rotate(v.normal), uv: v.uv))
        }

        // Integrating rotations along the span keeps bone lengths fixed. The
        // primaries trail the shoulder and sweep back during the recovery stroke.
        let recovery = effort * max(0, cosf(phase))
        var x: Float = 0, y: Float = 0.038
        let root = vertices.count
        for (i, section) in Self.sections.enumerated() {
            let t = Float(i) / Float(Self.sections.count - 1)
            let flex = sinf(phase - 1.12 * t) * (0.65 + 0.34 * t) - recovery * t * 0.37
            let angle = section.bend + effort * flex
            let c = cosf(angle), s = sinf(angle)
            x += section.length * c
            y += section.length * s
            let folded = V3(0.054 + 0.035 * sinf(t * .pi), 0.027 + t * 0.024, -0.085 + 0.44 * t)
            let open = V3(x, y, section.z + recovery * t * t * 0.15)
            let p = mix(folded, open, spread)
            let chord = section.chord * (0.53 + 0.47 * spread)
            let top = up * c - right * s
            let underside = max(0.28, (section.tone - 2) * 1.6)
            let lead = position + rotate(p) * size
            func edge(_ z: Float, _ height: Float, _ normal: V3, _ tone: Float) -> Vertex {
                let offset = (back * z + top * height) * (chord * size)
                return Vertex(position: lead + offset, normal: normal, uv: Self.tint(tone))
            }
            vertices.append(edge(0, 0, -back, section.tone))
            vertices.append(edge(0.36, 0.113, top, section.tone))
            vertices.append(edge(1, -0.042, back, underside))
            vertices.append(edge(0.34, -0.049, -top, underside))
        }
        for i in root..<vertices.count {
            var v = vertices[i]
            v.position -= right * (2 * dot(v.position - position, right))
            v.normal -= right * (2 * dot(v.normal, right))
            vertices.append(v)
        }
    }
}
