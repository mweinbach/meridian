import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

extension SceneEffects {
    /// Match the Metal camera pass before the depth-of-field gather. Use the
    /// closer gradient at a silhouette to avoid treating the sky as a surface.
    static func finish(_ pixels: [V3], depth: UnsafeBufferPointer<Float>, width: Int, height: Int,
                       params: V4, orthographic: Bool = false) -> [V3] {
        let extent = V2(Float(width), Float(height))
        return [V3](unsafeUninitializedCapacity: pixels.count) { buffer, count in
            nonisolated(unsafe) let destination = buffer.baseAddress!
            nonisolated(unsafe) let zBuffer = depth.baseAddress!
            let row: @Sendable (Int) -> Void = { y in
                for x in 0..<width {
                    let i = y * width + x
                    let point = V2(Float(x), Float(y)) + 0.5 - extent * 0.5
                    let z = abs(zBuffer[i])
                    var color = pixels[i]
                    if params.y > 0, z < 60, z > 0.0001 {
                        func delta(_ dx: Int, _ dy: Int) -> V3 {
                            let u = max(0, min(width - 1, x + dx)), v = max(0, min(height - 1, y + dy))
                            let w = abs(zBuffer[v * width + u]), diff = w - z
                            let offset = V2(Float(u - x), Float(v - y))
                            let xy = (orthographic ? offset : point * diff + offset * w) / params.x
                            return V3(xy.x, xy.y, diff)
                        }
                        func tangent(_ a: V3, _ b: V3) -> V3 {
                            if abs(a.z + b.z) < 0.0022 * z { return b - a }
                            return abs(a.z) < abs(b.z) ? -a : b
                        }
                        let span = max(1, min(12, Int((params.x / 480).rounded(.toNearestOrEven))))
                        let h = tangent(delta(-span, 0), delta(span, 0))
                        let v = tangent(delta(0, -span), delta(0, span))
                        let n = normalized(cross(v, h))
                        let radius = max(3, min(144, 0.156 * params.x / (orthographic ? 1 : z)))
                        var occlusion: Float = 0
                        for tap in LensFilter.disk {
                            let offset = tap * (2.8 + radius * (tap * tap).sum())
                            let d = delta(Int(offset.x.rounded()), Int(offset.y.rounded()))
                            let d2 = dot(d, d)
                            let facing = saturate(dot(n, d) / max(1e-9, d2).squareRoot() - 0.105)
                            occlusion += facing * saturate(1 - 34 * d2)
                        }
                        let weight: Float = zBuffer[i] < 0 ? 0.56 : 1
                        color *= exp2f(-params.y * 0.161 * occlusion * weight * (1 - softwareSmooth(22, 60, z)))
                    }
                    let uv = point * 2 / extent
                    let edge = max(0, (uv * uv).sum() - 0.085)
                    color *= exp2f(-params.z * edge * edge)
                    let luma = dot(color, V3(0.2126, 0.7152, 0.0722))
                    color = mix(V3(repeating: luma), color, params.w)
                    destination.advanced(by: i).initialize(to: V3(max(0, color.x), max(0, color.y), max(0, color.z)))
                }
            }
            #if canImport(Dispatch)
            DispatchQueue.concurrentPerform(iterations: height, execute: row)
            #else
            for y in 0..<height { row(y) }
            #endif
            count = pixels.count
        }
    }

    @inline(__always) private static func gtaoIGN(_ x: Float, _ y: Float) -> Float {
        let inner: Float = x * 0.06711056 + y * 0.00583715
        let f0: Float = inner - floorf(inner)
        let outer: Float = 52.9829189 * f0
        return outer - floorf(outer)
    }

    @inline(__always) private static func gtaoArc(_ h: Float, _ gamma: Float, _ cosG: Float, _ sinG: Float) -> Float {
        0.25 * (-cosf(2 * h - gamma) + cosG + 2 * h * sinG)
    }

