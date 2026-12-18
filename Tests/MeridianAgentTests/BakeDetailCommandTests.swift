import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class BakeDetailCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var project: URL { root.appendingPathComponent("Quarry") }
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try send(#"{"op":"createProject","path":"Quarry","folders":{"models":"Art/Models","textures":"Art/Textures"}}"#)
        try send(#"{"op":"generateMaterial","name":"Stone","pattern":"granite","size":128,"heightMap":true}"#)
        try send(#"{"op":"generateMesh","name":"Rock","form":"sphere","radius":0.5,"segments":256,"rings":128,"heightMap":"Stone/height","displacement":0.04}"#)
        try send(#"{"op":"generateMesh","name":"RockLow","form":"sphere","radius":0.5,"segments":24,"rings":12}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    private func number(_ value: JSON, _ pointer: String, file: StaticString = #filePath, line: UInt = #line) throws -> Double {
        try XCTUnwrap(value.at(pointer)?.number, pointer, file: file, line: line)
    }

    private func message(_ error: JSON) -> String {
        if case .string(let text)? = try? error.at("/message") { return text }
        return String(describing: error)
    }

    private var folder: URL { project.appendingPathComponent("Art/Textures/RockBake") }

    func testBakeRegistersAMaterialSetThatPutDrawsWith() throws {
        let bake = #"{"op":"bakeDetail","high":"Rock","low":"RockLow","name":"RockBake","maps":["height","occlusion"],"size":128,"rays":16}"#
        let reply = try send(bake)
        XCTAssertEqual(try reply.at("/maps"), .array(["color", "normal", "orm", "height", "occlusion"].map(JSON.string)))
        XCTAssertGreaterThan(try number(reply, "/report/coverage"), 0.9)
        XCTAssertEqual(try number(reply, "/report/missed"), 0)
        XCTAssertEqual(try number(reply, "/report/overlap"), 0)
        // The granite relief is ±0.02 m; the faceting of 24 segments adds about 0.004 m of sag.
        let amount = try number(reply, "/report/heightAmount")
        XCTAssertGreaterThan(amount, 0.02)
        XCTAssertLessThan(amount, 0.06)
        XCTAssertEqual(try reply.at("/assets/RockBake~1height/kind"), .string("height"))
        XCTAssertEqual(try reply.at("/assets/RockBake~1occlusion/kind"), .string("orm"))
        XCTAssertEqual(try reply.at("/assets/RockBake~1color/kind"), .string("texture"))

        for file in ["color.png", "normal.png", "orm.png", "height.png", "occlusion.png", "bake.json"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path), file)
        }
        // Height is a 16-bit greyscale PNG: bit depth 16, colour type 0 in the header.
        let height = try Data(contentsOf: folder.appendingPathComponent("height.png"))
        XCTAssertEqual(height[24], 16)
        XCTAssertEqual(height[25], 0)
        let record = try JSONDecoder().decode(DetailBakeReport.self, from: Data(contentsOf: folder.appendingPathComponent("bake.json")))
        XCTAssertEqual(record.seconds, DetailBakeReport.Seconds())
        XCTAssertEqual(record.width, 128)

        let put = try send(#"{"op":"put","name":"boulder","mesh":"RockLow","material":"RockBake"}"#)
        XCTAssertEqual(try put.at("/normalMap"), .string("RockBake/normal"))
        XCTAssertEqual(try put.at("/orm"), .string("RockBake/orm"))
        XCTAssertEqual(try put.at("/texture"), .string("RockBake/color"))

        // The same bake writes the same bytes, so running it again needs no overwrite.
        let before = try Data(contentsOf: folder.appendingPathComponent("normal.png"))
        try send(bake)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("normal.png")), before)

        try send(#"{"op":"save"}"#)
        session = try AgentSession(workspace: root, project: "Quarry")
        let reopened = try send(#"{"op":"assetInfo","name":"RockBake/height"}"#)
        XCTAssertEqual(try reopened.at("/asset/kind"), .string("height"))
        XCTAssertEqual(try reopened.at("/pixels"), .array([.integer(128), .integer(128)]))
    }

    func testPreviewOnlyPredictsWithoutWriting() throws {
        let reply = try send(#"{"op":"bakeDetail","high":["Rock"],"low":"RockLow","name":"RockBake","maps":["occlusion"],"width":256,"height":128,"previewOnly":true}"#)
        XCTAssertEqual(try reply.at("/previewOnly"), .bool(true))
        XCTAssertEqual(try reply.at("/highTriangles"), .integer(256 * 128 * 2 - 2 * 256))
        XCTAssertEqual(try reply.at("/lowTriangles"), .integer(24 * 12 * 2 - 2 * 24))
        // The sphere's charts cover 11/12 of the square, the pole rows being half quads:
        // 4 primary and 64 occlusion rays for each of those texels.
        XCTAssertEqual(try number(reply, "/predictedRays"), 256 * 128 * 68 * 11 / 12, accuracy: 100)
        XCTAssertGreaterThan(try number(reply, "/predictedBytes"), 256 * 128 * 4 * 11)
        XCTAssertGreaterThan(try number(reply, "/predictedSeconds"), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        let missing = try send(#"{"op":"assetInfo","name":"RockBake/color"}"#, ok: false)
        XCTAssertFalse(message(missing).isEmpty)
    }

    func testFloatFilesAndDepth() throws {
        let reply = try send(#"{"op":"bakeDetail","high":"Rock","low":"RockLow","name":"RockBake","maps":["height","objectNormal"],"size":64,"bits":16,"exr":["height","normal"]}"#)
        XCTAssertEqual(try reply.at("/assets/RockBake~1height/path"), .string("Art/Textures/RockBake/height.exr"))
        XCTAssertEqual(try reply.at("/assets/RockBake~1normal/path"), .string("Art/Textures/RockBake/normal.exr"))
        let exr = try Data(contentsOf: folder.appendingPathComponent("height.exr"))
        XCTAssertEqual(Array(exr.prefix(4)), [0x76, 0x2F, 0x31, 0x01])
        // The other linear maps follow bits; the colour map stays 8-bit sRGB.
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("objectNormal.png"))[24], 16)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("color.png"))[24], 8)
    }

    func testRefusalsLeaveTheProjectUnchanged() throws {
        let cases: [(String, String)] = [
            (#""maps":["shine"]"#, "Unknown map shine"),
            (#""width":32"#, "64...8192"),
            (#""samples":3"#, "samples must be 1, 4 or 16"),
            (#""exr":["color"]"#, "can be written as EXR"),
            (#""exr":["height"]"#, "which the bake does not make"),
            (#""bits":12"#, "bits must be 8 or 16"),
            (#""cageDistance":-1"#, "cageDistance must be above 0"),
            (#""match":"colour""#, "match must be all, name or number"),
            (#""cage":"Stone/color""#, "No mesh, shape or model named Stone/color"),
        ]
        for (field, expected) in cases {
            let error = try send(#"{"op":"bakeDetail","high":"Rock","low":"RockLow","name":"RockBake","size":64,"# + field + "}", ok: false)
            XCTAssertTrue(message(error).contains(expected), "\(field): \(message(error))")
        }
        let missing = try send(#"{"op":"bakeDetail","high":"Boulder","low":"RockLow","name":"RockBake","size":64}"#, ok: false)
        XCTAssertTrue(message(missing).contains("No mesh, shape or model named Boulder"), message(missing))
        // A light model that was never unwrapped has nowhere to bake to, in a preview as in a bake.
        try send(#"{"op":"generateForm","name":"Bare","form":{"kind":"box","size":[1,1,1]},"resolution":8}"#)
        for preview in ["", #","previewOnly":true"#] {
            let bare = try send(#"{"op":"bakeDetail","high":"Rock","low":"Bare","name":"RockBake","size":64"# + preview + "}", ok: false)
            XCTAssertTrue(message(bare).contains("no texture layout"), message(bare))
        }
        // A key of another kind blocks the whole set before anything is written.
        try send(#"{"op":"generateMaterial","name":"Taken","pattern":"granite","size":64}"#)
        try send(#"{"op":"bakeORM","name":"RockLow","path":"@textures/Taken/height.png","registerAs":"Taken/height","size":64,"rays":4}"#)
        let clash = try send(#"{"op":"bakeDetail","high":"Rock","low":"RockLow","name":"Taken","maps":["height"],"size":64}"#, ok: false)
        XCTAssertTrue(message(clash).contains("Taken/height is already a orm asset"), message(clash))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.appendingPathComponent("Art/Textures/Taken/bake.json").path))
    }
}
