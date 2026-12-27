import Foundation

/// An ordered list of shots to render offline. Every field except `output` is
/// optional; `plan()` applies the documented defaults and rejects anything
/// out of range before a frame is rendered.
public struct RenderJob: Codable, Sendable, Equatable {
    public static let maximumItems = 256
    public var items: [RenderJobItem]

    public init(items: [RenderJobItem]) { self.items = items }

    public func plans() throws -> [RenderJobPlan] {
        guard (1...Self.maximumItems).contains(items.count) else {
            throw RenderJobError("A job needs 1...\(Self.maximumItems) items")
        }
        let plans = try items.enumerated().map { i, item in
            do { return try item.plan() } catch let error as RenderJobError { throw RenderJobError("items[\(i)]: \(error.message)") }
        }
        var outputs = Set<String>()
        for plan in plans where !outputs.insert(plan.output).inserted {
            throw RenderJobError("Two items write \(plan.output)")
        }
        return plans
    }
}

extension RenderJob {
    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// Unknown fields are errors, so a misspelt setting never renders silently with its default.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        if let key = container.allKeys.first(where: { $0.stringValue != "items" }) {
            throw RenderJobError("Unexpected job field \(key.stringValue)")
        }
        let fields = Mirror(reflecting: RenderJobItem(output: "")).children
        let known = Set(fields.compactMap(\.label))
        let whole = Set(fields.filter { type(of: $0.value) == Int?.self || type(of: $0.value) == [Int]?.self }.compactMap(\.label))
        var list = try container.nestedUnkeyedContainer(forKey: Key("items"))
        var items = [RenderJobItem]()
        while !list.isAtEnd {
            let element = try list.superDecoder()
            let item = try element.container(keyedBy: Key.self)
            if let key = item.allKeys.first(where: { !known.contains($0.stringValue) }) {
                throw RenderJobError("items[\(items.count)]: unexpected field \(key.stringValue)")
            }
            if let key = item.allKeys.first(where: { $0.stringValue == "fps" }), (try? item.decode(Int.self, forKey: key)) == nil {
                let found = (try? item.decode(Double.self, forKey: key)).map { "\($0)" }
                    ?? (try? item.decode(String.self, forKey: key)).map { "\"\($0)\"" } ?? "another value"
                throw RenderJobError("items[\(items.count)].fps: expected an integer numerator, found \(found). "
                                     + "For 24000/1001 use fps 24000 and fpsDenominator 1001.")
            }
            // JSONDecoder reports a fraction in an integer field without its path, so name it here.
            for key in item.allKeys where whole.contains(key.stringValue) {
                let values = (try? item.decode([Double].self, forKey: key)) ?? (try? item.decode(Double.self, forKey: key)).map { [$0] } ?? []
                guard let value = values.first(where: { $0 != $0.rounded() }) else { continue }
                throw RenderJobError("items[\(items.count)].\(key.stringValue): expected a whole number, found \(value)")
            }
            items.append(try RenderJobItem(from: element))
        }
        self.items = items
    }

    /// Decode a job, naming the field of any value of the wrong type.
    public static func decode(_ data: Data) throws -> RenderJob {
        do { return try JSONDecoder().decode(RenderJob.self, from: data) }
        catch let error as CompositeError { throw RenderJobError("grade: \(error.message)") }
        catch let error as DecodingError {
            if case .dataCorrupted(let context) = error,
               let key = context.codingPath.last(where: { $0.intValue == nil }), let values = choices[key.stringValue] {
                throw RenderJobError("\(DecodingError.path(context.codingPath)): expected one of \(values.joined(separator: ", "))")
            }
            throw RenderJobError(error.fieldMessage)
        }
    }

    /// Fields that take one of a set of names.
    static let choices: [String: [String]] = [
        "renderer": RenderJobRenderer.allCases.map(\.rawValue), "codec": MovieCodec.allCases.map(\.rawValue),
        "transform": DisplayTransform.allCases.map(\.rawValue), "compression": EXRCompression.allCases.map(\.rawValue),
        "pixelType": EXRPixelType.allCases.map(\.rawValue), "subTick": SubTickMode.allCases.map(\.rawValue),
        "shutterCurve": ShutterCurve.allCases.map(\.rawValue), "masteringPrimaries": MasteringPrimaries.allCases.map(\.rawValue),
        "passes": RenderPass.allCases.map(\.rawValue), "exrLayout": EXRLayout.allCases.map(\.rawValue),
        "passPolicy": PassPolicy.allCases.map(\.rawValue),
        "transport": RayTransport.allCases.map(\.rawValue)
    ]
}

