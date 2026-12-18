import Foundation

/// Two half-period-offset flow maps avoid accumulating unbounded shear.
/// Each chart resets while its weight and its time derivative are zero.
struct LiquidCoordinates {
    let first, second: SoftwareUV
    let blend: Float

    init(_ source: SoftwareUV, velocity: V2, seconds: Float) {
        let cycles = seconds * 2
        let phase = cycles - floorf(cycles)
        let other = phase < 0.5 ? phase : phase - 1
        first = SoftwareUV(uv: source.uv - velocity * ((phase - 0.5) * 0.5), dx: source.dx, dy: source.dy)
        second = SoftwareUV(uv: source.uv - velocity * (other * 0.5), dx: source.dx, dy: source.dy)
        blend = velocity == .zero ? 0 : softwareSmooth(0, 1, abs(2 * phase - 1))
    }

    func sample(_ map: Texture2D) -> V4 {
        let a = first.sample(map)
        return blend == 0 ? a : a + (second.sample(map) - a) * blend
    }

    func rgb(_ map: Texture2D) -> V3 {
        let m = sample(map)
        return V3(m.x, m.y, m.z)
    }
}

func liquidAbsorption(_ base: V3) -> V3 {
    var extinction = V3.zero
    for c in 0..<3 { extinction[c] = 0.12 - 0.47 * logf(max(0.007, min(1, base[c]))) }
    return extinction
}

extension SoftwareLighting {
    /// Shared by the raster and path tracers. The material uses its own UV
    /// chart so a bright texel or a large repeat count cannot create foam.
    func liquidFinish(_ draw: Draw, triangle: Int, uv: SoftwareUV, normal: V3, view: V3, position: V3,
                      footprint: Float, chord: Float = 0, mappedNormal: (V3, V3) -> V3) -> SoftwareSurface {
        let material = draw.material
        let flow = draw.liquidSample(triangle: triangle, at: position, uv: uv.uv)
        let coordinates = LiquidCoordinates(uv, velocity: V2(flow.z, flow.w), seconds: time)
        let outward = dot(normal, view) >= 0 ? normal : -normal
        var finish = SoftwareSurface(material, outward, uv, factors: material.orm.map(coordinates.sample))
        if let albedo = material.albedo { finish.base *= coordinates.rgb(albedo) }
        if let normals = material.normalMap {
            let encoded = coordinates.rgb(normals)
            let candidate = mappedNormal(outward, encoded)
            if dot(candidate, view) > 0 && dot(candidate, outward) > 0 { finish.normal = candidate }
            finish.filterNormal(encoded)
        }
        // Resolve the same capillary bands and air field as the GPU. Coverage
        // is averaged across small bubble caps on the software rasterizer.
        let p = position - draw.offset
        let speed = max(0, flow.x)
        let thin = material.liquidIsOpen ? 0 : 1 - softwareSmooth(0.14, 0.32, chord)
        let motion = speed / (0.28 + speed), jet = thin * softwareSmooth(0.9, 2.6, speed)
        let air = saturate(flow.y) * (1 - 0.96 * thin * softwareSmooth(1.25, 2.8, flow.x))
        let q = V2(p.x - 0.57 * p.y, p.z + 0.8 * p.y)
        let s = softwareNoise(q * 4.65) - 0.5
        let t = softwareNoise(V2(q.x * 0.83 + q.y * 0.56, q.y * 0.83 - q.x * 0.56) * 9.1) - 0.5
        let shift = V4(5.2 * s + 1.3 * t, 3.5 * s - 6.7 * t, -9.1 * s + 4.2 * t, 7.4 * t + 10.2 * s)
        let phase = material.liquidFrequencies * time - shift
        let a = dot(p, V3(31, 12, 17)) - phase.x, b = dot(p, V3(-34, 29, 74)) - phase.y
        let c = dot(p, V3(153, -68, -53)) - phase.z, d = dot(p, V3(85, 149, 311)) - phase.w
        func wave(_ angle: Float, _ modulation: Float, _ number: Float) -> Float {
            cosf(angle + 0.65 * sinf(modulation)) * (1 - softwareSmooth(0.65, 2.8, number * footprint))
        }
        let strength = material.liquidStrength
        let x = wave(a, b, 37) * strength.x, y = wave(b, c, 86) * strength.y
        let z = wave(c, d, 176) * strength.z, w = wave(d, a, 355) * strength.w
        let slope = V3(0.77, 0.30, 0.42) * x + V3(-0.31, 0.27, 0.68) * y
            + V3(0.49, -0.22, -0.17) * z + V3(0.09, 0.16, 0.32) * w
        let amplitude = 0.051 * motion + 0.12 * jet + 0.092 * air
        let n = finish.normal
        let ripple = normalized(n + (slope - n * dot(n, slope)) * amplitude)
        if dot(ripple, view) > 0 && dot(ripple, outward) > 0 { finish.normal = ripple }
        let mist = 0.32 * jet * saturate(flow.y) * (0.64 + 0.36 * y * z)
        var opacity: Float = 0
        if air > 0.001 {
            let chart = q + V2(slope.x, slope.z) * 0.003
            let warp = V2(softwareNoise(chart * 7.91), softwareNoise(V2(chart.y,chart.x) * 9.7 + 8.46)) - 0.5
            let thread = softwareNoise(chart * 22.4 + warp * 1.63)
            let detail = softwareNoise(chart * 54.2 + warp * 3.6)
            let flakes = (0.86 * (thread - 0.5) + 0.55 * (detail - 0.5)) * (1 - softwareSmooth(0.6, 2.7, footprint * 116))
            opacity = max(0, 0.69 + flakes + 0.09 * x * y + 0.056 * w)
        }
        let opticalDepth = -logf(max(0.0001, 1 - air))
        let foam = 1 - (1 - mist) * expf(-opticalDepth * opacity * 1.36)
        finish.seaFoam = foam
        finish.roughness = max(0.065, finish.roughness) * (1 - foam) + 0.54 * foam
        return finish
    }

