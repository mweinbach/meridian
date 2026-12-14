import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class EnvironmentCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var project: URL { root.appendingPathComponent("Works") }
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
        try call(#"{"op":"createProject","path":"Works","remember":false}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult private func call(_ command: String, ok: Bool = true,
                                        file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(command.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(768), as: UTF8.self), file: file, line: line)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try body.at(ok ? "/result" : "/error") ?? .null
    }

    private func number(_ value: JSON?) -> Double? {
        switch value {
        case .integer(let n): Double(n)
        case .real(let n): n
        default: nil
        }
    }

    func testGenerateWritesRegistersReportsAndReopensWithItsRecipe() throws {
        let made = try call(#"{"op":"generateEnvironment","name":"Noon","width":256,"sky":{"turbidity":3},"sun":{"elevation":50,"azimuth":30},"clouds":{"coverage":0.3},"ground":{"haze":4}}"#)
        XCTAssertEqual(try made.at("/path"), .string("Environments/Noon.hdr"))
        XCTAssertEqual(try made.at("/height"), .integer(128))
        XCTAssertEqual(try made.at("/skyLight/map"), .string("Noon"))
        XCTAssertGreaterThan(try XCTUnwrap(number(made.at("/report/peakRadiance"))), 1000)
        XCTAssertGreaterThan(try XCTUnwrap(number(made.at("/report/upwardIrradiance/1"))), 1)
        XCTAssertGreaterThan(try XCTUnwrap(number(made.at("/sunlight/sunDirection/1"))), 0.7)
        XCTAssertGreaterThan(try XCTUnwrap(number(made.at("/report/sun/irradiance/0"))), 1)
        let file = project.appendingPathComponent("Environments/Noon.hdr")
        XCTAssertEqual(try XCTUnwrap(number(made.at("/fileBytes"))), Double(try Data(contentsOf: file).count))
        try call(#"{"op":"environment","skyLight":{"map":"Noon"},"sunColor":[0,0,0]}"#)
        try call(#"{"op":"put","name":"Ball","mesh":"sphere","position":[0,1,-4]}"#)
        // Writing over an existing file needs overwrite.
        try call(#"{"op":"generateEnvironment","name":"Noon","width":256,"sky":{}}"#, ok: false)
        try call(#"{"op":"save"}"#)
        let path = try XCTUnwrap(session.link?.scene)
        let saved = try String(contentsOf: project.appendingPathComponent(path), encoding: .utf8)
        XCTAssertTrue(saved.contains("\"recipe\""))
        XCTAssertTrue(saved.contains("\"turbidity\""))
        XCTAssertFalse(saved.contains("\"moon\""), "unused layers stay out of the file")
        try call(#"{"op":"reset"}"#)
        try call(#"{"op":"load","path":"\#(path)"}"#)
        let recipe = try XCTUnwrap(session.game.meridianAssets["Noon"]?.recipe)
        XCTAssertEqual(recipe.width, 256)
        XCTAssertEqual(recipe.sky?.turbidity, 3)
        XCTAssertNotNil(session.game.environmentProbe("Noon"))
        try call(#"{"op":"assert","path":"/environment/skyLight/map","equals":"Noon"}"#)
        // Regenerate from the stored recipe at another size, dropping a layer.
        let wider = try call(#"{"op":"generateEnvironment","name":"Wide","from":"Noon","width":512,"clouds":null}"#)
        XCTAssertEqual(try wider.at("/width"), .integer(512))
        let regenerated = try XCTUnwrap(session.game.meridianAssets["Wide"]?.recipe)
        XCTAssertNil(regenerated.clouds)
        XCTAssertEqual(regenerated.sun, recipe.sun)
        try call(#"{"op":"generateEnvironment","name":"Again","from":"Missing"}"#, ok: false)
        let same = try call(#"{"op":"generateEnvironment","name":"Noon","from":"Noon","overwrite":true}"#)
        XCTAssertEqual(try same.at("/report"), try made.at("/report"))
        XCTAssertEqual(try Data(contentsOf: file).count, Int(try XCTUnwrap(number(made.at("/fileBytes")))))
    }

    func testPreviewOnlyEstimatesWithoutWritingAndEXRIsWrittenOnRequest() throws {
        let preview = try call(#"{"op":"generateEnvironment","name":"Big","width":8192,"sky":{},"sun":{},"previewOnly":true}"#)
        XCTAssertEqual(try preview.at("/previewOnly"), .bool(true))
        XCTAssertEqual(try preview.at("/height"), .integer(4096))
        XCTAssertGreaterThan(try XCTUnwrap(number(preview.at("/residentBytes"))), 8192 * 4096 * 16)
        XCTAssertGreaterThan(try XCTUnwrap(number(preview.at("/fileBytes"))), 8192 * 4096 * 4 - 1)
        XCTAssertNotNil(number(try preview.at("/estimatedSeconds")))
        XCTAssertNotNil(try preview.at("/preview/sun/irradiance"))
        XCTAssertNil(session.game.meridianAssets["Big"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.appendingPathComponent("Environments/Big.hdr").path))
        let exr = try call(#"{"op":"generateEnvironment","name":"Studio","path":"@environments/studio.exr","pixelType":"float","width":256,"backdrop":{},"lights":[{"shape":"rect","azimuth":-40,"elevation":30},{"shape":"ring","elevation":60,"inner":0.5}],"ground":{"mirror":0.5}}"#)
        XCTAssertEqual(try exr.at("/path"), .string("Environments/studio.exr"))
        let data = try Data(contentsOf: project.appendingPathComponent("Environments/studio.exr"))
        XCTAssertEqual(Array(data.prefix(4)), [0x76, 0x2f, 0x31, 0x01])
        XCTAssertEqual(session.game.environmentProbe("Studio")?.panorama.levels[0].width, 256)
        try call(#"{"op":"generateEnvironment","name":"Bad","path":"@environments/bad.hdr","pixelType":"half","sky":{}}"#, ok: false)
        try call(#"{"op":"generateEnvironment","name":"Bad","path":"@environments/bad.png","sky":{}}"#, ok: false)
        try call(#"{"op":"generateEnvironment","name":"Bad","path":"@environments/studio.exr","sky":{}}"#, ok: false)
    }

    func testBadRecipesFailWithTheFieldNamed() throws {
        let cases = [
            (#""width":100"#, "width"), (#""width":257"#, "width"), (#""width":256,"sky":{},"backdrop":{}"#, "backdrop"),
            (#""width":256,"sun":{"elevation":95}"#, "elevation"), (#""width":256,"clouds":{"coverage":1.5}"#, "coverage"),
            (#""width":256,"lights":[{"shape":"star"}]"#, "shape"), (#""width":256,"sun":{"irradiance":2,"radiance":9}"#, "radiance"),
            (#""width":256,"sky":{"model":"gradient","turbidity":2}"#, "turbidity"),
        ]
        for (fields, word) in cases {
            let error = try call(#"{"op":"generateEnvironment","name":"Bad",\#(fields)}"#, ok: false)
            guard case .string(let message) = try error.at("/message") else { return XCTFail("No message for \(fields)") }
            XCTAssertTrue(message.contains(word), "\(fields): \(message)")
        }
        XCTAssertNil(session.game.meridianAssets["Bad"])
    }

    func testCaptureTracesOrRastersTheSceneAndLeavesExcludedEntitiesOut() throws {
        try call(#"{"op":"environment","sunColor":[0,0,0],"fogDensity":0}"#)
        try call(#"{"op":"put","name":"Lamp","position":[3,1,0],"scale":[0.2,2,2],"color":[0,0,0],"emission":[40,40,40]}"#)
        try call(#"{"op":"put","name":"Probe","mesh":"sphere","position":[0,1,0],"scale":[0.5,0.5,0.5]}"#)
        let traced = try call(#"{"op":"captureEnvironment","name":"Room","position":[0,1,0],"width":64,"samples":4,"bounces":1,"exclude":["Probe"]}"#)
        XCTAssertEqual(try traced.at("/height"), .integer(32))
        XCTAssertGreaterThan(try XCTUnwrap(number(traced.at("/report/peakDirection/0"))), 0.9)
        XCTAssertNotNil(session.game.environmentProbe("Room"))
        XCTAssertNil(session.game.meridianAssets["Room"]?.recipe)
        let raster = try call(#"{"op":"captureEnvironment","name":"Fast","path":"@environments/fast.exr","position":[0,1,0],"width":64,"mode":"raster","exclude":["Probe"]}"#)
        XCTAssertGreaterThan(try XCTUnwrap(number(raster.at("/report/peakDirection/0"))), 0.9)
        try call(#"{"op":"captureEnvironment","name":"X","mode":"raster","samples":4}"#, ok: false)
        try call(#"{"op":"captureEnvironment","name":"X","exclude":["Nobody"]}"#, ok: false)
        try call(#"{"op":"captureEnvironment","name":"X","width":63}"#, ok: false)
        XCTAssertNil(session.game.entities["Probe"]?.hidden, "capturing leaves the live scene alone")
    }

    func testMCPDescribesTheLayersAndAWorkerDraftMayGenerate() throws {
        let server = MCPServer(session: session)
        func request(_ method: String, _ parameters: String = "{}") throws -> JSON {
            let json = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(parameters)}"#
            return try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(json.utf8))))
        }
        _ = try request("initialize", #"{"protocolVersion":"2025-11-25"}"#)
        guard case .array(let tools) = try request("tools/list").at("/result/tools") else { return XCTFail("No tools") }
        let generate = try XCTUnwrap(tools.first { (try? $0.at("/name")) == .string("generateEnvironment") })
        XCTAssertEqual(try generate.at("/inputSchema/properties/width/type"), .string("integer"))
        XCTAssertNotNil(try generate.at("/inputSchema/properties/sun/properties/elevation"))
        XCTAssertNotNil(try generate.at("/inputSchema/properties/lights/items/properties/shape/enum"))
        XCTAssertNotNil(try generate.at("/inputSchema/properties/sky/properties/model/enum"))
        let capture = try XCTUnwrap(tools.first { (try? $0.at("/name")) == .string("captureEnvironment") })
        XCTAssertEqual(try capture.at("/inputSchema/properties/exclude/type"), .string("array"))

        try call(#"{"op":"planWork","tasks":[{"task":"sky","title":"Sky","scopes":["/assets/Dusk*","/environment*"]}]}"#)
        try call(#"{"op":"claimWork","worker":"painter"}"#)
        try call(#"{"op":"stageWork","task":"sky","worker":"painter","revision":1,"submit":true,"commands":[{"op":"generateEnvironment","name":"Dusk","width":256,"sky":{},"sun":{"elevation":4}},{"op":"environment","skyLight":{"map":"Dusk"}}]}"#)
        try call(#"{"op":"mergeWork","task":"sky","revision":2}"#)
        XCTAssertNotNil(session.game.meridianAssets["Dusk"]?.recipe)
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent("Environments/Dusk.hdr").path))
    }
}
