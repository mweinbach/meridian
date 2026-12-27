import Foundation
import Meridian

extension Catalog {
    static let movie = Operation("Export the live scene as a native Metal movie with synchronized game audio. macOS 26+, meridian-metal beside the CLI. The project and playhead remain unchanged.", required: ["path"], [
        "path": "project .mp4 or .mov destination", "sequence": "named cutscene to start from the beginning",
        "seconds": "duration from 1/60 to 3600 seconds, omit to capture the remaining sequence or replay",
        "fps": "numerator of \(PictureRate.options), default 30", "width": "even output width, default 1920",
        "fpsDenominator": "1001 with fps 24000, 30000 or 60000. Omit for whole rates",
        "shutter": "degrees of motion integration, default 0 (sharp). Use 6 times the picture rate through 360",
        "height": "even output height, default 1080", "exposure": "exposure offset in stops", "scale": "render scale 0.1...4",
        "hud": "include on-screen captions and objective overlay (SDR only)", "mute": "omit all audio",
        "overwrite": "replace an existing movie",
        "renderer": "metal (raster, default), metalPath (Metal path tracing) or cpuPath (CPU path tracing)",
        "samples": "path tracing samples per pose, integer \(RayRenderer.sampleRange), default 16; needs a path renderer",
        "bounces": "path tracing bounces, integer \(RayRenderer.bounceRange), default 3; needs a path renderer",
        "denoise": "denoise each metalPath pose, default false",
        "codec": "h264 (8-bit, default), hevc10 (Main10), prores422HQ or prores4444 (.mov only)",
        "transform": "filmic (sRGB, default), filmicRec709 (BT.1886), agx, agxPunchy, pq or hlg (Rec.2020 HDR; hevc10 or ProRes)"
    ])
}

extension AgentSession {
    /// Validate renderer, codec and colour choices with the job model before
    /// launching the player, and translate them to its flags.
    func movieOptions(_ a: Arguments) throws -> [String] {
        var item = RenderJobItem(output: "check.mov")
        if let raw = try a.optionalString("renderer") {
            guard let renderer = RenderJobRenderer(rawValue: raw), renderer != .software else {
                throw Fault("Expected renderer metal, metalPath or cpuPath")
            }
            item.renderer = renderer
        }
        if a.fields["samples"] != nil { item.samples = try a.integer("samples", default: 16) }
        if a.fields["bounces"] != nil { item.bounces = try a.integer("bounces", default: 3) }
        if a.fields["denoise"] != nil { item.denoise = try a.bool("denoise", default: false) }
        if let raw = try a.optionalString("codec") {
            guard let codec = MovieCodec(rawValue: raw) else { throw Fault("Expected codec \(MovieCodec.allCases.map(\.rawValue))") }
            item.codec = codec
        }
        if let raw = try a.optionalString("transform") {
            guard let transform = DisplayTransform(rawValue: raw) else {
                throw Fault("Expected transform \(DisplayTransform.allCases.map(\.rawValue))")
            }
            item.transform = transform
        }
        if try a.bool("hud", default: false) { item.hud = true }
        if (item.renderer ?? .metal).traces && item.samples == nil { item.samples = 16 }
        let path = try a.string("path")
        let plan: RenderJobPlan
        do {
            if !path.lowercased().hasSuffix(".mov") && item.codec?.requiresMOV == true { throw Fault("ProRes needs a .mov path") }
            plan = try item.plan()
        } catch let error as RenderJobError { throw Fault(error.message) }
        var flags = ["--codec", plan.codec.rawValue, "--transform", plan.transform.rawValue]
        switch plan.renderer {
        case .metalPath: flags += ["--raytrace"]
        case .cpuPath: flags += ["--cpu-trace"]
        default: return flags
        }
        flags += ["--samples", "\(plan.samples)", "--bounces", "\(plan.bounces)"]
        if plan.renderer == .metalPath { flags.append(plan.denoise ? "--denoise" : "--raw") }
        return flags
    }

