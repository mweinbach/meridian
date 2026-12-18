import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Ensures the steep top-down Software preview backdrop does not receive a
/// faint dark silhouette of the previewed asset, matching Metal.
final class ShadowPreviewBackdropTests: XCTestCase {
    private func backdropRange(_ bytes: [UInt8], width: Int, height: Int, skipLabel: Bool) -> (min: Int, max: Int) {
        let corner = Int(bytes[0]) + Int(bytes[1]) + Int(bytes[2])
        var lo = Int.max, hi = Int.min
        for y in 0..<height {
            for x in 0..<width {
                // `views` stamps a side label with a dark outline in the bottom-left corner.
                if skipLabel && x < 56 && y >= height - 32 { continue }
                let i = (y * width + x) * 4
                let r = Int(bytes[i]), g = Int(bytes[i + 1]), b = Int(bytes[i + 2])
                // Backdrop pixels are cool dark slate; exclude the light grey mug.
                if r < 100 && g < 110 && b < 125 {
                    let sum = r + g + b
                    if sum < lo { lo = sum }
                    if sum > hi { hi = sum }
                }
            }
        }
        return lo <= hi ? (lo, hi) : (corner, corner)
    }

    func testSteepTopDownPreviewBackdropMatchesWithoutSilhouette() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var captured: [(frame: HDRFrame, settings: RenderSettings, bytes: [UInt8])] = []
        session.onRender = { frame, settings, _ in captured.append((frame, settings, frame.rgba8(settings: settings))) }
        let saveDir = ProcessInfo.processInfo.environment["MERIDIAN_SAVE_SHADOW_TESTS"]

        let shape = #"{"op":"shape","name":"mug","kind":"cylinder","radius":0.04,"height":0.1,"segments":24,"edits":[{"kind":"inset","select":{"kind":"normal","direction":[0,1,0]},"amount":0.005},{"kind":"extrude","select":{"kind":"shrink","of":[{"kind":"normal","direction":[0,1,0]}]},"amount":-0.09}]}"#
        XCTAssertTrue(try session.execute(Data(shape.utf8)).ok)

        let views: [(String, String, Bool)] = [
            ("steep-026", #""yaw":0.26,"pitch":-0.80"#, false),
            ("steep-052", #""yaw":0.52,"pitch":-0.90"#, false),
            ("top", #""views":["top"]"#, true),
        ]
        for (label, angle, hasLabel) in views {
            captured = []
            let sw = #"{"op":"previewAsset","name":"mug","width":256,"height":256,\#(angle),"backend":"software"}"#
            XCTAssertTrue(try session.execute(Data(sw.utf8)).ok)
            let swShot = try XCTUnwrap(captured.first)
            if let saveDir {
                try FileManager.default.createDirectory(atPath: saveDir, withIntermediateDirectories: true)
                try swShot.frame.png(settings: swShot.settings).write(to: URL(fileURLWithPath: "\(saveDir)/preview-\(label)-software.png"))
            }
            let swRange = backdropRange(swShot.bytes, width: 256, height: 256, skipLabel: hasLabel)
            XCTAssertLessThanOrEqual(swRange.max - swRange.min, 10,
                                     "\(label) software backdrop has a silhouette: \(swRange)")

            #if canImport(MetalKit)
            captured = []
            let mt = #"{"op":"previewAsset","name":"mug","width":256,"height":256,\#(angle),"backend":"metal"}"#
            XCTAssertTrue(try session.execute(Data(mt.utf8)).ok)
            let mtShot = try XCTUnwrap(captured.first)
            if let saveDir {
                try mtShot.frame.png(settings: mtShot.settings).write(to: URL(fileURLWithPath: "\(saveDir)/preview-\(label)-metal.png"))
            }
            let mtRange = backdropRange(mtShot.bytes, width: 256, height: 256, skipLabel: hasLabel)
            XCTAssertLessThanOrEqual(mtRange.max - mtRange.min, 10,
                                     "\(label) metal backdrop has a silhouette: \(mtRange)")
            #endif
        }
    }
}
