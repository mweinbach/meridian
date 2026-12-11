import Foundation
import XCTest
@testable import Meridian

/// Check projected area against the same control triangle in the *current*
/// pose. A rest-space test would also flag legitimate rotations of the hand.
func checkRefinedTriangles(_ mesh: Mesh, context: String) {
    let v = mesh.vertices, t = mesh.indices
    for k in stride(from: 0, to: t.count, by: 12) {
        let p = v[Int(t[k])].position
        let parent = cross(v[Int(t[k+4])].position - p, v[Int(t[k+8])].position - p)
        for j in stride(from: k, to: k+12, by: 3) {
            let q = v[Int(t[j])].position
            let child = cross(v[Int(t[j+1])].position - q, v[Int(t[j+2])].position - q)
            guard dot(parent, child) > 0 else {
                XCTFail("\(context), child triangle \(j/3) is collapsed or inverted")
                return
            }
        }
    }
}

final class RefinedRigTests: XCTestCase {
    func testFinishedMaraAcrossEveryClip() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_VERIFY_MARA"] == "1",
                          "Set MERIDIAN_VERIFY_MARA=1 to include the full Breakwater asset")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Breakwater/Art/Models/Mara")
        let model = try Model(data: Data(contentsOf: root.appendingPathComponent("Mara.glb"), options: .mappedIfSafe),
                              baseURL: root)
        let scene = try XCTUnwrap(model.scene)
        let surfaces = try XCTUnwrap(model.control).refinements
        let selected = surfaces.indices.filter { surfaces[$0] != nil }
        XCTAssertEqual(selected, [0,2,3,4,5,20,21,24,25,26,35,39])
        XCTAssertEqual(scene.clips.count, 6)
        for clip in scene.clips {
            let count = Int(ceilf(clip.duration * 60))
            #if DEBUG
            let step = max(1, count / 3)
            #else
            let step = 1
            #endif
            for frame in stride(from: 0, to: count, by: step) {
                let parts = try scene.bake(clip: clip, time: Float(frame)/60, rest: model.parts)
                for i in selected {
                    checkRefinedTriangles(parts[i].mesh, context: "\(clip.name), frame \(frame), part \(i)")
                }
            }
        }
    }
}
