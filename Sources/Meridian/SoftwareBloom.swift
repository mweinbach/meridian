import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Scene-linear HDR post-process matching Metal's `MetalPost` (`highlights`,
/// four `scatter` tent levels, linear-RGB `antialias`, and weighted `composite`
/// addition before display mapping). Pure Foundation with deterministic per-row
/// parallelism.
enum SoftwareBloom {
    private struct Level: Sendable {
        let width, height: Int
        let pixels: [V3]
    }

    private struct Tap: Sendable {
        let i0, i1: Int
        let t: Float

        init(uv: Float, size: Int) {
            let p = uv * Float(size) - 0.5
            let clamped = max(0, min(Float(size - 1), p))
            let a = Int(clamped)
            i0 = a
            i1 = min(a + 1, size - 1)
            t = clamped - Float(a)
        }
    }

    private struct TentTap: Sendable {
        let lo, mid, hi: Tap
    }

    private static let weights: (Float, Float, Float, Float) = (0.027, 0.023, 0.018, 0.012)
    private static let halfMax: Float = 65504

    @inline(__always)
    private static func bloomLight(_ color: V3) -> V3 {
        let r = color.x > 0 ? min(halfMax, color.x) : 0
        let g = color.y > 0 ? min(halfMax, color.y) : 0
        let b = color.z > 0 ? min(halfMax, color.z) : 0
        let peak = max(r, max(g, b))
        guard peak > 1 else { return .zero }
        let knee = min(1.4, peak - 1)
        let light = max(knee * knee / 2.8, peak - 1.7)
        let gain = light / (peak * (1 + light / 96))
        return V3(r * gain, g * gain, b * gain)
    }

    @inline(__always)
    private static func bilinear(_ r0: UnsafePointer<V3>, _ r1: UnsafePointer<V3>,
                                 _ fy: Float, _ tx: Tap) -> V3 {
        let a = mix(r0[tx.i0], r0[tx.i1], tx.t)
        let b = mix(r1[tx.i0], r1[tx.i1], tx.t)
        return mix(a, b, fy)
    }

    private static func parallel(_ count: Int, body: @Sendable (Int) -> Void) {
        #if canImport(Dispatch)
        if count > 1 {
            DispatchQueue.concurrentPerform(iterations: count, execute: body)
            return
        }
        #endif
        for i in 0..<count { body(i) }
    }

    private static func extract(_ pixels: [V3], width: Int, height: Int) -> (level: Level, lit: Bool) {
        let scale = max(2, (max(width, height) + 2047) / 2048)
        let w = (width + scale - 1) / scale
        let h = (height + scale - 1) / scale
        let exactTwo = width == w * 2 && height == h * 2
        var rowLit = [Bool](repeating: false, count: h)
        let out = [V3](unsafeUninitializedCapacity: w * h) { buffer, count in
            pixels.withUnsafeBufferPointer { source in
                rowLit.withUnsafeMutableBufferPointer { flags in
                    nonisolated(unsafe) let src = source.baseAddress!
                    nonisolated(unsafe) let dst = buffer.baseAddress!
                    nonisolated(unsafe) let lit = flags.baseAddress!
                    if exactTwo {
                        parallel(h) { y in
                            let r0 = src + (y * 2) * width
                            let r1 = r0 + width
                            let outRow = dst + y * w
                            var any = false
                            for x in 0..<w {
                                let sx = x * 2
                                let p00 = r0[sx], p10 = r0[sx + 1], p01 = r1[sx], p11 = r1[sx + 1]
                                let sum = bloomLight(p00) + bloomLight(p10) + bloomLight(p01) + bloomLight(p11)
                                if sum != .zero { any = true }
                                outRow.advanced(by: x).initialize(to: sum * 0.25)
                            }
                            lit[y] = any
                        }
                    } else {
                        let rx = Float(width) / Float(w), ry = Float(height) / Float(h)
                        let invArea = 1 / (rx * ry)
                        parallel(h) { y in
                            let loY = Float(y) * ry, hiY = loY + ry
                            let y0 = Int(loY), y1 = min(Int(ceilf(hiY)), height)
                            let outRow = dst + y * w
                            var any = false
                            for x in 0..<w {
                                let loX = Float(x) * rx, hiX = loX + rx
                                let x0 = Int(loX), x1 = min(Int(ceilf(hiX)), width)
                                var sum = V3.zero
                                for sy in y0..<y1 {
                                    let fy = Float(sy)
                                    let wy = min(fy + 1, hiY) - max(fy, loY)
                                    let row = src + sy * width
                                    for sx in x0..<x1 {
                                        let fx = Float(sx)
                                        let wx = min(fx + 1, hiX) - max(fx, loX)
                                        let c = bloomLight(row[sx])
                                        if c != .zero { sum += c * (wx * wy) }
                                    }
                                }
                                if sum != .zero { any = true }
                                outRow.advanced(by: x).initialize(to: sum * invArea)
                            }
                            lit[y] = any
                        }
                    }
                }
            }
            count = w * h
        }
        return (Level(width: w, height: h, pixels: out), rowLit.contains(true))
    }

