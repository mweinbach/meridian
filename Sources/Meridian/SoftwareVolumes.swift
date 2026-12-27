import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Pre-resolved camera-relative point light for CPU volume single scattering.
struct SoftwareVolumeLight: Sendable {
    let position: V3
    let invRadiusSq: Float
    let power: V3
}

/// CPU heterogeneous volume integrator shared by `RayRenderer` and `SoftwareRenderer`.
/// Mirrors the exact shading math of `MetalVolumeShaders.swift`.
struct SoftwareVolumes: Sendable {
    let volumes: [RenderVolume]
    let sunDirection: V3
    let sunColor: V3
    let skyUp: V3
    let skyDown: V3
    let lights: [SoftwareVolumeLight]

    private static let shadowSteps = 8
    private static let receiverShadowSteps = 16
    private static let receiverShadowOpticalDepthCap: Float = 5.30
    private static let receiverShadowTransmittanceCutoff: Float = 0.005
    private static let invFourPi: Float = 1.0 / (4.0 * Float.pi)
    private static let transmittanceCutoff: Float = 1e-3

    init(_ scene: RenderScene, lighting: SoftwareLighting) {
        self.volumes = scene.volumes
        guard !scene.volumes.isEmpty else {
            self.sunDirection = .zero
            self.sunColor = .zero
            self.skyUp = .zero
            self.skyDown = .zero
            self.lights = []
            return
        }
        self.sunDirection = lighting.sun
        self.sunColor = lighting.radiance
        let maxSun = max(lighting.radiance.x, max(lighting.radiance.y, lighting.radiance.z))
        let skyScale = scene.imageLighting != nil ? Float(1.0) : min(1.0, max(0.06, maxSun * 0.6))
        let horizon = lighting.sky(normalized(V3(0.4, 0.12, 0.9)))
        let zenith = lighting.sky(V3(0, 1, 0))
        let rawSky = mix(horizon, zenith, 0.35) * skyScale
        let up = V3(max(0.04, rawSky.x), max(0.04, rawSky.y), max(0.04, rawSky.z))
        self.skyUp = up
        self.skyDown = V3(max(0.02, up.x * 0.45), max(0.02, up.y * 0.44), max(0.02, up.z * 0.40))
        let eye = scene.camera.position
        var localLights: [SoftwareVolumeLight] = []
        let limit = min(scene.lights.count, 4)
        localLights.reserveCapacity(limit)
        for i in 0..<limit {
            let l = scene.lights[i]
            let r = max(0.01, l.radius)
            let p = l.position - eye
            localLights.append(SoftwareVolumeLight(
                position: V3(Float(p.x), Float(p.y), Float(p.z)),
                invRadiusSq: 1.0 / (r * r),
                power: l.color * l.intensity
            ))
        }
        self.lights = localLights
    }

    var isEmpty: Bool { volumes.isEmpty }

    /// Henyey-Greenstein phase function `p(cosTheta, g)`.
    @inline(__always)
    static func henyeyGreenstein(_ cosTheta: Float, g: Float) -> Float {
        let gc = min(0.9, max(-0.9, g))
        let g2 = gc * gc
        let denom = max(1e-4, 1.0 + g2 - 2.0 * gc * cosTheta)
        return (1.0 - g2) * invFourPi / (denom * denom.squareRoot())
    }

    /// Physical blackbody emission in linear Rec.709 RGB for normalized temperature `temp`.
    /// Smoothly fades to zero below threshold so cool air never glows.
    @inline(__always)
    static func blackbodyEmission(
        temp: Float, minK: Float, maxK: Float, strength: Float, tint: V3
    ) -> V3 {
        guard strength > 0 && temp > 0.04 else { return .zero }
        let fadeT = min(1.0, max(0.0, (temp - 0.04) / 0.22))
        let fade = fadeT * fadeT * (3.0 - 2.0 * fadeT)
        let normT = min(1.0, max(0.0, temp))
        let kelvin = min(6500.0, max(800.0, minK + (maxK - minK) * normT))
        let t = kelvin * 0.01
        let rSrgb: Float = 1.0
        let gSrgb = saturate(0.39008158 * logf(t) - 0.63184144)
        let bSrgb: Float = t <= 19.0 ? 0.0 : saturate(0.54320679 * logf(t - 10.0) - 1.19625409)
        // Approximate sRGB -> linear Rec.709.
        let r = rSrgb * rSrgb
        let g = gSrgb * gSrgb * (0.2 + 0.8 * gSrgb)
        let b = bSrgb * bSrgb * (0.2 + 0.8 * bSrgb)
        let clampedTemp = min(2.0, temp)
        let power = fade * clampedTemp * clampedTemp * strength * 0.25
        return V3(r * tint.x * power, g * tint.y * power, b * tint.z * power)
    }

