import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/ModelingViews.md and checks what the prose claims.
final class ModelingViewsDocTests: XCTestCase {
    func testWorkedExamplesRunAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/ModelingViews.md"), encoding: .utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var results: [JSON] = [], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, String(decoding: response.response, as: UTF8.self))
            results.append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        XCTAssertEqual(results.count, 9)

        // The cup: 2,112 quads, one closed shell with a handle, and a wall instead of a solid.
        let cup = results[1]
        XCTAssertEqual(try cup.at("/topology/faces"), .integer(2112))
        XCTAssertEqual(try cup.at("/topology/triangles"), .integer(4224))
        XCTAssertEqual(try cup.at("/topology/closed"), .bool(true))
        XCTAssertEqual(try cup.at("/topology/shells"), .integer(1))
        XCTAssertEqual(try cup.at("/topology/euler"), .integer(0))
        XCTAssertEqual(try cup.at("/topology/volume")?.number ?? 0, 0.00025472, accuracy: 1e-6)

        // One picture a preview, the whole image, with the view the reply quotes.
        var fingerprints = Set<String>()
        for (i, name) in [(2, "cup-clay.png"), (3, "cup-wire.png"), (4, "cup-uv.png"), (5, "cup-facets.png")] {
            let picture = try XCTUnwrap(results[i].at("/pictures/0"))
            XCTAssertEqual(count(try results[i].at("/pictures")), 1)
            XCTAssertEqual(try picture.at("/name"), .string("view"))
            XCTAssertEqual(try picture.at("/rect"), .array([0, 0, 480, 480].map(JSON.integer)))
            XCTAssertEqual(try picture.at("/view/yaw")?.number ?? 0, 0.6, accuracy: 1e-6)
            XCTAssertEqual(try picture.at("/view/pitch")?.number ?? 0, -0.5, accuracy: 1e-6)
            XCTAssertEqual(try picture.at("/view/size")?.number ?? 0, 0.15116245, accuracy: 1e-6)
            XCTAssertEqual(try picture.at("/view/zoom")?.number ?? 0, 0.8, accuracy: 1e-6)
            XCTAssertEqual(try picture.at("/view/target/0")?.number ?? 0, 0.026749995, accuracy: 1e-6)
            XCTAssertEqual(try pngSize(root.appendingPathComponent(name)), [480, 480])
            if case .string(let print)? = try results[i].at("/fingerprint") { fingerprints.insert(print) }
        }
        XCTAssertEqual(fingerprints.count, 4, "each view draws a different picture")

        // Seven sides in three columns of 318 pixels, all at one scale: the diagonal of the bounds.
        let sheet = results[6]
        let sides = ["front", "back", "left", "right", "top", "bottom", "threeQuarter"]
        XCTAssertEqual(count(try sheet.at("/pictures")), 7)
        for (i, side) in sides.enumerated() {
            XCTAssertEqual(try sheet.at("/pictures/\(i)/name"), .string(side))
            XCTAssertEqual(try sheet.at("/pictures/\(i)/rect"), .array([i % 3 * 321, i / 3 * 321, 318, 318].map(JSON.integer)))
            let size = try sheet.at("/pictures/\(i)/view/size")?.number ?? 0
            XCTAssertEqual(size, 0.18499255, accuracy: 1e-6)
            XCTAssertEqual(try sheet.at("/pictures/\(i)/view/target/0")?.number ?? 0, 0.026749995, accuracy: 1e-6)
        }
        XCTAssertEqual(try sheet.at("/pictures/4/rect"), .array([321, 321, 318, 318].map(JSON.integer)))
        XCTAssertEqual(try sheet.at("/pictures/4/view/pitch")?.number ?? 0, -Double.pi / 2, accuracy: 1e-6)
        XCTAssertEqual(try sheet.at("/pictures/5/view/pitch")?.number ?? 0, Double.pi / 2, accuracy: 1e-6)
        XCTAssertEqual(try sheet.at("/pictures/3/view/yaw")?.number ?? 0, -Double.pi / 2, accuracy: 1e-6)
        XCTAssertEqual(try pngSize(root.appendingPathComponent("cup-sheet.png")), [960, 960])

        // Four pictures two by two.
        let four = results[7]
        let rects = [[0, 0, 479, 319], [481, 0, 479, 319], [0, 321, 479, 319], [481, 321, 479, 319]]
        for (i, side) in ["front", "right", "top", "threeQuarter"].enumerated() {
            XCTAssertEqual(try four.at("/pictures/\(i)/name"), .string(side))
            XCTAssertEqual(try four.at("/pictures/\(i)/rect"), .array(rects[i].map(JSON.integer)))
        }
        XCTAssertEqual(try pngSize(root.appendingPathComponent("cup-four.png")), [960, 640])

        // Path-traced previewAsset example from the Path-traced viewport section.
        let traced = results[8]
        XCTAssertEqual(try traced.at("/renderer"), .string("CPU path tracing"))
        XCTAssertEqual(try traced.at("/samples"), .integer(4))
        XCTAssertEqual(try traced.at("/bounces"), .integer(2))
        XCTAssertEqual(try pngSize(root.appendingPathComponent("cup-pathtrace.png")), [120, 120])

        // The grid reads as places: 4.5 across and 6 down of the top picture is a ray straight down.
        let top = try JSONDecoder().decode(PreviewPicture.self, from: JSONEncoder().encode(try XCTUnwrap(sheet.at("/pictures/4"))))
        let place = top.place(ofPixel: V2(321 + 0.45 * 318, 321 + 0.6 * 318))
        XCTAssertEqual(place.x, 0.45, accuracy: 1e-5)
        XCTAssertEqual(place.y, 0.6, accuracy: 1e-5)
        let ray = top.view.ray(through: place)
        XCTAssertLessThan(ray.direction.y, -0.99)
        XCTAssertGreaterThan(ray.origin.y, 0.05)

        // The refusals the page quotes are the ones the operation gives.
        let refused = [
            #"{"op":"previewAsset","name":"cup","cavity":3}"#,
            #"{"op":"previewAsset","name":"cup","shading":"chalk"}"#,
            #"{"op":"previewAsset","name":"cup","views":["top"],"yaw":1}"#,
        ]
        for request in refused {
            let response = try session.execute(Data(request.utf8))
            XCTAssertFalse(response.ok, request)
            let reply = try JSONDecoder().decode(JSON.self, from: response.response)
            guard case .string(let message)? = try reply.at("/error/message") else { return XCTFail("no message for \(request)") }
            XCTAssertTrue(text.contains("`\(message)`"), "the page does not quote: \(message)")
        }
    }

    private func count(_ list: JSON?) -> Int {
        if case .array(let items)? = list { return items.count }
        return 0
    }

    /// The width and height a PNG file declares.
    private func pngSize(_ url: URL) throws -> [Int] {
        let data = try Data(contentsOf: url)
        guard data.count > 24, data.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]) else { return [] }
        func number(_ at: Int) -> Int { data[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
        return [number(16), number(20)]
    }
}
