import Foundation

/// A pattern section is a horizontal cross-section in metres. Optional offsets
/// shape the silhouette, and a slanted cut breaks up hems and gathered folds.
private struct Section {
    let y, width, depth, z, x, slant: Float
    init(_ y: Float, _ width: Float, _ depth: Float, _ z: Float = 0, _ x: Float = 0, _ slant: Float = 0) {
        self.y = y; self.width = width; self.depth = depth
        self.z = z; self.x = x; self.slant = slant
    }
}

private struct Pattern {
    var vertices = [Vertex]()
    var indices = [UInt32]()
    var mesh: Mesh { Mesh(vertices: vertices, indices: indices) }

    /// Sweep rounded sections with a split UV seam, smooth profile normals
    /// and independent end caps. The seam faces forward, away from the pack.
    mutating func cut(_ fabric: TravelerFabric, _ rows: [Section], at origin: V3 = .zero,
                      sides: Int = 16, roundness: Float = 1, folds: Float = 0, across: Bool = false) {
        let base = vertices.count, pitch = sides + 1
        func shape(_ t: Float) -> Float {
            if abs(t) < 1e-6 { return 0 }
            return roundness == 1 ? t : copysignf(powf(abs(t), roundness), t)
        }
        func orient(_ p: V3) -> V3 { across ? V3(p.y, -p.x, p.z) : p }
        for (i, r) in rows.enumerated() {
            let v = Float(i) / Float(rows.count - 1)
            for j in 0...sides {
                let u = Float(j) / Float(sides)
                let a = j == sides ? 0 : 2 * Float.pi * u
                let x = shape(sinf(a)), z = -shape(cosf(a))
                let gather = 1 + folds * (sinf(5 * a + v * 3) + 0.6 * cosf(8 * a - v * 8))
                let p = V3(r.x + r.width * x * gather, r.y + r.slant * x, r.z + r.depth * z * gather)
                vertices.append(Vertex(position: origin + orient(p), normal: .zero, uv: fabric.uv(u, 1 - v)))
            }
        }
        for i in rows.indices {
            let start = base + pitch * i
            for j in 0...sides {
                let a = start + j
                let right = vertices[start + (j == sides ? 1 : j + 1)].position
                let left = vertices[start + (j == 0 ? sides - 1 : j - 1)].position
                let up = vertices[i == rows.count - 1 ? a : a + pitch].position
                let down = vertices[i == 0 ? a : a - pitch].position
                vertices[a].normal = normalized(cross(up - down, right - left))
                if i > 0 && j < sides {
                    let p = UInt32(a - pitch), q = UInt32(a)
                    indices.append(contentsOf: [p, q, p + 1, p + 1, q, q + 1])
                }
            }
        }
        for end in [0, rows.count - 1] {
            let r = rows[end], cap = UInt32(vertices.count)
            let n = normalized(orient(V3(-r.slant, r.width, 0))) * (end == 0 ? -1 : 1)
            vertices.append(Vertex(position: origin + orient(V3(r.x, r.y, r.z)), normal: n, uv: fabric.uv(0.5, 0.5)))
            for j in 0..<sides {
                let p = vertices[base + pitch * end + j].position
                let a = 2 * Float.pi * Float(j) / Float(sides)
                let uv = fabric.uv(0.5 + 0.48 * sinf(a), 0.5 - 0.48 * cosf(a))
                vertices.append(Vertex(position: p, normal: n, uv: uv))
                let k = cap + 1 + UInt32(j), l = cap + 1 + UInt32((j + 1) % sides)
                indices.append(contentsOf: end == 0 ? [cap, k, l] : [cap, l, k])
            }
        }
    }

    /// A padded panel, strap keeper, buckle or piping segment with beveled edges.
    mutating func pad(_ fabric: TravelerFabric, _ p: V3, _ half: V3, sides: Int = 12) {
        let bevel = min(half.y * 0.45, min(half.x, half.z) * 0.35)
        cut(fabric, [Section(-half.y, half.x * 0.86, half.z * 0.86),
                     Section(-half.y + bevel, half.x, half.z), Section(half.y - bevel, half.x, half.z),
                     Section(half.y, half.x * 0.86, half.z * 0.86)], at: p, sides: sides, roundness: 0.43)
    }

