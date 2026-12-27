import Foundation
import XCTest
@testable import Meridian

final class ManagedColorTests: XCTestCase {
    func testNoImplicitColorProcessorOrUnsupportedConfigFallback() throws {
        let incomplete = Data(#"{"path":"plate.cube","outputSpace":"acescg"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(OCIOBake.self, from: incomplete)) {
            XCTAssertTrue($0.localizedDescription.contains("config"))
        }
        let badSpace = Data(#"{"workingSpace":"acescct","layers":[]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(CompositeStack.self, from: badSpace))
        let doubleInput = Data(#"{"nodes":[{"id":"cg","kind":"beauty","inputColor":"sRGB"}],"output":"cg"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(CompositeGraph.self, from: doubleInput))
        XCTAssertThrowsError(try CubeLUT(text: "LUT_1D_SIZE 4\nLUT_3D_SIZE 2"))
        XCTAssertThrowsError(try CubeLUT(text: "LUT_3D_SIZE 2\nLUT_3D_INPUT_RANGE 1 0"))
        XCTAssertThrowsError(try CubeLUT(text: "DOMAIN_MAX 2 2 2\nLUT_3D_INPUT_RANGE -1 1\nLUT_3D_SIZE 2"))
    }

    private func check(_ actual: V3, _ wanted: V3, accuracy: Float = 0.00003,
                       file: StaticString = #filePath, line: UInt = #line) {
        for i in 0..<3 {
            XCTAssertEqual(actual[i], wanted[i], accuracy: accuracy, file: file, line: line)
        }
    }

    func testACESPrimariesWhiteAdaptationAndExcursions() {
        // AP1 red falls well outside the Rec.709 triangle. Converting back must
        // retain both negative channels and the over-range red.
        let red = SceneColorSpace.acescg.convert(V3(1, 0, 0), to: .rec709)
        check(red, V3(1.705051, -0.130256, -0.024003))
        check(SceneColorSpace.rec709.convert(red, to: .acescg), V3(1, 0, 0))
        check(InputColorSpace.aces2065_1.decode(V3(1, 0, 0), into: .acescg),
              V3(1.45143932, -0.07655377, 0.00831615))
        check(InputColorSpace.linearRec2020.decode(V3(0, 1, 0)), V3(-0.587641, 1.1329, -0.100579))
        for from in SceneColorSpace.allCases {
            for to in SceneColorSpace.allCases {
                let diffuse = V3(repeating: 1)
                check(from.convert(diffuse, to: to), diffuse)
                let patch = V3(-0.15, 0.18, 3.7)
                let converted = from.convert(patch, to: to)
                if from == to { XCTAssertEqual(patch, converted) }
                check(to.convert(converted, to: from), patch)
            }
        }
        // Signed Rec.709 is a transport representation, even on the way to Rec.2020.
        let green = InputColorSpace.linearRec2020.decode(V3(0, 0.5, 0))
        let encoded = DisplayTransform.pq.encode(green)
        XCTAssertLessThan(encoded.x, 0.01)
        XCTAssertLessThan(encoded.z, 0.01)
        XCTAssertEqual(encoded.y, 0.5096, accuracy: 0.001)
    }

    func testInputReferencePatchesAndTransferRoundTrips() {
        let middle = V3(repeating: 0.18)
        check(InputColorSpace.sRGB.decode(V3(repeating: 0.5)), V3(repeating: 0.21404114))
        check(InputColorSpace.acescct.decode(V3(repeating: 0.072905534), into: .acescg), .zero)
        check(InputColorSpace.acescct.encode(middle, from: .acescg), V3(repeating: 0.4135884))
        check(InputColorSpace.acescc.encode(middle, from: .acescg), V3(repeating: 0.4135884))
        check(InputColorSpace.logC3EI800.encode(middle), V3(repeating: 0.391007), accuracy: 0.0001)
        check(InputColorSpace.pq.decode(V3(repeating: 0.5080784)), V3(repeating: 100 / 203), accuracy: 0.0002)
        check(InputColorSpace.hlg.decode(V3(repeating: 0.75)), V3(repeating: 1), accuracy: 0.0001)
        let patch = V3(0.09, 0.18, 0.26)
        for encoding in InputColorSpace.allCases {
            check(encoding.decode(encoding.encode(patch)), patch, accuracy: 0.0002)
        }
        let toe = V3(-0.005, 0.0078125, 12)
        check(InputColorSpace.acescct.decode(InputColorSpace.acescct.encode(toe, from: .acescg), into: .acescg), toe)
        for view in [DisplayTransform.pq, .hlg] {
            let input: InputColorSpace = view == .pq ? .pq : .hlg
            check(input.decode(view.encode(patch)), patch, accuracy: 0.0002)
        }
    }

    func testWorkingGradeGraphBoundariesAndDisabledBypass() throws {
        let raw = HDRFrame(width: 2, height: 1, pixels: [V3(1, 0, 0), V3(-0.5, 0.3, 3)])
        let legacy = try JSONDecoder().decode(CompositeStack.self, from: Data(#"{"layers":[]}"#.utf8))
        XCTAssertNil(legacy.workingSpace)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(legacy), as: UTF8.self).contains("workingSpace"))
        XCTAssertEqual(try Compositor.apply(legacy, to: raw).pixels, raw.pixels)
        var stack = CompositeStack(transform: .pq, layers: [
            CompositeLayer(kind: .cdl(CDLGrade(saturation: 0)))
        ], workingSpace: .acescg)
        let gray = try Compositor.apply(stack, to: raw)
        let ap1 = SceneColorSpace.rec709.convert(raw.pixels[0], to: .acescg)
        check(gray.pixels[0], V3(repeating: dot(ap1, V3(0.27222872, 0.67408174, 0.05368952))))
        stack.graph = CompositeGraph()
        XCTAssertEqual(try Compositor.apply(stack, to: raw).pixels, gray.pixels)
        stack.graph = CompositeGraph(nodes: [
            .init(id: "raw", kind: .beauty),
            .init(id: "grade", kind: .layer, input: "raw", layer: stack.layers[0])
        ], output: "grade")
        XCTAssertEqual(try Compositor.apply(stack, to: raw).pixels, gray.pixels)
        stack.enabled = false
        XCTAssertEqual(try Compositor.apply(stack, to: raw).pixels, raw.pixels)

        var passes = PassFrame(width: 2, height: 1)
        passes.normal = raw.pixels
        let data = CompositeGraph(nodes: [.init(id: "vectors", kind: .pass, pass: .normal)], output: "vectors")
        let normals = try Compositor.apply(CompositeStack(graph: data, workingSpace: .acescg), to: raw, passes: passes)
        XCTAssertEqual(normals.pixels, raw.pixels)
    }

    func testBakedProcessorIsAnInputWithPinnedProvenance() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("in.cube")
        // Red-fastest affine input processor with a non-unit code domain.
        let cube = """
        LUT_3D_SIZE 2
        LUT_3D_INPUT_RANGE -1 1
        0 0 0
        0 0 2
        0 1 0
        0 1 2
        1 0 0
        1 0 2
        1 1 0
        1 1 2
        """
        try Data(cube.utf8).write(to: file)
        func load(_ path: String) throws -> OCIOBake {
            try OCIOBake.importing(path, root: root, config: "shoot-v2", input: "camera", output: "linear",
                                   outputSpace: .rec709)
        }
        XCTAssertThrowsError(try load("config.ocio")) {
            XCTAssertTrue($0.localizedDescription.contains(".cube"))
        }
        XCTAssertThrowsError(try load("../in.cube"))
        let bake = try load("in.cube")
        XCTAssertEqual(bake.digest, try CubeLUT(text: cube).digest)
        let node = CompositeNode(id: "plate", kind: .image, path: "plate.exr", ocio: bake)
        let stack = CompositeStack(transform: .agx, graph: CompositeGraph(nodes: [node], output: node.id),
                                   workingSpace: .acescg)
        let copy = try JSONDecoder().decode(CompositeStack.self, from: JSONEncoder().encode(stack))
        XCTAssertEqual(copy, stack)
        XCTAssertEqual(copy.lutPaths(), ["in.cube"])
        let frame = HDRFrame(width: 2, height: 1, pixels: [V3(-0.5, 0, 0.5), V3(2, -3, 0)])
        var layers = ImageLayers(width: 2, height: 1)
        layers.set(rgb: nil, frame.pixels)
        try layers.writeEXR(to: root.appendingPathComponent("plate.exr"))
        let image = try Compositor.apply(copy, to: frame, assetRoot: root)
        check(image.pixels[0], V3(0.75, 0.5, 0.5))
        check(image.pixels[1], V3(0.5, 0, 2))
        try Data(cube.replacingOccurrences(of: "1 1 2", with: "1 1 3").utf8).write(to: file)
        XCTAssertThrowsError(try Compositor.apply(copy, to: frame, assetRoot: root)) {
            XCTAssertTrue($0.localizedDescription.contains(bake.digest))
        }
        try FileManager.default.removeItem(at: file)
        XCTAssertThrowsError(try Compositor.apply(copy, to: frame, assetRoot: root)) {
            XCTAssertTrue($0.localizedDescription.contains("shoot-v2"))
        }
        var ambiguous = stack
        ambiguous.graph?.nodes[0].inputColor = .acescct
        XCTAssertThrowsError(try ambiguous.validate())
    }

    func testDecodePlateOnceBeforeResamplingAndNeverGradeEXRForDisplay() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var source = ImageLayers(width: 2, height: 1)
        source.set(rgb: nil, [.zero, V3(repeating: 1)])
        try source.writeEXR(to: root.appendingPathComponent("plate.exr"))
        let node = CompositeNode(id: "plate", kind: .image, path: "plate.exr", inputColor: .sRGB)
        let graph = CompositeGraph(nodes: [node], output: "plate")
        let stack = CompositeStack(transform: .pq, graph: graph, workingSpace: .acescg)
        let target = HDRFrame(width: 1, height: 1, pixels: [.zero])
        let image = try Compositor.apply(stack, to: target, assetRoot: root)
        check(image.pixels[0], V3(repeating: 0.5))
        var job = RenderJobItem(output: "out.####.exr")
        job.grade = stack
        job.exposure = 4
        let plan = try job.plan()
        XCTAssertEqual(plan.transform(for: nil), .linear)
        XCTAssertEqual(plan.transform.encode(image.pixels[0]), image.pixels[0])
        XCTAssertEqual(plan.transform.signal.transfer, .linear)
        XCTAssertEqual(plan.transform.signal.primaries, .rec709)
    }

