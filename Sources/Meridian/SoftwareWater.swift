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

    private func shoreNoise(_ p: V2, frequency: Float, footprint: Float) -> Float {
        let fade = softwareSmooth(0.25, 0.85, footprint * frequency)
        if fade >= 1 { return 0.5 }
        let value = softwareNoise(p * frequency, mask: UInt32(4096 * frequency) - 1)
        return value + (0.5 - value) * fade
    }

    /// Integer cycles per 4096 m keep the phase continuous across camera rebases,
    /// matching Metal's `lakeNormal`.
    func lakeNormal(p: V2, uv: SoftwareUV, dXZdx: V2, dXZdy: V2, map: Texture2D?) -> V3 {
        let time = waterTime
        let kx = V4(419, 712, -1205, 3192), kz = V4(165, -514, 733, 1453)
        let phase = (kx * p.x + kz * p.y) * (2 * Float.pi / 4096) + V4(2.61, 3.63, -4.61, 7.27) * time
        let dpx = kx * dXZdx.x + kz * dXZdx.y
        let dpy = kx * dXZdy.x + kz * dXZdy.y
        let cycles = pointwiseMax(pointwiseMax(dpx, -dpx), pointwiseMax(dpy, -dpy)) * (1 / 4096)
        let amplitude = V4(0.039, 0.035, 0.029, 0.022) * V4(
            1 - softwareSmooth(0.16, 0.54, cycles.x),
            1 - softwareSmooth(0.16, 0.54, cycles.y),
            1 - softwareSmooth(0.16, 0.54, cycles.z),
            1 - softwareSmooth(0.16, 0.54, cycles.w)
        )
        let invLen = V4(1 / 450.31766, 1 / 878.14577, 1 / 1410.43043, 1 / 3507.14599)
        let slope = V4(cosf(phase.x), cosf(phase.y), cosf(phase.z), cosf(phase.w)) * amplitude * invLen
        var tilt = V2((slope * kx).sum(), (slope * kz).sum())
        if let map {
            let drift = SoftwareUV(uv: uv.uv + V2(0.013, 0.006) * time, dx: uv.dx, dy: uv.dy)
            let chop = uv.uv + tilt * 0.054
            let crossUV = V2(3 * chop.x + 2 * chop.y, 3 * chop.y - 2 * chop.x) + V2(0.021, -0.029) * time
            let crossDX = V2(3 * uv.dx.x + 2 * uv.dx.y, 3 * uv.dx.y - 2 * uv.dx.x)
            let crossDY = V2(3 * uv.dy.x + 2 * uv.dy.y, 3 * uv.dy.y - 2 * uv.dy.x)
            let fineUV = V2(-chop.y, chop.x) * 13 - V2(0.056, 0.032) * time
            let sa = drift.aniso4(map)
            let sb = SoftwareUV(uv: crossUV, dx: crossDX, dy: crossDY).aniso4(map)
            let sc = SoftwareUV(uv: fineUV, dx: V2(-uv.dx.y, uv.dx.x) * 13, dy: V2(-uv.dy.y, uv.dy.x) * 13).aniso4(map)
            let a = V2(sa.x, sa.y) * 2 - 1
            let b = V2(sb.x, sb.y) * 2 - 1
            let c = V2(sc.x, sc.y) * 2 - 1
            tilt += a * 0.48 + V2(3 * b.x - 2 * b.y, 2 * b.x + 3 * b.y) * 0.075 + V2(c.y, -c.x) * 0.15
        }
        return normalized(V3(tilt.x, 1, tilt.y))
    }

    /// Integrates 2x2 quad normal variance in squared GGX slope space, matching Metal's surface shader.
    private static func broadenedWaterRoughness(_ roughness: Float, variance: Float) -> Float {
        guard variance > 0 else { return roughness }
        let alpha = roughness * roughness
        return saturate(sqrtf(alpha * alpha + min(0.009, 0.12 * variance))).squareRoot()
    }

    func reflectionUV(_ ray: V3, normal: V3, depth: Float) -> V2 {
        let reflected = ray - normal * (2 * dot(ray, normal))
        let distorted = V3(reflected.x, -reflected.y, reflected.z)
        let projected = mix(ray, distorted, 0.18 * softwareSmooth(0, 0.8, depth))
        let z = max(0.001, dot(projected, forward))
        let screen = V2(dot(projected, right), dot(projected, up))
        return V2(repeating: 0.5) + screen * projectionScale / z
    }

    func water(_ material: Material, uv: SoftwareUV, position: V3, ray: V3,
               depth: Float, path: Float, bed: V3?, normal: V3 = V3(0, 1, 0), pixelWidth: Float = 0,
               dXZdx: V2 = .zero, dXZdy: V2 = .zero, depthWidth: Float = 0,
               cachedNormal: V3? = nil, normalVariance: Float = 0,
               reflectionDX: V2 = .zero, reflectionDY: V2 = .zero,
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
            let g2 = grazing * grazing
            let fresnel = 0.0204 + 0.9796 * g2 * g2 * grazing
            var reflected = reflectedRadiance(ray, normal: n, depth: 8)
            if coast.facetBias > 0 { reflected *= 0.12 + 0.88 * softwareSmooth(-0.16, 0.09, ray.y + 2 * nv * n.y) }
            let bubbles = SoftwareCoast.bubbles * coast.foam
            let lit = direct(normal: n, view: -ray, position: position, diffuse: bubbles,
                             f0: V3(repeating: 0.0204), roughness: coast.roughness, visible: visible)
            let clear = mix(transmitted(coast.medium), reflected, fresnel)
            return clear * (1 - coast.foam) + oceanAmbient * bubbles + lit
        }

        let time = waterTime
        let p = originXZ + V2(position.x, position.z)
        let dxLen = hypotf(dXZdx.x, dXZdx.y), dyLen = hypotf(dXZdy.x, dXZdy.y)
        let footprint = max(dxLen, dyLen)
        let s = SoftwareSurface(material, V3(0, 1, 0), uv)
        let albedoDrift = SoftwareUV(uv: uv.uv + V2(0.013, 0.006) * time, dx: uv.dx, dy: uv.dy)
        let base = material.albedo.map { s.base * albedoDrift.rgb($0) } ?? s.base

        if let ocean {
            // Non-spectral ocean matching Metal's `oceanLight` + `meridianOceanDetail`.
            let across = V2(-oceanAxis.y, oceanAxis.x)
            let advected = p - cloudOffset * 14
            let geometric = normalized(normal)
            let crest = saturate(uv.uv.x), shore = saturate(uv.uv.y)
            let grainWidth = sqrtf(dxLen * dyLen)
            let gust = shoreNoise(advected, frequency: 0.25, footprint: footprint)
            let q = V2((advected * oceanAxis).sum(), (advected * across).sum()) * (1 / 16)
            let qdx = V2((dXZdx * oceanAxis).sum(), (dXZdx * across).sum()) * (1 / 16)
            let qdy = V2((dXZdy * oceanAxis).sum(), (dXZdy * across).sum()) * (1 / 16)
            func oceanSlope(_ c: V2, _ dx: V2, _ dy: V2) -> V2 {
                guard let map = material.normalMap else { return .zero }
                let m = SoftwareUV(uv: c, dx: dx, dy: dy).aniso4(map)
                return V2(m.x, m.y) * 2 - 1
            }
            let longWave = oceanSlope(q - V2(0.038, 0.011) * time, qdx, qdy)
            let swept = q + longWave * 0.022 + V2(geometric.x, geometric.z) * 0.027
            let midUV = V2(2 * swept.x + swept.y, 2 * swept.y - swept.x) - V2(0.118, -0.067) * time
            let midDX = V2(2 * qdx.x + qdx.y, 2 * qdx.y - qdx.x)
            let midDY = V2(2 * qdy.x + qdy.y, 2 * qdy.y - qdy.x)
            let shortWave = oceanSlope(midUV, midDX, midDY)
            let fineUV = V2(8 * swept.x - 3 * swept.y, 3 * swept.x + 5 * swept.y) - V2(0.15, 0.094) * time
            let fineDX = V2(8 * qdx.x - 3 * qdx.y, 3 * qdx.x + 5 * qdx.y)
            let fineDY = V2(8 * qdy.x - 3 * qdy.y, 3 * qdy.x + 5 * qdy.y)
            let capillary = oceanSlope(fineUV, fineDX, fineDY)
            var tilt = longWave * 0.67 + V2(2 * shortWave.x - shortWave.y, shortWave.x + 2 * shortWave.y) * 0.255
            tilt += V2(8 * capillary.x + 3 * capillary.y, 5 * capillary.y - 3 * capillary.x) * 0.050
            let energy = 0.42 + 0.55 * ocean.chop + 0.035 * min(12, hypotf(wind.x, wind.y))
            let phaseUV = q - V2(floorf(q.x), floorf(q.y))
            let phase = (V3(21, 47, 93) * phaseUV.x + V3(5, -19, 44) * phaseUV.y) * (2 * Float.pi)
                - V3(9.12, 13.96, 19.92) * time + V3(repeating: 3.1 * longWave.x)
            let ripple = V3(cosf(phase.x), cosf(phase.y), cosf(phase.z)) * V3(0.043, 0.03, 0.018) * V3(
                1 - softwareSmooth(0.14, 0.50, 1.35 * footprint),
                1 - softwareSmooth(0.14, 0.50, 3.17 * footprint),
                1 - softwareSmooth(0.14, 0.50, 6.43 * footprint)
            )
            tilt += V2(dot(ripple, V3(0.97, 0.93, 0.90)), dot(ripple, V3(0.23, -0.37, 0.43)))
            let atten = energy * (0.48 + 0.96 * gust + 0.33 * crest) * (1 - 0.72 * softwareSmooth(0.06, 0.76, footprint))
            let slope = (oceanAxis * tilt.x + across * (0.83 * tilt.y)) * atten
            let detailNormal = normalized(geometric + V3(slope.x, 0, slope.y))
            var foam: Float = 0
            if ocean.foam > 0 {
                let eddy = p - cloudOffset * 8 - oceanAxis * (0.115 * time)
                    + V2(geometric.x, geometric.z) * 0.21 + V2(detailNormal.x, detailNormal.z) * 0.085
                let wash = shoreNoise(eddy, frequency: 1, footprint: footprint)
                let lace = shoreNoise(eddy + across * (0.045 * time) + 0.2 * wash, frequency: 4, footprint: footprint)
                let grit = shoreNoise(eddy + oceanAxis * (0.072 * time) + 0.06 * lace, frequency: 16, footprint: grainWidth)
                let fizz = shoreNoise(eddy + capillary * 0.05 + across * (0.039 * time), frequency: 32, footprint: grainWidth)
                let froth = 0.31 * wash + 0.36 * lace + 0.33 * grit
                let contact = reflection != nil && footprint < 0.45
                    ? 1 - softwareSmooth(0.02, 0.21 + 0.20 * wash, path) : 0
                let breaker = crest + shore * (0.39 + 0.24 * sinf(1.73 * time + wash * 4.85))
                let bubbles = softwareSmooth(0.25, 0.71, 0.65 * froth + 0.35 * fizz + 0.1 * crest)
                let folded = abs(0.55 * lace + 0.28 * grit + 0.17 * wash - 0.53)
                let streak = (1 - softwareSmooth(0.015, 0.074, folded)) * (1 - softwareSmooth(0.01, 0.08, grainWidth))
                let film = softwareSmooth(0.19, 0.73, breaker + 0.74 * (wash - 0.5) + 0.34 * (lace - 0.5))
                    * softwareSmooth(0.01, 0.16, crest + shore)
                let wisps = film * (0.16 + 0.66 * bubbles + 0.30 * streak)
                foam = ocean.foam * saturate(max(wisps, contact) * (0.61 + 0.63 * fizz + 0.23 * streak))
            }
            let n = normalized(mix(detailNormal, geometric, foam * 0.61))
            let reflected = reflectedRadiance(ray, normal: n, depth: 8)
            let key = radiance * visible
            let back = saturate(dot(ray, sun))
            let scatter = 0.075 + 0.78 * crest + back * 0.72 + 0.095 * gust + 0.095 * hypotf(tilt.x, tilt.y)
            let body = base * (oceanAmbient * (0.38 + scatter) + key * (0.038 + 0.16 * scatter))
            let nv = saturate(max(-dot(n, ray), -0.29 * ray.y))
            let grazing = 1 - nv, g2 = grazing * grazing
            let fresnel = 0.0204 + 0.9796 * g2 * g2 * grazing
            let clearRough = 0.13 + 0.16 * softwareSmooth(0.074, 1.5, footprint)
            let roughness = Self.broadenedWaterRoughness(clearRough + (0.88 - clearRough) * foam, variance: normalVariance)
            let bubbles = SoftwareCoast.bubbles * foam
            let lit = mix(body, reflected, fresnel) * (1 - foam) + oceanAmbient * bubbles
            return lit + direct(normal: n, view: -ray, position: position, diffuse: bubbles,
                                f0: V3(repeating: 0.0204), roughness: roughness, visible: visible) + material.emission
        }

        // Lake shading matching Metal's `lake`.
        let n = cachedNormal ?? lakeNormal(p: p, uv: uv, dXZdx: dXZdx, dXZdy: dXZdy, map: material.normalMap)
        let reflected = reflectedRadiance(ray, normal: n, depth: depth, dx: reflectionDX, dy: reflectionDY)
        let sunTerm = saturate(sun.y) * visible
        let illumination = V3(0.28, 0.43, 0.59) + radiance * (0.30 * sunTerm)
        let shelf = expf(-0.29 * depth)
        let waterColor = base * mix(V3(0.22, 0.48, 0.75), V3(0.44, 1.36, 1.06), shelf)
        var scatter = waterColor * illumination
        if depth < 8 {
            let nr = dot(n, ray)
            let eta: Float = 0.75
            let k = 1 - eta * eta * (1 - nr * nr)
            let refracted = k >= 0 ? ray * eta - n * (eta * nr + sqrtf(k)) : .zero
            let bedPath = depth / max(0.5, -refracted.y)
            let bedPoint = p + V2(refracted.x, refracted.z) * bedPath
            let stone = shoreNoise(bedPoint, frequency: 0.5, footprint: footprint)
            let grain = shoreNoise(bedPoint, frequency: 8, footprint: footprint)
            var bottom = mix(V3(0.12, 0.14, 0.13), V3(0.58, 0.47, 0.29), stone)
            bottom *= 0.60 + 0.80 * grain
            let focus = shoreNoise(bedPoint + V2(0.14, -0.09) * time + V2(n.x, n.z) * 0.55,
                                   frequency: 2, footprint: footprint)
            var caustic = 1 - softwareSmooth(0, 0.085, abs(focus - 0.38 - 0.22 * stone))
            caustic *= (1 - softwareSmooth(0.04, 0.30, footprint)) * softwareSmooth(0, 0.55, depth)
            bottom *= illumination + radiance * (0.40 * caustic * sunTerm)
            let opt = -(bedPath + 0.72 * depth)
            let transmission = V3(expf(opt * 0.92), expf(opt * 0.34), expf(opt * 0.24))
            let fade = 1 - softwareSmooth(6, 8, depth)
            scatter += (bottom - scatter) * (transmission * fade)
        }
        var foam: Float = 0
        if depth < 1.5 {
            let wash = shoreNoise(p + V2(0.32, 0.17) * time, frequency: 1, footprint: footprint)
            let lace = shoreNoise(p + V2(n.x, n.z) * 0.3 - V2(0.07, 0.13) * time, frequency: 4, footprint: footprint)
            let fizz = shoreNoise(p + V2(0.05, -0.04) * time, frequency: 16, footprint: footprint)
            let surge = sinf(1.85 * time + 5 * wash)
            let edge = depth + 0.24 * (wash - 0.5) + 0.12 * (lace - 0.5) + 0.09 * surge
            let width = min(0.34, 0.5 * depthWidth)
            let swash = 1 - softwareSmooth(0.025 - width, 0.32 + width, edge)
            let breaker = 1 - softwareSmooth(0.014, 0.115 + width, abs(edge - 0.52 - 0.08 * surge))
            let bubbles = softwareSmooth(0.24, 0.68, 0.58 * lace + 0.42 * fizz)
            foam = saturate(swash * (0.26 + bubbles) + breaker * wash * bubbles * (0.09 / (0.09 + width)))
        }
        let alpha = max(0.012, min(0.23, s.roughness * s.roughness)) + 0.045 * softwareSmooth(0.10, 1.8, footprint)
        let clearRough = alpha.squareRoot()
        let roughness = Self.broadenedWaterRoughness(clearRough + (0.84 - clearRough) * foam, variance: normalVariance)
        let nv = saturate(max(-dot(n, ray), -0.55 * ray.y))
        let grazing = 1 - nv, g2 = grazing * grazing
        let fresnel = 0.0204 + 0.9796 * g2 * g2 * grazing
        let bubbles = V3(0.76, 0.86, 0.89) * foam
        let body = glass?.composite(scatter, medium: scatter, extinction: V3(0.92, 0.34, 0.24), path: path) ?? scatter
        let lit = mix(body, reflected, fresnel) * (1 - foam) + bubbles * V3(0.29, 0.39, 0.52)
        return lit + direct(normal: n, view: -ray, position: position, diffuse: bubbles,
                            f0: V3(repeating: 0.0204), roughness: roughness, visible: visible) + material.emission
    }

    private func reflectedRadiance(_ ray: V3, normal: V3, depth: Float,
                                   dx: V2 = .zero, dy: V2 = .zero) -> V3 {
        let reflected = ray - normal * (2 * dot(ray, normal))
        let skyColor = imageLighting?.skyRadiance(reflected, lod: 2.65)
            ?? Self.skylight(reflected, mu: saturate(dot(reflected, sun)), day: day)
        guard let reflection else { return skyColor }
        // Reproject in the reflected camera basis, matching Metal's `lakeReflection`.
        let uv = reflectionUV(ray, normal: normal, depth: depth)
        let edge = min(min(uv.x, uv.y), 1 - max(uv.x, uv.y))
        let weight = softwareSmooth(0, 0.035, edge)
        guard weight > 0 else { return skyColor }
        let sample: V3
        if dx != .zero || dy != .zero {
            let cap = V2(repeating: 0.009)
            let sx = pointwiseMin(cap, pointwiseMax(-cap, dx))
            let sy = pointwiseMin(cap, pointwiseMax(-cap, dy))
            sample = (reflection.bilinear(uv - sx - sy) + reflection.bilinear(uv + sx - sy)
                + reflection.bilinear(uv - sx + sy) + reflection.bilinear(uv + sx + sy)) * 0.25
        } else {
            sample = reflection.bilinear(uv)
        }
        return weight >= 1 ? sample : mix(skyColor, sample, weight)
    }
}

private extension HDRFrame {
    func bilinear(_ uv: V2) -> V3 {
        let p = uv * V2(Float(width), Float(height)) - V2(repeating: 0.5)
        let x = max(0, min(Float(width - 1), p.x)), y = max(0, min(Float(height - 1), p.y))
        let left = Int(x), right = min(left + 1, width - 1)
        let top = Int(y) * width, bottom = min(top + width, (height - 1) * width)
        let f = x - Float(left)
        let a = mix(pixels[top + left], pixels[top + right], f)
        let b = mix(pixels[bottom + left], pixels[bottom + right], f)
        return mix(a, b, y - Float(Int(y)))
    }
}
