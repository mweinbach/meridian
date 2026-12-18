import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// The loop an agent works in: look at a sheet of views, point at a place in
/// one of its pictures, paint there, look again with the painted set on the
/// model, and find the mark where it pointed.
final class PreviewMaterialTests: XCTestCase {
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

    func testPaintAimedAtAPictureOfASheetShowsThereOnTheNextSheet() throws {
        try call(##"{"op":"generateForm","name":"Block","form":{"kind":"box","size":[1,0.8,0.6],"round":0.04},"resolution":24,"unwrap":true}"##)
        try call(##"{"op":"paintSurface","name":"Skin","source":"Block","width":1024,"base":{"color":"#808080","roughness":0.8},"layers":[{"name":"marks","kind":"paint"}]}"##)
        let views = ##"["front","right","top","threeQuarter"]"##
        let first = try call(##"{"op":"previewAsset","name":"Block","views":\##(views),"width":800,"height":800,"shading":"clay","grid":true}"##)
        let pictures = try JSONDecoder().decode([PreviewPicture].self, from: JSONEncoder().encode(XCTUnwrap(first.at("/pictures"))))
        XCTAssertEqual(pictures.map(\.name), ["front", "right", "top", "threeQuarter"])
        // Where the agent points in each picture, as a share of that picture, and the colour it paints there.
        let aims: [(name: String, place: V2, colour: String)] = [
            ("front", V2(0.42, 0.46), "#ff0000"), ("right", V2(0.45, 0.55), "#00ff00"),
            ("top", V2(0.56, 0.47), "#0000ff"), ("threeQuarter", V2(0.47, 0.42), "#ff00ff"),
        ]
        var strokes: [String] = []
        for aim in aims {
            let picture = try XCTUnwrap(pictures.first { $0.name == aim.name })
            let view = String(decoding: try JSONEncoder().encode(picture.view), as: UTF8.self)
            strokes.append(##"{"path":{"pixels":[[\##(aim.place.x),\##(aim.place.y)]],"view":\##(view)},"brush":{"radius":0.035,"strength":1,"hardness":0.9},"values":{"color":"\##(aim.colour)"}}"##)
        }
        try call(##"{"op":"paintStrokes","name":"Skin","layer":"marks","strokes":[\##(strokes.joined(separator: ","))]}"##)
        try call(##"{"op":"flattenPaint","name":"Skin"}"##)
        shown.removeAll()
        let second = try call(##"{"op":"previewAsset","name":"Block","material":"Skin","views":\##(views),"width":800,"height":800}"##)
        let after = try JSONDecoder().decode([PreviewPicture].self, from: JSONEncoder().encode(XCTUnwrap(second.at("/pictures"))))
        XCTAssertEqual(after, pictures, "the same request gives the same views")
        let image = try XCTUnwrap(shown.last)
        XCTAssertEqual([image.width, image.height], [800, 800])
        func matches(_ r: Int, _ g: Int, _ b: Int, _ colour: String) -> Bool {
            switch colour {
            case "#ff0000": return r > 90 && r * 2 > g * 3 && r * 2 > b * 3
            case "#00ff00": return g > 90 && g * 2 > r * 3 && g * 2 > b * 3
            case "#0000ff": return b > 90 && b * 2 > r * 3 && b * 2 > g * 3
            default: return r > 90 && b > 90 && r * 2 > g * 3 && b * 2 > g * 3
            }
        }
        for aim in aims {
            let picture = try XCTUnwrap(after.first { $0.name == aim.name }), rect = picture.rect
            var sum = V2.zero, count = 0
            for y in rect[1]..<rect[1] + rect[3] {
                for x in rect[0]..<rect[0] + rect[2] {
                    let at = (y * image.width + x) * 4
                    if matches(Int(image.bytes[at]), Int(image.bytes[at + 1]), Int(image.bytes[at + 2]), aim.colour) {
                        sum += V2(Float(x) + 0.5, Float(y) + 0.5)
                        count += 1
                    }
                }
            }
            XCTAssertGreaterThan(count, 30, "\(aim.name): the mark shows in its own picture")
            guard count > 0 else { continue }
            let found = (sum / Float(count) - V2(Float(rect[0]), Float(rect[1]))) / V2(Float(rect[2]), Float(rect[3]))
            XCTAssertEqual(found.x, aim.place.x, accuracy: 0.012, aim.name)
            XCTAssertEqual(found.y, aim.place.y, accuracy: 0.012, aim.name)
            // The picture's own arithmetic agrees with the cell.
            let place = picture.place(ofPixel: V2(Float(rect[0]) + aim.place.x * Float(rect[2]), Float(rect[1]) + aim.place.y * Float(rect[3])))
            XCTAssertEqual(place.x, aim.place.x, accuracy: 1e-4)
            XCTAssertEqual(place.y, aim.place.y, accuracy: 1e-4)
        }
        // A set that does not exist, or a material on a texture, is refused.
        for (bad, expected) in [(##"{"op":"previewAsset","name":"Block","material":"Nothing"}"##, "No material set named Nothing"),
                                (##"{"op":"previewAsset","name":"Skin/color","material":"Skin"}"##, "material dresses a mesh or model"),
                                (##"{"op":"previewAsset","name":"Skin","material":"Skin"}"##, "material dresses a mesh or model")] {
            let reply = try session.execute(Data(bad.utf8))
            XCTAssertFalse(reply.ok, bad)
            XCTAssertTrue(String(decoding: reply.response, as: UTF8.self).contains(expected), String(decoding: reply.response.prefix(300), as: UTF8.self))
        }
    }
}
