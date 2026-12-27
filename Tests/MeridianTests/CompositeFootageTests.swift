import Foundation
import XCTest
@testable import Meridian

final class CompositeFootageTests: XCTestCase {
    private let quad = [V2(0.25, 0.25), V2(0.75, 0.25), V2(0.75, 0.75), V2(0.25, 0.75)]

    /// A small moving plate fixture with four distinct printed fiducials.
    /// No external decoder or random generator. Point centers are exact texel centers.
    private func plate(_ marks: [V2], gain: Float = 1) -> HDRFrame {
        var pixels = [V3](repeating: .zero, count: 64 * 64)
        for (index, mark) in marks.enumerated() {
            let x = Int(mark.x * 64), y = Int(mark.y * 64)
            for j in -3...3 {
                for i in -3...3 {
                    let n = (j + 3) * 7 + i + 3
                    let bits = (n * n * 17 + n * (13 + index * 7) + 5) % 41
                    pixels[(y + j) * 64 + x + i] = V3(repeating: gain * Float(bits + 1) / 42)
                }
            }
        }
        return HDRFrame(width: 64, height: 64, pixels: pixels)
    }

    func testKnownMotionOcclusionRecoveryAndCorrections() throws {
        let p = V2(16.5, 24.5) / 64
        let delta = V2(3, -2) / 64
        let seed = CompositeTrack(samples: [.init(frame: 0, points: [p])], patchRadius: 3, searchRadius: 8)
        let frames = [plate([p]), plate([p + delta], gain: 2), plate([]), plate([p + delta * 2])]
        var track = try seed.analyzed(through: 3) { frames[$0] }
        XCTAssertEqual(try seed.analyzed(through: 3) { frames[$0] }, track)
        XCTAssertEqual(track.samples.map(\.state), [.seed, .tracked, .lost, .tracked])
        XCTAssertEqual(track.samples[1].points, [p + delta])
        XCTAssertGreaterThan(track.samples[1].confidence, 0.95)
        XCTAssertEqual(track.samples[2].confidence, 0)
        XCTAssertEqual(track.samples[2].points, track.samples[1].points)
        XCTAssertEqual(track.samples[3].points, [p + delta * 2])
        try track.validate()

        // Translation changes direction for stabilization. Explicit seeks never depend on render order.
        let moved = track.warp(frames[0], at: 3)
        XCTAssertEqual(moved.pixels, frames[3].pixels)
        XCTAssertEqual(track.warp(frames[0], at: 0).pixels, frames[0].pixels)
        track.mode = .stabilize
        XCTAssertEqual(track.warp(frames[3], at: 3).pixels, frames[0].pixels)
        try track.setSeed(frame: 2, points: [p + delta * 2])
        try track.setSeed(frame: 1, points: [p + delta])
        XCTAssertEqual(track.samples.map(\.frame), [0, 1, 2])
        XCTAssertTrue(track.samples.allSatisfy { $0.state == .seed })
        let corrected = try track.analyzed(through: 3) { i in
            self.plate([p + delta * Float(i)])
        }
        XCTAssertEqual(corrected.samples[2].state, .seed)
        XCTAssertEqual(corrected.samples[3].points, [p + delta * 3])
        XCTAssertEqual(corrected.samples[3].state, .tracked)
        XCTAssertThrowsError(try seed.analyzed(through: 1) { _ in self.plate([]) })
    }

    func testAmbiguousPatchHeldAndManualReseed() throws {
        let p = V2(28.5, 30.5) / 64
        let shift = V2(6, 0) / 64
        let seed = CompositeTrack(samples: [.init(frame: 5, points: [p])], patchRadius: 3)
        let original = plate([p]), duplicate = plate([p - shift]), right = plate([p + shift])
        let ambiguous = HDRFrame(width: 64, height: 64, pixels: zip(duplicate.pixels, right.pixels).map { $0 + $1 })
        var track = try seed.analyzed(through: 6) { $0 == 5 ? original : ambiguous }
        XCTAssertEqual(track.samples[1].state, .lost)
        try track.setSeed(frame: 7, points: [p + shift])
        XCTAssertEqual(track.sample(at: 6)?.points, [p])
        XCTAssertEqual(track.sample(at: 7)?.points, [p + shift])
        XCTAssertEqual(track.sample(at: 7)?.confidence, 1)
    }

