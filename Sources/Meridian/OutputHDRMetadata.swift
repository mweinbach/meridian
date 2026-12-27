import Foundation

/// Primaries and transfer of the encoded RGB samples. The mastering display
/// can have a smaller gamut than the signal container (e.g. P3 inside BT.2020).
public struct OutputSignal: Equatable, Sendable {
    public enum Transfer: String, Sendable { case linear, sRGB, gamma24, pq, hlg }
    public let primaries: MasteringPrimaries
    public let transfer: Transfer
    public var referenceWhiteNits: Float? {
        transfer == .pq || transfer == .hlg ? DisplayTransform.referenceWhite : nil
    }
}

extension DisplayTransform {
    public var signal: OutputSignal {
        switch self {
        case .linear: OutputSignal(primaries: .rec709, transfer: .linear)
        case .filmicRec709: OutputSignal(primaries: .rec709, transfer: .gamma24)
        case .pq: OutputSignal(primaries: .rec2020, transfer: .pq)
        case .hlg: OutputSignal(primaries: .rec2020, transfer: .hlg)
        default: OutputSignal(primaries: .rec709, transfer: .sRGB)
        }
    }
}

/// A named mastering display gamut with a D65 white point.
public enum MasteringPrimaries: String, Codable, CaseIterable, Sendable {
    case rec709, p3D65, rec2020

    /// CIE 1931 xy of red, green, blue and white.
    public var chromaticities: [Double] {
        switch self {
        case .rec709: [0.64, 0.33, 0.30, 0.60, 0.15, 0.06, 0.3127, 0.3290]
        case .p3D65: [0.680, 0.320, 0.265, 0.690, 0.150, 0.060, 0.3127, 0.3290]
        case .rec2020: [0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.3127, 0.3290]
        }
    }
}

/// SMPTE ST 2086: the display a grade was approved on, so another display
/// can tell which of the signal's colours and levels were ever seen.
public struct MasteringDisplay: Equatable, Sendable {
    /// CIE 1931 xy of red, green, blue and white, eight numbers.
    public var chromaticities: [Double]
    /// Black and peak luminance in cd/m².
    public var minLuminance, maxLuminance: Double

    public init(chromaticities: [Double], minLuminance: Double, maxLuminance: Double) {
        self.chromaticities = chromaticities
        self.minLuminance = minLuminance
        self.maxLuminance = maxLuminance
    }

    /// The 24 big-endian bytes of the HEVC mastering display colour volume
    /// SEI message, which is also what QuickTime's `mdcv` atom holds: green,
    /// blue, red and white in steps of 0.00002, then peak and black in
    /// steps of 0.0001 cd/m².
    public var payload: [UInt8] {
        var out = [UInt8]()
        for i in [2, 3, 4, 5, 0, 1, 6, 7] {
            let value = UInt16((chromaticities[i] * 50000).rounded())
            out += [UInt8(value >> 8), UInt8(value & 0xff)]
        }
        for luminance in [maxLuminance, minLuminance] {
            let value = UInt32((luminance * 10000).rounded())
            out += (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) }
        }
        return out
    }

    public init?(payload: [UInt8]) {
        guard payload.count == 24 else { return nil }
        func u16(_ at: Int) -> Double { Double(Int(payload[at]) << 8 | Int(payload[at + 1])) / 50000 }
        func u32(_ at: Int) -> Double { Double((0..<4).reduce(0) { $0 << 8 | Int(payload[at + $1]) }) / 10000 }
        chromaticities = [8, 10, 0, 2, 4, 6, 12, 14].map(u16)
        maxLuminance = u32(16)
        minLuminance = u32(20)
    }
}

/// CTA-861.3 light levels in cd/m²: the brightest colour component of any
/// pixel (MaxCLL), and the highest frame average of each pixel's brightest
/// component (MaxFALL).
public struct ContentLight: Equatable, Codable, Sendable {
    public var maxCLL, maxFALL: Int

    public init(maxCLL: Int, maxFALL: Int) {
        self.maxCLL = maxCLL
        self.maxFALL = maxFALL
    }

    /// Four big-endian bytes, as the content light level SEI message and the `clli` atom hold them.
    public var payload: [UInt8] { [maxCLL, maxFALL].flatMap { [UInt8($0 >> 8 & 0xff), UInt8($0 & 0xff)] } }

    public init?(payload: [UInt8]) {
        guard payload.count == 4 else { return nil }
        maxCLL = Int(payload[0]) << 8 | Int(payload[1])
        maxFALL = Int(payload[2]) << 8 | Int(payload[3])
    }
}

/// What a movie item asked to record about its HDR signal.
public struct MovieHDR: Equatable, Sendable {
    public var mastering: MasteringDisplay?
    public var light: ContentLight?
    /// Measure the light levels from the encoded frames instead.
    public var measure = false
}

/// Measures MaxCLL and MaxFALL from the code values handed to the encoder,
/// so the numbers describe the signal in the file, after exposure, tone
/// roll-off and quantising.
public final class LightMeter {
    private let transform: DisplayTransform
    /// Display light of each 16-bit code: cd/m² for PQ, scene-linear 0...1 for HLG.
    private let linear: [Float]
    private var peak: Float = 0, average: Double = 0

