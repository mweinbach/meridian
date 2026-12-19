import Foundation

/// Unpacked principled PBR layer parameters shared by the CPU path tracer and
/// software rasterizer. Constructed only when `Material.principledFlags != 0`.
struct PrincipledParams: Sendable {
    static let bitSpecular: UInt32 = 1
    static let bitClearcoat: UInt32 = 2
    static let bitSheen: UInt32 = 4
    static let bitTransmission: UInt32 = 8
    static let bitSubsurface: UInt32 = 16
    static let bitOpacity: UInt32 = 32
    static let bitThinWalled: UInt32 = 64

    let flags: UInt32
    let specular, ior, clearcoat, clearcoatRoughness: Float
    let specularTint: V3
    let sheen, sheenRoughness: Float
    let sheenTint: V3
    let transmission, attenuationDistance: Float
    let attenuationColor: V3
    let subsurface, subsurfaceScale: Float
    let subsurfaceRadius: V3
    let opacity: Float
    let thinWalled: Bool
    /// Roughness before the legacy 0.05 floor so smooth glass and coat stay sharp.
    var rawRoughness: Float

    var hasShadingLayers: Bool { (flags & 31) != 0 }

    init?(_ material: Material, ormRoughness: Float) {
        let flags = material.principledFlags
        guard flags != 0 else { return nil }
        self.flags = flags
        specular = material.specular ?? 1
        ior = material.ior ?? 1.5
        clearcoat = material.clearcoat ?? 0
        clearcoatRoughness = material.clearcoatRoughness ?? 0.03
        specularTint = material.specularTint ?? V3(repeating: 1)
        sheen = material.sheen ?? 0
        sheenRoughness = material.sheenRoughness ?? 0.5
        sheenTint = material.sheenTint ?? V3(repeating: 1)
        let allowVolume = material.kind != .glass && material.kind != .water && material.kind != .liquid
        transmission = allowVolume ? (material.transmission ?? 0) : 0
        attenuationDistance = material.attenuationDistance ?? 0
        attenuationColor = material.attenuationColor ?? V3(repeating: 1)
        subsurface = allowVolume ? (material.subsurface ?? 0) : 0
        subsurfaceScale = material.subsurfaceScale ?? 0.02
        subsurfaceRadius = material.subsurfaceRadius ?? VisualMaterial.defaultSubsurfaceRadius
        opacity = material.opacity ?? 1
        thinWalled = material.thinWalled == true
        rawRoughness = saturate(material.roughness * ormRoughness)
    }

    /// Beer-Lambert extinction coefficient in m^-1, or zero when thin-walled or unbounded.
    var extinction: V3 {
        guard !thinWalled, attenuationDistance > 0 else { return .zero }
        let c = V3(max(1e-4, attenuationColor.x), max(1e-4, attenuationColor.y), max(1e-4, attenuationColor.z))
        let inv = -1 / attenuationDistance
        return V3(logf(c.x) * inv, logf(c.y) * inv, logf(c.z) * inv)
    }
}

/// Shared scalar and BSDF math mirrored in `MetalShaders.swift`.
enum PrincipledMath {
    @inline(__always)
    static func fifth(_ x: Float) -> Float {
        let x2 = x * x
        return x2 * x2 * x
    }

    @inline(__always)
    static func fresnelSchlick(_ cosTheta: Float, f0: Float, f90: Float = 1) -> Float {
        f0 + (f90 - f0) * fifth(1 - saturate(cosTheta))
    }

    @inline(__always)
    static func fresnelSchlick(_ cosTheta: Float, f0: V3, f90: V3) -> V3 {
        f0 + (f90 - f0) * fifth(1 - saturate(cosTheta))
    }

    /// Exact unpolarized dielectric Fresnel reflectance for `eta = etaI / etaT`.
    @inline(__always)
    static func fresnelDielectric(_ cosI: Float, eta: Float) -> Float {
        let c = saturate(cosI)
        let sin2T = eta * eta * max(0, 1 - c * c)
        if sin2T >= 1 { return 1 }
        let cosT = sqrtf(1 - sin2T)
        let rs = (eta * c - cosT) / max(1e-6, eta * c + cosT)
        let rp = (c - eta * cosT) / max(1e-6, c + eta * cosT)
        return 0.5 * (rs * rs + rp * rp)
    }

