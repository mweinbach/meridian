import XCTest
@testable import Meridian

/// Speed on a surface of about a million vertices. Off unless
/// `MERIDIAN_SCULPT_BENCHMARKS=1`; run it in a release build:
///
///     MERIDIAN_SCULPT_BENCHMARKS=1 swift test -c release --filter 'MeridianTests.SculptBenchmarks'
final class SculptBenchmarks: XCTestCase {
    private func seconds(_ body: () throws -> Void) rethrows -> Double {
        let clock = ContinuousClock(), start = clock.now
        try body()
        let d = clock.now - start
        return Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18
    }

    private func best(_ runs: Int = 3, _ body: () throws -> Void) rethrows -> Double {
        var least = Double.infinity
        for _ in 0..<runs { least = min(least, try seconds(body)) }
        return least
    }

    func testAMillionVertices() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_SCULPT_BENCHMARKS"] == "1", "Set MERIDIAN_SCULPT_BENCHMARKS=1 to measure")
        func ms(_ s: Double) -> String { String(format: "%.2f ms", s * 1000) }
        let polygons = try SculptFixtures.ball(408)
        var built: Sculpt?
        print("SCULPT build from PolyMesh:", ms(try best { built = try Sculpt(polygons) }), "for", polygons.vertexCount, "vertices")
        let sculpt = built!

        // A dab is one stamp of the brush. Each stroke below is long enough to lay many, and the time is per stamp.
        for (label, radius) in [("10k", Float(0.272)), ("100k", Float(0.735))] {
            for brush in [SculptBrush.draw, .clay, .inflate, .crease, .smooth, .flatten, .pinch, .layer, .snakeHook, .grab, .elastic, .mask] {
                // What a dab has to look at: the vertices inside the radius, or inside three radii for `elastic`.
                let inside = sculpt.vertices(within: radius * brush.reach, of: V3(0, 1, 0)).count
                let samples = SculptFixtures.arc(V3(0, 1, 0), V3(1, 0, 0), from: -0.25, to: 0.25, count: 17)
                let stroke = SculptStroke(brush, BrushStroke(samples: samples, radius: radius, strength: 0.5, spacing: 0.25))
                // Grab and its kin move the whole reach again with every sample instead of stamping.
                let dabs = brush.isCaptured ? samples.count : try stroke.stroke.dabs().count
                let time = try best(2) {
                    let session = try SculptSession(sculpt, stroke: SculptStroke(brush, BrushStroke(radius: radius, strength: 0.5, spacing: 0.25)))
                    for sample in samples { try session.add(sample) }
                    _ = session.finish()
                }
                print("SCULPT dab \(label) \(brush.rawValue):", ms(time / Double(max(1, dabs))), "per dab,", dabs, "dabs,", inside, "vertices in reach")
            }
            let samples = SculptFixtures.arc(V3(0, 1, 0), V3(1, 0, 0), from: -0.25, to: 0.25, count: 17)
            let mirrored = SculptStroke(.draw, BrushStroke(samples: samples, radius: radius, strength: 0.5, spacing: 0.25, symmetry: BrushSymmetry(mirror: ["x"])),
                                        autosmooth: 0.5)
            var copy = sculpt
            let time = try best(2) {
                copy = sculpt
                try copy.apply(mirrored)
            }
            print("SCULPT stroke \(label) draw, mirrored with autosmooth:", ms(time), "whole stroke")
        }

        var edited = sculpt
        try edited.apply(SculptStroke(.draw, BrushStroke(samples: SculptFixtures.arc(V3(0, 1, 0), V3(1, 0, 0), from: -0.3, to: 0.3), radius: 0.2)))
        print("SCULPT content key after a stroke:", ms(best { _ = edited.contentKey() }), "and from nothing:", ms(best { _ = edited.key }))
        var data = Data()
        print("SCULPT file bytes:", ms(best { data = edited.fileData() }), "for", data.count, "bytes")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-sculpt-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("ball.sculpt")
        print("SCULPT save (bytes and write):", ms(try best { try edited.fileData().write(to: file, options: .atomic) }))
        var loaded: Sculpt?
        print("SCULPT load (read and build):", ms(try best { loaded = try Sculpt(file: Data(contentsOf: file, options: .mappedIfSafe)) }))
        XCTAssertEqual(loaded, edited)

        print("SCULPT mesh():", ms(best { _ = edited.mesh() }))
        print("SCULPT polyMesh():", ms(try best { _ = try edited.polyMesh() }))
        print("SCULPT subdivided() to", try edited.subdivided().vertexCount, "vertices:", ms(try best(1) { _ = try edited.subdivided() }))
        print("SCULPT filter smooth, one pass:", ms(try best { var s = edited; try s.apply(SculptFilter(.smooth)) }))
        print("SCULPT mask blur, one pass:", ms(try best { var s = edited; try s.apply(SculptMask(.blur)) }))
        var hits = 0
        let rays = 100_000
        let cast = best {
            hits = 0
            for i in 0..<rays {
                let a = Float(i) * 0.61803, b = Float(i) * 0.0001
                let from = V3(3 * cosf(a), 2 * sinf(b * 7), 3 * sinf(a))
                if edited.raycast(from: from, direction: normalized(-from)) != nil { hits += 1 }
            }
        }
        print("SCULPT raycast:", String(format: "%.2f us", cast / Double(rays) * 1e6), "each,", hits, "hits")
        let near = best { for i in 0..<rays { _ = edited.closest(to: V3(1.1 * cosf(Float(i)), 0.3, 1.1 * sinf(Float(i))), within: 0.5) } }
        print("SCULPT closest point:", String(format: "%.2f us", near / Double(rays) * 1e6), "each")

        // In a scene: one stroke through Game, with the mesh rebuilt, and the scene saved for undo.
        let game = Game(terrain: false)
        try game.createSculpt("ball", from: .polygons(polygons), path: "ball.sculpt")
        try game.upsert(Entity(id: "ball", mesh: "ball", position: .zero))
        let stroke = SculptStroke(.draw, BrushStroke(samples: SculptFixtures.arc(V3(0, 1, 0), V3(1, 0, 0), from: -0.3, to: 0.3), radius: 0.2))
        print("SCULPT Game.editSculpt, one stroke:", ms(try best(2) { try game.editSculpt("ball") { _ = try $0.apply(stroke) } }))
        var saved = Data()
        print("SCULPT Game.save with the sculpt:", ms(try best { saved = try game.save() }), saved.count, "bytes")
        try game.editSculpt("ball") { _ = try $0.apply(stroke) }
        print("SCULPT Game.load back one stroke:", ms(try seconds { try game.load(saved) }))
    }
}
