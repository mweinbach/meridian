import Foundation

/// Bitmask and layout helpers for the eight expanded path-traced AOV passes
/// (`position`, `uv`, `ao`, `mist`, `shadow`, `diffuse`, `specular`, `indirect`).
struct RayAOVMask: OptionSet, Sendable, Equatable {
    let rawValue: UInt32
    static let position = RayAOVMask(rawValue: 1 << 0)
    static let uv       = RayAOVMask(rawValue: 1 << 1)
    static let ao       = RayAOVMask(rawValue: 1 << 2)
    static let mist     = RayAOVMask(rawValue: 1 << 3)
    static let shadow   = RayAOVMask(rawValue: 1 << 4)
    static let diffuse  = RayAOVMask(rawValue: 1 << 5)
    static let specular = RayAOVMask(rawValue: 1 << 6)
    static let indirect = RayAOVMask(rawValue: 1 << 7)
    static let emission = RayAOVMask(rawValue: 1 << 8)

    static let defaultAORadius: Float = 1.0
    static let aoSeedSalt: UInt32 = 0x414f_5f31

    init(rawValue: UInt32) { self.rawValue = rawValue }

    init(_ passes: Set<RenderPass>, includeEmission: Bool = false) {
        var bits: UInt32 = 0
        if passes.contains(.position) { bits |= Self.position.rawValue }
        if passes.contains(.uv) { bits |= Self.uv.rawValue }
        if passes.contains(.ao) { bits |= Self.ao.rawValue }
        if passes.contains(.mist) { bits |= Self.mist.rawValue }
        if passes.contains(.shadow) { bits |= Self.shadow.rawValue }
        if passes.contains(.diffuse) { bits |= Self.diffuse.rawValue }
        if passes.contains(.specular) { bits |= Self.specular.rawValue }
        if passes.contains(.indirect) { bits |= Self.indirect.rawValue }
        if includeEmission && passes.contains(.emission) { bits |= Self.emission.rawValue }
        rawValue = bits
    }

    var needsLighting: Bool {
        !isDisjoint(with: [.shadow, .diffuse, .specular, .indirect, .emission])
    }

    var needsDirectSplit: Bool {
        !isDisjoint(with: [.diffuse, .specular, .indirect])
    }
}

/// Per-sample AOV accumulator on the CPU path tracer.
struct RayAOVSample {
    var position = V3.zero
    var uv = V2.zero
    var ao: Float = 1
    var mist: Float = 1
    var shadow: Float = 1
    var diffuse = V3.zero
    var specular = V3.zero
    var indirect = V3.zero
    var emission = V3.zero
    var hitPrimary = false
}

/// Per-pixel direct-lighting breakdown for AOV separation (`diffuse + specular == total`).
struct RayDirectRecord {
    var total = V3.zero
    var diffuse = V3.zero
    var unshadowedLuma: Float = 0
    var shadowedLuma: Float = 0

    var specular: V3 { total - diffuse }

    @inline(__always)
    mutating func add(factor: V3, diffuseFactor: V3, incident: V3, pass: V3) {
        let unlit = factor * incident
        let lit = unlit * pass
        total += lit
        diffuse += diffuseFactor * incident * pass
        unshadowedLuma += max(0, rayLuminance(unlit))
        shadowedLuma += max(0, rayLuminance(lit))
    }

    var shadowVisibility: Float {
        unshadowedLuma > 1e-6 ? saturate(shadowedLuma / unshadowedLuma) : 1
    }
}