public enum RenderJobRenderer: String, Codable, CaseIterable, Sendable {
    /// Metal rasterization (macOS), the movie default.
    case metal
    /// Portable CPU rasterization.
    case software
    /// Metal hardware path tracing (macOS, ray-tracing GPU).
    case metalPath
    /// Portable CPU path tracing.
    case cpuPath

    public var traces: Bool { self == .metalPath || self == .cpuPath }

    /// The Metal kernel tracks one absorbing solid and a separate water flag.
    public func supports(_ transport: RayTransport) -> Bool {
        transport == .standard || self == .cpuPath
    }
}

/// Movie codecs. HEVC is 10-bit Main10; both ProRes flavours are 10-bit or deeper.
public enum MovieCodec: String, Codable, CaseIterable, Sendable {
    case h264, hevc10, prores422HQ, prores4444

    public var supportsHDR: Bool { self != .h264 }
    public var requiresMOV: Bool { self == .prores422HQ || self == .prores4444 }
}

public struct RenderJobItem: Codable, Sendable, Equatable {
    public var name: String?
    /// Scene file, project folder or project manifest, relative to the job file.
    public var scene: String?
    /// Cutscene to play from its first tick.
    public var sequence: String?
    /// Simulation ticks to advance before the first frame, 0...216000.
    public var startTick: Int?
    /// Clip length in 60 Hz ticks. Omit for the remaining sequence or replay.
    public var ticks: Int?
    public var width, height: Int?
    public var scale, exposure: Float?
    public var fps: Int?
    public var fpsDenominator: Int?
    public var pictureRate: PictureRate {
        get { PictureRate(fps ?? 30, denominator: fpsDenominator ?? 1) }
        set {
            fps = newValue.numerator
            fpsDenominator = newValue.denominator == 1 ? nil : newValue.denominator
        }
    }
    public var shutter: Double?
    public var renderer: RenderJobRenderer?
    /// Omitted in existing jobs. Nested transport is an offline CPU option.
    public var transport: RayTransport?
    public var samples, bounces: Int?
    public var denoise: Bool?
    /// Motion-compensated beauty history for path-traced PNG sequences and movies.
    /// Zero (the default) keeps every pose independent. One uses the full confidence-weighted blend.
    public var temporalDenoise: Float?
    /// Cap on the bounced light a path sample adds past its first blurry surface. Omit for the unbiased image.
    public var clamp: Float?
    /// Relative standard error threshold (`0.0001...1.0`) for deterministic adaptive sampling (path tracers only).
    public var noiseThreshold: Float?
    /// Minimum samples per pixel (`1...samples`) when `noiseThreshold` is set (default `min(samples, 16)`).
    public var minSamples: Int?
    public var passes: [RenderPass]?
    /// Also write each pass to its own EXR beside the frame.
    public var passFiles: Bool?
    /// Matte coverage samples per pixel axis, 1...8.
    public var matteSamples: Int?
    /// Rays per pixel for passes sampled like the beauty, 1...256. Omit for one ray through each pixel centre.
    public var passSamples: Int?
    public var passPolicy: PassPolicy?
    /// `name.####.exr`/`.png` sequence pattern, or a `.mov`/`.mp4` movie.
    public var output: String
    public var codec: MovieCodec?
    public var transform: DisplayTransform?
    /// Optional per-item compositing stack, replacing any shot or scene grade when set.
    public var grade: CompositeStack?
    /// The mastering display of a PQ or HLG movie: a named gamut with D65 white, or red, green, blue and white xy.
    public var masteringPrimaries: MasteringPrimaries?
    public var masteringChromaticities: [Double]?
    /// Its black and peak luminance in cd/m².
    public var masteringLuminance: [Double]?
    /// Content light levels in cd/m², or `measureLightLevel` to compute them from the frames.
    public var maxCLL, maxFALL: Int?
    public var measureLightLevel: Bool?
    public var compression: EXRCompression?
    /// Flat EXR frame storage. Omit for one scanline image with all passes.
    public var exrLayout: EXRLayout?
    /// Store every EXR channel as `half` or `float`. Omit for half colour with float depth and motion.
    public var pixelType: EXRPixelType?
    public var firstFrame: Int?
    /// Reuse only frames with matching render inputs and verified output hashes. Default true.
    public var resume: Bool?
    /// Explicitly replace existing output, including unverified sequence files. Default false.
    public var overwrite: Bool?
    public var audio, hud: Bool?
    /// A shot of `sequence`, or `*` for every shot of the sequence or edit.
    /// `{sequence}`, `{shot}` and `{edit}` in `output` name each render.
    public var shot: String?
    /// Render a named edit with its transitions instead of one sequence.
    public var edit: String?
    /// Extra ticks rendered before and after a shot, for conforming.
    public var handles: Int?
    /// Render one pose per shot or clip and hold it: a fast timing preview.
    public var animatic: Bool?
    /// One PNG tiling a frame from every shot of the sequence or clip of the edit.
    public var contactSheet: Bool?
    /// A baked simulation cache to play instead of stepping; `{sequence}`
    /// names one per sequence. See Docs/SimulationCache.md.
    public var cache: String?
    /// Bake or resume `cache` before rendering when it is missing, partial or stale.
    public var bake: Bool?
    /// Presentation between 60 Hz ticks: nearest, blend or velocity.
    public var subTick: SubTickMode?
    /// Stratified time samples per frame across the shutter, 1...64.
    public var shutterSamples: Int?
    public var shutterCurve: ShutterCurve?
    /// Render only frames `[first, last]`, numbered as in the output files.
    public var frameRange: [Int]?