    /// Deterministic horizon-based GTAO matching `MetalAO` (`gtaoTrace` + optional
    /// depth-aware separable bilateral blur). Called only when `settings.enabled`.
    static func applyGTAO(_ pixels: [V3], depth: UnsafeBufferPointer<Float>, width: Int, height: Int,
                          fovY: Float, orthographicHeight: Float? = nil, settings: AmbientOcclusionSettings) -> [V3] {
        guard settings.enabled, settings.strength > 0, width > 0, height > 0 else { return pixels }
        let count = width * height
        let parallel = orthographicHeight != nil
        let focal = Float(height) / (orthographicHeight ?? (2 * tanf(fovY * 0.5)))
        let halfW: Float = Float(width) * 0.5
        let halfH: Float = Float(height) * 0.5
        let radius = settings.radius
        let strength = settings.strength
        let bias = settings.bias
        let directions = settings.directions
        let steps = settings.steps
        let falloff = settings.falloff
        let invRadius: Float = 1 / radius
        let pi: Float = .pi
        let halfPi: Float = .pi * 0.5
        let span = max(1, min(12, Int((focal / 480).rounded(.toNearestOrEven))))

        nonisolated(unsafe) let zPtr = depth.baseAddress!
        var rawAO = [Float](repeating: 1, count: count)
        rawAO.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let dst = buf.baseAddress!
            let traceRow: @Sendable (Int) -> Void = { y in
                let fy = Float(y)
                let cy: Float = fy + 0.5 - halfH
                let row = y * width
                for x in 0..<width {
                    let i = row + x
                    let signedZ = zPtr[i]
                    let z = abs(signedZ)
                    if z <= 0.0001 || z >= 65000 { dst[i] = 1; continue }
                    let fx = Float(x)
                    let cx: Float = fx + 0.5 - halfW
                    let vx: Float = -(cx * (z / focal))
                    let vy: Float = -(cy * (z / focal))
                    let vz: Float = -z
                    let vInvLen: Float = 1 / max(1e-20, vx * vx + vy * vy + vz * vz).squareRoot()
                    let viewDir = parallel ? V3(0, 0, -1) : V3(vx * vInvLen, vy * vInvLen, vz * vInvLen)

                    func delta(_ dx: Int, _ dy: Int) -> V3 {
                        let qx = max(0, min(width - 1, x + dx))
                        let qy = max(0, min(height - 1, y + dy))
                        let qz = abs(zPtr[qy * width + qx])
                        let diff: Float = qz - z
                        let ddx: Float = (parallel ? Float(qx - x) : cx * diff + Float(qx - x) * qz) / focal
                        let ddy: Float = (parallel ? Float(qy - y) : cy * diff + Float(qy - y) * qz) / focal
                        return V3(ddx, ddy, diff)
                    }
                    func tangent(_ a: V3, _ b: V3, _ eps: Float) -> V3 {
                        if abs(a.z + b.z) < eps { return b - a }
                        return abs(a.z) < abs(b.z) ? -a : b
                    }
                    let band: Float = 0.0022 * z
                    let th = tangent(delta(-span, 0), delta(span, 0), band)
                    let tv = tangent(delta(0, -span), delta(0, span), band)
                    let rawN = cross(tv, th)
                    let nLen2 = dot(rawN, rawN)
                    var n = nLen2 > 1e-12 ? rawN * (1 / nLen2.squareRoot()) : V3(0, 0, -1)
                    if dot(n, viewDir) < 0 { n = -n }

                    let noiseSpatial = gtaoIGN(fx, fy)
                    let noiseOffset = gtaoIGN(fx + 7, fy + 13)
                    let screenRadius: Float = max(2, min(256, radius * focal / (parallel ? 1 : z)))
                    let stepPx: Float = screenRadius / Float(steps)
                    var visSum: Float = 0
                    var unoccSum: Float = 0

                    for slice in 0..<directions {
                        let phi: Float = (Float(slice) + noiseSpatial) * (pi / Float(directions))
                        let ox = cosf(phi), oy = sinf(phi)
                        let dirVec = V3(ox, oy, 0)
                        let projV = viewDir * dot(dirVec, viewDir)
                        var ortho = dirVec - projV
                        let oLen = dot(ortho, ortho).squareRoot()
                        ortho = oLen > 1e-6 ? ortho * (1 / oLen) : V3(1, 0, 0)
                        let axisRaw = cross(ortho, viewDir)
                        let aLen = max(1e-12, dot(axisRaw, axisRaw).squareRoot())
                        let axis = axisRaw * (1 / aLen)
                        let projN = n - axis * dot(n, axis)
                        let pLen = dot(projN, projN).squareRoot()
                        if pLen < 1e-5 { continue }

                        let cosGamma = max(-1, min(1, dot(projN, viewDir) / pLen))
                        let sign: Float = dot(projN, ortho) >= 0 ? 1 : -1
                        let gamma: Float = sign * acosf(cosGamma)
                        let cosG = cosf(gamma), sinG = sinf(gamma)
                        let baseCos1 = cosf(max(0, min(pi, gamma + halfPi)))
                        let baseCos2 = cosf(max(0, min(pi, -gamma + halfPi)))
                        var maxCos1 = baseCos1
                        var maxCos2 = baseCos2

                        for s in 0..<steps {
                            let sDist: Float = max(1, (Float(s) + 0.1 + 0.8 * noiseOffset) * stepPx)
                            let dx = Int((ox * sDist).rounded(.toNearestOrEven))
                            let dy = Int((oy * sDist).rounded(.toNearestOrEven))
                            if dx == 0 && dy == 0 { continue }
                            let q1x = max(0, min(width - 1, x + dx))
                            let q1y = max(0, min(height - 1, y + dy))
                            let qz1 = abs(zPtr[q1y * width + q1x])
                            if qz1 > 0.0001 && qz1 < 65000 {
                                let d1x: Float = (parallel ? Float(q1x - x) : (Float(q1x) + 0.5 - halfW) * qz1 - cx * z) / focal
                                let d1y: Float = (parallel ? Float(q1y - y) : (Float(q1y) + 0.5 - halfH) * qz1 - cy * z) / focal
                                let d1z: Float = qz1 - z
                                let d2: Float = d1x * d1x + d1y * d1y + d1z * d1z
                                if d2 > 1e-10 {
                                    let dist = d2.squareRoot()
                                    let t = dist * invRadius
                                    let elev: Float = d1x * n.x + d1y * n.y + d1z * n.z
                                    if t < 1 && elev > 1e-4 * dist {
                                        let w = saturate(1 - powf(t, falloff))
                                        let cosH: Float = (d1x * viewDir.x + d1y * viewDir.y + d1z * viewDir.z) / dist - bias
                                        let eff: Float = baseCos1 + (cosH - baseCos1) * w
                                        if eff > maxCos1 { maxCos1 = eff }
                                    }
                                }
                            }
                            let q2x = max(0, min(width - 1, x - dx))
                            let q2y = max(0, min(height - 1, y - dy))
                            let qz2 = abs(zPtr[q2y * width + q2x])
                            if qz2 > 0.0001 && qz2 < 65000 {
                                let d2x: Float = (parallel ? Float(q2x - x) : (Float(q2x) + 0.5 - halfW) * qz2 - cx * z) / focal
                                let d2y: Float = (parallel ? Float(q2y - y) : (Float(q2y) + 0.5 - halfH) * qz2 - cy * z) / focal
                                let d2z: Float = qz2 - z
                                let d2: Float = d2x * d2x + d2y * d2y + d2z * d2z
                                if d2 > 1e-10 {
                                    let dist = d2.squareRoot()
                                    let t = dist * invRadius
                                    let elev: Float = d2x * n.x + d2y * n.y + d2z * n.z
                                    if t < 1 && elev > 1e-4 * dist {
                                        let w = saturate(1 - powf(t, falloff))
                                        let cosH: Float = (d2x * viewDir.x + d2y * viewDir.y + d2z * viewDir.z) / dist - bias
                                        let eff: Float = baseCos2 + (cosH - baseCos2) * w
                                        if eff > maxCos2 { maxCos2 = eff }
                                    }
                                }
                            }
                        }

                        let h1: Float = gamma + min(acosf(max(-1, min(1, maxCos1))) - gamma, halfPi)
                        let h2: Float = gamma + max(-acosf(max(-1, min(1, maxCos2))) - gamma, -halfPi)
                        let arc: Float = gtaoArc(h1, gamma, cosG, sinG) + gtaoArc(h2, gamma, cosG, sinG)
                        let unocc: Float = cosG + gamma * sinG
                        visSum += pLen * arc
                        unoccSum += pLen * unocc
                    }

                    var ao: Float = unoccSum > 1e-5 ? saturate(visSum / unoccSum) : 1
                    if signedZ < 0 { ao = 1 + (ao - 1) * 0.56 }
                    dst[i] = ao > 0 ? powf(ao, strength) : 0
                }
            }
            #if canImport(Dispatch)
            DispatchQueue.concurrentPerform(iterations: height, execute: traceRow)
            #else
            for y in 0..<height { traceRow(y) }
            #endif
        }