    @inline(__always)
    static func dielectricF0(ior: Float, specular: Float, tint: V3) -> (f0: V3, f90: V3) {
        let r = (ior - 1) / (ior + 1)
        let base = r * r * specular
        let f0 = V3(min(1, base * tint.x), min(1, base * tint.y), min(1, base * tint.z))
        let f90 = V3(repeating: min(1, specular))
        return (f0, f90)
    }

    @inline(__always)
    static func ggxVisibleScale(nv: Float, a2: Float) -> Float {
        0.5 / (nv + sqrtf(a2 + (1 - a2) * nv * nv))
    }

    @inline(__always)
    static func ggxVndfPDF(nh: Float, a2: Float, visibleScale: Float) -> Float {
        let d = (1 - nh * nh) + a2 * nh * nh
        return a2 * visibleScale / (Float.pi * d * d)
    }

    @inline(__always)
    static func ggxG1(nl: Float, a2: Float) -> Float {
        2 * nl / (nl + sqrtf(a2 + (1 - a2) * nl * nl))
    }

    static func sampleGGXVNDF(_ frame: RayFrame, view: V3, alpha: Float, u1: Float, u2: Float) -> V3 {
        let vx = alpha * dot(view, frame.x)
        let vy = alpha * dot(view, frame.y)
        let vz = max(1e-5, dot(view, frame.z))
        let v = normalized(V3(vx, vy, vz))
        let angle = (2 * Float.pi) * u2
        let cap = RayFrame.spherical(1 - u1 * (1 + v.z), angle)
        let m = cap + v
        let unstretched = V3(alpha * m.x, alpha * m.y, max(0, m.z))
        return frame.world(normalized(unstretched))
    }

    // Estevez & Kulla 2017 Charlie sheen NDF and softened masking-shadowing.
    @inline(__always)
    static func sheenAlpha(_ roughness: Float) -> Float {
        max(0.07, roughness * roughness)
    }

    @inline(__always)
    private static func charlieL(_ x: Float, _ alpha: Float) -> Float {
        let s = 1 - saturate(alpha)
        let r = 1 - s * s
        let a = 25.3245 + (21.5473 - 25.3245) * r
        let b = 3.32435 + (3.82987 - 3.32435) * r
        let c = 0.16801 + (0.19823 - 0.16801) * r
        let d = -1.27393 + (-1.97760 + 1.27393) * r
        let e = -4.85967 + (-4.32054 + 4.85967) * r
        return a / (1 + b * powf(max(1e-5, x), c)) + d * x + e
    }

    @inline(__always)
    private static func charlieLambda(_ cosTheta: Float, _ alpha: Float) -> Float {
        let c = saturate(cosTheta)
        if c < 0.5 { return expf(charlieL(c, alpha)) }
        return expf(2 * charlieL(0.5, alpha) - charlieL(1 - c, alpha))
    }

    /// Returns `D_charlie * V_charlie * nl` for `alpha >= 0.07`.
    static func charlieResponse(nv rawNV: Float, nl rawNL: Float, nh: Float, alpha: Float) -> Float {
        let nv = max(0.002, rawNV), nl = max(0.002, rawNL)
        let invR = 1 / alpha
        let sin2H = max(1 - nh * nh, 0.0078125)
        let dist = (2 + invR) * powf(sin2H, 0.5 * invR) / (2 * Float.pi)
        let lv = charlieLambda(nv, alpha)
        let g = 1 - nl
        let g2 = g * g, g4 = g2 * g2
        let ll = powf(charlieLambda(nl, alpha), 1 + 2 * g4 * g4)
        return dist / max(1e-5, (1 + lv + ll) * 4 * nv)
    }

    // Conservative 6x6 directional albedo table for `charlieResponse` over
    // alpha in [0.07, 0.15, 0.30, 0.50, 0.75, 1.00] and u = sqrt(nv) in [0, 0.2, 0.4, 0.6, 0.8, 1.0].
    private static let sheenAlphas: [Float] = [0.07, 0.15, 0.30, 0.50, 0.75, 1.00]
    private static let sheenTable: [Float] = [
        0.8349, 0.6239, 0.3197, 0.1237, 0.0347, 0.0151,
        0.7319, 0.6113, 0.3798, 0.1992, 0.0790, 0.0201,
        0.7295, 0.6520, 0.4525, 0.2830, 0.1468, 0.0485,
        0.7942, 0.7296, 0.5305, 0.3587, 0.2121, 0.0944,
        0.8627, 0.7987, 0.5924, 0.4161, 0.2641, 0.1404,
        0.8651, 0.8044, 0.6044, 0.4349, 0.2883, 0.1695
    ]

