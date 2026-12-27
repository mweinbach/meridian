import Foundation
import XCTest
@testable import Meridian

final class CompositeGraphTests: XCTestCase {
    private let beauty = HDRFrame(width: 4, height: 2, pixels: (1...8).map { V3(repeating: Float($0)) })

    func testMasterGraphReceivesDissolvePassWithoutExportingIt() throws {
        let graph = CompositeGraph(nodes: [.init(id: "color", kind: .pass, pass: .albedo)], output: "color")
        var exposure = EditPassExposure(master: CompositeStack(graph: graph))
        var a = PassFrame(width: 4, height: 2), b = a
        a.albedo = Array(repeating: V3(1, 0, 0), count: 8)
        b.albedo = Array(repeating: V3(0, 1, 0), count: 8)
        exposure.add([.init(a, 0.25), .init(b, 0.75)], weight: 1)
        XCTAssertNil(exposure.finish())
        let settings = try RenderSettings(width: 4, height: 2)
        let result = try exposure.grade(beauty, settings: settings, frameIndex: 0, assetRoot: nil)
        XCTAssertEqual(result.pixels, Array(repeating: V3(0.25, 0.75, 0), count: 8))
    }

    func testFanOutMaskedBlendAndPassDiscovery() throws {
        // Deliberately out of order. Two branches share the same beauty.
        let graph = CompositeGraph(nodes: [
            .init(id: "out", kind: .blend, input: "base", foreground: "move", factor: "far", blend: .add, opacity: 0.5),
            .init(id: "base", kind: .beauty),
            .init(id: "far", kind: .mask, mask: CompositeMask(depth: .init(near: 1, far: 3))),
            .init(id: "move", kind: .transform, input: "lift", x: 1),
            .init(id: "lift", kind: .layer, input: "base", layer: CompositeLayer(kind: .exposure(ExposureGrade(stops: 1)))),
            .init(id: "draft", kind: .pass, pass: .albedo)
        ], output: "out")
        var stack = CompositeStack(layers: [CompositeLayer(mask: CompositeMask(objects: ["hero"]),
                                                           kind: .exposure(.init(stops: 3)))], graph: graph)
        XCTAssertEqual(stack.requiredPasses, [.depth], "Unused stack and draft must not request passes")
        XCTAssertThrowsError(try Compositor.apply(stack, to: beauty))
        var passes = PassFrame(width: 4, height: 2)
        passes.depth = [3, 3, 1, 2, 3, 3, 1, 2]
        let actual = try Compositor.apply(stack, to: beauty, passes: passes, threads: 1)
        XCTAssertEqual(actual.pixels.map(\.x), [1, 3, 3, 5.5, 5, 11, 7, 11.5])
        let settings = try RenderSettings(width: 4, height: 2)
        let job = try Compositor.applyForJob(stack, to: beauty, settings: settings, passes: passes,
                                              frameIndex: 0, assetRoot: URL(fileURLWithPath: "/"))
        XCTAssertEqual(job.pixels, actual.pixels)
        stack.graph?.nodes[0].opacity = 0
        XCTAssertTrue(stack.requiredPasses.isEmpty)
        XCTAssertEqual(try Compositor.apply(stack, to: beauty).pixels, beauty.pixels)
        stack.enabled = false
        XCTAssertTrue(stack.requiredPasses.isEmpty)
        XCTAssertEqual(try Compositor.apply(stack, to: beauty).pixels, beauty.pixels)
    }

