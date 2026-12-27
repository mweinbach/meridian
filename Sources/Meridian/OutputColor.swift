import Foundation

/// The explicit view transform between scene-linear Rec.709 radiance and an
/// encoded file. `linear` is valid only for float outputs and writes the
/// renderer's values untouched: no exposure, tone mapping or gamut change.
public enum DisplayTransform: String, Codable, CaseIterable, Sendable {
    /// ACES filmic fit, sRGB curve, Rec.709 primaries. The historical default.
    case filmic
    /// The same tone curve encoded for a BT.1886 (γ 2.4) Rec.709 display.
    case filmicRec709
    /// AgX view transform on Rec.709 primaries with sRGB transfer.
    case agx
    /// AgX view transform with a punchy contrast and saturation look, sRGB transfer.
    case agxPunchy
    /// SMPTE ST 2084 on Rec.2020 primaries. Scene 1.0 is 203 cd/m² (BT.2408 reference white).
    case pq
    /// ARIB STD-B67 / BT.2100 HLG on Rec.2020 primaries, reference white at 75 % signal.
    case hlg
    /// Scene-linear passthrough.
    case linear

    public var isHDR: Bool { self == .pq || self == .hlg }
    public var isSDR: Bool { !isHDR && self != .linear }
    public var isSRGB: Bool { self == .filmic || self == .agx || self == .agxPunchy }

    /// One precedence rule for Look & Grade, the viewport and shot delivery.
    /// A session/job override is independent of the saved grade. A job grade is
    /// the only grade that supersedes an explicitly authored shot view.
    public static func selected(override: DisplayTransform? = nil, shot: DisplayTransform? = nil,
                                grade: CompositeStack?, jobGrade: Bool = false, fallback: DisplayTransform = .filmic) -> DisplayTransform {
        if let override { return override }
        let view = grade?.isEnabled == true ? grade?.transform : nil
        if jobGrade, let view { return view }
        return shot ?? view ?? fallback
    }

    /// A disabled edit grade suppresses inheritance, just as a disabled shot grade does.
    public static func selectedForEdit(master: CompositeStack?, scene: CompositeStack?) -> DisplayTransform {
        selected(grade: master ?? scene)
    }

    /// The Studio signal preview displays the same code values as the movie
    /// encoder. Linear float interchange has no display signal of its own.
    public var preview: DisplayTransform { self == .linear ? .filmic : self }

    /// Peak luminance that PQ highlights roll off toward, in cd/m².
    public static let pqPeak: Float = 1000
    static let referenceWhite: Float = 203
    static let hlgWhite: Float = 0.26496

    /// Encode one exposed scene-linear Rec.709 color to a nonlinear 0...1 signal.
    public func encode(_ color: V3) -> V3 {
        switch self {
        case .filmic: return V3(Self.sRGB(Self.filmic(color.x)), Self.sRGB(Self.filmic(color.y)), Self.sRGB(Self.filmic(color.z)))
        case .filmicRec709:
            let c = V3(Self.filmic(color.x), Self.filmic(color.y), Self.filmic(color.z))
            return V3(powf(c.x, 1 / 2.4), powf(c.y, 1 / 2.4), powf(c.z, 1 / 2.4))
        case .agx:
            return Self.agxEncode(color, punchy: false)
        case .agxPunchy:
            return Self.agxEncode(color, punchy: true)
        case .pq:
            let nits = Self.rec2020(color) * Self.referenceWhite
            func channel(_ n: Float) -> Float { Self.pq(Self.shoulder(n, knee: 0.6 * Self.pqPeak, limit: Self.pqPeak) / 10000) }
            return V3(channel(nits.x), channel(nits.y), channel(nits.z))
        case .hlg:
            // OETF⁻¹(0.75) = 0.26496: diffuse white lands on the BT.2408 reference level.
            let e = Self.rec2020(color) * Self.hlgWhite
            func channel(_ v: Float) -> Float { Self.hlg(Self.shoulder(v, knee: 0.6, limit: 1)) }
            return V3(channel(e.x), channel(e.y), channel(e.z))
        case .linear: return color
        }
    }