    public init(output: String) { self.output = output }

    public func plan() throws -> RenderJobPlan { try RenderJobPlan(self) }
}

public struct RenderJobError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A validated item with every default applied.
public struct RenderJobPlan: Sendable, Equatable {
    public enum Format: String, Sendable { case exr, png, movie }

    public let item: RenderJobItem
    public let name, output: String
    public let format: Format
    public let settings: RenderSettings
    public let fps, startTick, samples, bounces, matteSamples, firstFrame: Int
    public var pictureRate: PictureRate { item.pictureRate }
    public let ticks: Int?
    public let shutter: Double
    public let renderer: RenderJobRenderer
    public let denoise, passFiles, resume, overwrite, audio, hud: Bool
    public let clamp: Float?
    public let noiseThreshold: Float?
    public let minSamples: Int?
    public let passes: [RenderPass]
    public let codec: MovieCodec
    public let transform: DisplayTransform
    public let compression: EXRCompression
    public let handles: Int
    public let animatic, contactSheet: Bool
    /// True when `transform` was left to the shot's own.
    public let defaultTransform: Bool

    public static func == (a: Self, b: Self) -> Bool { a.item == b.item }

    init(_ item: RenderJobItem) throws {
        func check(_ condition: Bool, _ message: @autoclosure () -> String) throws {
            if !condition { throw RenderJobError(message()) }
        }
        self.item = item
        output = item.output
        let ext = (output as NSString).pathExtension.lowercased()
        switch ext {
        case "exr": format = .exr
        case "png": format = .png
        case "mov", "mp4": format = .movie
        default: throw RenderJobError("output must end in .exr, .png, .mov or .mp4")
        }
        name = item.name ?? ((output as NSString).lastPathComponent as NSString).deletingPathExtension
        try check(!output.isEmpty && !output.contains("\0"), "output must be a path")
        let width = item.width ?? 1920, height = item.height ?? 1080
        do {
            settings = try RenderSettings(width: width, height: height, scale: item.scale ?? 1, exposure: item.exposure ?? 0)
        } catch { throw RenderJobError(error.localizedDescription) }
        fps = item.fps ?? 30
        let rate = item.pictureRate
        try check(item.fpsDenominator == nil || item.fps != nil, "fpsDenominator needs an explicit fps numerator")
        try check(rate.supported, "fps must be one of \(PictureRate.options). Use fps and fpsDenominator for fractions.")
        shutter = item.shutter ?? 0
        do { if !Self.samplesTime(item) { try MovieShutter.validate(shutter, fps: fps, fpsDenominator: rate.denominator) } }
        catch { throw RenderJobError(String(describing: error)) }
        try Self.checkTiming(item, format: format)
        startTick = item.startTick ?? 0
        try check((0...216_000).contains(startTick), "startTick must be 0...216000")
        ticks = item.ticks
        if let ticks { try check((1...216_000).contains(ticks), "ticks must be 1...216000") }
        try check(item.sequence?.isEmpty != true, "sequence must not be empty")
        try Self.checkShots(item, format: format)
        handles = item.handles ?? 0
        animatic = item.animatic ?? false
        contactSheet = item.contactSheet ?? false
        defaultTransform = item.transform == nil
        renderer = item.renderer ?? .metal
        try check(renderer.supports(item.transport ?? .standard), "offline transport requires the cpuPath renderer")
        samples = item.samples ?? 64
        bounces = item.bounces ?? 3
        denoise = item.denoise ?? false
        clamp = item.clamp
        noiseThreshold = item.noiseThreshold
        minSamples = item.minSamples
        let traces = renderer.traces
        try check(item.clamp.map { traces && $0 > 0 && $0 <= 65504 } ?? true, "clamp is above 0, at most 65504, with metalPath or cpuPath")
        if !renderer.traces {
            try check(item.samples == nil && item.bounces == nil && item.denoise == nil
                      && item.noiseThreshold == nil && item.minSamples == nil,
                      "samples, bounces, denoise, noiseThreshold and minSamples need the metalPath or cpuPath renderer")
        }
        try check(RayRenderer.sampleRange.contains(samples), "samples must be \(RayRenderer.sampleRange)")
        try check(RayRenderer.bounceRange.contains(bounces), "bounces must be \(RayRenderer.bounceRange)")
        if item.noiseThreshold != nil || item.minSamples != nil {
            do {
                _ = try AdaptiveSampling.resolve(noiseThreshold: item.noiseThreshold, minSamples: item.minSamples, samples: samples)
            } catch let error as AdaptiveSamplingError {
                throw RenderJobError(error.message)
            }
        }
        try check(!denoise || renderer == .metalPath, "denoise needs the metalPath renderer")
        if let strength = item.temporalDenoise {
            try check((0...1).contains(strength), "temporalDenoise must be 0...1")
            if strength > 0 {
                try check(renderer.traces, "temporalDenoise needs the metalPath or cpuPath renderer")
                try check(format != .exr, "temporalDenoise only filters PNG or movie beauty. EXR stays scene-linear and independent")
                try check((item.edit == nil || item.shot == "*") && !animatic && !contactSheet,
                          "temporalDenoise needs a sequence or a shot. Render edit shots separately with shot *")
                try check(shutter == 0 || item.shutterSamples != nil,
                          "temporalDenoise with an open shutter needs explicit shutterSamples")
                try check(item.hud != true, "temporalDenoise does not combine with the whole-tick movie HUD")
                try check(settings.renderWidth * settings.renderHeight <= TemporalDenoiser.maximumPixels,
                          "temporalDenoise supports at most \(TemporalDenoiser.maximumPixels) internal pixels. Reduce size or scale")
            }
        }
        passes = Array(Set(item.passes ?? [])).sorted()
        try check(passes.count == item.passes?.count ?? 0, "passes must not repeat")
        passFiles = item.passFiles ?? (format == .png && !passes.isEmpty)
        try check(format != .png || passes.isEmpty || passFiles, "PNG passes need separate EXR files; omit passFiles or set it true")
        matteSamples = item.matteSamples ?? 3
        try check((1...8).contains(matteSamples), "matteSamples must be 1...8")
        try check(item.matteSamples == nil || passes.contains(.object), "matteSamples needs the object pass")
        try Self.checkPassSamples(item)
        try Self.checkPixelType(item)
        if let layout = item.exrLayout {
            try check(format == .exr, "exrLayout applies to EXR frames")
            try check(!layout.isMultipart || !passes.isEmpty, "multipart EXR needs at least one pass beside beauty")
        }
        try Self.checkHDR(item)
        if let grade = item.grade {
            do { try grade.validate() } catch let error as CompositeError { throw RenderJobError("grade: \(error.message)") }
        }
        firstFrame = item.firstFrame ?? 1
        try check((0...9_999_999).contains(firstFrame), "firstFrame must be 0...9999999")
        resume = item.resume ?? true
        overwrite = item.overwrite ?? false
        audio = item.audio ?? (format == .movie)
        hud = item.hud ?? false
        codec = item.codec ?? .h264
        compression = item.compression ?? .preferred
        try check(compression.isAvailable, "\(compression.rawValue) compression is unavailable on this platform")
        switch format {
        case .exr, .png:
            if item.contactSheet == true {
                try check(!output.contains("#"), "a contact sheet is one image; remove the # pattern")
            } else {
                try check(output.contains("#"), "sequence output needs a #### frame-number pattern")
                try check(Self.digits(output) != nil, "use one run of 1...8 # characters for the frame number")
            }
            try check(item.codec == nil && item.audio == nil && item.hud == nil, "codec, audio and hud apply to movies")
            transform = item.transform ?? (format == .exr ? .linear : .filmic)
            if format == .exr {
                try check(transform == .linear, "EXR stores scene-linear values; use transform linear or a PNG/movie output")
            } else {
                try check(transform.isSDR, "PNG uses filmic, filmicRec709, agx or agxPunchy")
                try check(item.compression == nil, "compression applies to EXR")
            }
        case .movie:
            try check(!output.contains("#"), "movies are one file; remove the # pattern")
            try check(passes.isEmpty && item.passFiles == nil, "write passes with an EXR or PNG sequence")
            try check(item.compression == nil && item.firstFrame == nil && item.resume == nil,
                      "compression, firstFrame and resume apply to sequences")
            try check(width.isMultiple(of: 2) && height.isMultiple(of: 2), "movies need even dimensions")
            try check(!codec.requiresMOV || ext == "mov", "ProRes needs a .mov output")
            transform = item.transform ?? .filmic
            try check(transform != .linear, "movies need a display transform; write EXR for scene-linear output")
            try check(!transform.isHDR || codec.supportsHDR, "PQ and HLG need hevc10, prores422HQ or prores4444")
            try check(!hud || !transform.isHDR, "the HUD is SDR; omit hud for PQ or HLG")
        }
    }