    static func sheenAlbedo(nv: Float, alpha: Float) -> Float {
        let u = sqrtf(saturate(nv)) * 5
        let c0 = min(4, Int(u))
        let fu = u - Float(c0)
        var r0 = 0
        while r0 < 4 && alpha > sheenAlphas[r0 + 1] { r0 += 1 }
        let lo = sheenAlphas[r0], hi = sheenAlphas[r0 + 1]
        let fv = saturate((alpha - lo) / (hi - lo))
        let i0 = r0 * 6 + c0, i1 = i0 + 6
        let top = sheenTable[i0] + (sheenTable[i0 + 1] - sheenTable[i0]) * fu
        let bot = sheenTable[i1] + (sheenTable[i1 + 1] - sheenTable[i1]) * fu
        return min(1, top + (bot - top) * fv)
    }

    /// Chiang et al. 2016 isotropic single-scattering albedo mapping from surface reflectance.
    static func subsurfaceSingleScatterAlbedo(_ color: V3) -> V3 {
        func ch(_ x: Float) -> Float {
            let a = min(0.999, max(0, x))
            let a2 = a * a
            let p = -5.09406 * a + 2.61188 * a2 - 4.31805 * a2 * a
            return 1 - expf(p)
        }
        return V3(ch(color.x), ch(color.y), ch(color.z))
    }

    @inline(__always)
    static func exp3(_ v: V3) -> V3 { V3(expf(v.x), expf(v.y), expf(v.z)) }

    @inline(__always)
    static func shadowPass(material: Material, cosTheta: Float, scale: V3) -> V3 {
        let op = material.opacity ?? 1
        let pass = max(0, 1 - op)
        let tr = (material.kind == .glass || material.kind == .water || material.kind == .liquid)
            ? Float(0) : (material.transmission ?? 0) * (1 - material.metallic)
        guard tr > 0 else { return V3(repeating: pass) }
        let ior = material.ior ?? 1.5
        let f = fresnelDielectric(abs(cosTheta), eta: 1 / ior)
        let thin = material.thinWalled == true
        let c = V3(saturate(material.color.x), saturate(material.color.y), saturate(material.color.z))
        var tint = thin ? c : V3(sqrtf(c.x), sqrtf(c.y), sqrtf(c.z))
        if !thin, let dist = material.attenuationDistance, dist > 0 {
            let ac = material.attenuationColor ?? V3(repeating: 1)
            let clamped = V3(max(1e-4, ac.x), max(1e-4, ac.y), max(1e-4, ac.z))
            let sigma = V3(-logf(clamped.x) / dist, -logf(clamped.y) / dist, -logf(clamped.z) / dist)
            let halfChord = min(4, max(0.05, 0.5 * (abs(scale.x) + abs(scale.y) + abs(scale.z)) / 3))
            tint *= exp3(sigma * -halfChord)
        }
        return V3(repeating: pass) + tint * (op * tr * (1 - f))
    }
}

struct PrincipledSample {
    enum Kind { case none, reflect, transmit, subsurface }
    let kind: Kind
    let direction: V3
    let weight: V3
    let pdf: Float
    let blurry: Bool
    let entersMedium: Bool
    let exitsMedium: Bool
    let alpha: Float

    static let empty = PrincipledSample(kind: .none, direction: .zero, weight: .zero, pdf: 0,
                                        blurry: false, entersMedium: false, exitsMedium: false, alpha: 0)
}

/// Energy-conserving layered BSDF for the CPU path tracer.
struct PrincipledBSDF {
    let frame: RayFrame
    let view, face, base: V3
    let frontFace, thinWalled, interiorExit: Bool
    let ior, eta: Float
    let alphaB, aB2, visB: Float
    let alphaC, aC2, visC, coatWeight: Float
    let alphaS: Float
    let sheenColor: V3
    let specF0, specF90, diffWeight, sssWeight: V3
    let glassWeight: Float
    let pSheen, pCoat, pSpec, pGlass, pDiff, pSSS: Float
    let params: PrincipledParams