    private static func scatter(_ input: Level, toWidth w: Int, height h: Int) -> Level {
        let sw = input.width, sh = input.height
        let dx: Float = 1.35 / Float(sw), dy: Float = 1.35 / Float(sh)
        let xTaps = (0..<w).map { x -> TentTap in
            let u = (Float(x) + 0.5) / Float(w)
            return TentTap(lo: Tap(uv: u - dx, size: sw), mid: Tap(uv: u, size: sw), hi: Tap(uv: u + dx, size: sw))
        }
        let yTaps = (0..<h).map { y -> TentTap in
            let v = (Float(y) + 0.5) / Float(h)
            return TentTap(lo: Tap(uv: v - dy, size: sh), mid: Tap(uv: v, size: sh), hi: Tap(uv: v + dy, size: sh))
        }
        let out = [V3](unsafeUninitializedCapacity: w * h) { buffer, count in
            input.pixels.withUnsafeBufferPointer { source in
                xTaps.withUnsafeBufferPointer { xs in
                    yTaps.withUnsafeBufferPointer { ys in
                        nonisolated(unsafe) let src = source.baseAddress!
                        nonisolated(unsafe) let dst = buffer.baseAddress!
                        nonisolated(unsafe) let tx = xs.baseAddress!
                        nonisolated(unsafe) let ty = ys.baseAddress!
                        parallel(h) { y in
                            let yt = ty[y]
                            let ul0 = src + yt.lo.i0 * sw, ul1 = src + yt.lo.i1 * sw, fl = yt.lo.t
                            let um0 = src + yt.mid.i0 * sw, um1 = src + yt.mid.i1 * sw, fm = yt.mid.t
                            let uh0 = src + yt.hi.i0 * sw, uh1 = src + yt.hi.i1 * sw, fh = yt.hi.t
                            let outRow = dst + y * w
                            for x in 0..<w {
                                let xt = tx[x]
                                let top = bilinear(ul0, ul1, fl, xt.lo)
                                    + bilinear(ul0, ul1, fl, xt.mid) * 2
                                    + bilinear(ul0, ul1, fl, xt.hi)
                                let mid = bilinear(um0, um1, fm, xt.lo) * 2
                                    + bilinear(um0, um1, fm, xt.mid) * 4
                                    + bilinear(um0, um1, fm, xt.hi) * 2
                                let bot = bilinear(uh0, uh1, fh, xt.lo)
                                    + bilinear(uh0, uh1, fh, xt.mid) * 2
                                    + bilinear(uh0, uh1, fh, xt.hi)
                                outRow.advanced(by: x).initialize(to: (top + mid + bot) * 0.0625)
                            }
                        }
                    }
                }
            }
            count = w * h
        }
        return Level(width: w, height: h, pixels: out)
    }

    @inline(__always)
    private static func postLuma(_ color: V3) -> Float {
        let y = max(0, color.x * 0.213 + color.y * 0.715 + color.z * 0.072)
        return (y / (1 + y)).squareRoot()
    }

