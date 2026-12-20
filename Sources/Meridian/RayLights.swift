import Foundation

struct RayVertex {
    let position, face: V3
    let epsilon: Float
    let bsdf: RayBSDF
    let foliage: Bool
    let lightMask: UInt32

    init(position: V3, face: V3, view: V3, surface: SoftwareSurface, kind: SurfaceKind,
         frontFace: Bool = true, lightMask: UInt32 = .max) {
        self.position = position
        self.face = face
        epsilon = max(0.00001, max(abs(position.x), abs(position.y), abs(position.z)) * (12 * Float.ulpOfOne))
        bsdf = RayBSDF(surface, view: view, water: kind == .water || kind == .liquid, face: face, frontFace: frontFace)
        foliage = kind == .foliage
        self.lightMask = lightMask
    }

    func offset(toward direction: V3) -> V3 {
        position + face * (dot(direction, face) < 0 ? -epsilon : epsilon)
    }

    func response(_ light: V3) -> (factor: V3, pdf: Float) {
        if dot(face, light) > 0 || bsdf.character.active || bsdf.principled != nil { return bsdf.evaluate(light) }
        guard foliage else { return (.zero, 0) }
        let forward = saturate(-dot(bsdf.view, light))
        let through = saturate(-dot(bsdf.frame.z, light)) * (0.35 + 0.65 * forward * forward)
        return (bsdf.diffuse * (through / Float.pi), 0)
    }
}

struct RayAreaHit: Sendable {
    let distance: Float
    let radiance: V3
}

struct RayLights: Sendable {
    private let points: [LocalLight]
    private let pointShadows: [Bool]?
    private let pointLinkBits: [UInt32]
    private let areas: [PackedAreaLight]
    private let areaLinkBits: [UInt32]
    private let sun: RayFrame
    private let sunColor: V3
    private let sunSpread: Float
    let emitters: RayEmitters?
    private let total: Float
    let environment: RayEnvironment?
    private let sampling: Bool
    private let volumes: SoftwareVolumes?

    var hasAreaLights: Bool { !areas.isEmpty }

    /// Whether a path's last vertex has light to look for along a scattered
    /// ray: emitting surfaces, analytic area lights, or an environment bright enough to sample.
    var gathers: Bool { emitters != nil || environment != nil || !areas.isEmpty }

    /// `sampling` off leaves emitters and the environment to be found by
    /// scattered rays alone: slower to converge, and the same answer.
    init(_ scene: RenderScene, sampling: Bool = true, volumes: SoftwareVolumes? = nil) {
        self.sampling = sampling
        self.volumes = volumes
        sun = RayFrame(normalized(scene.sunDirection))
        sunColor = scene.sunColor
        sunSpread = scene.effects.map { 1 - cosf($0.sunAngle) } ?? 0.0000108
        let eye = scene.camera.position
        points = scene.lights.map { LocalLight($0, eye: eye) }
        if scene.lights.contains(where: { $0.castsShadow == false }) {
            pointShadows = scene.lights.map { $0.castsShadow != false }
        } else {
            pointShadows = nil
        }
        if scene.areaLights.isEmpty {
            areas = []
        } else {
            areas = scene.areaLights.prefix(AreaLight.maximumActive).map {
                PackedAreaLight($0, eye: eye, shadowSlot: -1, forRaster: false)
            }
        }
        pointLinkBits = scene.pointLightLinkBits
        areaLinkBits = scene.areaLightLinkBits
        let list = RayEmitters(scene.allDraws)
        emitters = list.total > 0 ? list : nil
        total = emitters?.total ?? 0
        environment = RayEnvironment(scene.imageLighting)
    }

    /// MIS weight for image light reached by a BSDF-sampled ray. One when
    /// the environment is not sampled directly or the previous event was not.
    func environmentWeight(_ direction: V3, previousPDF: Float) -> Float {
        guard sampling, let environment, previousPDF > 0 else { return 1 }
        return weight(previousPDF, against: environment.pdf(direction))
    }

    // Power heuristic. Work with ratios to avoid squaring large densities.
    private func weight(_ pdf: Float, against other: Float) -> Float {
        let ratio = other / max(pdf, 1e-20)
        return 1 / (1 + ratio * ratio)
    }

