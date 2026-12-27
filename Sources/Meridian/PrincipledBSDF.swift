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
    static let bitAnisotropy: UInt32 = 128
    static let bitEnergyCompensation: UInt32 = 256
    static let bitClearcoatMap: UInt32 = 512
    static let bitSheenMap: UInt32 = 1024
    static let bitTransmissionMap: UInt32 = 2048
    static let bitOpacityMap: UInt32 = 4096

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
    let anisotropy, anisotropyRotation: Float
    let thinWalled, energyCompensation: Bool
    /// Roughness before the legacy 0.05 floor so smooth glass and coat stay sharp.
    var rawRoughness: Float

    var hasShadingLayers: Bool { (flags & 415) != 0 }

    init?(_ material: Material, ormRoughness: Float, uv: SoftwareUV? = nil) {
        let flags = material.principledFlags
        guard flags != 0 else { return nil }
        self.flags = flags
        specular = material.specular ?? 1
        ior = material.ior ?? 1.5
        let coatBase = material.clearcoat ?? (material.clearcoatMap != nil ? 1 : 0)
        let coatMask: Float = (uv != nil && material.clearcoatMap != nil && coatBase > 0)
            ? saturate(uv!.sample(material.clearcoatMap!).x) : 1
        clearcoat = coatBase * coatMask
        clearcoatRoughness = material.clearcoatRoughness ?? 0.03
        specularTint = material.specularTint ?? V3(repeating: 1)
        let sheenBase = material.sheen ?? (material.sheenMap != nil ? 1 : 0)
        let sheenMask: Float = (uv != nil && material.sheenMap != nil && sheenBase > 0)
            ? saturate(uv!.sample(material.sheenMap!).x) : 1
        sheen = sheenBase * sheenMask
        sheenRoughness = material.sheenRoughness ?? 0.5
        sheenTint = material.sheenTint ?? V3(repeating: 1)
        let allowVolume = material.kind != .glass && material.kind != .water && material.kind != .liquid
        let trBase = allowVolume ? (material.transmission ?? (material.transmissionMap != nil ? 1 : 0)) : 0
        let trMask: Float = (uv != nil && material.transmissionMap != nil && trBase > 0)
            ? saturate(uv!.sample(material.transmissionMap!).x) : 1
        transmission = trBase * trMask
        attenuationDistance = material.attenuationDistance ?? 0
        attenuationColor = material.attenuationColor ?? V3(repeating: 1)
        subsurface = allowVolume ? (material.subsurface ?? 0) : 0
        subsurfaceScale = material.subsurfaceScale ?? 0.02
        subsurfaceRadius = material.subsurfaceRadius ?? VisualMaterial.defaultSubsurfaceRadius
        let opBase = material.opacity ?? 1
        let opMask: Float = (uv != nil && material.opacityMap != nil)
            ? saturate(uv!.sample(material.opacityMap!).x) : 1
        opacity = opBase * opMask
        anisotropy = material.anisotropy ?? 0
        anisotropyRotation = material.anisotropyRotation ?? 0
        thinWalled = material.thinWalled == true
        energyCompensation = material.energyCompensation == true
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

    static func sampleGGXVNDFAniso(_ frame: RayFrame, view: V3, ax: Float, ay: Float, u1: Float, u2: Float) -> V3 {
        let vx = ax * dot(view, frame.x)
        let vy = ay * dot(view, frame.y)
        let vz = max(1e-5, dot(view, frame.z))
        let v = normalized(V3(vx, vy, vz))
        let angle = (2 * Float.pi) * u2
        let cap = RayFrame.spherical(1 - u1 * (1 + v.z), angle)
        let m = cap + v
        let unstretched = V3(ax * m.x, ay * m.y, max(0, m.z))
        return frame.world(normalized(unstretched))
    }

    /// Disney/Blender anisotropic roughness split preserving `ax * ay = alpha^2`.
    @inline(__always)
    static func anisoRoughness(_ alpha: Float, _ anisotropy: Float) -> (ax: Float, ay: Float) {
        let aspect = sqrtf(max(0.01, 1 - 0.9 * saturate(anisotropy)))
        return (max(0.002, alpha / aspect), max(0.002, alpha * aspect))
    }

    /// Rotated orthonormal tangent frame `(T, B, N)` from mesh tangent and rotation in `0...1` turns.
    static func tangentFrame(normal n: V3, tangent: V3, rotation: Float) -> RayFrame {
        let proj = tangent - n * dot(tangent, n)
        let projLen2 = dot(proj, proj)
        let t0: V3
        if projLen2 > 1e-10 && projLen2.isFinite {
            t0 = proj * (1 / sqrtf(projLen2))
        } else {
            let ref = abs(n.y) > 0.95 ? V3(1, 0, 0) : V3(0, 1, 0)
            t0 = normalized(cross(ref, n))
        }
        let b0 = cross(n, t0)
        if rotation == 0 { return RayFrame(x: t0, y: b0, z: n) }
        let phi = rotation * (2 * Float.pi)
        let c = cosf(phi), s = sinf(phi)
        return RayFrame(x: t0 * c + b0 * s, y: b0 * c - t0 * s, z: n)
    }

    @inline(__always)
    static func ggxAnisoLambdaScale(_ w: V3, frame: RayFrame, ax: Float, ay: Float) -> Float {
        let wx = ax * dot(w, frame.x)
        let wy = ay * dot(w, frame.y)
        let wz = dot(w, frame.z)
        return sqrtf(wx * wx + wy * wy + wz * wz)
    }

    /// Height-correlated anisotropic Smith-GGX reflection factor `D * G2 / (4 * nv)` and VNDF reflection PDF.
    @inline(__always)
    static func ggxAnisoEval(frame: RayFrame, nv: Float, nl: Float, l: V3, h: V3,
                             ax: Float, ay: Float, av: Float) -> (factor: Float, pdf: Float) {
        let hx = dot(h, frame.x) / ax
        let hy = dot(h, frame.y) / ay
        let hz = max(0, dot(h, frame.z))
        let denom = hx * hx + hy * hy + hz * hz
        let d = 1 / max(1e-20, Float.pi * ax * ay * denom * denom)
        let al = ggxAnisoLambdaScale(l, frame: frame, ax: ax, ay: ay)
        let factor = d * 0.5 * nl / max(1e-12, nl * av + nv * al)
        let pdf = d * 0.5 / max(1e-12, nv + av)
        return (factor, pdf)
    }

    /// Exact 17x17 directional albedo LUT `E_ess(mu, alpha)` for isotropic height-correlated Smith-GGX,
    /// parameterized by `r = sqrt(alpha) in [0, 1]` and `q = (sqrt(mu) / (sqrt(mu) + r)) * (1 + r) in [0, 1]`.
    static let ggxEssTable: [Float] = {
        let rows: [[Float]] = [
            [1.000000, 0.999068, 0.995739, 0.989014, 0.977596, 0.960130, 0.936243, 0.909549, 0.892173, 0.901500, 0.937852, 0.974171, 0.992480, 0.998352, 0.999878, 0.999994, 1.000000],
            [1.000000, 0.999176, 0.996269, 0.990456, 0.980684, 0.965779, 0.945036, 0.919979, 0.897770, 0.892617, 0.915035, 0.953049, 0.981935, 0.994805, 0.998854, 0.999818, 1.000000],
            [1.000000, 0.999269, 0.996715, 0.991661, 0.983243, 0.970470, 0.952547, 0.929903, 0.906445, 0.892005, 0.899170, 0.929360, 0.964500, 0.986862, 0.996185, 0.999133, 0.999999],
            [1.000000, 0.999341, 0.997055, 0.992574, 0.985179, 0.974026, 0.958340, 0.938017, 0.915050, 0.895682, 0.890886, 0.908487, 0.941796, 0.972199, 0.989354, 0.996318, 0.998974],
            [1.000000, 0.999380, 0.997248, 0.993103, 0.986318, 0.976149, 0.962107, 0.943967, 0.922434, 0.901289, 0.888647, 0.893807, 0.918781, 0.951810, 0.977248, 0.990475, 0.995781],
            [1.000000, 0.999375, 0.997236, 0.993112, 0.986436, 0.977208, 0.964283, 0.947520, 0.927200, 0.905736, 0.888403, 0.883480, 0.897290, 0.926456, 0.957285, 0.978339, 0.988863],
            [1.000000, 0.999307, 0.996951, 0.992440, 0.986079, 0.976773, 0.964317, 0.948321, 0.928914, 0.907394, 0.887344, 0.875180, 0.878178, 0.898815, 0.929680, 0.957762, 0.975597],
            [1.000000, 0.999160, 0.996320, 0.991561, 0.984511, 0.974887, 0.962231, 0.946247, 0.926980, 0.905239, 0.883405, 0.866097, 0.859849, 0.870011, 0.895467, 0.926705, 0.952389],
            [1.000000, 0.998916, 0.995318, 0.989913, 0.981945, 0.971368, 0.957786, 0.941051, 0.921145, 0.898642, 0.875116, 0.853854, 0.840082, 0.839722, 0.855841, 0.884620, 0.915813],
            [1.000000, 0.998559, 0.994261, 0.987599, 0.978256, 0.966135, 0.950976, 0.932683, 0.911303, 0.887253, 0.861666, 0.836867, 0.816789, 0.806722, 0.811534, 0.832302, 0.863536],
            [1.000000, 0.998072, 0.992777, 0.984545, 0.973404, 0.959156, 0.941758, 0.921144, 0.897435, 0.871003, 0.842720, 0.814267, 0.788518, 0.769686, 0.762727, 0.771445, 0.795598],
            [1.000000, 0.997442, 0.990821, 0.980785, 0.967335, 0.950453, 0.930160, 0.906513, 0.879683, 0.850053, 0.818346, 0.785836, 0.754605, 0.727779, 0.709497, 0.704200, 0.714965],
            [1.000000, 0.996658, 0.988620, 0.976311, 0.960094, 0.940040, 0.916272, 0.888938, 0.858286, 0.824732, 0.788927, 0.751889, 0.715146, 0.680924, 0.652271, 0.632954, 0.626886],
            [1.000000, 0.995842, 0.985958, 0.971111, 0.951702, 0.927998, 0.900230, 0.868651, 0.833593, 0.795528, 0.755088, 0.713142, 0.670859, 0.629808, 0.592054, 0.560225, 0.537452],
            [1.000000, 0.995000, 0.982993, 0.965183, 0.942204, 0.914427, 0.882208, 0.845927, 0.806023, 0.763035, 0.717622, 0.670587, 0.622896, 0.575699, 0.530368, 0.488523, 0.452070],
            [1.000000, 0.994017, 0.979622, 0.958585, 0.931667, 0.899440, 0.862410, 0.821090, 0.776045, 0.727914, 0.677418, 0.625363, 0.572637, 0.520189, 0.469011, 0.420119, 0.374539],
            [1.000000, 0.992888, 0.975894, 0.951332, 0.920159, 0.883180, 0.841059, 0.794481, 0.744157, 0.690851, 0.635386, 0.578637, 0.521511, 0.464921, 0.409753, 0.356825, 0.306853]
        ]
        return rows.flatMap { $0 }
    }()

    @inline(__always)
    private static func catmullRom(_ p0: Float, _ p1: Float, _ p2: Float, _ p3: Float, _ t: Float) -> Float {
        let t2 = t * t, t3 = t2 * t
        let a = 2 * p1
        let b = (p2 - p0) * t
        let c = (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2
        let d = (3 * p1 - p0 - 3 * p2 + p3) * t3
        return 0.5 * (a + b + c + d)
    }

    /// Catmull-Rom lookup of single-scattering GGX directional albedo `E_ess(mu, alpha)`.
    static func ggxDirectionalAlbedo(mu: Float, alpha: Float) -> Float {
        let r = sqrtf(saturate(alpha))
        let u = sqrtf(saturate(mu))
        let denom = u + r
        let q = denom > 1e-6 ? saturate((u / denom) * (1 + r)) : 1
        let x = q * 16, y = r * 16
        let ix = min(15, max(0, Int(x)))
        let iy = min(15, max(0, Int(y)))
        let fx = x - Float(ix), fy = y - Float(iy)
        func row(_ rj: Int) -> Float {
            let base = rj * 17
            let p1 = ggxEssTable[base + ix], p2 = ggxEssTable[base + ix + 1]
            let p0 = ix > 0 ? ggxEssTable[base + ix - 1] : 2 * p1 - p2
            let p3 = ix + 2 < 17 ? ggxEssTable[base + ix + 2] : 2 * p2 - p1
            return catmullRom(p0, p1, p2, p3, fx)
        }
        let r1 = row(iy), r2 = row(iy + 1)
        let r0 = iy > 0 ? row(iy - 1) : 2 * r1 - r2
        let r3 = iy + 2 < 17 ? row(iy + 2) : 2 * r2 - r1
        // Conservative +0.07% margin keeps E_true / E_lut <= 1.0003 across all roughness and view angles.
        return min(1, max(0.05, catmullRom(r0, r1, r2, r3, fy) * 1.0007))
    }

    /// Turquin analytic multiple-scattering GGX compensation multiplier `1 + F0 * (1 / E_ess - 1)`.
    @inline(__always)
    static func msCompensation(f0: V3, mu: Float, alpha: Float) -> V3 {
        let ess = ggxDirectionalAlbedo(mu: mu, alpha: alpha)
        let factor = (1 / ess) - 1
        return V3(repeating: 1) + f0 * factor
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
    static func shadowPass(material: Material, cosTheta: Float, scale: V3, uv: V2? = nil) -> V3 {
        let opBase = material.opacity ?? 1
        let opMask: Float = (uv != nil && material.opacityMap != nil) ? saturate(material.opacityMap!.sample(uv!, lod: 0).x) : 1
        let op = opBase * opMask
        let pass = max(0, 1 - op)
        let allow = material.kind != .glass && material.kind != .water && material.kind != .liquid
        let trBase = allow ? (material.transmission ?? (material.transmissionMap != nil ? 1 : 0)) : 0
        let trMask: Float = (uv != nil && material.transmissionMap != nil && trBase > 0)
            ? saturate(material.transmissionMap!.sample(uv!, lod: 0).x) : 1
        let tr = trBase * trMask * (1 - material.metallic)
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
    let guide: CausticGuide?
    let nested: Bool
    let frame: RayFrame
    let view, face, base: V3
    let frontFace, thinWalled, interiorExit: Bool
    let ior, eta: Float
    let alphaB, aB2, visB: Float
    let axB, ayB, avB: Float
    let useAniso, useMS: Bool
    let msScale: V3
    let alphaC, aC2, visC, coatWeight: Float
    let alphaS: Float
    let sheenColor: V3
    let specF0, specF90, diffWeight, sssWeight: V3
    let glassWeight: Float
    let pSheen, pCoat, pSpec, pGlass, pDiff, pSSS: Float
    let params: PrincipledParams

    init(_ surface: SoftwareSurface, params p: PrincipledParams, view: V3, face: V3, frontFace: Bool,
         relativeIOR: Float? = nil, guide: CausticGuide? = nil) {
        self.guide = guide
        nested = relativeIOR != nil
        self.params = p
        useAniso = p.anisotropy > 0
        useMS = p.energyCompensation
        frame = useAniso
            ? PrincipledMath.tangentFrame(normal: surface.normal, tangent: surface.tangent, rotation: p.anisotropyRotation)
            : RayFrame(surface.normal)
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
        if useAniso {
            let pair = PrincipledMath.anisoRoughness(alphaB, p.anisotropy)
            axB = pair.ax; ayB = pair.ay
            avB = PrincipledMath.ggxAnisoLambdaScale(view, frame: frame, ax: axB, ay: ayB)
        } else {
            axB = alphaB; ayB = alphaB
            avB = sqrtf(aB2 + (1 - aB2) * nv * nv)
        }

        if !frontFace && !thinWalled && p.transmission > 0 {
            interiorExit = true
            eta = relativeIOR ?? ior
            msScale = V3(repeating: 1)
            alphaC = 1; aC2 = 1; visC = 0; coatWeight = 0
            alphaS = 0.25; sheenColor = .zero
            specF0 = .zero; specF90 = .zero; diffWeight = .zero; sssWeight = .zero
            glassWeight = 1
            pSheen = 0; pCoat = 0; pSpec = 0; pGlass = 1; pDiff = 0; pSSS = 0
            return
        }
        interiorExit = false
        eta = relativeIOR ?? (1 / ior)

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
        let specSumW = metalW + opaqueW
        let f0Eff = specSumW > 1e-6 ? specF0 * (1 / specSumW) : .zero
        msScale = useMS ? PrincipledMath.msCompensation(f0: f0Eff, mu: nv, alpha: alphaB) : one
        let fDielNV = PrincipledMath.fresnelSchlick(nv, f0: f0D, f90: f90D)
        let underSpec = (one - fDielNV) * opaqueW
        sssWeight = underSpec * p.subsurface
        diffWeight = underSpec * (1 - p.subsurface) * base

        let eSh: Float = p.sheen > 0 ? max(0.01, sheenColor.max() * eSheen) : 0
        let eCo: Float = p.clearcoat > 0 ? max(0.01, coatWeight * coatFnv) : 0
        let eSp = (PrincipledMath.fresnelSchlick(nv, f0: specF0, f90: specF90) * msScale).max()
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
            pdf += pDiff * (guide?.density(light, cosinePDF: dPDF) ?? dPDF)
            if (thinWalled || params.subsurfaceScale <= 0) && pSSS > 0 {
                factor += sssWeight * base * (0.5 * dPDF)
                pdf += pSSS * 0.5 * dPDF
            }
        }
        if pSpec > 0 || pGlass > 0 {
            let sPDF: Float
            let sFactor: Float
            if useAniso || useMS {
                let ev = PrincipledMath.ggxAnisoEval(frame: frame, nv: nv, nl: nl, l: light, h: h, ax: axB, ay: ayB, av: avB)
                sFactor = ev.factor
                sPDF = ev.pdf
            } else {
                sPDF = PrincipledMath.ggxVndfPDF(nh: nh, a2: aB2, visibleScale: visB)
                sFactor = sPDF * PrincipledMath.ggxG1(nl: nl, a2: aB2)
            }
            if pSpec > 0 {
                let f = PrincipledMath.fresnelSchlick(vh, f0: specF0, f90: specF90)
                factor += f * msScale * sFactor
                pdf += pSpec * sPDF
            }
            if pGlass > 0 {
                let fg = nested && eta == 1 ? 0 : PrincipledMath.fresnelDielectric(vh, eta: eta)
                factor += V3(repeating: glassWeight * fg * sFactor)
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

    /// A visible-normal sample already includes G1(view). Reflection and
    /// transmission retain only the masking of the other direction.
    private func glassMask(_ l: V3, cosine: Float) -> Float {
        if nested && useAniso {
            let scale = PrincipledMath.ggxAnisoLambdaScale(l, frame: frame, ax: axB, ay: ayB)
            return 2 * cosine / (cosine + scale)
        }
        return PrincipledMath.ggxG1(nl: cosine, a2: aB2)
    }

    func sample(_ rng: inout RaySampler) -> PrincipledSample {
        let choice = rng.next()
        let u1 = rng.next(), u2 = rng.next()

        // Index-matched boundaries have no optical surface, even at grazing
        // angles. Sampling a microfacet here would add spurious masking.
        if nested && eta == 1 && interiorExit {
            return PrincipledSample(kind: .transmit, direction: -view, weight: V3(repeating: 1), pdf: 0,
                                    blurry: false, entersMedium: false, exitsMedium: true, alpha: 0)
        }
        if interiorExit {
            let h = useAniso
                ? PrincipledMath.sampleGGXVNDFAniso(frame, view: view, ax: axB, ay: ayB, u1: u1, u2: u2)
                : PrincipledMath.sampleGGXVNDF(frame, view: view, alpha: alphaB, u1: u1, u2: u2)
            let vh = saturate(dot(view, h))
            let fg = PrincipledMath.fresnelDielectric(vh, eta: eta)
            if rng.next() < fg {
                let l = h * (2 * dot(h, view)) - view
                let nl = dot(frame.z, l)
                guard nl > 1e-5, dot(face, l) > 0 else { return .empty }
                let g1 = glassMask(l, cosine: nl)
                return PrincipledSample(kind: .reflect, direction: normalized(l), weight: V3(repeating: g1),
                                        pdf: 0, blurry: alphaB > 0.04, entersMedium: false, exitsMedium: false, alpha: alphaB)
            }
            let sin2T = eta * eta * max(0, 1 - vh * vh)
            let cosT = sqrtf(max(0, 1 - sin2T))
            let l = h * (eta * vh - cosT) - view * eta
            let absNL = -dot(frame.z, l)
            guard absNL > 1e-5, dot(face, l) < 0 else { return .empty }
            let g1 = glassMask(l, cosine: absNL)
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
            let h = useAniso
                ? PrincipledMath.sampleGGXVNDFAniso(frame, view: view, ax: axB, ay: ayB, u1: u1, u2: u2)
                : PrincipledMath.sampleGGXVNDF(frame, view: view, alpha: alphaB, u1: u1, u2: u2)
            return reflectSample(h * (2 * dot(h, view)) - view, blurry: alphaB > 0.04, alpha: alphaB)
        }
        cursor += pGlass
        if choice < cursor {
            if nested && eta == 1 {
                return PrincipledSample(kind: .transmit, direction: -view, weight: base * (glassWeight / pGlass),
                                        pdf: 0, blurry: false, entersMedium: true, exitsMedium: false, alpha: 0)
            }
            let h = useAniso
                ? PrincipledMath.sampleGGXVNDFAniso(frame, view: view, ax: axB, ay: ayB, u1: u1, u2: u2)
                : PrincipledMath.sampleGGXVNDF(frame, view: view, alpha: alphaB, u1: u1, u2: u2)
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
            let g1 = glassMask(l, cosine: absNL)
            return PrincipledSample(kind: .transmit, direction: normalized(l),
                                    weight: base * (glassWeight * g1 / pGlass), pdf: 0,
                                    blurry: alphaB > 0.04, entersMedium: true, exitsMedium: false, alpha: alphaB)
        }
        cursor += pDiff
        if choice < cursor {
            let angle = (2 * Float.pi) * u2
            let l = guide?.sample(frame, u: u1, angle: angle) ?? frame.world(RayFrame.spherical(sqrtf(u1), angle))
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
