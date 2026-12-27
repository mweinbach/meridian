import Foundation

/// Validation or execution error thrown by the compositor and `.cube` LUT loader.
public struct CompositeError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Layer blend modes applied in scene-linear HDR space before mask and opacity weighting.
public enum CompositeBlend: String, Codable, CaseIterable, Sendable {
    case normal, add, multiply, screen, overlay
}

/// Depth ramp for a composite mask. `near` maps to 0 and `far` maps to 1 via smoothstep;
/// `PassFrame.background` (`1e10`) is treated as far.
public struct CompositeDepthMask: Codable, Equatable, Sendable {
    public var near: Float
    public var far: Float

    public init(near: Float, far: Float) {
        self.near = near
        self.far = far
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        try container.rejectUnknown(["near", "far"], context: "mask.depth")
        near = try container.decode(Float.self, forKey: AnyCodingKey("near"))
        far = try container.decode(Float.self, forKey: AnyCodingKey("far"))
    }
}

/// Optional per-layer mask built from Cryptomatte object coverage and/or camera-axis depth.
///
/// Evaluation order:
/// 1. Start from the clamped sum of `objects` coverage when `objects` is nonempty, else 1.
/// 2. Subtract `exclude` coverage and clamp to `0...1`.
/// 3. Multiply by the `depth` smoothstep ramp (`near` -> 0, `far` -> 1) when set.
/// 4. Replace `m` with `1 - m` when `invert == true`.
/// 5. Apply a separable Gaussian blur of radius `feather` pixels when `feather > 0`.
public struct CompositeMask: Codable, Equatable, Sendable {
    public static let maximumEntities = 1024
    public static let featherRange: ClosedRange<Float> = 0...64

    public var objects: [String]?
    public var exclude: [String]?
    public var depth: CompositeDepthMask?
    public var invert: Bool?
    public var feather: Float?

    public init(objects: [String]? = nil, exclude: [String]? = nil, depth: CompositeDepthMask? = nil,
                invert: Bool? = nil, feather: Float? = nil) {
        self.objects = objects
        self.exclude = exclude
        self.depth = depth
        self.invert = invert
        self.feather = feather
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        try container.rejectUnknown(["objects", "exclude", "depth", "invert", "feather"], context: "mask")
        objects = try container.decodeIfPresent([String].self, forKey: AnyCodingKey("objects"))
        exclude = try container.decodeIfPresent([String].self, forKey: AnyCodingKey("exclude"))
        depth = try container.decodeIfPresent(CompositeDepthMask.self, forKey: AnyCodingKey("depth"))
        invert = try container.decodeIfPresent(Bool.self, forKey: AnyCodingKey("invert"))
        feather = try container.decodeIfPresent(Float.self, forKey: AnyCodingKey("feather"))
    }

    public var requiredPasses: Set<RenderPass> {
        var passes = Set<RenderPass>()
        if objects?.isEmpty == false || exclude?.isEmpty == false { passes.insert(.object) }
        if depth != nil { passes.insert(.depth) }
        return passes
    }

    public var isEmpty: Bool {
        objects == nil && exclude == nil && depth == nil && invert != true && (feather ?? 0) == 0
    }

    func validate(prefix: String) throws {
        if let objects {
            guard objects.count <= Self.maximumEntities else {
                throw CompositeError("\(prefix).mask.objects: has \(objects.count) entries; allowed 0...\(Self.maximumEntities)")
            }
            for (i, name) in objects.enumerated() where name.isEmpty {
                throw CompositeError("\(prefix).mask.objects[\(i)]: must be a nonempty entity name")
            }
        }
        if let exclude {
            guard exclude.count <= Self.maximumEntities else {
                throw CompositeError("\(prefix).mask.exclude: has \(exclude.count) entries; allowed 0...\(Self.maximumEntities)")
            }
            for (i, name) in exclude.enumerated() where name.isEmpty {
                throw CompositeError("\(prefix).mask.exclude[\(i)]: must be a nonempty entity name")
            }
        }
        if let depth {
            try CompositeValidation.finite(depth.near, in: 0...1e9, field: "\(prefix).mask.depth.near")
            try CompositeValidation.finite(depth.far, in: 0...1e9, field: "\(prefix).mask.depth.far")
            guard depth.near < depth.far else {
                throw CompositeError("\(prefix).mask.depth: near (\(depth.near)) must be strictly less than far (\(depth.far))")
            }
        }
        if let feather {
            try CompositeValidation.finite(feather, in: Self.featherRange, field: "\(prefix).mask.feather")
        }
    }
}

