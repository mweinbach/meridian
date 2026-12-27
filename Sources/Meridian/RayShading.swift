import Foundation

struct RaySampler {
    private var state: UInt32

    // Each path has its own stream. Tile order, early termination and the number
    // of workers never influence the samples of another path.
    // A nonzero frame seed decorrelates sequences; hash(0) is zero, so seed 0
    // reproduces the original still-image streams bit for bit.
    init(pixel: Int, sample: Int, seed: UInt32 = 0) {
        state = Self.hash(UInt32(pixel)) &+ (UInt32(sample) &* 0x9e3779b9) &+ Self.hash(seed)
    }

    static func hash(_ value: UInt32) -> UInt32 {
        var v = (value ^ (value >> 16)) &* 0x7feb352d
        v = (v ^ (v >> 15)) &* 0x846ca68b
        return v ^ (v >> 16)
    }

    mutating func next() -> Float {
        state &+= 0x632be5ab
        return Float(Self.hash(state) >> 8) * 0x1p-24
    }

    // A randomly shifted low-discrepancy R2 sequence within the pixel.
    static func offset(pixel: Int, sample: Int, samples: Int, seed: UInt32 = 0) -> V2 {
        if samples == 1 { return V2(repeating: 0.5) }
        let p = UInt32(pixel), s = UInt32(sample)
        let x = hash(p) &+ (s &* 0xc13fa9a9) &+ hash(seed)
        let y = hash(p ^ 0xa511e9b3) &+ (s &* 0x91e10da5) &+ hash(seed &* 0x2545f491)
        return V2(Float(x >> 8), Float(y >> 8)) * 0x1p-24
    }
}

func rayLuminance(_ color: V3) -> Float { dot(color, V3(0.2126, 0.7152, 0.0722)) }

struct RayFrame: Sendable {
    let x, y, z: V3

    init(_ normal: V3) {
        z = normal
        x = normalized(cross(abs(normal.y) > 0.95 ? V3(1, 0, 0) : V3(0, 1, 0), normal))
        y = cross(normal, x)
    }

    init(x: V3, y: V3, z: V3) {
        self.x = x; self.y = y; self.z = z
    }

    func world(_ p: V3) -> V3 { x * p.x + y * p.y + z * p.z }

    static func spherical(_ cosine: Float, _ angle: Float) -> V3 {
        let radius = max(0, 1 - cosine * cosine).squareRoot()
        return V3(radius * cosf(angle), radius * sinf(angle), cosine)
    }
}

private struct RayTexture {
    let uv: SoftwareUV
    let heightGradient: V2
    let tangent, bitangent: V3
    let box: BoxTaps?
    let fork: ForkTaps?

    init(_ hit: RayHit, draw: Draw, direction: V3, footprint: Float) {
        let mesh = draw.mesh, i = hit.triangle
        let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[i + 1])]
        let c = mesh.vertices[Int(mesh.indices[i + 2])]
        let ab = draw.transform(b.position - a.position) - draw.offset
        let ac = draw.transform(c.position - a.position) - draw.offset
        let s = b.uv - a.uv, t = c.uv - a.uv
        let n = hit.geometric
        // Intersect a ray cone with the tangent plane. The long axis grows
        // at grazing angles. Convert both axes into UV derivatives for mips.
        let incidence = min(1, max(0.001, -dot(direction, n)))
        let lateral = cross(direction, n)
        let minor = dot(lateral, lateral) > 1e-8 ? normalized(lateral) : RayFrame(n).x
        let dx = minor * footprint, dy = cross(n, minor) * (footprint / incidence)
        heightGradient = V2(dx.y, dy.y) / 8
        box = draw.material.boxBlend.map { BoxTaps($0, draw: draw, a, b, c, at: hit.weights, dx: dx, dy: dy) }
        fork = draw.material.forked ? ForkTaps(draw, triangle: i, at: hit.weights, dx: dx, dy: dy) : nil
        let area = dot(n, cross(ab, ac))
        let scale: Float = area == 0 ? 0 : 1 / area
        let ds = cross(ac, n) * scale, dt = cross(n, ab) * scale
        uv = SoftwareUV(uv: hit.uv, dx: s * dot(dx, ds) + t * dot(dx, dt),
                        dy: s * dot(dy, ds) + t * dot(dy, dt))
        let det = s.x * t.y - s.y * t.x
        let sign: Float = det == 0 ? 0 : (det < 0 ? -1 : 1)
        tangent = (ab * t.y - ac * s.y) * sign
        bitangent = (ac * s.x - ab * t.x) * sign
    }

    func sampled(_ map: Texture2D, around n: V3) -> (normal: V3, encoded: V3) {
        if let box { return box.mapped(map, around: n) }
        if let fork { return fork.mapped(map, around: n) }
        let encoded = uv.detail(map)
        return (mapped(n, encoded), encoded)
    }

    func mapped(_ n: V3, _ encoded: V3) -> V3 {
        let t = normalized(tangent - n * dot(tangent, n))
        let b = cross(n, t)
        let handedness = dot(b, bitangent)
        guard handedness != 0 else { return n }
        let m = encoded * 2 - V3(repeating: 1)
        return normalized(t * m.x + b * (handedness < 0 ? -m.y : m.y) + n * m.z)
    }
}