    func testFourPointAnalysisAndPerspectivePin() throws {
        let seed = quad.map { $0 + V2(repeating: 0.5 / 64) }
        let next = [V2(19.5, 17.5), V2(45.5, 18.5), V2(51.5, 49.5), V2(15.5, 51.5)].map { $0 / 64 }
        let track = CompositeTrack(samples: [.init(frame: 0, points: seed)], mode: .cornerPin,
                                   patchRadius: 3, searchRadius: 5)
        let result = try track.analyzed(through: 1) { self.plate($0 == 0 ? seed : next) }
        XCTAssertEqual(result.samples.last?.points, next)
        let insert = HDRFrame(width: 64, height: 64, pixels: (0..<4096).map { i in
            V3(Float(i % 64) / 63, Float(i / 64) / 63, 1)
        })
        let warped = result.warp(insert, at: 1)
        XCTAssertEqual(warped.pixels[0], .zero)
        XCTAssertEqual(warped.pixels[32 * 64 + 32].z, 1, accuracy: 1e-5)
        XCTAssertLessThan(warped.pixels[21 * 64 + 23].x, 0.25)
        XCTAssertGreaterThan(warped.pixels[45 * 64 + 45].y, 0.75)
        XCTAssertThrowsError(try CompositeTrack(samples: [.init(frame: 0, points: Array(seed.reversed()))]).validate())
        XCTAssertThrowsError(try CompositeTrack(samples: [.init(frame: 0, points: [seed[0]])], mode: .cornerPin).validate())
    }

    func testRotoInterpolationFeatherInversionAndSparseTrack() throws {
        let shifted = quad.map { $0 + V2(0.25, 0) }
        var roto = CompositeRoto(keys: [.init(frame: 0, points: quad), .init(frame: 10, points: shifted, feather: 0.125)],
                                 smoothness: 0)
        let halfway = try XCTUnwrap(roto.shape(at: 5))
        XCTAssertEqual(halfway.points[0], V2(0.375, 0.25))
        XCTAssertEqual(halfway.feather, 0.0625)
        XCTAssertEqual(roto.shape(at: -1), roto.keys.first)
        XCTAssertEqual(roto.shape(at: 11), roto.keys.last)
        let mask = roto.matte(width: 64, height: 64, frame: 5, threads: 1)
        XCTAssertEqual(mask[32 * 64 + 40].x, 1, accuracy: 1e-5)
        XCTAssertEqual(mask[32 * 64 + 12], .zero)
        let outside = mask[32 * 64 + 23].x, inside = mask[32 * 64 + 24].x
        XCTAssertGreaterThan(outside, 0)
        XCTAssertLessThan(outside, inside)
        XCTAssertLessThan(inside, 1)
        roto.invert = true
        let inverted = roto.matte(width: 64, height: 64, frame: 5, threads: 3)
        XCTAssertEqual(inverted[32 * 64 + 23].x, 1 - outside, accuracy: 1e-6)
        roto.smoothness = 1
        XCTAssertGreaterThan(roto.outline(at: 5, size: V2(repeating: 64)).count, 4)
        try roto.setKey(.init(frame: 5, points: quad))
        XCTAssertEqual(roto.shape(at: 5)?.points, quad)
        XCTAssertThrowsError(try roto.setKey(.init(frame: 6, points: Array(quad.prefix(3)))))
        XCTAssertEqual(roto.keys.map(\.frame), [0, 5, 10])
        let sparse = CompositeTrack(samples: [.init(frame: 0, points: quad), .init(frame: 10, points: shifted)])
        XCTAssertEqual(sparse.sample(at: 5)?.points, halfway.points)
    }

