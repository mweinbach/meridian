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
        for (i, item) in self.items.enumerated() {
            guard item.shot == "*" else {
                items.append(item.naming(sequence: item.sequence, shot: item.shot, edit: item.edit))
                continue
            }
            let game = try scene(item)
            var targets = [(sequence: String, shot: String?)](), handles = item.handles
            if let name = item.edit {
                guard let edit = game.edits[name] else { throw RenderJobError("items[\(i)]: no edit named \(name)") }
                handles = handles ?? edit.handles
                for clip in edit.clips where !targets.contains(where: { $0.sequence == clip.sequence && $0.shot == clip.shot }) {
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
            return edit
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
        do { return try EditPlayer(game, edit: edit(for: plan, in: game)) }
        catch let error as TrackError { throw RenderJobError("\(plan.name): \(error.message)") }
    }

    /// One image per clip at the middle of its source range, with the shot's
    /// display exposure applied when `display` is true.
    public static func stills(_ player: EditPlayer, base: Game, renderer: FrameRenderer, settings: RenderSettings,
                              display: Bool) throws -> [HDRFrame] {
        try player.timeline.spans.map { span in
            let tick = span.source.lowerBound + span.source.count / 2
            let game = try EditPlayer.prepare(base, span: span, at: tick)
            let image = try renderer.render(game.frameScene(indirect: renderer.indirect, aspect: settings.renderAspect),
                                            settings, FrameRenderer.seed(tick: tick))
            let gain = display ? exp2f(player.exposure(clip: span.index)) : 1
            return gain == 1 ? image : HDRFrame(width: image.width, height: image.height, pixels: image.pixels.map { $0 * gain })
        }
    }

    /// Mix held clip stills with the edit's weights at the current tick.
    static func held(_ stills: [HDRFrame], _ layers: [EditTimeline.Layer], settings: RenderSettings) -> HDRFrame {
        var pixels = [V3](repeating: .zero, count: settings.renderWidth * settings.renderHeight)
        for layer in layers where layer.weight > 0 {
            let image = stills[layer.clip], w = Float(layer.weight)
            for i in pixels.indices { pixels[i] += image.pixels[i] * w }
        }
        return HDRFrame(width: settings.renderWidth, height: settings.renderHeight, pixels: pixels)
    }

    /// Render an edit as an EXR or PNG sequence. Like `RenderSequence.run`,
    /// complete frames are skipped and the shutter never integrates across a cut.
    public static func run(_ plan: RenderJobPlan, player: EditPlayer, game: Game, base: URL, renderer: FrameRenderer,
                           item: Int = 0, progress: (RenderProgress) -> Void = { _ in }) throws -> RenderItemReport {
        guard plan.format != .movie else { throw RenderJobError("\(plan.name): movies need meridian-metal") }
        let clock = ContinuousClock(), began = clock.now
        let settings = plan.settings, display = plan.format != .exr
        let schedule = MovieShutter(ticks: player.duration, fps: plan.fps, degrees: plan.animatic ? 0 : plan.shutter)
        let files = FileManager.default
        func url(_ path: String) -> URL { URL(fileURLWithPath: path, relativeTo: base).standardizedFileURL }
        var skip = [Bool](repeating: false, count: schedule.frames)
        for frame in 0..<schedule.frames where files.fileExists(atPath: url(plan.path(frame: frame)).path) && !plan.overwrite {
            guard plan.resume else { throw RenderJobError("\(url(plan.path(frame: frame)).path) exists; set resume or overwrite") }
            skip[frame] = FrameFile.isComplete(url(plan.path(frame: frame)))
        }
        try files.createDirectory(at: url(plan.path(frame: 0)).deletingLastPathComponent(), withIntermediateDirectories: true)
        let stills = plan.animatic ? try self.stills(player, base: game, renderer: renderer, settings: settings, display: display) : nil
        var frame = 0, written = 0, integrated = 0, renders = stills?.count ?? 0, renderSeconds = 0.0
        var exposure = MovieExposure(), previous: EditPlayer.Pose?, started = clock.now
        for _ in 0..<player.duration {
            var mixed: HDRFrame?
            while frame < schedule.frames, schedule[frame].first <= player.tick {
                let window = schedule[frame], skipping = skip[frame]
                if previous?.continues(into: player) != false {
                    if !skipping {
                        if exposure.samples == 0 { started = clock.now }
                        if mixed == nil {
                            if let stills { mixed = held(stills, player.layers, settings: settings) }
                            else {
                                mixed = try player.picture(renderer, settings: settings, display: display)
                                renders += player.layers.filter { $0.weight > 0 }.count
                            }
                        }
                        exposure.add(mixed!, weight: window.weight(at: player.tick))
                    }
                    if player.tick < window.last {
                        previous = player.pose
                        break
                    }
                }
                if !skipping {
                    if exposure.samples > 1 { integrated += 1 }
                    try RenderSequence.write(exposure.image, passes: nil, frame: frame, plan: plan, url: url)
                    written += 1
                    renderSeconds += (clock.now - started).seconds
                }
                progress(RenderProgress(item: item, name: plan.name, frame: frame, frames: schedule.frames,
                                        written: !skipping, seconds: skipping ? 0 : (clock.now - started).seconds))
                exposure = MovieExposure()
                previous = nil
                frame += 1
            }
            // Animatic stills hold; only a movie's sound needs the clips to run.
            if stills == nil { try player.step() } else { try player.skip() }
        }
        guard frame == schedule.frames else { throw RenderJobError("\(plan.name): incomplete edit") }
        return RenderItemReport(name: plan.name, output: plan.output, renderer: renderer.name, width: settings.width,
                                height: settings.height, fps: plan.fps, ticks: player.duration, frames: frame, written: written,
                                skipped: frame - written, renderedPoses: renders, integratedFrames: integrated,
                                samples: renderer.samples, bounces: renderer.bounces, passes: [],
                                secondsPerFrame: written > 0 ? renderSeconds / Double(written) : nil, seconds: (clock.now - began).seconds)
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
        let stills = try RenderEdit.stills(player, base: game, renderer: renderer, settings: plan.settings, display: true)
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
                                fps: plan.fps, ticks: player.duration, frames: 1, written: 1, skipped: 0, renderedPoses: stills.count,
                                integratedFrames: 0, samples: renderer.samples, bounces: renderer.bounces, passes: [],
                                secondsPerFrame: nil, seconds: (clock.now - began).seconds)
    }
}
