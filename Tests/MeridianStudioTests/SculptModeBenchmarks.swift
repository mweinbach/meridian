#if os(macOS) && canImport(MetalKit)
@testable import Meridian
import MetalKit
import XCTest
@testable import MeridianStudio

/// Timings of sculpt mode on a two-million-vertex sculpt, through the same
/// editor functions the viewport calls and a Metal frame for every pointer
/// event. Run in release with
/// `MERIDIAN_SCULPT_MODE_BENCHMARKS=1 swift test -c release --filter SculptModeBenchmarks`.
final class SculptModeBenchmarks: XCTestCase {
    private func milliseconds(_ body: () throws -> Void) rethrows -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        try body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    private func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    /// A cube of `n` quads a side pushed out to a unit sphere, welded.
    static func ball(_ n: Int) throws -> PolyMesh {
        var index: [SIMD3<Int32>: Int] = [:], positions: [V3] = [], faces: [[Int]] = []
        func point(_ p: SIMD3<Int32>) -> Int {
            if let i = index[p] { return i }
            let c = V3(Float(p.x), Float(p.y), Float(p.z)) * (2 / Float(n)) - V3(1, 1, 1)
            positions.append(simd_normalize(c))
            index[p] = positions.count - 1
            return positions.count - 1
        }
        for axis in 0..<3 {
            for side in [Int32(0), Int32(n)] {
                for u in 0..<Int32(n) {
                    for v in 0..<Int32(n) {
                        func at(_ a: Int32, _ b: Int32) -> SIMD3<Int32> {
                            var p = SIMD3<Int32>(repeating: side)
                            p[(axis + 1) % 3] = a
                            p[(axis + 2) % 3] = b
                            p[axis] = side
                            return p
                        }
                        let quad = [at(u, v), at(u + 1, v), at(u + 1, v + 1), at(u, v + 1)].map(point)
                        faces.append(side == 0 ? quad.reversed() : quad)
                    }
                }
            }
        }
        return try PolyMesh(positions: positions, faces: faces)
    }

