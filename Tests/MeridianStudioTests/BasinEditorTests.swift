#if os(macOS)
import Meridian
import MetalKit
import SwiftUI
import XCTest
@testable import MeridianStudio

final class BasinEditorTests: XCTestCase {
    @MainActor private func stage() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.addBasin()
        return editor
    }

    @MainActor func testBasinDomainPatchAndMeshConversionUndo() throws {
        let editor = try stage()
        let item = try XCTUnwrap(editor.entity)
        let settings = try XCTUnwrap(item.basin)
        XCTAssertTrue(item.isFluid)
        XCTAssertNil(item.liquid)
        XCTAssertEqual(settings.point(at: .zero), settings.center(column: 0, row: 0))
        XCTAssertEqual(settings.point(at: V2(repeating: 1)), settings.center(column: settings.columns - 1, row: settings.rows - 1))
        let probe = settings.point(at: V2(0.25, 0.5))
        let initial = try XCTUnwrap(editor.game.basinState(item.id))
        XCTAssertEqual(initial.sample(at: probe, settings: settings)?.depth, settings.level)
        XCTAssertEqual(initial.sample(at: settings.point(at: V2(0.75, 0.5)), settings: settings)?.depth, 0)
        editor.updateBasin { $0.patches = [BasinPatch(center: probe, size: V2(repeating: 0.5), height: 1)] }
        let bed = try XCTUnwrap(editor.entity?.basin)
        XCTAssertEqual(editor.game.basinState(item.id)?.sample(at: probe, settings: bed)?.depth, 0)
        editor.editPatch(0) { $0.height = 0.1 }
        editor.undo()
        XCTAssertEqual(editor.entity?.basin, bed)
        editor.resizeBasin(axis: 0, cells: 2.5)
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.entity?.basin, bed)
        editor.message = nil
        editor.activate(.scale)
        XCTAssertNotEqual(editor.tool, .scale)
        editor.replaceMesh(with: "sphere")
        XCTAssertNil(editor.entity?.basin)
        editor.undo()
        XCTAssertEqual(editor.entity?.basin, bed)
        XCTAssertNil(editor.message)
    }

    @MainActor func testBedFromSelectedMeshKeepsPatchesAndCanBeUndoneOrCancelled() async throws {
        let editor = try stage()
        let item = try XCTUnwrap(editor.entity)
        let block = Entity(id: "Bank", position: item.position, scale: V3(1, 0.6, 1))
        try editor.game.upsert(block)
        XCTAssertEqual(editor.game.basinBedSources, ["Bank"])
        let patch = BasinPatch(center: V2(-1, 0), size: V2(0.25, 0.25), height: 0.25)
        editor.updateBasin { $0.patches = [patch] }
        let before = try editor.game.save()
        try await editor.bakeBasin(sources: ["Bank"], terrain: false)
        let baked = try XCTUnwrap(editor.entity?.basin)
        let bed = try XCTUnwrap(baked.bed)
        XCTAssertEqual(bed.count, baked.columns * baked.rows)
        XCTAssertEqual(bed[(baked.rows / 2) * baked.columns + baked.columns / 2], 0.3, accuracy: 0.00001)
        XCTAssertEqual(baked.patches, [patch])
        editor.undo()
        XCTAssertEqual(try editor.game.save(), before)
        editor.redo()
        XCTAssertEqual(editor.entity?.basin, baked)
        editor.updateBasin { $0.bed = nil }
        let job = Task { try await editor.bakeBasin(sources: ["Bank"], terrain: false) }
        job.cancel()
        do { try await job.value; XCTFail("Cancelled bake completed") }
        catch is CancellationError {}
        XCTAssertNil(editor.entity?.basin?.bed)
        editor.undo()
        XCTAssertEqual(editor.entity?.basin, baked)
    }

    @MainActor func testLiveProbeRotatesVolumeAndVelocityAndRestartRestoresTheReservoir() throws {
        let editor = try stage()
        editor.modify { $0.yaw = .pi / 2 }
        let tank = try XCTUnwrap(editor.entity)
        let settings = try XCTUnwrap(tank.basin)
        let point = settings.point(at: V2(0.21, 0.6))
        let xz = SIMD2(tank.position.x - Double(point.y), tank.position.z + Double(point.x))
        let start = try editor.game.save()
        let original = try XCTUnwrap(editor.game.basinReport(tank.id))
        XCTAssertEqual(try editor.disturbBasin(point: point, radius: 0.04, volume: 1), 0)
        editor.testPhysics()
        let added = try editor.disturbBasin(point: point, radius: 0.04, volume: 0.001, velocity: V2(1.5, 0))
        XCTAssertEqual(added, 0.001, accuracy: 1e-8)
        let probe = try XCTUnwrap(editor.game.basinSample(tank.id, at: xz))
        XCTAssertGreaterThan(probe.depth, settings.level)
        XCTAssertEqual(probe.velocity.x, 0, accuracy: 0.0001)
        XCTAssertEqual(probe.velocity.y, 1.5, accuracy: 0.0001)
        let removed = try editor.disturbBasin(point: point, radius: 0.04, volume: -0.0004)
        XCTAssertEqual(removed, -0.0004, accuracy: 1e-8)
        editor.game.step(ticks: 2)
        let after = try XCTUnwrap(editor.game.basinReport(tank.id))
        XCTAssertEqual(after.volume - original.volume, added + removed, accuracy: 0.00001)
        editor.restartPhysicsPreview()
        XCTAssertEqual(editor.game.basinReport(tank.id), original)
        editor.stopPhysicsPreview(apply: true)
        XCTAssertEqual(try editor.game.save(), start)
        XCTAssertNil(editor.message)
    }

    @MainActor func testChartAndPanelRenderAtNativeInspectorWidth() throws {
        let editor = try stage()
        let item = try XCTUnwrap(editor.entity)
        let settings = try XCTUnwrap(item.basin)
        let panel = BasinPanel(editor: editor, id: item.id, settings: settings)
        let host = NSHostingView(rootView: panel.font(.system(size: 12)).frame(width: 295)
            .fixedSize(horizontal: false, vertical: true))
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.frame.width, 295, accuracy: 1)
        XCTAssertGreaterThan(host.frame.height, 250)
        let state = try XCTUnwrap(editor.game.basinState(item.id))
        let test = BasinPreview(editor: editor, settings: settings, state: state)
        let preview = NSHostingView(rootView: test.frame(width: 265).fixedSize(horizontal: false, vertical: true))
        XCTAssertGreaterThan(preview.fittingSize.height, 140)
        XCTAssertFalse(editor.playing)
    }

    @MainActor func testClickedWaterAndMapProbeIdentifyTheSameRotatedCell() throws {
        let editor = try stage()
        editor.modify { $0.yaw = .pi / 2 }
        let tank = try XCTUnwrap(editor.entity)
        let settings = try XCTUnwrap(tank.basin)
        let local = settings.center(column: 7, row: 5)
        let point = tank.position + D3(-Double(local.y), Double(settings.level), Double(local.x))
        let before = try editor.game.save()
        editor.testPhysics()
        editor.game.camera = Camera(position: point + D3(0, 4, 0), pitch: -.pi / 2)
        let hit = try XCTUnwrap(editor.game.surfaceHit(uv: V2(0.5, 0.5), aspect: 1))
        editor.placeBasinProbe(hit)
        XCTAssertEqual(settings.point(at: editor.basinProbe), local)
        let marker = try XCTUnwrap(editor.basinProbePosition)
        XCTAssertLessThan(Meridian.length(V3(marker - point)), 0.00001)
        editor.togglePlay()
        XCTAssertEqual(try editor.game.save(), before)
    }

    @MainActor func testPhysicsCaptureUsesRequestedTickAndSameFrameTextureResidency() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let editor = try stage()
        let tank = try XCTUnwrap(editor.entity)
        let map = try Texture2D(width: 2, height: 2, pixels: Array(repeating: V4(0.7, 0.9, 1, 1), count: 4))
        editor.game.register(texture: map, as: "Reed")
        editor.modify { $0.texture = "Reed" }
        editor.setTextureBudget(16)
        editor.game.camera = Camera(position: tank.position + D3(-1.5, 4, 0.4), pitch: -.pi / 2)
        let before = try editor.game.save()
        let viewport = StageView(editor: editor, renderer: try AppleRenderer())
        defer { viewport.stop() }
        viewport.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        viewport.layoutSubtreeIfNeeded()
        let metal = try XCTUnwrap(viewport.subviews.compactMap { $0 as? MTKView }.first)
        metal.drawableSize = viewport.bounds.size
        try viewport.preparePhysicsCapture(ticks: 5, probe: V2(0.5, 0.5))
        XCTAssertTrue(metal.isPaused)
        XCTAssertNotNil(editor.basinProbePosition)
        _ = try viewport.renderCapture()
        XCTAssertEqual(editor.game.tick, 5)
        let usage = try XCTUnwrap(editor.textureUsage)
        XCTAssertEqual(usage.budgetBytes, 16 * 1_048_576)
        XCTAssertGreaterThan(usage.residentBytes, 0)
        editor.togglePlay()
        XCTAssertEqual(try editor.game.save(), before)
    }
}
#endif
