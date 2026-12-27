import Foundation
import Meridian
import MeridianAgent

struct DeliveryFailure: LocalizedError, CustomStringConvertible {
    let description: String
    var errorDescription: String? { description }
    init(_ description: String) { self.description = description }
}

/// Zero-based record frame numbers at 30 fps. Movie PTS starts at zero even for a trim.
/// Cue positions stay on the source's 60 Hz clock (including odd ticks).
struct MovieContract {
    var width, height: Int
    var frames: Range<Int>
    var cuts: [Int]
    var captions: [Caption]
    var sounds: [Sound]

    struct Caption {
        let text: String
        var frames: Range<Int>
    }

    struct Sound {
        let name: String
        var tick: Int
        let reference: [Float]

        init(name: String, tick: Int, duration: Int, clip: AudioClip) {
            self.name = name
            self.tick = tick
            // Match up to half a second of the original recording. The mixer pans
            // spatial emitters, so compare the mono sums, independent of gain.
            let count = min(24_000, duration * 800, clip.frames.count * 48_000 / clip.sampleRate)
            reference = (0..<count).map { sample in
                let source = Double(sample) * Double(clip.sampleRate) / 48_000
                let i = Int(source), j = min(i + 1, clip.frames.count - 1)
                let pair = clip.frames[i] + (clip.frames[j] - clip.frames[i]) * Float(source - Double(i))
                return (pair.x + pair.y) * 0.5
            }
        }
    }

    var sampleCount: Int { frames.count * 1_600 }
}

enum SecondCup {
    enum Mode: String { case cuts, master }
    static let cuts = [360, 660, 900, 1200, 1500]
    static let frames = 0..<1_920
    static let master = "Master.job.json"

    static func create(in workspace: URL, examples: URL) throws -> URL {
        let files = FileManager.default
        for path in ["Models/Courier.gltf", "Audio/watch-bell.wav", "Audio/ignition.wav", "Audio/boards-a.wav"] {
            let target = workspace.appendingPathComponent("Examples/" + path)
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: examples.appendingPathComponent(path), to: target)
        }
        let agent = try AgentSession(workspace: workspace)
        let recipe = try String(contentsOf: examples.appendingPathComponent("SecondCup/Create.jsonl"), encoding: .utf8)
        for (index, line) in recipe.components(separatedBy: .newlines).enumerated() {
            guard !line.isEmpty, line.first != "#" else { continue }
            try Task.checkCancellation()
            let reply = try agent.execute(Data(line.utf8))
            guard reply.ok else {
                throw DeliveryFailure("Create.jsonl line \(index + 1) failed: \(String(decoding: reply.response, as: UTF8.self))")
            }
        }
        let project = workspace.appendingPathComponent(".meridian/SecondCup", isDirectory: true)
        try files.copyItem(at: examples.appendingPathComponent("SecondCup/" + master),
                           to: project.appendingPathComponent(master))
        return project
    }

    static func jobs(_ job: RenderJob, mode: Mode) throws -> RenderJob {
        let plans = try job.plans()
        guard plans.count == 1, let plan = plans.first,
              plan.output == "Renders/SecondCup.mov", !plan.overwrite,
              plan.item.scene == "Scenes/main.scene.json", plan.item.edit == "Second Cup",
              plan.renderer == .metal, plan.codec == .prores422HQ, plan.transform == .filmicRec709,
              plan.settings.width == 3840, plan.settings.height == 2160, plan.fps == 30,
              plan.hud, plan.audio, plan.shutter == 0, !plan.animatic, plan.item.frameRange == nil else {
            throw DeliveryFailure("Expected one safe, untrimmed Second Cup UHD/30 Metal ProRes HQ master with audio and HUD. Check Master.job.json.")
        }
        if mode == .master { return job }
        // Keep both neighbours of every cut, plus the entire first reply with
        // uncaptioned frames on both sides. frameRange is inclusive and one-based.
        return RenderJob(items: cuts.map { cut in
            var item = plan.item
            item.name = "Cut at frame \(cut + 1)"
            item.output = "Renders/Cut-\(cut + 1).mov"
            item.width = 960
            item.height = 540
            item.frameRange = [cut - 3 + plan.firstFrame, cut + (cut == 360 ? 78 : 3) + plan.firstFrame - 1]
            return item
        })
    }

    /// Resolve the guide from the saved project, independently of the CLI report.
    /// These six spans are straight, unrepeated takes on a 60 Hz source clock.
    static func contract(for plan: RenderJobPlan, game: Game) throws -> MovieContract {
        let edit = try RenderEdit.player(plan, game: game)
        let spans = edit.timeline.spans
        guard edit.duration == 3_840, plan.frames(ticks: edit.duration) == frames.count,
              spans.map({ $0.record.lowerBound }) == ([0] + cuts).map({ $0 * 2 }),
              spans.compactMap(\.clip.shot) == ["Counter", "Visor", "Grip", "Surface", "Smile", "Two seats"],
              spans.allSatisfy({ $0.source.lowerBound == 0 && !$0.isRetimed }) else {
            throw DeliveryFailure("The saved edit no longer matches the six shots and 64 s cut schedule in the Second Cup shot list.")
        }
        let range = try plan.editFrameRange(totalFrames: frames.count)
        var captions = [MovieContract.Caption](), sounds = [MovieContract.Sound]()
        for span in spans {
            for cue in game.cutscenes[span.clip.sequence]?.cues ?? [] {
                let tick = span.record.lowerBound + cue.tick
                // The shutter samples at even ticks. Cue ends are exclusive.
                let visible = ((tick + 1) / 2)..<((tick + cue.duration + 1) / 2)
                if let text = cue.caption {
                    captions.append(.init(text: text, frames: visible))
                }
                if let name = cue.sound {
                    guard let clip = game.sound(name) else { throw DeliveryFailure("Missing audio asset \(name) at tick \(tick)") }
                    sounds.append(.init(name: name, tick: tick, duration: cue.duration, clip: clip))
                }
            }
        }
        guard captions.count == 10, sounds.map(\.tick) == [
            90, 455, 732, 970, 1398, 1442, 1705, 1862, 2150, 2430, 2770, 3100, 3436
        ] else { throw DeliveryFailure("Expected ten caption windows and thirteen timed sound cues. Check Create.jsonl.") }
        return MovieContract(width: plan.settings.width, height: plan.settings.height, frames: range,
                             cuts: cuts.filter(range.contains), captions: captions,
                             sounds: sounds.filter { range.contains($0.tick / 2) })
    }
}
