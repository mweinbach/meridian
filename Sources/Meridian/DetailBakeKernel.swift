import Foundation

/// Everything one texel of a bake reads, as one immutable value. Each band
/// takes its own copy, so the inner loops read plain arrays and raw output
/// pointers and never contend for shared reference counts.
struct DetailBakeKernel: @unchecked Sendable {
    struct Sample {
        var lowTriangle = 0, highTriangle = 0, occluder = 0
        var weights = V3.zero, highWeights = V3.zero
        var point = V3.zero, normal = V3.zero, tangent = V3.zero, bitangent = V3.zero
        var hit = V3.zero, highNormal = V3.zero, face = V3.zero
    }

    /// The channels of one output map, nil when it is not computed.
    struct Output {
        var x, y, z: UnsafeMutablePointer<Float>?
    }

    let high, low: DetailBakeSurface
    let trees: [SurfaceTree]
    let global: [[Int32]]
    let groupOfLowPart, occluderOfLowPart: [Int]
    let cage: DetailBakeCage
    let tangents: [(V3, V3)]
    let hemisphere: [V3]
    let curvature: [Float]
    let identity: [Int32]
    let colors: [V3]
    let albedo, orm, glow: [Texture2D?]
    let tint, emission: [V3]
    let roughness, metallic: [Float]
    let outputs: [Output]
    let flipGreen: Bool
    let occlusionDistance, cavityDistance, thicknessDistance, curvatureRadius, epsilon: Float

    init(high: DetailBakeSurface, low: DetailBakeSurface, groups: DetailBakeGroups, cage: DetailBakeCage, options: DetailBakeOptions,
         planes: [DetailBakeMap: TexturePlane], identity: [Int32], colors: [V3]) {
        self.high = high
        self.low = low
        trees = groups.trees
        global = groups.global
        groupOfLowPart = groups.ofLowPart
        occluderOfLowPart = groups.occluders
        self.cage = cage
        // The renderers' own frame: dP/du and dP/dv of each triangle.
        tangents = (0..<low.triangles.count).map { t in
            let (a, b, c) = low.corners(t)
            let e1 = low.positions[b] - low.positions[a], e2 = low.positions[c] - low.positions[a]
            let s = low.uvs[b] - low.uvs[a], q = low.uvs[c] - low.uvs[a]
            let det = s.x * q.y - s.y * q.x
            guard det != 0 else { return (.zero, .zero) }
            return ((e1 * q.y - e2 * s.y) / det, (e2 * s.x - e1 * q.x) / det)
        }
        let rays = options.rays
        hemisphere = (0..<rays).map { i in
            let s = (Float(i) + 0.5) / Float(rays), a = Float(i) * 2.39996323
            return V3(cosf(a) * sqrtf(s), sinf(a) * sqrtf(s), sqrtf(1 - s))
        }
        let diagonal = max(high.diagonal, 1e-6)
        occlusionDistance = options.occlusionDistance ?? 0.25 * diagonal
        cavityDistance = options.cavityDistance ?? 0.02 * diagonal
        thicknessDistance = options.thicknessDistance ?? 0.25 * diagonal
        curvatureRadius = options.curvatureRadius ?? 0.01 * diagonal
        epsilon = max(1e-5 * diagonal, 1e-7)
        curvature = options.computed.contains(.curvature) ? high.curvature() : []
        self.identity = identity
        self.colors = colors
        let materials = high.parts.map(\.material)
        albedo = materials.map(\.albedo)
        orm = materials.map(\.orm)
        glow = materials.map(\.emissionMap)
        tint = materials.map(\.color)
        emission = materials.map(\.emission)
        roughness = materials.map(\.roughness)
        metallic = materials.map(\.metallic)
        outputs = DetailBakeMap.allCases.map { map in
            guard let plane = planes[map] else { return Output() }
            let c = plane.channels.map { $0.baseAddress }
            return c.count == 3 ? Output(x: c[0], y: c[1], z: c[2]) : Output(x: c[0])
        }
        flipGreen = options.flipGreen
    }

    @inline(__always) func wants(_ map: DetailBakeMap) -> Bool { outputs[map.slot].x != nil }

    @inline(__always) private func put(_ map: DetailBakeMap, _ i: Int, _ v: V3) {
        let o = outputs[map.slot]
        guard let x = o.x, let y = o.y, let z = o.z else { return }
        x[i] = v.x
        y[i] = v.y
        z[i] = v.z
    }