    /// Length of the single run of `#` characters, or nil.
    static func digits(_ pattern: String) -> Int? {
        let runs = pattern.split(omittingEmptySubsequences: true) { $0 != "#" }
        guard runs.count == 1, let run = runs.first, (1...8).contains(run.count) else { return nil }
        return run.count
    }

    /// Frame file path; a pass name is inserted just before the number.
    public func path(frame index: Int, pass: RenderPass? = nil) -> String {
        let count = Self.digits(output) ?? 4
        let range = output.range(of: String(repeating: "#", count: count))!
        let number = String(firstFrame + index)
        let padded = String(repeating: "0", count: max(0, count - number.count)) + number
        let prefix = String(output[..<range.lowerBound]) + (pass.map { $0.rawValue + "." } ?? "")
        var suffix = String(output[range.upperBound...])
        if pass != nil && format == .png { suffix = suffix.dropLast(4) + ".exr" }
        return prefix + padded + suffix
    }

    /// Frames for a clip of this many ticks at this plan's rate.
    public func frames(ticks: Int) -> Int { frames(ticks: ticks, origin: 0) }

    /// Supply the shot's absolute first tick to keep the phase of its handles.
    public func frames(ticks: Int, origin: Int) -> Int {
        schedule(ticks: ticks, origin: origin).frames
    }