    @inline(__always)
    private static func intersectUnitBox(origin: V3, invDir: V3) -> (tNear: Float, tFar: Float) {
        let tx0 = (0 - origin.x) * invDir.x
        let tx1 = (1 - origin.x) * invDir.x
        let ty0 = (0 - origin.y) * invDir.y
        let ty1 = (1 - origin.y) * invDir.y
        let tz0 = (0 - origin.z) * invDir.z
        let tz1 = (1 - origin.z) * invDir.z
        let tminX = min(tx0, tx1), tmaxX = max(tx0, tx1)
        let tminY = min(ty0, ty1), tmaxY = max(ty0, ty1)
        let tminZ = min(tz0, tz1), tmaxZ = max(tz0, tz1)
        return (max(tminX, max(tminY, tminZ)), min(tmaxX, min(tmaxY, tmaxZ)))
    }

    @inline(__always)
    private static func safeInvDir(_ d: V3) -> V3 {
        let ix: Float = abs(d.x) > 1e-8 ? 1.0 / d.x : (d.x >= 0 ? 1e8 : -1e8)
        let iy: Float = abs(d.y) > 1e-8 ? 1.0 / d.y : (d.y >= 0 ? 1e8 : -1e8)
        let iz: Float = abs(d.z) > 1e-8 ? 1.0 / d.z : (d.z >= 0 ? 1e8 : -1e8)
        return V3(ix, iy, iz)
    }

    @inline(__always)
    private static func sampleGrid(
        _ data: UnsafePointer<UInt16>, nx: Int, ny: Int, nz: Int,
        _ uvw: V3, _ lut: UnsafePointer<Float>
    ) -> (density: Float, temperature: Float) {
        let gx = min(Float(nx - 1), max(0, uvw.x * Float(nx) - 0.5))
        let gy = min(Float(ny - 1), max(0, uvw.y * Float(ny) - 0.5))
        let gz = min(Float(nz - 1), max(0, uvw.z * Float(nz) - 0.5))
        let i0 = Int(gx), j0 = Int(gy), k0 = Int(gz)
        let i1 = min(nx - 1, i0 + 1)
        let j1 = min(ny - 1, j0 + 1)
        let k1 = min(nz - 1, k0 + 1)
        let fx = gx - Float(i0), fy = gy - Float(j0), fz = gz - Float(k0)
        let strideZ = nx * ny
        let r00 = (k0 * strideZ + j0 * nx) * 2
        let r10 = (k0 * strideZ + j1 * nx) * 2
        let r01 = (k1 * strideZ + j0 * nx) * 2
        let r11 = (k1 * strideZ + j1 * nx) * 2
        let o0 = i0 * 2, o1 = i1 * 2

        let d000 = lut[Int(data[r00 + o0])], d100 = lut[Int(data[r00 + o1])]
        let d010 = lut[Int(data[r10 + o0])], d110 = lut[Int(data[r10 + o1])]
        let d001 = lut[Int(data[r01 + o0])], d101 = lut[Int(data[r01 + o1])]
        let d011 = lut[Int(data[r11 + o0])], d111 = lut[Int(data[r11 + o1])]
        let dx00 = d000 + (d100 - d000) * fx
        let dx10 = d010 + (d110 - d010) * fx
        let dx01 = d001 + (d101 - d001) * fx
        let dx11 = d011 + (d111 - d011) * fx
        let dy0 = dx00 + (dx10 - dx00) * fy
        let dy1 = dx01 + (dx11 - dx01) * fy
        let dens = dy0 + (dy1 - dy0) * fz

        let t000 = lut[Int(data[r00 + o0 + 1])], t100 = lut[Int(data[r00 + o1 + 1])]
        let t010 = lut[Int(data[r10 + o0 + 1])], t110 = lut[Int(data[r10 + o1 + 1])]
        let t001 = lut[Int(data[r01 + o0 + 1])], t101 = lut[Int(data[r01 + o1 + 1])]
        let t011 = lut[Int(data[r11 + o0 + 1])], t111 = lut[Int(data[r11 + o1 + 1])]
        let tx00 = t000 + (t100 - t000) * fx
        let tx10 = t010 + (t110 - t010) * fx
        let tx01 = t001 + (t101 - t001) * fx
        let tx11 = t011 + (t111 - t011) * fx
        let ty0 = tx00 + (tx10 - tx00) * fy
        let ty1 = tx01 + (tx11 - tx01) * fy
        let temp = ty0 + (ty1 - ty0) * fz
        return (dens, temp)
    }

