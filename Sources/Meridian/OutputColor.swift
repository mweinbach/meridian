import Foundation

/// The explicit view transform between scene-linear Rec.709 radiance and an
/// encoded file. `linear` is valid only for float outputs and writes the
/// renderer's values untouched: no exposure, tone mapping or gamut change.
public enum DisplayTransform: String, Codable, CaseIterable, Sendable {
    /// ACES filmic fit, sRGB curve, Rec.709 primaries. The historical default.
    case filmic
    /// The same tone curve encoded for a BT.1886 (γ 2.4) Rec.709 display.
    case filmicRec709
    /// SMPTE ST 2084 on Rec.2020 primaries. Scene 1.0 is 203 cd/m² (BT.2408 reference white).
    case pq
    /// ARIB STD-B67 / BT.2100 HLG on Rec.2020 primaries, reference white at 75 % signal.
    case hlg
    /// Scene-linear passthrough.
    case linear

    public var isHDR: Bool { self == .pq || self == .hlg }

    /// Peak luminance that PQ highlights roll off toward, in cd/m².
    public static let pqPeak: Float = 1000
    static let referenceWhite: Float = 203

    /// Encode one exposed scene-linear Rec.709 color to a nonlinear 0...1 signal.
    public func encode(_ color: V3) -> V3 {
        switch self {
        case .filmic: return V3(Self.sRGB(Self.filmic(color.x)), Self.sRGB(Self.filmic(color.y)), Self.sRGB(Self.filmic(color.z)))
        case .filmicRec709:
            let c = V3(Self.filmic(color.x), Self.filmic(color.y), Self.filmic(color.z))
            return V3(powf(c.x, 1 / 2.4), powf(c.y, 1 / 2.4), powf(c.z, 1 / 2.4))
        case .pq:
            let nits = Self.rec2020(color) * Self.referenceWhite
            func channel(_ n: Float) -> Float { Self.pq(Self.shoulder(n, knee: 0.6 * Self.pqPeak, limit: Self.pqPeak) / 10000) }
            return V3(channel(nits.x), channel(nits.y), channel(nits.z))
        case .hlg:
            // OETF⁻¹(0.75) = 0.26496: diffuse white lands on the BT.2408 reference level.
            let e = Self.rec2020(color) * 0.26496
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
        let count = settings.width * settings.height * 3
        return [UInt16](unsafeUninitializedCapacity: count) { buffer, initialized in
            frame.resample(to: settings) { color, pixel in
                let signal = encode(color * gain)
                buffer[pixel * 3] = Self.code(signal.x)
                buffer[pixel * 3 + 1] = Self.code(signal.y)
                buffer[pixel * 3 + 2] = Self.code(signal.z)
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
