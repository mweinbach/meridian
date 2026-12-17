import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class CacheCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!
    private var project: URL { root.appendingPathComponent("Yard") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ line: String, ok: Bool = true, file: StaticString = #filePath, number: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(line.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: number)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(body.at(ok ? "/result" : "/error"), file: file, line: number)
    }

    private func stage() throws {
        try send(#"{"op":"createProject","path":"Yard"}"#)
        let game = session.game
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        for i in 0..<3 { try game.upsert(Entity(id: "box\(i)", position: D3(Double(i) - 1, 1 + Double(i), 0), body: Body(mass: 1))) }
        var spinner = Entity(id: "spinner", position: D3(3, 2, 0), body: Body(mass: 1))
        spinner.body?.angularVelocity = V3(0, 30, 0)
        try game.upsert(spinner)
        try game.setCutscene(Cutscene(duration: 40, cameras: [CameraKey(tick: 0, position: D3(0, 2, 8), yaw: 0, pitch: -0.1)]), named: "drop")
    }

    func testBakeStatusSeekAndRenderFromACache() throws {
        try stage()
        let baked = try send(#"{"op":"bakeCache","path":"Caches/drop.mcache","sequence":"drop","frames":20}"#)
        XCTAssertEqual(try baked.at("/frames"), .integer(20))
        XCTAssertEqual(try baked.at("/lossless"), .bool(true))
        guard case .real(let perSecond)? = try baked.at("/bytesPerSecond") else { return XCTFail("bytesPerSecond") }
        XCTAssertGreaterThan(perSecond, 0)
        // Resume to the end of the sequence.
        let resumed = try send(#"{"op":"bakeCache","path":"Caches/drop.mcache","sequence":"drop"}"#)
        XCTAssertEqual(try resumed.at("/frames"), .integer(41))
        XCTAssertEqual(try resumed.at("/resumedAt"), .integer(20))
        var status = try send(#"{"op":"cacheStatus","path":"Caches/drop.mcache","sequence":"drop"}"#)
        XCTAssertEqual(try status.at("/status"), .string("ready"))
        XCTAssertEqual(try status.at("/frames"), .integer(41))
        XCTAssertEqual(try status.at("/sessions"), .integer(2))

        // Sample a fractional time without touching the live session.
        let tick = session.game.tick
        let sample = try send(#"{"op":"cacheSample","path":"Caches/drop.mcache","time":12.25,"entities":["box2"]}"#)
        XCTAssertEqual(try sample.at("/sequenceTick"), .integer(12))
        XCTAssertEqual(try sample.at("/fraction"), .real(0.25))
        let late = try send(#"{"op":"cacheSample","path":"Caches/drop.mcache","time":12.75,"entities":["box2"]}"#)
        XCTAssertEqual(try late.at("/sequenceTick"), .integer(12), "past the midpoint the blend keeps tick 13's counters")
        XCTAssertEqual(try late.at("/fraction"), .real(0.75))
        guard case .real(let height)? = try sample.at("/entities/0/position/1") else { return XCTFail("position") }
        XCTAssertLessThan(height, 3, "box2 has fallen")
        XCTAssertEqual(session.game.tick, tick)
        XCTAssertNil(session.game.playback)
        XCTAssertEqual(try send(#"{"op":"cacheSample","path":"Caches/drop.mcache","time":5}"#).at("/entities/3/id"), .string("spinner"))

        // Render a blurred clip from the cache, in-process, frames in two ranges.
        let item = #""output":"Renders/drop.####.png","sequence":"drop","renderer":"software","width":32,"height":18,"fps":24,"shutter":180,"shutterSamples":3,"cache":"Caches/drop.mcache""#
        let first = try send(#"{"op":"renderJob","job":{"items":[{\#(item),"frameRange":[3,5]}]}}"#)
        XCTAssertEqual(try first.at("/written"), .integer(3))
        XCTAssertEqual(try first.at("/items/0/timeSamples"), .integer(3))
        XCTAssertTrue(FrameFile.isComplete(project.appendingPathComponent("Renders/drop.0004.png")))
        let rest = try send(#"{"op":"renderJob","job":{"items":[{\#(item)}]}}"#)
        XCTAssertEqual(try rest.at("/written"), .integer(13))

        // An edit to the scene makes the cache stale, with the reason.
        var box = try XCTUnwrap(session.game.entities["box1"])
        box.position.x += 0.5
        try session.game.upsert(box)
        status = try send(#"{"op":"cacheStatus","path":"Caches/drop.mcache","sequence":"drop"}"#)
        XCTAssertEqual(try status.at("/status"), .string("stale"))
        XCTAssertEqual(try status.at("/reasons"), .array([.string("entity box1 changed")]))
        let refused = try send(#"{"op":"renderJob","job":{"items":[{\#(item),"overwrite":true}]}}"#, ok: false)
        guard case .string(let message)? = try refused.at("/message") else { return XCTFail("message") }
        XCTAssertTrue(message.contains("entity box1 changed"), message)
        try send(#"{"op":"bakeCache","path":"Caches/drop.mcache","sequence":"drop","frames":5}"#, ok: false)
        try send(#"{"op":"bakeCache","path":"Caches/drop.mcache","sequence":"drop","frames":5,"replace":true}"#)
    }

    func testBakedPlaybackPresentsCachedTicksInTheLiveSession() throws {
        try stage()
        try send(#"{"op":"bakeCache","path":"Caches/drop.mcache","sequence":"drop","frames":10}"#)
        XCTAssertEqual(try send(#"{"op":"bakedPlayback","folder":"Caches"}"#).at("/presented"), .integer(0))
        try send(#"{"op":"director","action":"play","name":"drop"}"#)
        try send(#"{"op":"step","ticks":15}"#)
        let report = try send(#"{"op":"bakedPlayback"}"#)
        XCTAssertEqual(try report.at("/presented"), .integer(9))
        XCTAssertNil(try report.at("/fallback"))
        XCTAssertNotNil(try report.at("/folder"))
        XCTAssertNil(try send(#"{"op":"bakedPlayback","folder":null}"#).at("/folder"))
    }

    func testCacheArgumentsAreChecked() throws {
        try stage()
        for bad in [#""path":"c.bin","sequence":"drop""#, #""path":"c.mcache","sequence":"nope""#,
                    #""path":"c.mcache","frames":5,"seconds":1"#, #""path":"c.mcache""#,
                    #""path":"c.mcache","frames":5,"quality":{"rate":40}"#, #""path":"c.mcache","frames":5,"quality":{"speed":2}"#,
                    #""path":"c.mcache","frames":5,"floatBits":30"#, #""path":"../c.mcache","frames":5"#] {
            try send(#"{"op":"bakeCache",\#(bad)}"#, ok: false)
        }
        try send(#"{"op":"cacheSample","path":"missing.mcache","time":1}"#, ok: false)
        XCTAssertEqual(try send(#"{"op":"cacheStatus","path":"missing.mcache"}"#).at("/status"), .string("missing"))
        let quality = try send(#"{"op":"bakeCache","path":"q.mcache","frames":4,"quality":{"rate":2,"velocityIterations":20}}"#)
        XCTAssertEqual(try quality.at("/quality/rate"), .integer(2))
    }

    func testCacheSchemas() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let json = try JSONDecoder().decode(JSON.self, from: response)
        guard case .array(let tools) = try json.at("/result/tools") else { return XCTFail("Missing tools") }
        func fields(_ name: String) throws -> JSON {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) })
            return try XCTUnwrap(tool.at("/inputSchema/properties"))
        }
        let bake = try fields("bakeCache")
        XCTAssertEqual(try bake.at("/quality/properties/rate/maximum"), .integer(16))
        XCTAssertEqual(try bake.at("/replace/type"), .string("boolean"))
        let item = try XCTUnwrap(fields("renderJob").at("/job/properties/items/items/properties"))
        XCTAssertEqual(try item.at("/subTick/enum"), .array(SubTickMode.allCases.map { .string($0.rawValue) }))
        XCTAssertEqual(try item.at("/shutterSamples/maximum"), .integer(64))
        XCTAssertEqual(try item.at("/frameRange/maxItems"), .integer(2))
        XCTAssertEqual(try fields("cacheSample").at("/subTick/enum"), .array([.string("blend"), .string("velocity")]))
    }
}
