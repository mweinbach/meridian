import Foundation

@inline(__always)
func softwareSmooth(_ low: Float, _ high: Float, _ value: Float) -> Float {
    let t = saturate((value - low) / (high - low))
    return t * t * (3 - 2 * t)
}

/// Continuous value noise with integer hashing shared by the sky and shore foam.
func softwareNoise(_ p: V2, mask: UInt32 = .max) -> Float {
    @inline(__always) func corner(_ x: UInt32, _ y: UInt32) -> Float {
        var h = ((x & mask) &* 0x8da6b343) ^ ((y & mask) &* 0xd8163841)
        h = (h ^ (h >> 16)) &* 0x7feb352d
        h = (h ^ (h >> 15)) &* 0x846ca68b
        return Float(h ^ (h >> 16)) * 0x1p-32
    }
    let ix = p.x.rounded(.down), iy = p.y.rounded(.down)
    let x = UInt32(truncatingIfNeeded: Int(ix)), y = UInt32(truncatingIfNeeded: Int(iy))
    let f = p - V2(ix, iy)
    let t = f * f * (V2(repeating: 3) - f * 2)
    let a = corner(x, y), b = corner(x &+ 1, y)
    let c = corner(x, y &+ 1), d = corner(x &+ 1, y &+ 1)
    return (a + (b - a) * t.x) * (1 - t.y) + (c + (d - c) * t.x) * t.y
}

private func clouds(_ start: V2, octaves: Int) -> Float {
    var p = start
    var value: Float = 0, weight: Float = 1, total: Float = 0
    for _ in 0..<octaves {
        value += weight * softwareNoise(p)
        total += weight
        weight *= 0.52
        p = V2(1.62 * p.x + 1.23 * p.y, -1.23 * p.x + 1.62 * p.y) + V2(19.4, 7.1)
    }
    return value / total
}

struct SoftwareLighting: Sendable {
    let sun, radiance: V3
    let time, waterTime, height: Float
    let wetness, rain: Float
    let skin: V4
    private let shelters: [WeatherShelter]
    let scattering: LightScattering
    let cloudCover, flash: Float
    let cloudOffset: V2
    let originXZ: V2
    let reflection: HDRFrame?
    let right, up, forward: V3
    let projectionScale: V2
    private let density, sunSpread: Float
    private let lights: [LocalLight]
    private let grid: LightGrid
    private let shadows: SoftwareShadows?
    private let emitters: SoftwareEmitters?
    private let shadowOffset: V3
    let imageLighting: ImageLighting?
    let ocean: Ocean?
    let oceanAxis: V2
    let shoreline: ShoreChart?
    let basinFilm: BasinFilm?
    let basinEyeShift: Float
    let oceanAmbient: V3
    private let shoreOffset: V2
    let bedAbsorption: V3?
    private let heightAboveSea: Float

    init(_ scene: RenderScene, extent: V2, shadows: SoftwareShadows?, reflection: HDRFrame?,
         emitters: SoftwareEmitters? = nil) {
        self.emitters = emitters
        let camera = scene.camera
        imageLighting = scene.imageLighting
        ocean = scene.ocean
        shoreline = scene.shoreline
        basinFilm = scene.basinFilm
        basinEyeShift = scene.basinControls.w
        oceanAmbient = scene.imageLighting?.irradiance(V3(0,1,0)) ?? V3(0.32,0.42,0.63)
        // BreakerPass and OceanContact both snap in Double, before rebasing.
        let anchor = SIMD2(camera.position.x, camera.position.z) * Double(OceanContact.density)
        shoreOffset = V2(anchor - anchor.rounded(.down)) / OceanContact.density
        oceanAxis = scene.ocean?.detailAxis ?? .zero
        bedAbsorption = scene.ocean?.hasCoastalSurface == true ? scene.ocean?.bedExtinction : nil
        heightAboveSea = Float(camera.position.y - (scene.ocean?.level ?? 0))
        wetness = scene.weather?.wetness ?? 0
        skin = scene.skinUniform
        shelters = scene.shelters
        scattering = LightScattering(scene)
        rain = scene.weather?.rain ?? 0
        cloudCover = scene.cloudCover
        flash = scene.flash
        cloudOffset = scene.cloudOffset
        sun = normalized(scene.sunDirection)
        radiance = scene.sunColor
        density = max(0, scene.fogDensity)
        sunSpread = tanf(scene.effects?.sunAngle ?? 0)
        time = scene.time.truncatingRemainder(dividingBy: 1_048_576)
        waterTime = scene.waterTime.truncatingRemainder(dividingBy: 1_048_576)
        height = Float(camera.position.y)
        originXZ = V2(Float(camera.position.x.truncatingRemainder(dividingBy: 4096)),
                      Float(camera.position.z.truncatingRemainder(dividingBy: 4096)))
        self.reflection = reflection
        right = camera.right
        up = camera.up
        forward = camera.forward
        projectionScale = V2(repeating: 0.5) / extent
        self.shadows = shadows
        shadowOffset = shadows.map { V3(camera.position - $0.origin) } ?? .zero
        lights = scene.lights.map { LocalLight($0, eye: camera.position) }
        grid = LightGrid(scene, aspect: extent.x / extent.y)
    }