    init(_ surface: SoftwareSurface, params p: PrincipledParams, view: V3, face: V3, frontFace: Bool) {
        self.params = p
        frame = RayFrame(surface.normal)
        self.view = view
        self.face = face
        self.frontFace = frontFace
        thinWalled = p.thinWalled
        base = V3(saturate(surface.base.x), saturate(surface.base.y), saturate(surface.base.z))
        ior = p.ior
        let baseR = max(0.005, p.rawRoughness)
        alphaB = max(0.002, baseR * baseR)
        aB2 = alphaB * alphaB
        let nv = max(1e-4, dot(frame.z, view))
        visB = PrincipledMath.ggxVisibleScale(nv: nv, a2: aB2)

        if !frontFace && !thinWalled && p.transmission > 0 {
            interiorExit = true
            eta = ior
            alphaC = 1; aC2 = 1; visC = 0; coatWeight = 0
            alphaS = 0.25; sheenColor = .zero
            specF0 = .zero; specF90 = .zero; diffWeight = .zero; sssWeight = .zero
            glassWeight = 1
            pSheen = 0; pCoat = 0; pSpec = 0; pGlass = 1; pDiff = 0; pSSS = 0
            return
        }
        interiorExit = false
        eta = 1 / ior

        alphaS = PrincipledMath.sheenAlpha(p.sheenRoughness)
        sheenColor = p.sheenTint * p.sheen
        let eSheen: Float = p.sheen > 0 ? PrincipledMath.sheenAlbedo(nv: nv, alpha: alphaS) : 0
        let sheenAtten = max(0, 1 - sheenColor.max() * eSheen)

        let coatR = max(0.005, p.clearcoatRoughness)
        alphaC = max(0.002, coatR * coatR)
        aC2 = alphaC * alphaC
        visC = PrincipledMath.ggxVisibleScale(nv: nv, a2: aC2)
        coatWeight = sheenAtten * p.clearcoat
        let coatFnv: Float = p.clearcoat > 0 ? PrincipledMath.fresnelSchlick(nv, f0: 0.04) : 0
        let coatAtten = max(0, 1 - p.clearcoat * coatFnv)

        let belowCoat = sheenAtten * coatAtten
        let m = surface.metallic
        let metalW = belowCoat * m
        let dielW = belowCoat * (1 - m)
        glassWeight = dielW * p.transmission
        let opaqueW = dielW * (1 - p.transmission)
        let (f0D, f90D) = PrincipledMath.dielectricF0(ior: ior, specular: p.specular, tint: p.specularTint)
        let one = V3(repeating: 1)
        specF0 = base * metalW + f0D * opaqueW
        specF90 = one * metalW + f90D * opaqueW
        let fDielNV = PrincipledMath.fresnelSchlick(nv, f0: f0D, f90: f90D)
        let underSpec = (one - fDielNV) * opaqueW
        sssWeight = underSpec * p.subsurface
        diffWeight = underSpec * (1 - p.subsurface) * base

        let eSh: Float = p.sheen > 0 ? max(0.01, sheenColor.max() * eSheen) : 0
        let eCo: Float = p.clearcoat > 0 ? max(0.01, coatWeight * coatFnv) : 0
        let eSp = PrincipledMath.fresnelSchlick(nv, f0: specF0, f90: specF90).max()
        let eGl = glassWeight
        let eDi = diffWeight.max()
        let eSS = (sssWeight * base).max()
        let total = eSh + eCo + eSp + eGl + eDi + eSS
        if total > 1e-6 {
            let inv = 1 / total
            pSheen = eSh * inv; pCoat = eCo * inv; pSpec = eSp * inv
            pGlass = eGl * inv; pDiff = eDi * inv; pSSS = eSS * inv
        } else {
            pSheen = 0; pCoat = 0; pSpec = 0; pGlass = 0; pDiff = 0; pSSS = 0
        }
    }

