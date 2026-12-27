#if os(macOS)
import Foundation
import Meridian

/// The render panel's form. `item()` turns it into a core render job item;
/// the core's own validation supplies every message.
struct RenderDraft: Equatable {
    enum Output: String, CaseIterable { case exr = "EXR sequence", png = "PNG sequence", mov = "QuickTime movie", mp4 = "MPEG-4 movie" }

    static let sizes = [(1280, 720), (1920, 1080), (2560, 1440), (3840, 2160), (1080, 1920), (1080, 1080)]
    static let shutters = [0.0, 90, 180, 270, 360]

    /// nil renders the world clock from `startFrame` for `frames`.
    var sequence: String?
    /// Frames are at `fps`; the core counts 60 Hz ticks.
    var startFrame = 0
    /// nil renders to the end of the sequence.
    var frames: Int?
    var width = 1920, height = 1080
    var pictureRate = PictureRate(30)
    var fps: Int {
        get { pictureRate.numerator }
        set { pictureRate = PictureRate(newValue) }
    }
    var shutter = 0.0
    var renderer = RenderJobRenderer.metal
    var samples = 64, bounces = 3
    var denoise = false
    var temporalDenoise: Float = 0
    var noiseThreshold: Float? = nil
    var minSamples: Int? = nil
    var passes = Set<RenderPass>()
    var output = Output.mov
    var codec = MovieCodec.h264
    /// An explicit choice overrides the saved view. Follow it by default.
    var transform: DisplayTransform?
    var compression = EXRCompression.zip
    var exrLayout = EXRLayout.scanline
    var folder: URL
    var name = "Shot"
    var overwrite = false
    var audio = true
    var hud = false
    var cut = RenderCut()
    var timing = RenderTiming()

    var rate: FrameRate { FrameRate(pictureRate) }
    var movie: Bool { output == .mov || output == .mp4 }
    var supportsPasses: Bool { !movie && !(cut.whole && (cut.animatic || cut.contactSheet)) }

    var path: String {
        let file: String, name = cut.stem(name)
        switch output {
        case _ where cut.contactSheet && cut.whole: file = "\(name).png"
        case .exr: file = "\(name).####.exr"
        case .png: file = "\(name).####.png"
        case .mov: file = "\(name).mov"
        case .mp4: file = "\(name).mp4"
        }
        return folder.appendingPathComponent(file).path
    }

    func item() -> RenderJobItem {
        var item = RenderJobItem(output: path)
        item.name = name
        item.sequence = sequence
        let start = Int(rate.tick(frame: Double(startFrame)))
        item.startTick = start == 0 ? nil : start
        item.ticks = frames.map { Int(rate.tick(frame: Double($0))) } ?? (sequence == nil ? Int(rate.tick(frame: 1)) : nil)
        item.width = width
        item.height = height
        item.pictureRate = pictureRate
        item.shutter = shutter == 0 ? nil : shutter
        item.renderer = renderer
        if renderer.traces {
            item.samples = samples
            item.bounces = bounces
            item.denoise = denoise ? true : nil
            item.temporalDenoise = temporalDenoise == 0 ? nil : temporalDenoise
            item.noiseThreshold = noiseThreshold
            item.minSamples = noiseThreshold == nil ? nil : minSamples
        }
        item.passes = supportsPasses && !passes.isEmpty ? passes.sorted() : nil
        // EXR keeps scene-linear values; display transforms apply to PNG and movies.
        item.transform = output == .exr ? nil : transform
        if movie {
            item.codec = codec
            item.audio = audio
            item.hud = hud ? true : nil
        } else if output == .exr {
            item.compression = compression
            if exrLayout != .scanline && !(cut.contactSheet && cut.whole) { item.exrLayout = exrLayout }
        }
        item.overwrite = overwrite ? true : nil
        cut.apply(to: &item, rate: rate)
        timing.apply(to: &item)
        return item
    }

    /// The core's verdict on the form, nil when it would render.
    var problem: String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.contains("/") || trimmed.contains("#") { return "Name the output without / or #." }
        do { _ = try item().plan(); return nil } catch { return error.localizedDescription }
    }

    /// Length in frames the job renders, given the chosen sequence.
    func frameCount(in game: Game) -> Int? {
        if cut.contactSheet && cut.whole { return 1 }
        if let sequence, let scene = game.cutscenes[sequence], let shot = cut.shot, let take = scene.shot(named: shot) {
            let media = rate.grid.padded(take, handles: rate.grid.tick(cut.handles), duration: scene.duration)
            return rate.grid.length(media) ?? pictureRate.covering(media.count)
        }
        if let ticks = cut.ticks(sequence: sequence, in: game, rate: rate) {
            return rate.grid.boundary(ticks) ?? pictureRate.covering(ticks)
        }
        if let frames, cut.source == .range { return frames }
        guard let name = sequence, let shot = game.cutscenes[name] else { return nil }
        let ticks = shot.duration - Int(rate.tick(frame: Double(startFrame)))
        return ticks > 0 ? pictureRate.covering(ticks) : 0
    }
}
#endif