    func testGreenEdgeDespillAndLinearAlphaOver() throws {
        let blue = V3(0, 0, 2)
        let bg = HDRFrame(width: 4, height: 1, pixels: Array(repeating: blue, count: 4))
        let fg = HDRFrame(width: 4, height: 1, pixels: [V3(0, 1, 0), V3(2, 0, 0), V3(0.25, 0.75, 0), .zero])
        let mask = HDRFrame(width: 4, height: 1, pixels: [V3(repeating: 1), V3(repeating: 0.25),
                                                        V3(repeating: 1), .zero])
        var key = CompositeKey(threshold: 0, softness: 1, spill: 1, view: .matte)
        let alpha = key.composite(background: bg, foreground: fg, mask: mask)
        XCTAssertEqual(alpha.pixels[0], .zero)
        XCTAssertEqual(alpha.pixels[1].x, 0.25, accuracy: 1e-5)
        XCTAssertEqual(alpha.pixels[2].x, 0.5, accuracy: 1e-5)
        XCTAssertEqual(alpha.pixels[3], .zero)
        key.view = .over
        let over = key.composite(background: bg, foreground: fg, mask: mask)
        XCTAssertEqual(over.pixels[0], blue)
        XCTAssertEqual(over.pixels[1].x, 0.5, accuracy: 1e-5)
        XCTAssertEqual(over.pixels[1].z, 1.5, accuracy: 1e-5)
        XCTAssertEqual(over.pixels[2].y, 0.125, accuracy: 1e-5)
        XCTAssertEqual(over.pixels[2].z, 1, accuracy: 1e-5)
        XCTAssertEqual(over.pixels[3], blue)
        key.spill = 0
        XCTAssertEqual(key.composite(background: bg, foreground: fg, mask: nil).pixels[2].y, 0.375, accuracy: 1e-6)
        key.screen = .blue
        key.view = .matte
        XCTAssertEqual(key.composite(background: fg, foreground: bg, mask: nil).pixels[0], .zero)
    }

    func testMattePreviewPrunesInactiveBaseAndSpillIgnoresFactor() throws {
        let green = HDRFrame(width: 3, height: 1, pixels: Array(repeating: V3(0, 1, 0), count: 3))
        var grade = CompositeStack(graph: CompositeGraph(nodes: [
            .init(id: "camera", kind: .beauty),
            .init(id: "set", kind: .image, path: "unavailable.exr"),
            .init(id: "selection", kind: .pass, pass: .depth),
            .init(id: "actor", kind: .key, input: "set", foreground: "camera", factor: "selection",
                  key: .init(view: .despill))
        ], output: "actor"))
        XCTAssertTrue(grade.requiredPasses.isEmpty)
        XCTAssertEqual(try Compositor.apply(grade, to: green).pixels, Array(repeating: V3.zero, count: 3))
        grade.graph?.nodes[3].factor = nil
        grade.graph?.nodes[3].key?.view = .matte
        XCTAssertEqual(try Compositor.apply(grade, to: green).pixels, Array(repeating: V3.zero, count: 3))
        grade.graph?.nodes[3].key?.view = .over
        XCTAssertThrowsError(try Compositor.apply(grade, to: green))
    }