    /// Evaluate reflective BSDF (including `cos(nl)`) and matching mixture PDF.
    func evaluate(_ light: V3) -> (factor: V3, pdf: Float) {
        if interiorExit { return (.zero, 0) }
        let nl = dot(frame.z, light)
        if nl <= 0 {
            if (thinWalled || params.subsurfaceScale <= 0) && pSSS > 0 && dot(face, light) < 0 {
                return (sssWeight * base * (-0.5 * nl / Float.pi), 0)
            }
            return (.zero, 0)
        }
        guard dot(face, light) > 0 else { return (.zero, 0) }
        let nv = max(1e-4, dot(frame.z, view))
        let sumVL = view + light
        let sumLen2 = dot(sumVL, sumVL)
        guard sumLen2 > 1e-12 else { return (.zero, 0) }
        let h = sumVL * (1 / sqrtf(sumLen2))
        let nh = saturate(dot(frame.z, h))
        let vh = saturate(dot(view, h))

        var factor = V3.zero
        var pdf: Float = 0

        if pDiff > 0 || ((thinWalled || params.subsurfaceScale <= 0) && pSSS > 0) {
            let dPDF = nl / Float.pi
            factor += diffWeight * dPDF
            pdf += pDiff * dPDF
            if (thinWalled || params.subsurfaceScale <= 0) && pSSS > 0 {
                factor += sssWeight * base * (0.5 * dPDF)
                pdf += pSSS * 0.5 * dPDF
            }
        }
        if pSpec > 0 || pGlass > 0 {
            let sPDF = PrincipledMath.ggxVndfPDF(nh: nh, a2: aB2, visibleScale: visB)
            let g1 = PrincipledMath.ggxG1(nl: nl, a2: aB2)
            if pSpec > 0 {
                let f = PrincipledMath.fresnelSchlick(vh, f0: specF0, f90: specF90)
                factor += f * (sPDF * g1)
                pdf += pSpec * sPDF
            }
            if pGlass > 0 {
                let fg = PrincipledMath.fresnelDielectric(vh, eta: eta)
                factor += V3(repeating: glassWeight * fg * sPDF * g1)
                pdf += pGlass * fg * sPDF
            }
        }
        if pCoat > 0 {
            let cPDF = PrincipledMath.ggxVndfPDF(nh: nh, a2: aC2, visibleScale: visC)
            let g1 = PrincipledMath.ggxG1(nl: nl, a2: aC2)
            let fc = PrincipledMath.fresnelSchlick(vh, f0: 0.04)
            factor += V3(repeating: coatWeight * fc * cPDF * g1)
            pdf += pCoat * cPDF
        }
        if pSheen > 0 {
            let sh = PrincipledMath.charlieResponse(nv: nv, nl: nl, nh: nh, alpha: alphaS)
            factor += sheenColor * sh
            pdf += pSheen * (1 / (2 * Float.pi))
        }
        return (factor, pdf)
    }

