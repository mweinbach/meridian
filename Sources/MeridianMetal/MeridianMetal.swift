#if os(macOS)
import AppKit
import MetalKit
import QuartzCore
import Meridian

private let usage = """
Usage: meridian-metal [--version] [--scene PATH] [--scale 0.1...4] [--exposure EV] [--edr] [--smoke]
  [--metal4 | --classic] [--metalfx] [--view fly|firstPerson|thirdPerson] [--ticks N]
  [--raytrace | --cpu-trace] [--samples 1...4096] [--bounces 1...16] [--denoise | --raw]
  [--capture PATH.png|PATH.hdr|PATH.pfm|PATH.exr --size WIDTHxHEIGHT] [--portrait] [--hud] [--mute]
  [--sequence NAME [--shot NAME|*] | --edit NAME [--animatic]] [--preset NAME] [--replay PATH.json] [--movie PATH.mp4|PATH.mov --fps RATE --duration SECONDS --shutter DEGREES]
  [--codec h264|hevc10|prores422HQ|prores4444] [--transform filmic|filmicRec709|agx|agxPunchy|pq|hlg|linear]
  [--mastering rec709|p3D65|rec2020:BLACK:PEAK] [--light-level MAXCLL:MAXFALL|measure]
  [--frames PATH.####.exr|PATH.####.png --passes depth,normal,albedo,emission,motion,object [--pass-samples 1...256] [--pass-policy surface|visible]
   [--exr-compression none|rle|zips|zip|piz] [--exr-type half|float] [--exr-layout scanline|tiled|multipart|tiledMultipart]]
  [--job PATH.json] [--benchmark FRAMES | --benchmark-live FRAMES] [--warmup FRAMES]
  [--farm create|worker|status|pause|resume|cancel|verify DIR ...] See Docs/SharedRendering.md.
  [--cache PATH.mcache [--bake-cache]] [--subtick nearest|blend|velocity] [--shutter-samples 1...64]
  [--shutter-curve box|triangle|cosine] [--frame-range FIRST-LAST] [--baked DIR]
1 free flight, 2 first person, 3 third person. WASD move, Shift sprint, Space jump, Q/E fly down/up.
F interact, Backspace return to checkpoint, Return restart completed mission. --hud includes UI in PNG captures.
T cycles authored environments. H hides or shows the interface. --view overrides a saved opening sequence.
C inspects a bound character during play. Drag or use arrows to orbit, scroll to zoom, C to return.
--portrait uses this camera for a window-free capture and skips the saved opening sequence.
G hits the surface at screen center. [ and ] lower and raise terrain. P pauses/resumes for a still image.
Arrow keys or mouse drag to look. R reload, Esc quit. Assets resolve beside the scene or in the working directory.
Metal 4.1 is automatic on supported devices. MetalFX requires an input scale below 1 (default 2/3).
--raytrace selects Metal path tracing instead of rasterization (window scale defaults to 0.5).
Metal path tracing denoises live images by default (--raw disables); captures are raw unless --denoise is given.
--cpu-trace requires --capture. Both default to 3 indirect bounces and 16 samples per capture.
The ray player accumulates one sample per frame up to --samples (default 64) while the scene is still.
Capture renders without a window. PNG is display mapped, HDR formats preserve linear values.
Movie export uses raster Metal and the 48 kHz game mix on macOS 26 or later. Use --hud for subtitles.
--raytrace or --cpu-trace renders movies and --frames sequences with --samples per pose (default 16).
--codec defaults to h264 (8-bit). hevc10 and ProRes accept --transform pq or hlg (Rec.2020); ProRes needs .mov.
--mastering records the grading display of a pq or hlg movie, with its black and peak in cd/m²; --light-level
records MaxCLL and MaxFALL, or measures them from the frames.
--frames writes an EXR (scene-linear, multi-layer passes) or PNG sequence with the --fps/--duration/--shutter
clock and reuses verified matching frames. --job runs a JSON render job; see Docs/FilmOutput.md.
--pass-samples traces that many rays per pixel for the passes, with the beauty's sub-pixel and lens samples.
--pass-policy surface (default) stops at the first interface. visible follows opacity and refraction (9 rays by default).
--exr-layout defaults to scanline. Tiled layouts use 64x64 tiles. Multipart layouts require --passes.
--exr-compression none|rle|zips|zip|piz and --exr-type half|float choose how EXR frames are stored (default zip,
with half colour and float depth and motion).
--fps accepts \(PictureRate.options). The renderer samples actual 60 Hz poses.
--shutter 0 (default) samples a single pose. For motion integration, use 6 times the picture rate through 360°.
The default duration is the remaining sequence. F skips a skippable sequence during live play.
--cache plays a --sequence from a baked simulation cache instead of stepping it; --bake-cache bakes or resumes it
first. --shutter-samples renders that many stratified times per frame between 60 Hz ticks (--subtick blend by
default), so any --shutter from 0 to 360° works, for a --sequence, a --shot or an --edit; --frame-range renders part of a --frames sequence, for splitting
a render across processes. --baked plays each sequence from DIR/NAME.mcache when it matches the sequence's start,
and simulates live otherwise. See Docs/SimulationCache.md.
--shot renders one shot of --sequence, or * for each, with its camera and look; --edit renders a stored
edit with its transitions, and --animatic holds one pose per clip. Both need --movie or --frames.
--benchmark measures offscreen frames including HDR readback, with JSON timings in milliseconds.
--benchmark-live measures completed offscreen SDR frames with up to three GPU submissions in flight.
CPU submission times cover rendering commands. CPU frame times also include simulation, scene and audio.
GPU times measure command-buffer execution from hardware GPU start to end when reported.
Elapsed seconds include queue waits and the final GPU drain. No window, display pacing or readback.
"""

