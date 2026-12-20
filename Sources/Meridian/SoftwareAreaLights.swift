import Foundation

/// Physically plausible analytic area-light shading for the software rasterizer,
/// matching `MetalAreaLightShaders.swift` (horizon-clipped analytic diffuse form factors
/// and Karis representative-point GGX specular with height-correlated Smith masking).
struct SoftwareAreaLights: Sendable {
    private static let inset: Float = 1.29
    private let lights: [PackedAreaLight]
    private let linkBits: [UInt32]

    init?(_ scene: RenderScene, plan: LocalShadowAtlas.Plan?) {
        guard !scene.areaLights.isEmpty else { return nil }
        let eye = scene.camera.position
        let areaSlots = plan?.areaSlotByIndex ?? []
        lights = scene.areaLights.prefix(AreaLight.maximumActive).enumerated().map { i, item in
            let slot = i < areaSlots.count ? areaSlots[i] : -1
            return PackedAreaLight(item, eye: eye, shadowSlot: slot, forRaster: true)
        }
        linkBits = scene.areaLightLinkBits
    }

    private struct Gather {
        let form: Float
        let solid: Float
        let toward: V3
        let front: V3
        let weight: Float
    }

    @inline(__always)
    private static func sphereForm(_ cosine: Float, _ sine2: Float) -> Float {
        let s2 = min(0.9999, max(0, sine2))
        if cosine * cosine > s2 { return cosine > 0 ? s2 * cosine : 0 }
        let sine = max(1e-6, (1 - cosine * cosine).squareRoot())
        let x = (1 / max(1e-6, s2) - 1).squareRoot()
        let y = max(-1, min(1, -x * cosine / sine))
        let reach = sine * max(0, 1 - y * y).squareRoot()
        return max(0, ((cosine * acosf(y) - x * reach) * s2 + atanf(reach / x)) / Float.pi)
    }

    @inline(__always)
    private static func edgeVec(_ a: V3, _ b: V3) -> V3 {
        let x = max(-1, min(1, dot(a, b)))
        let y = abs(x)
        let fit = (0.8543985 + (0.4965155 + 0.0145206 * y) * y) / (3.4175940 + (4.1616724 + y) * y)
        let scale: Float = x > 0 ? fit : 0.5 / max(1e-7, 1 - x * x).squareRoot() - fit
        return cross(a, b) * scale
    }

    private static func quadForm(_ c: V3, u: V3, w: V3, hx: Float, hy: Float, n: V3) -> (form: Float, solid: Float, toward: V3)? {
        let x = u * hx
        let y = w * hy
        let q0 = c - x - y
        let q1 = c + x - y
        let q2 = c + x + y
        let q3 = c - x + y
        let h0 = dot(n, q0), h1 = dot(n, q1), h2 = dot(n, q2), h3 = dot(n, q3)
        guard max(max(h0, h1), max(h2, h3)) > 0 else { return nil }
        let p0 = normalized(q0), p1 = normalized(q1), p2 = normalized(q2), p3 = normalized(q3)
        var total = edgeVec(p0, p1) + edgeVec(p1, p2) + edgeVec(p2, p3) + edgeVec(p3, p0)
        let turned = dot(total, c) < 0
        if turned { total = -total }
        let size = length(total)
        guard size > 1e-9 else { return nil }
        let toward = total / size
        let form: Float
        if min(min(h0, h1), min(h2, h3)) > 0 {
            form = dot(n, total)
        } else {
            let qs = (q0, q1, q2, q3)
            let hs = (h0, h1, h2, h3)
            var sum: Float = 0
            var leave = V3.zero
            var enter = V3.zero
            var left = false
            var entered = false
            @inline(__always) func step(_ qa: V3, _ qb: V3, _ ha: Float, _ hb: Float) {
                guard ha > 0 || hb > 0 else { return }
                var from = qa
                var to = qb
                let cut = qa + (qb - qa) * (ha / (ha - hb))
                if ha <= 0 {
                    if ha < 0 { from = cut }
                    enter = from
                    entered = true
                }
                if hb <= 0 {
                    if hb < 0 { to = cut }
                    leave = to
                    left = true
                }
                sum += dot(n, edgeVec(normalized(from), normalized(to)))
            }
            step(qs.0, qs.1, hs.0, hs.1)
            step(qs.1, qs.2, hs.1, hs.2)
            step(qs.2, qs.3, hs.2, hs.3)
            step(qs.3, qs.0, hs.3, hs.0)
            if left && entered { sum += dot(n, edgeVec(normalized(leave), normalized(enter))) }
            form = turned ? -sum : sum
        }
        guard form > 0 else { return nil }
        return (form, Float.pi * size, toward)
    }