/// Exposure (in EV stops) and luminance-preserving warm/cool and green/magenta white balance.
public struct ExposureGrade: Codable, Equatable, Sendable {
    public static let stopsRange: ClosedRange<Float> = -16...16
    public static let balanceRange: ClosedRange<Float> = -1...1

    public var stops: Float?
    public var temperature: Float?
    public var tint: Float?

    public init(stops: Float? = nil, temperature: Float? = nil, tint: Float? = nil) {
        self.stops = stops
        self.temperature = temperature
        self.tint = tint
    }

    static let allowedKeys: Set<String> = ["stops", "temperature", "tint"]

    func validate(prefix: String) throws {
        if let stops { try CompositeValidation.finite(stops, in: Self.stopsRange, field: "\(prefix).stops") }
        if let temperature { try CompositeValidation.finite(temperature, in: Self.balanceRange, field: "\(prefix).temperature") }
        if let tint { try CompositeValidation.finite(tint, in: Self.balanceRange, field: "\(prefix).tint") }
    }
}

/// ASC CDL 1.2 slope, offset, power and Rec.709 luminance saturation in scene-linear HDR.
public struct CDLGrade: Codable, Equatable, Sendable {
    public static let offsetRange: ClosedRange<Float> = -4...4
    public static let saturationRange: ClosedRange<Float> = 0...4

    public var slope: V3?
    public var offset: V3?
    public var power: V3?
    public var saturation: Float?

    public init(slope: V3? = nil, offset: V3? = nil, power: V3? = nil, saturation: Float? = nil) {
        self.slope = slope
        self.offset = offset
        self.power = power
        self.saturation = saturation
    }

    static let allowedKeys: Set<String> = ["slope", "offset", "power", "saturation"]

    func validate(prefix: String) throws {
        if let slope {
            for (i, c) in [slope.x, slope.y, slope.z].enumerated() {
                guard c.isFinite && c >= 0 else {
                    throw CompositeError("\(prefix).slope[\(i)]: found \(c); allowed finite value >= 0")
                }
            }
        }
        if let offset {
            for (i, c) in [offset.x, offset.y, offset.z].enumerated() {
                try CompositeValidation.finite(c, in: Self.offsetRange, field: "\(prefix).offset[\(i)]")
            }
        }
        if let power {
            for (i, c) in [power.x, power.y, power.z].enumerated() {
                guard c.isFinite && c > 0 && c <= 8 else {
                    throw CompositeError("\(prefix).power[\(i)]: found \(c); allowed > 0 and <= 8")
                }
            }
        }
        if let saturation {
            try CompositeValidation.finite(saturation, in: Self.saturationRange, field: "\(prefix).saturation")
        }
    }
}

/// Log-space pivot-invariant contrast plus smooth tonal band controls in scene-linear HDR.
public struct ContrastGrade: Codable, Equatable, Sendable {
    public static let contrastRange: ClosedRange<Float> = 0...4
    public static let pivotRange: ClosedRange<Float> = 0.001...4
    public static let bandRange: ClosedRange<Float> = -1...1

    public var contrast: Float?
    public var pivot: Float?
    public var highlights: Float?
    public var shadows: Float?
    public var whites: Float?
    public var blacks: Float?

    public init(contrast: Float? = nil, pivot: Float? = nil, highlights: Float? = nil,
                shadows: Float? = nil, whites: Float? = nil, blacks: Float? = nil) {
        self.contrast = contrast
        self.pivot = pivot
        self.highlights = highlights
        self.shadows = shadows
        self.whites = whites
        self.blacks = blacks
    }

    static let allowedKeys: Set<String> = ["contrast", "pivot", "highlights", "shadows", "whites", "blacks"]