extension Material {
    /// Emission a traced ray sees. A camera ray filters the map over its
    /// footprint. A scattered ray reads it unfiltered, exactly as direct
    /// sampling does, so the two estimates weigh the same light.
    func tracedEmission(_ hit: RayHit, draw: Draw, direction: V3, footprint: Float, primary: Bool) -> V3 {
        guard let emissionMap, emission != .zero else { return emission }
        guard primary else {
            return emitted(draw, triangle: hit.triangle, at: V2(hit.weights.y, hit.weights.z))
        }
        let texture = RayTexture(hit, draw: draw, direction: direction, footprint: footprint)
        let texel = texture.box?.rgb(emissionMap) ?? texture.fork?.rgb(emissionMap) ?? texture.uv.rgb(emissionMap)
        return emission * V3(max(0, texel.x), max(0, texel.y), max(0, texel.z))
    }
}

extension SoftwareSurface {
    static func traced(_ hit: RayHit, draw: Draw, view: V3, position: V3, footprint: Float,
                       lighting: SoftwareLighting) -> SoftwareSurface {
        let material = draw.material
        if material.kind == .water, let ocean = lighting.ocean, ocean.hasCoastalSurface {
            let point = lighting.coastalWater(material, ocean: ocean, wave: hit.uv, at: position,
                                              geometric: hit.normal, view: view, pixel: footprint)
            let n = dot(point.normal, view) > 0 && dot(point.normal, hit.geometric) > 0 ? point.normal : hit.normal
            let water = Material(color: point.medium, roughness: point.roughness, kind: .water)
            var surface = SoftwareSurface(water, n, SoftwareUV(uv: hit.uv, dx: .zero, dy: .zero))
            surface.seaFoam = point.foam
            return surface
        }
        let weather = lighting.surfaceWeather(at: position, kind: material.kind)
        if material.kind == .standard || material.kind == .foliage {
            if material.shader == nil && material.albedo == nil && material.normalMap == nil && material.orm == nil
                && !material.hasPrincipledMaps && (material.anisotropy ?? 0) == 0 {
                var plain = SoftwareSurface(material, hit.normal, SoftwareUV(uv: hit.uv, dx: .zero, dy: .zero))
                plain.applyWeather(weather.wetness)
                plain.applyBasinFilm(lighting,material:material,at:position)
                return plain
            }
        }
        let texture = RayTexture(hit, draw: draw, direction: -view, footprint: footprint)
        var uv = texture.uv
        if material.kind == .liquid {
            var s = lighting.liquidFinish(draw, triangle: hit.triangle, uv: uv, normal: hit.normal,
                                          view: view, position: position, footprint: footprint,
                                          mappedNormal: texture.mapped)
            if dot(s.normal, hit.geometric) <= 0 { s.normal = hit.normal }
            return s
        }
        if material.kind == .water {
            let coordinates = lighting.ocean == nil ? uv.uv : (lighting.originXZ + V2(position.x, position.z)) / 16
            uv = SoftwareUV(uv: coordinates + V2(-0.009, 0.004) * lighting.waterTime, dx: uv.dx, dy: uv.dy)
        }
        var s = SoftwareSurface(material, hit.normal, uv, facing: dot(hit.normal, view), skin: weather.skin,
                                factors: texture.box.flatMap { box in material.orm.map(box.sample) }
                                    ?? texture.fork.flatMap { fork in material.orm.map(fork.sample) })
        if material.kind == .terrain {
            s.terrain(material, uv, height: lighting.height + position.y, heightGradient: texture.heightGradient)
        } else if material.kind == .water {
            if lighting.ocean == nil { s.base *= material.albedo.map { uv.rgb($0) } ?? V3(0.025, 0.145, 0.164) }
            if let map = material.normalMap {
                let m = uv.rgb(map) - V3(repeating: 0.5)
                let slope = V3(m.x, 0, m.y) * (hit.normal.y * 0.68)
                s.normal = normalized(hit.normal + slope)
            }
        } else {
            if let map = material.albedo {
                if material.corneaRadius > 0 && s.character.mask > 0 {
                    s.eyeColor(map, radius: material.corneaRadius, uv: uv, view: view,
                               tangent: texture.tangent, bitangent: texture.bitangent)
                } else { s.base *= texture.box?.rgb(map) ?? texture.fork?.rgb(map) ?? uv.rgb(map) }
            }
            if let map = material.normalMap {
                let (mapped, sample) = texture.sampled(map, around: hit.normal)
                s.normal = mapped
                s.filterNormal(sample)
            }
        }
        if dot(s.normal, view) <= 0 || dot(s.normal, hit.geometric) <= 0 { s.normal = hit.normal }
        if material.kind == .glass && !ThinGlass.validNormal(s.normal, geometric: hit.geometric, view: view) {
            s.normal = hit.normal
        }
        if material.kind == .hair { s.character.orient(texture.bitangent, normal: s.normal) }
        if (material.anisotropy ?? 0) > 0 { s.tangent = texture.tangent }
        if material.kind != .water && material.kind != .glass {
            s.applyWeather(weather.wetness)
            s.applyBasinFilm(lighting,material:material,at:position)
        }
        return s
    }
}