    func shoreUV(_ position: V3) -> V2? {
        let p = V2(position.x, position.z) + shoreOffset
        guard max(abs(p.x),abs(p.y)) < OceanContact.reach else { return nil }
        return p / (2 * OceanContact.reach) + 0.5
    }

    func shoreSample(_ chart: Texture2D?, _ uv: V2?) -> V4 {
        guard let uv, let chart, chart.levels[0].width > 1 else { return .zero }
        // Keep the bilinear footprint inside the actual chart dimensions.
        // Ordinary texture sampling would wrap its rim to the opposite shore.
        let level = chart.levels[0]
        let edge = V2(0.5 / Float(level.width), 0.5 / Float(level.height))
        return chart.sample(pointwiseMin(1 - edge, pointwiseMax(uv, edge)), lod: 0)
    }

    func coast(at position: V3) -> V4 {
        guard let shoreline, let uv = shoreUV(position) else { return .zero }
        let raw = shoreSample(shoreline.data, uv)
        guard let cuts = shoreline.cuts, raw != .zero else { return raw }
        let n = OceanContact.side
        let p = uv*Float(n)-0.5
        guard p.min() >= 0, p.max() < Float(n-1) else { return raw }
        let x = Int(p.x), y = Int(p.y), i = y*n+x
        let visible = cuts.coverage(p,x:x,y:y)
        if visible == V4(repeating:1) { return raw }
        let u = p.x-Float(x), v = p.y-Float(y)
        let w = V4(1-u,u,1-u,u)*V4(1-v,1-v,v,v)*visible
        let sum = w.sum()
        guard sum > 1e-6 else { return .zero }
        let pixels = shoreline.data.levels[0].pixels
        return ((pixels[i]*w.x+pixels[i+1]*w.y)+(pixels[i+n]*w.z+pixels[i+n+1]*w.w))/sum
    }

    func surfaceWeather(at position: V3, kind: SurfaceKind = .standard) -> (wetness: Float, skin: V4) {
        if !shelters.isEmpty, shelters.contains(where: { $0.contains(position) }) {
            var dry = skin
            dry.z = 0
            return (0, dry)
        }
        if let ocean, kind == .standard || kind == .terrain {
            let p = V2(position.x, position.z) + originXZ
            let h = position.y + heightAboveSea
            let contact = coast(at: position)
            let level = contact.z / max(0.001,contact.w)
            let line = 1 - softwareSmooth(0.008,0.058 + 0.16*contact.w + 0.125*contact.y,h-level)
            let film = line * softwareSmooth(0.025,0.61,contact.w)
            return (max(wetness,film,ocean.splashWetness(at: p, elevation: h)), skin)
        }
        return (wetness, skin)
    }

    /// The procedural clear sky for a sun of the given colour, which a
    /// generated environment reuses. `disc` scales the drawn solar disc.
    static func clearSky(_ ray: V3, mu: Float, sun radiance: V3, disc: Float = 15) -> V3 {
        let mu2 = mu * mu, mu4 = mu2 * mu2, mu8 = mu4 * mu4, mu16 = mu8 * mu8
        let horizon = mix(V3(0.68, 0.79, 0.92), V3(1.26, 0.85, 0.51), mu4)
        let air = mix(horizon, V3(0.047, 0.16, 0.39), saturate(ray.y).squareRoot())
        let disk = softwareSmooth(0.99994, 0.99998, mu)
        return air + radiance * (0.14 * mu16 * mu16 + disc * disk)
    }