    /// Resolve the nearest liquid sheet against the opaque tile underneath.
    /// The path tracers handle multiple entry and exit surfaces explicitly.
    func liquid(_ finish: SoftwareSurface, position: V3, ray: V3, path: Float, bed: V3?,
                glass: SubmergedGlass? = nil) -> V3 {
        let n = finish.normal, foam = finish.seaFoam, roughness = finish.roughness
        let bubbles = V3(0.61, 0.76, 0.81) * foam
        let nv = saturate(-dot(n, ray)), grazing = 1 - nv
        let f = 0.0204 + 0.9796 * powf(grazing, 5)
        let r = ray - 2 * dot(n, ray) * n
        let transmitted = normalized(ray * 0.75 - n * (sqrtf(1 - 0.5625 * (1 - nv * nv)) - 0.75 * nv))
        let environment = (imageLighting?.reflection(r, roughness: roughness) ?? sky(r)) * finish.occlusion
        let diffuse = (imageLighting?.irradiance(n) ?? V3(0.23, 0.32, 0.46)) * finish.occlusion
        let background = bed ?? sky(transmitted)
        let length = min(0.88, max(0.005, path))
        let extinction = liquidAbsorption(finish.base)
        var transmission = V3.zero
        for c in 0..<3 { transmission[c] = expf(-extinction[c] * length) }
        let scatter = finish.base * (0.32 + diffuse)
        var through = scatter + (background - scatter) * transmission
        if let glass { through = glass.composite(through, medium: scatter, extinction: extinction, path: length) }
        let specular = direct(normal: n, view: -ray, position: position, diffuse: bubbles,
                              f0: V3(repeating: 0.0204), roughness: roughness,
                              visible: visibility(position, n))
        return mix(through, environment, f) * (1 - foam) + diffuse * bubbles + specular
    }