        if settings.bilateral {
            let srcAO = rawAO
            var tempAO = [Float](repeating: 1, count: count)
            let spatialWeights: [Float] = (-3...3).map { k in expf(-Float(k * k) * (1.0 / 4.5)) }
            func blurPass(_ input: [Float], vertical: Bool, into output: inout [Float]) {
                input.withUnsafeBufferPointer { inBuf in
                    output.withUnsafeMutableBufferPointer { outBuf in
                        nonisolated(unsafe) let src = inBuf.baseAddress!
                        nonisolated(unsafe) let dst = outBuf.baseAddress!
                        let runRow: @Sendable (Int) -> Void = { y in
                            let row = y * width
                            for x in 0..<width {
                                let i = row + x
                                let z = abs(zPtr[i])
                                if z <= 0.0001 || z >= 65000 { dst[i] = 1; continue }
                                let depthScale: Float = 1 / max(0.03 * z, 1e-4)
                                var sum = src[i]
                                var wSum: Float = 1
                                for k in -3...3 where k != 0 {
                                    let qx = vertical ? x : max(0, min(width - 1, x + k))
                                    let qy = vertical ? max(0, min(height - 1, y + k)) : y
                                    let qi = qy * width + qx
                                    let qz = abs(zPtr[qi])
                                    if qz <= 0.0001 || qz >= 65000 { continue }
                                    let w = spatialWeights[k + 3] * expf(-abs(qz - z) * depthScale)
                                    sum += src[qi] * w
                                    wSum += w
                                }
                                dst[i] = saturate(sum / wSum)
                            }
                        }
                        #if canImport(Dispatch)
                        DispatchQueue.concurrentPerform(iterations: height, execute: runRow)
                        #else
                        for y in 0..<height { runRow(y) }
                        #endif
                    }
                }
            }
            blurPass(srcAO, vertical: false, into: &tempAO)
            blurPass(tempAO, vertical: true, into: &rawAO)
        }

        let finalAO = rawAO
        return [V3](unsafeUninitializedCapacity: count) { buf, initialized in
            nonisolated(unsafe) let dst = buf.baseAddress!
            let applyRow: @Sendable (Int) -> Void = { y in
                let row = y * width
                for x in 0..<width {
                    let i = row + x
                    dst.advanced(by: i).initialize(to: pixels[i] * finalAO[i])
                }
            }
            #if canImport(Dispatch)
            DispatchQueue.concurrentPerform(iterations: height, execute: applyRow)
            #else
            for y in 0..<height { applyRow(y) }
            #endif
            initialized = count
        }
    }
}
