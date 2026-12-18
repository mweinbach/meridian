import Foundation
import XCTest
@testable import Meridian
#if canImport(Metal)
import Metal
#endif

/// A frame is a function of scene, sequence and time: it re-renders to the
/// same bytes with a reused renderer, with a fresh one, and in any build.
final class RenderRepeatTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testTrigonometryRoundsLikeTheLibraryInEveryBuild() throws {
        #if os(Windows)
        throw XCTSkip("The Windows library rounds the last bit of these sines differently")
        #endif
        // An optimised build used to pair these into one sincos call that
        // rounds the last bit differently for these angles.
        let mesh = Mesh(vertices: [Vertex(position: .zero, normal: V3(0, 1, 0), uv: .zero)], indices: [0, 0, 0])
        func turned(_ yaw: Float) -> V3 { Draw(mesh: mesh, material: Material(), offset: .zero, yaw: yaw).transform(V3(1, 0, 0)) }
        XCTAssertEqual(turned(1.23).x.bitPattern, 0x3eab_2135)
        XCTAssertEqual(turned(1.23).z.bitPattern, 0x3f71_46f2)
        XCTAssertEqual(turned(2.85).x.bitPattern, 0xbf75_318b)
        XCTAssertEqual(turned(2.85).z.bitPattern, 0x3e93_3055)
        XCTAssertEqual(turned(3.27).z.bitPattern, 0xbe03_20c9)
    }

    /// Every renderer this machine has, each built fresh on every call.
    @MainActor private func renderers() throws -> [(name: String, make: () throws -> FrameRenderer)] {
        var list: [(String, () throws -> FrameRenderer)] = [
            ("software", { try FrameRenderer.portable(.software, samples: 1, bounces: 1) }),
            ("cpuPath", { try FrameRenderer.portable(.cpuPath, samples: 2, bounces: 2) }),
        ]
        #if os(macOS)
        guard let device = MTLCreateSystemDefaultDevice() else { return list }
        list.append(("metal", {
            let raster = try AppleRenderer()
            return FrameRenderer(name: "metal", indirect: true) { scene, settings, _ in
                try MainActor.assumeIsolated { try raster.render(scene, settings: settings) }
            }
        }))
        guard device.supportsRaytracing, device.argumentBuffersSupport == .tier2, device.readWriteTextureSupport == .tier2 else { return list }
        for denoise in [false, true] {
            list.append((denoise ? "metalPathDenoised" : "metalPath", {
                let tracer = try MetalRayRenderer()
                var frames = FrameRenderer(name: "metalPath", indirect: false, samples: 4, bounces: 2) {
                    try tracer.render($0, settings: $1, samples: 4, bounces: 2, denoise: denoise, seed: $2)
                }
                frames.traced = { try tracer.render($0, settings: $1, samples: $3, bounces: 2, denoise: denoise, seed: $2) }
                return frames
            }))
        }
        #endif
        return list
    }

    /// The staged scene with a lock of hair the sequence moves, so each shot boundary places a costume.
    private func costumed() throws -> Game {
        let game = try ShotTests.staged()
        try game.modelShape(ShapeRecipe(kind: "hair", radius: 0.1, height: 0.4, thickness: 0.01, segments: 4), as: "groom")
        var lock = Entity(id: "lock", mesh: "groom", position: D3(0, 1.6, -5), roll: .pi / 2)
        lock.hair = HairSettings()
        try game.upsert(lock)
        var sequence = try XCTUnwrap(game.cutscenes["scene"])
        sequence.actors = ["lock": [ActorKey(tick: 0, position: D3(-2, 1.6, -5)), ActorKey(tick: 119, position: D3(2, 1.6, -5))]]
        try game.setCutscene(sequence, named: "scene")
        return game
    }

    func testAPinnedShotSimulatesLikeItsSequence() throws {
        // A pin once skipped the costume placement at shot boundaries, so a
        // shot, a clip of an edit and a cache of the sequence disagreed.
        let whole = try costumed(), pinned = try whole.fork()
        try whole.playCutscene("scene")
        try pinned.playCutscene("scene")
        try pinned.pinShot("close")
        for tick in 0..<70 {
            whole.step(Input())
            pinned.step(Input())
            XCTAssertEqual(pinned.groomMotion["lock"]?.particles?.map(\.point), whole.groomMotion["lock"]?.particles?.map(\.point), "tick \(tick + 1)")
        }
        XCTAssertNotNil(whole.groomMotion["lock"])
    }

    @MainActor func testEveryRendererRepeatsFramesByteForByte() async throws {
        let scene = try costumed()
        let files = FileManager.default
        func render(_ label: String, into run: String, timed: Bool, with renderer: FrameRenderer,
                    edit: (inout RenderJobItem) -> Void = { _ in }) throws -> [String: Data] {
            var item = RenderJobItem(output: "\(label)/\(run)/f.####.exr")
            item.sequence = "scene"
            item.width = 48
            item.height = 28
            item.fps = 24
            item.shutter = 180
            item.passes = [.depth, .object]
            if timed {
                item.shot = "close"
                item.shutterSamples = 3
                item.frameRange = [2, 4]
                item.passSamples = 4
            } else {
                item.startTick = 58
                item.ticks = 8
            }
            edit(&item)
            let plan = try item.plan()
            let (game, ticks) = try RenderSequence.prepare(plan, base: root, game: try scene.fork())
            _ = try RenderSequence.run(plan, game: game, ticks: ticks, base: root, renderer: renderer)
            let folder = root.appendingPathComponent("\(label)/\(run)")
            let names = try files.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".exr") }
            return try Dictionary(uniqueKeysWithValues: names.map { ($0, try Data(contentsOf: folder.appendingPathComponent($0))) })
        }
        for (name, make) in try renderers() {
            for timed in [false, true] {
                let label = "\(name)-\(timed ? "shutterSamples" : "stepped")"
                // One renderer twice, then a fresh one: history must not leak into a frame.
                let reused = try make()
                let first = try render(label, into: "0", timed: timed, with: reused)
                XCTAssertGreaterThanOrEqual(first.count, 3, label)
                XCTAssertEqual(try render(label, into: "1", timed: timed, with: reused), first, "\(label): reused renderer")
                XCTAssertEqual(try render(label, into: "2", timed: timed, with: try make()), first, "\(label): fresh renderer")
                let frames = first.keys.sorted()
                XCTAssertNotEqual(first[frames[0]], first[frames[1]], "\(label): frames are distinct images")

                // A frame rendered again on its own equals the one from the full run.
                try files.removeItem(at: root.appendingPathComponent("\(label)/2/\(frames[2])"))
                XCTAssertEqual(try render(label, into: "2", timed: timed, with: try make()) { $0.resume = true }, first, "\(label): resumed")
                if timed {
                    let cached = try render(label, into: "cached", timed: true, with: try make()) {
                        $0.cache = "\(label)/scene.mcache"
                        $0.bake = true
                    }
                    XCTAssertEqual(cached, first, "\(label): from a cache")
                }
            }
        }
    }
}