    private func atmosphere(_ ray: V3, mu: Float) -> V3 {
        mix(Self.clearSky(ray, mu: mu, sun: radiance), V3(0.23, 0.28, 0.33), rain * 0.86)
    }

    func sky(_ ray: V3) -> V3 {
        if let imageLighting {
            let base = imageLighting.background(ray)
            guard cloudCover > 0, ray.y > -0.07 else { return base }
            let uv = V2(ray.x, ray.z) * (1.8 / (max(0, ray.y) + 0.195)) + cloudOffset
            let f = clouds(uv, octaves: 5)
            let bank = softwareSmooth(0.25, 0.76, f + cloudCover * 0.29)
            let cover = cloudCover * bank * softwareSmooth(-0.07, 0.15, ray.y)
            let sky = imageLighting.irradiance(V3(0, 1, 0)) * (0.28 + 0.55 * (1 - f))
            return mix(base, sky * V3(0.72, 0.84, 1.06) * imageLighting.sky.background, cover)
        }
        let mu = saturate(dot(ray, sun))
        let clear = atmosphere(ray, mu: mu)
        guard ray.y > 0.025 else { return clear }
        let p = V2(ray.x, ray.z) * (2.35 / (ray.y + 0.045)) + cloudOffset
        let f = clouds(p, octaves: 6)
        let density = f + rain * 0.19 + cloudCover * 0.22
        guard density > 0.49 else { return clear }
        let g = clouds(p + V2(sun.x, sun.z) * 0.19, octaves: 3)
        let cover = softwareSmooth(0.49, 0.64, density) * softwareSmooth(0.025, 0.19, ray.y)
        let lit = saturate(0.5 + 3.2 * (f - g) + (0.6 - f))
        let mu2 = mu * mu, mu4 = mu2 * mu2
        let glow = radiance * (mu4 * mu4 * (0.10 + 0.25 * lit))
        let cloud = mix(V3(0.30, 0.40, 0.54), V3(1.42, 1.31, 1.18), lit) + glow
        return mix(clear, mix(cloud, cloud * V3(0.29, 0.34, 0.42), rain), 0.94 * cover)
    }

    /// Radiance and coverage for an aerated film. The caller composites
    /// the interface with the water, air or solid already behind it.
    func whitewater(_ material: Material, at p: V3, normal: V3, view: V3,
                    flow: V2, pixel: Float, shadow: Float? = nil) -> V4 {
        let air = saturate(flow.y), thickness = saturate(flow.x)
        var cover = thickness * (1 - 0.72 * (1-thickness) * (1-air))
        guard cover > 0 else { return .zero }
        let n = dot(normal, view) >= 0 ? normal : -normal
        let nv = saturate(dot(n, view))
        let mist = softwareSmooth(0.89,0.97,air)*(1-softwareSmooth(0.20,0.34,thickness))
        cover *= 1 - 0.93*mist*(1 - nv*sqrtf(nv))
        let q = originXZ + V2(p.x,p.z) + V2(0.37,0.61) * (p.y + heightAboveSea + 0.72*waterTime)
        let coarse = softwareNoise(q*16,mask:65535)-0.5
        let fine = softwareNoise(q*64+2*coarse,mask:262143)-0.5
        let grain = 0.55*coarse*(1-softwareSmooth(0.016,0.058,pixel))
            + 0.45*fine*(1-softwareSmooth(0.004,0.015,pixel))
        cover += (0.29+0.58*air)*grain*cover*(1-cover)
        let key = radiance * (shadow ?? visibility(p, n))
        let r = n * (2 * dot(n,view)) - view
        let ambient = imageLighting?.irradiance(normalized(n + V3(0,1.35,0)))
            ?? V3(0.32,0.42,0.63) * (0.18 + 0.82*softwareSmooth(0,0.4,sun.y))
        let env = imageLighting?.skyRadiance(r,lod:2.6) ?? sky(r)
        var local = V3.zero
        let uv = V2(repeating:0.5) + V2(dot(right,p),-dot(up,p)) * projectionScale / max(0.000001,dot(forward,p))
        var mask = grid.mask(at: uv)
        while mask != 0 {
            let light = lights[mask.trailingZeroBitCount]
            mask &= mask-1
            let delta = light.center - p
            let d2 = dot(delta,delta), fade = 1-d2*light.position.w
            if d2 > 0, fade > 0 {
                let weight = light.weight(towardLight: delta/d2.squareRoot())
                local += light.radiance * (weight*fade*fade/max(0.12,d2))
            }
        }
        let nl = dot(n,sun)
        let f = 0.0204 + 0.9796*powf(1-nv,5)
        let gloss = (0.29-0.205*air)*(0.56+0.44*f)
        let power = 110-98*saturate(material.roughness+0.6*air)
        let highlight = powf(saturate(dot(n,normalized(sun+view))),power)
        let irradiance = ambient*(0.70+0.33*air)+local*0.20+key*(0.082+0.165*max(nl,-0.67*nl))
        let scatter = material.color*irradiance*(0.49+0.58*air)*(1+0.24*grain)
        let reflection = env*(0.18+0.69*f)+key*(0.52*highlight)
        return V4(mix(scatter,reflection,gloss),saturate(cover))
    }

