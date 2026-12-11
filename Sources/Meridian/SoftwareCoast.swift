import Foundation

/// Coupled oceans bind a world-space return chart as albedo and a repeating
/// bubble atlas as ORM. Neither is a conventional material texture.
struct SoftwareCoast {
    static let bubbles = V3(0.72, 0.82, 0.84)
    let normal, medium: V3
    let roughness, foam, facetBias: Float
}

extension SoftwareLighting {
    func washSample(_ chart: Texture2D?, _ uv: V2?) -> (pool: V4, current: V2) {
        guard let chart, let uv, chart.levels[0].height == 2*chart.levels[0].width else {
            return (shoreSample(chart,uv),.zero)
        }
        let p = V2(uv.x,uv.y*0.5)
        let flow = shoreSample(chart,p+V2(0,0.5))
        return (shoreSample(chart,p),V2(flow.x,flow.y)/max(0.32,flow.z))
    }

    func coastalWater(_ material: Material, ocean: Ocean, wave: V2, at position: V3,
                      geometric: V3, view: V3, pixel: Float, path: Float = .infinity) -> SoftwareCoast {
        let point = V2(position.x, position.z) + originXZ
        let uv = shoreUV(position)
        let (pool,current) = washSample(material.albedo, uv)
        let footprint = pixel / max(0.035, abs(dot(view, geometric)))
        var slope = V2.zero, fine = V2.zero
        var bias: Float = 0, variance: Float = 0
        if let speed = ocean.windSpeed, speed > 0, let map = material.normalMap {
            let gust = softwareNoise((point - cloudOffset * 14) * 0.25, mask: 1023)
            let detail = WindSea.sample(map, at: point, axis: oceanAxis, speed: speed, normal: geometric,
                                        pixel: pixel, footprint: footprint, gust: gust, crest: wave.x)
            // Shelter only damps short waves. It outlives the water that landed.
            slope = detail.slope * (1 - 0.65 * pool.y)
            bias = detail.bias
            fine = detail.fine
            variance = detail.variance
        }
        let detail = normalized(geometric + V3(slope.x, 0, slope.y))
        var foam: Float = 0
        if ocean.foam > 0 {
            let coast = coast(at:position)
            foam = ocean.foam * coastalFoam(point: point, wave: wave, slope: slope, fine: fine,
                geometric: geometric, normal: detail, coast: coast, pool: pool, current: current, atlas: material.orm,
                footprint: footprint, pixel: pixel, path: path, variance: variance)
        }
        let normal = normalized(mix(detail, geometric, foam * 0.61))
        let clear = 0.13 + 0.16 * softwareSmooth(0.074, 1.5, footprint)
        let roughness = clear + (0.88 - clear) * foam
        let body = material.color * (oceanAmbient * (0.49 + wave.x * 0.79) + radiance * 0.069)
        let columnAir = 0.082 * pool.x + 0.111 * pool.w + 0.169 * saturate(wave.x) * pool.y
        let returned = oceanAmbient * V3(0.54,0.79,0.88) * columnAir
        return SoftwareCoast(normal: normal, medium: body + returned, roughness: roughness,
                             foam: foam, facetBias: bias)
    }