    func validate(prefix: String) throws {
        if let contrast { try CompositeValidation.finite(contrast, in: Self.contrastRange, field: "\(prefix).contrast") }
        if let pivot { try CompositeValidation.finite(pivot, in: Self.pivotRange, field: "\(prefix).pivot") }
        if let highlights { try CompositeValidation.finite(highlights, in: Self.bandRange, field: "\(prefix).highlights") }
        if let shadows { try CompositeValidation.finite(shadows, in: Self.bandRange, field: "\(prefix).shadows") }
        if let whites { try CompositeValidation.finite(whites, in: Self.bandRange, field: "\(prefix).whites") }
        if let blacks { try CompositeValidation.finite(blacks, in: Self.bandRange, field: "\(prefix).blacks") }
    }
}

/// Hue (degrees in `-180...180`), saturation (`0...4`) and value (`0...4`) in HDR-safe HSV.
public struct HueSaturationGrade: Codable, Equatable, Sendable {
    public static let hueRange: ClosedRange<Float> = -180...180
    public static let scaleRange: ClosedRange<Float> = 0...4

    public var hue: Float?
    public var saturation: Float?
    public var value: Float?

    public init(hue: Float? = nil, saturation: Float? = nil, value: Float? = nil) {
        self.hue = hue
        self.saturation = saturation
        self.value = value
    }

    static let allowedKeys: Set<String> = ["hue", "saturation", "value"]

    func validate(prefix: String) throws {
        if let hue { try CompositeValidation.finite(hue, in: Self.hueRange, field: "\(prefix).hue") }
        if let saturation { try CompositeValidation.finite(saturation, in: Self.scaleRange, field: "\(prefix).saturation") }
        if let value { try CompositeValidation.finite(value, in: Self.scaleRange, field: "\(prefix).value") }
    }
}

/// Monotone Fritsch-Carlson cubic spline curves applied in the normalized offset-log2 domain:
/// `u = log2(1 + max(0, x) / 0.001) / 16` (so `x = 0 -> 0`, `0.18 -> 0.469`, `1.0 -> 0.623`,
/// `65.535 -> 1.0`; values above `65.535` scale smoothly by the endpoint gain).
/// `master` runs before per-channel `red`, `green` and `blue`.
public struct CurvesGrade: Codable, Equatable, Sendable {
    public static let pointCountRange = 2...32
    public static let logEpsilon: Float = 0.001
    public static let logSpanEV: Float = 16
    public static let logMaximum: Float = logEpsilon * (65536 - 1)

    public var master: [[Float]]?
    public var red: [[Float]]?
    public var green: [[Float]]?
    public var blue: [[Float]]?

    public init(master: [[Float]]? = nil, red: [[Float]]? = nil, green: [[Float]]? = nil, blue: [[Float]]? = nil) {
        self.master = master
        self.red = red
        self.green = green
        self.blue = blue
    }

    static let allowedKeys: Set<String> = ["master", "red", "green", "blue"]

    func validate(prefix: String) throws {
        try Self.validateCurve(master, field: "\(prefix).master")
        try Self.validateCurve(red, field: "\(prefix).red")
        try Self.validateCurve(green, field: "\(prefix).green")
        try Self.validateCurve(blue, field: "\(prefix).blue")
    }

    public static func validateCurve(_ points: [[Float]]?, field: String) throws {
        guard let points else { return }
        guard pointCountRange.contains(points.count) else {
            throw CompositeError("\(field): has \(points.count) points; allowed \(pointCountRange.lowerBound)...\(pointCountRange.upperBound)")
        }
        var previousX: Float = -Float.infinity
        for (i, point) in points.enumerated() {
            guard point.count == 2 else {
                throw CompositeError("\(field)[\(i)]: expected [x, y] pair, found \(point.count) values")
            }
            let x = point[0], y = point[1]
            try CompositeValidation.finite(x, in: 0...1, field: "\(field)[\(i)][0]")
            try CompositeValidation.finite(y, in: 0...1, field: "\(field)[\(i)][1]")
            guard x > previousX else {
                throw CompositeError("\(field)[\(i)][0]: x value \(x) must be strictly greater than previous x (\(previousX))")
            }
            previousX = x
        }
    }
}

/// 3D Adobe/Iridas `.cube` LUT evaluated via tetrahedral interpolation over the file's
/// `DOMAIN_MIN`...`DOMAIN_MAX` (default `[0, 0, 0]` to `[1, 1, 1]`), clamped at the boundary.
public struct LUT3DGrade: Codable, Equatable, Sendable {
    public static let intensityRange: ClosedRange<Float> = 0...1