private func report(_ message: String) {
    FileHandle.standardError.write(Data("meridian-metal: \(message)\n".utf8))
}

private struct Options {
    var scene = Bundle.main.url(forResource: "main.scene", withExtension: "json")
    var scale: Float = 1
    var exposure: Float = 0
    var edr = false
    var smoke = false
    var mute = false, hud = false, portrait = false
    var backend: AppleRenderer.Backend = .automatic
    var metalFX = false
    enum Trace { case metal, cpu }
    var trace: Trace?
    var denoise: Bool?
    var samples = 64, bounces = 3
    var viewMode: ViewMode?
    var ticks = 0
    var capture: URL?
    var sequence: String?
    var shot, edit: String?
    var animatic = false
    var preset: String?
    var replay: URL?
    var movie: URL?
    var frames: String?
    var job: URL?
    var passes: [RenderPass]?
    var codec: MovieCodec?
    var transform: DisplayTransform?
    var fps: PictureRate?
    var shutter: Double?
    var duration: Int?
    var benchmark, warmup: Int?
    var benchmarkLive = false
    var width = 1920, height = 1080
    var cache: String?
    var bakeCache = false
    var subTick: SubTickMode?
    var shutterSamples, passSamples: Int?
    var passPolicy: PassPolicy?
    var compression: EXRCompression?
    var exrLayout: EXRLayout?
    var pixelType: EXRPixelType?
    var mastering: (MasteringPrimaries, [Double])?
    var light: (Int, Int)?
    var measureLight = false
    var shutterCurve: ShutterCurve?
    var frameRange: [Int]?
    var baked: URL?
    var timed: Bool { cache != nil || subTick != nil || shutterSamples != nil || frameRange != nil }

