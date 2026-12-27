import Foundation

extension RenderJob {
    /// Expand shots, opening each item's scene once; items without a scene use `live`.
    public func expandingShots(base: URL, live: Game? = nil) throws -> RenderJob {
        var cache = [String: Game]()
        return try expandingShots { item in
            guard let scene = item.scene else {
                guard let live else { throw RenderJobError("\(item.name ?? item.output): scene is required") }
                return live
            }
            if let game = cache[scene] { return game }
            let game = Game(terrain: false)
            try game.openScene(at: URL(fileURLWithPath: scene, relativeTo: base).standardizedFileURL)
            cache[scene] = game
            return game
        }
    }

    /// Replace every item addressed to all shots (`shot: "*"`) with one item per
    /// shot of its sequence, or per distinct shot of its edit in clip order.
    /// Clips that use a tick range render their whole sequence, named by it.
    public func expandingShots(_ scene: (RenderJobItem) throws -> Game) throws -> RenderJob {
        var items = [RenderJobItem]()
        for (i, original) in self.items.enumerated() {
            var item = original
            var loaded: Game?
            if let name = item.edit, item.fps == nil, item.fpsDenominator == nil, item.contactSheet != true {
                let game = try scene(item)
                loaded = game
                if let edit = game.edits[name], edit.fps != nil { item.pictureRate = edit.pictureRate }
            }
            guard item.shot == "*" else {
                items.append(item.naming(sequence: item.sequence, shot: item.shot, edit: item.edit))
                continue
            }
            let game = try loaded ?? scene(item)
            var targets = [(sequence: String, shot: String?)](), handles = item.handles
            if let name = item.edit {
                guard let edit = game.edits[name] else { throw RenderJobError("items[\(i)]: no edit named \(name)") }
                handles = handles ?? edit.handles
                let expanded = try edit.resolved(game.cutscenes, videos: game.videos, edits: game.edits).edit
                for clip in expanded.pictureClips
                    where clip.video == nil && !targets.contains(where: { $0.sequence == clip.sequence && $0.shot == clip.shot }) {
                    targets.append((clip.sequence, clip.shot))
                }
            } else if let sequence = item.sequence {
                guard let shots = game.cutscenes[sequence]?.shots, !shots.isEmpty else {
                    throw RenderJobError("items[\(i)]: \(sequence) has no shots")
                }
                targets = shots.map { (sequence, $0.name) }
            }
            for target in targets {
                var copy = item
                copy.sequence = target.sequence
                copy.shot = target.shot
                copy.edit = nil
                copy.handles = target.shot == nil ? nil : handles
                if let name = item.name { copy.name = "\(name) · \(target.shot ?? target.sequence)" }
                items.append(copy.naming(sequence: target.sequence, shot: target.shot ?? target.sequence, edit: item.edit))
            }
        }
        guard items.count <= Self.maximumItems else { throw RenderJobError("Expanding shots gives \(items.count) items; at most \(Self.maximumItems)") }
        return RenderJob(items: items)
    }
}

/// Edits and animatics: several clips mixed in scene-linear light.
public enum RenderEdit {
    /// The edit an item renders: a named edit, or a sequence's shots in order.
    public static func edit(for plan: RenderJobPlan, in game: Game) throws -> Edit {
        if let name = plan.item.edit {
            guard let edit = game.edits[name] else { throw RenderJobError("\(plan.name): no edit named \(name)") }
            return try edit.resolved(game.cutscenes, videos: game.videos, edits: game.edits).edit
        }
        guard let name = plan.item.sequence, let sequence = game.cutscenes[name] else {
            throw RenderJobError("\(plan.name): no sequence named \(plan.item.sequence ?? "")")
        }
        return Edit.shots(of: name, in: sequence)
    }

    /// True for items that mix clips: edits, animatics and contact sheets.
    public static func handles(_ plan: RenderJobPlan) -> Bool {
        plan.contactSheet || plan.animatic || (plan.item.edit != nil && plan.item.shot == nil)
    }