    @inline(__always)
    private static func sampleGridDensity(
        _ data: UnsafePointer<UInt16>, nx: Int, ny: Int, nz: Int,
        _ uvw: V3, _ lut: UnsafePointer<Float>
    ) -> Float {
        let gx = min(Float(nx - 1), max(0, uvw.x * Float(nx) - 0.5))
        let gy = min(Float(ny - 1), max(0, uvw.y * Float(ny) - 0.5))
        let gz = min(Float(nz - 1), max(0, uvw.z * Float(nz) - 0.5))
        let i0 = Int(gx), j0 = Int(gy), k0 = Int(gz)
        let i1 = min(nx - 1, i0 + 1)
        let j1 = min(ny - 1, j0 + 1)
        let k1 = min(nz - 1, k0 + 1)
        let fx = gx - Float(i0), fy = gy - Float(j0), fz = gz - Float(k0)
        let strideZ = nx * ny
        let r00 = (k0 * strideZ + j0 * nx) * 2
        let r10 = (k0 * strideZ + j1 * nx) * 2
        let r01 = (k1 * strideZ + j0 * nx) * 2
        let r11 = (k1 * strideZ + j1 * nx) * 2
        let o0 = i0 * 2, o1 = i1 * 2
        let d000 = lut[Int(data[r00 + o0])], d100 = lut[Int(data[r00 + o1])]
        let d010 = lut[Int(data[r10 + o0])], d110 = lut[Int(data[r10 + o1])]
        let d001 = lut[Int(data[r01 + o0])], d101 = lut[Int(data[r01 + o1])]
        let d011 = lut[Int(data[r11 + o0])], d111 = lut[Int(data[r11 + o1])]
        let dx00 = d000 + (d100 - d000) * fx
        let dx10 = d010 + (d110 - d010) * fx
        let dx01 = d001 + (d101 - d001) * fx
        let dx11 = d011 + (d111 - d011) * fx
        let dy0 = dx00 + (dx10 - dx00) * fy
        let dy1 = dx01 + (dx11 - dx01) * fy
        return dy0 + (dy1 - dy0) * fz
    }

    @inline(__always)
    private static func sampleDensity(
        _ vol: RenderVolume, data: UnsafePointer<UInt16>, lut: UnsafePointer<Float>,
        hasGrid: Bool, uvw: V3
    ) -> Float {
        if uvw.x < 0 || uvw.x > 1 || uvw.y < 0 || uvw.y > 1 || uvw.z < 0 || uvw.z > 1 {
            return 0
        }
        var dens: Float = 0
        if hasGrid {
            dens = max(0, sampleGridDensity(data, nx: vol.storage.gridNX, ny: vol.storage.gridNY, nz: vol.storage.gridNZ, uvw, lut))
        }
        if vol.ambientDensity > 0 {
            if vol.noiseAmount > 0 {
                let ns = vol.noiseScale
                let rawN = SmokeNoise.fbm3D(uvw.x * ns, uvw.y * ns, uvw.z * ns)
                let nt = saturate((rawN - 0.28) / 0.44)
                let n = nt * nt * (3.0 - 2.0 * nt)
                dens += vol.ambientDensity * ((1.0 - vol.noiseAmount) + vol.noiseAmount * n)
            } else {
                dens += vol.ambientDensity
            }
        }
        return dens
    }