    init() throws {
        var args = CommandLine.arguments.dropFirst().makeIterator()
        var explicitScale = false, explicitSamples = false, explicitBounces = false
        while let flag = args.next() {
            switch flag {
            case "--scene":
                guard let path = args.next(), !path.isEmpty else { throw UsageError() }
                scene = URL(fileURLWithPath: path)
            case "--scale":
                guard let raw = args.next(), let value = Float(raw) else { throw UsageError() }
                scale = value
                explicitScale = true
            case "--exposure":
                guard let raw = args.next(), let value = Float(raw) else { throw UsageError() }
                exposure = value
            case "--edr": edr = true
            case "--smoke": smoke = true
            case "--mute": mute = true
            case "--hud": hud = true
            case "--portrait": portrait = true
            case "--metal4", "--classic":
                guard backend == .automatic else { throw UsageError() }
                backend = flag == "--metal4" ? .metal4 : .classic
            case "--metalfx": metalFX = true
            case "--raytrace", "--cpu-trace":
                guard trace == nil else { throw UsageError() }
                trace = flag == "--raytrace" ? .metal : .cpu
            case "--denoise", "--raw":
                guard denoise == nil else { throw UsageError() }
                denoise = flag == "--denoise"
            case "--samples":
                guard let raw = args.next(), let n = Int(raw), RayRenderer.sampleRange.contains(n) else { throw UsageError() }
                samples = n
                explicitSamples = true
            case "--bounces":
                guard let raw = args.next(), let n = Int(raw), RayRenderer.bounceRange.contains(n) else { throw UsageError() }
                bounces = n
                explicitBounces = true
            case "--view":
                guard let raw = args.next(), let value = ViewMode(rawValue: raw) else { throw UsageError() }
                viewMode = value
            case "--ticks":
                guard let raw = args.next(), let n = Int(raw), (0...216_000).contains(n) else { throw UsageError() }
                ticks = n
            case "--capture":
                guard let raw = args.next() else { throw UsageError() }
                capture = URL(fileURLWithPath: raw)
            case "--sequence":
                guard let name = args.next(), !name.isEmpty else { throw UsageError() }
                sequence = name
            case "--shot", "--edit":
                guard let name = args.next(), !name.isEmpty else { throw UsageError() }
                if flag == "--shot" { shot = name } else { edit = name }
            case "--animatic": animatic = true
            case "--preset":
                guard let name = args.next(), !name.isEmpty else { throw UsageError() }
                preset = name
            case "--replay":
                guard let path = args.next(), !path.isEmpty else { throw UsageError() }
                replay = URL(fileURLWithPath: path)
            case "--movie":
                guard let path = args.next(), !path.isEmpty else { throw UsageError() }
                movie = URL(fileURLWithPath: path)
            case "--frames":
                guard let pattern = args.next(), !pattern.isEmpty else { throw UsageError() }
                frames = pattern
            case "--job":
                guard let path = args.next(), !path.isEmpty else { throw UsageError() }
                job = URL(fileURLWithPath: path)
            case "--passes":
                guard let list = args.next() else { throw UsageError() }
                passes = try list.split(separator: ",").map { name in
                    guard let pass = RenderPass(rawValue: String(name)) else { throw UsageError() }
                    return pass
                }
            case "--codec":
                guard let raw = args.next(), let value = MovieCodec(rawValue: raw) else { throw UsageError() }
                codec = value
            case "--transform":
                guard let raw = args.next(), let value = DisplayTransform(rawValue: raw) else { throw UsageError() }
                transform = value
            case "--fps":
                guard let raw = args.next(), let rate = PictureRate.choices.first(where: { $0.description == raw }) else { throw UsageError() }
                fps = rate
            case "--shutter":
                guard let raw = args.next(), let degrees = Double(raw) else { throw UsageError() }
                shutter = degrees
            case "--duration":
                guard let raw = args.next(), let seconds = Double(raw), (1.0 / 60...3600).contains(seconds) else { throw UsageError() }
                duration = Int((seconds * 60).rounded())
            case "--benchmark", "--benchmark-live":
                guard benchmark == nil, let raw = args.next(), let n = Int(raw), (1...3600).contains(n) else { throw UsageError() }
                benchmark = n
                benchmarkLive = flag == "--benchmark-live"
            case "--warmup":
                guard let raw = args.next(), let n = Int(raw), (0...600).contains(n) else { throw UsageError() }
                warmup = n
            case "--size":
                guard let size = args.next()?.split(separator: "x"), size.count == 2,
                      let w = Int(size[0]), let h = Int(size[1]) else { throw UsageError() }
                width = w
                height = h
            case "--cache":
                guard let path = args.next(), !path.isEmpty else { throw UsageError() }
                cache = path
            case "--bake-cache": bakeCache = true
            case "--baked":
                guard let path = args.next(), !path.isEmpty else { throw UsageError() }
                baked = URL(fileURLWithPath: path, isDirectory: true)
            case "--subtick":
                guard let raw = args.next(), let mode = SubTickMode(rawValue: raw) else { throw UsageError() }
                subTick = mode
            case "--shutter-samples":
                guard let raw = args.next(), let n = Int(raw), (1...64).contains(n) else { throw UsageError() }
                shutterSamples = n
            case "--pass-policy":
                guard let raw = args.next(), let policy = PassPolicy(rawValue: raw) else { throw UsageError() }
                passPolicy = policy
            case "--pass-samples":
                guard let raw = args.next(), let n = Int(raw) else { throw UsageError() }
                passSamples = n
            case "--mastering":
                guard let parts = args.next()?.split(separator: ":"), parts.count == 3, let gamut = MasteringPrimaries(rawValue: String(parts[0])),
                      let black = Double(parts[1]), let peak = Double(parts[2]) else { throw UsageError() }
                mastering = (gamut, [black, peak])
            case "--light-level":
                guard let raw = args.next() else { throw UsageError() }
                let parts = raw.split(separator: ":").compactMap { Int($0) }
                if raw == "measure" { measureLight = true } else if parts.count == 2 { light = (parts[0], parts[1]) } else { throw UsageError() }
            case "--exr-layout":
                guard let raw = args.next(), let layout = EXRLayout(rawValue: raw) else { throw UsageError() }
                exrLayout = layout
            case "--exr-compression":
                guard let raw = args.next(), let codec = EXRCompression(rawValue: raw) else { throw UsageError() }
                compression = codec
            case "--exr-type":
                guard let raw = args.next(), let type = EXRPixelType(rawValue: raw) else { throw UsageError() }
                pixelType = type
            case "--shutter-curve":
                guard let raw = args.next(), let curve = ShutterCurve(rawValue: raw) else { throw UsageError() }
                shutterCurve = curve
            case "--frame-range":
                guard let raw = args.next()?.split(separator: "-"), raw.count == 2,
                      let first = Int(raw[0]), let last = Int(raw[1]) else { throw UsageError() }
                frameRange = [first, last]
            case "--version": print("meridian-metal \(MeridianVersion.current)"); exit(EXIT_SUCCESS)
            case "--help", "-h": print(usage); exit(EXIT_SUCCESS)
            default: throw UsageError()
            }
        }
        if job != nil && CommandLine.arguments.count != 3 { throw UsageError() }
        let offline = capture != nil || movie != nil || frames != nil
        if denoise != nil && trace != .metal { throw UsageError() }
        if let trace {
            guard backend == .automatic, !metalFX, trace != .cpu || offline else { throw UsageError() }
            if !explicitScale && !offline { scale = 0.5 }
            if !explicitSamples && offline { samples = 16 }
        } else if explicitSamples || explicitBounces { throw UsageError() }
        if metalFX && !explicitScale { scale = 2.0 / 3.0 }
        if metalFX && (scale >= 1 || backend == .classic) { throw UsageError() }
        if capture != nil && smoke { throw UsageError() }
        if portrait && (capture == nil || sequence != nil || replay != nil) { throw UsageError() }
        if movie != nil && (capture != nil || smoke || edr || frames != nil) { throw UsageError() }
        if frames != nil && (capture != nil || smoke || edr || hud || codec != nil) { throw UsageError() }
        if movie == nil && frames == nil && (duration != nil || fps != nil || shutter != nil) { throw UsageError() }
        if movie == nil && (codec != nil || (transform != nil && frames == nil)) { throw UsageError() }
        if (passes != nil && frames == nil) || ((passSamples != nil || passPolicy != nil) && passes == nil) { throw UsageError() }
        if frames == nil && (compression != nil || pixelType != nil || exrLayout != nil) { throw UsageError() }
        if movie == nil && (mastering != nil || light != nil || measureLight) { throw UsageError() }
        if shot != nil || edit != nil || animatic {
            guard movie != nil || frames != nil, ticks == 0, duration == nil, replay == nil, viewMode == nil, preset == nil,
                  (shot == nil) != (edit == nil) || animatic, !(animatic && shot != nil) else { throw UsageError() }
            if shot == "*" && !(movie?.path ?? frames ?? "").contains("{shot}") { throw UsageError() }
        }
        if timed {
            guard movie != nil || frames != nil, sequence != nil || edit != nil, ticks == 0, replay == nil, viewMode == nil,
                  preset == nil, !bakeCache || cache != nil else { throw UsageError() }
        } else if bakeCache || shutterCurve != nil { throw UsageError() }
        if let shutter, shutterSamples == nil, subTick == nil || subTick == .nearest {
            let rate = fps ?? PictureRate(30)
            try MovieShutter.validate(shutter, fps: rate.numerator, fpsDenominator: rate.denominator)
        }
        if benchmark != nil && (trace != nil || movie != nil || capture != nil || smoke || edr || mute) { throw UsageError() }
        if warmup != nil && benchmark == nil { throw UsageError() }
        if hud && capture?.pathExtension.lowercased() != "png" && movie == nil { throw UsageError() }
        _ = try settings()
        if movie != nil || frames != nil { _ = try item(ticks: 1).plan() }
    }