    public var path: String
    public var intensity: Float?

    public init(path: String, intensity: Float? = nil) {
        self.path = path
        self.intensity = intensity
    }

    static let allowedKeys: Set<String> = ["path", "intensity"]

    func validate(prefix: String) throws {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CompositeError("\(prefix).path: must be a nonempty .cube file path")
        }
        guard !path.utf8.contains(0) else {
            throw CompositeError("\(prefix).path: must not contain null bytes")
        }
        guard path.lowercased().hasSuffix(".cube") else {
            throw CompositeError("\(prefix).path: found \"\(path)\"; allowed path ending in .cube")
        }
        if let intensity { try CompositeValidation.finite(intensity, in: Self.intensityRange, field: "\(prefix).intensity") }
    }
}

public enum GlareMode: String, Codable, CaseIterable, Sendable {
    case bloom, fogGlow, streaks
}

/// Highlight glare in scene-linear HDR with a quadratic soft-knee threshold.
public struct GlareGrade: Codable, Equatable, Sendable {
    public static let thresholdRange: ClosedRange<Float> = 0...1000
    public static let softKneeRange: ClosedRange<Float> = 0...1
    public static let mixRange: ClosedRange<Float> = 0...2
    public static let radiusRange: ClosedRange<Float> = 1...128
    public static let streaksRange = 2...16
    public static let angleRange: ClosedRange<Float> = -360...360

    public var mode: GlareMode?
    public var threshold: Float?
    public var softKnee: Float?
    public var mix: Float?
    public var radius: Float?
    public var streaks: Int?
    public var angle: Float?

    public init(mode: GlareMode? = nil, threshold: Float? = nil, softKnee: Float? = nil, mix: Float? = nil,
                radius: Float? = nil, streaks: Int? = nil, angle: Float? = nil) {
        self.mode = mode
        self.threshold = threshold
        self.softKnee = softKnee
        self.mix = mix
        self.radius = radius
        self.streaks = streaks
        self.angle = angle
    }

    static let allowedKeys: Set<String> = ["mode", "threshold", "softKnee", "mix", "radius", "streaks", "angle"]

    func validate(prefix: String) throws {
        if let threshold { try CompositeValidation.finite(threshold, in: Self.thresholdRange, field: "\(prefix).threshold") }
        if let softKnee { try CompositeValidation.finite(softKnee, in: Self.softKneeRange, field: "\(prefix).softKnee") }
        if let mix { try CompositeValidation.finite(mix, in: Self.mixRange, field: "\(prefix).mix") }
        if let radius { try CompositeValidation.finite(radius, in: Self.radiusRange, field: "\(prefix).radius") }
        if let streaks {
            guard Self.streaksRange.contains(streaks) else {
                throw CompositeError("\(prefix).streaks: found \(streaks); allowed \(Self.streaksRange.lowerBound)...\(Self.streaksRange.upperBound)")
            }
        }
        if let angle { try CompositeValidation.finite(angle, in: Self.angleRange, field: "\(prefix).angle") }
    }
}

public enum MistFalloff: String, Codable, CaseIterable, Sendable {
    case linear, quadratic, inverseQuadratic
}

/// Depth-based atmospheric haze blended toward a linear RGB color using `PassFrame.depth`.
public struct MistGrade: Codable, Equatable, Sendable {
    public static let startRange: ClosedRange<Float> = 0...1e9
    public static let depthRange: ClosedRange<Float> = 0.001...1e9
    public static let intensityRange: ClosedRange<Float> = 0...1

    public var start: Float?
    public var depth: Float?
    public var falloff: MistFalloff?
    public var color: V3?
    public var intensity: Float?

    public init(start: Float? = nil, depth: Float? = nil, falloff: MistFalloff? = nil,
                color: V3? = nil, intensity: Float? = nil) {
        self.start = start
        self.depth = depth
        self.falloff = falloff
        self.color = color
        self.intensity = intensity
    }

    static let allowedKeys: Set<String> = ["start", "depth", "falloff", "color", "intensity"]