    @inline(__always)
    private static func sample(_ src: UnsafePointer<V3>, width: Int, height: Int, u: Float, v: Float) -> V3 {
        let px = max(0, min(Float(width - 1), u * Float(width) - 0.5))
        let py = max(0, min(Float(height - 1), v * Float(height) - 0.5))
        let x0 = Int(px), x1 = min(x0 + 1, width - 1)
        let y0 = Int(py), y1 = min(y0 + 1, height - 1)
        let fx = px - Float(x0), fy = py - Float(y0)
        let r0 = src + y0 * width, r1 = src + y1 * width
        return mix(mix(r0[x0], r0[x1], fx), mix(r1[x0], r1[x1], fx), fy)
    }

    /// Perceptual-space edge detector with linear-RGB reconstruction, matching
    /// `antialias` in `MetalPostShaders.swift`.
    @inline(__always)
    private static func antialias(_ src: UnsafePointer<V3>, width: Int, height: Int,
                                  invW: Float, invH: Float, x: Int, y: Int) -> V3 {
        let row = src + y * width
        let center = row[x]
        let m = postLuma(center)
        let xm = max(0, x - 1), xp = min(width - 1, x + 1)
        let ym = max(0, y - 1), yp = min(height - 1, y + 1)
        let rowM = src + ym * width, rowP = src + yp * width
        let n = postLuma(rowM[x]), s = postLuma(rowP[x])
        let w = postLuma(row[xm]), e = postLuma(row[xp])
        let high = max(m, max(max(n, s), max(w, e)))
        let low = min(m, min(min(n, s), min(w, e)))
        let contrast = high - low
        if contrast < max(0.032, high * 0.125) { return center }

        let nw = postLuma(rowM[xm]), ne = postLuma(rowM[xp])
        let sw = postLuma(rowP[xm]), se = postLuma(rowP[xp])
        let h = abs(nw + sw - 2 * w) + 2 * abs(n + s - 2 * m) + abs(ne + se - 2 * e)
        let v = abs(nw + ne - 2 * n) + 2 * abs(w + e - 2 * m) + abs(sw + se - 2 * s)
        let horizontal = h >= v
        let tx = horizontal ? invW : 0, ty = horizontal ? 0 : invH
        var nx = horizontal ? 0 : invW, ny = horizontal ? invH : 0
        let a = horizontal ? n : w
        var b = horizontal ? s : e
        if abs(a - m) > abs(b - m) {
            nx = -nx; ny = -ny
            b = a
        }
        let u = (Float(x) + 0.5) * invW, vc = (Float(y) + 0.5) * invH
        let ox = u + 0.5 * nx, oy = vc + 0.5 * ny
        let boundary = postLuma(sample(src, width: width, height: height, u: ox, v: oy))
        let threshold = 0.5 * min(abs(m - boundary), abs(b - boundary))
        var left: Float = 1, right: Float = 1, dl: Float = 0, dr: Float = 0
        for i in 0..<4 {
            if abs(dl) < threshold {
                dl = postLuma(sample(src, width: width, height: height, u: ox - left * tx, v: oy - left * ty)) - boundary
            }
            if abs(dr) < threshold {
                dr = postLuma(sample(src, width: width, height: height, u: ox + right * tx, v: oy + right * ty)) - boundary
            }
            if abs(dl) >= threshold && abs(dr) >= threshold { break }
            let stepSize: Float = i == 0 ? 1.5 : (i == 1 ? 2.0 : 4.0)
            if abs(dl) < threshold { left += stepSize }
            if abs(dr) < threshold { right += stepSize }
        }
        let delta = left < right ? dl : dr
        var shift: Float = (delta * (m - boundary) < 0) ? 0.5 - min(left, right) / (left + right) : 0
        let mean = (2 * (n + s + w + e) + nw + ne + sw + se) / 12
        let subpixel = softwareSmooth(0.32, 1.0, abs(mean - m) / contrast)
        shift = max(shift, 0.38 * subpixel * subpixel)
        return sample(src, width: width, height: height, u: u + nx * shift, v: vc + ny * shift)
    }