/// Diffuse portion of a `RayBSDF` response so `diffuse + (total - diffuse) == total`
/// to machine precision without modifying `PrincipledBSDF.swift`.
extension RayBSDF {
    func diffuseResponse(_ light: V3, total: V3, plate: Bool = false) -> V3 {
        if let pr = principled {
            if pr.interiorExit { return .zero }
            let nl = dot(pr.frame.z, light)
            let thinSSS = (pr.thinWalled || pr.params.subsurfaceScale <= 0) && pr.pSSS > 0
            if nl <= 0 {
                if thinSSS && dot(pr.face, light) < 0 {
                    let sss = pr.sssWeight * pr.base * (-0.5 * nl / Float.pi)
                    return pointwiseMin(total, pointwiseMax(.zero, sss))
                }
                return .zero
            }
            if dot(pr.face, light) <= 0 { return .zero }
            let dPDF = nl / Float.pi
            var diff = pr.diffWeight * dPDF
            if thinSSS {
                diff += pr.sssWeight * pr.base * (0.5 * dPDF)
            }
            if pr.pSheen > 0 {
                let sumVL = pr.view + light
                let len2 = dot(sumVL, sumVL)
                if len2 > 1e-12 {
                    let h = sumVL * (1 / len2.squareRoot())
                    let nv = max(1e-4, dot(pr.frame.z, pr.view))
                    let nh = saturate(dot(pr.frame.z, h))
                    diff += pr.sheenColor * PrincipledMath.charlieResponse(nv: nv, nl: nl, nh: nh, alpha: pr.alphaS)
                }
            }
            return pointwiseMin(total, pointwiseMax(.zero, diff))
        }
        let nl = dot(frame.z, light)
        guard nl > 0 else { return .zero }
        let h = normalized(view + light)
        let grazing = 1 - saturate(dot(view, h))
        let sq = grazing * grazing
        let one = V3(repeating: 1)
        let fresnel = plate ? V3(repeating: ThinGlass.reflectance(dot(view, h)))
            : f0 + (one - f0) * (sq * sq * grazing)
        let lambert = diffuse * (one - fresnel) * (nl / Float.pi)
        return pointwiseMin(total, pointwiseMax(.zero, lambert))
    }
}

extension RayVertex {
    func diffuseResponse(_ light: V3, total: V3) -> V3 {
        if dot(face, light) > 0 || bsdf.character.active || bsdf.principled != nil {
            return bsdf.diffuseResponse(light, total: total)
        }
        guard foliage else { return .zero }
        return total
    }
}

/// Deterministic mist factor in `0...1` (`0` at camera near, `1` at far or sky).
@inline(__always)
func computeMist(distance: Float, axialDepth: Float, near: Float, far: Float, fogDensity: Float) -> Float {
    if fogDensity > 0 {
        return saturate(1 - expf(-fogDensity * max(0, distance)))
    }
    return saturate((axialDepth - near) / max(1e-4, far - near))
}

/// Compute a single deterministic cosine-weighted ambient occlusion sample (`0` occluded, `1` open).
@inline(__always)
func traceAmbientOcclusionSample(world: RayWorld, position: V3, face: V3, normal: V3,
                                 radius: Float, rng: inout RaySampler) -> Float {
    let u1 = rng.next()
    let u2 = rng.next()
    let frame = RayFrame(normal)
    var dir = frame.world(RayFrame.spherical(u1.squareRoot(), (2 * Float.pi) * u2))
    if dot(dir, face) <= 0 { dir = face }
    let eps = max(0.0001, max(abs(position.x), abs(position.y), abs(position.z)) * (12 * Float.ulpOfOne))
    let origin = position + face * eps
    return world.occluded(origin: origin, direction: dir, minimum: 0, maximum: radius, skipWater: true) ? 0 : 1
}

/// Shared CPU AOV storage for `RayRenderer` (allocates zero bytes for unrequested passes).
/// Uses raw mutable buffers so concurrent `DispatchQueue.concurrentPerform` tiles write
/// disjoint indices without Swift Array CoW or exclusivity checks.
final class RayAOVBuffers: @unchecked Sendable {
    let mask: RayAOVMask
    let width, height: Int
    let position: UnsafeMutableBufferPointer<V3>
    let uv: UnsafeMutableBufferPointer<V2>
    let ao: UnsafeMutableBufferPointer<Float>
    let mist: UnsafeMutableBufferPointer<Float>
    let shadow: UnsafeMutableBufferPointer<Float>
    let diffuse: UnsafeMutableBufferPointer<V3>
    let specular: UnsafeMutableBufferPointer<V3>
    let indirect: UnsafeMutableBufferPointer<V3>
    let emission: UnsafeMutableBufferPointer<V3>

    init(width: Int, height: Int, mask: RayAOVMask) {
        self.mask = mask
        self.width = width
        self.height = height
        let count = width * height
        func alloc<T>(_ flag: RayAOVMask, _ initial: T) -> UnsafeMutableBufferPointer<T> {
            let cap = mask.contains(flag) ? count : 0
            let buf = UnsafeMutableBufferPointer<T>.allocate(capacity: cap)
            if cap > 0 { buf.initialize(repeating: initial) }
            return buf
        }
        position = alloc(.position, .zero)
        uv = alloc(.uv, .zero)
        ao = alloc(.ao, 0)
        mist = alloc(.mist, 1)
        shadow = alloc(.shadow, 1)
        diffuse = alloc(.diffuse, .zero)
        specular = alloc(.specular, .zero)
        indirect = alloc(.indirect, .zero)
        emission = alloc(.emission, .zero)
    }

