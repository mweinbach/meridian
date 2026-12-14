import XCTest
import Meridian
@testable import MeridianAgent

/// The presets in Examples/Animation run from any directory: each builds its
/// own rigs from commands, so an empty workspace is enough. Every command but
/// the renders must succeed, so a preset cannot rot unnoticed, and every
/// travel take keeps its feet planted.
final class AnimationPresetTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    func testEveryPresetRunsAndWritesKeys() throws {
        let folder = Self.root.appendingPathComponent("Examples/Animation")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".jsonl") }.sorted()
        XCTAssertGreaterThanOrEqual(names.count, 14)
        var travels = 0
        for name in names {
            let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: workspace) }
            let session = try AgentSession(workspace: workspace)
            let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            var renders = 0
            for (n, line) in text.split(separator: "\n").enumerated() where !line.isEmpty {
                if line.contains(#""op":"render""#) { renders += 1; continue }
                let reply = try session.execute(Data(line.utf8))
                XCTAssertTrue(reply.ok, "\(name):\(n + 1) " + String(decoding: reply.response.prefix(400), as: UTF8.self))
                guard line.contains(#""op":"generateTravel""#), reply.ok else { continue }
                travels += 1
                let made = try XCTUnwrap(JSONDecoder().decode(JSON.self, from: reply.response).at("/result"))
                guard case .array(let slides)? = try made.at("/footSlide") else { XCTFail("\(name) footSlide"); continue }
                for s in slides { XCTAssertLessThan(s.number ?? 1, 0.003, "\(name) slides a foot") }
                XCTAssertLessThan(try XCTUnwrap(made.at("/penetration")?.number), 0.001, "\(name) sinks a foot")
                XCTAssertEqual(try made.at("/kneeBackwards")?.number, 0, name)
            }
            XCTAssertGreaterThanOrEqual(renders, 3, "\(name) renders a few frames")
            let tracks = session.game.cutscenes.values.reduce(0) { $0 + ($1.tracks?.count ?? 0) }
            XCTAssertTrue(tracks > 0 || !session.game.poseClips.isEmpty, "\(name) generates something")
        }
        XCTAssertGreaterThanOrEqual(travels, 6, "Six presets travel")
    }
}
