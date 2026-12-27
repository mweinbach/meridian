import Foundation
import Meridian

extension Catalog {
    static let clampNote = "cap on the bounced light one path sample adds past its first blurry surface, above 0; biased, omit for the true image"
    static let noiseThresholdNote = "relative standard error threshold 0.0001...1.0 for deterministic adaptive path sampling; requires samples, omit to trace every sample"
    static let minSamplesNote = "minimum path samples per pixel 1...samples when noiseThreshold is set; defaults to min(samples, 16)"
    static let renderJob = Operation("Run an ordered render job: EXR or PNG frame sequences with optional passes, and movies. Items without a scene render a copy of the live session. Sequences reuse only verified frames from matching render inputs. Software and cpuPath sequences run in-process on any platform; Metal renderers and movies use meridian-metal beside the CLI. Returns per-item frames written, skipped, seconds per frame and samples. See Docs/FilmOutput.md.", [
        "job": "renderJob object {items:[renderJobItem]}; paths are project-relative",
        "path": "project-relative .json render job file; use instead of job"
    ])

    static let renderJobItem = Operation("One render job item. Only output is required.", required: ["output"], [
        "output": "frame pattern ending .exr or .png with one run of # for the number (e.g. @renders/shot.####.exr), or a .mov/.mp4 movie",
        "name": "label for progress and the report", "scene": "scene, project folder or manifest; omit for the live session",
        "sequence": "cutscene to play from its start", "startTick": "ticks to advance before the first frame, 0...216000",
        "ticks": "clip length in 60 Hz ticks, 1...216000; omit for the remaining sequence or replay",
        "width": "output pixels, default 1920", "height": "output pixels, default 1080",
        "scale": "render scale 0.1...4, default 1", "exposure": "stops, default 0; not applied to linear EXR",
        "fps": "numerator of \(PictureRate.options), default the edit's explicit rate or 30",
        "fpsDenominator": "1001 with fps 24000, 30000 or 60000. Omit for whole rates",
        "shutter": "degrees, default 0. Whole-tick exposures need at least 6 times the picture rate, up to 360",
        "renderer": "metal (default), software, metalPath or cpuPath",
        "transport": "standard (default) or offline for nested refraction, caustics and skin. Offline requires cpuPath",
        "samples": "path samples per pose \(RayRenderer.sampleRange), default 64", "bounces": "path bounces \(RayRenderer.bounceRange), default 3",
        "denoise": "denoise metalPath poses, default false",
        "clamp": Catalog.clampNote,
        "noiseThreshold": Catalog.noiseThresholdNote,
        "minSamples": Catalog.minSamplesNote,
        "passes": "any of " + RenderPass.allCases.map(\.rawValue).joined(separator: ", ") + " for EXR or PNG sequences including full edits. Omit for movies, animatics and contact sheets",
        "passFiles": "also write each pass as its own EXR (always on for PNG sequences with passes)",
        "matteSamples": "object coverage samples per pixel axis 1...8, default 3",
        "passSamples": "rays per pixel 1...256 for lens and shutter passes. Omit for pixel centres with surface or 9 rays with visible",
        "passPolicy": "surface (default) selects the first alpha-tested interface. visible samples opacity and follows transmission",
        "codec": "movie codec h264, hevc10, prores422HQ or prores4444", "transform": "filmic, filmicRec709, agx, agxPunchy, pq, hlg or linear (EXR default)",
        "grade": "optional compositeStack object overriding shot and scene grade for this item; see setGrade",
        "compression": "EXR none, rle, zips, zip or piz (default zip where available)",
        "exrLayout": "EXR scanline (default), tiled, multipart or tiledMultipart. Multipart needs one or more passes alongside beauty",
        "pixelType": "store every EXR channel as half or float; omit for half colour and normals with float depth and motion (Cryptomatte is always float)",
        "masteringPrimaries": "mastering display gamut rec709, p3D65 or rec2020 with D65 white, for a pq or hlg movie; needs masteringLuminance",
        "masteringChromaticities": "instead of masteringPrimaries: CIE xy of red, green, blue and white, eight numbers 0...1",
        "masteringLuminance": "[black, peak] of the mastering display in cd/m², for example [0.005, 1000]",
        "maxCLL": "content light level in cd/m² for a pq or hlg movie, with maxFALL", "maxFALL": "frame-average light level in cd/m², with maxCLL",
        "measureLightLevel": "compute maxCLL and maxFALL from the encoded frames instead; the report states them",
        "firstFrame": "number of the first frame, default 1",
        "resume": "reuse frames with matching settings, scene, assets and output hashes, default true",
        "overwrite": "replace existing outputs, including unverified files, default false",
        "audio": "movie soundtrack, default true", "hud": "movie captions and objectives, SDR only",
        "shot": "shot of sequence with its handles, or * for every shot of the sequence or edit; name outputs with {shot}",
        "edit": "named edit to render with its transitions, instead of a sequence",
        "handles": "extra ticks before and after a shot, 0...216000; default the edit's",
        "animatic": "hold one pose per clip for a fast timing preview", "contactSheet": "one .png tiling a frame of every shot or clip",
        "cache": "project-relative .mcache to play instead of stepping (see bakeCache); {sequence} names one per sequence, required for edits",
        "bake": "bake or resume cache first when it is missing, short or stale",
        "subTick": "between 60 Hz ticks: nearest (legacy), blend, or velocity (rigid bodies follow their velocities); sequences, shots and edits",
        "shutterSamples": "stratified times per frame across the shutter, 1...64; any shutter 0...360 then works, in edits too",
        "shutterCurve": "box (default), triangle or cosine shutter weighting",
        "frameRange": "[first, last] frame numbers to render (default firstFrame 1); supports sequences, shots and edits (including edit movies with matching trimmed audio)"
    ])
}

