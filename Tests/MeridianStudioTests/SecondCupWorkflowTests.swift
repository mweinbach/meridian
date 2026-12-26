#if os(macOS)
import Foundation
import XCTest
@testable import Meridian
@testable import MeridianAgent
@testable import MeridianStudio

/// One portable document travels from the authoring agent to Studio and back.
/// No window, audio device, Metal renderer or movie encoder is opened.
final class SecondCupWorkflowTests: XCTestCase {
    private let title = "Second Cup"
    private let shots = ["Counter", "Visor", "Grip", "Surface", "Smile", "Two seats"]
    private let sources = [
        "Courier": "Models/Courier.gltf", "Bell": "Audio/watch-bell.wav",
        "Relay": "Audio/ignition.wav", "Latch": "Audio/boards-a.wav"
    ]

    @discardableResult
    private func send(_ command: String, to session: AgentSession, context: String = "") throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        let body = try JSONDecoder().decode(JSON.self, from: reply.response)
        return try XCTUnwrap(body.at("/result"), "\(context) \(String(decoding: reply.response, as: UTF8.self))")
    }

    private func create(in workspace: URL, examples: URL) throws -> URL {
        let files = FileManager.default
        for path in sources.values {
            let staged = workspace.appendingPathComponent("Examples/" + path)
            try files.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: examples.appendingPathComponent(path), to: staged)
        }
        let agent = try AgentSession(workspace: workspace)
        let recipe = try String(contentsOf: examples.appendingPathComponent("SecondCup/Create.jsonl"), encoding: .utf8)
        for (index, line) in recipe.components(separatedBy: .newlines).enumerated() {
            guard !line.isEmpty, line.first != "#" else { continue }
            try send(String(line), to: agent, context: "Create.jsonl:\(index + 1)")
        }
        let project = workspace.appendingPathComponent(".meridian/SecondCup", isDirectory: true)
        try files.copyItem(at: examples.appendingPathComponent("SecondCup/Samples.job.json"),
                           to: project.appendingPathComponent("Samples.job.json"))
        return project
    }

    private func checkPerformance(_ game: Game) throws {
        let pose = try game.posed(sequence: "Request", at: 30)
        XCTAssertEqual(try XCTUnwrap(pose.presentedEntity("Mouth")?.shapeKeys?["Smile"]), 1, accuracy: 0.001)
        XCTAssertEqual(game.entities["Mouth"]?.shapeKeys?["Smile"], 0)
        let crest = try XCTUnwrap(pose.groomMotion["Crest"]?.particles)
        XCTAssertTrue(crest.contains { $0.point != $0.prior })
        let coat = try XCTUnwrap(pose.garments.motion["Pip"]?.particles)
        XCTAssertTrue(coat.contains { $0.offset != .zero })
        let tea = try XCTUnwrap(pose.liquidReport("Tea"))
        XCTAssertGreaterThan(tea.particles, 0)
        XCTAssertGreaterThan(tea.peakSpeed, 0)
        XCTAssertGreaterThan(try pose.smokeReport("Steam").totalDensity, 0)

        let pull = try game.posed(sequence: "Pull", at: 0)
        for (tick, height) in [(30, 1.24), (80, 1.04)] {
            pull.step(ticks: tick - pull.tick)
            let handle = try XCTUnwrap(pull.presentedEntity("Handle")).position
            let wrist = try XCTUnwrap(pull.jointPosition("mixamorig:RightHand", on: "Pip"))
            XCTAssertEqual(handle.y, height, accuracy: 0.001)
            let delta = wrist - handle
            XCTAssertLessThan((delta * delta).sum(), 0.01 * 0.01, "The wrist should stay within 1 cm of the grip")
        }
    }

    /// Compare the edit mix with the identical scene minus only the relay cue.
    /// Ambient and simulation audio alone must never satisfy this assertion.
    private func checkDialogue(_ game: Game) throws {
        let control = try game.fork()
        var request = try XCTUnwrap(control.cutscenes["Request"])
        request.cues?[0].sound = nil
        try control.setCutscene(request, named: "Request")
        let cut = try EditPlayer(game, edit: title)
        let silent = try EditPlayer(control, edit: title)
        for _ in 0..<720 { cut.skip(); silent.skip() }
        XCTAssertNil(cut.caption)
        var peak: Float = 0
        for tick in 0..<45 {
            let samples = try cut.sound(), reference = try silent.sound()
            XCTAssertEqual(samples.count, 1_600)
            if tick < 12 {
                XCTAssertEqual(samples, reference)
            } else {
                XCTAssertTrue(cut.caption?.contains("You again?") == true)
                for (a, b) in zip(samples, reference) { peak = max(peak, abs(a - b)) }
            }
            try cut.step()
            try silent.step()
        }
        XCTAssertGreaterThan(peak, 0.001)
    }

    private func checkMaster(_ url: URL, in game: Game) throws {
        // Only resolve the delivery settings and edit. Never submit this job.
        let plans = try RenderJob.decode(Data(contentsOf: url)).plans()
        XCTAssertEqual(plans.count, 1)
        let plan = try XCTUnwrap(plans.first)
        let cut = try RenderEdit.player(plan, game: game)
        XCTAssertEqual(plan.item.scene, "Scenes/main.scene.json")
        XCTAssertEqual(plan.item.edit, title)
        XCTAssertEqual(plan.format, .movie)
        XCTAssertEqual(plan.codec, .prores422HQ)
        XCTAssertEqual(plan.transform, .filmicRec709)
        XCTAssertEqual([plan.settings.width, plan.settings.height, plan.fps], [3840, 2160, 30])
        XCTAssertTrue(plan.audio && plan.hud)
        XCTAssertNil(plan.item.frameRange)
        XCTAssertEqual(cut.duration, 64 * 60)
        XCTAssertEqual(plan.frames(ticks: cut.duration), 1_920)
        XCTAssertEqual(cut.timeline.spans.compactMap(\.clip.shot), shots)
        XCTAssertEqual(cut.timeline.layers(at: 719).first?.tick, 719)
        XCTAssertEqual(cut.timeline.layers(at: 720).first?.tick, 0)
    }

    @MainActor func testSecondCupFromAgentThroughStudioAndBack() throws {
        let files = FileManager.default
        let workspace = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: workspace) }
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples")
        let original = try create(in: workspace, examples: examples)
        let initial = try GameProject(opening: original)
        let game = Game(terrain: false)
        try game.openScene(at: initial.sceneURL)
        XCTAssertEqual(game.meridianAssets.mapValues(\.path), sources)
        try checkPerformance(game)
        try checkDialogue(game)

        // A different directory and no authoring inputs. Both readers must resolve project-local files.
        let root = workspace.appendingPathComponent("Delivery", isDirectory: true)
        try files.moveItem(at: original, to: root)
        try files.removeItem(at: workspace.appendingPathComponent("Examples"))
        let project = try GameProject(opening: root)
        for path in sources.values {
            XCTAssertEqual(try Data(contentsOf: project.resolve(path)), try Data(contentsOf: examples.appendingPathComponent(path)))
        }
        let editor = try Editor(url: project.manifestURL, audioEnabled: false)
        XCTAssertEqual(editor.document?.path, project.sceneURL.path)
        XCTAssertEqual(editor.game.meridianAssets, game.meridianAssets)
        XCTAssertEqual(editor.game.edits, game.edits)
        try checkMaster(examples.appendingPathComponent("SecondCup/Master.job.json"), in: editor.game)

        let plans = try RenderJob.decode(Data(contentsOf: root.appendingPathComponent("Samples.job.json"))).plans()
        let frames = [13, 376, 706, 925, 1225, 1513]
        guard plans.map({ $0.item.frameRange ?? [] }) == frames.map({ [$0, $0] }),
              plans.allSatisfy({ $0.renderer == .software && $0.format == .png && $0.item.edit == title &&
                  $0.settings.width == 128 && $0.settings.height == 72 && $0.fps == 30 }) else {
            return XCTFail("Expected six bounded 128x72 software edit samples")
        }
        let reopened = try AgentSession(workspace: workspace, project: "Delivery")
        let report = try send(#"{"op":"renderJob","path":"Samples.job.json"}"#, to: reopened)
        XCTAssertEqual(try report.at("/written"), .integer(6))
        let outputs = try zip(plans, frames).map { plan, frame in try project.resolve(plan.path(frame: frame - 1)) }
        let pictures = try outputs.map { try Data(contentsOf: $0) }
        XCTAssertEqual(Set(pictures).count, frames.count)

        editor.openEditNamed(title)
        let preview = try XCTUnwrap(editor.editPreview())
        let subjects = ["Pip", "Visor", "Handle", "Guest", "Mouth", "Guest"]
        for (clip, plan) in plans.enumerated() {
            let tick = (frames[clip] - 1) * 2
            editor.setEditTick(tick)
            try preview.seek(to: tick)
            XCTAssertEqual(preview.player.layers.map(\.clip), [clip])
            let staged = try preview.player.game(clip: clip)
            XCTAssertTrue(staged.visibleEntities().contains { $0.id == subjects[clip] },
                          "\(subjects[clip]) fell outside the frame in \(shots[clip])")
            let actual = try preview.picture(FrameRenderer.portable(plan), settings: plan.settings)
            XCTAssertEqual(actual.pixels.count, 128 * 72)
            XCTAssertTrue(actual.pixels.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
            let rgb = plan.transform.rgb8(actual, settings: plan.settings)
            XCTAssertGreaterThan(Set(rgb).count, 16, "Blank frame in \(shots[clip])")
            XCTAssertEqual(plan.transform.png(actual, settings: plan.settings, compress: true), pictures[clip],
                           "Studio and the agent disagree at record tick \(tick) in \(shots[clip])")
        }

        // Swap the first two clips in Studio. The last four shots must not change.
        editor.moveClip(1, to: 0)
        try editor.writeScene(to: project.sceneURL)
        let revised = try Editor(url: root, audioEnabled: false)
        XCTAssertEqual(revised.game.meridianAssets, game.meridianAssets)
        XCTAssertEqual(revised.game.edits[title]?.clips.first?.sequence, "Request")
        XCTAssertEqual(try EditPlayer(revised.game, edit: title).duration, 3_840)
        let revision = try AgentSession(workspace: workspace, project: "Delivery")
        let rerender = try send(#"{"op":"renderJob","path":"Samples.job.json"}"#, to: revision)
        XCTAssertEqual(try rerender.at("/written"), .integer(6), "A resumed job could leave stale frames")
        let changed = try outputs.map { try Data(contentsOf: $0) }
        XCTAssertNotEqual(changed[0], pictures[0])
        XCTAssertNotEqual(changed[1], pictures[1])
        XCTAssertEqual(changed.dropFirst(2), pictures.dropFirst(2))
        XCTAssertFalse(files.fileExists(atPath: root.appendingPathComponent("Renders/SecondCup.mov").path))
    }
}
#endif