    func settings() throws -> RenderSettings {
        try RenderSettings(width: width, height: height, scale: scale, exposure: exposure)
    }

    func prepare(_ game: Game) throws {
        if let scene { try game.openScene(at: scene) }
        try applyOptions(game)
    }

    func applyOptions(_ game: Game) throws {
        if let baked { game.playBakedSequences(from: baked) }
        if let preset { try game.applyEnvironment(named: preset) }
        if portrait || viewMode != nil { game.stopCutscene() }
        if let viewMode { game.setView(viewMode) }
        if let sequence { try game.playCutscene(sequence) }
        if game.mission != nil { try game.markLevelStart() }
        if let replay { try game.playReplay(JSONDecoder().decode(GameReplay.self, from: Data(contentsOf: replay))) }
        game.step(ticks: ticks)
    }

    @concurrent func stagedLevel() async throws -> sending Game {
        let next: Game
        if let scene { next = try await Game.prepareScene(at: scene, warmup: false).game }
        else { next = Game() }
        try applyOptions(next)
        try Task.checkCancellation()
        _ = next.scene(indirect: trace == nil)
        return next
    }

    /// The movie or sequence these options describe, as a render-job item.
    func item(ticks: Int?) -> RenderJobItem {
        var item = RenderJobItem(output: movie?.path ?? frames ?? "")
        item.ticks = shot == nil && edit == nil ? ticks : nil
        (item.shot, item.edit, item.animatic) = (shot, edit, animatic ? true : nil)
        if shot != nil || edit != nil || animatic || timed { (item.scene, item.sequence) = (scene?.path, edit == nil ? sequence : nil) }
        (item.cache, item.bake, item.subTick) = (cache, bakeCache ? true : nil, subTick)
        (item.shutterSamples, item.shutterCurve, item.frameRange) = (shutterSamples, shutterCurve, frameRange)
        (item.width, item.height, item.scale, item.exposure) = (width, height, scale, exposure)
        if let fps { item.pictureRate = fps }
        (item.shutter, item.codec, item.transform) = (shutter, codec, transform)
        switch trace {
        case .metal: item.renderer = .metalPath
        case .cpu: item.renderer = .cpuPath
        case nil: item.renderer = .metal
        }
        if trace != nil { (item.samples, item.bounces) = (samples, bounces) }
        if trace == .metal, denoise == true { item.denoise = true }
        if movie != nil {
            item.audio = !mute
            item.hud = hud
            item.overwrite = true
            (item.masteringPrimaries, item.masteringLuminance) = (mastering?.0, mastering?.1)
            (item.maxCLL, item.maxFALL, item.measureLightLevel) = (light?.0, light?.1, measureLight ? true : nil)
        } else {
            item.passes = passes
            item.passSamples = passSamples
            item.passPolicy = passPolicy
            (item.compression, item.pixelType) = (compression, pixelType)
            item.exrLayout = exrLayout
        }
        return item
    }