    static func apply(_ pixels: inout [V3], width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        // Extract highlights from the unfiltered image so subpixel glints still feed the halo.
        let (base, lit) = extract(pixels, width: width, height: height)
        let invW = 1 / Float(width), invH = 1 / Float(height)
        let cap = V3(repeating: halfMax)
        guard lit else {
            let out = [V3](unsafeUninitializedCapacity: width * height) { buffer, count in
                pixels.withUnsafeBufferPointer { source in
                    nonisolated(unsafe) let src = source.baseAddress!
                    nonisolated(unsafe) let dst = buffer.baseAddress!
                    parallel(height) { y in
                        let row = dst + y * width
                        for x in 0..<width {
                            let c = antialias(src, width: width, height: height, invW: invW, invH: invH, x: x, y: y)
                            row.advanced(by: x).initialize(to: pointwiseMin(c, cap))
                        }
                    }
                }
                count = width * height
            }
            pixels = out
            return
        }
        var pyramid = [Level]()
        pyramid.reserveCapacity(5)
        pyramid.append(base)
        var lw = base.width, lh = base.height
        for _ in 1...4 {
            if lw == 1 && lh == 1 { break }
            let nw = (lw + 1) / 2, nh = (lh + 1) / 2
            pyramid.append(scatter(pyramid[pyramid.count - 1], toWidth: nw, height: nh))
            lw = nw; lh = nh
        }
        let l1 = pyramid[min(1, pyramid.count - 1)]
        let l2 = pyramid[min(2, pyramid.count - 1)]
        let l3 = pyramid[min(3, pyramid.count - 1)]
        let l4 = pyramid[min(4, pyramid.count - 1)]
        func axisTaps(_ dstSize: Int, _ srcSize: Int) -> [Tap] {
            (0..<dstSize).map { Tap(uv: (Float($0) + 0.5) / Float(dstSize), size: srcSize) }
        }
        let x1 = axisTaps(width, l1.width), y1 = axisTaps(height, l1.height)
        let x2 = axisTaps(width, l2.width), y2 = axisTaps(height, l2.height)
        let x3 = axisTaps(width, l3.width), y3 = axisTaps(height, l3.height)
        let x4 = axisTaps(width, l4.width), y4 = axisTaps(height, l4.height)
        let w1 = weights.0, w2 = weights.1, w3 = weights.2, w4 = weights.3
        let out = [V3](unsafeUninitializedCapacity: width * height) { buffer, count in
            pixels.withUnsafeBufferPointer { source in
                nonisolated(unsafe) let src = source.baseAddress!
                nonisolated(unsafe) let dst = buffer.baseAddress!
                l1.pixels.withUnsafeBufferPointer { b1 in
                    l2.pixels.withUnsafeBufferPointer { b2 in
                        l3.pixels.withUnsafeBufferPointer { b3 in
                            l4.pixels.withUnsafeBufferPointer { b4 in
                                nonisolated(unsafe) let p1 = b1.baseAddress!, p2 = b2.baseAddress!
                                nonisolated(unsafe) let p3 = b3.baseAddress!, p4 = b4.baseAddress!
                                let sw1 = l1.width, sw2 = l2.width, sw3 = l3.width, sw4 = l4.width
                                parallel(height) { y in
                                    let ty1 = y1[y], ty2 = y2[y], ty3 = y3[y], ty4 = y4[y]
                                    let a10 = p1 + ty1.i0 * sw1, a11 = p1 + ty1.i1 * sw1
                                    let a20 = p2 + ty2.i0 * sw2, a21 = p2 + ty2.i1 * sw2
                                    let a30 = p3 + ty3.i0 * sw3, a31 = p3 + ty3.i1 * sw3
                                    let a40 = p4 + ty4.i0 * sw4, a41 = p4 + ty4.i1 * sw4
                                    let row = dst + y * width
                                    for x in 0..<width {
                                        let filtered = antialias(src, width: width, height: height,
                                                                 invW: invW, invH: invH, x: x, y: y)
                                        let glow = bilinear(a10, a11, ty1.t, x1[x]) * w1
                                            + bilinear(a20, a21, ty2.t, x2[x]) * w2
                                            + bilinear(a30, a31, ty3.t, x3[x]) * w3
                                            + bilinear(a40, a41, ty4.t, x4[x]) * w4
                                        row.advanced(by: x).initialize(to: pointwiseMin(filtered + glow, cap))
                                    }
                                }
                            }
                        }
                    }
                }
            }
            count = width * height
        }
        pixels = out
    }
}
