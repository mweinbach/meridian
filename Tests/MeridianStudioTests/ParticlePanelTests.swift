#if os(macOS)
import AppKit
import Meridian
import XCTest
@testable import MeridianStudio

final class ParticlePanelTests: XCTestCase {
    @MainActor private func makeEditor() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        return editor
    }

    @MainActor func testAddEditBurstResetUndoAndOverlay() async throws {
        let editor = try makeEditor()

        editor.addParticleSystem()
        let id = try XCTUnwrap(editor.entity?.id)
        XCTAssertNotNil(editor.game.entities[id]?.particles)
        XCTAssertGreaterThan(try editor.game.particleReport(for: id).aliveCount, 0)

        let undoBefore = editor.history.undo.count
        let bad = ParticleSystem(maxParticles: 0)
        XCTAssertNotNil(editor.setParticleSystem(bad))
        XCTAssertEqual(editor.history.undo.count, undoBefore)

        var updated = try XCTUnwrap(editor.game.entities[id]?.particles)
        updated.shape = .cone(angle: 0.5, radius: 0.3)
        updated.blend = .additive
        XCTAssertNil(editor.setParticleSystem(updated))
        XCTAssertEqual(editor.game.entities[id]?.particles?.blend, .additive)

        let beforeBurst = try editor.game.particleReport(for: id).totalSpawned
        editor.burstSelectedParticles(count: 16)
        XCTAssertEqual(try editor.game.particleReport(for: id).totalSpawned, beforeBurst + 16)

        editor.resetSelectedParticleSystem()
        XCTAssertEqual(try editor.game.particleReport(for: id).stepTick, updated.prewarmTicks)

        // Render emitter overlays into a bitmap (cone, sphere, box, surfaceMesh, point) and verify non-empty strokes.
        let cam = editor.game.camera
        let fwd = D3(cam.forward * 5.0)
        let rgt = D3(cam.right)
        let basePos = cam.position + fwd
        let extraShapes: [(String, ParticleEmitterShape, D3, ParticleBlend)] = [
            ("ov_point", .point, basePos - rgt * 2.2, .alpha),
            ("ov_sphere", .sphere(radius: 0.45), basePos - rgt * 1.1, .alpha),
            ("ov_cone", .cone(angle: 0.45, radius: 0.25), basePos, .additive),
            ("ov_box", .box(extents: V3(0.7, 0.5, 0.7)), basePos + rgt * 1.1, .alpha),
            ("ov_mesh", .surfaceMesh, basePos + rgt * 2.2, .alpha),
        ]
        var overlayIDs: [String] = []
        for (name, shape, pos, blend) in extraShapes {
            var e = Entity(id: name, mesh: "cube", position: pos, scale: V3(0.6, 0.6, 0.6), hidden: true)
            e.particles = ParticleSystem(shape: shape, blend: blend)
            try editor.game.upsert(e)
            overlayIDs.append(name)
        }
        editor.picked = Set(overlayIDs.map(Selection.entity))
        let width = 640, height = 280
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32
        ))
        let baseCtx = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        let cg = baseCtx.cgContext
        cg.setFillColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1)
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        cg.translateBy(x: 0, y: CGFloat(height))
        cg.scaleBy(x: 1, y: -1)
        let flipped = NSGraphicsContext(cgContext: cg, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = flipped
        let view = ViewRays(camera: cam, size: V2(Float(width), Float(height)))
        ParticleOverlay.draw(editor, view: view)
        flipped.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        var litPixels = 0
        for y in 0..<height {
            for x in 0..<width {
                if let c = rep.colorAt(x: x, y: y), c.redComponent > 0.25 || c.greenComponent > 0.25 || c.blueComponent > 0.25 {
                    litPixels += 1
                }
            }
        }
        XCTAssertGreaterThan(litPixels, 200, "ParticleOverlay should draw visible guide strokes")

        if let dumpDir = ProcessInfo.processInfo.environment["PARTICLE_DUMP_DIR"],
           let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: dumpDir).appendingPathComponent("studio_overlay.png"))
        }

        // Remove temporary overlay entities and restore selection before checking undo/redo.
        for name in overlayIDs { editor.game.remove(name) }
        editor.picked = []
        editor.choose(.entity(id))

        // Undo edit and creation, then redo.
        editor.undo()
        XCTAssertEqual(editor.game.entities[id]?.particles?.blend, .alpha)
        editor.undo()
        XCTAssertNil(editor.game.entities[id])
        editor.redo()
        editor.redo()
        XCTAssertEqual(editor.game.entities[id]?.particles?.blend, .additive)
    }
}
#endif