    /// Full-range 16-bit code values in RGB order, one triple per output pixel.
    /// Exposure is applied first except in `linear`, which is rejected here.
    public func rgb16(_ frame: HDRFrame, settings: RenderSettings) -> [UInt16] {
        precondition(self != .linear, "16-bit encoding needs a display transform")
        let gain = exp2f(settings.exposure)
        let w = settings.width, h = settings.height
        let count = w * h * 3
        return [UInt16](unsafeUninitializedCapacity: count) { buffer, initialized in
            if frame.width == w && frame.height == h {
                nonisolated(unsafe) let dst = buffer
                let pixels = frame.pixels
                let transform = self
                CompositeOps.parallelRows(height: h) { rows in
                    for y in rows {
                        let row = y * w
                        for x in 0..<w {
                            let pixel = row + x
                            let signal = transform.encode(pixels[pixel] * gain)
                            dst[pixel * 3] = Self.code(signal.x)
                            dst[pixel * 3 + 1] = Self.code(signal.y)
                            dst[pixel * 3 + 2] = Self.code(signal.z)
                        }
                    }
                }
            } else {
                frame.resample(to: settings) { color, pixel in
                    let signal = encode(color * gain)
                    buffer[pixel * 3] = Self.code(signal.x)
                    buffer[pixel * 3 + 1] = Self.code(signal.y)
                    buffer[pixel * 3 + 2] = Self.code(signal.z)
                }
            }
            initialized = count
        }
    }

    /// 8-bit RGB. `filmic` reuses the exact quantizer behind every existing PNG.
    public func rgb8(_ frame: HDRFrame, settings: RenderSettings) -> [UInt8] {
        let count = settings.width * settings.height * 3
        if self == .filmic {
            return [UInt8](unsafeUninitializedCapacity: count) { buffer, initialized in
                frame.encode(settings, into: buffer, components: 3)
                initialized = count
            }
        }
        return rgb16(frame, settings: settings).map { UInt8((UInt32($0) * 255 + 32767) / 65535) }
    }

    /// Encode a frame as a lossless PNG using this display transform.
    public func png(_ frame: HDRFrame, settings: RenderSettings, compress: Bool = false) -> Data {
        if self == .filmic { return frame.png(settings: settings, compress: compress) }
        return png(width: settings.width, height: settings.height, rgb: rgb8(frame, settings: settings), compress: compress)
    }

    /// Already display-encoded pixels, including edits with post-transform overlays.
    func png(width: Int, height: Int, rgb: [UInt8], compress: Bool) -> Data {
        let output = PNGScanlines(width: width, height: height, format: .rgb, compress: compress, view: self)
        output.append(rgb)
        return output.finish()
    }

    @inline(__always) static func code(_ v: Float) -> UInt16 {
        guard v > 0 else { return 0 } // Includes NaN.
        return v >= 1 ? 65535 : UInt16(v * 65535 + 0.5)
    }