    public init(_ transform: DisplayTransform) {
        precondition(transform.isHDR, "light levels describe a PQ or HLG signal")
        self.transform = transform
        linear = (0...65535).map { code in
            let signal = Float(code) / 65535
            return transform == .pq ? Self.pqNits(signal) : Self.hlgScene(signal)
        }
    }

    /// One frame of full-range RGB codes.
    public func add(_ rgb: [UInt16]) {
        var top: Float = 0, sum: Double = 0
        for p in stride(from: 0, to: rgb.count, by: 3) {
            let level: Float
            if transform == .pq {
                // The curve is monotonic, so the largest code is the brightest component.
                level = linear[Int(max(rgb[p], rgb[p + 1], rgb[p + 2]))]
            } else {
                // BT.2100's reference display: 1000 cd/m² peak, system gamma 1.2 on scene luminance.
                let r = linear[Int(rgb[p])], g = linear[Int(rgb[p + 1])], b = linear[Int(rgb[p + 2])]
                let luminance = 0.2627 * r + 0.6780 * g + 0.0593 * b
                level = luminance > 0 ? 1000 * powf(luminance, 0.2) * max(r, g, b) : 0
            }
            top = max(top, level)
            sum += Double(level)
        }
        peak = max(peak, top)
        if rgb.count >= 3 { average = max(average, sum / Double(rgb.count / 3)) }
    }

    /// Rounded up, so the levels are never understated.
    public var light: ContentLight {
        ContentLight(maxCLL: min(65535, Int(peak.rounded(.up))), maxFALL: min(65535, Int(average.rounded(.up))))
    }

    /// SMPTE ST 2084 EOTF.
    static func pqNits(_ signal: Float) -> Float {
        let m1: Float = 2610 / 16384, m2: Float = 2523 / 4096 * 128
        let c1: Float = 3424 / 4096, c2: Float = 2413 / 4096 * 32, c3: Float = 2392 / 4096 * 32
        let p = powf(signal, 1 / m2)
        return 10000 * powf(max(0, p - c1) / (c2 - c3 * p), 1 / m1)
    }

    /// BT.2100 HLG inverse OETF. The rounded constants put full signal a hair above 1, which would read as 1001 cd/m².
    static func hlgScene(_ signal: Float) -> Float {
        let a: Float = 0.17883277, b: Float = 0.28466892, c: Float = 0.55991073
        return signal <= 0.5 ? signal * signal / 3 : min(1, (expf((signal - c) / a) + b) / 12)
    }
}

extension RenderJobPlan {
    static func checkHDR(_ item: RenderJobItem) throws {
        func check(_ condition: Bool, _ message: String) throws { if !condition { throw RenderJobError(message) } }
        let display = item.masteringPrimaries != nil || item.masteringChromaticities != nil
        let stated = item.maxCLL != nil || item.maxFALL != nil
        guard display || item.masteringLuminance != nil || stated || item.measureLightLevel != nil else { return }
        let ext = item.output.split(separator: ".").last?.lowercased()
        try check((ext == "mov" || ext == "mp4") && item.transform?.isHDR == true,
                  "mastering display and light levels describe a movie with transform pq or hlg")
        try check(item.masteringPrimaries == nil || item.masteringChromaticities == nil,
                  "give masteringPrimaries or masteringChromaticities, not both")
        try check(display == (item.masteringLuminance != nil),
                  "a mastering display needs masteringPrimaries or masteringChromaticities, and masteringLuminance")
        if let xy = item.masteringChromaticities {
            try check(xy.count == 8 && xy.allSatisfy { (0...1).contains($0) },
                      "masteringChromaticities is eight numbers 0...1: red, green, blue and white xy")
        }
        if let range = item.masteringLuminance {
            try check(range.count == 2 && range[0] >= 0 && range[0] < range[1] && range[1] <= 10000,
                      "masteringLuminance is [black, peak] in cd/m², 0 <= black < peak <= 10000")
        }
        try check((item.maxCLL == nil) == (item.maxFALL == nil), "maxCLL and maxFALL come together")
        if let peak = item.maxCLL, let average = item.maxFALL {
            try check((1...65535).contains(peak) && (1...peak).contains(average), "maxCLL is 1...65535 cd/m² and maxFALL 1...maxCLL")
        }
        try check(item.measureLightLevel != true || !stated, "measureLightLevel computes maxCLL and maxFALL; omit them")
    }

    /// Mastering display and light levels for a PQ or HLG movie; nil when the item states none.
    public var hdr: MovieHDR? {
        var hdr = MovieHDR()
        if let range = item.masteringLuminance, let xy = item.masteringChromaticities ?? item.masteringPrimaries?.chromaticities {
            hdr.mastering = MasteringDisplay(chromaticities: xy, minLuminance: range[0], maxLuminance: range[1])
        }
        if let peak = item.maxCLL, let average = item.maxFALL { hdr.light = ContentLight(maxCLL: peak, maxFALL: average) }
        hdr.measure = item.measureLightLevel == true
        return hdr == MovieHDR() ? nil : hdr
    }
}