    /// Light a surface emits toward the ray that hit it, weighted against
    /// the chance that direct sampling at the previous vertex chose this point.
    func emission(_ color: V3, hit: RayHit, view: V3, previousPDF: Float) -> V3 {
        guard sampling, previousPDF > 0, let emitters, color != .zero else { return color }
        let cosine = dot(hit.geometric, view)
        guard cosine > 0 else { return .zero }
        let density = emitters.density(draw: hit.draw, triangle: hit.triangle / 3, weights: V2(hit.weights.y, hit.weights.z))
        let lightPDF = (density / total) * hit.distance * hit.distance / cosine
        return color * weight(previousPDF, against: lightPDF)
    }

    /// Intersect a ray against all analytic area lights, returning the closest visible hit
    /// before `maximum`, with MIS power-heuristic weighting when `previousPDF > 0`.
    func intersectArea(origin: V3, direction: V3, minimum: Float, maximum: Float,
                       primary: Bool, previousPDF: Float, receiverMask: UInt32 = .max) -> RayAreaHit? {
        guard !areas.isEmpty else { return nil }
        var bestT = maximum
        var bestRadiance = V3.zero
        var hitAny = false
        for i in areas.indices {
            if !primary && i < areaLinkBits.count {
                let bit = areaLinkBits[i]
                if bit != 0 && (receiverMask & bit) == 0 { continue }
            }
            let light = areas[i]
            if primary && !light.isVisibleInCamera { continue }
            guard let (t, pdf, cosL) = Self.intersect(light, origin: origin, direction: direction,
                                                      minimum: minimum, maximum: bestT) else { continue }
            let fade = areaRangeFade(t * t, light.invRangeSq)
            guard fade > 0 else { continue }
            let shape = light.shapeCode
            let spreadW: Float = (shape == 0 || shape == 1) ? areaSpreadWeight(cosL, light.cosHalfSpread) : 1
            guard spreadW > 0 else { continue }
            let mis: Float = (!primary && sampling && previousPDF > 0 && pdf > 0)
                ? weight(previousPDF, against: pdf) : 1
            let rad = light.color * (spreadW * fade * mis)
            if rad.x.isFinite && rad.y.isFinite && rad.z.isFinite {
                bestT = t
                bestRadiance = rad
                hitAny = true
            }
        }
        return hitAny ? RayAreaHit(distance: bestT, radiance: bestRadiance) : nil
    }