    func water(_ material: Material, uv: SoftwareUV, position: V3, ray: V3,
               depth: Float, path: Float, bed: V3?, normal: V3 = V3(0, 1, 0), pixelWidth: Float = 0,
               glass: SubmergedGlass? = nil) -> V3 {
        let visible = visibility(position, V3(0, 1, 0))
        func transmitted(_ medium: V3) -> V3 {
            let extinction = bedAbsorption ?? V3(0.89, 0.41, 0.34)
            var body = medium
            if let bed {
                // The bed was shaded before atmospheric extinction.
                let a = extinction * -path
                let fade: Float = bedAbsorption == nil ? 1 : 1 - softwareSmooth(1.6, 2.6, path)
                body += (bed - medium) * V3(expf(a.x), expf(a.y), expf(a.z)) * fade
            }
            return glass?.composite(body, medium: medium, extinction: extinction, path: path) ?? body
        }

        if let ocean, ocean.hasCoastalSurface {
            let coast = coastalWater(material, ocean: ocean, wave: uv.uv, at: position, geometric: normalized(normal),
                                     view: -ray, pixel: pixelWidth, path: path)
            let n = coast.normal
            let nv = saturate(max(-dot(n, ray), -0.29 * ray.y))
            let grazing = 1 - min(1, sqrtf(nv * nv + (1 - nv * nv) * coast.facetBias))
            let fresnel = 0.0204 + 0.9796 * powf(grazing, 5)
            var reflected = reflectedRadiance(ray, normal: n)
            if coast.facetBias > 0 { reflected *= 0.12 + 0.88 * softwareSmooth(-0.16, 0.09, ray.y + 2 * nv * n.y) }
            let bubbles = SoftwareCoast.bubbles * coast.foam
            let lit = direct(normal: n, view: -ray, position: position, diffuse: bubbles,
                             f0: V3(repeating: 0.0204), roughness: coast.roughness, visible: visible)
            let clear = mix(transmitted(coast.medium), reflected, fresnel)
            return clear * (1 - coast.foam) + oceanAmbient * bubbles + lit
        }

        let time = waterTime
        let p = originXZ + V2(position.x, position.z)
        let wave = uv.uv
        var uv = uv
        let across = V2(-oceanAxis.y, oceanAxis.x)
        if ocean != nil {
            let scale = pixelWidth / (16 * max(0.035, abs(dot(ray, normal))))
            let advected = p - cloudOffset * 14
            let axes = V2((advected * oceanAxis).sum(), (advected * across).sum())
            uv = SoftwareUV(uv: axes / 16, dx: V2(scale, 0), dy: V2(0, scale))
        }
        let footprint = (ocean == nil ? 48 : 16) * max((uv.dx * uv.dx).sum(), (uv.dy * uv.dy).sum()).squareRoot()
        // Integer cycles per 4096 m keep the phase continuous when the local
        // origin rolls over. Filter out waves smaller than a pixel footprint.
        let phase = p * (2 * Float.pi / 4096)
        let a = 703 * phase.x + 253 * phase.y - time * 3.09
        let b = 494 * phase.x - 1519 * phase.y + time * 4.90
        let c = 3421 * phase.x + 1528 * phase.y - time * 7.42
        let swell = 1 - softwareSmooth(1.2, 4.0, footprint)
        let chop = 1 - softwareSmooth(0.42, 1.9, footprint)
        let ripple = 1 - softwareSmooth(0.12, 0.78, footprint)
        let motion = ocean == nil ? V2(-0.009, 0.004) : V2(-0.038, -0.011)
        let drift = SoftwareUV(uv: uv.uv + motion * time, dx: uv.dx, dy: uv.dy)
        var slope = V2(0.033, 0.012) * (cosf(a) * swell)
        slope += V2(0.009, -0.029) * (cosf(b) * chop)
        slope += V2(0.017, 0.008) * (cosf(c + 0.55 * sinf(a)) * ripple)
        if let map = material.normalMap {
            let primary = drift.sample(map)
            slope += (V2(primary.x, primary.y) - V2(repeating: 0.5)) * 0.68
            if chop > 0 {
                // Quarter turn the second octave; rotate its slopes back too.
                let second = SoftwareUV(uv: V2(uv.uv.y, -uv.uv.x) * 3 + V2(0.017, -0.013) * time,
                                        dx: V2(uv.dx.y, -uv.dx.x) * 3, dy: V2(uv.dy.y, -uv.dy.x) * 3)
                let sample = second.sample(map)
                slope += V2(0.5 - sample.y, sample.x - 0.5) * (0.39 * chop)
            }
        }
        if let ocean {
            let energy = (0.96 + 0.72 * ocean.chop) * (1 - 0.72 * softwareSmooth(0.06, 0.76, footprint))
            slope = (oceanAxis * slope.x + across * (0.83 * slope.y)) * energy
        }
        let n = normalized((ocean != nil ? normal : V3(0, 1, 0)) + V3(slope.x, 0, slope.y))
        let s = SoftwareSurface(material, n, uv)
        let albedo = material.albedo.map { drift.rgb($0) } ?? V3(0.025, 0.145, 0.164)
        let base = ocean == nil ? s.base * albedo : s.base
        let shallow = expf(-0.24 * depth)
        let tint = mix(V3(0.29, 0.50, 0.61), V3(1.18, 1.45, 1.19), shallow)
        let light = V3(repeating: 0.45 * s.occlusion) + radiance * (saturate(sun.y) * visible * 0.29)
        let sky = oceanAmbient
        let medium = ocean == nil ? base * tint * light : base * (sky * (0.49 + wave.x * 0.79) + radiance * 0.069)
        let grazing = 1 - saturate(-dot(n, ray)), g2 = grazing * grazing
        let fresnel = 0.034 + 0.944 * g2 * g2 * grazing
        let reflected = reflectedRadiance(ray, normal: n)
        let specular = direct(normal: n, view: -ray, position: position, diffuse: .zero,
                              f0: V3(repeating: 0.021), roughness: max(0.105, s.roughness), visible: visible)
        var color = mix(transmitted(medium), reflected, fresnel) + specular
        if let ocean {
            guard ocean.foam > 0 else { return color }
            let eddy = p - 8 * cloudOffset - oceanAxis * (0.115 * time) + slope * 0.085
            func noise(_ frequency: Float, _ offset: V2 = .zero) -> Float {
                let fade = softwareSmooth(0.25, 0.85, footprint * frequency)
                if fade >= 1 { return 0.5 }
                let value = softwareNoise((eddy + offset) * frequency, mask: UInt32(4096 * frequency) - 1)
                return value + (0.5 - value) * fade
            }
            let wash = noise(1), lace = noise(4, across * (0.045 * time) + 0.2 * wash)
            let froth = 0.31 * wash + 0.36 * lace + 0.33 * noise(16, oceanAxis * (0.072 * time))
            let breaker = wave.x + wave.y * (0.39 + 0.24 * sinf(1.73 * time + wash * 4.85))
            let foam = softwareSmooth(0.19, 0.73, breaker + 0.74 * (wash - 0.5) + 0.34 * (lace - 0.5))
                * softwareSmooth(0.01, 0.16, wave.x + wave.y)
            // The CPU rasterizer already has the true underwater hit distance.
            let contact = 1 - softwareSmooth(0.02, 0.21 + 0.20 * wash, path)
            let bubbles = softwareSmooth(0.23, 0.71, froth + 0.1 * wave.x)
            let cover = max(foam, contact) * (0.16 + 0.78 * bubbles)
            return mix(color, sky * V3(0.72, 0.82, 0.84), ocean.foam * cover)
        }
        // Irregular shore wash and a thinner, moving secondary breaker.
        let shore = min(depth, path * max(0.18, abs(ray.y)))
        if shore < 1.1 {
            let grains = softwareNoise(p * 4.5 + V2(0.41, 0.81) * time)
            let froth = softwareNoise(p * 1.47 + slope * 3 - V2(0.23, 0.17) * time)
            let edge = shore + 0.21 * (froth - 0.5) + 0.045 * sinf(b)
            let wash = 1 - softwareSmooth(0.02, 0.32, edge)
            let line = 1 - softwareSmooth(0.01, 0.10, abs(edge - 0.49 - 0.12 * sinf(a)))
            let strength = saturate((wash + 0.47 * line) * (0.27 + grains * froth * 2.1))
            color = mix(color, light * V3(0.77, 0.90, 0.92), strength)
        }
        return color + material.emission
    }