    func precipitation(over color: V3, uv: V2, distance: Float) -> V3 {
        let crossSection = saturate(1 - abs(2 * uv.x - 1) / max(0.0001, uv.y))
        let coverage = crossSection * softwareSmooth(0, 0.52, uv.y) * (1 - softwareSmooth(0.82, 1, uv.y))
        let alpha = 0.39 * coverage * softwareSmooth(0.46, 1.6, distance) * (1 - softwareSmooth(7, 11.2, distance))
        let light = V3(0.32, 0.41, 0.51) + radiance * 0.118 + V3(0.54, 0.69, 1) * flash
        return mix(color, light, alpha)
    }

    func fog(_ color: V3, _ ray: V3, _ distance: Float) -> V3 {
        guard density > 0 else { return color }
        let transmission = expf(-density * distance)
        var air = imageLighting?.skyRadiance(ray, lod: 5) ?? atmosphere(ray, mu: saturate(dot(ray, sun)))
        if (imageLighting?.sky.horizon ?? 0) > 0, transmission < 0.92 {
            air = mix(air, sky(ray), softwareSmooth(0.08, 0.86, 1 - transmission))
        }
        return color * transmission + air * (1 - transmission)
    }

    func visibility(_ position: V3, _ normal: V3) -> Float {
        shadows?.visibility(position + shadowOffset, normal: normal) ?? 1
    }

    /// `emitted` is the radiance the surface gives off at this point: the
    /// material's emission, scaled by its emission map where it has one. It
    /// is added after lighting. The light it casts on other surfaces comes
    /// from `emitters`, which a surface takes none of its own from.
    func surface(_ s: SoftwareSurface, position: V3, view: V3, draw: Draw, emitted: V3? = nil) -> V3 {
        let material = draw.material
        let f0 = mix(V3(repeating: s.character.hasCornea ? 0.021 : 0.04), s.base, s.metallic)
        let diffuse = s.base * (1 - s.metallic)
        let tissue = s.character.diffuseNormal(s.normal)
        var ambient = mix(V3(0.12, 0.10, 0.085), V3(0.34, 0.43, 0.58), 0.5 + 0.5 * tissue.y)
        if let imageLighting { ambient = imageLighting.irradiance(tissue) }
        if let gi = draw.irradiance {
            ambient = gi.sample(draw, position: position, normal: s.geometric, ambient: ambient)
        }
        let r = s.normal * (2 * dot(s.normal, view)) - view
        let env = imageLighting?.reflection(r, roughness: s.roughness)
            ?? mix(V3(0.12, 0.11, 0.09), V3(0.53, 0.68, 0.91), saturate(2 * r.y + 0.5))
        let glossy = (1 - s.roughness) * (1 - s.roughness)
        var indirect = ambient * diffuse + mix(ambient, env, glossy) * f0
        if s.character.hasCornea {
            let grazing = powf(1 - saturate(dot(s.normal, view)), 5)
            let reflection = 0.021 + max(0, 0.979 - s.roughness) * grazing
            let reflected = mix(env, ambient, s.roughness * s.roughness)
            indirect = mix(ambient * diffuse, reflected, reflection)
        }
        if let film = s.character.film {
            let smooth = film.alpha(s.roughness * s.roughness).squareRoot()
            let reflection = imageLighting?.reflection(r, roughness: smooth) ?? env
            let lit = film.indirect(diffuse, ambient: ambient, environment: env, reflection: reflection,
                                    nv: dot(s.normal, view), roughness: s.roughness, smooth: smooth)
            indirect = mix(indirect, lit, s.character.mask)
        }
        let foliage = material.kind == .foliage
        var receiver = position
        if material.kind == .skin {
            let edge = 1 - softwareSmooth(0, 0.44, abs(dot(s.geometric, sun)))
            receiver += s.geometric * (0.0024 * s.character.mask * edge)
        }
        let visible = foliage || s.character.active || dot(s.normal, sun) > 0 ? visibility(receiver, s.geometric) : 0
        var color = indirect * s.occlusion + (emitted ?? material.emission)
        color += direct(normal: s.normal, view: view, position: position, diffuse: diffuse, f0: f0,
                        roughness: s.roughness, visible: visible, character: s.character,
                        own: emitters?.set.own(draw), geometric: s.geometric)
        if foliage {
            // Thin leaves transmit light from the back, especially toward the sun.
            let forward = saturate(dot(-view, sun))
            let through = saturate(-dot(s.normal, sun)) * (0.35 + 0.65 * forward * forward)
            color += diffuse * radiance * (visible * through / Float.pi)
        }
        return color
    }