    /// The item's scene, or the live game, as the base for every clip. Clips fork it.
    public static func scene(_ plan: RenderJobPlan, base: URL, game existing: Game? = nil) throws -> Game {
        if let existing { return existing }
        guard let scene = plan.item.scene else { throw RenderJobError("\(plan.name): scene is required") }
        let game = Game(terrain: false)
        try game.openScene(at: URL(fileURLWithPath: scene, relativeTo: base).standardizedFileURL)
        return game
    }

    public static func player(_ plan: RenderJobPlan, game: Game) throws -> EditPlayer {
        do {
            if let name = plan.item.edit { return try EditPlayer(game, edit: name) }
            return try EditPlayer(game, edit: edit(for: plan, in: game))
        }
        catch let error as TrackError { throw RenderJobError("\(plan.name): \(error.message)") }
    }

    /// One image per clip at the middle of its source range, with per-clip grade
    /// and the shot's display exposure applied when `display` is true.
    public static func stills(_ player: EditPlayer, base: Game, renderer: FrameRenderer, settings: RenderSettings,
                              display: Bool, grade: CompositeStack? = nil, assetRoot: URL? = nil) throws -> [HDRFrame] {
        try heldPictures(player, base: base, renderer: renderer, settings: settings, display: display,
                         grade: grade, assetRoot: assetRoot, master: nil).map(\.image)
    }

    static func heldPictures(_ player: EditPlayer, base: Game, renderer: FrameRenderer, settings: RenderSettings,
                             display: Bool, grade: CompositeStack?, assetRoot: URL?, master: CompositeStack?) throws -> [EditPicture] {
        let tracer = PassTracer()
        let source = EditPassSource(settings, master: master, tracer: tracer)
        var anyGraded = false
        let raw: [(picture: EditPicture, graded: Bool)] = try player.timeline.allSpans.prefix(player.edit.pictureClips.count).map { span in
            let tick = span.source.lowerBound + span.source.count / 2
            if span.clip.video != nil {
                let look = Compositor.activeClipGrade(item: grade, clip: span.clip.grade, shot: nil, environment: nil)
                let frame = try player.media.frame(span, at: Double(tick), settings: settings, grade: look,
                                                   frameIndex: span.index, assetRoot: assetRoot, outputSize: false)
                if look != nil { anyGraded = true }
                player.media.release(except: [])
                return (EditPicture(image: frame), look != nil)
            }
            let game = try EditPlayer.prepare(base, span: span, at: tick)
            let renderScene = game.frameScene(indirect: renderer.indirect, aspect: settings.renderAspect)
            let shot = span.clip.shot.flatMap { game.cutscenes[span.clip.sequence]?.shot(named: $0) }
            let clipGrade = Compositor.activeClipGrade(item: grade, clip: span.clip.grade,
                                                       shot: shot?.grade, environment: game.currentEnvironment.grade)
            var (image, passes) = try source.render(renderScene, game: game, renderer: renderer,
                                                    seed: FrameRenderer.seed(tick: tick), clip: span.index, grade: clipGrade)
            var graded = false
            if let clipGrade {
                image = try Compositor.applyIfActive(clipGrade, to: image, settings: settings,
                                                     passes: passes, frameIndex: span.index, assetRoot: assetRoot)
                graded = true
                anyGraded = true
            }
            let gain = display ? exp2f(player.exposure(clip: span.index)) : 1
            let out = gain == 1 ? image : HDRFrame(width: image.width, height: image.height, pixels: image.pixels.map { $0 * gain })
            var picture = EditPicture(image: out)
            if !source.needed.isEmpty, let passes { picture.layers = [.init(passes, 1)] }
            return (picture, graded)
        }
        return raw.map { entry in
            guard anyGraded, !entry.graded else { return entry.picture }
            return EditPicture(image: entry.picture.image.resampled(to: settings), layers: entry.picture.layers)
        }
    }