    private static func gather(_ light: PackedAreaLight, c: V3, n: V3) -> Gather? {
        let d2 = dot(c, c)
        let fade = areaRangeFade(d2, light.invRangeSq)
        guard fade > 0 && d2 > 1e-12 else { return nil }
        let shape = light.shapeCode
        if shape == 0 {
            var front = light.axisZ
            let side = -dot(c, front)
            if !light.isTwoSided {
                guard side > 1e-6 else { return nil }
            } else {
                guard abs(side) > 1e-6 else { return nil }
                if side < 0 { front = -front }
            }
            guard let q = quadForm(c, u: light.axisX, w: light.axisY, hx: light.right.w, hy: light.up.w, n: n) else { return nil }
            let cosL = max(0, -dot(front, q.toward))
            let spreadW = areaSpreadWeight(cosL, light.cosHalfSpread)
            guard spreadW > 0 else { return nil }
            return Gather(form: q.form, solid: q.solid, toward: q.toward, front: front, weight: fade * spreadW)
        } else if shape == 1 {
            var front = light.axisZ
            let side = -dot(c, front)
            if !light.isTwoSided {
                guard side > 1e-6 else { return nil }
            } else {
                guard abs(side) > 1e-6 else { return nil }
                if side < 0 { front = -front }
            }
            let d = d2.squareRoot()
            let toward = c / d
            let cosL = max(0, -dot(front, toward))
            let spreadW = areaSpreadWeight(cosL, light.cosHalfSpread)
            guard spreadW > 0 else { return nil }
            let r = light.right.w
            let r2 = r * r
            let sin2 = r2 / (d2 + r2)
            let form = sphereForm(dot(n, toward), sin2) * cosL
            guard form > 0 else { return nil }
            let solid = Float.pi * sin2 * cosL
            return Gather(form: form, solid: solid, toward: toward, front: front, weight: fade * spreadW)
        } else if shape == 2 {
            let r = light.right.w
            let d = d2.squareRoot()
            guard d > r else { return nil }
            let toward = c / d
            let sin2 = (r * r) / d2
            let form = sphereForm(dot(n, toward), sin2)
            guard form > 0 else { return nil }
            return Gather(form: form, solid: Float.pi * min(1, sin2), toward: toward, front: -toward, weight: fade)
        } else {
            // Tube (capsule): billboard cylinder strip plus weighted hemispherical caps.
            let u = light.axisX
            let hl = light.right.w
            let r = light.up.w
            let r2 = r * r
            let proj = dot(-c, u)
            let px = max(-hl, min(hl, proj))
            let closest = c + u * px
            guard dot(closest, closest) > r2 else { return nil }
            let away = -c - u * proj
            let reach = length(away)
            var form: Float = 0
            var solid: Float = 0
            var toward = normalized(closest)
            if reach > 1e-4 {
                let w = cross(away / reach, u)
                let endFade = softwareSmooth(0, r, reach)
                if let q = quadForm(c, u: u, w: w, hx: hl, hy: r, n: n) {
                    form += q.form * endFade
                    solid += q.solid * endFade
                    toward = q.toward
                }
            }
            let c0 = c - u * hl
            let c1 = c + u * hl
            let d02 = max(r2 * 1.0001, dot(c0, c0))
            let d12 = max(r2 * 1.0001, dot(c1, c1))
            let dir0 = c0 / d02.squareRoot()
            let dir1 = c1 / d12.squareRoot()
            let s0 = sphereForm(dot(n, dir0), r2 / d02)
            let s1 = sphereForm(dot(n, dir1), r2 / d12)
            let cosA = dot(-c / d2.squareRoot(), u)
            let w0 = 0.5 * (1 - cosA)
            let w1 = 0.5 * (1 + cosA)
            form += w0 * s0 + w1 * s1
            solid += Float.pi * (w0 * min(1, r2 / d02) + w1 * min(1, r2 / d12))
            guard form > 0 else { return nil }
            return Gather(form: form, solid: solid, toward: toward, front: -toward, weight: fade)
        }
    }