    func testSelectionMatchesDeliveryAndEncodedSignal() throws {
        var scene = SceneEnvironment()
        scene.grade = CompositeStack(transform: .agxPunchy, workingSpace: .acescg)
        var shot = Shot(name: "wide", start: 0, end: 60)
        shot.transform = .filmicRec709
        var job = RenderJobItem(output: "out.####.png")
        let view = DisplayTransform.selected(shot: shot.transform, grade: scene.grade)
        XCTAssertEqual(view, .filmicRec709)
        XCTAssertEqual(try job.plan().transform(for: shot, environment: scene), view)
        XCTAssertEqual(try job.plan().transform(for: nil, environment: scene), .agxPunchy)
        job.grade = CompositeStack(transform: .agx)
        XCTAssertEqual(try job.plan().transform(for: shot, environment: scene), .agx)
        job.transform = .filmic
        XCTAssertEqual(try job.plan().transform(for: shot, environment: scene), .filmic)
        XCTAssertEqual(DisplayTransform.selectedForEdit(master: CompositeStack(enabled: false, transform: .hlg),
                                                        scene: scene.grade), .filmic)
        let frame = HDRFrame(width: 1, height: 1, pixels: [V3(0.18, 0.3, 1.25)])
        let settings = try RenderSettings(width: 1, height: 1)
        XCTAssertEqual(DisplayTransform.filmic.png(frame, settings: settings), frame.png(settings: settings))
        let png = view.png(frame, settings: settings)
        let decoded = try png.withUnsafeBytes { try TexturePNG.decode($0.bindMemory(to: UInt8.self), sRGB: false) }
        XCTAssertEqual(decoded.width, frame.width)
        XCTAssertEqual(decoded.height, frame.height)
        XCTAssertNotNil(png.range(of: Data("gAMA".utf8)))
        XCTAssertNotNil(png.range(of: Data("cHRM".utf8)))
        XCTAssertNil(png.range(of: Data("sRGB".utf8)))
        XCTAssertNotNil(DisplayTransform.agx.png(frame, settings: settings).range(of: Data("sRGB".utf8)))
        for hdr in [DisplayTransform.pq, .hlg] {
            let selected = DisplayTransform.selected(grade: .init(transform: hdr))
            XCTAssertEqual(selected.signal.primaries, .rec2020)
            XCTAssertEqual(selected.signal.referenceWhiteNits, 203)
            XCTAssertEqual(selected.signal.transfer.rawValue, hdr.rawValue)
            XCTAssertEqual(selected.preview.rgb16(frame, settings: settings), hdr.rgb16(frame, settings: settings))
        }
    }
}