    /// Mix held clip stills with the edit's weights at the current tick.
    static func held(_ stills: [EditPicture], _ layers: [EditTimeline.Layer], timeline: EditTimeline, settings: RenderSettings) -> EditPicture {
        let w = stills.first?.image.width ?? settings.renderWidth
        let h = stills.first?.image.height ?? settings.renderHeight
        var pixels = [V3](repeating: .zero, count: w * h)
        var contributions = [EditPassLayer]()
        for layer in layers where layer.weight > 0 {
            let image = stills[layer.clip].image
            let span = timeline.allSpans[layer.clip]
            contributions.append(.init(stills[layer.clip].layers.first?.data, Float(layer.weight), track: span.videoTrack))
            span.composite(image, weight: layer.weight, into: &pixels)
        }
        return EditPicture(image: HDRFrame(width: w, height: h, pixels: pixels), layers: contributions)
    }

    /// Write one edit frame as EXR or PNG, applying active `overlays` after display
    /// encoding (for PNG) or in scene-linear space (for EXR).
    static func writeFrame(_ image: HDRFrame, passes: PassFrame?, frame: Int, overlayTick: Int, edit: Edit, game: Game,
                           plan: RenderJobPlan, url: (String) -> URL, transform: DisplayTransform) throws {
        let settings = plan.settings
        switch plan.format {
        case .exr:
            var out = image.resampled(to: settings)
            if edit.overlays?.isEmpty == false {
                out = EditOverlayRenderer.apply(edit.overlays, at: overlayTick, to: out, texture: game.texture)
            }
            try RenderSequence.write(out, passes: passes, frame: frame, plan: plan, url: url)
        case .png:
            var rgb = transform.rgb8(image, settings: settings)
            if edit.overlays?.isEmpty == false {
                EditOverlayRenderer.apply(edit.overlays, at: overlayTick, toRGB8: &rgb,
                                          width: settings.width, height: settings.height,
                                          transform: transform, texture: game.texture)
            }
            let data = HDRFrame.png(width: settings.width, height: settings.height, rgb: rgb, compress: true)
            try data.write(to: url(plan.path(frame: frame)), options: .atomic)
            try RenderSequence.writePassFiles(passes, frame: frame, plan: plan, url: url)
        case .movie: throw RenderJobError("movies are not frame sequences")
        }
    }

