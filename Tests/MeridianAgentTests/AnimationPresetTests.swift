import XCTest
import Meridian
@testable import MeridianAgent

/// The presets in Examples/Animation run from the repository root. Every
/// command but the renders must succeed, so a preset cannot rot unnoticed.
final class AnimationPresetTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    func testEveryPresetRunsAndWritesKeys() throws {
        let folder = Self.root.appendingPathComponent("Examples/Animation")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".jsonl") }.sorted()
        XCTAssertGreaterThanOrEqual(names.count, 8)
        for name in names {
            let session = try AgentSession(workspace: Self.root)
            let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            var renders = 0
            for (n, line) in text.split(separator: "\n").enumerated() where !line.isEmpty {
                if line.contains(#""op":"render""#) { renders += 1; continue }
                let reply = try session.execute(Data(line.utf8))
                XCTAssertTrue(reply.ok, "\(name):\(n + 1) " + String(decoding: reply.response.prefix(400), as: UTF8.self))
            }
            XCTAssertGreaterThanOrEqual(renders, 3, "\(name) renders a few frames")
            let tracks = session.game.cutscenes.values.reduce(0) { $0 + ($1.tracks?.count ?? 0) }
            XCTAssertTrue(tracks > 0 || !session.game.poseClips.isEmpty, "\(name) generates something")
        }
    }
}
