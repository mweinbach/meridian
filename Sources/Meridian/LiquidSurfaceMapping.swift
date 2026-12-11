import Foundation

extension LiquidSettings {
    var rippleFrequencies: V4 {
        LiquidSurface.rippleFrequencies(gravity: length(gravity), density: Float(massDensity),
                                        surfaceTension: surfaceTension ?? 0.073)
    }
}

extension LiquidSurface {
    private static let waveNumbers = V4(length(V3(31, 12, 17)), length(V3(-34, 29, 74)),
                                        length(V3(153, -68, -53)), length(V3(85, 149, 311)))

    static func rippleStrength(rates: V4, viscosity: Double) -> V4 {
        var result = V4(repeating: 1)
        if viscosity > 0 {
            for i in 0..<4 {
                result[i] = WorldPhysics.rippleTransfer(k: waveNumbers[i], omega: rates[i], viscosity: Float(viscosity))
            }
        }
        return result
    }

    /// Gravity-capillary dispersion in local metres. Match the four wave
    /// vectors in LiquidShader, with water's surface tension in N/m.
    static func rippleFrequencies(gravity: Float, density: Float, surfaceTension: Float = 0.073) -> V4 {
        let k = waveNumbers
        let capillary = surfaceTension / density
        return (k * (gravity + capillary * k * k)).squareRoot()
    }
}

extension Entity {
    var liquidMapping: UVMapping? {
        guard isFluid, texture != nil || normalMap != nil || orm != nil else { return nil }
        return uv ?? UVMapping()
    }
}

extension Material {
    @_spi(MeridianShaders) public var hasLiquidMaps: Bool {
        kind == .liquid && (albedo != nil || normalMap != nil || orm != nil)
    }
}

extension Vertex {
    // Matches the normalized short4 vertex format in the Metal and GL players.
    // The solver caps speed at 100 m/s. Limit visual drift to 32 repeats/s
    // per axis so steep or very small charts cannot produce unbounded rates.
    private static let liquidRange = V4(100, 1, 32, 32)

    var liquidSample: V4 {
        get { V4(liquid) * (Self.liquidRange / 32767) }
        set {
            let unit = (newValue / Self.liquidRange).clamped(lowerBound: V4(repeating: -1),
                                                            upperBound: V4(repeating: 1))
            liquid = SIMD4<Int16>((unit * 32767).rounded(.toNearestOrAwayFromZero))
        }
    }
}