    private func coastalFoam(point: V2, wave: V2, slope: V2, fine: V2, geometric: V3, normal: V3,
                             coast: V4, pool: V4, current: V2, atlas: Texture2D?, footprint: Float,
                             pixel: Float, path: Float, variance: Float) -> Float {
        let air = max(0.78 * pool.x + 0.12 * pool.z, 0.68 * pool.w)
        let eddyEnergy = pool.y * softwareSmooth(0, 0.05, variance)
        let nearBed = reflection != nil && footprint < 0.45 && path < 0.41 && coast.w < 0.24
        guard wave.x + wave.y + air + coast.y + eddyEnergy > 0.0001 || nearBed else { return 0 }
        let across = V2(-oceanAxis.y, oceanAxis.x)
        let tilt = V2(geometric.x, geometric.z)
        let eddy = point - 8 * cloudOffset - oceanAxis * (0.115 * waterTime) + tilt * 0.21 + slope * 0.014
        let grain = sqrtf(max(0, pixel * footprint))
        func noise(_ p: V2, _ frequency: Float, _ width: Float) -> Float {
            let fade = softwareSmooth(0.25, 0.85, width * frequency)
            if fade >= 1 { return 0.5 }
            let value = softwareNoise(p * frequency, mask: UInt32(4096 * frequency) - 1)
            return value + (0.5 - value) * fade
        }
        let wash = noise(eddy, 1, footprint)
        let lace = noise(eddy + across * (0.045 * waterTime) + 0.2 * wash, 4, footprint)
        let grit = noise(eddy + oceanAxis * (0.072 * waterTime) + 0.06 * lace, 16, grain)
        let fizz = noise(eddy + 0.006 * fine + 0.039 * waterTime * across, 32, grain)
        let mass = 0.49 * wash + 0.31 * lace + 0.20 * grit
        let shear = 0.52 * lace + 0.28 * grit + 0.20 * fizz - 0.5
        let broken = softwareSmooth(0.28, 0.77, mass + 0.26 * shear + 0.16 * fizz)
        let breaker = wave.x + wave.y * (0.39 + 0.24 * sinf(1.73 * waterTime + wash * 4.85))
        let materialPoint = point - 8 * cloudOffset - oceanAxis * (0.115 * waterTime)
        let xy = materialPoint + (0.13 - 0.08 * coast.w) * tilt + 0.051 * (wash - 0.5)
        let q = V2((xy * oceanAxis).sum() * 0.5, (xy * across).sum() * 0.25) + (V2(lace, wash) - 0.5) * 0.073
        let lod = log2f(max(1, 160 * min(3.5 * pixel, max(pixel, grain))))
        let f = atlas?.sample(q, lod: lod) ?? V4(repeating: 0.5)
        let line = 1 - softwareSmooth(0.006, 0.068, abs(shear - 0.035))
        let crisp = 1 - softwareSmooth(0.002,0.012,grain)
        var pockets: Float = 0
        if crisp > 0, let atlas {
            let p = materialPoint + 0.028 * tilt + 0.014 * V2(grit,lace)
            let uv = V2((p * oceanAxis).sum(), (p * across).sum())
            let fineUV = V2(1.5 * uv.x - uv.y, uv.x + 1.5 * uv.y)
            let micro = atlas.sample(fineUV, lod: log2f(max(1,690 * grain)))
            pockets = (micro * V4(0.62,0.42,0.70,0.81)).sum()
        }
        var ribbons = (f * V4(0.44,0.20,0.35,0.47)).sum() + 0.54 * line
        ribbons += crisp * (0.55 * pockets + 0.19 * grit * line - 0.48 * ribbons)
        let disturbance = 0.78 * (mass - 0.5) + 0.14 * (fizz - 0.5)
        let lip = softwareSmooth(0.40, 0.76, breaker + disturbance)
        let wake = softwareSmooth(0.082, 0.55, breaker + disturbance)
        let threads = softwareSmooth(0.07, 0.32, wave.x + 0.48 * wave.y + 0.17 * wash)
        let flecks = threads * (0.08 + 0.48 * wave.x) * ribbons * softwareSmooth(0.39, 0.67, mass)
        let surf = wave.x + wave.y > 0 ? (0.21 * lip + wake * ribbons) * broken + flecks : 0
        // The contact chart already incorporates each struck material's
        // breakage and retention. Do not turn stale wetness into fresh foam.
        let contact = nearBed ? 1 - softwareSmooth(0.02, 0.21 + 0.20 * wash, path) : 0
        let impact = coast.y * (0.69 + 0.52 * fizz + 0.15 * shear)
        let washed = softwareSmooth(0.045, 0.49, coast.w)
        let rim = 1 - softwareSmooth(0.055, 0.23, abs(coast.w - 0.35 - 0.31 * shear))
        let boundary = max(0.65 * softwareSmooth(0.025, 0.75, contact),
                           softwareSmooth(0.038, 0.93, impact + 0.19 * shear * washed))
        var boil = boundary * (0.033 + 0.97 * ribbons) * (0.29 + 0.71 * broken)
        boil += washed * impact * (0.045 + 0.13 * grit) + rim * impact * (0.055 + 0.18 * broken)
        let windows = 1 - crisp * (0.18 + 0.26 * (1-fizz)) * (1-softwareSmooth(0.1,0.74,pockets))
        let cover = windows * saturate(max(boil, surf * (1 - 0.62 * pool.y)))
        guard air + eddyEnergy + pool.y * wave.x > 0.0001 else { return saturate(cover) }

        // Green shelters an existing crest. Only actual wind variance can
        // sustain sparse eddies after the aerated return has dissipated.
        let base = point - 14 * cloudOffset - 0.17 * waterTime * oceanAxis + 0.13 * tilt
        func patch(_ phase: Float) -> Float {
            var swirl = base - current * (2 * phase - 1)
            let turn = noise(swirl, 1, footprint) - 0.5
            swirl += V2(0.19 * lace, 0.24 * turn) + 0.045 * V2(normal.x, normal.z)
            let broad = noise(swirl, 2, footprint)-0.5
            let cross = noise(swirl + 0.0625*waterTime*across, 4, footprint)-0.5
            let fine = noise(swirl + 0.09*wash, 8, grain)-0.5
            return 0.08*turn + 0.58*broad + 0.23*cross + 0.11*fine
        }
        let phase = time*0.5-floorf(time*0.5)
        var islands = patch(phase)
        if (current*current).sum() > 0.000001 {
            let b = patch(phase < 0.5 ? phase+0.5 : phase-0.5)
            islands += (b-islands)*softwareSmooth(0,1,abs(2*phase-1))
        }
        let eddies = eddyEnergy * softwareSmooth(0.30, 0.68, 0.69 * mass + 0.31 * fizz)
        let edge = islands+0.037*(fizz-0.5)+0.052*air-0.056
        let vein = 1-softwareSmooth(0.005,0.025+0.016*air,abs(edge+0.063+0.049*shear))
        var torn = max(0.92*vein,softwareSmooth(-0.007,0.048,edge))
        let retained = softwareSmooth(0.07,0.70,pool.x+0.44*pool.z)
        let energy = saturate(0.48 * eddies + 0.66 * air + 0.41 * wave.x)
        let fresh = 0.53*softwareSmooth(0.20,0.96,pool.w)*(1-retained)
        let rimDensity = 0.21+0.73*softwareSmooth(-0.06,0.14,shear)
        let flake = softwareSmooth(0.001,0.113,edge+0.16*shear)
        let web = flake*(0.17+0.65*saturate(ribbons+0.43*shear))
        torn += (max(vein*rimDensity,web)-torn)*fresh
        torn *= 0.90 + 0.10 * lace + 0.055 * f.x
        let churn = (0.016 + 0.092 * broken) * air + 0.086 * pool.z
        return saturate(max(cover, torn * energy + churn))
    }
}