    @MainActor func testSculptModeOnTwoMillionVertices() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_SCULPT_MODE_BENCHMARKS"] == "1",
                          "Set MERIDIAN_SCULPT_MODE_BENCHMARKS=1")
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.game.camera = Camera(position: D3(0, 0, 2.6), yaw: 0, pitch: 0)
        editor.create("sphere")
        editor.modify { $0.position = .zero }
        let base = try Self.ball(145)
        var made: Sculpt?
        let create = try milliseconds {
            made = try editor.game.createSculpt("Ball", from: .polygons(base), subdivide: 2, path: "Sculpts/Ball.sculpt")
        }
        let sculpt = try XCTUnwrap(made)
        editor.modify { $0.mesh = "Ball" }
        print(String(format: "BENCH sculpt of %d vertices, %d faces made in %.1f ms", sculpt.vertexCount, sculpt.faceCount, create))

        let enter = milliseconds { editor.enterSculptMode() }
        XCTAssertNotNil(editor.sculptMode)
        let width = 1440, height = 900
        let settings = try RenderSettings(width: width, height: height)
        let renderer = try AppleRenderer(backend: .automatic)
        let target = try metalTarget(.bgra8Unorm_srgb, width: width, height: height, device: renderer.device, usage: [])
        let view = ViewRays(camera: editor.game.camera, size: V2(Float(width), Float(height)))
        func frame() throws {
            let scene = editor.presentedScene(aspect: settings.renderAspect)
            try renderer.submit(scene, settings: settings, to: .offscreen(target))?()
        }
        let firstFrame = try milliseconds { try frame() }
        print(String(format: "BENCH enter sculpt mode %.1f ms, first frame after %.1f ms", enter, firstFrame))
        var still = [Double]()
        for _ in 0..<40 { still.append(try milliseconds { try frame() }) }
        print(String(format: "BENCH still frame in clay: %.2f ms", median(still)))

        // A brush that covers about 20,000 vertices where it lands.
        let radius: Float = 0.28
        editor.changeSculptMode { $0.radius = radius; $0.tool = .brush(.clay) }
        let centre = V2(Float(width) / 2, Float(height) / 2)
        let hit = try XCTUnwrap(editor.sculptHit(centre, view: view)).position
        var under = 0
        for v in 0..<sculpt.vertexCount where simd_length(sculpt.position(v) - hit) <= radius { under += 1 }
        print("BENCH vertices under the brush at the centre: \(under)")

        // Recorded samples: a figure of eight across the front of the ball, with the pen pressing and lifting.
        let samples = (0..<180).map { i -> (V2, Float) in
            let t = Float(i) / 179 * 2 * .pi
            return (centre + V2(sinf(t) * 220, sinf(2 * t) * 90), 0.4 + 0.5 * (0.5 + 0.5 * sinf(3 * t)))
        }
        var frames = [Double](), handling = [Double]()
        _ = editor.sculptPointerMoved(samples[0].0, view: view)
        let down = try milliseconds {
            _ = editor.sculptPointerDown(samples[0].0, view: view, keys: [], pressure: samples[0].1)
            try frame()
        }
        for (point, pressure) in samples.dropFirst() {
            var input = 0.0
            frames.append(try milliseconds {
                input = milliseconds { _ = editor.sculptPointerDragged(point, view: view, pressure: pressure) }
                try frame()
            })
            handling.append(input)
        }
        let up = milliseconds { _ = editor.sculptPointerUp(samples.last!.0, view: view) }
        let sorted = frames.sorted()
        print(String(format: "BENCH stroke of %d events: frame median %.2f ms, 95th %.2f ms, worst %.2f ms; input handling median %.2f ms, worst %.2f ms",
                     frames.count, median(frames), sorted[sorted.count * 95 / 100], sorted.last!, median(handling), handling.max()!))
        print(String(format: "BENCH input to visible: press %.2f ms, drag median %.2f ms, worst %.2f ms; stroke end %.1f ms",
                     down, median(frames), sorted.last!, up))
        XCTAssertEqual(editor.history.undo.count { if case .sculpt = $0.change { return true }; return false }, 1)

        let stroked = try XCTUnwrap(editor.game.sculpt("Ball"))
        var moved = 0
        for v in 0..<sculpt.vertexCount where stroked.position(v) != sculpt.position(v) { moved += 1 }
        if case .sculpt(let step) = editor.history.undo.last?.change, case .stroke(let stroke) = step.action {
            print("BENCH the stroke stored \(stroke.stroke.samples.count) samples and moved \(moved) vertices")
        }
        var undo = [Double](), redo = [Double]()
        for _ in 0..<9 {
            undo.append(milliseconds { editor.undo() })
            redo.append(milliseconds { editor.redo() })
        }
        XCTAssertNil(editor.message)
        XCTAssertTrue(editor.game.sculpt("Ball")! == stroked)
        print(String(format: "BENCH undo of the stroke median %.1f ms, worst %.1f ms; redo median %.1f ms, worst %.1f ms",
                     median(undo), undo.max()!, median(redo), redo.max()!))
        // Where an undo spends its time: the change record, the scene's copy, the view.
        if case .sculpt(let step) = editor.history.undo.last?.change, case .change(let change) = step.edit {
            var copy = stroked
            let back = try milliseconds { try copy.undo(change) }
            var keyed = copy
            let key = milliseconds { _ = keyed.contentKey() }
            let mesh = milliseconds { _ = copy.mesh() }
            let set = try milliseconds { try editor.game.setSculpt(copy, named: "Ball") }
            let show = try milliseconds { try editor.sculptBench!.show(copy) }
            try editor.game.setSculpt(stroked, named: "Ball")
            try editor.sculptBench!.show(stroked)
            print(String(format: "BENCH undo parts: change record %.1f ms, content key %.1f ms, whole mesh %.1f ms, setSculpt %.1f ms, view %.1f ms",
                         back, key, mesh, set, show))
        }
        let afterUndo = try milliseconds {
            editor.undo()
            try frame()
        }
        print(String(format: "BENCH undo to the next frame drawn: %.1f ms", afterUndo))
    }
}
#endif