extension AgentSession {
    func renderJob(_ a: Arguments) throws -> any Encodable {
        let project = try project()
        var job: RenderJob
        do {
            switch (a.fields["job"], a.fields["path"]) {
            case (.some(let value), nil):
                job = try RenderJob.decode(JSONEncoder().encode(value))
            case (nil, .some):
                let url = try project.resolve(expanded(a.string("path")))
                job = try RenderJob.decode(Data(contentsOf: url))
            default: throw Fault("Specify exactly one of job or path")
            }
        } catch let error as RenderJobError { throw Fault(error.message) }
        // Pin every path inside the project before anything is rendered.
        for i in job.items.indices {
            job.items[i].output = try project.resolve(expanded(job.items[i].output)).path
            if let scene = job.items[i].scene { job.items[i].scene = try project.resolve(expanded(scene)).path }
            if let cache = job.items[i].cache { job.items[i].cache = try project.resolve(expanded(cache)).path }
            if var grade = job.items[i].grade {
                try expandGradeAssets(&grade)
                job.items[i].grade = grade
            }
        }
        let plans: [RenderJobPlan]
        do {
            _ = try job.plans()
            job = try job.expandingShots(base: project.root, live: game)
            plans = try job.plans()
        } catch let error as RenderJobError { throw Fault(error.message) }
        let native = plans.contains { $0.format == .movie || $0.renderer == .metal || $0.renderer == .metalPath }
        let started = Date()
        let report: RenderJobReport
        if native {
            report = try nativeJob(job, project: project)
        } else {
            var items = [RenderItemReport]()
            for (index, plan) in plans.enumerated() {
                do {
                    items.append(try RenderSequence.render(plan, base: project.root, live: plan.item.scene == nil ? game : nil,
                                                           renderer: FrameRenderer.portable(plan), item: index))
                } catch let error as RenderJobError { throw Fault(error.message, code: "renderFailed") }
            }
            report = RenderJobReport(items: items)
        }
        return JSON.object([
            "items": try JSONDecoder().decode(JSON.self, from: JSONEncoder().encode(report.items)),
            "frames": .integer(report.frames), "written": .integer(report.written),
            "seconds": .real(Date().timeIntervalSince(started))
        ])
    }

    private func nativeJob(_ job: RenderJob, project: GameProject) throws -> RenderJobReport {
        #if os(macOS)
        let manager = FileManager.default
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { throw Fault("Missing CLI location") }
        let player = executable.deletingLastPathComponent().appendingPathComponent("meridian-metal")
        guard manager.isExecutableFile(atPath: player.path) else { throw Fault("Build the meridian-metal product beside meridian.") }
        let captures = try project.resolve(".meridian/captures")
        try manager.createDirectory(at: captures, withIntermediateDirectories: true)
        var job = job, temporary = [URL]()
        defer { for url in temporary { try? manager.removeItem(at: url) } }
        // The player cannot see this session, so live items render a saved copy.
        if job.items.contains(where: { $0.scene == nil }) {
            let live = captures.appendingPathComponent(UUID().uuidString + ".scene.json")
            try game.save(startingWith: game.playback.map { CutscenePlayback(name: $0.name, tick: $0.tick) })
                .write(to: live, options: .withoutOverwriting)
            temporary.append(live)
            for i in job.items.indices where job.items[i].scene == nil { job.items[i].scene = live.path }
        }
        let file = captures.appendingPathComponent(UUID().uuidString + ".job.json")
        try JSONEncoder().encode(job).write(to: file, options: .withoutOverwriting)
        temporary.append(file)
        let process = Process()
        process.executableURL = player
        process.arguments = ["--job", file.path]
        process.currentDirectoryURL = project.root
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let lines = output.split(separator: UInt8(ascii: "\n"))
        struct Line: Decodable { let report: RenderJobReport }
        guard process.terminationStatus == 0, let last = lines.last,
              let line = try? JSONDecoder().decode(Line.self, from: Data(last)) else {
            let message = String(decoding: output.suffix(1500), as: UTF8.self)
            throw Fault("Native render job failed. \(message)", code: "renderFailed")
        }
        return line.report
        #else
        throw Fault("Metal renderers and movies require macOS; use software or cpuPath sequences", code: "unavailable")
        #endif
    }
}
