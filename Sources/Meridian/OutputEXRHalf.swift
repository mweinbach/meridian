import Foundation

/// How an EXR channel is stored. Half is the film default for colour: 16 bits,
/// about three decimal digits over ±65504. Float keeps all 32 bits.
public enum EXRPixelType: String, Codable, CaseIterable, Sendable {
    case half, float
}

/// IEEE 754 binary16, converted by hand so the core needs no `Float16`.
enum HalfFloat {
    /// The nearest half, ties to even. A magnitude past the largest half
    /// clamps to it (65504) instead of becoming infinite, so one hot pixel
    /// or a far depth stays a number a compositor can use.
    static func bits(_ value: Float) -> UInt16 {
        let f = value.bitPattern, sign = UInt16(truncatingIfNeeded: f >> 16) & 0x8000, magnitude = f & 0x7fff_ffff
        if magnitude > 0x7f80_0000 { return sign | 0x7e00 }
        let exponent = Int(magnitude >> 23) - 127, mantissa = (magnitude & 0x7f_ffff) | 0x80_0000
        if exponent > 15 { return sign | 0x7bff }
        if exponent < -25 { return sign }
        // A normal half drops 13 mantissa bits; a subnormal one drops more.
        let shift = UInt32(exponent < -14 ? -exponent - 1 : 13)
        var half = mantissa >> shift
        let rest = mantissa & ((1 << shift) - 1), tie = UInt32(1) << (shift - 1)
        if rest > tie || (rest == tie && half & 1 == 1) { half += 1 }
        if exponent >= -14 { half = half - 0x400 + UInt32(exponent + 15) << 10 }
        return sign | UInt16(min(half, 0x7bff))
    }

    static func value(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16, exponent = UInt32(bits >> 10) & 0x1f, mantissa = UInt32(bits & 0x3ff)
        if exponent == 0 { return Float(bitPattern: sign | (Float(mantissa) * 0x1p-24).bitPattern) }
        return Float(bitPattern: sign | (exponent == 31 ? 0xff : exponent + 112) << 23 | mantissa << 13)
    }
}

extension ImageLayers {
    /// Choose each channel's storage. With no type, colour and normals are
    /// half while depth and motion stay float: half cannot hold the 1e10
    /// background depth and loses sub-pixel motion on wide frames. Cryptomatte
    /// is float under every choice, because an ID is a bit pattern, not a number.
    public mutating func store(_ type: EXRPixelType?) {
        half = Set(channels.keys.filter { name in
            if name.hasPrefix(ObjectMatte.layer) { return false }
            switch type {
            case .float: return false
            case .half: return true
            case nil: return name != "Z" && !name.hasPrefix("motion.") && !name.hasPrefix("P.") && !name.hasPrefix("UV.")
            }
        })
    }
}

extension RenderJobPlan {
    /// A pixel type needs an EXR to apply to: the frames, or the pass files beside PNG frames.
    static func checkPixelType(_ item: RenderJobItem) throws {
        guard item.pixelType != nil else { return }
        let exr = item.output.lowercased().hasSuffix(".exr")
        let passFiles = item.output.lowercased().hasSuffix(".png") && item.passes?.isEmpty == false
        if !exr && !passFiles { throw RenderJobError("pixelType applies to EXR frames and pass files") }
    }

    public var pixelType: EXRPixelType? { item.pixelType }
}