    mutating func jacket() {
        cut(.trousers, [.init(0.829, 0.142, 0.085), .init(0.89, 0.186, 0.123, 0.016),
                        .init(0.975, 0.17, 0.117), .init(1.021, 0.155, 0.108)], sides: 24)
        cut(.shell, [.init(0.893, 0.183, 0.132, 0.004, 0, -0.012), .init(0.915, 0.2, 0.146, 0.008),
                     .init(0.948, 0.188, 0.138), .init(1.005, 0.166, 0.123),
                     .init(1.053, 0.18, 0.129, 0.001, 0, 0.014), .init(1.075, 0.171, 0.116),
                     .init(1.112, 0.186, 0.132, -0.008, 0, -0.018), .init(1.214, 0.197, 0.136, -0.019),
                     .init(1.314, 0.224, 0.149, -0.022), .init(1.407, 0.239, 0.138, -0.013),
                     .init(1.462, 0.222, 0.109, -0.014), .init(1.512, 0.111, 0.093, -0.024)], sides: 32, folds: 0.024)
        cut(.yoke, [.init(1.351, 0.239, 0.152, -0.021, 0, 0.015), .init(1.419, 0.249, 0.147, -0.016),
                    .init(1.467, 0.23, 0.119), .init(1.515, 0.122, 0.096, -0.023)], sides: 28)
        cut(.webbing, [.init(0.968, 0.194, 0.15), .init(1.026, 0.188, 0.143)], sides: 24)
        pad(.brass, V3(0, 0.996, -0.149), V3(0.039, 0.023, 0.008))
        cut(.binding, [.init(1.024, 0.005, 0.008, -0.14), .init(1.095, 0.005, 0.008, -0.147),
                       .init(1.33, 0.005, 0.008, -0.18), .init(1.46, 0.005, 0.008, -0.149)], sides: 8)
        for s: Float in [-1, 1] {
            cut(.webbing, [.init(1.035, 0.023, 0.012, -0.06, 0.17 * s), .init(1.182, 0.028, 0.015, -0.126, 0.14 * s),
                           .init(1.34, 0.03, 0.017, -0.16, 0.115 * s), .init(1.456, 0.032, 0.017, -0.133, 0.136 * s),
                           .init(1.494, 0.03, 0.11, -0.011, 0.144 * s), .init(1.504, 0.023, 0.078, 0.01, 0.144 * s)],
                sides: 12, roundness: 0.45)
            pad(.brass, V3(0.125 * s, 1.26, -0.154), V3(0.032, 0.016, 0.013))
            pad(.leather, V3(0.158 * s, 0.949, -0.095), V3(0.056, 0.068, 0.049))
            pad(.webbing, V3(0.161 * s, 0.975, -0.14), V3(0.056, 0.024, 0.007))
        }
    }

    mutating func head(skin: inout Pattern, hair: inout Pattern) {
        let neck = V3(0, 1.5, -0.034)
        skin.cut(.skin, [.init(0, 0.07, 0.067), .init(0.071, 0.067, 0.081, -0.04),
                    .init(0.096, 0.078, 0.102, -0.028), .init(0.157, 0.091, 0.11, -0.012),
                    .init(0.23, 0.088, 0.104), .init(0.28, 0.048, 0.046)], at: neck, sides: 24)
        hair.cut(.hair, [.init(0.072, 0.059, 0.052, 0.035), .init(0.108, 0.098, 0.077, 0.039),
                    .init(0.178, 0.099, 0.083, 0.032), .init(0.23, 0.089, 0.084, 0.021)], at: neck, sides: 28, folds: 0.06)
        for s: Float in [-1, 1] {
            skin.pad(.skin, neck + V3(0.092 * s, 0.132, -0.013), V3(0.014, 0.029, 0.019))
            pad(.rubber, neck + V3(0.044 * s, 0.166, -0.11), V3(0.047, 0.029, 0.021))
            pad(.glass, neck + V3(0.044 * s, 0.166, -0.126), V3(0.042, 0.024, 0.012))
        }
        cut(.webbing, [.init(0.154, 0.104, 0.118), .init(0.178, 0.105, 0.119)], at: neck, sides: 24)
        skin.cut(.skin, [.init(0.128, 0.017, 0.018, -0.126), .init(0.14, 0.014, 0.023, -0.125),
                    .init(0.172, 0.008, 0.009, -0.117)], at: neck, sides: 12)
        cut(.knit, [.init(0.183, 0.105, 0.123), .init(0.22, 0.11, 0.127), .init(0.237, 0.107, 0.12),
                    .init(0.266, 0.102, 0.117, 0.007), .init(0.29, 0.086, 0.097, 0.015),
                    .init(0.306, 0.064, 0.076, 0.021), .init(0.317, 0.034, 0.047, 0.025),
                    .init(0.32, 0.009, 0.009, 0.026)], at: neck, sides: 32, folds: 0.027)
        cut(.knit, [.init(0.178, 0.105, 0.124), .init(0.186, 0.115, 0.134),
                    .init(0.224, 0.115, 0.133), .init(0.23, 0.111, 0.129)], at: neck, sides: 32, folds: 0.013)
        pad(.leather, neck + V3(0.032, 0.205, 0.128), V3(0.023, 0.016, 0.005))
        cut(.scarf, [.init(-0.043, 0.136, 0.123), .init(-0.024, 0.159, 0.157, -0.005, 0, -0.024),
                     .init(0.002, 0.143, 0.143), .init(0.035, 0.155, 0.15, 0, 0, 0.018),
                     .init(0.054, 0.132, 0.14), .init(0.08, 0.14, 0.149, -0.009, 0, -0.014),
                     .init(0.103, 0.114, 0.141, -0.021), .init(0.12, 0.091, 0.112, -0.031)], at: neck, sides: 32, folds: 0.032)
    }

