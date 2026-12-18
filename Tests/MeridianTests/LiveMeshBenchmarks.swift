import XCTest
@testable import Meridian
#if canImport(MetalKit)
import MetalKit
#endif

/// Timings of the live mesh path on a sculpting-sized mesh. Run in release with
/// `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter LiveMeshBenchmarks`.
final class LiveMeshBenchmarks: XCTestCase {
    private func milliseconds(_ body: () throws -> Void) rethrows -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        try body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    private func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    /// The runs of a row-major sheet inside a disc holding about `count` vertices: one brush dab.
    private func dab(_ count: Int, side: Int, centre: (x: Int, y: Int)) -> [Range<Int>] {
        let radius = (Double(count) / .pi).squareRoot()
        var ranges = [Range<Int>]()
        for y in max(0, centre.y - Int(radius))...min(side - 1, centre.y + Int(radius)) {
            let dy = Double(y - centre.y), half = Int((radius * radius - dy * dy).squareRoot())
            let low = max(0, centre.x - half), high = min(side - 1, centre.x + half)
            ranges.append((y * side + low)..<(y * side + high + 1))
        }
        return ranges
    }

    func testChangingPartOfAMillionVertices() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_MESH_BENCHMARK"] == "1", "Set MERIDIAN_MESH_BENCHMARK=1")
        let side = 1000
        let sheet = LiveFixtures.sheet(side) { u, v in 0.02 * sinf(40 * u) * cosf(36 * v) }
        var live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
        print("BENCH live mesh: \(live.vertexCount) vertices, \(live.triangleCount) triangles")
        let first = milliseconds { _ = live.mesh.rasterPartition }
        print(String(format: "BENCH first snapshot with page bounds: %.3f ms", first))