    @inline(__always) private func put(_ map: DetailBakeMap, _ i: Int, _ v: Float) { outputs[map.slot].x?[i] = v }

    /// The ray of one low sample and where it meets the high model.
    @inline(__always) func sample(_ t: Int, _ w: V3) -> Sample? {
        let (a, b, c) = low.corners(t)
        var s = Sample()
        s.lowTriangle = t
        s.weights = w
        s.point = low.positions[a] * w.x + low.positions[b] * w.y + low.positions[c] * w.z
        var n = normalized(low.normals[a] * w.x + low.normals[b] * w.y + low.normals[c] * w.z)
        if n == .zero { n = normalized(cross(low.positions[b] - low.positions[a], low.positions[c] - low.positions[a])) }
        s.normal = n
        let part = Int(low.triangleParts[t]), group = groupOfLowPart[part]
        s.occluder = occluderOfLowPart[part]
        let ray = cage.ray(low, t, w, at: s.point, normal: n)
        guard let hit = trees[group].raycast(from: ray.origin, direction: ray.direction, within: ray.reach, frontOnly: true)
            ?? trees[group].raycast(from: ray.origin, direction: ray.direction, within: ray.reach) else { return nil }
        s.highTriangle = global[group].isEmpty ? hit.triangle : Int(global[group][hit.triangle])
        s.highWeights = hit.weights
        s.hit = hit.position
        s.face = hit.normal
        s.highNormal = high.normal(s.highTriangle, hit.weights)
        // The tangent frame every renderer rebuilds: dP/du projected off the normal, and
        // the bitangent turned to agree with dP/dv, so mirrored charts flip it.
        let (dpdu, dpdv) = tangents[t]
        let tangent = normalized(dpdu - n * dot(n, dpdu))
        if tangent != .zero {
            let b0 = cross(n, tangent)
            s.tangent = tangent
            s.bitangent = dot(b0, dpdv) < 0 ? -b0 : b0
        }
        return s
    }

    @inline(__always) private func tangentSpace(_ v: V3, _ s: Sample) -> V3 {
        guard s.tangent != .zero else { return V3(0, 0, 1) }
        let m = V3(dot(v, s.tangent), dot(v, s.bitangent), dot(v, s.normal))
        return flipGreen ? V3(m.x, -m.y, m.z) : m
    }

    @inline(__always) private static func spin(_ x: Int, _ y: Int) -> Float {
        var h = UInt32(truncatingIfNeeded: x) &* 0x9E37_79B1 ^ UInt32(truncatingIfNeeded: y) &* 0x85EB_CA77
        h ^= h >> 15
        h &*= 0x2C1B_3C6D
        h ^= h >> 12
        h &*= 0x297A_2D39
        h ^= h >> 15
        return Float(h >> 8) / 16_777_216
    }