    @inline(__always) static func filmic(_ x: Float) -> Float {
        guard x > 0 else { return 0 }
        return min(1, x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14))
    }

    @inline(__always) static func sRGB(_ y: Float) -> Float {
        y <= 0.0031308 ? 12.92 * y : 1.055 * powf(y, 1 / 2.4) - 0.055
    }

    /// Blender/Troy Sobotka AgX view transform with row-normalized inset and exact
    /// inverse outset matrices so neutral grays remain neutral. The 6th-order sigmoid
    /// outputs display-referred gamma 2.2, which is linearized and re-encoded to sRGB.
    @inline(__always) static func agxEncode(_ color: V3, punchy: Bool) -> V3 {
        let minEV: Float = -12.47393
        let maxEV: Float = 4.026069
        let invSpan: Float = 1.0 / (maxEV - minEV)
        let r0: Float = color.x > 0 ? color.x : 0
        let g0: Float = color.y > 0 ? color.y : 0
        let b0: Float = color.z > 0 ? color.z : 0
        let ir: Float = 0.84236416 * r0 + 0.07842290 * g0 + 0.07921294 * b0
        let ig: Float = 0.04232981 * r0 + 0.87850114 * g0 + 0.07916906 * b0
        let ib: Float = 0.04237768 * r0 + 0.07843735 * g0 + 0.87918497 * b0
        let lr: Float = min(1, max(0, (log2f(max(1e-10, ir)) - minEV) * invSpan))
        let lg: Float = min(1, max(0, (log2f(max(1e-10, ig)) - minEV) * invSpan))
        let lb: Float = min(1, max(0, (log2f(max(1e-10, ib)) - minEV) * invSpan))
        var sr: Float = agxSigmoid(lr)
        var sg: Float = agxSigmoid(lg)
        var sb: Float = agxSigmoid(lb)
        if punchy {
            let pr: Float = powf(sr, 1.35)
            let pg: Float = powf(sg, 1.35)
            let pb: Float = powf(sb, 1.35)
            let luma: Float = 0.2126 * pr + 0.7152 * pg + 0.0722 * pb
            sr = luma + 1.4 * (pr - luma)
            sg = luma + 1.4 * (pg - luma)
            sb = luma + 1.4 * (pb - luma)
        }
        let or: Float = min(1, max(0, 1.19704227 * sr - 0.09801725 * sg - 0.09902501 * sb))
        let og: Float = min(1, max(0, -0.05290407 * sr + 1.15186052 * sg - 0.09895645 * sb))
        let ob: Float = min(1, max(0, -0.05297886 * sr - 0.09803982 * sg + 1.15101868 * sb))
        let dr: Float = powf(or, 2.2)
        let dg: Float = powf(og, 2.2)
        let db: Float = powf(ob, 2.2)
        return V3(sRGB(dr), sRGB(dg), sRGB(db))
    }

    @inline(__always) private static func agxSigmoid(_ x: Float) -> Float {
        let x2: Float = x * x
        let x4: Float = x2 * x2
        let t6: Float = 15.5 * x4 * x2
        let t5: Float = -40.14 * x4 * x
        let t4: Float = 31.96 * x4
        let t3: Float = -6.868 * x2 * x
        let t2: Float = 0.4298 * x2
        let t1: Float = 0.1191 * x - 0.00232
        return min(1, max(0, t6 + t5 + t4 + t3 + t2 + t1))
    }

    /// BT.2087 Rec.709 to Rec.2020 primaries, both D65 and linear.
    @inline(__always) static func rec2020(_ c: V3) -> V3 {
        V3(0.627404 * c.x + 0.329283 * c.y + 0.043313 * c.z,
           0.069097 * c.x + 0.919540 * c.y + 0.011362 * c.z,
           0.016391 * c.x + 0.088013 * c.y + 0.895595 * c.z)
    }

    /// Continuous, monotonic exponential roll-off above the knee that never exceeds the limit.
    @inline(__always) static func shoulder(_ x: Float, knee: Float, limit: Float) -> Float {
        guard x > knee else { return max(0, x) }
        let range = limit - knee
        return knee + range * (1 - expf(-(x - knee) / range))
    }

    @inline(__always) static func pq(_ y: Float) -> Float {
        let m1: Float = 2610 / 16384, m2: Float = 2523 / 4096 * 128
        let c1: Float = 3424 / 4096, c2: Float = 2413 / 4096 * 32, c3: Float = 2392 / 4096 * 32
        let p = powf(max(0, y), m1)
        return powf((c1 + c2 * p) / (1 + c3 * p), m2)
    }

    @inline(__always) static func hlg(_ e: Float) -> Float {
        let a: Float = 0.17883277, b: Float = 0.28466892, c: Float = 0.55991073
        return e <= 1 / 12 ? (3 * max(0, e)).squareRoot() : a * logf(12 * e - b) + c
    }
}