    private static func mirrorDir(_ light: PackedAreaLight, c: V3, front: V3, r: V3, alpha: Float) -> V3 {
        let shape = light.shapeCode
        if shape == 0 {
            let u = light.axisX
            let w = light.axisY
            let hx = light.right.w
            let hy = light.up.w
            let slope = dot(r, front)
            let reach = slope < -1e-5 ? dot(c, front) / slope : max(0, dot(c, r))
            let hit = r * reach - c
            let ax = dot(hit, u)
            let ay = dot(hit, w)
            let near = c + u * max(-hx, min(hx, ax)) + w * max(-hy, min(hy, ay))
            let pad = inset * alpha * length(near)
            let heldX = max(0, hx - pad)
            let heldY = max(0, hy - pad)
            return normalized(c + u * max(-heldX, min(heldX, ax)) + w * max(-heldY, min(heldY, ay)))
        } else if shape == 1 {
            let u = light.axisX
            let w = light.axisY
            let rad = light.right.w
            let slope = dot(r, front)
            let reach = slope < -1e-5 ? dot(c, front) / slope : max(0, dot(c, r))
            let hit = r * reach - c
            let ax = dot(hit, u)
            let ay = dot(hit, w)
            let len = (ax * ax + ay * ay).squareRoot()
            let clampNear = len > rad ? rad / len : 1
            let near = c + u * (ax * clampNear) + w * (ay * clampNear)
            let held = max(0, rad - inset * alpha * length(near))
            let clampHeld = len > held ? held / max(1e-6, len) : 1
            return normalized(c + u * (ax * clampHeld) + w * (ay * clampHeld))
        } else if shape == 2 {
            let rad = light.right.w
            let d = length(c)
            let off = r * max(0, dot(c, r)) - c
            let held = max(0, rad - inset * alpha * d)
            return normalized(c + off * min(1, held / max(1e-6, length(off))))
        } else {
            let u = light.axisX
            let hl = light.right.w
            let rad = light.up.w
            let l0 = c - u * hl
            let ld = u * (2 * hl)
            let rl0 = dot(r, l0)
            let rld = dot(r, ld)
            let l0ld = dot(l0, ld)
            let ld2 = max(1e-8, dot(ld, ld))
            let t = saturate((rl0 * rld - l0ld) / max(1e-8, ld2 - rld * rld))
            let closest = l0 + ld * t
            let off = r * max(0, dot(closest, r)) - closest
            let held = max(0, rad - inset * alpha * length(closest))
            return normalized(closest + off * min(1, held / max(1e-6, length(off))))
        }
    }

    func shadeStandard(at p: V3, normal n: V3, geometric: V3, view v: V3, diffuse: V3, f0: V3,
                       roughness: Float, shadows: SoftwareLocalShadowAtlas?,
                       point: ((V3) -> V3)? = nil, lightMask: UInt32 = .max) -> V3 {
        let nv = max(0.001, dot(n, v))
        let refl = n * (2 * dot(n, v)) - v
        let alpha = roughness * roughness
        let a2 = max(1e-5, alpha * alpha)
        let one = V3(repeating: 1)
        var sum = V3.zero
        for (i, light) in lights.enumerated() {
            if i < linkBits.count {
                let bit = linkBits[i]
                if bit != 0 && (lightMask & bit) == 0 { continue }
            }
            let c = light.center - p
            guard let g = Self.gather(light, c: c, n: n) else { continue }
            var reach = g.weight
            if let shadows, light.shadowSlot >= 0 {
                reach *= shadows.visibility(slotIndex: light.shadowSlot, at: p, normal: geometric)
            }
            guard reach > 0 else { continue }
            let glow = light.color * reach
            if let point {
                sum += point(g.toward) * glow * (Float.pi * g.form / max(0.05, dot(n, g.toward)))
                continue
            }
            let mean = normalized(v + g.toward)
            let edge = 1 - saturate(dot(v, mean))
            let e2 = edge * edge
            sum += (one - f0) * (1 - e2 * e2 * edge) * diffuse * glow * g.form
            let mirror = Self.mirrorDir(light, c: c, front: g.front, r: refl, alpha: alpha)
            let nl = dot(n, mirror)
            guard nl > 0 else { continue }
            let h = normalized(v + mirror)
            let nh = saturate(dot(n, h))
            let d = 1 + (a2 - 1) * nh * nh
            let ggx = a2 / (Float.pi * d * d)
            let mask = 0.5 / (nl * sqrtf(a2 + (1 - a2) * nv * nv) + nv * sqrtf(a2 + (1 - a2) * nl * nl))
            let grazing = 1 - saturate(dot(v, h))
            let g2 = grazing * grazing
            let fresnel = f0 == .zero ? .zero : f0 + (one - f0) * (g2 * g2 * grazing)
            let widened = a2 * nv / (a2 * nv + g.solid / (4 * Float.pi))
            sum += fresnel * glow * (ggx * mask * widened * nl * g.solid)
        }
        return sum
    }