    func validate(prefix: String) throws {
        if let start { try CompositeValidation.finite(start, in: Self.startRange, field: "\(prefix).start") }
        if let depth { try CompositeValidation.finite(depth, in: Self.depthRange, field: "\(prefix).depth") }
        if let color {
            for (i, c) in [color.x, color.y, color.z].enumerated() {
                try CompositeValidation.finite(c, in: 0...65504, field: "\(prefix).color[\(i)]")
            }
        }
        if let intensity { try CompositeValidation.finite(intensity, in: Self.intensityRange, field: "\(prefix).intensity") }
    }
}

/// Optical finishing pass: radial chromatic aberration, unsharp mask, vignette and deterministic film grain.
public struct LensGrade: Codable, Equatable, Sendable {
    public static let unitRange: ClosedRange<Float> = 0...1
    public static let roundnessRange: ClosedRange<Float> = 0.2...2
    public static let aberrationRange: ClosedRange<Float> = 0...16
    public static let sharpenRange: ClosedRange<Float> = 0...2
    public static let grainSizeRange: ClosedRange<Float> = 0.5...8

    public var vignette: Float?
    public var vignetteRoundness: Float?
    public var chromaticAberration: Float?
    public var sharpen: Float?
    public var grain: Float?
    public var grainSize: Float?
    public var grainSeed: UInt32?

    public init(vignette: Float? = nil, vignetteRoundness: Float? = nil, chromaticAberration: Float? = nil,
                sharpen: Float? = nil, grain: Float? = nil, grainSize: Float? = nil, grainSeed: UInt32? = nil) {
        self.vignette = vignette
        self.vignetteRoundness = vignetteRoundness
        self.chromaticAberration = chromaticAberration
        self.sharpen = sharpen
        self.grain = grain
        self.grainSize = grainSize
        self.grainSeed = grainSeed
    }

    static let allowedKeys: Set<String> = [
        "vignette", "vignetteRoundness", "chromaticAberration", "sharpen", "grain", "grainSize", "grainSeed"
    ]

    func validate(prefix: String) throws {
        if let vignette { try CompositeValidation.finite(vignette, in: Self.unitRange, field: "\(prefix).vignette") }
        if let vignetteRoundness { try CompositeValidation.finite(vignetteRoundness, in: Self.roundnessRange, field: "\(prefix).vignetteRoundness") }
        if let chromaticAberration { try CompositeValidation.finite(chromaticAberration, in: Self.aberrationRange, field: "\(prefix).chromaticAberration") }
        if let sharpen { try CompositeValidation.finite(sharpen, in: Self.sharpenRange, field: "\(prefix).sharpen") }
        if let grain { try CompositeValidation.finite(grain, in: Self.unitRange, field: "\(prefix).grain") }
        if let grainSize { try CompositeValidation.finite(grainSize, in: Self.grainSizeRange, field: "\(prefix).grainSize") }
    }
}

/// The operation carried by one `CompositeLayer`.
public enum CompositeLayerKind: Equatable, Sendable {
    public enum Tag: String, Codable, CaseIterable, Sendable {
        case exposure, cdl, contrast, hueSaturation, curves, lut3d, glare, mist, lens
    }

    case exposure(ExposureGrade)
    case cdl(CDLGrade)
    case contrast(ContrastGrade)
    case hueSaturation(HueSaturationGrade)
    case curves(CurvesGrade)
    case lut3d(LUT3DGrade)
    case glare(GlareGrade)
    case mist(MistGrade)
    case lens(LensGrade)

    public var tag: Tag {
        switch self {
        case .exposure: .exposure
        case .cdl: .cdl
        case .contrast: .contrast
        case .hueSaturation: .hueSaturation
        case .curves: .curves
        case .lut3d: .lut3d
        case .glare: .glare
        case .mist: .mist
        case .lens: .lens
        }
    }

    public var requiredPasses: Set<RenderPass> {
        switch self {
        case .mist: [.depth]
        default: []
        }
    }

    func validate(prefix: String) throws {
        switch self {
        case .exposure(let v): try v.validate(prefix: prefix)
        case .cdl(let v): try v.validate(prefix: prefix)
        case .contrast(let v): try v.validate(prefix: prefix)
        case .hueSaturation(let v): try v.validate(prefix: prefix)
        case .curves(let v): try v.validate(prefix: prefix)
        case .lut3d(let v): try v.validate(prefix: prefix)
        case .glare(let v): try v.validate(prefix: prefix)
        case .mist(let v): try v.validate(prefix: prefix)
        case .lens(let v): try v.validate(prefix: prefix)
        }
    }
}

