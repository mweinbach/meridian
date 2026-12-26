import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class ShotCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ line: String, ok: Bool = true, file: StaticString = #filePath, number: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(line.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(800), as: UTF8.self), file: file, line: number)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(body.at(ok ? "/result" : "/error"), file: file, line: number)
    }

    private func text(_ json: JSON, _ path: String) throws -> String {
        guard case .string(let value) = try json.at(path) else { XCTFail("No text at \(path) in \(json)"); return "" }
        return value
    }

    private func stage() throws {
        try send(#"{"op":"put","name":"hero","position":[0,1,-5],"velocity":[1,0,0]}"#)
        try send(#"{"op":"put","name":"prop","position":[3,1,-8]}"#)
        try send(#"{"op":"put","name":"cam A","position":[0,1.5,1],"camera":{"focalLength":35,"fStop":2.8,"focusTarget":"hero"}}"#)
        try send(#"{"op":"cutscene","name":"scene","timeline":{"duration":120,"cameras":[{"tick":0,"position":[0,2,6]}],"shots":[{"name":"wide","start":0,"end":60},{"name":"close","start":60,"end":120,"camera":"cam A","exposure":0.5}]}}"#)
    }

    func testCamerasShotsAndMovesAreAuthoredThroughCommands() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try stage()
        try send(#"{"op":"put","name":"cam B","camera":{"fovY":1,"focalLength":35}}"#, ok: false)
        try send(#"{"op":"put","name":"cam B","camera":{"fov":1}}"#, ok: false)
        try send(#"{"op":"cutscene","name":"bad","timeline":{"duration":10,"cameras":[{"tick":0,"position":[0,2,6]}],"shots":[{"name":"a","start":0,"end":5,"zoom":2}]}}"#, ok: false)

        var shots = try send(#"{"op":"shot","sequence":"scene","name":"wide","shot":{"name":"wide","start":0,"end":30,"hide":["prop"]}}"#)
        XCTAssertEqual(try shots.at("/0/end"), .integer(30))
        shots = try send(#"{"op":"shot","sequence":"scene","name":"insert","shot":{"name":"insert","start":30,"end":60,"camera":"prop"}}"#, ok: false)
        shots = try send(#"{"op":"shot","sequence":"scene","name":"insert","shot":{"name":"insert","start":30,"end":60}}"#)
        XCTAssertEqual(try shots.at("/1/name"), .string("insert"))
        try send(#"{"op":"shot","sequence":"scene","name":"insert","shot":null}"#)

        let move = try send(#"{"op":"cameraMove","sequence":"scene","kind":"dolly","from":60,"to":100,"distance":1.5}"#)
        XCTAssertEqual(try move.at("/camera"), .string("cam A"))
        XCTAssertEqual(try move.at("/paths"), .array([.string("position")]))
        try send(#"{"op":"cameraMove","sequence":"scene","kind":"shake","from":0,"to":59,"amplitude":1,"seed":5}"#)
        try send(#"{"op":"cameraMove","sequence":"scene","kind":"spin","from":0,"to":59}"#, ok: false)
        try send(#"{"op":"cameraMove","sequence":"scene","kind":"orbit","from":0,"to":59,"degrees":30}"#, ok: false)
        let sampled = try send(#"{"op":"sampleTrack","sequence":"scene","target":"camera","path":"yaw","tick":30}"#)
        XCTAssertNotEqual(try sampled.at("/values/0/0"), .real(0))

        let framed = try send(#"{"op":"frameShot","entities":["prop"],"fill":0.5,"camera":"cam A","sequence":"scene","tick":70,"apply":true}"#)
        let x = try XCTUnwrap(framed.at("/camera/position/0")?.number)
        XCTAssertEqual(try XCTUnwrap(session.game.entities["cam A"]).position.x, x, accuracy: 1e-9)
        try send(#"{"op":"frameShot","entities":["prop"],"sequence":"scene","tick":10,"apply":true}"#)
        XCTAssertTrue(session.game.cutscenes["scene"]!.cameras.contains { $0.tick == 10 })

        let report = try send(#"{"op":"shotReport","sequence":"scene","shot":"close","subjects":["hero","prop"]}"#)
        XCTAssertEqual(try report.at("/tick"), .integer(90))
        XCTAssertEqual(try report.at("/shot"), .string("close"))
        guard case .array(let visible) = try report.at("/visible") else { return XCTFail("No visibility") }
        XCTAssertTrue(visible.contains { (try? $0.at("/id")) == .string("prop") })
        XCTAssertEqual(try report.at("/focus/0/subject"), .string("hero"))
        try send(#"{"op":"shotReport","sequence":"scene","shot":"nope"}"#, ok: false)
    }

    func testAgentWritesEditPassesThroughRenderJob() throws {
        try send(#"{"op":"createProject","path":"Film"}"#)
        try stage()
        try send(#"{"op":"edit","name":"cut","edit":{"clips":[{"sequence":"scene","shot":"wide"},{"sequence":"scene","shot":"close","dissolve":12}]}}"#)
        let job = try send(#"{"op":"renderJob","job":{"items":[{"edit":"cut","output":"Renders/mix.####.exr","renderer":"software","width":32,"height":18,"fps":30,"frameRange":[32,32],"passes":["object","depth"]}]}}"#)
        XCTAssertEqual(try job.at("/items/0/written"), .integer(1))
        XCTAssertEqual(try job.at("/items/0/passes"), .array([.string("depth"), .string("object")]))
        let file = root.appendingPathComponent("Film/Renders/mix.0032.exr")
        let image = try ImageLayers(exr: Data(contentsOf: file))
        XCTAssertNotNil(image.channels["Z"])
        XCTAssertNotNil(image.channels["CryptoObject00.R"])
        try send(#"{"op":"renderJob","job":{"items":[{"edit":"cut","output":"Renders/held.####.exr","animatic":true,"passes":["depth"]}]}}"#, ok: false)
    }

    func testEditsSampleExportAndRenderInProcess() throws {
        try send(#"{"op":"createProject","path":"Film"}"#)
        try stage()
        try send(#"{"op":"edit","name":"cut","edit":{"fps":30,"handles":12,"clips":[{"sequence":"scene","shot":"wide","fadeIn":6},{"sequence":"scene","shot":"close","dissolve":12,"oops":1}]}}"#, ok: false)
        try send(#"{"op":"edit","name":"cut","edit":{"fps":30,"handles":12,"clips":[{"sequence":"scene","shot":"close"},{"sequence":"scene","shot":"wide","dissolve":12}]}}"#, ok: false)
        try send(#"{"op":"edit","name":"cut","edit":{"fps":30,"handles":12,"clips":[{"sequence":"scene","shot":"wide","fadeIn":6},{"sequence":"scene","shot":"close","dissolve":12}]}}"#)
        let sample = try send(#"{"op":"sampleEdit","name":"cut","tick":63}"#)
        XCTAssertEqual(try sample.at("/duration"), .integer(120))
        XCTAssertEqual(try sample.at("/clips/1/record"), .array([.integer(60), .integer(120)]))
        XCTAssertEqual(try sample.at("/pictures/0/tick"), .integer(63))
        XCTAssertEqual(try sample.at("/pictures/1/clip"), .integer(1))
        XCTAssertEqual(try send(#"{"op":"sampleEdit","sequence":"scene"}"#).at("/clips/1/shot"), .string("close"))
        try send(#"{"op":"sampleEdit","name":"cut","sequence":"scene"}"#, ok: false)

        let edl = try send(#"{"op":"exportEdit","name":"cut","path":"cut.edl","media":"Renders/{shot}.mov"}"#)
        XCTAssertEqual(try edl.at("/events"), .integer(2))
        let text = try String(contentsOf: root.appendingPathComponent("Film/cut.edl"), encoding: .utf8)
        XCTAssertTrue(text.contains("* SOURCE FILE: Renders/close.mov"))
        try send(#"{"op":"exportEdit","name":"cut","path":"cut.otio"}"#)
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("Film/cut.otio"))))
        try send(#"{"op":"exportEdit","name":"cut","path":"cut.edl","fps":24}"#, ok: false)

        let item = #""renderer":"software","width":32,"height":18,"fps":30"#
        let job = try send(#"{"op":"renderJob","job":{"items":[{"sequence":"scene","shot":"*","handles":6,"output":"Renders/{shot}/{shot}.####.png",\#(item)},{"edit":"cut","output":"Renders/cut.####.png",\#(item)},{"edit":"cut","animatic":true,"output":"Renders/animatic.####.png",\#(item)},{"sequence":"scene","contactSheet":true,"output":"Renders/sheet.png","renderer":"software","width":32,"height":18}]}}"#)
        XCTAssertEqual(try job.at("/items/0/shot"), .string("wide"))
        XCTAssertEqual(try job.at("/items/0/frames"), .integer(33))
        XCTAssertEqual(try job.at("/items/1/startTick"), .integer(54))
        XCTAssertEqual(try job.at("/items/2/frames"), .integer(60))
        XCTAssertEqual(try job.at("/items/3/renderedPoses"), .integer(2))
        XCTAssertEqual(try job.at("/items/4/width"), .integer(88))
        let renders = root.appendingPathComponent("Film/Renders")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: renders.appendingPathComponent("close").path).count, 33)
        XCTAssertTrue(FileManager.default.fileExists(atPath: renders.appendingPathComponent("sheet.png").path))
        try send(#"{"op":"renderJob","job":{"items":[{"sequence":"scene","shot":"*","output":"Renders/all.####.png",\#(item)}]}}"#, ok: false)
    }

    func testResentTimelinesKeepTracksAndRepliesWarn() throws {
        try send(#"{"op":"createProject","path":"Film"}"#)
        try send(#"{"op":"reset","terrain":false}"#)
        try stage()
        try send(#"{"op":"cameraMove","sequence":"scene","kind":"dolly","from":60,"to":100,"distance":1.5}"#)
        let tracks = try XCTUnwrap(session.game.cutscenes["scene"]?.tracks)
        let shots = #""cameras":[{"tick":0,"position":[0,2,6]}],"shots":[{"name":"wide","start":0,"end":60},{"name":"close","start":60,"end":120,"camera":"cam A"}]"#
        // A timeline without tracks keeps the keys other operations wrote.
        try send(#"{"op":"cutscene","name":"scene","timeline":{"duration":150,\#(shots)}}"#)
        XCTAssertEqual(session.game.cutscenes["scene"]?.tracks, tracks)
        let short = try send(#"{"op":"cutscene","name":"scene","timeline":{"duration":90,"cameras":[{"tick":0,"position":[0,2,6]}]}}"#, ok: false)
        XCTAssertTrue(try text(short, "/message").contains("The tracks were kept from the earlier timeline"))
        try send(#"{"op":"cutscene","name":"scene","timeline":{"duration":120,"tracks":[],\#(shots)}}"#)
        XCTAssertNil(session.game.cutscenes["scene"]?.tracks)

        let clips = #""clips":[{"sequence":"scene","shot":"wide"},{"sequence":"scene","shot":"close","dissolve":12}]"#
        let thin = try send(#"{"op":"edit","name":"cut","edit":{"fps":30,"handles":6,\#(clips)}}"#)
        XCTAssertTrue(try text(thin, "/warnings/0").contains("handles of at least 12"))
        XCTAssertNil(try send(#"{"op":"edit","name":"cut","edit":{"fps":30,"handles":12,\#(clips)}}"#).at("/warnings"))

        try send(#"{"op":"put","name":"Floor","mesh":"cube","position":[0,-0.25,0],"scale":[40,0.5,40],"solid":true}"#)
        let below = try send(#"{"op":"frameShot","entities":["prop"],"camera":"cam A","direction":[0,-1,0]}"#)
        XCTAssertTrue(try text(below, "/warnings/0").hasPrefix("Floor is between the camera and the subjects"))
        XCTAssertNil(try send(#"{"op":"frameShot","entities":["prop"],"camera":"cam A","direction":[0.4,0.05,1]}"#).at("/warnings"))

        let rate = try send(#"{"op":"renderJob","job":{"items":[{"sequence":"scene","output":"a.mov","fps":23.976}]}}"#, ok: false)
        XCTAssertTrue(try text(rate, "/message").hasPrefix("items[0].fps: expected 24, 25, 30 or 60, found 23.976."))
        let width = try send(#"{"op":"renderJob","job":{"items":[{"sequence":"scene","output":"a.mov","width":"wide"}]}}"#, ok: false)
        XCTAssertEqual(try width.at("/message"), .string("items[0].width: expected a whole number, found a string"))
    }

    func testSchemasDescribeShotsEditsAndCameraComponents() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let json = try JSONDecoder().decode(JSON.self, from: response)
        guard case .array(let tools) = try json.at("/result/tools") else { return XCTFail("Missing tools") }
        func fields(_ name: String) throws -> JSON {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }, name)
            return try XCTUnwrap(tool.at("/inputSchema/properties"))
        }
        XCTAssertEqual(try fields("put").at("/camera/properties/focalLength/maximum"), .integer(5000))
        XCTAssertEqual(try fields("cutscene").at("/timeline/properties/shots/items/required"),
                       .array(["name", "start", "end"].map(JSON.string)))
        XCTAssertEqual(try fields("shot").at("/shot/properties/hide/type"), .string("array"))
        XCTAssertEqual(try fields("edit").at("/edit/properties/clips/items/properties/dissolve/type"), .string("integer"))
        XCTAssertEqual(try fields("cameraMove").at("/kind/enum"), .array(CameraMove.Kind.allCases.map { .string($0.rawValue) }))
        let item = try XCTUnwrap(fields("renderJob").at("/job/properties/items/items/properties"))
        XCTAssertEqual(try item.at("/contactSheet/type"), .string("boolean"))
        XCTAssertEqual(try item.at("/handles/maximum"), .integer(216_000))
    }
}