    func renderMovie(_ a: Arguments) throws -> any Encodable {
        #if os(macOS)
        guard #available(macOS 26, *) else { throw Fault("Movie export requires macOS 26 or later") }
        let project = try project(), manager = FileManager.default
        let path = try expanded(a.string("path"))
        let url = try project.resolve(path)
        guard ["mp4", "mov"].contains(url.pathExtension.lowercased()) else { throw Fault("Expected .mp4 or .mov") }
        let overwrite = try a.bool("overwrite", default: false)
        if manager.fileExists(atPath: url.path) && !overwrite { throw Fault("Movie already exists", code: "fileExists") }
        let width = try a.integer("width", default: 1920), height = try a.integer("height", default: 1080)
        let fps = try a.integer("fps", default: 30)
        let rate = PictureRate(fps, denominator: try a.integer("fpsDenominator", default: 1))
        let settings = try RenderSettings(width: width, height: height, scale: a.float("scale", default: 1),
                                          exposure: a.float("exposure", default: 0))
        guard width.isMultiple(of: 2), height.isMultiple(of: 2), rate.supported else {
            throw Fault("Use even dimensions and one of \(PictureRate.options) fps")
        }
        let shutter = try a.double("shutter", default: 0, in: 0...360)
        do { try MovieShutter.validate(shutter, fps: fps, fpsDenominator: rate.denominator) }
        catch { throw Fault(String(describing: error)) }
        let options = try movieOptions(a)
        let sequence = try a.optionalString("sequence")
        let clip: CutscenePlayback?
        if let sequence {
            guard game.cutscenes[sequence] != nil else { throw Fault("No sequence named \(sequence)") }
            clip = CutscenePlayback(name: sequence)
        } else {
            clip = game.playback.map { CutscenePlayback(name: $0.name, tick: $0.tick) }
        }
        let ticks: Int
        if a.fields["seconds"] != nil {
            let seconds = try a.double("seconds", default: 0, in: (1.0 / 60)...3600)
            ticks = Int((seconds * 60).rounded())
        } else if let clip, let shot = game.cutscenes[clip.name] {
            ticks = shot.duration - clip.tick
        } else if let remaining = game.replay?.remaining, remaining > 0 {
            ticks = remaining
        } else { throw Fault("Specify seconds or an active sequence or replay") }
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { throw Fault("Missing CLI location") }
        let player = executable.deletingLastPathComponent().appendingPathComponent("meridian-metal")
        guard manager.isExecutableFile(atPath: player.path) else { throw Fault("Build the meridian-metal product beside meridian.") }
        let video = try project.resolve(".meridian/captures/" + UUID().uuidString + ".scene.json")
        try manager.createDirectory(at: video.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try game.save(startingWith: clip).write(to: video, options: .withoutOverwriting)
        defer { try? manager.removeItem(at: video) }
        let process = Process()
        process.executableURL = player
        let mute = try a.bool("mute", default: false)
        let hud = try a.bool("hud", default: false)
        process.arguments = ["--scene", video.path, "--movie", url.path, "--size", "\(width)x\(height)",
                             "--fps", rate.description, "--duration", "\(Double(ticks) / 60)",
                             "--scale", "\(settings.scale)", "--exposure", "\(settings.exposure)"] +
                            (shutter > 0 ? ["--shutter", "\(shutter)"] : []) +
                            (mute ? ["--mute"] : []) + (hud ? ["--hud"] : []) + options
        // The player's actor-isolated AVFoundation export drains audio and video
        // asynchronously. Keep both its streams out of the MCP stdout transport.
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let message = String(decoding: output.suffix(1500), as: UTF8.self)
        guard process.terminationStatus == 0, let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
            throw Fault("Native movie capture failed. \(message)", code: "captureFailed")
        }
        let summary = message.split(whereSeparator: \.isNewline).last { !$0.hasPrefix("{") }.map(String.init) ?? ""
        var result: [String: JSON] = ["path": .string(path), "bytes": .integer(size), "ticks": .integer(ticks), "fps": .integer(fps),
                             "width": .integer(width), "height": .integer(height), "audio": .bool(!mute),
                             "renderer": .string(summary.components(separatedBy: " · ").prefix(2).joined(separator: " · "))]
        if rate.denominator != 1 { result["fpsDenominator"] = .integer(rate.denominator) }
        return JSON.object(result)
        #else
        throw Fault("Native movie capture requires macOS 26 or later")
        #endif
    }
}