/// One grading or compositing layer in a `CompositeStack`.
/// Encoded as a flat JSON object discriminated by `"kind"`, omitting all `nil` fields.
public struct CompositeLayer: Codable, Equatable, Sendable {
    public static let maximumNameLength = 160
    public static let opacityRange: ClosedRange<Float> = 0...1
    private static let headerKeys: Set<String> = ["id", "name", "enabled", "opacity", "blend", "mask", "kind"]

    public var id: String?
    public var name: String?
    public var enabled: Bool?
    public var opacity: Float?
    public var blend: CompositeBlend?
    public var mask: CompositeMask?
    public var kind: CompositeLayerKind

    public init(id: String? = nil, name: String? = nil, enabled: Bool? = nil, opacity: Float? = nil,
                blend: CompositeBlend? = nil, mask: CompositeMask? = nil, kind: CompositeLayerKind) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.opacity = opacity
        self.blend = blend
        self.mask = mask
        self.kind = kind
    }

    public var isEnabled: Bool { enabled != false }
    public var effectiveOpacity: Float { opacity ?? 1 }
    public var effectiveBlend: CompositeBlend { blend ?? .normal }

    public var requiredPasses: Set<RenderPass> {
        guard isEnabled, effectiveOpacity > 0 else { return [] }
        return kind.requiredPasses.union(mask?.requiredPasses ?? [])
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        guard let rawKind = try container.decodeIfPresent(String.self, forKey: AnyCodingKey("kind")) else {
            let names = CompositeLayerKind.Tag.allCases.map(\.rawValue).joined(separator: ", ")
            throw CompositeError("layer.kind: missing required field; allowed \(names)")
        }
        guard let tag = CompositeLayerKind.Tag(rawValue: rawKind) else {
            let names = CompositeLayerKind.Tag.allCases.map(\.rawValue).joined(separator: ", ")
            throw CompositeError("layer.kind: found \"\(rawKind)\"; allowed \(names)")
        }
        id = try container.decodeIfPresent(String.self, forKey: AnyCodingKey("id"))
        name = try container.decodeIfPresent(String.self, forKey: AnyCodingKey("name"))
        enabled = try container.decodeIfPresent(Bool.self, forKey: AnyCodingKey("enabled"))
        opacity = try container.decodeIfPresent(Float.self, forKey: AnyCodingKey("opacity"))
        if let rawBlend = try container.decodeIfPresent(String.self, forKey: AnyCodingKey("blend")) {
            guard let parsed = CompositeBlend(rawValue: rawBlend) else {
                let names = CompositeBlend.allCases.map(\.rawValue).joined(separator: ", ")
                throw CompositeError("layer.blend: found \"\(rawBlend)\"; allowed \(names)")
            }
            blend = parsed
        }
        mask = try container.decodeIfPresent(CompositeMask.self, forKey: AnyCodingKey("mask"))
        let allowed: Set<String>
        switch tag {
        case .exposure: allowed = Self.headerKeys.union(ExposureGrade.allowedKeys)
        case .cdl: allowed = Self.headerKeys.union(CDLGrade.allowedKeys)
        case .contrast: allowed = Self.headerKeys.union(ContrastGrade.allowedKeys)
        case .hueSaturation: allowed = Self.headerKeys.union(HueSaturationGrade.allowedKeys)
        case .curves: allowed = Self.headerKeys.union(CurvesGrade.allowedKeys)
        case .lut3d: allowed = Self.headerKeys.union(LUT3DGrade.allowedKeys)
        case .glare: allowed = Self.headerKeys.union(GlareGrade.allowedKeys)
        case .mist: allowed = Self.headerKeys.union(MistGrade.allowedKeys)
        case .lens: allowed = Self.headerKeys.union(LensGrade.allowedKeys)
        }
        try container.rejectUnknown(allowed, context: "layer(\(tag.rawValue))")
        switch tag {
        case .exposure: kind = .exposure(try ExposureGrade(from: decoder))
        case .cdl: kind = .cdl(try CDLGrade(from: decoder))
        case .contrast: kind = .contrast(try ContrastGrade(from: decoder))
        case .hueSaturation: kind = .hueSaturation(try HueSaturationGrade(from: decoder))
        case .curves: kind = .curves(try CurvesGrade(from: decoder))
        case .lut3d: kind = .lut3d(try LUT3DGrade(from: decoder))
        case .glare: kind = .glare(try GlareGrade(from: decoder))
        case .mist: kind = .mist(try MistGrade(from: decoder))
        case .lens: kind = .lens(try LensGrade(from: decoder))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: AnyCodingKey.self)
        try container.encodeIfPresent(id, forKey: AnyCodingKey("id"))
        try container.encodeIfPresent(name, forKey: AnyCodingKey("name"))
        try container.encodeIfPresent(enabled, forKey: AnyCodingKey("enabled"))
        try container.encodeIfPresent(opacity, forKey: AnyCodingKey("opacity"))
        try container.encodeIfPresent(blend, forKey: AnyCodingKey("blend"))
        try container.encodeIfPresent(mask, forKey: AnyCodingKey("mask"))
        try container.encode(kind.tag.rawValue, forKey: AnyCodingKey("kind"))
        switch kind {
        case .exposure(let v): try v.encode(to: encoder)
        case .cdl(let v): try v.encode(to: encoder)
        case .contrast(let v): try v.encode(to: encoder)
        case .hueSaturation(let v): try v.encode(to: encoder)
        case .curves(let v): try v.encode(to: encoder)
        case .lut3d(let v): try v.encode(to: encoder)
        case .glare(let v): try v.encode(to: encoder)
        case .mist(let v): try v.encode(to: encoder)
        case .lens(let v): try v.encode(to: encoder)
        }
    }

    func validate(index: Int) throws {
        let prefix = "layers[\(index)]"
        if let id, id.isEmpty || id.count > Self.maximumNameLength {
            throw CompositeError("\(prefix).id: must be 1...\(Self.maximumNameLength) characters")
        }
        if let name, name.count > Self.maximumNameLength {
            throw CompositeError("\(prefix).name: must be at most \(Self.maximumNameLength) characters")
        }
        if let opacity { try CompositeValidation.finite(opacity, in: Self.opacityRange, field: "\(prefix).opacity") }
        try mask?.validate(prefix: prefix)
        try kind.validate(prefix: prefix)
    }

    func label(index: Int) -> String {
        if let name, !name.isEmpty { return "\"\(name)\" (layers[\(index)])" }
        return "layers[\(index)] (\(kind.tag.rawValue))"
    }
}

