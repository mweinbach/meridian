import Foundation

@inline(__always)
func softwareSmooth(_ low: Float, _ high: Float, _ value: Float) -> Float {
    let t = saturate((value - low) / (high - low))
    return t * t * (3 - 2 * t)
}

/// Integer lattice hash matching Metal's `hashCorner`, returning a value in `[0, 1)`.
@inline(__always)
func softwareHash(_ x: UInt32, _ y: UInt32, mask: UInt32 = .max) -> Float {
    var h = ((x & mask) &* 0x8da6b343) ^ ((y & mask) &* 0xd8163841)
    h = (h ^ (h >> 16)) &* 0x7feb352d
    h = (h ^ (h >> 15)) &* 0x846ca68b
    return Float(h ^ (h >> 16)) * 0x1p-32
}

/// Continuous value noise with integer hashing shared by the sky, puddles and shore foam.
func softwareNoise(_ p: V2, mask: UInt32 = .max) -> Float {
    let ix = p.x.rounded(.down), iy = p.y.rounded(.down)
    let x = UInt32(truncatingIfNeeded: Int(ix)), y = UInt32(truncatingIfNeeded: Int(iy))
    let f = p - V2(ix, iy)
    let t = f * f * (V2(repeating: 3) - f * 2)
    let a = softwareHash(x, y, mask: mask), b = softwareHash(x &+ 1, y, mask: mask)
    let c = softwareHash(x, y &+ 1, mask: mask), d = softwareHash(x &+ 1, y &+ 1, mask: mask)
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
    let day: Float
    let clipBelowWater: Bool
    let time, waterTime, height: Float
    let wetness, rain: Float
    let wind: V2
    let skin: V4
    private let shelters: [WeatherShelter]
    let scattering: LightScattering
    let cloudCover, flash: Float
    let cloudOffset: V2
    let originXZ: V2
    let reflection: HDRFrame?
    let right, up, forward: V3
    let projectionScale: V2
    let orthographic: Bool
    private let density, sunSpread: Float
    private let lights: [LocalLight]
    private let pointLinkBits: [UInt32]
    private let grid: LightGrid
    private let shadows: SoftwareShadows?
    private let volumes: [RenderVolume]
    private let emitters: SoftwareEmitters?
    private let areaLights: SoftwareAreaLights?
    private let localShadows: SoftwareLocalShadowAtlas?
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
         emitters: SoftwareEmitters? = nil, areaLights: SoftwareAreaLights? = nil,
         localShadows: SoftwareLocalShadowAtlas? = nil) {
        self.emitters = emitters
        self.areaLights = areaLights
        self.localShadows = localShadows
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
        wind = V2(scene.weather?.wind.x ?? 0, scene.weather?.wind.z ?? 0)
        cloudCover = scene.cloudCover
        flash = scene.flash
        cloudOffset = scene.cloudOffset
        sun = normalized(scene.sunDirection)
        day = softwareSmooth(0, 0.40, sun.y)
        clipBelowWater = scene.clipBelowWater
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
        orthographic = camera.isOrthographic
        projectionScale = V2(repeating: 0.5) / extent
        self.shadows = shadows
        self.volumes = scene.volumes
        shadowOffset = shadows.map { V3(camera.position - $0.origin) } ?? .zero
        lights = scene.lights.map { LocalLight($0, eye: camera.position) }
        pointLinkBits = scene.pointLightLinkBits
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

    /// Procedural horizon-to-zenith sky matching Metal's `skylight`. As the sun
    /// rises, the copper horizon contracts to a forward-scattering aureole.
    static func skylight(_ ray: V3, mu: Float, day: Float) -> V3 {
        let mu2 = mu * mu, mu4 = mu2 * mu2, mu8 = mu4 * mu4, mu16 = mu8 * mu8
        let dusk = mix(V3(0.68, 0.79, 0.92), V3(1.26, 0.85, 0.51), mu4)
        let blue = mix(V3(0.26, 0.49, 0.84), V3(0.94, 0.69, 0.45), mu16)
        let zenith = mix(V3(0.047, 0.16, 0.39), V3(0.015, 0.085, 0.32), day)
        let t = saturate(ray.y).squareRoot()
        return mix(mix(dusk, blue, day), zenith, t + day * 0.55 * t * (1 - t))
    }

    /// The procedural clear sky for a sun of the given colour, which a
    /// generated environment reuses. `disc` scales the drawn solar disc.
    static func clearSky(_ ray: V3, mu: Float, sun radiance: V3, day: Float = 0, disc: Float = 15) -> V3 {
        let halo: Float = mu > 0 ? 0.14 * powf(mu, 32 + 60 * day) : 0
        let disk = disc > 0 ? disc * softwareSmooth(0.99994, 0.99998, mu) : 0
        return skylight(ray, mu: mu, day: day) + radiance * (halo + disk)
    }

    private func atmosphere(_ ray: V3, mu: Float, disc: Float = 15) -> V3 {
        mix(Self.clearSky(ray, mu: mu, sun: radiance, day: day, disc: disc), V3(0.23, 0.28, 0.33), rain * 0.86)
    }

    func sky(_ ray: V3) -> V3 {
        if let imageLighting {
            if clipBelowWater { return imageLighting.skyRadiance(ray, lod: 0) }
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
        // Planar water reflections omit the solar disc; the water BRDF integrates it.
        let clear = atmosphere(ray, mu: mu, disc: clipBelowWater ? 0 : 15)
        guard ray.y > 0.025 else { return clear }
        let p = V2(ray.x, ray.z) * (2.35 / (ray.y + 0.045)) + cloudOffset
        let f = clouds(p, octaves: 6)
        let cover = softwareSmooth(0.49 + 0.03 * day, 0.64, f + rain * 0.19 + cloudCover * 0.22) * softwareSmooth(0.025, 0.19, ray.y)
        guard cover > 0 else { return clear }
        let g = clouds(p + V2(sun.x, sun.z) * 0.19, octaves: 3)
        let lit = saturate(0.5 + (3.2 + 2 * day) * (f - g) + (1 + 2 * day) * (0.6 - f))
        let base = mix(V3(0.30, 0.40, 0.54), V3(0.11, 0.17, 0.29), day)
        let rim = 1 - softwareSmooth(0.54, 0.68, g)
        let glowA = 0.10 + 0.25 * lit
        let glowB = 0.018 + rim * (0.12 + 0.32 * lit)
        let glowFactor = glowA + (glowB - glowA) * day
        let glow = radiance * ((mu > 0 ? powf(mu, 8 + 12 * day) : 0) * glowFactor)
        let cloud = mix(base, V3(1.42, 1.31, 1.18), lit) + glow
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
        let env = imageLighting?.skyRadiance(r,lod:2.6) ?? Self.skylight(r, mu: saturate(dot(r, sun)), day: day)
        var local = V3.zero
        let uv = V2(repeating:0.5) + V2(dot(right,p),-dot(up,p)) * projectionScale / (orthographic ? 1 : max(0.000001,dot(forward,p)))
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
        let midHeight = max(0, height + 0.5 * ray.y * distance)
        let opticalDepth = density * expf(-midHeight * 0.0048) * distance
        let transmission = expf(-opticalDepth)
        var air: V3
        if let imageLighting {
            air = imageLighting.skyRadiance(ray, lod: 5)
            if (imageLighting.sky.horizon ?? 0) > 0, transmission < 0.92 {
                air = mix(air, sky(ray), softwareSmooth(0.08, 0.86, 1 - transmission))
            }
        } else {
            let mu = saturate(dot(ray, sun))
            let mu2 = mu * mu, mu4 = mu2 * mu2, mu8 = mu4 * mu4, mu16 = mu8 * mu8, mu32 = mu16 * mu16
            air = Self.skylight(ray, mu: mu, day: day) + radiance * (0.045 * mu32 * mu32)
            air *= mix(V3(0.47, 0.59, 0.76), V3(repeating: 1), softwareSmooth(0, 1.8, opticalDepth))
        }
        return color * transmission + air * (1 - transmission)
    }

    /// Segment attenuation for the CPU path tracer, matching `MetalRayShaders`.
    func pathFog(_ ray: V3, distance: Float, startY: Float) -> (inscatter: V3, transmission: Float) {
        guard density > 0 else { return (.zero, 1) }
        let midHeight = max(0, height + startY + 0.5 * ray.y * distance)
        let transmission = expf(-density * distance * expf(-midHeight * 0.0048))
        var air = imageLighting?.skyRadiance(ray, lod: 5) ?? Self.skylight(ray, mu: saturate(dot(ray, sun)), day: day)
        if (imageLighting?.sky.horizon ?? 0) > 0, transmission < 0.92 {
            air = mix(air, sky(ray), softwareSmooth(0.08, 0.86, 1 - transmission))
        }
        return (air * (1 - transmission), transmission)
    }

    func visibility(_ position: V3, _ normal: V3) -> Float {
        var vis = shadows?.visibility(position + shadowOffset, normal: normal) ?? 1
        if vis > 0 && !volumes.isEmpty {
            vis *= SoftwareVolumes.transmittance(volumes, origin: position + normal * 0.001, direction: sun, tMin: 0, tMax: 1e20)
        }
        return vis
    }

    /// Matches Metal's `reflectedSky` five-tap elevation average over the horizon.
    private static func reflectedSky(_ r: V3, roughness: Float, sun: V3, day: Float) -> V3 {
        let spread = 4 * roughness * roughness
        let across = hypotf(r.x, r.z)
        let heading = across > 1e-5 ? V2(r.x, r.z) / across : V2(0, 1)
        let taps: [(Float, Float)] = [(-1.0, 0.0625), (-0.5, 0.25), (0.0, 0.375), (0.5, 0.25), (1.0, 0.0625)]
        let lo = -0.12 - roughness * 0.4, hi = 0.04 + roughness * 0.4
        var sum = V3.zero
        for (offset, weight) in taps {
            let y = max(-1, min(1, r.y + offset * spread))
            let xz = heading * max(0, 1 - y * y).squareRoot()
            let d = V3(xz.x, y, xz.y)
            let horizon = softwareSmooth(lo, hi, y)
            sum += mix(V3(0.105, 0.078, 0.052), skylight(d, mu: saturate(dot(d, sun)), day: day), horizon) * weight
        }
        return sum
    }

    /// `emitted` is the radiance the surface gives off at this point: the
    /// material's emission, scaled by its emission map where it has one. It
    /// is added after lighting. The light it casts on other surfaces comes
    /// from `emitters`, which a surface takes none of its own from.
    func surface(_ s: SoftwareSurface, position: V3, view: V3, draw: Draw, emitted: V3? = nil) -> V3 {
        if let p = s.principled, p.hasShadingLayers {
            return principledSurface(s, p, position: position, view: view, draw: draw,
                                     emitted: emitted, refracted: nil, hasBackdrop: false).front
        }
        let material = draw.material
        let f0 = mix(V3(repeating: s.character.hasCornea ? 0.021 : 0.04), s.base, s.metallic)
        let diffuse = s.base * (1 - s.metallic)
        let tissue = s.character.diffuseNormal(s.normal)
        let skyFactor = saturate(0.5 + 0.5 * tissue.y)
        var ambient = mix(V3(0.103, 0.075, 0.051), V3(0.276, 0.335, 0.54), skyFactor)
        let bounce = saturate(s.normal.x * sun.x + s.normal.z * sun.z) * (1 - skyFactor)
        ambient += radiance * (0.023 * bounce * saturate(sun.y))
        if let imageLighting { ambient = imageLighting.irradiance(tissue) }
        if let gi = draw.irradiance {
            ambient = gi.sample(draw, position: position, normal: s.geometric, ambient: ambient)
        }
        let r = s.normal * (2 * dot(s.normal, view)) - view
        let env = imageLighting?.reflection(r, roughness: s.roughness)
            ?? Self.reflectedSky(r, roughness: s.roughness, sun: sun, day: day)
        let filtered = mix(env, ambient, s.roughness * s.roughness)
        let grazing = 1 - saturate(dot(s.normal, view)), g2 = grazing * grazing
        let foliage = material.kind == .foliage
        let crown = foliage && material.orm == nil && material.roughness >= 0.99
        // Keep zero-reflectance black metals (metallic = 1, base = 0) and matte
        // canopy crown cards completely free of grazing Fresnel sky bleed.
        let fresnel = f0 == .zero || crown ? .zero : mix(f0, pointwiseMax(V3(repeating: 1 - s.roughness), f0), g2 * g2 * grazing)
        var indirect = ambient * diffuse + filtered * fresnel * (1 - 0.56 * s.roughness)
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
        var receiver = position
        if material.kind == .skin {
            let edge = 1 - softwareSmooth(0, 0.44, abs(dot(s.geometric, sun)))
            receiver += s.geometric * (0.0024 * s.character.mask * edge)
        }
        let visible = foliage || s.character.active || dot(s.normal, sun) > 0 ? visibility(receiver, s.geometric) : 0
        var color = indirect * s.occlusion + (emitted ?? material.emission)
        color += direct(normal: s.normal, view: view, position: position, diffuse: diffuse, f0: crown ? .zero : f0,
                        roughness: s.roughness, visible: visible, character: s.character,
                        own: emitters?.set.own(draw), geometric: s.geometric, lightMask: draw.lightMask)
        if foliage {
            // Thin leaves transmit light from the back, matching Metal's standardDirect.
            let forward = saturate(dot(-view, sun))
            let f2 = forward * forward
            let through = saturate(-dot(s.normal, sun)) * (0.20 + 0.46 * f2 * f2)
            color += diffuse * radiance * (visible * through / Float.pi)
        }
        return color
    }

    func direct(normal: V3, view: V3, position: V3, diffuse: V3, f0: V3,
                roughness: Float, visible: Float, character: CharacterLighting? = nil,
                own: UInt32? = nil, geometric: V3? = nil, lightMask: UInt32 = .max) -> V3 {
        let nv = max(0.001, dot(normal, view))
        let alpha = roughness * roughness, a2 = alpha * alpha
        // Cook-Torrance with GGX distribution and height-correlated Smith masking.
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
            let fresnel = f0 == .zero ? .zero : f0 + (one - f0) * (g2 * g2 * grazing)
            let d = 1 + (a2 - 1) * nh * nh
            let distribution = a2 / (Float.pi * d * d)
            let masking = 0.5 / (nl * sqrtf(a2 + (1 - a2) * nv * nv) + nv * sqrtf(a2 + (1 - a2) * nl * nl))
            let specular = fresnel * (distribution * masking)
            let lambert = (one - fresnel) * diffuse / Float.pi
            let standard = (specular + lambert) * nl
            let width = spread > 0 && character?.hasCornea == true
                ? sqrtf(sqrtf(a2 + 0.0625 * spread * spread)) : roughness
            return character?.response(standard, base: diffuse, normal: normal, view: view,
                                       light: light, roughness: width) ?? standard
        }
        var result = visible > 0 ? brdf(sun, spread: sunSpread) * radiance * visible : V3.zero
        if lights.isEmpty && (emitters == nil || own == nil) && areaLights == nil { return result }
        let uv = V2(repeating: 0.5) + V2(dot(right, position), -dot(up, position)) * projectionScale /
            (orthographic ? 1 : max(0.000001, dot(forward, position)))
        if let emitters, let own {
            result += emitters.light(at: position, uv: uv, normal: normal, geometric: geometric ?? normal, view: view,
                                     own: own, diffuse: diffuse, f0: f0, roughness: roughness,
                                     point: character?.active == true ? { brdf($0) } : nil)
        }
        var mask = lights.isEmpty ? 0 : grid.mask(at: uv)
        while mask != 0 {
            let index = mask.trailingZeroBitCount
            let light = lights[index]
            mask &= mask - 1
            if index < pointLinkBits.count {
                let bit = pointLinkBits[index]
                if bit != 0 && (lightMask & bit) == 0 { continue }
            }
            let toLight = light.center - position
            let d2 = dot(toLight, toLight)
            let falloff = 1 - d2 * light.position.w
            guard d2 > 0, falloff > 0 else { continue }
            let direction = toLight / d2.squareRoot()
            var attenuation = light.weight(towardLight: direction) * falloff * falloff / max(d2, 0.01)
            if let localShadows {
                attenuation *= localShadows.pointVisibility(index, at: position, normal: geometric ?? normal)
            }
            if !volumes.isEmpty && attenuation > 0 {
                attenuation *= SoftwareVolumes.transmittance(volumes, origin: position, direction: direction, tMin: 0, tMax: d2.squareRoot())
            }
            result += brdf(direction) * light.radiance * attenuation
        }
        if let areaLights {
            result += areaLights.shadeStandard(at: position, normal: normal, geometric: geometric ?? normal,
                                               view: view, diffuse: diffuse, f0: f0, roughness: roughness,
                                               shadows: localShadows,
                                               point: character?.active == true ? { brdf($0) } : nil,
                                               lightMask: lightMask)
        }
        return result
    }

    func envReflection(_ r: V3, roughness: Float) -> V3 {
        imageLighting?.reflection(r, roughness: roughness)
            ?? Self.reflectedSky(r, roughness: roughness, sun: sun, day: day)
    }

    /// Principled layered raster shading shared with the Metal rasterizer.
    /// `front` is the surface's reflected/scattered/emitted light (fogged by caller);
    /// `transmitted` is the already-fogged backdrop contribution when `hasBackdrop` is true.
    func principledSurface(_ s: SoftwareSurface, _ p: PrincipledParams, position: V3, view: V3, draw: Draw,
                           emitted: V3?, refracted: V3?, hasBackdrop: Bool) -> (front: V3, transmitted: V3, transWeight: Float) {
        let material = draw.material
        let n = s.normal
        let nv = max(0.001, dot(n, view))
        let one = V3(repeating: 1)
        let (f0D, f90D) = PrincipledMath.dielectricF0(ior: p.ior, specular: p.specular, tint: p.specularTint)
        let m = s.metallic
        let diel = 1 - m
        let tr = diel * p.transmission
        let opDiel = diel * (1 - p.transmission)
        let f0Base = s.base * m + f0D * opDiel
        let f90Base = one * m + f90D * opDiel
        let diffuse = s.base * opDiel
        let baseR = max(0.02, p.rawRoughness)
        let alphaB = max(0.002, baseR * baseR), aB2 = alphaB * alphaB
        let visB = PrincipledMath.ggxVisibleScale(nv: nv, a2: aB2)
        let useAniso = p.anisotropy > 0, useMS = p.energyCompensation
        let anisoFrame = useAniso
            ? PrincipledMath.tangentFrame(normal: n, tangent: s.tangent, rotation: p.anisotropyRotation)
            : RayFrame(n)
        let (axB, ayB) = useAniso ? PrincipledMath.anisoRoughness(alphaB, p.anisotropy) : (alphaB, alphaB)
        let avB = useAniso ? PrincipledMath.ggxAnisoLambdaScale(view, frame: anisoFrame, ax: axB, ay: ayB)
            : sqrtf(aB2 + (1 - aB2) * nv * nv)
        let specSumW = m + opDiel
        let f0Eff = specSumW > 1e-6 ? f0Base * (1 / specSumW) : .zero
        let msScale = useMS ? PrincipledMath.msCompensation(f0: f0Eff, mu: nv, alpha: alphaB) : one
        let eta = 1 / p.ior

        let coatR = max(0.02, p.clearcoatRoughness)
        let alphaC = max(0.002, coatR * coatR), aC2 = alphaC * alphaC
        let visC = PrincipledMath.ggxVisibleScale(nv: nv, a2: aC2)
        let coatFnv: Float = p.clearcoat > 0 ? PrincipledMath.fresnelSchlick(nv, f0: 0.04) : 0
        let coatAtten = max(0, 1 - p.clearcoat * coatFnv)

        let alphaS = PrincipledMath.sheenAlpha(p.sheenRoughness)
        let sheenColor = p.sheenTint * p.sheen
        let eSheen: Float = p.sheen > 0 ? PrincipledMath.sheenAlbedo(nv: nv, alpha: alphaS) : 0
        let sheenAtten = max(0, 1 - sheenColor.max() * eSheen)
        let belowCoat = sheenAtten * coatAtten

        let fDielNV = PrincipledMath.fresnelSchlick(nv, f0: f0D, f90: f90D)
        let kD = one - fDielNV

        let hasSSS = p.subsurface > 0 && opDiel > 0
        let mfp = V3(max(1e-4, p.subsurfaceRadius.x * p.subsurfaceScale),
                     max(1e-4, p.subsurfaceRadius.y * p.subsurfaceScale),
                     max(1e-4, p.subsurfaceRadius.z * p.subsurfaceScale))
        let wrap = p.subsurfaceScale > 0
            ? V3(min(0.85, max(0.05, mfp.x * 4.5)), min(0.85, max(0.05, mfp.y * 4.5)), min(0.85, max(0.05, mfp.z * 4.5)))
            : .zero
        let wrapDenom = (one + wrap) * (one + wrap)
        let sssThroughColor = V3(mfp.x / (mfp.x + 0.06), mfp.y / (mfp.y + 0.06), mfp.z / (mfp.z + 0.06))

        func sampleAmbient(_ dir: V3) -> V3 {
            if let imageLighting { return imageLighting.irradiance(dir) }
            let skyF = saturate(0.5 + 0.5 * dir.y)
            var a = mix(V3(0.103, 0.075, 0.051), V3(0.276, 0.335, 0.54), skyF)
            let bounce = saturate(dir.x * sun.x + dir.z * sun.z) * (1 - skyF)
            a += radiance * (0.023 * bounce * saturate(sun.y))
            return a
        }

        var ambient = sampleAmbient(n)
        if hasSSS {
            let backAmb = sampleAmbient(-n)
            ambient = mix(ambient, (ambient + backAmb) * 0.5, p.subsurface * 0.55)
        }
        if let gi = draw.irradiance {
            ambient = gi.sample(draw, position: position, normal: s.geometric, ambient: ambient)
        }

        let refl = n * (2 * dot(n, view)) - view
        let envBase = envReflection(refl, roughness: baseR)
        let filteredBase = mix(envBase, ambient, baseR * baseR)
        let g = PrincipledMath.fifth(1 - saturate(nv))
        let envFBase = mix(f0Base, pointwiseMax(f90Base * (1 - baseR), f0Base), g)
        let envBaseSpec = (f0Base == .zero && f90Base == .zero) ? V3.zero : filteredBase * envFBase * (1 - 0.56 * baseR) * msScale
        var indirectBase = ambient * diffuse * kD + envBaseSpec
        if tr > 0 {
            let fgNV = PrincipledMath.fresnelDielectric(nv, eta: eta)
            indirectBase += envBase * (tr * fgNV * (1 - 0.35 * baseR))
        }
        var indirect = indirectBase * belowCoat
        if p.clearcoat > 0 {
            let envCoat = envReflection(refl, roughness: coatR)
            let filtCoat = mix(envCoat, ambient, coatR * coatR)
            let cF = 0.04 + max(0, 0.96 - coatR) * g
            indirect += filtCoat * (sheenAtten * p.clearcoat * cF * (1 - 0.56 * coatR))
        }
        if p.sheen > 0 {
            let envSheen = mix(envReflection(refl, roughness: max(0.35, p.sheenRoughness)), ambient, 0.45)
            indirect += sheenColor * envSheen * eSheen
        }

        func brdf(_ light: V3, visible: Float) -> V3 {
            let nl = dot(n, light)
            var baseOut = V3.zero
            if hasSSS {
                let wnl = wrap + V3(repeating: nl)
                let scatter = V3(max(0, wnl.x), max(0, wnl.y), max(0, wnl.z)) / wrapDenom
                let front = max(0, nl)
                let uBack = saturate((nl + 0.25) * 2)
                let tBack = uBack * uBack * (3 - 2 * uBack)
                let wrapVis = 0.35 * (1 - tBack) + visible * (0.65 + 0.35 * tBack)
                let diffLobe = mix(V3(repeating: front * visible), scatter * wrapVis, p.subsurface)
                let fwd = saturate(-dot(view, light))
                let backTerm = saturate(-nl + 0.35) * (0.25 + 0.75 * fwd * fwd * fwd)
                let litVis = 1 + (visible - 1) * 0.35
                let backVis = 0.65 + (litVis - 0.65) * tBack
                let backLobe = sssThroughColor * (backTerm * (p.thinWalled ? 0.65 : 0.45) * p.subsurface * backVis)
                baseOut += diffuse * kD * ((diffLobe + backLobe) / Float.pi)
            } else if nl > 0 {
                baseOut += diffuse * kD * (nl * visible / Float.pi)
            }
            var coatOut = V3.zero
            var sheenOut = V3.zero
            if nl > 0 && visible > 0 {
                let h = normalized(view + light)
                let nh = saturate(dot(n, h))
                let vh = saturate(dot(view, h))
                let sFactor: Float
                if useAniso || useMS {
                    sFactor = PrincipledMath.ggxAnisoEval(frame: anisoFrame, nv: nv, nl: nl, l: light, h: h,
                                                          ax: axB, ay: ayB, av: avB).factor
                } else {
                    let sPDF = PrincipledMath.ggxVndfPDF(nh: nh, a2: aB2, visibleScale: visB)
                    sFactor = sPDF * PrincipledMath.ggxG1(nl: nl, a2: aB2)
                }
                let fB = PrincipledMath.fresnelSchlick(vh, f0: f0Base, f90: f90Base)
                baseOut += fB * msScale * (sFactor * visible)
                if tr > 0 {
                    let fg = PrincipledMath.fresnelDielectric(vh, eta: eta)
                    baseOut += V3(repeating: tr * fg * sFactor * visible)
                }
                if p.clearcoat > 0 {
                    let cPDF = PrincipledMath.ggxVndfPDF(nh: nh, a2: aC2, visibleScale: visC)
                    let g1C = PrincipledMath.ggxG1(nl: nl, a2: aC2)
                    let fc = PrincipledMath.fresnelSchlick(vh, f0: 0.04)
                    coatOut = V3(repeating: p.clearcoat * fc * cPDF * g1C * visible)
                }
                if p.sheen > 0 {
                    let sh = PrincipledMath.charlieResponse(nv: nv, nl: nl, nh: nh, alpha: alphaS)
                    sheenOut = sheenColor * (sh * visible)
                }
            }
            return baseOut * belowCoat + coatOut * sheenAtten + sheenOut
        }

        let vis = hasSSS || dot(n, sun) > 0 ? visibility(position, s.geometric) : 0
        var color = indirect * s.occlusion + (emitted ?? material.emission)
        color += brdf(sun, visible: vis) * radiance

        let uv = V2(repeating: 0.5) + V2(dot(right, position), -dot(up, position)) * projectionScale /
            (orthographic ? 1 : max(0.000001, dot(forward, position)))
        var mask = lights.isEmpty ? 0 : grid.mask(at: uv)
        while mask != 0 {
            let index = mask.trailingZeroBitCount
            let light = lights[index]
            mask &= mask - 1
            if index < pointLinkBits.count {
                let bit = pointLinkBits[index]
                if bit != 0 && (draw.lightMask & bit) == 0 { continue }
            }
            let toLight = light.center - position
            let d2 = dot(toLight, toLight)
            let falloff = 1 - d2 * light.position.w
            guard d2 > 0, falloff > 0 else { continue }
            let direction = toLight / d2.squareRoot()
            let attenuation = light.weight(towardLight: direction) * falloff * falloff / max(d2, 0.01)
            var localVis = localShadows?.pointVisibility(index, at: position, normal: s.geometric) ?? 1
            if !volumes.isEmpty && localVis > 0 {
                localVis *= SoftwareVolumes.transmittance(volumes, origin: position, direction: direction, tMin: 0, tMax: d2.squareRoot())
            }
            color += brdf(direction, visible: localVis) * light.radiance * attenuation
        }
        if let areaLights {
            color += areaLights.shadePrincipled(at: position, normal: n, geometric: s.geometric, view: view, nv: nv,
                                                diffuseKD: diffuse * kD, f0Base: f0Base, f90Base: f90Base,
                                                alphaB: alphaB, aB2: aB2, visB: visB, tr: tr, eta: eta,
                                                coat: p.clearcoat, alphaC: alphaC, aC2: aC2, visC: visC,
                                                sheenColor: sheenColor, alphaS: alphaS, belowCoat: belowCoat,
                                                sheenAtten: sheenAtten, shadows: localShadows,
                                                lightMask: draw.lightMask)
        }
        if let emitters {
            let own = emitters.set.own(draw)
            color += emitters.light(at: position, uv: uv, normal: n, geometric: s.geometric, view: view,
                                    own: own, diffuse: diffuse * kD * belowCoat, f0: f0Base * belowCoat,
                                    roughness: baseR, point: { brdf($0, visible: 1) })
        }

        var transmitted = V3.zero
        var transWeight: Float = 0
        if tr > 0 {
            let fgNV = PrincipledMath.fresnelDielectric(nv, eta: eta)
            transWeight = tr * (1 - fgNV) * belowCoat
            var tint = V3(saturate(s.base.x), saturate(s.base.y), saturate(s.base.z))
            if !p.thinWalled && p.attenuationDistance > 0 {
                let avgScale = (abs(draw.scale.x) + abs(draw.scale.y) + abs(draw.scale.z)) / 3
                let chord = avgScale * max(0.35, nv) * 1.4
                tint *= PrincipledMath.exp3(p.extinction * -chord)
            }
            let behind: V3
            if let refracted {
                behind = refracted
            } else {
                let rDir = p.thinWalled ? -view : normalized(n * (eta * nv - sqrtf(max(0, 1 - eta * eta * (1 - nv * nv)))) - view * eta)
                behind = envReflection(rDir, roughness: baseR)
            }
            if hasBackdrop {
                transmitted = behind * (tint * transWeight)
            } else {
                color += behind * (tint * transWeight)
            }
        }
        return (color, transmitted, transWeight)
    }
}