    private static func intersect(_ light: PackedAreaLight, origin: V3, direction: V3,
                                  minimum: Float, maximum: Float) -> (t: Float, pdf: Float, cosL: Float)? {
        let center = light.center
        let shape = light.shapeCode
        if shape == 0 || shape == 1 {
            let nL = light.axisZ
            let denom = dot(nL, direction)
            guard abs(denom) > 1e-7 else { return nil }
            let t = dot(center - origin, nL) / denom
            guard t > minimum && t < maximum && t.isFinite else { return nil }
            let rawCos = -denom
            let cosL = light.isTwoSided ? abs(rawCos) : rawCos
            guard cosL > 1e-6 else { return nil }
            let rel = origin + direction * t - center
            let lx = dot(rel, light.axisX)
            let ly = dot(rel, light.axisY)
            if shape == 0 {
                guard abs(lx) <= light.right.w && abs(ly) <= light.up.w else { return nil }
            } else {
                let r = light.right.w
                guard lx * lx + ly * ly <= r * r else { return nil }
            }
            let pdf = (t * t) / (light.area * cosL)
            guard pdf.isFinite else { return nil }
            return (t, pdf, cosL)
        } else if shape == 2 {
            let r = light.right.w
            let r2 = r * r
            let oc = origin - center
            let dc2 = dot(oc, oc)
            let c = dc2 - r2
            guard c > r2 * 0.0001 + 1e-8 else { return nil }
            let b = dot(oc, direction)
            let disc = b * b - c
            guard disc > 0 else { return nil }
            let t = -b - disc.squareRoot()
            guard t > minimum && t < maximum && t.isFinite else { return nil }
            let sinMax2 = min(0.999999, r2 / dc2)
            let cosMax = max(0, 1 - sinMax2).squareRoot()
            let oneMinus = max(1e-12, sinMax2 / (1 + cosMax))
            let pdf = 1 / (2 * Float.pi * oneMinus)
            guard pdf.isFinite else { return nil }
            return (t, pdf, 1)
        } else {
            // Capsule aligned with local X: segment [-hl, +hl], radius r.
            let hl = light.right.w
            let r = light.up.w
            let r2 = r * r
            let rel = origin - center
            let u = light.axisX
            let v = light.axisY
            let w = light.axisZ
            let o = V3(dot(rel, u), dot(rel, v), dot(rel, w))
            let d = V3(dot(direction, u), dot(direction, v), dot(direction, w))
            let px = max(-hl, min(hl, o.x))
            let insideDX = o.x - px
            let insideD2 = insideDX * insideDX + o.y * o.y + o.z * o.z
            guard insideD2 > r2 * 1.0001 + 1e-8 else { return nil }
            var bestT = maximum
            var bestN = V3.zero
            var found = false
            let a = d.y * d.y + d.z * d.z
            if a > 1e-10 {
                let b = o.y * d.y + o.z * d.z
                let c = o.y * o.y + o.z * o.z - r2
                let disc = b * b - a * c
                if disc >= 0 {
                    let tc = (-b - disc.squareRoot()) / a
                    if tc > minimum && tc < bestT {
                        let hx = o.x + tc * d.x
                        if abs(hx) <= hl {
                            let ny = o.y + tc * d.y
                            let nz = o.z + tc * d.z
                            let nLen = max(1e-7, (ny * ny + nz * nz).squareRoot())
                            bestT = tc
                            bestN = V3(0, ny / nLen, nz / nLen)
                            found = true
                        }
                    }
                }
            }
            for sx: Float in [-hl, hl] {
                let ocx = o.x - sx
                let b = ocx * d.x + o.y * d.y + o.z * d.z
                let c = ocx * ocx + o.y * o.y + o.z * o.z - r2
                let disc = b * b - c
                if disc >= 0 {
                    let ts = -b - disc.squareRoot()
                    if ts > minimum && ts < bestT {
                        let nx = ocx + ts * d.x
                        let ny = o.y + ts * d.y
                        let nz = o.z + ts * d.z
                        let nLen = max(1e-7, (nx * nx + ny * ny + nz * nz).squareRoot())
                        bestT = ts
                        bestN = V3(nx / nLen, ny / nLen, nz / nLen)
                        found = true
                    }
                }
            }
            guard found else { return nil }
            let cosL = -dot(bestN, d)
            guard cosL > 1e-6 else { return nil }
            let pdf = (bestT * bestT) / (light.area * cosL)
            guard pdf.isFinite else { return nil }
            return (bestT, pdf, cosL)
        }
    }

    @inline(__always)
    private func volumePass(_ origin: V3, _ direction: V3, _ maximum: Float) -> Float {
        guard let volumes else { return 1 }
        return volumes.transmittance(origin: origin, direction: direction, tMin: 0, tMax: maximum)
    }

    private func transmittance(_ world: RayWorld, _ origin: V3, _ epsilon: Float, _ target: V3) -> V3 {
        let segment = target - origin
        let distance = length(segment)
        let margin = max(epsilon, distance * (12 * Float.ulpOfOne))
        if distance <= margin { return V3(repeating: 1) }
        let direction = segment / distance
        let reach = distance - margin
        var pass = world.shadowTransmittance(origin: origin, direction: direction, minimum: 0,
                                             maximum: reach, skipWater: true)
        if pass != .zero, let volumes {
            pass *= volumes.transmittance(origin: origin, direction: direction, tMin: 0, tMax: reach)
        }
        return pass
    }

