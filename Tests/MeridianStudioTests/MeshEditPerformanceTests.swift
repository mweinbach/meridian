#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

/// Edit mode on a mesh of more than 100,000 faces. The bounds are loose enough for a debug
/// build on a busy machine; the printed times are the measurement.
final class MeshEditPerformanceTests: XCTestCase {
    private func milliseconds(_ body: () throws -> Void) rethrows -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        try body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    @MainActor func testADenseMeshStaysInteractive() throws {
        let editor = try meshEditor(ShapeRecipe(kind: "plane", radius: 3, height: 6, segments: 320))
        editor.game.camera = Camera(position: D3(0, 5, -1), yaw: 0, pitch: -0.8)
        let view = ViewRays(camera: editor.game.camera, size: V2(1600, 1000))
        var report = [(String, Double)]()
        report.append(("enter edit mode", milliseconds { editor.enterMeshEdit() }))
        let mode = try session(editor), pose = try XCTUnwrap(editor.meshPose)
        XCTAssertEqual(mode.mesh.faceCount, 102_400)

        var projection: MeshProjection?
        report.append(("project after a camera move", milliseconds {
            projection = MeshProjection(mode.geometry, pose: pose, camera: view.camera, size: view.size, scale: 1)
        }))
        let buffer = try XCTUnwrap(projection), geometry = mode.geometry
        let points = (0..<200).map { V2(200 + Float($0 % 20) * 60, 150 + Float($0 / 20) * 70) }
        var hits = 0
        for element in [PolyElement.vertex, .edge, .face] {
            let spent = milliseconds { for p in points where buffer.nearest(element, to: p, in: geometry, xray: false) != nil { hits += 1 } }
            report.append(("hover pick, \(element.rawValue)", spent / Double(points.count)))
        }
        XCTAssertGreaterThan(hits, 300, "the picks land on the mesh")

        var boxed = [Int]()
        report.append(("box select the whole view", milliseconds {
            boxed = buffer.elements(.vertex, in: .box(V2(0, 0), view.size), of: geometry, xray: false)
        }))
        XCTAssertGreaterThan(boxed.count, 20_000)
        report.append(("apply the box selection", milliseconds { editor.meshSelect(boxed, mode: .replace, region: true) }))
        report.append(("draw the overlay", milliseconds {
            _ = MeshOverlay.pixels(geometry, buffer, selection: mode.selection, active: mode.active, look: .init(element: .vertex))
        }))
        report.append(("save the region as a selector", milliseconds { _ = mode.selector }))

        editor.setMeshElement(.face)
        let face = try XCTUnwrap(buffer.nearest(.face, to: V2(800, 500), in: geometry, xray: false))
        report.append(("click select one face", milliseconds { editor.meshSelect([face], mode: .replace) }))
        report.append(("grow the selection", milliseconds { editor.meshGrow() }))
        XCTAssertEqual(mode.selection.count, 9)

        XCTAssertTrue(editor.beginMeshOperation(.move, at: V2(800, 500)))
        XCTAssertEqual(mode.operation?.live, false, "a dense mesh previews in the overlay")
        var step = 0.0
        for i in 1...5 { step += milliseconds { editor.driveMeshOperation(to: V2(800, 500 - Float(i) * 12), view: view) } }
        report.append(("move preview step", step / 5))
        report.append(("confirm the move", milliseconds { editor.confirmMeshOperation() }))
        XCTAssertEqual(mode.edits.count, 1)
        report.append(("undo", milliseconds { editor.undo(); _ = editor.meshSession }))
        XCTAssertEqual(try session(editor).edits.count, 0)

        for (name, spent) in report { print(String(format: "MESH PERF  %-32@ %9.2f ms", name as NSString, spent)) }
        // An edge pick takes 16 ms alone in a debug build; the limit leaves room for a parallel test run.
        let limits = ["hover pick, vertex": 40.0, "hover pick, edge": 40, "hover pick, face": 40, "click select one face": 100,
                      "project after a camera move": 2_000, "draw the overlay": 2_000, "move preview step": 3_000]
        for (name, spent) in report { if let limit = limits[name] { XCTAssertLessThan(spent, limit, name) } }
    }
}
#endif
