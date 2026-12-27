#if os(macOS)
import AVFoundation
import CoreVideo
import VideoToolbox

@available(macOS 26, *)
extension AppleMovie {
    /// Colour tags matching the signal `DisplayTransform` has already encoded.
    static func colorProperties(_ transform: DisplayTransform) -> [String: String] {
        switch transform.signal.transfer {
        case .pq, .hlg:
            [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
             AVVideoTransferFunctionKey: transform == .pq ? AVVideoTransferFunction_SMPTE_ST_2084_PQ : AVVideoTransferFunction_ITU_R_2100_HLG,
             AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
        default:
            [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
             AVVideoTransferFunctionKey: transform.signal.transfer == .sRGB ? AVVideoTransferFunction_IEC_sRGB : AVVideoTransferFunction_ITU_R_709_2,
             AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        }
    }

    static func videoSettings(_ codec: MovieCodec, _ transform: DisplayTransform, _ w: Int, _ h: Int, _ rate: PictureRate) -> [String: Any] {
        let fps = rate.nominal
        var settings: [String: Any] = [AVVideoWidthKey: w, AVVideoHeightKey: h,
                                       AVVideoColorPropertiesKey: colorProperties(transform)]
        switch codec {
        case .h264:
            settings[AVVideoCodecKey] = AVVideoCodecType.h264
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: max(1_000_000, min(80_000_000, w * h * fps / 3)),
                AVVideoExpectedSourceFrameRateKey: rate.value, AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        case .hevc10:
            settings[AVVideoCodecKey] = AVVideoCodecType.hevc
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: max(2_000_000, min(160_000_000, w * h * fps / 2)),
                AVVideoExpectedSourceFrameRateKey: rate.value, AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String
            ]
        case .prores422HQ: settings[AVVideoCodecKey] = AVVideoCodecType.proRes422HQ
        case .prores4444: settings[AVVideoCodecKey] = AVVideoCodecType.proRes4444
        }
        return settings
    }

    /// The HUD drawn over an 8-bit RGBA frame. AppKit draws it on the main
    /// actor; the frame around it can be encoded anywhere.
    nonisolated(nonsending) static func heads(_ overlay: MissionOverlay.Snapshot, over rgba: [UInt8],
                                              settings: RenderSettings) async throws -> [UInt8] {
        try await MainActor.run {
            var drawn = rgba
            _ = try MissionOverlay.composite(overlay, into: &drawn, settings: settings, movie: true)
            return drawn
        }
    }

    /// A HUD for a deep frame: the 8-bit transform without and with it drawn.
    nonisolated(nonsending) static func deepHeads(_ overlay: MissionOverlay.Snapshot, _ image: HDRFrame, settings: RenderSettings,
                                                  transform: DisplayTransform) async throws -> (plain: [UInt8], drawn: [UInt8]) {
        let base = transform.rgb8(image, settings: settings)
        var plain = [UInt8](repeating: 255, count: base.count / 3 * 4)
        for p in 0..<(base.count / 3) { for c in 0..<3 { plain[p * 4 + c] = base[p * 3 + c] } }
        return (plain, try await heads(overlay, over: plain, settings: settings))
    }

    /// 16-bit big-endian ARGB with the transform applied. A HUD is SDR: it is
    /// drawn over the same transform at 8 bits and only its pixels are replaced.
    static func deepBuffer(_ pool: CVMutablePixelBuffer.Pool, _ image: HDRFrame, hud: (plain: [UInt8], drawn: [UInt8])?,
                           settings: RenderSettings, transform: DisplayTransform,
                           meter: LightMeter? = nil) throws -> CVReadOnlyPixelBuffer {
        var rgb = transform.rgb16(image, settings: settings)
        meter?.add(rgb)
        if let (plain, rgba) = hud {
            for p in 0..<(plain.count / 4) where rgba[p * 4..<p * 4 + 3] != plain[p * 4..<p * 4 + 3] {
                for c in 0..<3 { rgb[p * 3 + c] = UInt16(rgba[p * 4 + c]) * 257 }
            }
        }
        var output = try pool.makeMutablePixelBuffer()
        try output.accessUnsafeMutableRawPlaneBytes { planes in
            guard let plane = planes.first else { throw Failure.missingBuffer }
            let row = plane.properties.bytesPerRow, w = settings.width
            for y in 0..<settings.height {
                let line = plane.bytes.baseAddress!.advanced(by: y * row).assumingMemoryBound(to: UInt16.self)
                for x in 0..<w {
                    let i = (y * w + x) * 3
                    line[x * 4] = UInt16(65535).bigEndian
                    line[x * 4 + 1] = rgb[i].bigEndian
                    line[x * 4 + 2] = rgb[i + 1].bigEndian
                    line[x * 4 + 3] = rgb[i + 2].bigEndian
                }
            }
        }
        return CVReadOnlyPixelBuffer(output)
    }
}
#endif