    func direct(_ world: RayWorld, _ v: RayVertex, _ rng: inout RaySampler, last: Bool) -> V3 {
        var result = V3.zero
        if sunColor != .zero {
            // Uniform solid-angle sampling over the solar disc. Sun color is
            // integrated irradiance, so disc radiance and the PDF cancel.
            let direction = sun.world(RayFrame.spherical(1 - sunSpread * rng.next(), 2 * .pi * rng.next()))
            let factor = v.response(direction).factor
            if factor != .zero {
                let origin = v.offset(toward: direction)
                var pass = world.shadowTransmittance(origin: origin, direction: direction,
                                                     minimum: 0, maximum: .infinity, skipWater: true)
                if pass != .zero { pass *= volumePass(origin, direction, 1e20) }
                if pass != .zero { result += factor * sunColor * pass }
            }
        }
        for i in points.indices {
            if i < pointLinkBits.count {
                let bit = pointLinkBits[i]
                if bit != 0 && (v.lightMask & bit) == 0 { continue }
            }
            let point = points[i]
            let delta = point.center - v.position
            let squared = dot(delta, delta)
            let falloff = 1 - squared * point.position.w
            guard squared > 0, falloff > 0 else { continue }
            let direction = delta / squared.squareRoot()
            let cone = point.weight(towardLight: direction)
            guard cone > 0 else { continue }
            let factor = v.response(direction).factor
            guard factor != .zero else { continue }
            let casts = pointShadows?[i] ?? true
            let pass = casts ? transmittance(world, v.offset(toward: direction), v.epsilon, point.center) : V3(repeating: 1)
            guard pass != .zero else { continue }
            result += factor * point.radiance * pass * (cone * falloff * falloff / max(0.01, squared))
        }
        guard sampling else { return result }
        if !areas.isEmpty {
            for i in areas.indices {
                if i < areaLinkBits.count {
                    let bit = areaLinkBits[i]
                    if bit != 0 && (v.lightMask & bit) == 0 { continue }
                }
                result += sampleAnalyticArea(areas[i], world, v, &rng, last: last)
            }
        }
        if total > 0 { result += areaLight(world, v, &rng, last: last) }
        if let environment { result += imageLight(environment, world, v, &rng, last: last) }
        return result
    }

    func directRecording(_ world: RayWorld, _ v: RayVertex, _ rng: inout RaySampler, last: Bool) -> RayDirectRecord {
        var record = RayDirectRecord()
        if sunColor != .zero {
            let direction = sun.world(RayFrame.spherical(1 - sunSpread * rng.next(), 2 * .pi * rng.next()))
            let factor = v.response(direction).factor
            if factor != .zero {
                let origin = v.offset(toward: direction)
                var pass = world.shadowTransmittance(origin: origin, direction: direction,
                                                     minimum: 0, maximum: .infinity, skipWater: true)
                if pass != .zero { pass *= volumePass(origin, direction, 1e20) }
                record.add(factor: factor, diffuseFactor: v.diffuseResponse(direction, total: factor),
                           incident: sunColor, pass: pass)
            }
        }
        for i in points.indices {
            if i < pointLinkBits.count {
                let bit = pointLinkBits[i]
                if bit != 0 && (v.lightMask & bit) == 0 { continue }
            }
            let point = points[i]
            let delta = point.center - v.position
            let squared = dot(delta, delta)
            let falloff = 1 - squared * point.position.w
            guard squared > 0, falloff > 0 else { continue }
            let direction = delta / squared.squareRoot()
            let cone = point.weight(towardLight: direction)
            guard cone > 0 else { continue }
            let factor = v.response(direction).factor
            guard factor != .zero else { continue }
            let casts = pointShadows?[i] ?? true
            let pass = casts ? transmittance(world, v.offset(toward: direction), v.epsilon, point.center) : V3(repeating: 1)
            let incident = point.radiance * (cone * falloff * falloff / max(0.01, squared))
            record.add(factor: factor, diffuseFactor: v.diffuseResponse(direction, total: factor),
                       incident: incident, pass: pass)
        }
        guard sampling else { return record }
        if !areas.isEmpty {
            withUnsafeMutablePointer(to: &record) { ptr in
                for i in areas.indices {
                    if i < areaLinkBits.count {
                        let bit = areaLinkBits[i]
                        if bit != 0 && (v.lightMask & bit) == 0 { continue }
                    }
                    _ = sampleAnalyticArea(areas[i], world, v, &rng, last: last, record: ptr)
                }
            }
        }
        if total > 0 {
            withUnsafeMutablePointer(to: &record) { ptr in
                _ = areaLight(world, v, &rng, last: last, record: ptr)
            }
        }
        if let environment {
            withUnsafeMutablePointer(to: &record) { ptr in
                _ = imageLight(environment, world, v, &rng, last: last, record: ptr)
            }
        }
        return record
    }

    private func sampleAnalyticArea(_ light: PackedAreaLight, _ world: RayWorld, _ v: RayVertex,
                                    _ rng: inout RaySampler, last: Bool,
                                    record: UnsafeMutablePointer<RayDirectRecord>? = nil) -> V3 {
        let u1 = rng.next()
        let u2 = rng.next()
        let center = light.center
        let shape = light.shapeCode
        let direction: V3
        let distance: Float
        let pdf: Float
        let cosL: Float