    /// Deterministic Beer-Lambert shadow transmittance across `volumes` along `[tMin, tMax]`.
    /// Returns `1` immediately when no volumes exist or none intersect the ray segment.
    static func transmittance(
        _ volumes: [RenderVolume], origin: V3, direction: V3, tMin: Float, tMax: Float
    ) -> Float {
        guard !volumes.isEmpty && tMax > tMin else { return 1.0 }
        let clampedMax = min(tMax, 1e20)
        guard clampedMax > tMin else { return 1.0 }
        let count = min(volumes.count, SmokeVolume.maximumActiveVolumes)
        var trans: Float = 1.0
        VolumeHalf.lut.withUnsafeBufferPointer { lutBuf in
            let lut = lutBuf.baseAddress!
            let steps = Self.receiverShadowSteps
            let invSteps = 1.0 / Float(steps)
            for i in 0..<count {
                let vol = volumes[i]
                let oL = vol.worldToLocal.transformPoint(origin)
                let dL = vol.worldToLocal.transformVector(direction)
                let (tn, tf) = Self.intersectUnitBox(origin: oL, invDir: Self.safeInvDir(dL))
                let enter = max(tMin, tn)
                let exit = min(clampedMax, tf)
                guard exit > enter + 1e-5 else { continue }
                let ds = (exit - enter) * invSteps
                let densScale = vol.densityScale
                let hasGrid = vol.storage.gridNX > 1 || vol.storage.gridNY > 1 || vol.storage.gridNZ > 1 || vol.revision != 0
                var opticalDepth: Float = 0
                vol.storage.data.withUnsafeBufferPointer { dBuf in
                    let data = dBuf.baseAddress!
                    for s in 0..<steps {
                        let t = enter + (Float(s) + 0.5) * ds
                        let uvw = oL + dL * t
                        let d = Self.sampleDensity(vol, data: data, lut: lut, hasGrid: hasGrid, uvw: uvw)
                        opticalDepth += d * densScale * ds
                        if opticalDepth >= Self.receiverShadowOpticalDepthCap { break }
                    }
                }
                if opticalDepth > 0 {
                    trans *= expf(-opticalDepth)
                    if trans < Self.receiverShadowTransmittanceCutoff { break }
                }
            }
        }
        return trans
    }

    @inline(__always)
    func transmittance(origin: V3, direction: V3, tMin: Float, tMax: Float) -> Float {
        Self.transmittance(volumes, origin: origin, direction: direction, tMin: tMin, tMax: tMax)
    }

    @inline(__always)
    private static func sampleDensityAndTemp(
        _ vol: RenderVolume, data: UnsafePointer<UInt16>, lut: UnsafePointer<Float>,
        hasGrid: Bool, uvw: V3
    ) -> (density: Float, temperature: Float) {
        if uvw.x < 0 || uvw.x > 1 || uvw.y < 0 || uvw.y > 1 || uvw.z < 0 || uvw.z > 1 {
            return (0, 0)
        }
        var dens: Float = 0
        var temp: Float = 0
        if hasGrid {
            let s = sampleGrid(data, nx: vol.storage.gridNX, ny: vol.storage.gridNY, nz: vol.storage.gridNZ, uvw, lut)
            dens = s.density
            temp = s.temperature
        }
        if vol.ambientDensity > 0 {
            if vol.noiseAmount > 0 {
                let ns = vol.noiseScale
                let rawN = SmokeNoise.fbm3D(uvw.x * ns, uvw.y * ns, uvw.z * ns)
                let nt = saturate((rawN - 0.28) / 0.44)
                let n = nt * nt * (3.0 - 2.0 * nt)
                dens += vol.ambientDensity * ((1.0 - vol.noiseAmount) + vol.noiseAmount * n)
            } else {
                dens += vol.ambientDensity
            }
        }
        return (dens, temp)
    }

