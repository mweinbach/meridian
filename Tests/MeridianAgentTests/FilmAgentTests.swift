import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class FilmAgentTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!
    private var project: URL { root.appendingPathComponent("Harbor") }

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

    func testRenderJobRunsPortableSequencesInsideTheProjectAndResumes() throws {
        try send(#"{"op":"renderJob","job":{"items":[{"output":"a.#.exr"}]}}"#, ok: false)
        try send(#"{"op":"createProject","path":"Harbor"}"#)
        try session.game.upsert(Entity(id: "runner", position: D3(0, 1, -5), velocity: D3(2, 0, 0)))
        let job = #"{"op":"renderJob","job":{"items":[{"name":"beauty","output":"Renders/run.####.exr","renderer":"cpuPath","samples":1,"bounces":1,"width":32,"height":18,"ticks":4,"passes":["depth","object"]},{"output":"Renders/run.##.png","renderer":"software","width":32,"height":18,"ticks":4}]}}"#
        let result = try send(job)
        XCTAssertEqual(try result.at("/frames"), .integer(4))
        XCTAssertEqual(try result.at("/written"), .integer(4))
        XCTAssertEqual(try result.at("/items/0/name"), .string("beauty"))
        XCTAssertEqual(try result.at("/items/0/samples"), .integer(1))
        let first = project.appendingPathComponent("Renders/run.0001.exr")
        let layers = try ImageLayers(exr: Data(contentsOf: first))
        XCTAssertEqual(layers.width, 32)
        XCTAssertNotNil(layers.channels["Z"])
        XCTAssertEqual(layers.attributes["cryptomatte/\(ObjectMatte.key)/name"], "CryptoObject")
        XCTAssertTrue(FrameFile.isComplete(project.appendingPathComponent("Renders/run.02.png")))
        XCTAssertEqual(try send(job).at("/written"), .integer(0), "complete frames are skipped")
        XCTAssertNil(session.game.playback)
        XCTAssertNotNil(session.game.entities["runner"])

        let file = project.appendingPathComponent("shot.job.json")
        try Data(#"{"items":[{"output":"Renders/file.#.png","renderer":"software","width":16,"height":8,"ticks":2}]}"#.utf8).write(to: file)
        XCTAssertEqual(try send(#"{"op":"renderJob","path":"shot.job.json"}"#).at("/written"), .integer(1))

        for bad in [#""job":{"items":[{"output":"../escape.#.exr","renderer":"software"}]}"#,
                    #""job":{"items":[{"output":"Renders/x.#.exr","renderer":"software","transform":"pq"}]}"#,
                    #""job":{"items":[{"output":"Renders/x.#.exr","renderer":"software","sample":2}]}"#,
                    #""job":{"items":[]},"path":"shot.job.json""#] {
            try send(#"{"op":"renderJob",\#(bad)}"#, ok: false)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escape.1.exr").path))
    }

    func testRenderMovieRejectsInconsistentFilmOptionsBeforeRendering() throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Movie export requires macOS 26") }
        try send(#"{"op":"createProject","path":"Harbor"}"#)
        for bad in [#""path":"m.mp4","transform":"pq""#, #""path":"m.mp4","codec":"prores4444""#,
                    #""path":"m.mov","renderer":"software""#, #""path":"m.mov","samples":8"#,
                    #""path":"m.mov","renderer":"cpuPath","denoise":true"#, #""path":"m.mov","transform":"linear""#,
                    #""path":"m.mov","codec":"hevc10","transform":"hlg","hud":true"#] {
            let error = try send(#"{"op":"renderMovie","ticks":2,"width":64,"height":36,\#(bad)}"#, ok: false)
            XCTAssertNotNil(try error.at("/message"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.appendingPathComponent("m.mov").path))
        var options = Arguments(fields: ["path": .string("m.mov"), "renderer": .string("metalPath"), "codec": .string("prores422HQ"),
                                 "transform": .string("hlg"), "denoise": .bool(true)])
        XCTAssertEqual(try session.movieOptions(options),
                       ["--codec", "prores422HQ", "--transform", "hlg", "--raytrace", "--samples", "16", "--bounces", "3", "--denoise"])
        options = Arguments(fields: ["path": .string("m.mp4")])
        XCTAssertEqual(try session.movieOptions(options), ["--codec", "h264", "--transform", "filmic"])
    }

    #if os(macOS)
    func testMovieReportReadsAFinishedMovieAndShowsItsFrames() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Movie export requires macOS 26") }
        for line in [#"{"op":"movieReport","path":"@renders/none.mp4"}"#, #"{"op":"save","path":"@scenes/a.scene.json"}"#] {
            XCTAssertEqual(try send(line, ok: false).at("/code"), .string("noProject"))
        }
        try send(#"{"op":"createProject","path":"Harbor"}"#)
        try send(#"{"op":"movieReport","path":"Renders/none.mp4"}"#, ok: false)
        try send(#"{"op":"save"}"#)
        let folder = project.appendingPathComponent("Renders")
        try Data("not a movie".utf8).write(to: folder.appendingPathComponent("bad.mp4"))
        try send(#"{"op":"movieReport","path":"Renders/bad.mp4"}"#, ok: false)

        try await MovieFixture.write(to: folder.appendingPathComponent("cut.mov"), width: 64, height: 36, frames: 24, fps: 24)
        var pictures: [Data] = []
        session.onPicture = { pictures.append($0) }
        let report = try send(#"{"op":"movieReport","path":"Renders/cut.mov","frames":4,"width":64,"png":"Renders/sheet.png"}"#)
        XCTAssertEqual(try report.at("/width"), .integer(64))
        XCTAssertEqual(try report.at("/height"), .integer(36))
        XCTAssertEqual(try report.at("/frames"), .integer(24))
        XCTAssertEqual(try report.at("/fps"), .integer(24))
        XCTAssertEqual(try report.at("/seconds"), .integer(1))
        XCTAssertEqual(try report.at("/codec"), .string("avc1"))
        XCTAssertNil(try? report.at("/sound"))
        guard case .array(let shown) = try report.at("/shown") else { return XCTFail("Missing times") }
        XCTAssertEqual(shown.count, 4)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("sheet.png")), pictures.first)
        // Frames go dark to light, so the sheet's last cell is brighter than its first.
        let sheet = try MovieFixture.pixels(XCTUnwrap(pictures.first))
        XCTAssertEqual([sheet.width, sheet.height], [128, 72])
        XCTAssertGreaterThan(sheet.value(96, 54), sheet.value(32, 18) + 80)

        try send(#"{"op":"movieReport","path":"Renders/cut.mov","at":0.5}"#)
        XCTAssertEqual(pictures.count, 2)
        for bad in [#""at":1.5"#, #""at":0.5,"frames":2"#, #""frames":25"#, #""width":10"#] {
            try send(#"{"op":"movieReport","path":"Renders/cut.mov",\#(bad)}"#, ok: false)
        }
    }
    #endif

    func testFilmSchemasDescribeEnumsAndRanges() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let json = try JSONDecoder().decode(JSON.self, from: response)
        guard case .array(let tools) = try json.at("/result/tools") else { return XCTFail("Missing tools") }
        func fields(_ name: String) throws -> JSON {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) })
            return try XCTUnwrap(tool.at("/inputSchema/properties"))
        }
        let movie = try fields("renderMovie")
        XCTAssertEqual(try movie.at("/codec/enum"), .array(MovieCodec.allCases.map { .string($0.rawValue) }))
        XCTAssertEqual(try movie.at("/transform/enum"), .array(DisplayTransform.allCases.map { .string($0.rawValue) }))
        XCTAssertEqual(try movie.at("/samples/type"), .string("integer"))
        let item = try XCTUnwrap(fields("renderJob").at("/job/properties/items/items"))
        XCTAssertEqual(try item.at("/required"), .array([.string("output")]))
        XCTAssertEqual(try item.at("/additionalProperties"), .bool(false))
        XCTAssertEqual(try item.at("/properties/passes/items/enum"), .array(RenderPass.allCases.map { .string($0.rawValue) }))
        XCTAssertEqual(try item.at("/properties/compression/enum"), .array(EXRCompression.allCases.map { .string($0.rawValue) }))
        XCTAssertEqual(try item.at("/properties/matteSamples/maximum"), .integer(8))
        XCTAssertEqual(try item.at("/properties/passSamples/maximum"), .integer(256))
        XCTAssertEqual(try item.at("/properties/pixelType/enum"), .array([.string("half"), .string("float")]))
        XCTAssertEqual(try item.at("/properties/masteringPrimaries/enum"), .array(MasteringPrimaries.allCases.map { .string($0.rawValue) }))
        XCTAssertEqual(try item.at("/properties/masteringChromaticities/minItems"), .integer(8))
        XCTAssertEqual(try item.at("/properties/masteringLuminance/maxItems"), .integer(2))
        XCTAssertEqual(try item.at("/properties/maxCLL/maximum"), .integer(65535))
        XCTAssertEqual(try item.at("/properties/maxFALL/type"), .string("integer"))
        XCTAssertEqual(try item.at("/properties/measureLightLevel/type"), .string("boolean"))
        XCTAssertEqual(try fields("renderJob").at("/job/properties/items/maxItems"), .integer(RenderJob.maximumItems))
    }
}