        if shape == 0 || shape == 1 {
            let target: V3
            if shape == 0 {
                let lx = (2 * u1 - 1) * light.right.w
                let ly = (2 * u2 - 1) * light.up.w
                target = center + light.axisX * lx + light.axisY * ly
            } else {
                // Shirley-Chiu concentric disk mapping.
                let sx = 2 * u1 - 1
                let sy = 2 * u2 - 1
                let r = light.right.w
                let dx: Float
                let dy: Float
                if sx == 0 && sy == 0 {
                    dx = 0; dy = 0
                } else if abs(sx) > abs(sy) {
                    let rad = sx * r
                    let theta = (Float.pi * 0.25) * (sy / sx)
                    dx = rad * cosf(theta)
                    dy = rad * sinf(theta)
                } else {
                    let rad = sy * r
                    let theta = (Float.pi * 0.5) - (Float.pi * 0.25) * (sx / sy)
                    dx = rad * cosf(theta)
                    dy = rad * sinf(theta)
                }
                target = center + light.axisX * dx + light.axisY * dy
            }
            let delta = target - v.position
            let d2 = dot(delta, delta)
            guard d2 > max(v.epsilon * v.epsilon, 1e-10) else { return .zero }
            distance = d2.squareRoot()
            direction = delta / distance
            let rawCos = -dot(light.axisZ, direction)
            cosL = light.isTwoSided ? abs(rawCos) : rawCos
            guard cosL > 1e-6 else { return .zero }
            let spreadW = areaSpreadWeight(cosL, light.cosHalfSpread)
            guard spreadW > 0 else { return .zero }
            let fade = areaRangeFade(d2, light.invRangeSq)
            guard fade > 0 else { return .zero }
            pdf = d2 / (light.area * cosL)
            guard pdf > 0 && pdf.isFinite else { return .zero }
            let response = v.response(direction)
            guard response.factor != .zero else { return .zero }
            let pass = areaShadow(light, world, v, direction: direction, distance: distance)
            let mis: Float = last || response.pdf <= 0 ? 1 : weight(pdf, against: response.pdf)
            let incident = light.color * (spreadW * fade * mis / pdf)
            if let record {
                record.pointee.add(factor: response.factor, diffuseFactor: v.diffuseResponse(direction, total: response.factor),
                                   incident: incident, pass: pass)
                return .zero
            }
            guard pass != .zero else { return .zero }
            let contrib = response.factor * light.color * pass * (spreadW * fade * mis / pdf)
            return (contrib.x.isFinite && contrib.y.isFinite && contrib.z.isFinite) ? contrib : .zero
        } else if shape == 2 {
            // Exact solid-angle cone sampling.
            let r = light.right.w
            let r2 = r * r
            let toCenter = center - v.position
            let dc2 = dot(toCenter, toCenter)
            guard dc2 > r2 * 1.0001 + 1e-8 else { return .zero }
            let dc = dc2.squareRoot()
            let wc = toCenter / dc
            let sinMax2 = min(0.999999, r2 / dc2)
            let cosMax = max(0, 1 - sinMax2).squareRoot()
            let oneMinus = max(1e-12, sinMax2 / (1 + cosMax))
            let cosT = 1 - u1 * oneMinus
            let sinT2 = max(0, 1 - cosT * cosT)
            let sinT = sinT2.squareRoot()
            let phi = (2 * Float.pi) * u2
            let frame = RayFrame(wc)
            direction = normalized(frame.world(V3(sinT * cosf(phi), sinT * sinf(phi), cosT)))
            let ds = dc * cosT - max(0, r2 - dc2 * sinT2).squareRoot()
            distance = max(1e-5, ds)
            let fade = areaRangeFade(distance * distance, light.invRangeSq)
            guard fade > 0 else { return .zero }
            pdf = 1 / (2 * Float.pi * oneMinus)
            cosL = 1
            guard pdf > 0 && pdf.isFinite else { return .zero }
            let response = v.response(direction)
            guard response.factor != .zero else { return .zero }
            let pass = areaShadow(light, world, v, direction: direction, distance: distance)
            let mis: Float = last || response.pdf <= 0 ? 1 : weight(pdf, against: response.pdf)
            if let record {
                let incident = light.color * (fade * cosL * mis / pdf)
                record.pointee.add(factor: response.factor, diffuseFactor: v.diffuseResponse(direction, total: response.factor),
                                   incident: incident, pass: pass)
                return .zero
            }
            guard pass != .zero else { return .zero }
            let contrib = response.factor * light.color * pass * (fade * cosL * mis / pdf)
            return (contrib.x.isFinite && contrib.y.isFinite && contrib.z.isFinite) ? contrib : .zero
        } else {
            // Uniform surface-area sampling of capsule (cylinder body + two hemisphere caps).
            let hl = light.right.w
            let r = light.up.w
            let pCyl = hl / max(1e-6, hl + r)
            let u = light.axisX
            let axV = light.axisY
            let axW = light.axisZ
            let rel = v.position - center
            let ox = dot(rel, u)
            let oy = dot(rel, axV)
            let oz = dot(rel, axW)
            let px = max(-hl, min(hl, ox))
            let insideD2 = (ox - px) * (ox - px) + oy * oy + oz * oz
            guard insideD2 > r * r * 1.0001 + 1e-8 else { return .zero }
            let target: V3
            let nSurf: V3
            let phi = (2 * Float.pi) * u2
            let cp = cosf(phi)
            let sp = sinf(phi)
            let radial = axV * cp + axW * sp
            if u1 < pCyl {
                let v1 = u1 / max(1e-6, pCyl)
                let s = (2 * v1 - 1) * hl
                nSurf = radial
                target = center + u * s + radial * r
            } else {
                let v1 = (u1 - pCyl) / max(1e-6, 1 - pCyl)
                let cosT = 1 - 2 * v1
                let sinT = max(0, 1 - cosT * cosT).squareRoot()
                nSurf = u * cosT + radial * sinT
                let cap = center + u * (cosT >= 0 ? hl : -hl)
                target = cap + nSurf * r
            }
            let delta = target - v.position
            let d2 = dot(delta, delta)
            guard d2 > max(v.epsilon * v.epsilon, 1e-10) else { return .zero }
            distance = d2.squareRoot()
            direction = delta / distance
            cosL = -dot(nSurf, direction)
            guard cosL > 1e-6 else { return .zero }
            let fade = areaRangeFade(d2, light.invRangeSq)
            guard fade > 0 else { return .zero }
            pdf = d2 / (light.area * cosL)
            guard pdf > 0 && pdf.isFinite else { return .zero }
            let response = v.response(direction)
            guard response.factor != .zero else { return .zero }
            let pass = areaShadow(light, world, v, direction: direction, distance: distance)
            let mis: Float = last || response.pdf <= 0 ? 1 : weight(pdf, against: response.pdf)
            if let record {
                let incident = light.color * (fade * mis / pdf)
                record.pointee.add(factor: response.factor, diffuseFactor: v.diffuseResponse(direction, total: response.factor),
                                   incident: incident, pass: pass)
                return .zero
            }
            guard pass != .zero else { return .zero }
            let contrib = response.factor * light.color * pass * (fade * mis / pdf)
            return (contrib.x.isFinite && contrib.y.isFinite && contrib.z.isFinite) ? contrib : .zero
        }
    }