    func testMovingPlateGradeRoundTripPreviewAndJobParity() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/TrackedPlate.json")
        let grade = try JSONDecoder().decode(CompositeStack.self, from: Data(contentsOf: fixture))
        let encoded = try JSONEncoder().encode(grade)
        let copy = try JSONDecoder().decode(CompositeStack.self, from: encoded)
        XCTAssertEqual(copy, grade)
        XCTAssertTrue(copy.requiredPasses.isEmpty)
        XCTAssertEqual(copy.graph?.requiresCPUFootage, true)
        let preview = try CompositeGraphPreview(stack: copy, settings: RenderSettings(width: 640, height: 360), metalAvailable: true)
        guard case .cpu = preview.backend else { return XCTFail("Tracked plates require CPU evaluation") }
        var draft = try XCTUnwrap(copy.graph)
        draft.output = "background"
        XCTAssertFalse(draft.requiresCPUFootage)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = try RenderSettings(width: 32, height: 32)
        let red = V3(1, 0, 0), blue = V3(0, 0, 2)
        let background = HDRFrame(width: 32, height: 32, pixels: Array(repeating: blue, count: 1024))
        for (frame, center) in [(20, 16 * 32 + 12), (21, 12 * 32 + 20)] {
            var pixels = [V3](repeating: V3(0, 1, 0), count: 1024)
            pixels[center] = red
            pixels[0] = red // Outside the tracked garbage matte.
            var layers = ImageLayers(width: 32, height: 32)
            layers.set(rgb: nil, pixels)
            try layers.writeEXR(to: root.appendingPathComponent("take0\(frame).exr"))
        }
        XCTAssertThrowsError(try Compositor.apply(copy, to: background, frameIndex: 20))
        for frame in [21, 20, 21] {
            let preview = try Compositor.apply(copy, to: background, frameIndex: frame, threads: 1, assetRoot: root)
            let job = try Compositor.applyForJob(grade, to: background, settings: settings, passes: nil,
                                                  frameIndex: frame, assetRoot: root)
            XCTAssertEqual(preview.pixels, job.pixels)
            let center = frame == 20 ? 16 * 32 + 12 : 12 * 32 + 20
            XCTAssertEqual(preview.pixels[center].x, 1, accuracy: 1e-5)
            XCTAssertEqual(preview.pixels[0], blue)
            XCTAssertEqual(preview.pixels[center + 1], blue)
        }
        var moved = try XCTUnwrap(copy.graph?.nodes[1].plate)
        let seed = CompositeTrack(samples: [.init(frame: 20, points: [V2(0.375, 0.5)])])
        let motion = try moved.analyze(seed, root: root)
        let measured = try XCTUnwrap(motion.sample(at: 21))
        XCTAssertEqual(measured.state, .tracked)
        XCTAssertEqual(measured.points[0].x, 0.625, accuracy: 0.001)
        XCTAssertEqual(measured.points[0].y, 0.375, accuracy: 0.001)
        XCTAssertEqual(try moved.image(at: -1, root: root).pixels[16 * 32 + 12], red)
        XCTAssertEqual(try moved.image(at: 900, root: root).pixels[12 * 32 + 20], red)
        // A deployed grade needs every frame of its plate after the source disappears.
        let game = Game(terrain: false)
        game.environment.grade = copy
        let bundle = root.appendingPathComponent("Relay", isDirectory: true)
        try game.bundle(assetRoot: root, to: bundle)
        for path in moved.paths { try FileManager.default.removeItem(at: root.appendingPathComponent(path)) }
        XCTAssertEqual(try moved.image(at: 20, root: bundle).pixels[16 * 32 + 12], red)
        XCTAssertEqual(try moved.image(at: 21, root: bundle).pixels[12 * 32 + 20], red)
        moved.paths[1] = "missing.exr"
        XCTAssertThrowsError(try moved.image(at: 21, root: bundle))
    }

    func testInvalidAuthoredDataRejectedBeforeRendering() throws {
        let source = CompositeNode(id: "a", kind: .beauty)
        func invalid(_ node: CompositeNode) {
            XCTAssertThrowsError(try CompositeGraph(nodes: [source, node], output: node.id).validate())
        }
        invalid(.init(id: "bad", kind: .plate, plate: .init(paths: [])))
        invalid(.init(id: "bad", kind: .plate, plate: .init(paths: ["a.exr", "../other.exr"])))
        invalid(.init(id: "bad", kind: .track, input: "a", track: .init(samples: [])))
        invalid(.init(id: "bad", kind: .track, input: "a", track: .init(samples: [.init(frame: 2, points: quad),
                                                                               .init(frame: 2, points: quad)])))
        invalid(.init(id: "bad", kind: .track, input: "a", track: .init(samples: [.init(frame: 0, points: [V2(.nan, 0)])])))
        invalid(.init(id: "bad", kind: .roto, roto: .init(keys: [.init(frame: 0, points: quad, feather: -1)])))
        invalid(.init(id: "bad", kind: .key, input: "a", foreground: "a", key: .init(softness: 0)))
        invalid(.init(id: "bad", kind: .beauty, key: .init()))
        let raw = #"{"nodes":[{"id":"p","kind":"key","input":"a","foreground":"a","key":{"spil":0}},{"id":"a","kind":"beauty"}],"output":"p"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(CompositeGraph.self, from: Data(raw.utf8)))
    }
}