    deinit {
        position.deallocate()
        uv.deallocate()
        ao.deallocate()
        mist.deallocate()
        shadow.deallocate()
        diffuse.deallocate()
        specular.deallocate()
        indirect.deallocate()
        emission.deallocate()
    }

    func finish() -> PassFrame {
        var frame = PassFrame(width: width, height: height)
        if !position.isEmpty { frame.position = Array(position) }
        if !uv.isEmpty { frame.uv = Array(uv) }
        if !ao.isEmpty { frame.ao = Array(ao) }
        if !mist.isEmpty { frame.mist = Array(mist) }
        if !shadow.isEmpty { frame.shadow = Array(shadow) }
        if !diffuse.isEmpty { frame.diffuse = Array(diffuse) }
        if !specular.isEmpty { frame.specular = Array(specular) }
        if !indirect.isEmpty { frame.indirect = Array(indirect) }
        if !emission.isEmpty { frame.emission = Array(emission) }
        return frame
    }
}

/// Merge helper for combining path-traced AOVs into a `PassFrame` (weighted across shutter poses).
struct PassAOVExposure {
    let width, height: Int
    private var totalWeight: Float = 0
    private var hasAny = false
    private var position: [V3] = []
    private var uv: [V2] = []
    private var ao: [Float] = []
    private var mist: [Float] = []
    private var shadow: [Float] = []
    private var diffuse: [V3] = []
    private var specular: [V3] = []
    private var indirect: [V3] = []
    private var emission: [V3] = []

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    mutating func add(_ aov: PassFrame, weight: Float) {
        guard aov.width == width && aov.height == height else { return }
        let first = !hasAny
        hasAny = true
        totalWeight += weight
        let n = width * height
        if first {
            if !aov.position.isEmpty { position = aov.position }
            if !aov.uv.isEmpty { uv = aov.uv }
            if !aov.ao.isEmpty { ao = aov.ao.map { $0 * weight } }
            if !aov.mist.isEmpty { mist = aov.mist.map { $0 * weight } }
            if !aov.shadow.isEmpty { shadow = aov.shadow.map { $0 * weight } }
            if !aov.diffuse.isEmpty { diffuse = aov.diffuse.map { $0 * weight } }
            if !aov.specular.isEmpty { specular = aov.specular.map { $0 * weight } }
            if !aov.indirect.isEmpty { indirect = aov.indirect.map { $0 * weight } }
            if !aov.emission.isEmpty { emission = aov.emission.map { $0 * weight } }
        } else {
            if !ao.isEmpty && !aov.ao.isEmpty { for i in 0..<n { ao[i] += aov.ao[i] * weight } }
            if !mist.isEmpty && !aov.mist.isEmpty { for i in 0..<n { mist[i] += aov.mist[i] * weight } }
            if !shadow.isEmpty && !aov.shadow.isEmpty { for i in 0..<n { shadow[i] += aov.shadow[i] * weight } }
            if !diffuse.isEmpty && !aov.diffuse.isEmpty { for i in 0..<n { diffuse[i] += aov.diffuse[i] * weight } }
            if !specular.isEmpty && !aov.specular.isEmpty { for i in 0..<n { specular[i] += aov.specular[i] * weight } }
            if !indirect.isEmpty && !aov.indirect.isEmpty { for i in 0..<n { indirect[i] += aov.indirect[i] * weight } }
            if !emission.isEmpty && !aov.emission.isEmpty { for i in 0..<n { emission[i] += aov.emission[i] * weight } }
        }
    }

    func merge(into base: PassFrame?, names: [String]) -> PassFrame? {
        guard hasAny else { return base }
        var out = base ?? PassFrame(width: width, height: height)
        if out.names.isEmpty { out.names = names }
        let inv = totalWeight > 0 ? 1 / totalWeight : 0
        if !position.isEmpty { out.position = position }
        if !uv.isEmpty { out.uv = uv }
        if !ao.isEmpty { out.ao = ao.map { $0 * inv } }
        if !mist.isEmpty { out.mist = mist.map { $0 * inv } }
        if !shadow.isEmpty { out.shadow = shadow.map { $0 * inv } }
        if !diffuse.isEmpty { out.diffuse = diffuse.map { $0 * inv } }
        if !specular.isEmpty { out.specular = specular.map { $0 * inv } }
        if !indirect.isEmpty { out.indirect = indirect.map { $0 * inv } }
        if !emission.isEmpty { out.emission = emission.map { $0 * inv } }
        return out
    }
}