    func schedule(ticks: Int, origin: Int = 0) -> MovieShutter {
        MovieShutter(ticks: ticks, fps: fps, fpsDenominator: pictureRate.denominator, degrees: animatic ? 0 : shutter,
                     frameAligned: item.edit != nil || item.shot != nil || animatic, origin: item.shot == nil ? 0 : origin)
    }
}

extension RenderJobPlan {
    /// Shot, edit, handle, animatic and contact-sheet fields, checked before the scene loads.
    static func checkShots(_ item: RenderJobItem, format: Format) throws {
        func check(_ condition: Bool, _ message: String) throws { if !condition { throw RenderJobError(message) } }
        let every = item.shot == "*"
        try check(item.shot?.isEmpty != true && item.edit?.isEmpty != true, "shot and edit must not be empty")
        if item.shot != nil { try check(item.sequence != nil || (every && item.edit != nil), "shot needs a sequence, or * with an edit") }
        if item.edit != nil { try check(item.sequence == nil, "give an edit or a sequence, not both") }
        if item.shot != nil || item.edit != nil {
            try check(item.startTick == nil && item.ticks == nil, "shots and edits set their own range; omit startTick and ticks")
        }
        try check((0...216_000).contains(item.handles ?? 0), "handles must be 0...216000 ticks")
        try check(item.handles == nil || item.shot != nil, "handles apply to shot renders")
        if every { try check(item.output.contains("{shot}"), "rendering every shot needs {shot} in output") }
        if item.animatic == true || item.contactSheet == true {
            try check(item.passes == nil && item.passFiles == nil && item.matteSamples == nil && item.passSamples == nil,
                      "animatics and contact sheets render beauty only; omit passes and pass settings")
        }
        if item.animatic == true {
            try check(item.edit != nil || item.sequence != nil, "animatic needs an edit or a sequence")
            try check(item.shot == nil, "an animatic covers the whole edit or sequence; omit shot")
            try check((item.shutter ?? 0) == 0, "an animatic holds still frames; omit shutter")
        }
        if item.contactSheet == true {
            try check(format == .png, "a contact sheet is one .png")
            try check(item.edit != nil || item.sequence != nil, "contactSheet needs an edit or a sequence")
            try check(item.shot == nil && item.animatic == nil && item.shutter == nil && item.fps == nil && item.fpsDenominator == nil,
                      "a contact sheet takes one frame per shot; omit shot, animatic, fps and shutter")
        }
    }

