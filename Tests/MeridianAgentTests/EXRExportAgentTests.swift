import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class EXRExportAgentTests: XCTestCase {
    func testAuthorCountsAndSamplesThroughTheCommandSession() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        let request = #"{"op":"writeDeepEXR","path":"cloud.exr","width":2,"height":1,"sampleCounts":[0,2],"channels":{"Z":[1,4],"A":[0.5,0.25]},"half":["A"],"tiled":true}"#
        let reply = try session.execute(Data(request.utf8))
        XCTAssertTrue(reply.ok, String(decoding: reply.response, as: UTF8.self))
        let url = root.appendingPathComponent("cloud.exr")
        let data = try Data(contentsOf: url)
        let part = try XCTUnwrap(OpenEXR.read(data).first)
        XCTAssertEqual(part.sampleCounts, [0, 2])
        XCTAssertEqual(part.channels["Z"], [1, 4])
        XCTAssertEqual(part.channels["A"], [0.5, 0.25])
        XCTAssertEqual(part.half, ["A"])
        XCTAssertEqual(part.tiles, EXRTileSize())
        XCTAssertThrowsError(try ImageLayers(exr: data))
        for bad in [request.replacingOccurrences(of: "[0,2]", with: "[0,1]"),
                    request.replacingOccurrences(of: "[0,2]", with: "[-1,3]"),
                    request.replacingOccurrences(of: "[1,4]", with: "[1,6]"),
                    request.replacingOccurrences(of: "cloud.exr", with: "cloud.png")] {
            XCTAssertFalse(try session.execute(Data(bad.utf8)).ok)
        }
        XCTAssertEqual(try Data(contentsOf: url), data)
    }
}