    /// Movies and frame sequences share the render-job path after these options prepare the game.
    @MainActor func export() async throws {
        if shot != nil || edit != nil || animatic || timed { return try await exportShots() }
        let game = Game(terrain: scene == nil)
        try prepare(game)
        guard let count = duration ?? game.replay?.remaining ?? game.cutsceneStatus.map({ $0.duration - $0.tick }) else { throw UsageError() }
        let plan = try item(ticks: count).plan()
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let report = try await renderItem(plan, game: game, ticks: count, base: directory, item: 0,
                                                     backend: backend, metalFX: metalFX)
        let sampling = (shutter ?? 0) > 0
            ? " · \(report.integratedFrames)/\(report.frames) frames integrated from \(report.renderedPoses) native poses" : ""
        let quality = report.samples.map { " · \($0) spp · \(report.bounces ?? 0) bounces" } ?? ""
        let skipped = report.skipped > 0 ? " · \(report.skipped) complete frames kept" : ""
        print("\(report.renderer)\(quality) · \(width)×\(height) · \(report.pictureRate) fps · \(count) ticks\(sampling)\(skipped)\(report.lightLevels) · \(plan.output)")
    }


    /// Shots and edits run as a render job, so they match `--job` output exactly.
    @MainActor func exportShots() async throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        for (index, plan) in try RenderJob(items: [item(ticks: duration)]).expandingShots(base: directory).plans().enumerated() {
            let report: RenderItemReport
            if RenderEdit.handles(plan) { report = try await renderEdit(plan, base: directory, item: index) }
            else {
                let (game, ticks) = try RenderSequence.prepare(plan, base: directory)
                report = try await renderItem(plan, game: game, ticks: ticks, base: directory, item: index, backend: backend, metalFX: metalFX)
            }
            let range = report.startTick.map { " · ticks \($0)..<\($0 + report.ticks)" } ?? " · \(report.ticks) ticks"
            let times = report.timeSamples.map { $0 > 1 ? " · \($0) time samples" : "" } ?? ""
            let cached = report.cache.map { " · from \(($0 as NSString).lastPathComponent)" } ?? ""
            let seconds = report.secondsPerFrame.map { String(format: " · %.3f s/frame", $0) } ?? ""
            print("\(report.renderer) · \(report.width)×\(report.height) · \(report.pictureRate) fps · \(report.frames) frames\(range)\(times)\(cached)\(seconds)\(report.lightLevels) · \(plan.output)")
        }
    }

    @MainActor func profile(_ frames: Int) throws {
        let game = Game(terrain: scene == nil)
        try prepare(game)
        let renderer = try AppleRenderer(backend: backend, metalFX: metalFX)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data: Data
        if benchmarkLive {
            let report = try LiveFrameProfile.measure(game, frames: frames, warmup: warmup ?? 8,
                                                      settings: settings(), renderer: renderer)
            data = try encoder.encode(report)
        } else {
            let report = try FrameProfile.measure(game, frames: frames, warmup: warmup ?? 8,
                settings: settings(), renderer: renderer.name + " · " + renderer.device.name,
                gpuDuration: { renderer.lastGPUDuration }) { scene, settings in
                try renderer.render(scene, settings: settings)
            }
            data = try encoder.encode(report)
        }
        print(String(decoding: data, as: UTF8.self))
    }

    @MainActor func render(to url: URL) throws {
        let game = Game(terrain: scene == nil)
        try prepare(game)
        let settings = try settings()
        let frame: HDRFrame, name: String
        let quality = "\(samples) spp · \(bounces) bounces"
        let source: RenderScene
        if portrait {
            guard let shot = AvatarInspection(in: game)?.scene(in: game, aspect: Float(width) / Float(height),
                                                              indirect: trace == nil) else {
                throw PortraitError()
            }
            source = shot
        } else {
            source = game.scene(indirect: trace == nil, aspect: Float(width)/Float(height))
        }
        switch trace {
        case .metal:
            let renderer = try MetalRayRenderer()
            frame = try renderer.render(source, settings: settings, samples: samples,
                                        bounces: bounces, denoise: denoise ?? false)
            name = "Metal path tracing · \(renderer.device.name) · \(quality)" + (denoise == true ? " · denoised" : "")
        case .cpu:
            frame = try RayRenderer().render(source, settings: settings, samples: samples, bounces: bounces)
            name = "CPU path tracing · \(quality)"
        case nil:
            let renderer = try AppleRenderer(backend: backend, metalFX: metalFX)
            frame = try renderer.render(source, settings: settings)
            name = "\(renderer.name) · \(renderer.device.name)"
        }
        switch url.pathExtension.lowercased() {
        case "png":
            let data = try hud ? MissionOverlay.capture(game, frame: frame, settings: settings) : frame.png(settings: settings)
            try data.write(to: url, options: .atomic)
        case "hdr": try frame.radiance().write(to: url, options: .atomic)
        case "pfm": try frame.pfm().write(to: url, options: .atomic)
        case "exr": try frame.writeEXR(to: url)
        default: throw UsageError()
        }
        print("\(name) · \(settings.renderWidth)×\(settings.renderHeight) input · \(frame.width)×\(frame.height) linear · \(url.path)")
    }

    struct UsageError: Error {}
    struct PortraitError: Error, CustomStringConvertible {
        var description: String { "--portrait needs a visible bound avatar with room for the camera during gameplay." }
    }
}

