import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class PaintCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var folder: URL { root.appendingPathComponent("@textures/Box") }
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try send(##"{"op":"generateForm","name":"Block","form":{"kind":"box","size":[1,1,1],"round":0.05},"resolution":24,"unwrap":true}"##)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error/message"), file: file, line: line)
    }

    private func message(_ json: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        guard case .string(let text) = try send(json, ok: false, file: file, line: line) else { XCTFail("No message", file: file, line: line); return "" }
        return text
    }

    private func document() throws -> SurfacePaint { try SurfacePaint.decode(Data(contentsOf: folder.appendingPathComponent("paint.json"))) }

    private let make = ##"{"op":"paintSurface","name":"Box","source":"Block","width":256,"base":{"color":"#808080"},"layers":[{"name":"wear","kind":"fill","fill":{"values":{"color":[1,1,1]}},"mask":{"generators":[{"kind":"curvature","radius":0.1}]}},{"name":"marks","kind":"paint"}]}"##
    private let stroke = ##"{"op":"paintStrokes","name":"Box","layer":"marks","strokes":[{"path":{"points":[[-0.3,0.2,0.5],[0.3,0.2,0.5]]},"brush":{"radius":0.05,"strength":0.8},"values":{"color":"#ff0000","roughness":0.2}}]}"##

    func testPaintingWritesTheDocumentAndFlattenRegistersAReproducibleSet() throws {
        let made = try send(make)
        XCTAssertEqual(try made.at("/path"), .string("@textures/Box/paint.json"))
        XCTAssertEqual(try made.at("/layers/0/mask"), .string("multiply curvature"))
        XCTAssertGreaterThan(try XCTUnwrap(made.at("/coveredTexels")?.number), 20_000)
        let painted = try send(stroke)
        XCTAssertEqual(try painted.at("/strokesAdded"), .integer(1))
        XCTAssertEqual(try painted.at("/tileSize"), .integer(64))
        guard case .array(let tiles) = try painted.at("/changedTiles") else { return XCTFail("No tiles") }
        XCTAssertFalse(tiles.isEmpty)
        XCTAssertLessThan(tiles.count, 16)
        XCTAssertEqual(try document().layer("marks")?.strokes?.count, 1)
        XCTAssertGreaterThan(try document().layer("marks")?.strokes?[0].brush.samples.count ?? 0, 2)

        let flat = try send(##"{"op":"flattenPaint","name":"Box"}"##)
        XCTAssertEqual(try flat.at("/maps/Box~1color"), .string("@textures/Box/color.png"))
        XCTAssertEqual(try flat.at("/maps/Box~1orm"), .string("@textures/Box/orm.png"))
        XCTAssertNil(try flat.at("/maps/Box~1height"))
        let color = try Texture2D(data: Data(contentsOf: folder.appendingPathComponent("color.png")), sRGB: true)
        XCTAssertEqual(color.levels[0].width, 256)
        XCTAssertNotNil(session.game.texture("Box/color"))
        XCTAssertNotNil(session.game.texture("Box/normal"))
        try send(##"{"op":"put","name":"Crate","mesh":"Block","material":"Box"}"##)

        // A fresh session replays the strokes, or reads the cache, to the same bytes.
        let bytes = try Data(contentsOf: folder.appendingPathComponent("color.png"))
        session = try AgentSession(workspace: root)
        try send(##"{"op":"generateForm","name":"Block","form":{"kind":"box","size":[1,1,1],"round":0.05},"resolution":24,"unwrap":true}"##)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("paint.cache"))
        try send(##"{"op":"flattenPaint","name":"Box"}"##)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("color.png")), bytes)

        // Flattening a layer stores its pixels and keeps the maps.
        let stored = try send(##"{"op":"flattenPaint","name":"Box","layers":["marks"]}"##)
        XCTAssertEqual(try stored.at("/layers/1/pixels"), .string("layers/marks.tiles"))
        XCTAssertNil(try document().layer("marks")?.strokes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("layers/marks.tiles").path))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("color.png")), bytes)
        // Strokes still go on top of stored pixels.
        try send(stroke)
        XCTAssertEqual(try document().layer("marks")?.strokes?.count, 1)
    }

    func testLayerEditsAndInfo() throws {
        try send(make)
        try send(stroke)
        try send(##"{"op":"paintSurface","name":"Box","add":[{"name":"grime","kind":"group","opacity":0.5,"layers":[{"name":"soot","kind":"fill","fill":{"values":{"color":"#202020"}}}]}]}"##)
        try send(##"{"op":"paintSurface","name":"Box","move":[{"layer":"marks","index":0,"group":"grime"}]}"##)
        var info = try send(##"{"op":"paintInfo","name":"Box"}"##)
        XCTAssertEqual(try info.at("/layers/1/name"), .string("grime"))
        XCTAssertEqual(try info.at("/layers/1/layers/0/name"), .string("marks"))
        XCTAssertEqual(try info.at("/layers/1/layers/0/strokes"), .integer(1))
        XCTAssertEqual(try info.at("/layers/1/layers/1/fill"), .string("values color, by uv"))
        // Replacing keeps the strokes the new definition leaves out.
        try send(##"{"op":"paintSurface","name":"Box","replace":[{"name":"marks","kind":"paint","opacity":0.5,"blend":"multiply"}]}"##)
        info = try send(##"{"op":"paintSurface","name":"Box","remove":["wear"]}"##)
        XCTAssertEqual(try info.at("/layers/0/layers/0/strokes"), .integer(1))
        XCTAssertEqual(try info.at("/layers/0/layers/0/blend"), .string("multiply"))
        XCTAssertEqual(try document().allLayers.map(\.name), ["grime", "marks", "soot"])
        let preview = try send(##"{"op":"paintSurface","name":"Box","remove":["grime"],"previewOnly":true}"##)
        XCTAssertEqual(try preview.at("/layers"), .array([]))
        XCTAssertEqual(try document().allLayers.count, 3)
    }

    func testFailuresNameTheLayerAndChangeNothing() throws {
        XCTAssertTrue(try message(##"{"op":"paintSurface","name":"Box"}"##).contains("Give source"))
        try send(make)
        let before = try Data(contentsOf: folder.appendingPathComponent("paint.json"))
        XCTAssertTrue(try message(##"{"op":"paintSurface","name":"Box","width":512}"##).contains("fixed"))
        XCTAssertTrue(try message(##"{"op":"paintSurface","name":"Box","add":[{"name":"rust","kind":"fill","fill":{"material":"Nothing"}}]}"##).contains("layer rust"))
        XCTAssertTrue(try message(##"{"op":"paintSurface","name":"Box","add":[{"name":"rust","kind":"fill","fill":{"values":{"roughness":3}}}]}"##).contains("layer rust: roughness"))
        XCTAssertTrue(try message(##"{"op":"paintStrokes","name":"Box","layer":"wear","strokes":[{"path":{"points":[[0,0,0.5]]},"brush":{"radius":0.05}}]}"##).contains("layer wear is a fill layer"))
        XCTAssertTrue(try message(##"{"op":"paintStrokes","name":"Box","layer":"marks","strokes":[{"path":{"points":[[0,0,0.5]]},"brush":{"radius":0.05},"values":{"metallic":2}}]}"##).contains("layer marks stroke 0"))
        XCTAssertTrue(try message(##"{"op":"paintStrokes","name":"Box","layer":"marks","strokes":[{"path":{"pixels":[[0.5,0.5]]},"brush":{"radius":0.05},"values":{"color":"#ffffff"}}]}"##).contains("needs its view"))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("paint.json")), before)
        // A mask stroke on a fill layer is fine, and previewOnly lays paths without painting.
        let preview = try send(##"{"op":"paintStrokes","name":"Box","layer":"wear","mask":true,"previewOnly":true,"preview":{"yaw":0,"pitch":0},"strokes":[{"path":{"pixels":[[0.5,0.5],[0.6,0.5]]},"brush":{"radius":0.05},"tool":"erase"}]}"##)
        XCTAssertEqual(try preview.at("/strokesAdded"), .integer(1))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("paint.json")), before)
        try send(##"{"op":"paintStrokes","name":"Box","layer":"wear","mask":true,"preview":{"yaw":0,"pitch":0},"strokes":[{"path":{"pixels":[[0.5,0.5],[0.6,0.5]]},"brush":{"radius":0.05},"tool":"erase"}]}"##)
        XCTAssertEqual(try document().layer("wear")?.mask?.strokes?.count, 1)
        XCTAssertTrue(try message(##"{"op":"paintInfo","name":"Nothing"}"##).contains("No paint document named Nothing"))
    }

    func testBoxBlendRoundTripAndValidation() throws {
        try send(##"{"op":"paintSurface","name":"Box","source":"Block","width":256,"layers":[{"name":"coat","kind":"fill","fill":{"values":{"color":"#886644"},"projection":"box","blend":0.25}}]}"##)
        let saved = try Data(contentsOf: folder.appendingPathComponent("paint.json"))
        XCTAssertTrue(String(decoding: saved, as: UTF8.self).contains("\"blend\""))
        XCTAssertEqual(try document().layer("coat")?.fill?.blend, 0.25)

        // Invalid range or non-box projection is refused without altering paint.json.
        XCTAssertTrue(try message(##"{"op":"paintSurface","name":"Box","replace":[{"name":"coat","kind":"fill","fill":{"values":{"color":"#886644"},"projection":"box","blend":0.8}}]}"##).contains("0...0.5"))
        XCTAssertTrue(try message(##"{"op":"paintSurface","name":"Box","replace":[{"name":"coat","kind":"fill","fill":{"values":{"color":"#886644"},"projection":"uv","blend":0.2}}]}"##).contains("box projection"))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("paint.json")), saved)

        // Omitting blend omits the key from saved paint.json.
        try send(##"{"op":"paintSurface","name":"Box","replace":[{"name":"coat","kind":"fill","fill":{"values":{"color":"#886644"},"projection":"box"}}]}"##)
        let plain = try String(contentsOf: folder.appendingPathComponent("paint.json"), encoding: .utf8)
        XCTAssertFalse(plain.contains("\"blend\""), plain)
        XCTAssertNil(try document().layer("coat")?.fill?.blend)
    }
}

final class PaintDraftTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var folder: URL { root.appendingPathComponent("Dock/Art/Textures/Box") }
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try send(##"{"op":"createProject","path":"Dock","folders":{"models":"Art/Models","textures":"Art/Textures"}}"##)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    func testAWorkerPaintsInADraftAndTheDocumentMergesWithItsMaps() throws {
        try send(##"{"op":"planWork","tasks":[{"task":"paint","title":"Paint the box","scopes":["/assets/Box*","/assets/Block"]}]}"##)
        try send(##"{"op":"claimWork","worker":"painter","task":"paint"}"##)
        try send(##"{"op":"stageWork","task":"paint","worker":"painter","revision":1,"submit":true,"commands":[{"op":"generateForm","name":"Block","form":{"kind":"box","size":[1,1,1]},"resolution":12,"unwrap":true},{"op":"paintSurface","name":"Box","source":"Block","width":256,"base":{"color":"#808080"},"layers":[{"name":"marks","kind":"paint"}]},{"op":"paintStrokes","name":"Box","layer":"marks","strokes":[{"path":{"points":[[-0.3,0.2,0.5],[0.3,0.2,0.5]]},"brush":{"radius":0.05},"values":{"color":"#ff0000"}}]},{"op":"flattenPaint","name":"Box","layers":["marks"]}]}"##)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertNil(session.game.texture("Box/color"))
        try send(##"{"op":"mergeWork","task":"paint","revision":2}"##)
        for file in ["paint.json", "paint.cache", "color.png", "normal.png", "orm.png", "layers/marks.tiles"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path), file)
        }
        let reopened = try AgentSession(workspace: root, project: "Dock")
        XCTAssertNotNil(reopened.game.texture("Box/color"))
        let document = try SurfacePaint.decode(Data(contentsOf: folder.appendingPathComponent("paint.json")))
        XCTAssertEqual(document.layer("marks")?.pixels, "layers/marks.tiles")
    }
}