    mutating func rucksack() {
        cut(.canvas, [.init(1.038, 0.149, 0.076, 0.213), .init(1.065, 0.18, 0.107, 0.212),
                      .init(1.119, 0.18, 0.114, 0.217), .init(1.236, 0.172, 0.102, 0.219),
                      .init(1.35, 0.187, 0.105, 0.207), .init(1.416, 0.164, 0.097, 0.205),
                      .init(1.46, 0.146, 0.082, 0.193)], sides: 28, roundness: 0.48, folds: 0.023)
        // Leather base, storm flap, bellows pocket and compression straps.
        pad(.leather, V3(0, 1.071, 0.219), V3(0.187, 0.042, 0.116), sides: 24)
        pad(.canvas, V3(0, 1.211, 0.339), V3(0.113, 0.095, 0.034), sides: 20)
        pad(.binding, V3(0, 1.27, 0.358), V3(0.115, 0.006, 0.021))
        cut(.canvas, [.init(1.296, 0.152, 0.029, 0.324), .init(1.32, 0.185, 0.038, 0.309),
                      .init(1.404, 0.198, 0.122, 0.212), .init(1.446, 0.184, 0.124, 0.202),
                      .init(1.47, 0.134, 0.092, 0.193)], sides: 24, roundness: 0.47, folds: 0.015)
        pad(.leather, V3(0, 1.304, 0.346), V3(0.165, 0.009, 0.014))
        for s: Float in [-1, 1] {
            let x = 0.136 * s
            pad(.leather, V3(0.184 * s, 1.196, 0.216), V3(0.042, 0.094, 0.068))
            pad(.canvas, V3(0.184 * s, 1.277, 0.216), V3(0.048, 0.029, 0.073))
            cut(.webbing, [.init(1.078, 0.014, 0.01, 0.333), .init(1.242, 0.014, 0.01, 0.324),
                           .init(1.313, 0.014, 0.01, 0.361), .init(1.434, 0.014, 0.01, 0.327),
                           .init(1.467, 0.014, 0.077, 0.237)], at: V3(x, 0, 0), sides: 8, roundness: 0.4)
            pad(.brass, V3(x, 1.261, 0.342), V3(0.023, 0.025, 0.009))
            pad(.leather, V3(x, 1.266, 0.351), V3(0.014, 0.017, 0.006))
            pad(.brass, V3(x, 1.138, 0.342), V3(0.005, 0.005, 0.004), sides: 8)
        }
        // Woven trail badge: pale peaks against a dark field, inset in leather.
        pad(.leather, V3(0, 1.372, 0.349), V3(0.068, 0.044, 0.009))
        pad(.yoke, V3(0, 1.372, 0.359), V3(0.058, 0.037, 0.004))
        cut(.fleece, [.init(1.352, 0.033, 0.003, 0.364, -0.013), .init(1.398, 0.002, 0.003, 0.364, -0.013)], sides: 8)
        cut(.binding, [.init(1.352, 0.025, 0.003, 0.368, 0.022), .init(1.386, 0.002, 0.003, 0.368, 0.022)], sides: 8)
        let roll = V3(0, 1.015, 0.289)
        cut(.quilt, [.init(-0.254, 0.073, 0.074), .init(-0.235, 0.089, 0.091), .init(-0.153, 0.086, 0.089),
                     .init(-0.123, 0.078, 0.083), .init(0, 0.089, 0.092), .init(0.123, 0.078, 0.083),
                     .init(0.153, 0.086, 0.089), .init(0.235, 0.089, 0.091), .init(0.254, 0.073, 0.074)],
            at: roll, sides: 24, folds: 0.027, across: true)
        for s: Float in [-1, 1] {
            cut(.leather, [.init(-0.016, 0.086, 0.091), .init(0.016, 0.086, 0.091)],
                at: roll + V3(0.123 * s, 0, 0), sides: 20, across: true)
            pad(.brass, V3(0.123 * s, 1.021, 0.38), V3(0.02, 0.008, 0.005), sides: 8)
        }
    }