@MainActor private final class FlightView: MTKView {
    // Physical positions keep flight controls together on alternate keyboard layouts.
    enum Key: UInt16 {
        case a = 0, s = 1, d = 2, q = 12, w = 13, e = 14, r = 15, escape = 53
        case left = 123, right = 124, down = 125, up = 126
        case one = 18, two = 19, three = 20, space = 49
        case interact = 3, respawn = 51, restart = 36
        case impact = 5, lower = 33, raise = 30, pause = 35
        case weather = 17, hud = 4, inspect = 8
    }
    private var held: Set<Key> = []
    var reload: (() -> Void)?
    var changeView: ((ViewMode) -> Void)?
    var turn: ((V2) -> Void)?
    var zoom: ((Float) -> Bool)?
    var action: ((Key) -> Void)?
    var hudKey: ((NSEvent) -> Bool)?
    var hudPointer: ((V2, Bool) -> Bool)?
    var modal: (() -> Bool)?
    private var hudDrag = false

    private func routePointer(_ event: NSEvent, press: Bool) -> Bool {
        let p = convert(event.locationInWindow, from: nil)
        return hudPointer?(V2(Float(p.x), Float(isFlipped ? p.y : bounds.height - p.y)), press) == true
    }

    override func mouseDown(with event: NSEvent) { hudDrag = routePointer(event, press: true) }

    override func mouseMoved(with event: NSEvent) {
        if modal?() == true { _ = routePointer(event, press: false) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !hudDrag, modal?() != true else { return }
        turn?(V2(Float(event.deltaX), -Float(event.deltaY)) * 0.003)
    }
    override func scrollWheel(with event: NSEvent) {
        guard modal?() != true else { return }
        let delta = -Float(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.003 : 0.06)
        if zoom?(delta) != true { super.scrollWheel(with: event) }
    }
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if hudKey?(event) == true { releaseKeys(); return }
        guard let key = Key(rawValue: event.keyCode) else { return }
        if key == .escape || (key == .q && event.modifierFlags.contains(.command)) {
            NSApp.terminate(nil)
        } else if key == .r {
            if !event.isARepeat { reload?() }
        } else if key == .one || key == .two || key == .three {
            if !event.isARepeat { changeView?(key == .one ? .fly : (key == .two ? .firstPerson : .thirdPerson)) }
        } else if key == .lower || key == .raise {
            action?(key)
        } else if [.interact, .respawn, .restart, .impact, .pause, .weather, .hud, .inspect].contains(key) {
            if !event.isARepeat { action?(key) }
        } else {
            held.insert(key)
        }
    }

    override func keyUp(with event: NSEvent) {
        _ = hudKey?(event)
        if let key = Key(rawValue: event.keyCode) { held.remove(key) }
    }

    func releaseKeys() { held.removeAll(keepingCapacity: true) }
    func releaseOrbitKeys() { held.subtract([.left, .right, .up, .down]) }

    func input(_ game: Game) -> Input {
        let mode = game.viewMode
        func axis(_ positive: Key, _ negative: Key) -> Float {
            (held.contains(positive) ? 1 : 0) - (held.contains(negative) ? 1 : 0)
        }
        let fast = NSEvent.modifierFlags.contains(.shift)
        let speed = game.movementSpeed(sprinting: fast)
        var translation = normalized(V3(axis(.d, .a), mode == .fly ? axis(.e, .q) : 0, axis(.w, .s))) * speed
        if mode != .fly && held.contains(.space) { translation.y = 1 }
        return Input(move: translation, look: V2(axis(.right, .left), axis(.up, .down)) * 1.5)
    }
}

@MainActor private enum PlayerRenderer {
    case raster(AppleRenderer), path(MetalRayRenderer)

    init(_ options: Options) throws {
        if options.trace == .metal {
            self = .path(try MetalRayRenderer())
        } else {
            self = .raster(try AppleRenderer(backend: options.backend, metalFX: options.metalFX))
        }
    }

    var device: any MTLDevice {
        switch self {
        case .raster(let renderer): renderer.device
        case .path(let renderer): renderer.device
        }
    }

    var name: String {
        switch self {
        case .raster(let renderer): renderer.name
        case .path(let renderer): "Metal path tracing · \(renderer.accumulatedSamples) spp"
        }
    }

    func onPresented(_ callback: @escaping @Sendable (CFTimeInterval) -> Void) {
        switch self {
        case .raster(let renderer): renderer.onPresented = callback
        case .path(let renderer): renderer.onPresented = callback
        }
    }

    func present(_ scene: RenderScene, settings: RenderSettings, in view: MTKView, options: Options) throws {
        switch self {
        case .raster(let renderer):
            try renderer.present(scene, settings: settings, in: view, edr: options.edr)
        case .path(let renderer):
            try renderer.present(scene, settings: settings, samples: options.samples, bounces: options.bounces,
                                 in: view, edr: options.edr, denoise: options.denoise ?? true)
        }
    }
}

@MainActor private final class FlightHost: NSObject, NSApplicationDelegate, NSWindowDelegate, MTKViewDelegate {
    let options: Options
    private var game: Game
    private var reloadTask: Task<Void, Never>?
    private var pad = GamepadController()
    let renderer: PlayerRenderer
    let view: FlightView
    private let window: NSWindow
    private let overlay = MissionOverlay(frame: .zero)
    private var sound: AppleSound?
    private var previous: CFTimeInterval?
    private var intervalStart: CFTimeInterval = 0
    private var frames = 0
    private var reloadError: String?
    private var settings: RenderSettings?
    private var pausedScene: RenderScene?
    private var inspection: AvatarInspection?
    // Cover at least two uses of every asynchronous submission slot.
    private var remainingPresentations = 8