    /// Render an edit as an EXR or PNG sequence. Like `RenderSequence.run`,
    /// matching frames are verified and the shutter never integrates across a cut.
    public static func run(_ plan: RenderJobPlan, player: EditPlayer, game: Game, base: URL, renderer: FrameRenderer,
                           item: Int = 0, progress: (RenderProgress) -> Void = { _ in }) throws -> RenderItemReport {
        guard plan.format != .movie else { throw RenderJobError("\(plan.name): movies need meridian-metal") }
        let clock = ContinuousClock(), began = clock.now
        let settings = plan.settings, display = plan.format != .exr
        let lutRoot = Compositor.jobAssetRoot(scene: plan.item.scene, base: base)
        let masterGrade = Compositor.activeEditGrade(item: plan.item.grade, edit: player.edit.grade)
        let uniformOutput = settings.scale != 1 && player.hasAnyGrade(jobGrade: plan.item.grade)
        let transform = plan.transform(forEdit: player.edit, environment: game.currentEnvironment)
        let schedule = plan.schedule(ticks: player.duration)
        let indices = try renderer.assignment?.frames ?? plan.editFrameRange(totalFrames: schedule.frames)
        let store = try RenderFrameStore(plan, game: game, base: base, renderer: renderer, ticks: player.duration, edit: player.edit, frames: indices)
        let stills: [EditPicture]?
        if plan.animatic && store.skipped.count < indices.count {
            do {
                stills = try heldPictures(player, base: game, renderer: renderer, settings: settings,
                                         display: display, grade: plan.item.grade, assetRoot: lutRoot, master: masterGrade)
            } catch let error as CompositeError { throw RenderJobError("grade: \(error.message)") }
        } else { stills = nil }
        var source = EditPassSource(settings, master: masterGrade, plan: plan, tracer: PassTracer())
        var passes = EditPassExposure(master: masterGrade, requested: plan.passes)
        var motionTicks = Set<Int>()
        if plan.passes.contains(.motion) {
            for index in indices where !store.skipped.contains(index) {
                let window = schedule[index]
                motionTicks.formUnion((window.first - 1)..<window.last)
            }
        }
        var frame = 0, written = 0, integrated = 0, renders = stills?.count ?? 0, renderSeconds = 0.0
        var exposure = MovieExposure(), previous: EditPlayer.Pose?, started = clock.now
        let firstNeededTick = indices.isEmpty ? player.duration : schedule[indices.lowerBound].first
        for _ in 0..<player.duration {
            if frame >= indices.upperBound { break }
            var mixed: EditPicture?
            while frame < indices.upperBound, schedule[frame].first <= player.tick {
                let window = schedule[frame], inRange = indices.contains(frame), skipping = !inRange || store.skipped.contains(frame)
                if previous?.continues(into: player) != false {
                    if !skipping {
                        if exposure.samples == 0 { started = clock.now }
                        if mixed == nil {
                            if let stills { mixed = held(stills, player.layers, timeline: player.timeline, settings: settings) }
                            else {
                                do {
                                    mixed = try player.sample(renderer, settings: settings, display: display,
                                                               grade: plan.item.grade, frameIndex: plan.firstFrame + frame,
                                                               assetRoot: lutRoot, passes: source)
                                } catch let error as CompositeError { throw RenderJobError("grade: \(error.message)") }
                                renders += player.layers.filter { $0.weight > 0 }.count
                            }
                        }
                        let picture = mixed!
                        let image = picture.image, weight = window.weight(at: player.tick)
                        let sample = uniformOutput && (image.width != settings.width || image.height != settings.height) ? image.resampled(to: settings) : image
                        exposure.add(sample, weight: weight)
                        passes.add(picture.layers, weight: weight)
                    }
                    if player.tick < window.last {
                        if inRange { previous = player.pose }
                        break
                    }
                }
                if !skipping {
                    if exposure.samples > 1 { integrated += 1 }
                    let data = passes.finish()
                    let graded = try passes.gradeForJob(exposure.image, settings: settings,
                                                       frameIndex: plan.firstFrame + frame, assetRoot: lutRoot)
                    try store.write(frame) { url in
                        if player.edit.overlays?.isEmpty == false || transform != plan.transform {
                            try writeFrame(graded, passes: data, frame: frame, overlayTick: window.first, edit: player.edit,
                                           game: game, plan: plan, url: url, transform: transform)
                        } else {
                            try RenderSequence.write(graded, passes: data, frame: frame, plan: plan, url: url)
                        }
                    }
                    written += 1
                    renderSeconds += (clock.now - started).seconds
                }
                if inRange {
                    progress(RenderProgress(item: item, name: plan.name, frame: frame, frames: schedule.frames,
                                            written: !skipping, seconds: skipping ? 0 : (clock.now - started).seconds))
                }
                exposure = MovieExposure()
                previous = nil
                passes = EditPassExposure(master: masterGrade, requested: plan.passes)
                frame += 1
            }
            if frame >= indices.upperBound { break }
            if motionTicks.contains(player.tick) {
                source.previous = try player.motionScenes(settings: settings)
            }
            // Animatic stills hold; frames before `indices` are skipped directly to `firstNeededTick`.
            if stills != nil || player.tick + 1 < firstNeededTick { player.skip() } else { try player.step() }
        }
        guard frame == indices.upperBound else { throw RenderJobError("\(plan.name): incomplete edit") }
        return RenderItemReport(name: plan.name, output: plan.output, renderer: renderer.name, width: settings.width,
                                height: settings.height, fps: plan.fps, fpsDenominator: plan.item.fpsDenominator,
                                ticks: player.duration, frames: indices.count, written: written,
                                skipped: indices.count - written, renderedPoses: renders, integratedFrames: integrated,
                                samples: renderer.samples, bounces: renderer.bounces, passes: plan.passes,
                                secondsPerFrame: written > 0 ? renderSeconds / Double(written) : nil, seconds: (clock.now - began).seconds)
    }
}