    mutating func arm(_ s: Float) {
        let shoulder = V3(0.233 * s, 1.42, 0)
        cut(.shell, [.init(-0.545, 0.047, 0.048, -0.031, 0.051 * s), .init(-0.513, 0.06, 0.062, -0.026, 0.054 * s),
                     .init(-0.481, 0.058, 0.057, -0.021, 0.056 * s, 0.016), .init(-0.446, 0.071, 0.07, -0.014, 0.059 * s),
                     .init(-0.365, 0.077, 0.08, 0.001, 0.059 * s), .init(-0.321, 0.072, 0.074, 0.015, 0.058 * s, -0.018),
                     .init(-0.294, 0.084, 0.086, 0.021, 0.052 * s), .init(-0.27, 0.071, 0.076, 0.018, 0.05 * s),
                     .init(-0.242, 0.082, 0.087, 0.018, 0.046 * s, 0.015), .init(-0.127, 0.087, 0.095, 0, 0.031 * s),
                     .init(-0.034, 0.092, 0.105), .init(0.032, 0.072, 0.077), .init(0.057, 0.024, 0.035)],
            at: shoulder, sides: 16, folds: 0.034)
        cut(.yoke, [.init(-0.09, 0.092, 0.109, 0, 0.02 * s, -0.025 * s), .init(-0.014, 0.094, 0.109),
                    .init(0.027, 0.083, 0.09, 0, -0.008 * s), .init(0.059, 0.061, 0.067, 0, -0.028 * s),
                    .init(0.068, 0.025, 0.039, 0, -0.041 * s)], at: shoulder)
        let wrist = V3(0.284 * s, 0.882, -0.031)
        cut(.webbing, [.init(-0.023, 0.052, 0.058), .init(0.029, 0.061, 0.067)], at: wrist)
        cut(.leather, [.init(-0.123, 0.028, 0.043), .init(-0.092, 0.034, 0.054), .init(-0.038, 0.028, 0.049),
                       .init(0, 0.036, 0.042)], at: wrist, sides: 12)
        for i in 0..<4 {
            let finger = wrist + V3(0, -0.105, Float(i) * 0.022 - 0.035)
            let tip: Float = i == 3 ? -0.049 : -0.064
            cut(.leather, [.init(tip, 0.009, 0.009, 0, -0.021 * s), .init(-0.038, 0.015, 0.012, 0, -0.01 * s),
                           .init(0.009, 0.018, 0.012)], at: finger, sides: 8)
        }
        cut(.leather, [.init(-0.113, 0.012, 0.013, -0.044, -0.038 * s),
                       .init(-0.078, 0.021, 0.022, -0.037, -0.027 * s), .init(-0.042, 0.012, 0.016, -0.022)], at: wrist, sides: 8)
    }