/// An ordered, portable, scene-linear HDR grading and compositing stack.
public struct CompositeStack: Codable, Equatable, Sendable {
    public static let maximumLayers = 64
    public static let exposureRange: ClosedRange<Float> = -24...24

    public var enabled: Bool?
    public var transform: DisplayTransform?
    public var exposure: Float?
    /// Optional high-fidelity primary guides for live and offline masks.
    public var passPolicy: PassPolicy?
    public var passSamples: Int?
    public var layers: [CompositeLayer]
    public var graph: CompositeGraph?
    /// Gamut for linear grading and graph operations. Omitted in legacy documents.
    public var workingSpace: SceneColorSpace?

    public init(enabled: Bool? = nil, transform: DisplayTransform? = nil, exposure: Float? = nil,
                passPolicy: PassPolicy? = nil, passSamples: Int? = nil, layers: [CompositeLayer] = [], graph: CompositeGraph? = nil,
                workingSpace: SceneColorSpace? = nil) {
        self.enabled = enabled
        self.transform = transform
        self.exposure = exposure
        self.passPolicy = passPolicy
        self.passSamples = passSamples
        self.layers = layers
        self.graph = graph
        self.workingSpace = workingSpace
    }

    public var isEnabled: Bool { enabled != false }

    public var isValid: Bool { (try? validate()) != nil }

    /// Auxiliary render passes needed by the enabled, nonzero-opacity layers of this stack.
    public var requiredPasses: Set<RenderPass> {
        guard isEnabled else { return [] }
        let nodes = graph?.activeNodes ?? []
        var passes = Set<RenderPass>()
        if graph == nil || nodes.contains(where: { $0.kind == .stack }) {
            for layer in layers { passes.formUnion(layer.requiredPasses) }
        }
        for node in nodes { passes.formUnion(node.requiredPasses) }
        return passes
    }