    /// Write one texel from its hits. Returns the hemisphere rays traced.
    func write(_ hits: [Sample], x: Int, y: Int, at i: Int, band: inout DetailBakeTracer.Band) -> Int {
        let share = 1 / Float(hits.count)
        if wants(.normal) {
            var sum = V3.zero
            for s in hits { sum += tangentSpace(s.highNormal, s) }
            let m = normalized(sum)
            put(.normal, i, (m == .zero ? V3(0, 0, 1) : m) * 0.5 + V3(repeating: 0.5))
        }
        if wants(.objectNormal) {
            var sum = V3.zero
            for s in hits { sum += s.highNormal }
            put(.objectNormal, i, normalized(sum) * 0.5 + V3(repeating: 0.5))
        }
        if wants(.height) {
            var sum: Float = 0
            for s in hits { sum += dot(s.hit - s.point, s.normal) }
            let h = sum * share
            band.heightLow = min(band.heightLow, h)
            band.heightHigh = max(band.heightHigh, h)
            put(.height, i, h)
        }
        if wants(.position) {
            var p = V3.zero
            for s in hits { p += s.hit }
            p *= share
            let extent = high.high - high.low
            put(.position, i, V3(extent.x > 0 ? (p.x - high.low.x) / extent.x : 0.5, extent.y > 0 ? (p.y - high.low.y) / extent.y : 0.5,
                                 extent.z > 0 ? (p.z - high.low.z) / extent.z : 0.5))
        }
        if wants(.curvature) {
            var k: Float = 0
            for s in hits {
                let (a, b, c) = high.corners(s.highTriangle)
                k += curvature[a] * s.highWeights.x + curvature[b] * s.highWeights.y + curvature[c] * s.highWeights.z
            }
            put(.curvature, i, saturate(0.5 + 0.5 * k * share * curvatureRadius))
        }
        if wants(.id) { put(.id, i, colors[Int(identity[Int(high.triangleParts[hits[0].highTriangle])])]) }
        if wants(.color) || wants(.roughness) || wants(.metallic) || wants(.emission) {
            var color = V3.zero, rough: Float = 0, metal: Float = 0, glowing = V3.zero
            for s in hits {
                let part = Int(high.triangleParts[s.highTriangle])
                let (a, b, c) = high.corners(s.highTriangle), w = s.highWeights
                let uv = high.uvs[a] * w.x + high.uvs[b] * w.y + high.uvs[c] * w.z
                let base = albedo[part]?.sample(uv, lod: 0) ?? V4(repeating: 1)
                color += tint[part] * V3(base.x, base.y, base.z)
                let factors = orm[part]?.sample(uv, lod: 0) ?? V4(repeating: 1)
                rough += roughness[part] * factors.y
                metal += metallic[part] * factors.z
                let light = glow[part]?.sample(uv, lod: 0) ?? V4(repeating: 1)
                glowing += emission[part] * V3(light.x, light.y, light.z)
            }
            put(.color, i, color * share)
            put(.roughness, i, rough * share)
            put(.metallic, i, metal * share)
            put(.emission, i, glowing * share)
        }
        let open = wants(.occlusion) || wants(.bentNormal), cavity = wants(.cavity), thickness = wants(.thickness)
        guard open || cavity || thickness else { return 0 }
        // The rays of a texel are shared out among its hits, each turned by
        // the same per-texel angle so neighbours do not repeat one pattern.
        let angle = Self.spin(x, y) * 2 * .pi, cosine = cosf(angle), sine = sinf(angle)
        var blocked = 0, shallow = 0, through: Float = 0, bent = V3.zero, traced = 0
        for (r, direction) in hemisphere.enumerated() {
            let s = hits[r % hits.count], n = s.highNormal
            let u = normalized(cross(abs(n.x) < 0.8 ? V3(1, 0, 0) : V3(0, 1, 0), n)), v = cross(n, u)
            let local = V3(direction.x * cosine - direction.y * sine, direction.x * sine + direction.y * cosine, direction.z)
            let d = u * local.x + v * local.y + n * local.z
            let face = dot(s.face, n) < 0 ? -s.face : s.face
            let start = s.hit + face * epsilon
            if open {
                traced += 1
                if trees[s.occluder].blocks(from: start, to: start + d * occlusionDistance, margin: epsilon) { blocked += 1 }
                else { bent += tangentSpace(d, s) }
            }
            if cavity {
                traced += 1
                if trees[s.occluder].blocks(from: start, to: start + d * cavityDistance, margin: epsilon) { shallow += 1 }
            }
            if thickness {
                traced += 1
                let inside = s.hit - face * epsilon
                through += min(thicknessDistance, trees[s.occluder].raycast(from: inside, direction: -d, within: thicknessDistance)?.distance
                               ?? thicknessDistance)
            }
        }
        let count = Float(hemisphere.count)
        put(.occlusion, i, 1 - Float(blocked) / count)
        put(.cavity, i, 1 - Float(shallow) / count)
        put(.thickness, i, through / (count * thicknessDistance))
        if wants(.bentNormal) {
            let m = normalized(bent)
            put(.bentNormal, i, (m == .zero ? tangentSpace(hits[0].highNormal, hits[0]) : m) * 0.5 + V3(repeating: 0.5))
        }
        return traced
    }
}

extension DetailBakeMap {
    /// The map's place in `allCases`, a constant for each case.
    @inline(__always) var slot: Int {
        switch self {
        case .normal: 0
        case .objectNormal: 1
        case .height: 2
        case .occlusion: 3
        case .curvature: 4
        case .cavity: 5
        case .thickness: 6
        case .bentNormal: 7
        case .position: 8
        case .id: 9
        case .color: 10
        case .roughness: 11
        case .metallic: 12
        case .emission: 13
        case .orm: 14
        }
    }
}
