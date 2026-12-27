import Foundation

/// Source tags describe encoded values. All footage enters the compositor as
/// floating-point scene-linear Rec.709, with the same reference white as output.
public struct VideoColor: Codable, Equatable, Sendable {
    public enum Transfer: String, Codable, Sendable {
        case sRGB, rec709, linear, pq, hlg

        func decode(_ signal: Float) -> Float {
            switch self {
            case .sRGB:
                return signal <= 0.04045 ? signal / 12.92 : powf((signal + 0.055) / 1.055, 2.4)
            case .rec709:
                // SDR masters tagged 709 use the BT.1886 reference display.
                return powf(signal, 2.4)
            case .linear:
                return signal
            case .pq:
                // ST 2084 is absolute, with 1.0 at ten thousand cd/m².
                let p = pow(Double(signal), 32 / 2523)
                let ratio = max(0, p - 3424 / 4096) / (2413 / 128 - (2392 / 128) * p)
                return Float(pow(ratio, 16384 / 2610) * 10_000) / DisplayTransform.referenceWhite
            case .hlg:
                // Inverse BT.2100 OETF. Diffuse white is 75% signal.
                let e = signal <= 0.5 ? signal * signal / 3 : (expf((signal - 0.55991073) / 0.17883277) + 0.28466892) / 12
                return e / 0.26496
            }
        }
    }

    public enum Primaries: String, Codable, Sendable {
        case rec709, rec2020, p3D65, smpteC, ebu

        /// D65 linear RGB transforms. Keep negative components and highlights
        /// for the grade and display transform, including out-of-gamut colors.
        func rec709(_ c: V3) -> V3 {
            switch self {
            case .rec709: c
            case .rec2020:
                c.x * V3(1.660491, -0.124550, -0.018151)
                    + c.y * V3(-0.587641, 1.132900, -0.100579)
                    + c.z * V3(-0.072850, -0.008350, 1.118730)
            case .p3D65:
                c.x * V3(1.224940, -0.042057, -0.019638)
                    + c.y * V3(-0.224940, 1.042057, -0.078636)
                    + c.z * V3(0, 0, 1.098274)
            case .smpteC:
                c.x * V3(0.939542, 0.017772, -0.001622)
                    + c.y * V3(0.050181, 0.965793, -0.004370)
                    + c.z * V3(0.010277, 0.016435, 1.005992)
            case .ebu:
                c.x * V3(1.044043, 0, 0)
                    + c.y * V3(-0.044043, 1, 0.011793)
                    + c.z * V3(0, 0, 0.988207)
            }
        }
    }

    public enum Range: String, Codable, Sendable { case full, video, unspecified }

    public let transfer: Transfer
    public let primaries: Primaries
    public let sourceRange: Range
    public let matrix: String?

    var permitsByteFallback: Bool { primaries == .rec709 && (transfer == .sRGB || transfer == .rec709) }
}

#if canImport(AVFoundation)
import CoreMedia
import CoreVideo

extension VideoColor {
    init(format: CMFormatDescription?, fallback: VideoColor? = nil) throws {
        let tags = format.flatMap { CMFormatDescriptionGetExtensions($0) as? [String: Any] } ?? [:]
        let transfer = tags[kCMFormatDescriptionExtension_TransferFunction as String] as? String
        let gamut = tags[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String
        let full = tags[kCMFormatDescriptionExtension_FullRangeVideo as String] as? Bool
        let matrix = tags[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String
        let curve: Transfer
        switch transfer {
        case let tag where tag == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String): curve = .pq
        case let tag where tag == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String): curve = .hlg
        case let tag where tag == (kCVImageBufferTransferFunction_Linear as String): curve = .linear
        case let tag where tag == (kCVImageBufferTransferFunction_ITU_R_709_2 as String) || tag == (kCVImageBufferTransferFunction_ITU_R_2020 as String):
            curve = .rec709
        case let tag where tag == (kCVImageBufferTransferFunction_sRGB as String): curve = .sRGB
        case nil: curve = fallback?.transfer ?? .sRGB
        default: throw TrackError("Unsupported movie transfer function '\(transfer ?? "")'")
        }
        let primaries: Primaries
        switch gamut {
        case let tag where tag == (kCVImageBufferColorPrimaries_ITU_R_2020 as String): primaries = .rec2020
        case let tag where tag == (kCVImageBufferColorPrimaries_P3_D65 as String): primaries = .p3D65
        case let tag where tag == (kCVImageBufferColorPrimaries_SMPTE_C as String): primaries = .smpteC
        case let tag where tag == (kCVImageBufferColorPrimaries_EBU_3213 as String): primaries = .ebu
        case let tag where tag == (kCVImageBufferColorPrimaries_ITU_R_709_2 as String): primaries = .rec709
        case nil:
            let wide = curve == .pq || curve == .hlg || matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
            primaries = fallback?.primaries ?? (wide ? .rec2020 : .rec709)
        default: throw TrackError("Unsupported movie primaries '\(gamut ?? "")'")
        }
        // The extension is optional. Only infer limited range for Y'CbCr.
        let range: Range = full == true ? .full : (matrix != nil || full == false ? .video : .unspecified)
        self.init(transfer: curve, primaries: primaries, sourceRange: range, matrix: matrix)
    }
}
#endif