    func shadePrincipled(at p: V3, normal n: V3, geometric: V3, view v: V3, nv: Float,
                         diffuseKD: V3, f0Base: V3, f90Base: V3, alphaB: Float, aB2: Float, visB: Float,
                         tr: Float, eta: Float, coat: Float, alphaC: Float, aC2: Float, visC: Float,
                         sheenColor: V3, alphaS: Float, belowCoat: Float, sheenAtten: Float,
                         shadows: SoftwareLocalShadowAtlas?, lightMask: UInt32 = .max) -> V3 {
        let refl = n * (2 * dot(n, v)) - v
        let hasSheen = sheenColor.max() > 0
        var sum = V3.zero
        for (i, light) in lights.enumerated() {
            if i < linkBits.count {
                let bit = linkBits[i]
                if bit != 0 && (lightMask & bit) == 0 { continue }
            }
            let c = light.center - p
            guard let g = Self.gather(light, c: c, n: n) else { continue }
            var reach = g.weight
            if let shadows, light.shadowSlot >= 0 {
                reach *= shadows.visibility(slotIndex: light.shadowSlot, at: p, normal: geometric)
            }
            guard reach > 0 else { continue }
            let glow = light.color * reach
            var baseOut = diffuseKD * g.form
            let mBase = Self.mirrorDir(light, c: c, front: g.front, r: refl, alpha: alphaB)
            let nlB = dot(n, mBase)
            if nlB > 0 {
                let h = normalized(v + mBase)
                let nh = saturate(dot(n, h))
                let vh = saturate(dot(v, h))
                let sPDF = PrincipledMath.ggxVndfPDF(nh: nh, a2: aB2, visibleScale: visB)
                let g1B = PrincipledMath.ggxG1(nl: nlB, a2: aB2)
                let widenedB = aB2 * nv / (aB2 * nv + g.solid / (4 * Float.pi))
                let fB = PrincipledMath.fresnelSchlick(vh, f0: f0Base, f90: f90Base)
                baseOut += fB * (sPDF * g1B * widenedB * g.solid)
                if tr > 0 {
                    let fg = PrincipledMath.fresnelDielectric(vh, eta: eta)
                    baseOut += V3(repeating: tr * fg * sPDF * g1B * widenedB * g.solid)
                }
            }
            var coatOut = V3.zero
            if coat > 0 {
                let mCoat = Self.mirrorDir(light, c: c, front: g.front, r: refl, alpha: alphaC)
                let nlC = dot(n, mCoat)
                if nlC > 0 {
                    let h = normalized(v + mCoat)
                    let nh = saturate(dot(n, h))
                    let vh = saturate(dot(v, h))
                    let cPDF = PrincipledMath.ggxVndfPDF(nh: nh, a2: aC2, visibleScale: visC)
                    let g1C = PrincipledMath.ggxG1(nl: nlC, a2: aC2)
                    let widenedC = aC2 * nv / (aC2 * nv + g.solid / (4 * Float.pi))
                    let fc = PrincipledMath.fresnelSchlick(vh, f0: 0.04)
                    coatOut = V3(repeating: coat * fc * cPDF * g1C * widenedC * g.solid)
                }
            }
            var sheenOut = V3.zero
            if hasSheen {
                let nlS = dot(n, g.toward)
                if nlS > 0 {
                    let h = normalized(v + g.toward)
                    let nh = saturate(dot(n, h))
                    let sh = PrincipledMath.charlieResponse(nv: nv, nl: nlS, nh: nh, alpha: alphaS)
                    sheenOut = sheenColor * (sh * g.solid)
                }
            }
            sum += (baseOut * belowCoat + coatOut * sheenAtten + sheenOut) * glow
        }
        return sum
    }
}