    private func reflectedRadiance(_ ray: V3, normal: V3) -> V3 {
        let reflected = ray - normal * (2 * dot(ray, normal))
        let skyColor = imageLighting?.skyRadiance(reflected, lod: 2.65)
            ?? Self.skylight(reflected, mu: saturate(dot(reflected, sun)), day: day)
        guard let reflection else { return skyColor }
        // Reproject in the reflected camera basis. Attenuate distortion for
        // nearby features, whose reflected ray travels less than a sky ray.
        let distorted = V3(reflected.x, -reflected.y, reflected.z)
        let projected = mix(ray, distorted, 0.24)
        let z = dot(projected, forward)
        guard z > 0 else { return skyColor }
        let screen = V2(dot(projected, right), dot(projected, up))
        let uv = V2(repeating: 0.5) + screen * projectionScale / z
        let edge = min(uv.x, uv.y, 1 - max(uv.x, uv.y))
        guard edge > 0 else { return skyColor }
        let sample = reflection.bilinear(uv)
        if edge >= 0.018 { return sample }
        return mix(skyColor, sample, softwareSmooth(0, 0.018, edge))
    }
}

private extension HDRFrame {
    func bilinear(_ uv: V2) -> V3 {
        let p = uv * V2(Float(width), Float(height)) - V2(repeating: 0.5)
        let x = max(0, p.x), y = max(0, p.y)
        let left = Int(x), right = min(left + 1, width - 1)
        let top = Int(y) * width, bottom = min(top + width, (height - 1) * width)
        let f = x - Float(left)
        let a = mix(pixels[top + left], pixels[top + right], f)
        let b = mix(pixels[bottom + left], pixels[bottom + right], f)
        return mix(a, b, y - Float(Int(y)))
    }
}