    func testLegacyStackPreservedAndRoundTrips() throws {
        let plain = CompositeStack(transform: .agx, exposure: 0.25, layers: [
            CompositeLayer(name: "Lift", kind: .exposure(ExposureGrade(stops: -1)))
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let legacy = try encoder.encode(plain)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("\"graph\""))
        var stack = try JSONDecoder().decode(CompositeStack.self, from: legacy)
        stack.graph = CompositeGraph()
        XCTAssertEqual(try Compositor.apply(stack, to: beauty).pixels, try Compositor.apply(plain, to: beauty).pixels)
        stack.graph?.nodes.append(.init(id: "original", kind: .beauty))
        stack.graph?.nodes.append(.init(id: "mix", kind: .blend, input: "original", foreground: "stack", opacity: 0.5))
        stack.graph?.output = "mix"
        let copy = try JSONDecoder().decode(CompositeStack.self, from: encoder.encode(stack))
        XCTAssertEqual(copy, stack)
        let legacyImage = try Compositor.apply(plain, to: beauty)
        let output = try Compositor.apply(copy, to: beauty)
        XCTAssertEqual(output.pixels[3].x, (legacyImage.pixels[3].x + beauty.pixels[3].x) / 2, accuracy: 1e-5)
    }

    func testSharedImageBloomAndPassMix() throws {
        var layers = ImageLayers(width: 8, height: 8)
        var rgb = [V3](repeating: .zero, count: 64)
        rgb[36] = V3(4, 0.5, 0.125)
        layers.set(rgb: nil, rgb)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try layers.writeEXR(to: root.appendingPathComponent("plate.exr"))
        let src = HDRFrame(width: 8, height: 8, pixels: rgb)
        let graph = CompositeGraph(nodes: [
            .init(id: "plate", kind: .image, path: "plate.exr"),
            .init(id: "soft", kind: .blur, input: "plate", radius: 2),
            .init(id: "glow", kind: .blend, input: "plate", foreground: "soft", blend: .add),
            .init(id: "pick", kind: .pass, pass: .shadow),
            .init(id: "output", kind: .blend, input: "beauty", foreground: "glow", factor: "pick"),
            .init(id: "beauty", kind: .beauty)
        ], output: "output")
        let stack = CompositeStack(graph: graph)
        XCTAssertEqual(stack.requiredPasses, [.shadow])
        XCTAssertThrowsError(try Compositor.apply(stack, to: src, assetRoot: root))
        var passes = PassFrame(width: 8, height: 8)
        passes.shadow = [Float](repeating: 1, count: 64)
        passes.shadow[35] = 0
        let result = try Compositor.apply(stack, to: src, passes: passes, threads: 1, assetRoot: root)
        XCTAssertEqual(result.pixels[35], .zero)
        XCTAssertGreaterThan(result.pixels[37].x, 0)
        XCTAssertGreaterThan(result.pixels[36].x, 4)
        XCTAssertEqual(try Compositor.apply(stack, to: src, passes: passes, threads: 2, assetRoot: root).pixels, result.pixels)
        XCTAssertThrowsError(try Compositor.loadImage("../plate.exr", root: root))
    }

    func testInvalidGraphsFailBeforeExecution() throws {
        let source = CompositeNode(id: "a", kind: .beauty)
        let invalid: [CompositeGraph] = [
            .init(nodes: [], output: "a"),
            .init(nodes: [source], output: "missing"),
            .init(nodes: [source, source], output: "a"),
            .init(nodes: [source, .init(id: "b", kind: .blur, input: "missing")], output: "a"),
            .init(nodes: [source, .init(id: "b", kind: .blur, input: "c"), .init(id: "c", kind: .layer, input: "b",
                  layer: .init(kind: .exposure(.init())))], output: "a"),
            .init(nodes: [.init(id: "a", kind: .blend, input: "a", foreground: "a")], output: "a"),
            .init(nodes: [.init(id: "a", kind: .blend, input: "a")], output: "a"),
            .init(nodes: [source, .init(id: "b", kind: .transform, input: "a", scale: .nan)], output: "b"),
            .init(nodes: [source, .init(id: "b", kind: .transform, input: "a", scale: 0)], output: "b"),
            .init(nodes: [source, .init(id: "b", kind: .blur, input: "a", radius: -1)], output: "b"),
            .init(nodes: [.init(id: "a", kind: .pass, pass: .object)], output: "a"),
            .init(nodes: (0...CompositeGraph.maximumNodes).map { .init(id: "\($0)", kind: .beauty) }, output: "0")
        ]
        for graph in invalid {
            XCTAssertThrowsError(try graph.validate())
            XCTAssertThrowsError(try Compositor.apply(CompositeStack(graph: graph), to: beauty))
        }
        for json in [
            #"{"graph":{"output":"n","nodes":[{"id":"n","kind":"beauty","scale":2}]}}"#,
            #"{"graph":{"output":"n","nodes":[{"id":"n","kind":"blend","input":"n"}]}}"#,
            #"{"graph":{"output":"n","nodes":[{"id":"n","kind":"stack"}],"extra":true}}"#
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(CompositeStack.self, from: Data(json.utf8)))
        }
    }
}
