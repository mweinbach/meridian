import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class EditV2AgentTests: XCTestCase {
    private var root: URL!
    private var session: AgentSession!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-edit-v2-agent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ line: String, ok: Bool = true, file: StaticString = #filePath, number: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(line.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(1000), as: UTF8.self), file: file, line: number)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(body.at(ok ? "/result" : "/error"), file: file, line: number)
    }

    func testEditSampleAndRenderJobWithSpeedGradeOverlayAndAudio() throws {
        try send(#"{"op":"createProject","path":"Studio"}"#)
        try send(#"{"op":"reset","terrain":false,"seed":3}"#)
        try send(#"{"op":"put","name":"box","mesh":"cube","position":[0,0.5,-4],"color":[0.6,0.6,0.6]}"#)
        try send(#"{"op":"cutscene","name":"s","timeline":{"duration":120,"cameras":[{"tick":0,"position":[0,1,3]}],"shots":[{"name":"a","start":0,"end":40},{"name":"b","start":40,"end":80}]}}"#)

        let clip = try AudioClip(sampleRate: 48_000, frames: [V2](repeating: V2(0.3, 0.3), count: 48_000))
        session.game.register(sound: clip, as: "music")
        let tex = try Texture2D(width: 8, height: 8, pixels: [V4](repeating: V4(1, 0.8, 0.2, 1), count: 64))
        session.game.register(texture: tex, as: "logo")

        // Atomic refusals on bad fields leave no edit behind.
        try send(#"{"op":"edit","name":"v2","edit":{"clips":[{"sequence":"s","shot":"a","speed":99}]}}"#, ok: false)
        try send(#"{"op":"edit","name":"v2","edit":{"clips":[{"sequence":"s","shot":"a","grade":{"layers":[{"kind":"bogus"}]}}]}}"#, ok: false)
        try send(#"{"op":"edit","name":"v2","edit":{"clips":[{"sequence":"s","shot":"a"}],"overlays":[{"kind":"text","start":0,"duration":10,"text":"Hi","extra":1}]}}"#, ok: false)
        try send(#"{"op":"edit","name":"v2","edit":{"clips":[{"sequence":"s","shot":"a"}],"audioTracks":[{"audio":"missing","start":0}]}}"#, ok: false)
        try send(#"{"op":"edit","name":"v2","edit":{"clips":[{"sequence":"s","shot":"a"}],"overlays":[{"kind":"image","start":0,"duration":10,"texture":"missing"}]}}"#, ok: false)
        XCTAssertNil(session.game.edits["v2"])

        let cmd = #"""
        {"op":"edit","name":"v2","edit":{
          "fps":30,
          "grade":{"transform":"agx","exposure":0.1,"layers":[]},
          "clips":[
            {"sequence":"s","shot":"a","speed":0.5,"grade":{"layers":[{"kind":"cdl","slope":[0.5,0.9,1.5]}]}},
            {"sequence":"s","shot":"b","dissolve":8,"grade":{"layers":[{"kind":"cdl","slope":[1.5,0.9,0.5]}]}}
          ],
          "overlays":[
            {"name":"Title","kind":"text","start":10,"duration":40,"fadeIn":10,"fadeOut":10,"text":"Act I","fontSize":64,"position":[0.5,0.85],"anchor":"center","background":[0,0,0],"backgroundOpacity":0.5,"padding":12},
            {"name":"Bug","kind":"image","start":0,"duration":100,"texture":"logo","position":[0.9,0.1],"anchor":"topRight","scale":0.15}
          ],
          "audioTracks":[
            {"name":"Bed","audio":"music","start":5,"duration":60,"fadeIn":10,"fadeOut":10,"gain":0.8,"loop":true,"gainCurve":{"keys":[{"tick":0,"value":1,"interpolation":"linear"},{"tick":30,"value":0.3,"interpolation":"linear"}]}}
          ]
        }}
        """#
        try send(cmd)

        let sample = try send(#"{"op":"sampleEdit","name":"v2","tick":21}"#)
        XCTAssertEqual(try sample.at("/duration"), .integer(120)) // 40/0.5 + 40
        XCTAssertEqual(try XCTUnwrap(sample.at("/clips/0/speed")?.number), 0.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(sample.at("/pictures/0/sourceTick")?.number), 10.5, accuracy: 1e-9)
        guard case .array(let overlays) = try sample.at("/overlays") else { return XCTFail("Missing overlays") }
        XCTAssertEqual(overlays.map { try? $0.at("/name") }, [.string("Title"), .string("Bug")])
        guard case .array(let audio) = try sample.at("/audioTracks") else { return XCTFail("Missing audioTracks") }
        XCTAssertEqual(audio.count, 1)
        XCTAssertEqual(try audio[0].at("/audio"), .string("music"))

        let job = try send(#"{"op":"renderJob","job":{"items":[{"edit":"v2","output":"Renders/v2.####.png","renderer":"software","width":64,"height":36,"fps":30,"subTick":"blend"}]}}"#)
        XCTAssertEqual(try job.at("/items/0/frames"), .integer(60))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Studio/Renders/v2.0010.png").path))
    }

    func testShotsDocJsonlRunsAsDocumented() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repo.appendingPathComponent("Docs/Shots.md"), encoding: .utf8)
        var inBlock = false, executed = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock, !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            try send(String(line))
            executed += 1
        }
        XCTAssertGreaterThanOrEqual(executed, 5)
    }
}