    private func areaShadow(_ light: PackedAreaLight, _ world: RayWorld, _ v: RayVertex,
                            direction: V3, distance: Float) -> V3 {
        guard light.castsPathShadow else { return V3(repeating: 1) }
        let origin = v.offset(toward: direction)
        let trim = min(distance * 0.1, max(2 * v.epsilon, 1e-4))
        let reach = distance - trim
        guard reach > v.epsilon else { return V3(repeating: 1) }
        var pass = world.shadowTransmittance(origin: origin, direction: direction, minimum: 0,
                                             maximum: reach, skipWater: true)
        if pass != .zero { pass *= volumePass(origin, direction, reach) }
        return pass
    }

    /// Direct lighting at a subsurface random-walk exit point using unit-albedo Lambertian exit
    /// (MIS-weighted against `nl / pi`, matching the cosine-hemisphere continuation ray).
    func directLambert(_ world: RayWorld, position: V3, face: V3, normal: V3, _ rng: inout RaySampler,
                       last: Bool, lightMask: UInt32 = .max) -> V3 {
        var matte = Material(color: V3(repeating: 1), metallic: 0, roughness: 1, specular: 0)
        matte.opacity = nil
        let surface = SoftwareSurface(matte, normal, SoftwareUV(uv: .zero, dx: .zero, dy: .zero))
        let vertex = RayVertex(position: position, face: face, view: normal, surface: surface,
                               kind: .standard, lightMask: lightMask)
        return direct(world, vertex, &rng, last: last)
    }