struct RayBSDF {
    let guide: CausticGuide?
    let specularWater: Bool
    let character: CharacterLighting
    let frame: RayFrame
    let diffuse, f0, view: V3
    let alpha, specularProbability: Float
    let principled: PrincipledBSDF?
    private let visibleScale: Float

    init(_ surface: SoftwareSurface, view: V3, water: Bool, face: V3? = nil, frontFace: Bool = true,
         relativeIOR: Float? = nil, guide: CausticGuide? = nil) {
        self.guide = guide
        specularWater = water && relativeIOR != nil
        character = surface.character
        frame = RayFrame(surface.normal)
        self.view = view
        let base = V3(saturate(surface.base.x), saturate(surface.base.y), saturate(surface.base.z))
        let glass = character.kind == .glass
        if !water && !glass, let p = surface.principled, p.hasShadingLayers {
            principled = PrincipledBSDF(surface, params: p, view: view, face: face ?? surface.normal, frontFace: frontFace,
                                        relativeIOR: relativeIOR, guide: guide)
        } else {
            principled = nil
        }
        if water { diffuse = SoftwareCoast.bubbles * surface.seaFoam }
        else { diffuse = glass ? .zero : base * (1 - surface.metallic) }
        let dielectric = V3(repeating: character.hasCornea ? Float(0.021) : 0.04)
        if glass { f0 = V3(repeating: ThinGlass.frontReflectance) }
        else { f0 = water ? V3(repeating: 0.0204) : mix(dielectric, base, surface.metallic) }
        let roughness = water ? max(0.105, surface.roughness) : surface.roughness
        alpha = roughness * roughness
        let nv = max(0.00001, dot(surface.normal, view))
        let grazing = 1 - saturate(nv), square = grazing * grazing
        let f = rayLuminance(f0)
        let specular = f + (1 - f) * square * square * grazing
        let lambert = rayLuminance(diffuse) * (1 - specular)
        specularProbability = lambert > 0 ? min(0.95, max(0.05, specular / (specular + lambert))) : 1
        let a2 = alpha * alpha
        // Smith G1(view) / (4 cos(view)). Also used by the VNDF reflection PDF.
        visibleScale = 0.5 / (nv + (a2 + (1 - a2) * nv * nv).squareRoot())
    }

