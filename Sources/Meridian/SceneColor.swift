import Foundation

/// Scene-linear RGB only. The renderer, edit mixer and EXR boundary stay in Rec.709.
public enum SceneColorSpace: String, Codable, CaseIterable, Sendable {
    case rec709, acescg, rec2020, p3D65

    public var title: String {
        switch self {
        case .rec709: "Linear Rec.709"
        case .acescg: "ACEScg (AP1, D60)"
        case .rec2020: "Linear Rec.2020"
        case .p3D65: "Linear P3 D65"
        }
    }

    var luma: V3 {
        switch self {
        case .rec709: V3(0.2126, 0.7152, 0.0722)
        case .acescg: V3(0.27222872, 0.67408174, 0.05368952)
        case .rec2020: V3(0.2627, 0.6780, 0.0593)
        case .p3D65: V3(0.22897456, 0.69173852, 0.07928691)
        }
    }

    // Row-major, unclipped. AP1 includes Bradford adaptation from ACES white
    // (0.32168, 0.33767) to D65. The other two wide gamuts already use D65.
    var toRenderer: SceneRGBMatrix {
        switch self {
        case .rec709: .identity
        case .acescg:
            SceneRGBMatrix(V3(1.705051, -0.621792, -0.083259),
                           V3(-0.130256, 1.140805, -0.010549),
                           V3(-0.024003, -0.128969, 1.152972))
        case .rec2020:
            SceneRGBMatrix(V3(1.660491, -0.587641, -0.072850),
                           V3(-0.124550, 1.132900, -0.008350),
                           V3(-0.018151, -0.100579, 1.118730))
        case .p3D65:
            SceneRGBMatrix(V3(1.224940, -0.224940, 0),
                           V3(-0.042057, 1.042057, 0),
                           V3(-0.019638, -0.078636, 1.098274))
        }
    }

    var fromRenderer: SceneRGBMatrix {
        switch self {
        case .rec709: .identity
        case .acescg:
            SceneRGBMatrix(V3(0.6130974, 0.3395231, 0.0473795),
                           V3(0.0701937, 0.9163539, 0.0134524),
                           V3(0.0206156, 0.1095698, 0.8698146))
        case .rec2020:
            SceneRGBMatrix(V3(0.62740390, 0.32928304, 0.04331306),
                           V3(0.06909729, 0.91954040, 0.01136231),
                           V3(0.01639144, 0.08801331, 0.89559525))
        case .p3D65:
            SceneRGBMatrix(V3(0.82246197, 0.17753803, 0),
                           V3(0.03319420, 0.96680580, 0),
                           V3(0.01708263, 0.07239744, 0.91051993))
        }
    }

    public func convert(_ rgb: V3, to destination: SceneColorSpace) -> V3 {
        if self == destination { return rgb }
        let native = self == .rec709 ? rgb : toRenderer.apply(rgb)
        return destination == .rec709 ? native : destination.fromRenderer.apply(native)
    }
}

/// Rows are shared verbatim with the Metal compositor.
struct SceneRGBMatrix: Sendable {
    let red, green, blue: V3
    init(_ red: V3, _ green: V3, _ blue: V3) {
        self.red = red
        self.green = green
        self.blue = blue
    }
    static let identity = SceneRGBMatrix(V3(1, 0, 0), V3(0, 1, 0), V3(0, 0, 1))

    /// Only used on constant, nonsingular primary matrices, never per sample.
    var inverse: SceneRGBMatrix {
        let x = cross(green, blue)
        let y = cross(blue, red)
        let z = cross(red, green)
        let scale: Float = 1 / dot(red, x)
        return SceneRGBMatrix(V3(x.x, y.x, z.x) * scale, V3(x.y, y.y, z.y) * scale, V3(x.z, y.z, z.z) * scale)
    }

    @inline(__always) func apply(_ c: V3) -> V3 {
        V3(red.x * c.x + red.y * c.y + red.z * c.z,
           green.x * c.x + green.y * c.y + green.z * c.z,
           blue.x * c.x + blue.y * c.y + blue.z * c.z)
    }
}

/// Explicit full-range RGB input encodings. These inverses remove transfer
/// functions, never an artistic look, a display shoulder or a camera's rendering.
public enum InputColorSpace: String, Codable, CaseIterable, Sendable {
    case linearRec709, linearRec2020, linearP3D65, acescg, aces2065_1
    case acescct, acescc, logC3EI800, sRGB, displayP3, rec709, gamma24, pq, hlg

    public var title: String {
        switch self {
        case .linearRec709: SceneColorSpace.rec709.title
        case .linearRec2020: SceneColorSpace.rec2020.title
        case .linearP3D65: SceneColorSpace.p3D65.title
        case .acescg: SceneColorSpace.acescg.title
        case .aces2065_1: "ACES2065-1 (AP0)"
        case .acescct: "ACEScct"
        case .acescc: "ACEScc"
        case .logC3EI800: "ARRI LogC3 EI 800 · AWG3"
        case .sRGB: "sRGB"
        case .displayP3: "Display P3"
        case .rec709: "Rec.709 OETF"
        case .gamma24: "Rec.709 γ 2.4"
        case .pq: "Rec.2020 PQ · 203 nits"
        case .hlg: "Rec.2020 HLG · 75% white"
        }
    }

