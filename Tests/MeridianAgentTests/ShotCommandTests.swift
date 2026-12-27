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

    func testOrthographicCameraCommands() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        let plan = try send(#"{"op":"camera","position":[0,0,4],"orthographicHeight":6}"#)
        XCTAssertEqual(try plan.at("/orthographicHeight")?.number, 6)
        try send(#"{"op":"camera","orthographicHeight":0}"#, ok: false)
        try send(#"{"op":"put","name":"Plan","position":[0,0,0],"camera":{"orthographicHeight":4,"near":0.1,"far":80}}"#)
        XCTAssertEqual(session.game.cameraView("Plan")?.orthographicHeight, 4)
        try send(#"{"op":"put","name":"Bad","camera":{"orthographicHeight":8,"fovY":1}}"#, ok: false)
        try send(#"{"op":"camera","orthographicHeight":null}"#)
        XCTAssertFalse(session.game.camera.isOrthographic)
        XCTAssertEqual(session.game.cameraView("Plan")?.orthographicHeight, 4)
    }

    private func stage() throws {
        try send(#"{"op":"put","name":"hero","position":[0,1,-5],"velocity":[1,0,0]}"#)
        try send(#"{"op":"put","name":"prop","position":[3,1,-8]}"#)
        try send(#"{"op":"put","name":"cam A","position":[0,1.5,1],"camera":{"focalLength":35,"fStop":2.8,"focusTarget":"hero"}}"#)
        try send(#"{"op":"cutscene","name":"scene","timeline":{"duration":120,"cameras":[{"tick":0,"position":[0,2,6]}],"shots":[{"name":"wide","start":0,"end":60},{"name":"close","start":60,"end":120,"camera":"cam A","exposure":0.5}]}}"#)
    }

    func testPlateDiagnosticsKeysAndRigCommands() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try stage()
        let points = #""width":800,"height":600,"world":[[-1,-1,-4],[1,-1,-4],[-1,1,-4],[1,1,-4],[-1,-1,-8],[1,-1,-8],[-1,1,-8],[1,1,-8]],"pixels":[[300,400],[500,400],[300,200],[500,200],[350,350],[450,350],[350,250],[450,250]]"#
        let preview = try send(#"{"op":"solveCamera",\#(points)}"#)
        XCTAssertLessThan(try XCTUnwrap(preview.at("/maxPixels")?.number), 0.01)
        XCTAssertEqual(try XCTUnwrap(preview.at("/optics/focalLengthMM")?.number), 16, accuracy: 0.001)
        try send(#"{"op":"solveCamera","sequence":"scene","tick":15,"apply":true,\#(points)}"#)
        try send(#"{"op":"solveCamera","apply":true,\#(points)}"#, ok: false)
        try send(#"{"op":"solveCamera","width":640,"height":360,"world":[[0,0,0]],"pixels":[[10,10]]}"#, ok: false)
        try send(#"{"op":"cameraMove","sequence":"scene","kind":"rail","from":60,"to":90,"rail":[[1,1,1],[2,1,1],[3,1,2]]}"#)
        try send(#"{"op":"cameraMove","sequence":"scene","kind":"bank","from":60,"to":90,"degrees":25}"#)
        try send(#"{"op":"cameraMove","sequence":"scene","kind":"shake","from":60,"to":90,"amplitude":1,"frequency":10,"rollAmplitude":0.2,"seed":4}"#)
        let report = try send(#"{"op":"shotReport","sequence":"scene","tick":75}"#)
        XCTAssertNotNil(try report.at("/optics/focalLengthMM"))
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

    func testMultitrackEditExchangeReportsUpperOutAndImportsAtomically() throws {
        try send(#"{"op":"createProject","path":"Film"}"#)
        try stage()
        try send(#"{"op":"edit","name":"split","edit":{"fps":30,"handles":0,"clips":[{"sequence":"scene","shot":"wide"}],"videoTracks":[{"at":90,"track":3,"opacity":0.5,"clip":{"sequence":"scene","shot":"close"}}]}}"#)
        let result = try send(#"{"op":"exportEdit","name":"split","path":"split.otio"}"#)
        XCTAssertEqual(try result.at("/events"), .integer(2))
        XCTAssertEqual(try result.at("/frames"), .integer(75))
        XCTAssertNotNil(try result.at("/warnings/0"))
        let project = root.appendingPathComponent("Film")
        try send(#"{"op":"exportEdit","name":"split","path":"split.edl"}"#, ok: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.appendingPathComponent("split.edl").path))
        try send(#"{"op":"importEdit","name":"copy","path":"split.otio"}"#)
        let original = try XCTUnwrap(session.game.edits["split"])
        XCTAssertEqual(session.game.edits["copy"], original)
        try send(#"{"op":"importEdit","name":"copy","path":"split.otio"}"#, ok: false)
        try send(#"{"op":"importEdit","name":"copy","path":"../split.otio","replace":true}"#, ok: false)
        let url = project.appendingPathComponent("split.otio")
        let data = try Data(contentsOf: url)
        try Data(#"{"OTIO_SCHEMA":"Timeline.1","tracks":null}"#.utf8).write(to: url)
        try send(#"{"op":"importEdit","name":"copy","path":"split.otio","replace":true}"#, ok: false)
        XCTAssertEqual(session.game.edits["copy"], original)
        try data.write(to: url)
        try send(#"{"op":"importEdit","name":"copy","path":"split.otio","replace":true}"#)
        XCTAssertEqual(session.game.edits["copy"], original)
    }

    /// Exercise the agent's asset registration, edit decoding and file output.
    private func exportAudioCut() throws -> URL {
        try send(#"{"op":"createProject","path":"Film"}"#)
        let project = root.appendingPathComponent("Film")
        // Four seconds of interleaved 48 kHz stereo. A 400 ms trim leaves 3.6 s.
        try GameSound.wave(Array(repeating: Float.zero, count: 4 * 48_000 * 2))
            .write(to: project.appendingPathComponent("Station bell.wav"))
        try send(#"{"op":"asset","kind":"audio","name":"bell","path":"Station bell.wav"}"#)
        try send(#"{"op":"cutscene","name":"four","timeline":{"duration":240,"cameras":[{"tick":0,"position":[0,2,6]}]}}"#)
        try send(#"{"op":"edit","name":"bells","edit":{"fps":24,"handles":3,"clips":[{"sequence":"four","start":0,"end":120,"speed":2},{"sequence":"four","start":60,"end":240}],"audioTracks":[{"audio":"bell","name":"Bed","start":60,"trimStart":0.4},{"audio":"bell","name":"Accent","start":90,"duration":30,"trimStart":0.0125},{"audio":"bell","name":"Tail","start":121,"duration":1},{"audio":"bell","name":"Outside","start":240,"duration":60}]}}"#)
        let result = try send(#"{"op":"exportEdit","name":"bells","path":"bells.otio"}"#)
        XCTAssertEqual(try result.at("/frames"), .integer(96))
        try send(#"{"op":"exportEdit","name":"bells","path":"bells.edl"}"#)
        let text = try String(contentsOf: project.appendingPathComponent("bells.edl"), encoding: .utf8)
        XCTAssertTrue(text.contains("01:00:00:00 01:00:01:00"))
        XCTAssertTrue(text.contains("01:00:01:00 01:00:04:00"))
        return project.appendingPathComponent("bells.otio")
    }

    func testExportEditPlacesOverlappingAudioAndLinksTheFile() throws {
        let url = try exportAudioCut()
        typealias Object = [String: Any]
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object)
        let stack = try XCTUnwrap(json["tracks"] as? Object)
        let tracks = try XCTUnwrap(stack["children"] as? [Object])
        XCTAssertEqual(tracks.compactMap { $0["kind"] as? String }, ["Video", "Audio", "Audio"])
        let bed = try XCTUnwrap(tracks[1]["children"] as? [Object])
        let accents = try XCTUnwrap(tracks[2]["children"] as? [Object])
        XCTAssertEqual(bed.compactMap { $0["OTIO_SCHEMA"] as? String }, ["Gap.1", "Clip.2"])
        XCTAssertEqual(accents.compactMap { $0["OTIO_SCHEMA"] as? String }, ["Gap.1", "Clip.2", "Gap.1", "Clip.2"])
        func samples(_ child: Object, _ field: String = "duration") throws -> Int {
            let range = try XCTUnwrap(child["source_range"] as? Object)
            let time = try XCTUnwrap(range[field] as? Object)
            XCTAssertEqual(time["rate"] as? Double, 48_000)
            return Int(try XCTUnwrap(time["value"] as? Double).rounded())
        }
        XCTAssertEqual(try bed.map { try samples($0) }, [48_000, 144_000])
        XCTAssertEqual(try accents.map { try samples($0) }, [72_000, 24_000, 800, 800])
        XCTAssertEqual(try samples(bed[1], "start_time"), 19_200)
        XCTAssertEqual(try samples(accents[1], "start_time"), 600)
        let refs = try XCTUnwrap(bed[1]["media_references"] as? [String: Object])
        let ref = try XCTUnwrap(refs["DEFAULT_MEDIA"])
        let target = try XCTUnwrap(ref["target_url"] as? String)
        XCTAssertEqual(URL(string: target)?.lastPathComponent, "Station bell.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(URL(string: target)).path))
        let available = try XCTUnwrap(ref["available_range"] as? Object)
        XCTAssertEqual((available["duration"] as? Object)?["value"] as? Double, 192_000)
    }

    #if os(macOS) || os(Linux)
    func testExportEditWithOpenTimelineIOReader() throws {
        let url = try exportAudioCut()
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        reader.arguments = [ProcessInfo.processInfo.environment["OTIO_PYTHON"] ?? "python3", "-c", #"""
        import sys
        try:
            import opentimelineio as otio
        except ModuleNotFoundError as e:
            if e.name == "opentimelineio":
                sys.exit(77)
            raise
        timeline = otio.adapters.read_from_file(sys.argv[1])
        assert timeline.duration().to_seconds() == 4
        video = timeline.video_tracks()[0]
        assert video[0].effects[0].time_scalar == 2
        assert video[1].range_in_parent().start_time.to_seconds() == 1
        a, b = timeline.audio_tracks()
        assert a[1].range_in_parent().start_time.to_seconds() == 1
        assert a[1].duration().to_seconds() == 3
        assert a[1].media_reference.available_range.duration.to_seconds() == 4
        assert a[1].media_reference.target_url.endswith("Station%20bell.wav")
        assert b[1].range_in_parent().start_time.to_seconds() == 1.5
        assert b[1].duration().to_seconds() == 0.5
        assert b[1].source_range.start_time.to_seconds() == 0.0125
        assert abs(b[3].range_in_parent().start_time.to_seconds() - 121 / 60) < 1e-9
        rebuilt = otio.adapters.read_from_string(otio.adapters.write_to_string(timeline, "otio_json"), "otio_json")
        assert rebuilt.duration().to_seconds() == 4
        """#, url.path]
        try reader.run()
        reader.waitUntilExit()
        if reader.terminationStatus == 77 { throw XCTSkip("OpenTimelineIO unavailable in OTIO_PYTHON or python3") }
        XCTAssertEqual(reader.terminationStatus, 0)
    }
    #endif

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
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: renders.appendingPathComponent("close").path).filter { $0 != ".meridian-resume" }.count, 33)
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
        XCTAssertTrue(try text(rate, "/message").hasPrefix("items[0].fps: expected an integer numerator, found 23.976."))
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
        XCTAssertEqual(try fields("edit").at("/edit/properties/fpsDenominator/enum"), .array([.integer(1), .integer(1001)]))
        XCTAssertEqual(try fields("exportEdit").at("/fpsDenominator/type"), .string("integer"))
        XCTAssertEqual(try fields("cameraMove").at("/kind/enum"), .array(CameraMove.Kind.allCases.map { .string($0.rawValue) }))
        let item = try XCTUnwrap(fields("renderJob").at("/job/properties/items/items/properties"))
        XCTAssertEqual(try item.at("/fpsDenominator/type"), .string("integer"))
        XCTAssertEqual(try item.at("/contactSheet/type"), .string("boolean"))
        XCTAssertEqual(try item.at("/handles/maximum"), .integer(216_000))
    }
}