extension RenderJobPlan {
    /// Display transform for an edit: explicit job transform > job/edit master grade transform > scene grade transform > default.
    public func transform(forEdit edit: Edit?, environment: SceneEnvironment? = nil) -> DisplayTransform {
        guard defaultTransform, format != .exr else { return transform }
        let master = Compositor.activeEditGrade(item: item.grade, edit: edit?.grade)
        let preferred = master?.transform ?? (item.grade == nil && edit?.grade == nil ? environment?.grade?.transform : nil)
        guard let preferred else { return transform }
        if format == .png { return preferred.isSDR ? preferred : .filmic }
        return !preferred.isHDR || codec.supportsHDR ? preferred : transform
    }
}

extension RenderSequence {
    /// Render one frame-sequence or contact-sheet item with a portable or native
    /// frame source: edits and animatics mix clips, everything else plays one sequence.
    public static func render(_ plan: RenderJobPlan, base: URL, live: Game? = nil, renderer: FrameRenderer, item: Int = 0,
                              progress: (RenderProgress) -> Void = { _ in }) throws -> RenderItemReport {
        guard RenderEdit.handles(plan) else {
            let (game, ticks) = try prepare(plan, base: base, game: try live?.fork())
            return try run(plan, game: game, ticks: ticks, base: base, renderer: renderer, item: item, progress: progress)
        }
        let game = try RenderEdit.scene(plan, base: base, game: live)
        if plan.contactSheet { return try RenderContactSheet.run(plan, game: game, base: base, renderer: renderer, item: item) }
        if plan.timed { return try RenderEdit.runTimed(plan, game: game, base: base, renderer: renderer, item: item, progress: progress) }
        let player = try RenderEdit.player(plan, game: game)
        try RenderEdit.attachCaches(plan, player: player, game: game, base: base)
        return try RenderEdit.run(plan, player: player, game: game, base: base,
                                  renderer: renderer, item: item, progress: progress)
    }
}

/// A grid of one frame per shot or clip, in order, left to right and top to bottom.
public enum RenderContactSheet {
    public static let gap = 8

    public static func run(_ plan: RenderJobPlan, game: Game, base: URL, renderer: FrameRenderer, item: Int = 0) throws -> RenderItemReport {
        let clock = ContinuousClock(), began = clock.now
        let player = try RenderEdit.player(plan, game: game)
        let target = URL(fileURLWithPath: plan.output, relativeTo: base).standardizedFileURL
        if FileManager.default.fileExists(atPath: target.path) && !plan.overwrite {
            throw RenderJobError("\(target.path) exists; set overwrite to replace it")
        }
        let stills = try RenderEdit.stills(player, base: game, renderer: renderer, settings: plan.settings, display: true,
                                           assetRoot: Compositor.jobAssetRoot(scene: plan.item.scene, base: base))
        let cell = (plan.settings.width, plan.settings.height)
        let columns = Int(Double(stills.count).squareRoot().rounded(.up)), rows = (stills.count + columns - 1) / columns
        let width = columns * cell.0 + (columns + 1) * gap, height = rows * cell.1 + (rows + 1) * gap
        guard RenderSettings.validSize(width, height) else { throw RenderJobError("\(plan.name): the sheet would be \(width)×\(height); use a smaller width and height") }
        var sheet = [UInt8](repeating: 24, count: width * height * 3)
        for (i, still) in stills.enumerated() {
            let rgb = plan.transform.rgb8(still, settings: plan.settings)
            let x0 = gap + (i % columns) * (cell.0 + gap), y0 = gap + (i / columns) * (cell.1 + gap)
            for y in 0..<cell.1 {
                let row = ((y0 + y) * width + x0) * 3
                sheet.replaceSubrange(row..<(row + cell.0 * 3), with: rgb[(y * cell.0 * 3)..<((y + 1) * cell.0 * 3)])
            }
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try HDRFrame.png(width: width, height: height, rgb: sheet, compress: true).write(to: target, options: .atomic)
        return RenderItemReport(name: plan.name, output: plan.output, renderer: renderer.name, width: width, height: height,
                                fps: plan.fps, fpsDenominator: plan.item.fpsDenominator,
                                ticks: player.duration, frames: 1, written: 1, skipped: 0, renderedPoses: stills.count,
                                integratedFrames: 0, samples: renderer.samples, bounces: renderer.bounces, passes: [],
                                secondsPerFrame: nil, seconds: (clock.now - began).seconds)
    }
}
