import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Paint operations answer with a picture of the document as it is, and
/// take pixel paths read off a whole sheet of pictures.
final class PaintShowTests: XCTestCase {
    private var root: URL!
    private var session: AgentSession!
    private var shown: [(bytes: [UInt8], width: Int, height: Int)] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        session.onRender = { [unowned self] frame, settings, _ in
            shown.append((frame.rgba8(settings: settings), settings.width, settings.height))
        }
        try call(##"{"op":"generateForm","name":"Block","form":{"kind":"box","size":[1,1,1],"round":0.03},"resolution":24,"unwrap":true}"##)
        try call(##"{"op":"paintSurface","name":"Skin","source":"Block","width":512,"base":{"color":"#808080","roughness":0.8},"layers":[{"name":"marks","kind":"paint"}]}"##)
    }

    override func tearDownWithError() throws {
        session = nil
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func call(_ line: String, file: StaticString = #filePath, line number: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(line.utf8))
        XCTAssertTrue(reply.ok, String(decoding: reply.response.prefix(700), as: UTF8.self), file: file, line: number)
        return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: reply.response).at("/result"), file: file, line: number)
    }

    private func refused(_ line: String, file: StaticString = #filePath, line number: UInt = #line) throws -> String {
        let reply = try session.execute(Data(line.utf8))
        XCTAssertFalse(reply.ok, file: file, line: number)
        return String(decoding: reply.response, as: UTF8.self)
    }

    private func pictures(_ result: JSON) throws -> [PreviewPicture] {
        try JSONDecoder().decode([PreviewPicture].self, from: JSONEncoder().encode(XCTUnwrap(result.at("/pictures"))))
    }

    private var document: SurfacePaint {
        get throws { try SurfacePaint.decode(Data(contentsOf: root.appendingPathComponent("@textures/Skin/paint.json"))) }
    }

    func testShowAnswersWithPicturesOfTheDocumentAsItIs() throws {
        let views = ##"{"views":["front","right"],"width":400,"height":200}"##
        let result = try call(##"{"op":"paintStrokes","name":"Skin","layer":"marks","strokes":[{"path":{"points":[[-0.3,0,0.5],[0.3,0,0.5]]},"brush":{"radius":0.08,"strength":1},"values":{"color":"#ff0000"}}],"show":\##(views)}"##)
        XCTAssertEqual(try result.at("/shown"), .string("material"))
        let sheet = try pictures(result)
        XCTAssertEqual(sheet.map(\.name), ["front", "right"])
        let image = try XCTUnwrap(shown.last)
        XCTAssertEqual([image.width, image.height], [400, 200])
        // The stroke is red in the front picture, though nothing was flattened.
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("@textures/Skin/color.png").path))
        let front = sheet[0]
        func pixel(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
            let i = (y * image.width + x) * 4
            return SIMD4(image.bytes[i], image.bytes[i + 1], image.bytes[i + 2], image.bytes[i + 3])
        }
        var red = 0
        for y in front.rect[1]..<(front.rect[1] + front.rect[3]) {
            for x in front.rect[0]..<(front.rect[0] + front.rect[2]) {
                let p = pixel(x, y)
                if p.x > 120, Int(p.x) > 3 * Int(p.y), Int(p.x) > 3 * Int(p.z) { red += 1 }
            }
        }
        XCTAssertGreaterThan(red, 200, "the stroke shows in the front picture")