    mutating func leg(_ s: Float) {
        let hip = V3(0.094 * s, 0, 0)
        cut(.trousers, [.init(0.18, 0.062, 0.075, 0, 0.032 * s), .init(0.22, 0.074, 0.082, 0, 0.031 * s),
                        .init(0.26, 0.071, 0.084, 0, 0.032 * s, 0.013), .init(0.345, 0.084, 0.091, 0.011, 0.027 * s),
                        .init(0.418, 0.083, 0.093, 0.016, 0.022 * s), .init(0.454, 0.071, 0.076, 0, 0.017 * s, -0.023),
                        .init(0.483, 0.084, 0.085, -0.012, 0.015 * s), .init(0.531, 0.077, 0.082, -0.017, 0.011 * s),
                        .init(0.568, 0.085, 0.095, -0.012, 0.01 * s, 0.017), .init(0.587, 0.077, 0.088, -0.009, 0.008 * s),
                        .init(0.639, 0.087, 0.1), .init(0.757, 0.096, 0.114), .init(0.877, 0.104, 0.123, 0.009),
                        .init(0.934, 0.095, 0.11)], at: hip, sides: 20, folds: 0.028)
        pad(.trousers, hip + V3(0.091 * s, 0.737, 0.007), V3(0.023, 0.079, 0.071))
        pad(.webbing, hip + V3(0.098 * s, 0.787, 0.007), V3(0.019, 0.02, 0.074))
        let boot = hip + V3(0.032 * s, 0, 0)
        cut(.rubber, [.init(0, 0.066, 0.143, -0.054), .init(0.009, 0.071, 0.151, -0.054),
                      .init(0.036, 0.074, 0.153, -0.054), .init(0.044, 0.069, 0.145, -0.054)],
            at: boot, sides: 20, roundness: 0.56)
        cut(.leather, [.init(0.039, 0.068, 0.146, -0.054), .init(0.071, 0.071, 0.143, -0.054),
                       .init(0.096, 0.063, 0.128, -0.043), .init(0.109, 0.058, 0.097, -0.019),
                       .init(0.148, 0.061, 0.078), .init(0.202, 0.069, 0.083), .init(0.228, 0.074, 0.081)],
            at: boot, sides: 20, roundness: 0.73)
        cut(.webbing, [.init(0.192, 0.075, 0.089), .init(0.233, 0.077, 0.088)], at: boot)
        for i in 0..<3 {
            pad(.binding, boot + V3(0, 0.121 + Float(i) * 0.022, -0.098 + Float(i) * 0.011), V3(0.041, 0.004, 0.006), sides: 8)
        }
    }
}

/// Each hinge works in the sagittal plane. The second joint is translated
/// to follow the first, so the arm and leg lengths stay constant through a bend.
private struct Hinge {
    let pivot, target: V3
    let cosine, sine: Float

    init(_ pivot: V3, _ target: V3, _ angle: Float) {
        self.pivot = pivot
        self.target = target
        cosine = cosf(angle)
        sine = sinf(angle)
    }

    func rotate(_ p: V3) -> V3 {
        V3(p.x, p.y * cosine - p.z * sine, p.z * cosine + p.y * sine)
    }

    func point(_ p: V3) -> V3 { target + rotate(p - pivot) }
}

private struct Limb {
    let range: Range<Int>
    let side: Float
    let arm: Bool

    func pose(_ vertices: inout [Vertex], phase: Float, stride: Float, lift: Float,
              swimming: Bool, airborne: Bool, sole: SolePose) {
        let swing = cosf(phase) * side, recovery = sinf(phase) * side
        let root: V3, joint: V3
        let upperAngle: Float, lowerAngle: Float
        var toeAngle: Float = 0
        if arm {
            root = V3(0, 1.42, 0)
            joint = V3(0, 1.13, 0.018)
            if swimming {
                upperAngle = 0.64 - 0.96 * swing
                lowerAngle = upperAngle + 0.84 - 0.36 * recovery
            } else if airborne {
                upperAngle = 0.46 * side
                lowerAngle = upperAngle + 0.63
            } else {
                upperAngle = -0.06 - 0.62 * swing * stride
                lowerAngle = upperAngle + 0.13 + (0.28 - 0.23 * swing) * stride
            }
        } else {
            root = V3(0, 0.93, 0)
            joint = V3(0, 0.52, 0)
            if swimming {
                upperAngle = 0.16 + 0.31 * swing
                lowerAngle = upperAngle - 0.54 + 0.25 * recovery
                toeAngle = -0.64
            } else if airborne {
                upperAngle = 0.47 + 0.43 * side
                lowerAngle = upperAngle - 0.91
                toeAngle = -0.32
            } else {
                // Solve two 41 cm links for the ankle above the local support
                // plane. Keep the toe on the slope while the heel is planted.
                let reach = swing * stride * 0.35
                let returning = max(0, -recovery) * stride
                toeAngle = sole.pitch * (1 - returning) - 0.39 * returning
                let ankleRise = 0.11 / cosf(sole.pitch) - 0.11
                let drop = 0.82 + lift - sole.height - 0.205 * returning - ankleRise
                let angle = atan2f(reach, drop)
                let bend = acosf(saturate((reach * reach + drop * drop).squareRoot() / 0.82))
                upperAngle = angle + bend
                lowerAngle = angle - bend
            }
        }
        let upper = Hinge(root, root + V3(0, lift, 0), upperAngle)
        let lower = Hinge(joint, upper.point(joint), lowerAngle)
        let ankle = V3(0, 0.11, 0)
        let foot = Hinge(ankle, lower.point(ankle), toeAngle)
        for i in range {
            var v = vertices[i]
            let p = v.position, n = v.normal
            let a, b: Hinge
            let weight: Float
            if !arm && p.y < 0.26 {
                a = foot; b = lower
                weight = saturate((p.y - 0.15) / 0.11)
            } else {
                a = lower; b = upper
                weight = saturate((p.y - joint.y) * 8 + 0.5)
            }
            if weight == 0 || weight == 1 {
                let hinge = weight == 0 ? a : b
                v.position = hinge.point(p)
                v.normal = hinge.rotate(n)
            } else {
                v.position = mix(a.point(p), b.point(p), weight)
                v.normal = normalized(mix(a.rotate(n), b.rotate(n), weight))
            }
            vertices[i] = v
        }
    }
}