extension LiquidSurface {
    /// Reuse the engine's UV charts, including seam splitting and mirroring.
    /// The two flow lanes express motion in the same repeats as those charts.
    static func chart(_ shell: Mesh, mapping: UVMapping, transport: V4 = .zero,
                      velocity: (V3) -> V3) -> Mesh {
        let horizontal = mapping.projection == .original || mapping.projection == .planar
        let c = cosf(mapping.rotation), s = sinf(mapping.rotation)
        func rotate(_ d: V2) -> V2 {
            V2(c * d.x - s * d.y, s * d.x + c * d.y)
        }
        let shift = V2(transport.x, transport.y)
        let mean = V2(transport.z, transport.w)
        if mapping.projection == .box {
            // Each vertex has at most six orthogonal charts. Index them
            // directly instead of hashing three floating-point UV corners
            // per triangle each time the water surface is reconstructed.
            let input = shell.vertices, faces = shell.indices
            var lookup = [UInt32](repeating: .max, count: input.count * 6)
            var result = MeshBuilder(vertices: input.count, triangles: faces.count / 3)
            let origin = V3(shift.x, 0, shift.y), bulk = V3(mean.x, 0, mean.y)
            for i in stride(from: 0, to: faces.count, by: 3) {
                let chart = BoxChart(input[Int(faces[i])].position, input[Int(faces[i + 1])].position,
                                     input[Int(faces[i + 2])].position)
                let side: Int
                switch chart {
                case .x(let sign): side = sign > 0 ? 0 : 1
                case .y(let sign): side = sign > 0 ? 2 : 3
                case .z(let sign): side = sign > 0 ? 4 : 5
                }
                for j in i..<(i + 3) {
                    let index = Int(faces[j]), key = index * 6 + side
                    if lookup[key] == .max {
                        var vertex = input[index]
                        let p = vertex.position
                        let rate = rotate(chart.project(velocity(p) - bulk) * mapping.scale)
                        vertex.liquidSample = V4(vertex.uv.x, vertex.uv.y, rate.x, rate.y)
                        vertex.uv = rotate(chart.project(p - origin) * mapping.scale) + 0.5 + mapping.offset
                        lookup[key] = UInt32(result.vertices.count)
                        result.vertices.append(vertex)
                    }
                    result.indices.append(lookup[key])
                }
            }
            return result.build()
        }
        let center: V2 = mapping.projection == .original ? V2(repeating: 0.5) : .zero
        var vertices = shell.vertices
        for i in vertices.indices {
            let p = vertices[i].position, optics = vertices[i].uv
            var rate = V2.zero
            if horizontal {
                // A translating body must not snap back to the original
                // texture when a phase wraps. Only backtrace local shear.
                let v = velocity(p)
                rate = rotate((V2(v.x, v.z) - mean) * mapping.scale)
                let xy = V2(p.x, p.z) - shift - center
                vertices[i].uv = rotate(xy * mapping.scale) + 0.5 + mapping.offset
            }
            vertices[i].liquidSample = V4(optics.x, optics.y, rate.x, rate.y)
        }
        let packed = Mesh(deforming: shell, vertices: vertices)
        if horizontal { return packed }
        let mesh = packed.mapped(mapping, scale: V3(repeating: 1))

        // On the cylindrical chart, project the tangential current
        // through the actual chart Jacobian. Area weighting keeps a nearly
        // collapsed sliver from determining the rate of a shared vertex.
        let currents = mesh.vertices.map { velocity($0.position) }
        var sums = [V3](repeating: .zero, count: currents.count)
        let faces = mesh.indices
        for i in stride(from: 0, to: faces.count, by: 3) {
            let a = mesh.vertices[Int(faces[i])], b = mesh.vertices[Int(faces[i + 1])]
            let d = mesh.vertices[Int(faces[i + 2])]
            let u = b.position - a.position, v = d.position - a.position
            let normal = cross(u, v), area = length(normal)
            guard area > 0 else { continue }
            let n = normal / area
            let du = b.uv - a.uv, dv = d.uv - a.uv
            let s = cross(v, n), t = cross(n, u)
            for j in i..<(i + 3) {
                let index = Int(faces[j]), velocity = currents[index]
                let delta = du * dot(velocity, s) + dv * dot(velocity, t)
                sums[index] += V3(delta.x, delta.y, area)
            }
        }
        vertices = mesh.vertices
        for i in vertices.indices where sums[i].z > 0 {
            let optics = vertices[i].liquidSample, rate = sums[i] / sums[i].z
            vertices[i].liquidSample = V4(optics.x, optics.y, rate.x, rate.y)
        }
        return Mesh(deforming: mesh, vertices: vertices)
    }
}

extension Draw {
    /// Only mapped liquid fragments need these extra interpolants. Recover
    /// them in tank space from the original triangle, even after near-plane
    /// clipping. All other software triangles retain their existing footprint.
    func liquidSample(triangle i: Int, at position: V3, uv: V2) -> V4 {
        guard material.hasLiquidMaps else { return V4(uv.x, uv.y, 0, 0) }
        let indices = mesh.indices, vertices = mesh.vertices
        let a = vertices[Int(indices[i])], b = vertices[Int(indices[i + 1])], c = vertices[Int(indices[i + 2])]
        let u = b.position - a.position, v = c.position - a.position
        let n = cross(u, v), areaSquared = dot(n, n)
        guard areaSquared > 0 else { return a.liquidSample }
        let p = unrotate(position - offset) / scale - a.position
        let x = saturate(dot(cross(p, v), n) / areaSquared)
        let y = min(1 - x, saturate(dot(cross(u, p), n) / areaSquared))
        return a.liquidSample * (1 - x - y) + b.liquidSample * x + c.liquidSample * y
    }
}
