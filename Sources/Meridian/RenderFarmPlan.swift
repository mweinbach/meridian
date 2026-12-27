import Foundation

/// Buffer and uncompressed delivery estimates. Scene geometry, video decoders
/// and device-specific acceleration structures are additional to these costs.
package struct RenderBudget: Codable, Sendable {
    package let workerBytes, outputBytes, stageBytes: Int64

    package init(_ plan: RenderJobPlan, frames: Int) {
        let settings = plan.settings
        let render = Int64(settings.renderWidth * settings.renderHeight)
        let output = Int64(settings.width * settings.height)
        let channels = Int64(plan.passes.reduce(0) { $0 + $1.channels.count })
        let beauty = plan.format == .png ? 3 : 12
        let copies: Int64 = plan.passFiles && plan.format == .exr ? 2 : 1
        // Float RGB render + accumulator, display/encoding buffers and AOVs.
        workerBytes = render * (32 + 8 * channels) + output * (32 + 8 * channels)
        let files = 1 + (plan.passFiles ? plan.passes.count : 0)
        stageBytes = output * (Int64(beauty) + copies * 4 * channels) + Int64(files + 1) * 4096
        outputBytes = stageBytes * Int64(frames)
    }
}

extension RenderFarm {
    /// Frozen, expanded job. No paths to a particular Mac's mount point.
    struct Shot: Codable, Sendable {
        let item: RenderJobItem
        let frames: Range<Int>
        let key, renderer: String
        let budget: RenderBudget

        init(_ plan: RenderJobPlan, directory: URL, renderer: FrameRenderer) throws {
            let game: Game, ticks: Int, edit: Edit?
            let mixing = RenderEdit.handles(plan)
            if mixing {
                game = try RenderEdit.scene(plan, base: directory)
                let player = try RenderEdit.player(plan, game: game)
                ticks = player.duration
                edit = player.edit
            } else {
                (game, ticks) = try RenderSequence.prepare(plan, base: directory)
                edit = nil
            }
            let count = mixing && !plan.timed
                ? MovieShutter(ticks: ticks, fps: plan.fps, degrees: plan.animatic ? 0 : plan.shutter, frameAligned: true).frames
                : plan.frames(ticks: ticks)
            let range: Range<Int>
            if mixing {
                range = try plan.editFrameRange(totalFrames: count)
            } else if let numbers = plan.item.frameRange {
                let first = numbers[0] - plan.firstFrame
                guard first < count else { throw RenderJobError("\(plan.name): frameRange starts past the last frame") }
                range = first..<(min(numbers[1] - plan.firstFrame, count - 1) + 1)
            } else { range = 0..<count }
            guard !range.isEmpty else { throw RenderJobError("\(plan.name): empty frame range") }
            item = plan.item
            frames = range
            key = try plan.renderKey(game: game, base: directory, renderer: renderer, ticks: ticks, edit: edit)
            self.renderer = renderer.name
            budget = RenderBudget(plan, frames: range.count)
        }

        func plan(for range: Range<Int>) throws -> RenderJobPlan {
            let plan = try item.plan()
            // A plain sequence with frameRange switches to the sub-tick path.
            // Keep its original clock. RenderSequence uses the assignment there.
            guard plan.timed else { return plan }
            var copy = item
            copy.frameRange = [plan.firstFrame + range.lowerBound, plan.firstFrame + range.upperBound - 1]
            return try copy.plan()
        }
    }

    static func prepare(_ job: RenderJob, in directory: URL,
                        renderer: (RenderJobPlan) throws -> FrameRenderer) throws -> [Shot] {
        _ = try job.plans()
        for item in job.items {
            guard let scene = item.scene, !scene.isEmpty, !(scene as NSString).isAbsolutePath,
                  !(item.cache.map { ($0 as NSString).isAbsolutePath } ?? false) else {
                throw RenderJobError("Each farm item needs a saved scene and relative scene/cache paths")
            }
        }
        let plans = try job.expandingShots(base: directory).plans()
        var reserved = Set<String>()
        for plan in plans {
            guard plan.format != .movie, !plan.contactSheet else {
                throw RenderJobError("\(plan.name): distribute numbered PNG or EXR frames, then encode the movie separately")
            }
            guard plan.resume, !plan.overwrite, plan.item.bake != true else {
                throw RenderJobError("\(plan.name): shared jobs require resume, no overwrite and read-only caches")
            }
            let parts = plan.output.components(separatedBy: "/")
            guard parts.first == "frames", parts.last?.contains("#") == true,
                  !parts.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." || $0.hasPrefix(".") }),
                  !plan.output.contains("\\"), !plan.output.contains(":") else {
                throw RenderJobError("Use frames/<name>.####.png or .exr with the number in the filename")
            }
            // Reserve the entire numeric run, even across padding widths and
            // case-insensitive volumes. Separate AOVs share this namespace.
            let passes: [RenderPass?] = [nil] + (plan.passFiles ? plan.passes.map { Optional($0) } : [])
            let pattern = plan.output.split(separator: "#", omittingEmptySubsequences: false)
            for pass in passes {
                let prefix = String(pattern[0]) + (pass.map { $0.rawValue + "." } ?? "")
                var suffix = String(pattern[pattern.count - 1].drop(while: { $0.isNumber }))
                if pass != nil && plan.format == .png { suffix = String(suffix.dropLast(4)) + ".exr" }
                let stem = String(prefix.reversed().drop(while: { $0.isNumber }).reversed()) + "#" + suffix
                guard reserved.insert(stem.lowercased()).inserted else {
                    throw RenderJobError("Overlapping beauty or pass output \(plan.output)")
                }
            }
            try validateOutput(plan, in: directory)
        }
        return try plans.map { try Shot($0, directory: directory, renderer: renderer($0)) }
    }

    /// The caller chooses the share. A pre-existing output or resume directory
    /// must never redirect a worker into some other tree.
    static func validateOutput(_ plan: RenderJobPlan, in directory: URL) throws {
        var parent = directory
        var parts = plan.output.components(separatedBy: "/")
        parts[parts.count - 1] = ".meridian-resume"
        for part in parts {
            parent.appendPathComponent(part, isDirectory: true)
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: parent.path)) != nil {
                throw RenderJobError("Shared render output cannot follow \(parent.path)")
            }
        }
    }
}