enum Traveler {
    /// First-person play can cut directly to a reverse shot of the traveler.
    /// Assemble the shared body and its three 512-pixel atlases with the level.
    static let cinematicTextures: [Texture2D] = {
        _ = body
        _ = rig
        let fabric = TravelerFabric.material
        return [fabric.albedo, fabric.normalMap, fabric.orm].compactMap { $0 }
    }()

    private static let body: (gear: Mesh, skin: Mesh, hair: Mesh) = {
        var p = Pattern(), skin = Pattern(), hair = Pattern()
        p.jacket()
        p.head(skin: &skin, hair: &hair)
        p.rucksack()
        return (p.mesh, skin.mesh, hair.mesh)
    }()

    private static let rig: (rest: Mesh, limbs: [Limb]) = {
        var p = Pattern(), limbs = [Limb]()
        for s: Float in [-1, 1] {
            let first = p.vertices.count
            p.arm(s)
            let split = p.vertices.count
            p.leg(s)
            limbs.append(Limb(range: first..<split, side: s, arm: true))
            limbs.append(Limb(range: split..<p.vertices.count, side: s, arm: false))
        }
        return (p.mesh, limbs)
    }()

    static func draws(offset: V3, yaw: Float, cycle: Float, stride: Float, breath: Float,
                      swimming: Bool, airborne: Bool, placement: (left: SolePose, right: SolePose)?) -> [Draw] {
        let walking = !airborne && !swimming && stride > 0.01
        let step = walking ? cosf(cycle) * stride : 0
        let left = placement?.left ?? SolePose(), right = placement?.right ?? SolePose()
        let lift = swimming ? 0.037 * sinf(cycle) : min(0, left.height, right.height) - 0.08 * step * step
        let sway = swimming ? 0.22 * cosf(cycle) : 0.095 * step
        let chest = offset + V3(0, lift + 0.005 * sinf(breath), 0)
        let limbs: Mesh
        if walking || swimming || airborne || left != SolePose() || right != SolePose() {
            var vertices = rig.rest.vertices
            for limb in rig.limbs {
                limb.pose(&vertices, phase: cycle, stride: stride, lift: lift, swimming: swimming, airborne: airborne,
                          sole: limb.side < 0 ? left : right)
            }
            limbs = Mesh(deforming: rig.rest, vertices: vertices)
        } else {
            limbs = rig.rest
        }
        let fabric = TravelerFabric.material
        var skin = fabric, hair = fabric
        skin.kind = .skin
        hair.kind = .hair
        return [Draw(mesh: body.gear, material: fabric, offset: chest, yaw: yaw + sway),
                Draw(mesh: body.skin, material: skin, offset: chest, yaw: yaw + sway),
                Draw(mesh: body.hair, material: hair, offset: chest, yaw: yaw + sway),
                Draw(mesh: limbs, material: fabric, offset: offset, yaw: yaw)]
    }
}