        for count in [10_000, 100_000] {
            // One run of vertices, and the same number as a round dab on the surface.
            let shapes: [(String, [Range<Int>])] = [
                ("one range", [400_000..<(400_000 + count)]),
                ("round dab", dab(count, side: side, centre: (x: 500, y: 500))),
            ]
            for (name, ranges) in shapes {
                var moved = ranges.flatMap { live.vertices($0) }
                var update = [Double](), snapshot = [Double]()
                for round in 0..<41 {
                    for i in moved.indices { moved[i].position.z += 0.0001 * Float(round % 3) }
                    update.append(try milliseconds { try live.update(ranges, with: moved) })
                    snapshot.append(milliseconds {
                        let mesh = live.mesh
                        _ = mesh.radius
                        _ = mesh.rasterPartition
                    })
                }
                let pages = Set(ranges.flatMap { ($0.lowerBound >> 8)...(($0.upperBound - 1) >> 8) }).count
                print(String(format: "BENCH update %d vertices, %@ (%d runs, %d pages): %.3f ms, snapshot with bounds %.3f ms",
                             moved.count, name, ranges.count, pages, median(update), median(snapshot)))
            }
        }
        var triangles = [Double]()
        let replaced = Array(sheet.indices[0..<60_000])
        for _ in 0..<21 { triangles.append(try milliseconds { try live.updateTriangles([700_000..<720_000], with: replaced) }) }
        print(String(format: "BENCH replace 20000 triangles: %.3f ms", median(triangles)))
        let undo = live
        var grow = [Double]()
        for round in 0..<21 {
            grow.append(try milliseconds { try live.resize(vertices: 1_000_000 + 4000 * (round + 1), triangles: 2_000_000 + 8000 * round) })
        }
        print(String(format: "BENCH grow by 4000 vertices and 8000 triangles: %.3f ms", median(grow)))
        live = undo
        print(String(format: "BENCH settle (gather for slow work): %.3f ms", milliseconds {
            live.settle()
            _ = live.mesh.settled.vertices.count
        }))
        print(String(format: "BENCH resolve for the software renderer and path tracers: %.3f ms", milliseconds { _ = live.mesh.resolved }))
    }

    #if canImport(MetalKit)
    @MainActor func testFrameCostWhileEditing() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_MESH_BENCHMARK"] == "1", "Set MERIDIAN_MESH_BENCHMARK=1")
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let side = 1000
        let sheet = LiveFixtures.sheet(side) { u, v in 0.02 * sinf(40 * u) * cosf(36 * v) }
        let settings = try RenderSettings(width: 1920, height: 1080)
        let views: [(String, D3, Float)] = [("whole mesh in view", D3(0, -0.9, 0.9), 0.75), ("close, most of it outside", D3(0.1, -0.2, 0.12), 0.9)]
        for backend in [AppleRenderer.Backend.classic, .automatic] {
            let renderer = try AppleRenderer(backend: backend)
            let target = try metalTarget(.bgra8Unorm_srgb, width: 1920, height: 1080, device: renderer.device, usage: [])
            for (name, eye, pitch) in views {
                var live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
                func scene() -> RenderScene {
                    let draw = Draw(mesh: live.mesh, material: Material(color: V3(0.7, 0.62, 0.55), roughness: 0.6), offset: V3(D3.zero - eye))
                    return RenderScene(camera: Camera(position: eye, pitch: pitch, fovY: 0.8, near: 0.01), draws: [draw], fogDensity: 0)
                }
                let drawn = scene().visibleDraws(aspect: 16.0 / 9, height: 1080).first?.spans?.reduce(0) { $0 + $1.count / 3 }
                func frames(_ count: Int, change: ([Range<Int>], [Vertex])?) throws -> (cpu: Double, frame: Double, bytes: Int) {
                    var cpu = [Double](), whole = [Double](), bytes = 0
                    var moved = change?.1 ?? []
                    for round in 0..<count {
                        var wait: MetalCompletion?
                        let total = try milliseconds {
                            cpu.append(try milliseconds {
                                if let change {
                                    for i in moved.indices { moved[i].position.z += 0.00005 * Float(round % 3 + 1) }
                                    try live.update(change.0, with: moved)
                                }
                                wait = try renderer.submit(scene(), settings: settings, to: .offscreen(target))
                            })
                            try wait?()
                        }
                        whole.append(total)
                        bytes = renderer.liveUploadBytes
                    }
                    return (median(cpu), median(whole), bytes)
                }
                _ = try frames(12, change: nil)
                let still = try frames(60, change: nil)
                let triangles = drawn.map { "\($0)" } ?? "all \(live.triangleCount)"
                print(String(format: "BENCH %@, %@, %@ triangles drawn: frame %.3f ms (CPU to submit %.3f ms)",
                             renderer.name, name, triangles, still.frame, still.cpu))
                for count in [10_000, 100_000] {
                    let ranges = dab(count, side: side, centre: (x: 520, y: 380))
                    let moved = ranges.flatMap { live.vertices($0) }
                    _ = try frames(6, change: (ranges, moved))
                    let edit = try frames(60, change: (ranges, moved))
                    print(String(format: "BENCH %@, %@, dab of %d vertices every frame: frame %.3f ms (%+.3f), CPU %.3f ms (%+.3f), %d KiB copied",
                                 renderer.name, name, moved.count, edit.frame, edit.frame - still.frame, edit.cpu, edit.cpu - still.cpu,
                                 edit.bytes / 1024))
                }
            }
        }
    }

    /// What a modeling view adds to a frame of the million-vertex sheet, and what a change of tints costs.
    @MainActor func testCostOfModelingViews() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_MESH_BENCHMARK"] == "1", "Set MERIDIAN_MESH_BENCHMARK=1")
        guard let device = MTLCreateSystemDefaultDevice(), MetalModelingAssets.isSupported(device) else {
            throw XCTSkip("This GPU draws no modeling views")
        }
        let side = 1000
        let sheet = LiveFixtures.sheet(side) { u, v in 0.02 * sinf(40 * u) * cosf(36 * v) }
        let sides = (0..<sheet.indices.count / 3).map { UInt8($0 % 2 == 0 ? 3 : 6) }
        let settings = try RenderSettings(width: 1920, height: 1080)
        let eye = D3(0, -0.9, 0.9)
        var marked = ModelingDisplay(ModelingView(shading: .matcap, matcap: .chrome, cavity: 1, wireframe: true))
        marked.addRing(at: V3(0.1, 0.1, 0), normal: V3(0, 0, 1), radius: 0.08, innerRadius: 0.04, symmetry: BrushSymmetry(mirror: ["x"]))
        marked.addPlanes(of: BrushSymmetry(mirror: ["x"]))
        let views: [(String, ModelingDisplay?)] = [
            ("scene", nil), ("clay", ModelingDisplay(ModelingView(shading: .clay))),
            ("clay, flat", ModelingDisplay(ModelingView(shading: .clay, flat: true))),
            ("clay, cavity 1", ModelingDisplay(ModelingView(shading: .clay, cavity: 1))),
            ("clay, wireframe", ModelingDisplay(ModelingView(shading: .clay, wireframe: true))),
            ("scene, cavity 1, wireframe", ModelingDisplay(ModelingView(cavity: 1, wireframe: true))),
            ("chrome, cavity 1, wireframe, two rings, a plane", marked),
        ]
        var live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices, polygonEdges: sides)
        func scene(_ display: ModelingDisplay?) -> RenderScene {
            var draw = Draw(mesh: live.mesh, material: Material(color: V3(0.7, 0.62, 0.55), roughness: 0.6), offset: V3(D3.zero - eye))
            draw.display = display
            return RenderScene(camera: Camera(position: eye, pitch: 0.75, fovY: 0.8, near: 0.01), draws: [draw], fogDensity: 0)
        }
        for backend in [AppleRenderer.Backend.classic, .automatic] {
            let renderer = try AppleRenderer(backend: backend)
            let target = try metalTarget(.bgra8Unorm_srgb, width: 1920, height: 1080, device: renderer.device, usage: [])
            func frame(_ display: ModelingDisplay?, count: Int, change: (() throws -> Void)? = nil) throws -> Double {
                var whole = [Double]()
                for _ in 0..<count {
                    whole.append(try milliseconds {
                        try change?()
                        try renderer.submit(scene(display), settings: settings, to: .offscreen(target))?()
                    })
                }
                return median(whole)
            }
            var plain = 0.0
            for (name, display) in views {
                _ = try frame(display, count: 12)
                let time = try frame(display, count: 60)
                if display == nil { plain = time }
                print(String(format: "BENCH %@, view %@: frame %.3f ms (%+.3f)", renderer.name, name, time, time - plain))
            }
            // A mask painted under a brush: the tints of a dab change every frame.
            let clay = ModelingDisplay(ModelingView(shading: .clay))
            for count in [10_000, 100_000] {
                let ranges = dab(count, side: side, centre: (x: 520, y: 380))
                let total = ranges.reduce(0) { $0 + $1.count }
                var round = 0
                let paint = {
                    round += 1
                    try live.tint(ranges, with: [VertexTint](repeating: .mask(Float(round % 5) / 4), count: total))
                }
                try paint()
                _ = try frame(clay, count: 8)
                let still = try frame(clay, count: 40)
                _ = try frame(clay, count: 6, change: paint)
                let painted = try frame(clay, count: 60, change: paint)
                print(String(format: "BENCH %@, clay with tints: frame %.3f ms; tinting a dab of %d vertices every frame %.3f ms (%+.3f), %d KiB copied",
                             renderer.name, still, total, painted, painted - still, renderer.liveUploadBytes / 1024))
            }
            live.clearTints()
        }
        let software = SoftwareRenderer()
        var plain = 0.0
        for (name, display) in views {
            var times = [Double]()
            for _ in 0..<5 { times.append(milliseconds { _ = software.render(scene(display), settings: settings) }) }
            if display == nil { plain = median(times) }
            print(String(format: "BENCH software renderer, view %@: frame %.1f ms (%+.1f)", name, median(times), median(times) - plain))
        }
    }
    #endif
}
