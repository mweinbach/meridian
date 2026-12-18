import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// `previewAsset` with modeling views, sheets of views and a grid.
final class ModelingPreviewTests: XCTestCase {
    private var root: URL!
    private var session: AgentSession!
    private var frames: [HDRFrame] = []
    /// Each frame as it is shown: sRGB bytes, four a pixel.
    private var displayed: [[UInt8]] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        session.onRender = { [unowned self] frame, settings, _ in
            frames.append(frame)
            displayed.append(frame.rgba8(settings: settings))
        }
        try call(#"{"op":"shape","name":"cone","kind":"cone","radius":0.4,"height":1,"segments":24}"#)
    }

    override func tearDownWithError() throws {
        session = nil
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func call(_ line: String, file: StaticString = #filePath, line number: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(line.utf8))
        XCTAssertTrue(reply.ok, String(decoding: reply.response.prefix(600), as: UTF8.self), file: file, line: number)
        return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: reply.response).at("/result"), file: file, line: number)
    }

    private func refusal(_ line: String, file: StaticString = #filePath, line number: UInt = #line) throws -> String {
        let reply = try session.execute(Data(line.utf8))
        XCTAssertFalse(reply.ok, "accepted \(line)", file: file, line: number)
        guard case .string(let message) = try JSONDecoder().decode(JSON.self, from: reply.response).at("/error/message") else { return "" }
        return message
    }

    /// The shown colour of a pixel, each channel 0...1.
    private func colour(_ bytes: [UInt8], _ pixel: Int) -> V3 {
        V3(Float(bytes[pixel * 4]), Float(bytes[pixel * 4 + 1]), Float(bytes[pixel * 4 + 2])) / 255
    }

    private func tone(_ bytes: [UInt8], _ pixel: Int) -> Float {
        let c = colour(bytes, pixel)
        return 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
    }

    private func pictures(_ reply: JSON) throws -> [PreviewPicture] {
        try JSONDecoder().decode([PreviewPicture].self, from: JSONEncoder().encode(XCTUnwrap(reply.at("/pictures"))))
    }

    func testAPreviewWithEveryFieldAtItsDefaultIsThePlainPreview() throws {
        let plain = try call(#"{"op":"previewAsset","name":"cone","width":160,"height":120}"#)
        let spelled = try call(#"""
        {"op":"previewAsset","name":"cone","width":160,"height":120,"shading":"scene","cavity":0,"wireframe":false,"flat":false,"grid":false}
        """#)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0].pixels, frames[1].pixels)
        XCTAssertEqual(try plain.at("/fingerprint"), try spelled.at("/fingerprint"))
        // One picture fills the image, and its view aims a ray at what a pixel shows.
        let shown = try pictures(plain)
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(shown[0].name, "view")
        XCTAssertEqual(shown[0].rect, [0, 0, 160, 120])
        XCTAssertEqual(shown[0].view.yaw, 0.26)
        XCTAssertEqual(shown[0].view.pitch, -0.065)
        XCTAssertEqual(shown[0].view.size, 1.1190304, accuracy: 1e-5)
        XCTAssertEqual([shown[0].view.width, shown[0].view.height], [160, 120])
        let again = try call(#"{"op":"previewAsset","name":"cone","width":160,"height":120}"#)
        XCTAssertEqual(try again.at("/fingerprint"), try plain.at("/fingerprint"))
    }

    func testEachShadingDrawsItsOwnPictureOfTheSameObject() throws {
        var seen = [String: [V3]](), bytes = [String: [UInt8]]()
        for fields in [#""shading":"scene""#, #""shading":"clay""#, #""shading":"matcap""#, #""matcap":"redWax""#, #""matcap":"zebra""#,
                       #""shading":"normals""#, #""shading":"uvCheck""#, #""shading":"clay","wireframe":true"#,
                       #""shading":"clay","flat":true"#, #""shading":"clay","cavity":1.5"#, #""wireframe":true"#] {
            (frames, displayed) = ([], [])
            try call(#"{"op":"previewAsset","name":"cone","width":128,"height":128,\#(fields)}"#)
            seen[fields] = try XCTUnwrap(frames.first).pixels
            bytes[fields] = displayed[0]
        }
        XCTAssertEqual(Set(seen.values).count, seen.count)
        // The backdrop is the same in each: a modeling view changes the object alone.
        for pixels in seen.values { XCTAssertEqual(pixels[2 * 128 + 2], seen[#""shading":"scene""#]![2 * 128 + 2]) }
        // Clay is grey whatever the object's material; red wax is red.
        let middle = 70 * 128 + 64
        let clay = colour(bytes[#""shading":"clay""#]!, middle), wax = colour(bytes[#""matcap":"redWax""#]!, middle)
        XCTAssertEqual(clay.x, clay.z, accuracy: 0.06)
        XCTAssertGreaterThan(wax.x, wax.z + 0.2)
        // And the same grey at any exposure.
        displayed = []
        try call(#"{"op":"previewAsset","name":"cone","width":128,"height":128,"shading":"clay","exposure":1.5}"#)
        XCTAssertEqual(colour(displayed[0], middle).x, clay.x, accuracy: 0.02)
    }

    func testFieldsOutsideTheirRangeAreRefusedWithWhatIsAllowed() throws {
        func refused(_ fields: String, _ message: String, line: UInt = #line) throws {
            XCTAssertEqual(try refusal(#"{"op":"previewAsset","name":"cone","width":200,"height":200,\#(fields)}"#), message, line: line)
        }
        try refused(#""shading":"glossy""#, "Unknown shading glossy: shading must be one of scene, clay, matcap, normals, uvCheck, not glossy")
        try refused(#""matcap":"gold""#, "Unknown matcap gold: matcap must be one of clay, redWax, pearl, darkMetal, chrome, zebra, not gold")
        try refused(#""shading":"clay","matcap":"chrome""#, "matcap chooses the look of shading matcap; leave it out with shading clay")
        try refused(#""cavity":2.5"#, "cavity must be 0...2, not 2.5")
        try refused(#""cavity":-1"#, "cavity must be 0...2, not -1.0")
        let sides = "front, back, left, right, top, bottom, threeQuarter"
        try refused(#""views":[]"#, "views names 1...7 sides once each: \(sides)")
        try refused(#""views":["front","front"]"#, "views names 1...7 sides once each: \(sides)")
        try refused(#""views":["front","under"]"#, "Unknown view under: views takes any of \(sides)")
        try refused(#""views":["front"],"yaw":1"#, "views chooses where each picture looks from; leave out yaw and pitch")
        XCTAssertEqual(try refusal(#"{"op":"previewAsset","name":"cone","width":90,"height":90,"views":["front","back","top","left"]}"#),
                       "4 pictures need at least 48 pixels each way; 90 x 90 is too small")
        XCTAssertTrue(frames.isEmpty)
    }

    func testASheetOfViewsSaysWhereEachPictureIsAndWhereItLooksFrom() throws {
        let reply = try call(#"""
        {"op":"previewAsset","name":"cone","width":640,"height":640,"shading":"clay","grid":true,"png":"sheet.png",
         "views":["front","back","left","right","top","bottom","threeQuarter"]}
        """#)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("sheet.png").path))
        let shown = try pictures(reply)
        XCTAssertEqual(shown.map(\.name), ["front", "back", "left", "right", "top", "bottom", "threeQuarter"])
        XCTAssertEqual(shown.map(\.rect), try PreviewSheet.cells(7, width: 640, height: 640).map(\.rect))
        let image = try XCTUnwrap(frames.first), sheet = displayed[0]
        XCTAssertEqual([image.width, image.height], [640, 640])
        for picture in shown {
            XCTAssertEqual([picture.view.width, picture.view.height], [picture.rect[2], picture.rect[3]])
            XCTAssertEqual(picture.view.size, sqrtf(0.8 * 0.8 * 2 + 1), accuracy: 1e-4)
            let side = try XCTUnwrap(InspectionSide(rawValue: picture.name))
            XCTAssertEqual(picture.view.yaw, side.angles.yaw)
            XCTAssertEqual(picture.view.pitch, side.angles.pitch)
        }
        // A pixel of the whole image, turned into a ray by its picture's view, meets the object where the pixel shows it:
        // the middle of the top view looks straight down the cone's axis at its tip.
        let top = shown[4]
        let pixel = V2(Float(top.rect[0]) + Float(top.rect[2]) / 2, Float(top.rect[1]) + Float(top.rect[3]) / 2)
        let ray = top.view.ray(through: top.place(ofPixel: pixel))
        XCTAssertEqual(ray.direction.y, -1, accuracy: 1e-4)
        XCTAssertEqual(ray.origin.x, 0, accuracy: 1e-4)
        XCTAssertGreaterThan(ray.origin.y, 1)
        // From the front the cone is a triangle: object at the middle, backdrop above its tip to either side.
        let front = shown[0]
        func lit(_ picture: PreviewPicture, _ u: Float, _ v: Float) -> Float {
            let x = picture.rect[0] + Int(u * Float(picture.rect[2])), y = picture.rect[1] + Int(v * Float(picture.rect[3]))
            return tone(sheet, y * 640 + x)
        }
        // The sample places keep clear of the grid's tenths.
        let wall = lit(front, 0.04, 0.47)
        XCTAssertGreaterThan(lit(front, 0.52, 0.56), wall + 0.1)
        XCTAssertEqual(lit(front, 0.33, 0.27), wall, accuracy: 0.03)
        XCTAssertEqual(lit(front, 0.67, 0.27), wall, accuracy: 0.03)
        // From above it is a disc.
        XCTAssertGreaterThan(lit(top, 0.52, 0.36), wall + 0.1)
        XCTAssertGreaterThan(lit(top, 0.36, 0.52), wall + 0.1)
        XCTAssertEqual(lit(top, 0.27, 0.27), lit(top, 0.04, 0.47), accuracy: 0.03)
        // The gap between pictures is darker than any backdrop.
        XCTAssertLessThan(tone(sheet, 100 * 640 + 213), wall - 0.1)
        // Without a grid or a name nothing is written over a picture: one view on a sheet is the preview from that side.
        frames = []
        try call(#"{"op":"previewAsset","name":"cone","width":200,"height":200,"views":["top"]}"#)
        try call(#"{"op":"previewAsset","name":"cone","width":200,"height":200,"views":["top"],"grid":true}"#)
        let unlike = frames[0].pixels.indices.filter { frames[0].pixels[$0] != frames[1].pixels[$0] }.count
        XCTAssertTrue((500...9000).contains(unlike), "\(unlike) pixels carry the grid")
    }

    func testATextureTakesAGridAndRefusesAViewOfGeometry() throws {
        try call(#"{"op":"createProject","path":"Studio","remember":false}"#)
        try call(#"""
        {"op":"paintTexture","name":"Print","width":64,"height":64,
         "layers":[{"shape":"rectangle","points":[[0,0],[1,1]],"color":[0.25,0.1,0.02]}]}
        """#)
        frames = []
        let plain = try call(#"{"op":"previewAsset","name":"Print","width":100,"height":100}"#)
        XCTAssertNil(try plain.at("/pictures"))
        try call(#"{"op":"previewAsset","name":"Print","width":100,"height":100,"grid":true}"#)
        XCTAssertEqual(frames[1].pixels[57 * 100 + 35], frames[0].pixels[57 * 100 + 35])
        XCTAssertNotEqual(frames[1].pixels[57 * 100 + 30], frames[0].pixels[57 * 100 + 30])
        XCTAssertNotEqual(frames[1].pixels[50 * 100 + 44], frames[0].pixels[50 * 100 + 44])
        for fields in [#""shading":"clay""#, #""wireframe":true"#, #""views":["front"]"#, #""cavity":1"#] {
            XCTAssertEqual(try refusal(#"{"op":"previewAsset","name":"Print",\#(fields)}"#),
                           "shading, matcap, cavity, wireframe, flat and views draw geometry; Print is a texture")
        }
    }

    func testTheToolSchemaNamesEveryChoice() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        func fields(_ name: String) throws -> JSON {
            try XCTUnwrap(XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }).at("/inputSchema/properties"))
        }
        let preview = try fields("previewAsset")
        func strings(_ names: [String]) -> JSON { .array(names.map(JSON.string)) }
        XCTAssertEqual(try preview.at("/shading/enum"), strings(["scene", "clay", "matcap", "normals", "uvCheck"]))
        XCTAssertEqual(try preview.at("/matcap/enum"), strings(["clay", "redWax", "pearl", "darkMetal", "chrome", "zebra"]))
        XCTAssertEqual(try preview.at("/cavity/type"), .string("number"))
        XCTAssertEqual(try preview.at("/cavity/minimum")?.number, 0)
        XCTAssertEqual(try preview.at("/cavity/maximum")?.number, 2)
        for name in ["wireframe", "flat", "grid"] { XCTAssertEqual(try preview.at("/\(name)/type"), .string("boolean")) }
        XCTAssertEqual(try preview.at("/views/type"), .string("array"))
        XCTAssertEqual(try preview.at("/views/items/enum"),
                       strings(["front", "back", "left", "right", "top", "bottom", "threeQuarter"]))
        XCTAssertEqual(try preview.at("/views/maxItems"), .integer(7))
        XCTAssertEqual(try preview.at("/views/uniqueItems"), .bool(true))
        // The fields belong to previewAsset alone.
        XCTAssertNil(try fields("render").at("/shading"))
        XCTAssertNil(try fields("render").at("/views"))
    }
}
