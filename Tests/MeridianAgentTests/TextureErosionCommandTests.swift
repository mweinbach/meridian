import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// An eroded height reaches agents through generateTexture: the height
/// displaces a plane and the flow, deposition and slope masks steer scatter.
final class TextureErosionCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    func testErodedMasksRegisterAndSteerScatter() throws {
        let graph = #"""
        {"op":"generateTexture","name":"Hill","size":96,"nodes":{"bumps":{"kind":"fractal","scale":3,"octaves":5},
         "dome":{"kind":"gradient","shape":"radial","radius":0.5},"land":{"kind":"multiply","a":"bumps","b":"dome"},
         "worn":{"kind":"erode","input":"land","iterations":15,"strength":2},
         "height":{"kind":"channel","input":"worn","channel":"r"},"flow":{"kind":"channel","input":"worn","channel":"g"},
         "laid":{"kind":"channel","input":"worn","channel":"b"},"steep":{"kind":"slope","input":"height","scale":0.1},
         "tone":{"kind":"ramp","input":"flow","stops":[[0,"#605040"],[1,"#203040"]]}},
         "outputs":{"color":"tone","height":"height","flow":"flow","deposition":"laid","slope":"steep"}}
        """#
        let made = try send(graph.replacingOccurrences(of: "\n", with: ""))
        for map in ["flow", "deposition", "slope", "height"] {
            XCTAssertEqual(try made.at("/assets/Hill~1\(map)/kind"), .string("height"), map)
            guard case .string(let path)? = try made.at("/assets/Hill~1\(map)/path") else { return XCTFail("no path for \(map)") }
            XCTAssertTrue(path.hasSuffix("/\(map).png"), path)
        }
        guard case .array(let seams)? = try made.at("/seams") else { return XCTFail("no seams in \(made)") }
        XCTAssertTrue(seams.contains { if case .string(let s) = $0 { s.contains("erosion") } else { false } })
        try send(#"{"op":"generateMesh","name":"Land","form":"plane","span":[8,8],"segments":96,"rings":96,"heightMap":"Hill/height","displacement":2,"midpoint":0}"#)
        try send(#"{"op":"put","name":"Ground","mesh":"Land","material":"Hill"}"#)
        try send(#"{"op":"generateForm","name":"Pebble","triangleBudget":800,"form":{"kind":"sphere","radius":0.1}}"#)
        let wet = try send(#"{"op":"scatter","name":"Wet","sources":["Pebble"],"surface":"Ground","count":40,"seed":2,"mask":"Hill/flow"}"#)
        let fans = try send(#"{"op":"scatter","name":"Fan","sources":["Pebble"],"surface":"Ground","count":40,"seed":2,"mask":"Hill/deposition"}"#)
        XCTAssertGreaterThan(try XCTUnwrap(wet.at("/placed")?.number), 0)
        XCTAssertGreaterThan(try XCTUnwrap(fans.at("/placed")?.number), 0)
        let bad = try send(#"{"op":"generateTexture","name":"Bad","size":64,"nodes":{"c":{"kind":"constant","value":[1,0,0]},"e":{"kind":"erode","input":"c"},"r":{"kind":"channel","input":"e","channel":"r"}},"outputs":{"height":"r"}}"#, ok: false)
        guard case .string(let message)? = try bad.at("/message") else { return XCTFail("no message") }
        XCTAssertTrue(message.contains("needs a single value"), message)
    }
}