    /// Linear space after decoding, including the AP0 → AP1 or AWG3 → Rec.709 step.
    private var decodedSpace: SceneColorSpace {
        switch self {
        case .acescg, .acescct, .acescc, .aces2065_1: .acescg // AP0 is converted to AP1 when decoded.
        case .linearRec2020, .pq, .hlg: .rec2020
        case .linearP3D65, .displayP3: .p3D65
        default: .rec709
        }
    }

    // AP0 and AP1 share the ACES white. Do not adapt them to D65 in between.
    private static let ap0ToAP1 = SceneRGBMatrix(
        V3(1.45143932, -0.23651075, -0.21492857), V3(-0.07655377, 1.17622970, -0.09967593),
        V3(0.00831615, -0.00603245, 0.99771630))
    private static let ap1ToAP0 = ap0ToAP1.inverse
    private static let awg3To709 = SceneRGBMatrix(
        V3(1.617523, -0.537287, -0.080236), V3(-0.070573, 1.334613, -0.264040),
        V3(-0.021102, -0.226954, 1.248056))
    private static let rec709ToAWG3 = awg3To709.inverse

    public func decode(_ code: V3, into space: SceneColorSpace = .rec709) -> V3 {
        let linear: V3
        switch self {
        case .aces2065_1: linear = Self.ap0ToAP1.apply(code)
        case .linearRec709, .linearRec2020, .linearP3D65, .acescg: linear = code
        default: linear = V3(decodeChannel(code.x), decodeChannel(code.y), decodeChannel(code.z))
        }
        let rgb = self == .logC3EI800 ? Self.awg3To709.apply(linear) : linear
        return decodedSpace.convert(rgb, to: space)
    }

    /// Inverse of the input conversion, for interchange. No display tone mapping.
    public func encode(_ rgb: V3, from space: SceneColorSpace = .rec709) -> V3 {
        let native = space.convert(rgb, to: decodedSpace)
        let linear = self == .logC3EI800 ? Self.rec709ToAWG3.apply(native) : native
        switch self {
        case .aces2065_1: return Self.ap1ToAP0.apply(linear)
        case .linearRec709, .linearRec2020, .linearP3D65, .acescg: return linear
        default: return V3(encodeChannel(linear.x), encodeChannel(linear.y), encodeChannel(linear.z))
        }
    }

    private func decodeChannel(_ x: Float) -> Float {
        switch self {
        case .sRGB, .displayP3:
            return x <= 0.04045 ? x / 12.92 : powf((x + 0.055) / 1.055, 2.4)
        case .rec709:
            return x < 0.081 ? x / 4.5 : powf((x + 0.099) / 1.099, 1 / 0.45)
        case .gamma24: return powf(max(0, x), 2.4)
        case .logC3EI800:
            if x <= 0.1496582 { return (x - 0.092809) / 5.367655 }
            return (powf(10, (x - 0.385537) / 0.247190) - 0.052272) / 5.555556
        case .acescct:
            if x <= 0.15525114 { return (x - 0.072905534) / 10.54023774 }
            return min(65504, exp2f(x * 17.52 - 9.72))
        case .acescc:
            if x < -0.30136986 { return (exp2f(x * 17.52 - 9.72) - 1 / 65536) * 2 }
            return min(65504, exp2f(x * 17.52 - 9.72))
        case .pq: return LightMeter.pqNits(min(1, max(0, x))) / DisplayTransform.referenceWhite
        case .hlg: return LightMeter.hlgScene(min(1, max(0, x))) / DisplayTransform.hlgWhite
        default: return x
        }
    }

    private func encodeChannel(_ x: Float) -> Float {
        switch self {
        case .sRGB, .displayP3: return DisplayTransform.sRGB(x)
        case .rec709: return x < 0.018 ? 4.5 * x : 1.099 * powf(x, 0.45) - 0.099
        case .gamma24: return powf(max(0, x), 1 / 2.4)
        case .logC3EI800:
            if x <= 0.010591 { return 5.367655 * x + 0.092809 }
            return 0.247190 * log10f(5.555556 * x + 0.052272) + 0.385537
        case .acescct:
            if x <= 0.0078125 { return 10.54023774 * x + 0.072905534 }
            return (log2f(x) + 9.72) / 17.52
        case .acescc:
            let v = x < 1 / 32768 ? 1 / 65536 + max(0, x) * 0.5 : x
            return (log2f(v) + 9.72) / 17.52
        case .pq: return DisplayTransform.pq(min(1, x * DisplayTransform.referenceWhite / 10000))
        case .hlg: return DisplayTransform.hlg(min(1, x * DisplayTransform.hlgWhite))
        default: return x
        }
    }
}

extension HDRFrame {
    func inRendererSpace(from space: SceneColorSpace) -> HDRFrame {
        guard space != .rec709 else { return self }
        let matrix = space.toRenderer
        return mappedColor(matrix.apply)
    }

    /// Decode before spatial filtering. No transfer is inferred from an extension.
    public func decoded(from input: InputColorSpace, into space: SceneColorSpace = .rec709) -> HDRFrame {
        if input == .linearRec709 && space == .rec709 { return self }
        return mappedColor { input.decode($0, into: space) }
    }

    func mappedColor(_ transform: (V3) -> V3) -> HDRFrame {
        HDRFrame(width: width, height: height, pixels: pixels.map(transform))
    }
}