    func direct(normal: V3, view: V3, position: V3, diffuse: V3, f0: V3,
                roughness: Float, visible: Float, character: CharacterLighting? = nil,
                own: UInt32? = nil, geometric: V3? = nil) -> V3 {
        let nv = max(0.001, dot(normal, view))
        let k = (roughness + 1) * (roughness + 1) * 0.125
        let alpha = roughness * roughness, a2 = alpha * alpha
        // Cook-Torrance with GGX distribution and Schlick-GGX visibility.
        func brdf(_ light: V3, spread: Float = 0) -> V3 {
            let nl = dot(normal, light)
            guard nl > 0 else {
                return character?.response(.zero, base: diffuse, normal: normal, view: view,
                                           light: light, roughness: roughness) ?? .zero
            }
            let h = normalized(view + light)
            let nh = saturate(dot(normal, h))
            let grazing = 1 - saturate(dot(view, h)), g2 = grazing * grazing
            let one = V3(repeating: 1)
            let fresnel = f0 + (one - f0) * (g2 * g2 * grazing)
            let d = 1 + (a2 - 1) * nh * nh
            let distribution = a2 / (Float.pi * d * d)
            let masking = 0.25 / ((nv * (1 - k) + k) * (nl * (1 - k) + k))
            let specular = fresnel * (distribution * masking)
            let lambert = (one - fresnel) * diffuse / Float.pi
            let standard = (specular + lambert) * nl
            let width = spread > 0 && character?.hasCornea == true
                ? sqrtf(sqrtf(a2 + 0.0625 * spread * spread)) : roughness
            return character?.response(standard, base: diffuse, normal: normal, view: view,
                                       light: light, roughness: width) ?? standard
        }
        var result = visible > 0 ? brdf(sun, spread: sunSpread) * radiance * visible : V3.zero
        if lights.isEmpty && (emitters == nil || own == nil) { return result }
        let uv = V2(repeating: 0.5) + V2(dot(right, position), -dot(up, position)) * projectionScale /
            max(0.000001, dot(forward, position))
        if let emitters, let own {
            result += emitters.light(at: position, uv: uv, normal: normal, geometric: geometric ?? normal, view: view,
                                     own: own, diffuse: diffuse, f0: f0, roughness: roughness,
                                     point: character?.active == true ? { brdf($0) } : nil)
        }
        var mask = lights.isEmpty ? 0 : grid.mask(at: uv)
        while mask != 0 {
            let light = lights[mask.trailingZeroBitCount]
            mask &= mask - 1
            let toLight = light.center - position
            let d2 = dot(toLight, toLight)
            let falloff = 1 - d2 * light.position.w
            guard d2 > 0, falloff > 0 else { continue }
            let direction = toLight / d2.squareRoot()
            let attenuation = light.weight(towardLight: direction) * falloff * falloff / max(d2, 0.01)
            result += brdf(direction) * light.radiance * attenuation
        }
        return result
    }
}