    /// The ticks a shot render covers: the shot plus handles, inside the sequence.
    public func range(of shot: Shot, in sequence: Cutscene) -> Range<Int> {
        EditFrameGrid(pictureRate).padded(shot, handles: handles, duration: sequence.duration)
    }

    /// Shots and grades select their own transform unless the item names one.
    /// Precedence: job transform > job grade > shot transform > shot grade > scene grade > default.
    public func transform(for shot: Shot?, environment: SceneEnvironment? = nil) -> DisplayTransform {
        guard defaultTransform, format != .exr else { return transform }
        let chosen = DisplayTransform.selected(shot: shot?.transform, grade: grade(for: shot, environment: environment),
                                               jobGrade: item.grade != nil)
        return deliveryView(chosen)
    }

    /// Never let an inherited linear view reach an integer encoder. HDR needs
    /// a deep codec and cannot include the SDR-only game HUD.
    func deliveryView(_ selected: DisplayTransform) -> DisplayTransform {
        if selected == .linear { return .filmic }
        if selected.isHDR && (format != .movie || !codec.supportsHDR || hud) { return .filmic }
        return selected
    }

    /// Winning enabled grade for this item, shot and scene (job > shot > scene).
    public func grade(for shot: Shot?, environment: SceneEnvironment?) -> CompositeStack? {
        Compositor.activeGrade(item: item.grade, shot: shot?.grade, environment: environment?.grade)
    }

    /// The output exposure for a shot: the item's plus the shot's, when displayed.
    public func settings(for shot: Shot?) throws -> RenderSettings {
        guard format != .exr, let ev = shot?.exposure, ev != 0 else { return settings }
        return try RenderSettings(width: settings.width, height: settings.height, scale: settings.scale,
                                  exposure: min(24, max(-24, settings.exposure + ev)))
    }
}

extension RenderJobItem {
    /// Replace `{sequence}`, `{shot}` and `{edit}` in the output. Path
    /// separators in names become underscores so a render stays in its folder.
    public func naming(sequence: String?, shot: String?, edit: String?) -> RenderJobItem {
        func safe(_ name: String) -> String {
            var text = String(name.map { "/\\:".contains($0) ? "_" : $0 })
            if text.hasPrefix(".") { text = "_" + text.dropFirst() }
            return text
        }
        var copy = self
        for (token, value) in [("{sequence}", sequence), ("{shot}", shot), ("{edit}", edit)] {
            if let value { copy.output = copy.output.replacingOccurrences(of: token, with: safe(value)) }
        }
        return copy
    }
}