        // One channel shown flat: roughness 0.8 everywhere is a light grey.
        shown.removeAll()
        let flat = try call(##"{"op":"paintSurface","name":"Skin","show":{"views":["front"],"width":200,"height":200,"channel":"roughness"}}"##)
        XCTAssertEqual(try flat.at("/shown"), .string("roughness"))
        let grey = try XCTUnwrap(shown.last)
        let middle = (100 * 200 + 100) * 4
        XCTAssertEqual(Int(grey.bytes[middle]), Int(grey.bytes[middle + 1]), accuracy: 2)
        XCTAssertGreaterThan(grey.bytes[middle], 150)

        // A bad view field or channel is refused, and nothing is painted.
        let before = try document
        XCTAssertTrue(try refused(##"{"op":"paintStrokes","name":"Skin","layer":"marks","strokes":[{"path":{"points":[[0,0,0.5]]},"brush":{"radius":0.05},"values":{"color":"#00ff00"}}],"show":{"channel":"shine"}}"##).contains("channel"))
        XCTAssertTrue(try refused(##"{"op":"paintSurface","name":"Skin","show":{"material":"Skin"}}"##).contains("material"))
        XCTAssertEqual(try document, before)
    }

    func testPixelPathsReadOffASheet() throws {
        let sheetReply = try call(##"{"op":"previewAsset","name":"Block","views":["front","right","top","threeQuarter"],"width":800,"height":800,"shading":"clay"}"##)
        let sheet = try pictures(sheetReply)
        let sheetJSON = String(decoding: try JSONEncoder().encode(sheet), as: UTF8.self)
        func middle(_ name: String) throws -> V2 {
            let p = try XCTUnwrap(sheet.first { $0.name == name })
            return V2(Float(p.rect[0]) + Float(p.rect[2]) * 0.5, Float(p.rect[1]) + Float(p.rect[3]) * 0.5)
        }
        let front = try middle("front"), right = try middle("right")
        // Pixels of the whole image: the first pixel picks the picture.
        try call(##"{"op":"paintStrokes","name":"Skin","layer":"marks","strokes":[{"path":{"pixels":[[\##(front.x),\##(front.y)],[\##(front.x + 20),\##(front.y)]],"sheet":\##(sheetJSON)},"brush":{"radius":0.05,"strength":1},"values":{"color":"#ff0000"}}]}"##)
        // A top-level sheet serves every pixel path, and picture names one.
        try call(##"{"op":"paintStrokes","name":"Skin","layer":"marks","sheet":\##(sheetJSON),"strokes":[{"path":{"pixels":[[\##(right.x),\##(right.y)]],"picture":"right"},"brush":{"radius":0.05,"strength":1},"values":{"color":"#00ff00"}}]}"##)
        let strokes = try XCTUnwrap(try document.layer("marks")?.strokes)
        XCTAssertEqual(strokes.count, 2)
        let onFront = try XCTUnwrap(strokes[0].brush.samples.first).position, onRight = try XCTUnwrap(strokes[1].brush.samples.first).position
        XCTAssertEqual(onFront.z, 0.5, accuracy: 0.02, "the middle of the front picture is the front face: \(onFront)")
        XCTAssertEqual(onRight.x, 0.5, accuracy: 0.02, "the middle of the right picture is the right face: \(onRight)")
        // A pixel outside every picture, and a picture that is not on the sheet, are refused.
        XCTAssertTrue(try refused(##"{"op":"paintStrokes","name":"Skin","layer":"marks","strokes":[{"path":{"pixels":[[5000,5000]],"sheet":\##(sheetJSON)},"brush":{"radius":0.05},"values":{"color":"#0000ff"}}]}"##).contains("picture"))
        XCTAssertTrue(try refused(##"{"op":"paintStrokes","name":"Skin","layer":"marks","strokes":[{"path":{"pixels":[[1,1]],"sheet":\##(sheetJSON),"picture":"left"},"brush":{"radius":0.05},"values":{"color":"#0000ff"}}]}"##).contains("left"))
        XCTAssertEqual(try document.layer("marks")?.strokes?.count, 2)
    }

    func testPenSamplesAreLaidAsGiven() throws {
        let samples = (0..<40).map { i -> String in
            let x = -0.3 + 0.015 * Float(i)
            return ##"{"position":[\##(x),0.1,0.5],"normal":[0,0,1],"pressure":\##(0.3 + Float(i) / 80)}"##
        }
        try call(##"{"op":"paintStrokes","name":"Skin","layer":"marks","strokes":[{"brush":{"radius":0.04,"strength":0.7,"pressureRadius":0.5,"samples":[\##(samples.joined(separator: ","))]},"values":{"color":"#2040ff"}}]}"##)
        let stroke = try XCTUnwrap(try document.layer("marks")?.strokes?.first)
        XCTAssertEqual(stroke.brush.samples.count, 40, "no resampling")
        XCTAssertEqual(stroke.brush.samples[7].pressure, 0.3 + 7 / 80, accuracy: 1e-6)
        XCTAssertTrue(try refused(##"{"op":"paintStrokes","name":"Skin","layer":"marks","strokes":[{"brush":{"radius":0.04},"values":{"color":"#2040ff"}}]}"##).contains("samples"))
    }
}