    /// Integrate active volumes along the camera-relative ray segment `[tMin, tMax]`.
    /// Returns `(inScatteredRadiance, transmittance)`.
    func integrate(
        origin: V3, direction: V3, tMin: Float, tMax: Float, jitter: Float
    ) -> (radiance: V3, transmittance: Float) {
        guard tMax > tMin && !volumes.isEmpty else { return (.zero, 1.0) }
        var totalRadiance = V3.zero
        var totalTrans: Float = 1.0

        // Up to 8 hit volumes sorted front-to-back by entry distance.
        var hitIndices = (0, 0, 0, 0, 0, 0, 0, 0)
        var hitEnters = (Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0))
        var hitExits = (Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0))
        var hitCount = 0

        withUnsafeMutableBytes(of: &hitIndices) { iRaw in
            withUnsafeMutableBytes(of: &hitEnters) { nRaw in
                withUnsafeMutableBytes(of: &hitExits) { xRaw in
                    let idxBuf = iRaw.bindMemory(to: Int.self)
                    let entBuf = nRaw.bindMemory(to: Float.self)
                    let extBuf = xRaw.bindMemory(to: Float.self)
                    let count = min(volumes.count, SmokeVolume.maximumActiveVolumes)
                    for i in 0..<count {
                        let vol = volumes[i]
                        let oL = vol.worldToLocal.transformPoint(origin)
                        let dL = vol.worldToLocal.transformVector(direction)
                        let (tn, tf) = Self.intersectUnitBox(origin: oL, invDir: Self.safeInvDir(dL))
                        let enter = max(tMin, tn)
                        let exit = min(tMax, tf)
                        if exit > enter + 1e-5 {
                            var pos = hitCount
                            while pos > 0 && entBuf[pos - 1] > enter {
                                idxBuf[pos] = idxBuf[pos - 1]
                                entBuf[pos] = entBuf[pos - 1]
                                extBuf[pos] = extBuf[pos - 1]
                                pos -= 1
                            }
                            idxBuf[pos] = i
                            entBuf[pos] = enter
                            extBuf[pos] = exit
                            hitCount += 1
                        }
                    }
                    guard hitCount > 0 else { return }
                    let cosTheta = dot(direction, sunDirection)
                    let hasSun = sunColor.x > 0 || sunColor.y > 0 || sunColor.z > 0
                    VolumeHalf.lut.withUnsafeBufferPointer { lutBuf in
                        let lut = lutBuf.baseAddress!
                        // Split at every boundary. Within a shared interval,
                        // combine source terms and optical depths before compositing.
                        // Otherwise whichever box sorts first hides the other.
                        var start = entBuf[0]
                        for _ in 0..<(2 * hitCount) {
                            if totalTrans < Self.transmittanceCutoff { break }
                            var end = Float.infinity
                            var active = 0
                            for h in 0..<hitCount {
                                if entBuf[h] > start { end = min(end, entBuf[h]) }
                                else if extBuf[h] > start { end = min(end, extBuf[h]); active += 1 }
                            }
                            guard end.isFinite else { break }
                            var light = V3.zero
                            var transmission: Float = 1
                            for h in 0..<hitCount where entBuf[h] <= start && extBuf[h] > start {
                                let (rad, tr) = marchVolume(
                                    volumes[idxBuf[h]], origin: origin, direction: direction,
                                    tEnter: start, tExit: end, jitter: jitter,
                                    fullSpan: hitCount > 1 ? extBuf[h] - entBuf[h] : nil,
                                    cosTheta: cosTheta, hasSun: hasSun, lut: lut
                                )
                                light += rad * (active > 1 ? Self.inverseEscape(tr) : 1)
                                transmission *= tr
                            }
                            if active > 1 { light /= Self.inverseEscape(transmission) }
                            totalRadiance += light * totalTrans
                            totalTrans *= transmission
                            start = end
                        }
                    }
                }
            }
        }
        return (totalRadiance, totalTrans)
    }

    /// Reciprocal of the mean transmittance of a homogeneous emitting slab.
    /// Converts its integrated radiance to source power for medium mixing.
    private static func inverseEscape(_ trans: Float) -> Float {
        trans > 0.9999 ? 1 : -logf(max(1e-8, trans)) / (1 - trans)
    }

    private func marchVolume(
        _ vol: RenderVolume, origin: V3, direction: V3,
        tEnter: Float, tExit: Float, jitter: Float, fullSpan: Float?,
        cosTheta: Float, hasSun: Bool, lut: UnsafePointer<Float>
    ) -> (V3, Float) {
        let oL = vol.worldToLocal.transformPoint(origin)
        let dL = vol.worldToLocal.transformVector(direction)
        let gridSize = V3(Float(vol.nx), Float(vol.ny), Float(vol.nz))
        let voxelRate = max(1e-5, length(dL * gridSize))
        let span = tExit - tEnter
        var ds = vol.stepSize / voxelRate
        var steps = Int(ceilf(span / max(1e-5, ds)))
        // Share the original per-domain cap across all split intervals.
        let fullSteps = fullSpan != nil
        let budget = fullSpan.map { max(1, Int(Float(vol.marchStepLimit) * span / $0)) } ?? vol.marchStepLimit
        if steps > budget {
            steps = budget
            ds = span / Float(steps)
        }
        guard steps > 0 else { return (.zero, 1.0) }
        if fullSteps { ds = span / Float(steps) }

        let phaseSun0 = Self.henyeyGreenstein(cosTheta, g: vol.anisotropy)
        let phaseSun1 = Self.henyeyGreenstein(cosTheta, g: vol.anisotropy * 0.35)
        let phaseSun2 = Self.invFourPi
        let sunLocalDir = vol.worldToLocal.transformVector(sunDirection)
        let sunInvDir = Self.safeInvDir(sunLocalDir)
        let hasGrid = vol.storage.gridNX > 1 || vol.storage.gridNY > 1 || vol.storage.gridNZ > 1 || vol.revision != 0
        let densScale = vol.densityScale
        let albedo = vol.color

        var accum = V3.zero
        var trans: Float = 1.0
        var t = tEnter + min(0.999, max(0.0, jitter)) * ds

        vol.storage.data.withUnsafeBufferPointer { dBuf in
            let data = dBuf.baseAddress!
            for _ in 0..<steps {
                if t >= tExit || trans < Self.transmittanceCutoff { break }
                let stepLen = fullSteps ? ds : min(ds, tExit - t)
                let uvw = oL + dL * t
                let (dens, temp) = Self.sampleDensityAndTemp(vol, data: data, lut: lut, hasGrid: hasGrid, uvw: uvw)
                let sigmaT = dens * densScale
                let hasEmit = vol.emissionStrength > 0 && temp > 0.04
                if sigmaT > 1e-4 || hasEmit {
                    var inScatter = V3.zero
                    if sigmaT > 1e-4 {
                        // Ambient sky gradient with soft upward self-occlusion.
                        let upSample = Self.sampleDensityAndTemp(vol, data: data, lut: lut, hasGrid: hasGrid,
                                                                 uvw: V3(uvw.x, uvw.y + 0.09, uvw.z)).density
                        let skyAO = expf(-upSample * densScale * 0.22)
                        let hGrad = saturate(uvw.y * 0.7 + 0.3)
                        let ambient = mix(skyDown, skyUp, hGrad) * (skyAO * 0.75)
                        inScatter += ambient

                        // Direct sun multi-octave scattering with short shadow march.
                        if hasSun {
                            let (_, sFar) = Self.intersectUnitBox(origin: uvw, invDir: sunInvDir)
                            let sSpan = max(0, sFar)
                            var opticalDepth: Float = 0
                            if sSpan > 1e-4 {
                                let baseStep = sSpan / Float(Self.shadowSteps)
                                for s in 0..<Self.shadowSteps {
                                    let frac = (Float(s) + 0.5) / Float(Self.shadowSteps)
                                    let st = sSpan * frac * frac
                                    let wStep = baseStep * (2.0 * frac)
                                    let suvw = uvw + sunLocalDir * st
                                    let sd = Self.sampleDensityAndTemp(vol, data: data, lut: lut, hasGrid: hasGrid, uvw: suvw).density
                                    opticalDepth += sd * densScale * wStep
                                }
                            }
                            let ms0 = expf(-opticalDepth) * phaseSun0
                            let ms1 = 0.55 * expf(-opticalDepth * 0.30) * phaseSun1
                            let ms2 = 0.35 * expf(-opticalDepth * 0.08) * phaseSun2
                            let scatter = (V3(repeating: ms0) + albedo * ms1 + albedo * albedo * ms2) * 3.5
                            inScatter += sunColor * scatter
                        }

                        // Nearest active local point lights (no shadow march for speed).
                        if !lights.isEmpty {
                            let worldP = origin + direction * t
                            for l in lights {
                                let delta = l.position - worldP
                                let d2 = dot(delta, delta)
                                let fade = 1.0 - saturate(d2 * l.invRadiusSq)
                                guard fade > 0 && d2 > 1e-10 else { continue }
                                let dist = d2.squareRoot()
                                let lDir = delta / dist
                                let lPhase = Self.henyeyGreenstein(dot(direction, lDir), g: vol.anisotropy * 0.5)
                                let atten = fade * fade / max(0.04, d2)
                                inScatter += l.power * (atten * lPhase)
                            }
                        }
                    }

                    let emit = hasEmit
                        ? Self.blackbodyEmission(temp: temp, minK: vol.minKelvin, maxK: vol.maxKelvin,
                                                 strength: vol.emissionStrength, tint: vol.blackbodyTint)
                        : .zero

                    let stepT = expf(-sigmaT * stepLen)
                    let integ = sigmaT > 1e-5 ? (1.0 - stepT) / sigmaT : stepLen
                    let contrib = albedo * (sigmaT * inScatter) + emit
                    accum += contrib * (trans * integ)
                    trans *= stepT
                }
                t += ds
            }
        }
        return (accum, trans)
    }

    @inline(__always)
    private static func interleavedGradientNoise(_ x: Int, _ y: Int) -> Float {
        let v = Float(x) * 0.06711056 + Float(y) * 0.00583715
        let f = v - floorf(v)
        let r = 52.9829189 * f
        return r - floorf(r)
    }

    /// Composite volumes over a `SoftwareRenderer` HDR buffer, clamping each ray to `opaqueInvZ`.
    func composite(
        into pixels: inout [V3], opaqueInvZ: UnsafePointer<Float>,
        width: Int, height: Int,
        forward: V3, right: V3, up: V3,
        extent: V2, near: Float, far: Float, orthographic: Bool = false
    ) {
        guard !volumes.isEmpty && width > 0 && height > 0 else { return }
        let wf = Float(width), hf = Float(height)
        nonisolated(unsafe) let zPtr = opaqueInvZ
        let selfCopy = self
        let rowBlock = 16
        let blocks = (height + rowBlock - 1) / rowBlock
        pixels.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let out = buf.baseAddress!
            let run: @Sendable (Int) -> Void = { b in
                let y0 = b * rowBlock
                let y1 = min(height, y0 + rowBlock)
                for y in y0..<y1 {
                    let sy = (1.0 - (2.0 * Float(y) + 1.0) / hf) * extent.y
                    let row = orthographic ? up * sy : forward + up * sy
                    let rowBase = y * width
                    for x in 0..<width {
                        let sx = ((2.0 * Float(x) + 1.0) / wf - 1.0) * extent.x
                        let ray = row + right * sx
                        let rayLen: Float = orthographic ? 1 : length(ray)
                        let dir = orthographic ? forward : ray / rayLen
                        let idx = rowBase + x
                        let invZ = zPtr[idx]
                        let tMin = near * rayLen
                        let tMax = invZ > 0 ? (rayLen / invZ) : (far * rayLen)
                        let jitter = Self.interleavedGradientNoise(x, y)
                        let (scatter, trans) = selfCopy.integrate(
                            origin: orthographic ? ray : .zero, direction: dir, tMin: tMin, tMax: tMax, jitter: jitter
                        )
                        if trans < 1.0 || scatter != .zero {
                            out[idx] = out[idx] * trans + scatter
                        }
                    }
                }
            }
            #if canImport(Dispatch)
            if blocks > 1 {
                DispatchQueue.concurrentPerform(iterations: blocks, execute: run)
            } else {
                for b in 0..<blocks { run(b) }
            }
            #else
            for b in 0..<blocks { run(b) }
            #endif
        }
    }
}