    /// Cook-Torrance reflected radiance factor (including cos light) and the
    /// matching solid-angle density of the *mixture*, not just the chosen lobe.
    func evaluate(_ light: V3, plate: Bool = false) -> (factor: V3, pdf: Float) {
        if let principled { return principled.evaluate(light) }
        let nl = dot(frame.z, light)
        // The offline liquid branch already follows both specular directions.
        // Only the diffuse sea foam needs a separate direct light connection.
        if specularWater { return (diffuse * (max(0, nl) / Float.pi), 0) }
        guard nl > 0 else { return (character.response(.zero, base: diffuse, normal: frame.z, view: view,
                                                       light: light, roughness: alpha.squareRoot()), 0) }
        let h = normalized(view + light)
        let nh = saturate(dot(frame.z, h))
        let grazing = 1 - saturate(dot(view, h)), square = grazing * grazing
        let one = V3(repeating: 1)
        let fresnel = plate ? V3(repeating: ThinGlass.reflectance(dot(view, h)))
            : f0 + (one - f0) * (square * square * grazing)
        let a2 = alpha * alpha
        let d = (1 - nh * nh) + a2 * nh * nh
        let specularPDF = a2 * visibleScale / (Float.pi * d * d)
        let masking = 2 * nl / (nl + (a2 + (1 - a2) * nl * nl).squareRoot())
        let diffusePDF = nl / Float.pi
        var reflectionPDF = specularPDF
        if let film = character.film {
            let narrow = film.alpha(alpha), a2 = narrow * narrow
            let nv = max(0.00001, dot(frame.z, view))
            let d = (1 - nh * nh) + a2 * nh * nh
            let scale = 0.5 / (nv + (a2 + (1 - a2) * nv * nv).squareRoot())
            let filmPDF = a2 * scale / (Float.pi * d * d)
            reflectionPDF += (filmPDF - reflectionPDF) * (film.weight * character.mask)
        }
        let diffuseDensity = guide?.density(light, cosinePDF: diffusePDF) ?? diffusePDF
        let pdf = diffuseDensity * (1 - specularProbability) + reflectionPDF * specularProbability
        let factor = diffuse * (one - fresnel) * diffusePDF + fresnel * (specularPDF * masking)
        return (character.response(factor, base: diffuse, normal: frame.z, view: view,
                                   light: light, roughness: alpha.squareRoot()), pdf)
    }

    func sample(_ rng: inout RaySampler) -> (direction: V3, specular: Bool) {
        if let principled {
            let s = principled.sample(&rng)
            guard s.kind == .reflect else { return (-frame.z, false) }
            return (s.direction, !s.blurry)
        }
        let choice = rng.next()
        let angle = (2 * Float.pi) * rng.next()
        if choice >= specularProbability {
            if let guide { return (guide.sample(frame, u: rng.next(), angle: angle), false) }
            return (frame.world(RayFrame.spherical(rng.next().squareRoot(), angle)), false)
        }
        // Split the specular interval between the two visible-normal
        // distributions using the same weights as the mixture PDF.
        var alpha = self.alpha
        if let film = character.film, choice < specularProbability * film.weight * character.mask {
            alpha = film.alpha(alpha)
        }
        // GGX visible normals via a spherical cap in stretched view space.
        // Unstretch the sampled microfacet, then reflect about it.
        let v = normalized(V3(alpha * dot(view, frame.x), alpha * dot(view, frame.y), dot(view, frame.z)))
        let cap = RayFrame.spherical(1 - rng.next() * (1 + v.z), angle)
        let m = cap + v
        let half = frame.world(normalized(V3(alpha * m.x, alpha * m.y, max(0, m.z))))
        return (half * (2 * dot(half, view)) - view, true)
    }
}