    func sample(_ rng: inout RaySampler) -> PrincipledSample {
        let choice = rng.next()
        let u1 = rng.next(), u2 = rng.next()

        if interiorExit {
            let h = PrincipledMath.sampleGGXVNDF(frame, view: view, alpha: alphaB, u1: u1, u2: u2)
            let vh = saturate(dot(view, h))
            let fg = PrincipledMath.fresnelDielectric(vh, eta: eta)
            if rng.next() < fg {
                let l = h * (2 * dot(h, view)) - view
                let nl = dot(frame.z, l)
                guard nl > 1e-5, dot(face, l) > 0 else { return .empty }
                let g1 = PrincipledMath.ggxG1(nl: nl, a2: aB2)
                return PrincipledSample(kind: .reflect, direction: normalized(l), weight: V3(repeating: g1),
                                        pdf: 0, blurry: alphaB > 0.04, entersMedium: false, exitsMedium: false, alpha: alphaB)
            }
            let sin2T = eta * eta * max(0, 1 - vh * vh)
            let cosT = sqrtf(max(0, 1 - sin2T))
            let l = h * (eta * vh - cosT) - view * eta
            let absNL = -dot(frame.z, l)
            guard absNL > 1e-5, dot(face, l) < 0 else { return .empty }
            let g1 = PrincipledMath.ggxG1(nl: absNL, a2: aB2)
            return PrincipledSample(kind: .transmit, direction: normalized(l), weight: V3(repeating: g1),
                                    pdf: 0, blurry: alphaB > 0.04, entersMedium: false, exitsMedium: true, alpha: alphaB)
        }

        var cursor: Float = pSheen
        func reflectSample(_ dir: V3, blurry: Bool, alpha: Float) -> PrincipledSample {
            let l = normalized(dir)
            guard dot(l, face) > 0, dot(l, frame.z) > 0 else { return .empty }
            let (factor, pdf) = evaluate(l)
            guard pdf > 1e-12, pdf.isFinite else { return .empty }
            let w = factor / pdf
            guard w.x.isFinite && w.y.isFinite && w.z.isFinite else { return .empty }
            return PrincipledSample(kind: .reflect, direction: l, weight: w, pdf: pdf,
                                    blurry: blurry, entersMedium: false, exitsMedium: false, alpha: alpha)
        }

        if choice < cursor {
            let l = frame.world(RayFrame.spherical(u1, (2 * Float.pi) * u2))
            return reflectSample(l, blurry: true, alpha: alphaS)
        }
        cursor += pCoat
        if choice < cursor {
            let h = PrincipledMath.sampleGGXVNDF(frame, view: view, alpha: alphaC, u1: u1, u2: u2)
            return reflectSample(h * (2 * dot(h, view)) - view, blurry: alphaC > 0.04, alpha: alphaC)
        }
        cursor += pSpec
        if choice < cursor {
            let h = PrincipledMath.sampleGGXVNDF(frame, view: view, alpha: alphaB, u1: u1, u2: u2)
            return reflectSample(h * (2 * dot(h, view)) - view, blurry: alphaB > 0.04, alpha: alphaB)
        }
        cursor += pGlass
        if choice < cursor {
            let h = PrincipledMath.sampleGGXVNDF(frame, view: view, alpha: alphaB, u1: u1, u2: u2)
            let vh = saturate(dot(view, h))
            let fg = PrincipledMath.fresnelDielectric(vh, eta: eta)
            if rng.next() < fg {
                return reflectSample(h * (2 * dot(h, view)) - view, blurry: alphaB > 0.04, alpha: alphaB)
            }
            if thinWalled {
                let refl = h * (2 * vh) - view
                let l = refl - frame.z * (2 * dot(refl, frame.z))
                let absNL = -dot(frame.z, l)
                guard absNL > 1e-5, dot(face, l) < 0 else { return .empty }
                let g1 = PrincipledMath.ggxG1(nl: absNL, a2: aB2)
                return PrincipledSample(kind: .transmit, direction: normalized(l),
                                        weight: base * (glassWeight * g1 / pGlass), pdf: 0,
                                        blurry: alphaB > 0.04, entersMedium: false, exitsMedium: false, alpha: alphaB)
            }
            let sin2T = eta * eta * max(0, 1 - vh * vh)
            let cosT = sqrtf(max(0, 1 - sin2T))
            let l = h * (eta * vh - cosT) - view * eta
            let absNL = -dot(frame.z, l)
            guard absNL > 1e-5, dot(face, l) < 0 else { return .empty }
            let g1 = PrincipledMath.ggxG1(nl: absNL, a2: aB2)
            return PrincipledSample(kind: .transmit, direction: normalized(l),
                                    weight: base * (glassWeight * g1 / pGlass), pdf: 0,
                                    blurry: alphaB > 0.04, entersMedium: true, exitsMedium: false, alpha: alphaB)
        }
        cursor += pDiff
        if choice < cursor {
            let l = frame.world(RayFrame.spherical(sqrtf(u1), (2 * Float.pi) * u2))
            return reflectSample(l, blurry: true, alpha: 0.5)
        }
        if pSSS > 0 {
            if thinWalled || params.subsurfaceScale <= 0 {
                if rng.next() < 0.5 {
                    let l = frame.world(RayFrame.spherical(sqrtf(u1), (2 * Float.pi) * u2))
                    return reflectSample(l, blurry: true, alpha: 0.5)
                }
                let back = RayFrame(-frame.z)
                let l = back.world(RayFrame.spherical(sqrtf(u1), (2 * Float.pi) * u2))
                guard dot(l, face) < 0 else { return .empty }
                return PrincipledSample(kind: .transmit, direction: normalized(l),
                                        weight: sssWeight * base / pSSS, pdf: 0,
                                        blurry: true, entersMedium: false, exitsMedium: false, alpha: 0.5)
            }
            let inward = RayFrame(-frame.z)
            let l = inward.world(RayFrame.spherical(sqrtf(u1), (2 * Float.pi) * u2))
            let dir = dot(l, -face) > 0.01 ? normalized(l) : -face
            return PrincipledSample(kind: .subsurface, direction: dir, weight: sssWeight / pSSS,
                                    pdf: 0, blurry: true, entersMedium: false, exitsMedium: false, alpha: 0.5)
        }
        return .empty
    }
}
