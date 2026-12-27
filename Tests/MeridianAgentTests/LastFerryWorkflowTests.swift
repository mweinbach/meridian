import Foundation
import Meridian
import XCTest
@testable import MeridianAgent

/// The authoring inputs are text and eight existing foley clips. The film, saved game and
/// render plans must still work after delivery, with no repository-relative asset paths.
final class LastFerryWorkflowTests: XCTestCase {
    private let files = FileManager.default
    private let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
    private var source: URL { examples.appendingPathComponent("LastFerry") }
    private let title = "Last Ferry"
    private let sequences = ["Arrival", "Stubs", "Soundings", "Offer", "Crossing", "Listen",
                             "Code", "Socket", "Generator", "Return"]
    private let shots = ["Through the squall", "The keeper", "Red hood", "Under the lintel", "One handle",
                         "Between knocks", "Window seat", "Brass and porcelain", "Haul together", "Last ferry"]
    private let starts = [0, 840, 1_560, 2_280, 3_000, 3_840, 4_560, 5_400, 6_240, 7_200, 8_400]

    @discardableResult private func send(_ line: String, to session: AgentSession, context: String = "") throws -> JSON {
        let reply = try session.execute(Data(line.utf8))
        let message = context + " " + String(decoding: reply.response.prefix(700), as: UTF8.self)
        guard reply.ok else {
            throw NSError(domain: "Last Ferry", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        let body = try JSONDecoder().decode(JSON.self, from: reply.response)
        return try XCTUnwrap(try body.at("/result"), message)
    }

    private func author(in workspace: URL) throws -> URL {
        for input in ["Audio/boards-a.wav", "Audio/boards-b.wav", "Audio/watch-bell.wav", "Audio/hoist.wav",
                      "Audio/ignition.wav", "Audio/dynamo.wav", "Breakwater/Sound/PileWash.wav", "Breakwater/Sound/Relay.wav"] {
            let copy = workspace.appendingPathComponent("Examples/" + input)
            try files.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: examples.appendingPathComponent(input), to: copy)
        }
        let session = try AgentSession(workspace: workspace)
        let script = try String(contentsOf: source.appendingPathComponent("Create.jsonl"), encoding: .utf8)
        for (number, line) in script.components(separatedBy: .newlines).enumerated() {
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            try send(line, to: session, context: "Create.jsonl line \(number + 1)")
        }
        XCTAssertNil(session.game.mission)
        XCTAssertNil(try GameProject.linkedPath(in: workspace))
        let delivery = workspace.appendingPathComponent("Delivery")
        try files.moveItem(at: workspace.appendingPathComponent(".meridian/LastFerry"), to: delivery)
        try files.removeItem(at: workspace.appendingPathComponent("Examples"))
        let project = try GameProject(opening: delivery)
        for item in ["Walkthrough.json", "Verify.jsonl"] {
            try files.copyItem(at: source.appendingPathComponent(item), to: project.resolve("@scripts/" + item))
        }
        return delivery
    }

    private func checkEdit(_ game: Game, gameplay: Game) throws {
        let cut = try EditPlayer(game, edit: title)
        XCTAssertEqual(cut.duration, 140 * 60)
        XCTAssertEqual(cut.edit.fps, 30)
        XCTAssertEqual(cut.timeline.spans.map(\.clip.sequence), sequences)
        XCTAssertEqual(cut.timeline.spans.compactMap(\.clip.shot), shots)
        for (index, span) in cut.timeline.spans.enumerated() {
            XCTAssertEqual(span.record, starts[index]..<starts[index + 1], span.clip.label)
            XCTAssertEqual(span.source, 0..<span.record.count)
        }
        let rows = try String(contentsOf: source.appendingPathComponent("Dialogue.tsv"), encoding: .utf8)
            .split(separator: "\n").dropFirst().map { $0.components(separatedBy: "\t") }
        let ending = try XCTUnwrap(gameplay.cutscenes["Alongside"])
        let captions = (Array(game.cutscenes.values) + [ending]).flatMap { $0.cues ?? [] }.compactMap(\.caption)
        XCTAssertEqual(Set(captions), Set(rows.compactMap(\.last)))
        XCTAssertEqual(rows.count, 22)
        XCTAssertEqual(Set(rows.compactMap(\.first)).count, rows.count)
        // Use the record clock without simulating the whole movie. Every slot must also
        // survive as an editable, source-local cue, including the game-only line.
        for row in rows {
            guard row.count == 6, let start = Int(row[2]), let length = Int(row[4]) else {
                return XCTFail("Invalid cue sheet row \(row)")
            }
            let take = try XCTUnwrap((row[1] == "Alongside" ? gameplay : game).cutscenes[row[1]])
            let cue = try XCTUnwrap(take.cues?.first { $0.tick == start && $0.caption != nil }, row[0])
            XCTAssertEqual(cue.caption, row[5], row[0])
            XCTAssertEqual(cue.duration, length, row[0])
            XCTAssertNil(cue.sound, "A recorded take needs an explicit change to the source sheet and mix")
            if row[1] == "Alongside" {
                XCTAssertEqual(row[3], "-")
                continue
            }
            let record = try XCTUnwrap(Int(row[3]))
            let clip = try XCTUnwrap(cut.timeline.spans.first { $0.clip.sequence == row[1] })
            XCTAssertEqual(clip.record.lowerBound + start, record)
            XCTAssertTrue(record >= cut.tick && record + length < cut.duration)
            while cut.tick < record - 1 { cut.skip() }
            XCTAssertNil(cut.caption, row[0])
            cut.skip()
            XCTAssertEqual(cut.caption, row[5], row[0])
            for _ in 1..<length { cut.skip() }
            XCTAssertEqual(cut.caption, row[5], row[0])
            cut.skip()
            XCTAssertNil(cut.caption, row[0])
        }
        XCTAssertTrue(try XCTUnwrap(game.cutscenes["Listen"]).cues?.allSatisfy { $0.caption == nil } == true)
    }

    private func checkTransfer(_ game: Game) throws {
        func position(_ id: String) throws -> D3 { try XCTUnwrap(game.presentedEntity(id), id).position }
        func distance(_ id: String, _ grip: String) throws -> Double {
            let offset = try position(id) - position(grip)
            return (offset * offset).sum().squareRoot()
        }
        try game.playCutscene("Offer", at: 719)
        let offered = try position("Lantern")
        try game.playCutscene("Crossing")
        XCTAssertEqual(try position("Lantern"), offered)
        XCTAssertGreaterThan(try distance("Rue palm", "East grip"), 0.1)
        for tick in stride(from: 0, through: 828, by: 6) {
            try game.seekCutscene(to: tick)
            if tick <= 420 {
                XCTAssertLessThan(try distance("Ivo palm", "West grip"), 0.001, "lost the keeper at \(tick)")
            }
            if tick >= 240 {
                XCTAssertLessThan(try distance("Rue palm", "East grip"), 0.006, "lost the receiver at \(tick)")
            }
        }
        XCTAssertGreaterThan(try distance("Ivo palm", "West grip"), 0.32)
        let received = try position("Lantern")
        try game.seekCutscene(to: 220)
        XCTAssertGreaterThan(try XCTUnwrap(game.presentedEntity("Mains")?.light).intensity, 4)
        try game.seekCutscene(to: 270)
        XCTAssertEqual(try XCTUnwrap(game.presentedEntity("Mains")?.light).intensity, 0)
        XCTAssertEqual(try XCTUnwrap(game.presentedEntity("Mains")?.emissionStrength), 0)
        XCTAssertGreaterThan(try XCTUnwrap(game.presentedEntity("Wick")?.light).intensity, 1)
        try game.playCutscene("Listen", at: 220)
        XCTAssertEqual(try position("Lantern"), received)
        XCTAssertLessThan(try XCTUnwrap(game.currentEnvironment.weather).rain, 0.25)
        XCTAssertEqual(game.presentedEntity("Hum")?.audio?.gain, 0)
        try game.playCutscene("Socket", at: 647)
        XCTAssertEqual(try position("Sump").y - 0.42, try position("Socket").y + 0.038, accuracy: 0.001)
        XCTAssertEqual(try position("Sump").x, try position("Socket").x, accuracy: 0.001)
        try game.playCutscene("Generator", at: 428)
        XCTAssertEqual(game.presentedEntity("Guide circuit")?.hidden, true)
        let hand = try position("Drive palm"), bar = try position("Tiller")
        XCTAssertEqual(hand.x, bar.x, accuracy: 0.001)
        XCTAssertEqual(hand.y, bar.y, accuracy: 0.001)
        try game.seekCutscene(to: 560)
        XCTAssertEqual(game.presentedEntity("Guide circuit")?.hidden, false)
        XCTAssertGreaterThan(try XCTUnwrap(game.presentedEntity("Ring back")?.light).intensity, 3)
        try game.playCutscene("Return", at: 0)
        let offshore = try position("Reply").z
        try game.seekCutscene(to: 1_198)
        XCTAssertGreaterThan(try position("Reply").z - offshore, 6)
        game.stopCutscene()
        XCTAssertEqual(game.entities["Guide circuit"]?.hidden, true)
        XCTAssertEqual(game.entities["Mains"]?.light?.intensity, 4.6)
    }

    private func checkMix(_ game: Game) throws {
        // Subtract an otherwise identical edit so rain, wash and the lamp click cannot pass for the relay.
        let other = try game.fork()
        var crossing = try XCTUnwrap(other.cutscenes["Crossing"])
        let index = try XCTUnwrap(crossing.cues?.firstIndex { $0.tick == 270 && $0.sound == "Knock" })
        crossing.cues?[index].gain = 0
        try other.setCutscene(crossing, named: "Crossing")
        let film = try EditPlayer(game, edit: title), control = try EditPlayer(other, edit: title)
        for _ in 0..<3_264 { film.skip(); control.skip() }
        var peak: Float = 0
        for tick in 264..<294 {
            let mix = try film.sound(), reference = try control.sound()
            XCTAssertEqual(mix.count, 1_600)
            if tick < 270 {
                XCTAssertEqual(mix, reference)
            } else {
                for (left, right) in zip(mix, reference) { peak = max(peak, abs(left - right)) }
            }
            try film.step()
            try control.step()
        }
        XCTAssertGreaterThan(peak, 0.0001)
    }

    private func checkJobs(_ game: Game, at project: URL, session: AgentSession) throws {
        func job(_ name: String) throws -> RenderJob {
            try RenderJob.decode(Data(contentsOf: source.appendingPathComponent(name + ".job.json")))
        }
        let movie = try XCTUnwrap(try job("Master").plans().first)
        XCTAssertEqual(movie.item.edit, title)
        XCTAssertEqual(movie.item.scene, "Scenes/main.scene.json")
        XCTAssertEqual(movie.codec, .prores422HQ)
        XCTAssertEqual(movie.transform, .filmicRec709)
        XCTAssertEqual(movie.frames(ticks: 8_400), 4_200)
        XCTAssertEqual([movie.settings.width, movie.settings.height, movie.fps], [3840, 2160, 30])
        XCTAssertTrue(movie.audio && movie.hud)
        XCTAssertNil(movie.item.frameRange)
        var preview = try job("Preview")
        let plans = try preview.plans()
        // The head is a transform pivot. Its hat supplies visible geometry in the wide shot.
        let focus = ["Ivo hat", "Ivo eye L", "Rue eye L", "Wick", "West grip", "Wick",
                     "Rue eye L", "Wick", "Port", "Reply"]
        guard plans.count == shots.count, plans.allSatisfy({ plan in
            plan.format == .png && plan.renderer == .software && plan.item.edit == title &&
                plan.settings.width == 256 && plan.settings.height == 144 && plan.fps == 30 &&
                plan.item.frameRange?.count == 2 && plan.item.frameRange?.first == plan.item.frameRange?.last
        }) else {
            return XCTFail("Expected exactly one small software PNG per shot")
        }
        for (i, plan) in plans.enumerated() {
            let first = try XCTUnwrap(plan.item.frameRange?.first)
            let tick = 2 * (first - 1)
            XCTAssertTrue((starts[i]..<starts[i + 1]).contains(tick), shots[i])
            try game.playCutscene(sequences[i], at: tick - starts[i])
            XCTAssertTrue(game.visibleEntities().contains { $0.id == focus[i] }, shots[i])
        }
        game.stopCutscene()
        // Three small software frames on the delivery copy. Never launch a movie encoder.
        preview.items = [preview.items[3], preview.items[4], preview.items[8]]
        let path = project.appendingPathComponent("Preview.job.json")
        try JSONEncoder().encode(preview).write(to: path)
        let result = try send(#"{"op":"renderJob","path":"Preview.job.json"}"#, to: session)
        XCTAssertEqual(try result.at("/written"), .integer(3))
        var pictures = Set<Data>()
        for plan in try preview.plans() {
            let frame = try XCTUnwrap(plan.item.frameRange?.first)
            let file = project.appendingPathComponent(plan.path(frame: frame - 1))
            let bytes = try Data(contentsOf: file)
            XCTAssertTrue(bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
            pictures.insert(bytes)
        }
        XCTAssertEqual(pictures.count, 3)
        XCTAssertFalse(files.fileExists(atPath: project.appendingPathComponent(movie.output).path))
    }

    func testLastFerryProjectFromLandingToLastFrame() throws {
        let workspace = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: workspace) }
        let delivery = try author(in: workspace)
        let session = try AgentSession(workspace: workspace, project: "Delivery")
        let game = session.game
        XCTAssertGreaterThan(try XCTUnwrap(game.environment.weather).rain, 0.7)
        XCTAssertNotNil(game.environment.ocean)
        XCTAssertNil(game.mission)
        XCTAssertGreaterThan(try XCTUnwrap(game.sound("Wash")).frames.count, 48_000)
        let gameplay = Game(terrain: false)
        _ = try gameplay.openScene(at: delivery.appendingPathComponent("Scenes/NightShift.scene.json"))
        try checkEdit(game, gameplay: gameplay)
        try checkTransfer(game)
        try checkMix(game)
        try checkJobs(game, at: delivery, session: session)
        try send(#"{"op":"runScript","path":"@scripts/Verify.jsonl"}"#, to: session)
        // The verify recipe restored mission-owned visibility. A second traversal
        // starts from that live state, with the world clock still running.
        let replay = try JSONDecoder().decode(GameReplay.self, from: Data(contentsOf: source.appendingPathComponent("Walkthrough.json")))
        try session.game.playReplay(replay)
        session.game.step(ticks: replay.duration)
        XCTAssertTrue(session.game.missionStatus?.finished == true)
        XCTAssertNil(session.game.playback)
        XCTAssertNil(session.game.replay)
        XCTAssertEqual(session.game.entities["Guide circuit"]?.hidden, false)
        XCTAssertNotEqual(try XCTUnwrap(session.game.presentedEntity("Ring back")).hidden, true)
        XCTAssertEqual(try XCTUnwrap(session.game.presentedEntity("Ferry")).position.z, -9.86, accuracy: 0.001)
        XCTAssertTrue(session.game.respawn())
        XCTAssertEqual(try XCTUnwrap(session.game.player).feet.z, 1.15, accuracy: 0.01)
        XCTAssertTrue(session.game.restartMission())
        XCTAssertFalse(session.game.interact())
    }
}