    init(options: Options) throws {
        self.options = options
        game = Game(terrain: options.scene == nil)
        renderer = try PlayerRenderer(options)
        let size = options.smoke ? NSSize(width: 320, height: 180) : NSSize(width: 960, height: 540)
        let rect = NSRect(origin: .zero, size: size)
        view = FlightView(frame: rect, device: renderer.device)
        window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        try loadScene()
    }

    private func loadScene() throws {
        try options.prepare(game)
        pausedScene = nil
        previous = nil
        reloadError = nil
    }

    private func reload() {
        endInspection()
        reloadTask?.cancel()
        reloadTask = Task { [weak self, options] in
            do {
                let next = try await options.stagedLevel()
                try Task.checkCancellation()
                guard let self else { return }
                game = next
                inspection = nil
                pausedScene = nil
                previous = nil
                reloadError = nil
            } catch {
                if Task.isCancelled { return }
                let message = "Reload failed: \(error)"
                self?.reloadError = message
                report("\(message) — keeping current scene")
            }
        }
    }

    private func endInspection() {
        guard inspection != nil else { return }
        inspection = nil
        view.releaseOrbitKeys()
        if pausedScene != nil { pausedScene = game.scene(indirect: options.trace == nil) }
    }

    private func displayScene() -> RenderScene {
        let indirect = options.trace == nil
        let size = view.drawableSize
        let aspect = Float(max(1, size.width) / max(1, size.height))
        if let inspection {
            if let shot = inspection.scene(in: game, aspect: aspect, indirect: indirect) { return shot }
            endInspection()
        }
        return game.scene(indirect: indirect, aspect: aspect)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.title = "Meridian — Metal"
        window.contentView = view
        window.delegate = self
        view.autoresizingMask = [.width, .height]
        overlay.frame = view.bounds
        overlay.autoresizingMask = [.width, .height]
        view.addSubview(overlay)
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved],
                                           owner: view, userInfo: nil))
        view.modal = { [weak self] in self?.game.hudCapturesInput == true }
        view.hudKey = { [weak self] event in
            guard let self, self.pausedScene == nil, self.overlay.handleHUDKey(event, game: self.game) else { return false }
            self.pad.showsPrompts = false
            self.overlay.isHidden = false
            return true
        }
        view.hudPointer = { [weak self] point, press in
            guard let self, self.pausedScene == nil, !self.overlay.isHidden else { return false }
            self.pad.showsPrompts = false
            return self.game.handleHUDPointer(at: point, in: self.overlay.hudViewport, press: press)
        }
        if !options.mute {
            do { sound = try AppleSound() }
            catch { report("Audio unavailable: \(error)") }
        }
        view.action = { [weak self] key in
            guard let self else { return }
            self.pad.showsPrompts = false
            let game = self.game
            if key == .hud {
                self.overlay.isHidden.toggle()
                return
            }
            if key == .inspect {
                if self.inspection != nil { self.endInspection() }
                else if self.pausedScene == nil { self.inspection = AvatarInspection(in: game) }
                return
            }
            if key == .interact { self.endInspection() }
            if key == .pause {
                if let playback = game.playback {
                    game.pauseCutscene(!playback.paused)
                    self.previous = nil
                    return
                }
                self.pausedScene = self.pausedScene == nil ? self.displayScene() : nil
                self.previous = nil
                return
            }
            guard self.pausedScene == nil else { return }
            guard game.replay == nil else { return }
            if key == .weather {
                game.nextEnvironment()
                return
            }
            if game.playback != nil {
                if key == .interact { game.skipCutscene() }
                return
            }
            switch key {
            case .interact: game.interact()
            case .impact, .lower, .raise:
                guard self.inspection == nil else { return }
                let size = self.view.drawableSize
                guard size.width > 0, size.height > 0 else { return }
                let aspect = Float(size.width / size.height), center = V2(repeating: 0.5)
                do {
                    if key == .impact {
                        _ = try game.impact(uv: center, aspect: aspect, radius: 1.12, energy: 2.5)
                    } else {
                        _ = try game.sculpt(uv: center, aspect: aspect, radius: 4, delta: key == .raise ? 0.65 : -0.65)
                    }
                } catch { report("\(error)") }
            case .respawn:
                self.endInspection()
                game.respawn()
            case .restart where game.mission?.finished == true:
                self.endInspection()
                game.playAgain()
            default: break
            }
        }
        view.autoResizeDrawable = true
        view.preferredFramesPerSecond = 60
        view.reload = { [weak self] in self?.reload() }
        view.changeView = { [weak self] mode in
            guard let self, self.pausedScene == nil, self.game.playback == nil, self.game.replay == nil else { return }
            self.endInspection()
            self.game.setView(mode)
            self.pad.showsPrompts = false
        }
        view.turn = { [weak self] delta in
            guard let self, self.pausedScene == nil, self.game.playback == nil, self.game.replay == nil else { return }
            self.pad.showsPrompts = false
            if self.inspection != nil {
                self.inspection?.orbit(delta)
                return
            }
            let game = self.game
            game.camera.yaw = (game.camera.yaw + delta.x).remainder(dividingBy: 2 * .pi)
            game.camera.pitch = min(.pi / 2, max(-.pi / 2, game.camera.pitch + delta.y))
        }
        view.zoom = { [weak self] delta in
            guard let self, self.inspection != nil else { return false }
            if self.pausedScene == nil { self.inspection?.zoom(by: delta) }
            return true
        }
        if options.smoke {
            renderer.onPresented { [weak self] time in
                guard time > 0, let self else { return } // A dropped drawable has no presentation timestamp.
                Task { @MainActor in
                    self.remainingPresentations -= 1
                    guard self.remainingPresentations == 0 else { return }
                    print("Meridian: \(self.renderer.name) presented 8 \(self.game.viewMode.rawValue) frames on \(self.renderer.device.name)")
                    NSApp.terminate(nil)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, self.remainingPresentations > 0 else { return }
                report("Timed out with \(self.remainingPresentations) presentations outstanding")
                exit(EXIT_FAILURE)
            }
        }
        window.center()
        // A command-line launch has no Launch Services activation hand-off.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.makeFirstResponder(view)
        intervalStart = CACurrentMediaTime()
        view.delegate = self
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        reloadTask?.cancel()
        sound?.stop()
        if options.smoke && remainingPresentations > 0 { exit(EXIT_FAILURE) }
    }

    func windowDidResignKey(_ notification: Notification) {
        view.releaseKeys()
        pad.reset()
        previous = nil
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        settings = nil
    }

    func draw(in view: MTKView) {
        let width = Int(view.drawableSize.width), height = Int(view.drawableSize.height)
        guard width > 0, height > 0 else { return }
        do {
            if settings == nil {
                settings = try RenderSettings(width: width, height: height, scale: options.scale, exposure: options.exposure)
            }
            guard let settings else { return }
            let now = CACurrentMediaTime()
            if pausedScene == nil, let previous {
                if game.hudCapturesInput {
                    self.view.releaseKeys()
                    overlay.isHidden = false
                    if inspection != nil { endInspection() }
                }
                var input = self.view.input(game)
                if window.isKeyWindow && !options.smoke {
                    let previousButtons = pad.state.buttons
                    pad.pollApple()
                    if inspection != nil, !pad.state.buttons.subtracting(previousButtons)
                        .isDisjoint(with: [.view, .interact, .respawn, .impact]) {
                        endInspection()
                    }
                    input = pad.input(for: game, merging: input)
                }
                if inspection != nil {
                    inspection?.steer(&input, seconds: now - previous)
                    if game.viewMode == .fly { input.move = .zero }
                }
                game.advance(input, seconds: now - previous)
            }
            previous = now
            overlay.update(game, gamepad: pad.showsPrompts)
            sound?.update(game, paused: pausedScene != nil)
            let scene = pausedScene ?? displayScene()
            try renderer.present(scene, settings: settings, in: view, options: options)
            frames += 1
            let elapsed = now - intervalStart
            if elapsed >= 1 {
                let fps = Int((Double(frames) / elapsed).rounded())
                let mode = (options.edr ? "EDR" : "SDR") + (inspection == nil ? "" : " · Inspect (C)")
                    + (pausedScene == nil ? "" : " · Paused (P)")
                let resolution = "\(settings.renderWidth)×\(settings.renderHeight) → \(width)×\(height)"
                let condition = game.currentPreset.map { "  ·  \($0)" } ?? ""
                window.title = reloadError ?? "Meridian\(condition)  ·  \(renderer.name)  ·  \(mode)  ·  \(resolution)  ·  \(fps) FPS"
                intervalStart = now
                frames = 0
            }
        } catch OutputError.invalidDimensions where !options.smoke {
            window.title = "Meridian — Reduce the window size or render scale"
        } catch {
            report("\(error)")
            exit(EXIT_FAILURE)
        }
    }
}