    private func imageLight(_ environment: RayEnvironment, _ world: RayWorld, _ v: RayVertex,
                            _ rng: inout RaySampler, last: Bool,
                            record: UnsafeMutablePointer<RayDirectRecord>? = nil) -> V3 {
        let (direction, pdf) = environment.sample(&rng)
        guard pdf > 0 else { return .zero }
        let response = v.response(direction)
        guard response.factor != .zero else { return .zero }
        let origin = v.offset(toward: direction)
        var pass = world.shadowTransmittance(origin: origin, direction: direction,
                                             minimum: 0, maximum: .infinity, skipWater: true)
        if pass != .zero { pass *= volumePass(origin, direction, 1e20) }
        let mis: Float = last ? 1 : weight(pdf, against: response.pdf)
        if let record {
            let incident = environment.lighting.radiance(direction) * (mis / pdf)
            record.pointee.add(factor: response.factor, diffuseFactor: v.diffuseResponse(direction, total: response.factor),
                               incident: incident, pass: pass)
            return .zero
        }
        guard pass != .zero else { return .zero }
        return response.factor * environment.lighting.radiance(direction) * pass * (mis / pdf)
    }

    private func areaLight(_ world: RayWorld, _ v: RayVertex, _ rng: inout RaySampler, last: Bool,
                           record: UnsafeMutablePointer<RayDirectRecord>? = nil) -> V3 {
        guard let emitters else { return .zero }
        let patch = emitters.pick(rng.next()), draw = world.draws[Int(patch.draw)]
        let mesh = draw.mesh, i = Int(patch.triangle) * 3
        let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[i + 1])]
        let c = mesh.vertices[Int(mesh.indices[i + 2])]
        let r = rng.next().squareRoot(), t = rng.next()
        var w = V3(1 - r, r * (1 - t), r * t)
        let table = emitters.tables[Int(patch.draw)]
        if table.divisions > 1 {
            let inner = RayEmitters.point(Int(patch.cell), divisions: Int(table.divisions), V2(w.y, w.z))
            w = V3(1 - inner.x - inner.y, inner.x, inner.y)
        }
        let material = draw.material
        let uv = a.uv * w.x + b.uv * w.y + c.uv * w.z
        if material.alphaCutoff > 0, let map = material.albedo {
            if map.sample(uv, lod: 0).w < material.alphaCutoff { return .zero }
        }
        let emitted = material.emitted(draw, triangle: i, at: V2(w.y, w.z))
        guard emitted != .zero else { return .zero }
        let target = draw.transform(a.position * w.x + b.position * w.y + c.position * w.z)
        let delta = target - v.position
        let squared = dot(delta, delta)
        guard squared > v.epsilon * v.epsilon else { return .zero }
        let direction = delta / squared.squareRoot()
        let response = v.response(direction)
        guard response.factor != .zero else { return .zero }
        let edge1 = draw.transform(b.position - a.position) - draw.offset
        let edge2 = draw.transform(c.position - a.position) - draw.offset
        let cosine = abs(dot(direction, cross(edge1, edge2))) / (2 * patch.area)
        guard cosine > 0 else { return .zero }
        let pass = transmittance(world, v.offset(toward: direction), v.epsilon, target)
        let density = emitters.densities[Int(table.first) + Int(patch.triangle) * table.stride + Int(patch.cell)]
        let pdf = (density / total) * squared / cosine
        let mis: Float = last ? 1 : weight(pdf, against: response.pdf)
        if let record {
            let incident = emitted * (mis / pdf)
            record.pointee.add(factor: response.factor, diffuseFactor: v.diffuseResponse(direction, total: response.factor),
                               incident: incident, pass: pass)
            return .zero
        }
        guard pass != .zero else { return .zero }
        return response.factor * emitted * pass * (mis / pdf)
    }
}