    /// Unique layer and baked image input LUTs, including render dependencies.
    public func lutPaths(includeDisabled: Bool = false) -> [String] {
        var seen = Set<String>()
        var result = [String]()
        let nodes = includeDisabled ? graph?.nodes ?? [] : graph?.activeNodes ?? []
        let useStack = includeDisabled || graph == nil || nodes.contains { $0.kind == .stack }
        let referenced = (useStack ? layers : []) + nodes.compactMap(\.layer)
        for layer in referenced where includeDisabled || (isEnabled && layer.isEnabled && layer.effectiveOpacity > 0) {
            if case .lut3d(let lut) = layer.kind, seen.insert(lut.path).inserted {
                result.append(lut.path)
            }
        }
        for node in nodes where includeDisabled || isEnabled {
            if let bake = node.ocio, seen.insert(bake.path).inserted { result.append(bake.path) }
        }
        return result
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        try container.rejectUnknown(["enabled", "transform", "exposure", "passPolicy", "passSamples", "layers", "graph", "workingSpace"], context: "grade")
        workingSpace = try container.decodeIfPresent(SceneColorSpace.self, forKey: AnyCodingKey("workingSpace"))
        enabled = try container.decodeIfPresent(Bool.self, forKey: AnyCodingKey("enabled"))
        if let rawTransform = try container.decodeIfPresent(String.self, forKey: AnyCodingKey("transform")) {
            guard let parsed = DisplayTransform(rawValue: rawTransform) else {
                let names = DisplayTransform.allCases.map(\.rawValue).joined(separator: ", ")
                throw CompositeError("grade.transform: found \"\(rawTransform)\"; allowed \(names)")
            }
            transform = parsed
        }
        exposure = try container.decodeIfPresent(Float.self, forKey: AnyCodingKey("exposure"))
        passPolicy = try container.decodeIfPresent(PassPolicy.self, forKey: AnyCodingKey("passPolicy"))
        passSamples = try container.decodeIfPresent(Int.self, forKey: AnyCodingKey("passSamples"))
        layers = try container.decodeIfPresent([CompositeLayer].self, forKey: AnyCodingKey("layers")) ?? []
        graph = try container.decodeIfPresent(CompositeGraph.self, forKey: AnyCodingKey("graph"))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: AnyCodingKey.self)
        try container.encodeIfPresent(enabled, forKey: AnyCodingKey("enabled"))
        try container.encodeIfPresent(transform, forKey: AnyCodingKey("transform"))
        try container.encodeIfPresent(exposure, forKey: AnyCodingKey("exposure"))
        try container.encodeIfPresent(passPolicy, forKey: AnyCodingKey("passPolicy"))
        try container.encodeIfPresent(passSamples, forKey: AnyCodingKey("passSamples"))
        try container.encode(layers, forKey: AnyCodingKey("layers"))
        try container.encodeIfPresent(graph, forKey: AnyCodingKey("graph"))
        try container.encodeIfPresent(workingSpace, forKey: AnyCodingKey("workingSpace"))
    }

    public func validate() throws {
        if let exposure {
            try CompositeValidation.finite(exposure, in: Self.exposureRange, field: "exposure")
        }
        if let passSamples, !(1...256).contains(passSamples) {
            throw CompositeError("grade.passSamples must be 1...256")
        }
        guard layers.count <= Self.maximumLayers else {
            throw CompositeError("layers: has \(layers.count) layers; allowed 0...\(Self.maximumLayers)")
        }
        for (i, layer) in layers.enumerated() {
            try layer.validate(index: i)
        }
        try graph?.validate()
    }
}

enum CompositeValidation {
    static func finite(_ value: Float, in range: ClosedRange<Float>, field: String) throws {
        guard value.isFinite && range.contains(value) else {
            throw CompositeError("\(field): found \(value); allowed \(range.lowerBound)...\(range.upperBound)")
        }
    }
}

struct AnyCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension KeyedDecodingContainer where Key == AnyCodingKey {
    func rejectUnknown(_ allowed: Set<String>, context: String) throws {
        for key in allKeys.sorted(by: { $0.stringValue < $1.stringValue }) where !allowed.contains(key.stringValue) {
            let valid = allowed.sorted().joined(separator: ", ")
            throw CompositeError("\(context).\(key.stringValue): unexpected field; allowed \(valid)")
        }
    }
}