@main @MainActor private struct MeridianMetal {
    static func main() async {
        do {
            if CommandLine.arguments.dropFirst().first == "--farm" {
                try RenderFarmCommand.run(Array(CommandLine.arguments.dropFirst(2))) { plan in
                    try frameRenderer(plan.renderer, samples: plan.samples, bounces: plan.bounces, denoise: plan.denoise,
                                      clamp: plan.clamp, noiseThreshold: plan.noiseThreshold, minSamples: plan.minSamples)
                }
                return
            }
            let options = try Options()
            if let url = options.capture {
                try options.render(to: url)
                return
            }
            if let job = options.job { try await runJob(at: job); return }
            if options.movie != nil || options.frames != nil { try await options.export(); return }
            if let frames = options.benchmark { try options.profile(frames); return }
            try play(options)
        } catch is Options.UsageError {
            report(usage)
            exit(EXIT_FAILURE)
        } catch {
            report("\(error)")
            exit(EXIT_FAILURE)
        }
    }

    private static func play(_ options: Options) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let host = try FlightHost(options: options)
        app.delegate = host
        withExtendedLifetime(host) { app.run() }
    }
}
#else
import Foundation

@main private struct MeridianMetal {
    static func main() {
        FileHandle.standardError.write(Data("meridian-metal requires macOS\n".utf8))
        exit(EXIT_FAILURE)
    }
}
#endif
