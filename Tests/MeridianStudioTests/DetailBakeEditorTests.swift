#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

/// The Bake panel: it opens from a mesh object, draws the cage, bakes off the
/// main thread, registers the set like bakeDetail, assigns it in one undo
/// step, and cancels without leaving anything behind.
final class DetailBakeEditorTests: XCTestCase {
    /// A bumpy ball of 24,576 triangles and a 192-triangle ball in the same place.
    @MainActor static func stage() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.game.register(mesh: ball(segments: 128, rings: 96, bump: 0.03), as: "dense")
        editor.game.register(mesh: ball(segments: 16, rings: 8, bump: 0), as: "light")
        try editor.game.upsert(Entity(id: "Rock", mesh: "dense", position: D3(0, 1, 0)))
        try editor.game.upsert(Entity(id: "Rock low", mesh: "light", position: D3(0, 1, 0)))
        editor.game.camera = Camera(position: D3(0, 1.4, 3), yaw: 0, pitch: -0.12)
        editor.choose(.entity("Rock low"))
        return editor
    }

    static func ball(segments: Int, rings: Int, bump: Float) -> Mesh {
        var vertices: [Vertex] = [], indices: [UInt32] = []
        for j in 0...rings {
            for i in 0...segments {
                let theta = Float.pi * Float(j) / Float(rings), phi = 2 * Float.pi * Float(i) / Float(segments)
                let ring = j == 0 || j == rings ? 0 : sinf(theta)
                let d = V3(ring * cosf(phi), j == rings ? -1 : cosf(theta), ring * sinf(phi))
                let r = 0.5 * (1 + bump * sinf(9 * d.x) * sinf(9 * d.y) * sinf(9 * d.z))
                vertices.append(Vertex(position: d * r, normal: d, uv: V2(Float(i) / Float(segments), Float(j) / Float(rings))))
            }
        }
        // Each triangle is wound to face away from the centre.
        func add(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
            let pa = vertices[Int(a)].position, pb = vertices[Int(b)].position, pc = vertices[Int(c)].position
            indices += dot(cross(pb - pa, pc - pa), pa + pb + pc) > 0 ? [a, b, c] : [a, c, b]
        }
        let row = UInt32(segments + 1)
        for j in 0..<UInt32(rings) {
            for i in 0..<UInt32(segments) {
                let a = j * row + i, b = a + 1, c = a + row + 1, d = a + row
                if j > 0 { add(a, b, c) }
                if j < UInt32(rings) - 1 { add(a, c, d) }
            }
        }
        return (try? Mesh(vertices: vertices, indices: indices).recalculatingNormals()) ?? Mesh(vertices: vertices, indices: indices)
    }

    @MainActor private func wait(_ done: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<1500 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), "timed out", file: file, line: line)
    }

    @MainActor func testBakeRunsOffTheMainThreadAndAssignsTheSetInOneStep() async throws {
        let editor = try Self.stage()
        editor.openDetailBake()
        let session = try XCTUnwrap(editor.detailBake)
        XCTAssertEqual(session.low, "Rock low")
        XCTAssertEqual(session.high, ["Rock"], "the object in the same place is picked as the source")
        XCTAssertEqual(session.candidates(editor.game), ["Rock"])
        try await wait { !session.outline.isEmpty }
        // Every cage edge lies outside the light ball, pushed out by the automatic offset.
        let radii = session.outline.flatMap { [length($0.0), length($0.1)] }
        XCTAssertGreaterThan(radii.min() ?? 0, 0.49)
        XCTAssertLessThan(radii.max() ?? 1, 0.56)
        let automatic = session.outline.count
        try captureViewport(editor, name: "bake-cage")
        session.automaticCage = false
        session.cageDistance = 0.1
        try await wait { session.outline.contains { length($0.0) > 0.58 } }
        XCTAssertEqual(session.outline.count, automatic)
        session.automaticCage = true

        session.width = 256
        session.height = 128
        session.extra = [.height]
        let estimate = try XCTUnwrap(session.estimate())
        XCTAssertGreaterThan(estimate.seconds, 0)
        let steps = editor.history.undo.count
        session.start()
        XCTAssertNotNil(session.progress, "the bake is still running when start returns")
        try await wait { !session.running }
        XCTAssertNil(editor.message)
        let report = try XCTUnwrap(session.report)
        // The pole rows are half quads, so the charts fill 7/8 of the square.
        XCTAssertGreaterThan(report.coverage, 0.87)
        XCTAssertEqual(report.missed, 0)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        let item = try XCTUnwrap(editor.game.entities["Rock low"])
        XCTAssertEqual(item.normalMap, "light Bake/normal")
        XCTAssertEqual(item.orm, "light Bake/orm")
        XCTAssertEqual(item.texture, "light Bake/color")
        XCTAssertEqual(editor.game.meridianAssets["light Bake/height"]?.kind, "height")
        XCTAssertEqual(editor.game.texture("light Bake/normal")?.levels.first?.width, 256)
        editor.undo()
        XCTAssertNil(editor.game.entities["Rock low"]?.normalMap)
        XCTAssertNil(editor.game.meridianAssets["light Bake/normal"])

        try capture(DetailBakePanel(editor: editor, session: session), name: "bake-panel")
        editor.closeDetailBake()
        XCTAssertNil(editor.detailBake)
    }

    @MainActor func testCancelLeavesTheSceneAlone() async throws {
        let editor = try Self.stage()
        editor.openDetailBake()
        let session = try XCTUnwrap(editor.detailBake)
        session.width = 4096
        session.height = 4096
        session.samples = 16
        let steps = editor.history.undo.count
        session.start()
        session.cancel()
        try await wait { !session.running }
        XCTAssertNil(editor.message, "a cancel is not an error")
        XCTAssertNil(session.report)
        XCTAssertEqual(editor.history.undo.count, steps)
        XCTAssertNil(editor.game.meridianAssets["light Bake/color"])
        XCTAssertNil(editor.game.entities["Rock low"]?.texture)
    }

    @MainActor func testRefusalsAreReportedBeforeAnyWork() throws {
        let editor = try Self.stage()
        editor.openDetailBake()
        let session = try XCTUnwrap(editor.detailBake)
        session.high = []
        session.start()
        XCTAssertFalse(session.running)
        XCTAssertEqual(editor.message, "Pick at least one high object to bake from")
        XCTAssertTrue(session.outline.isEmpty)
    }

    /// The scene from the editor's camera with the cage drawn over it, as the viewport shows it.
    @MainActor private func captureViewport(_ editor: Editor, name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["MERIDIAN_BAKE_PICTURES"] else { return }
        let settings = try RenderSettings(width: 640, height: 400)
        let frame = SoftwareRenderer().render(editor.game.scene(from: editor.game.camera), settings: settings)
        let bytes = frame.rgba8(settings: settings)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 400, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                    bytesPerRow: 640 * 4, bitsPerPixel: 32))
        bytes.withUnsafeBufferPointer { bitmap.bitmapData?.update(from: $0.baseAddress!, count: bytes.count) }
        let image = NSImage(size: NSSize(width: 640, height: 400), flipped: true) { rect in
            bitmap.draw(in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
            DetailBakeOverlay.draw(editor, view: ViewRays(camera: editor.game.camera, size: V2(640, 400)))
            return true
        }
        let png = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    /// Lay the panel out at the inspector's width; with MERIDIAN_BAKE_PICTURES set, save it there as a PNG.
    @MainActor private func capture(_ panel: some View, name: String) throws {
        let view = NSHostingView(rootView: panel.font(.system(size: 12)).frame(width: 295, height: 900))
        view.frame.size = CGSize(width: 295, height: 900)
        view.layoutSubtreeIfNeeded()
        guard let folder = ProcessInfo.processInfo.environment["MERIDIAN_BAKE_PICTURES"],
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
}
#endif
