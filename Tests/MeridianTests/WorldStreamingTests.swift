import Foundation
import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class WorldStreamingTests: XCTestCase {
    private func prop(_ id: String, _ position: D3, mesh: String = "cube") -> Entity {
        var e = Entity(id: id, mesh: mesh, position: position)
        e.streamed = true
        return e
    }

    private func world() throws -> Game {
        let game = Game(terrain: false)
        try game.setWorldStreaming(WorldStreaming(cellSize: 16, detailDistance: 10, range: 20, hysteresis: 2))
        try game.upsert(prop("marker", D3(0, 0, -10)))
        return game
    }

    /// Only tests drain the serial worker. A frame never waits for a page.
    private func settle(_ game: Game, at z: Double) throws -> WorldFrame {
        game.camera.position.z = z
        for _ in 0...8 {
            let frame = try XCTUnwrap(game.scene(aspect: 1).worldFrame)
            if frame.pending == 0 { return frame }
            WorldTicket.worker.sync {}
        }
        throw SceneError.invalidSnapshot(reason: "World cells did not settle within the fixture's request count")
    }

    func testDetailAndRangeHysteresisAcrossSmallReversals() throws {
        let game = try world()
        let cold = try XCTUnwrap(game.scene().worldFrame)
        XCTAssertEqual(cold.stalls, 1)
        XCTAssertEqual(cold.draws, 1)
        let hot = try settle(game, at: 0)
        XCTAssertEqual(hot.cells.first?.state, .detail)
        for z in [0.6, 0.4, 1.4, 0.6, 1.3] {
            let frame = try settle(game, at: z)
            XCTAssertEqual(frame.cells.first?.state, .detail)
            XCTAssertEqual(frame.loads + frame.evictions + frame.stalls, 0)
        }
        XCTAssertEqual(try settle(game, at: 2.6).cells.first?.state, .proxy)
        XCTAssertEqual(try settle(game, at: 0.6).cells.first?.state, .proxy)
        XCTAssertEqual(try settle(game, at: 0.4).cells.first?.state, .detail)
        _ = try settle(game, at: 9)
        XCTAssertEqual(try settle(game, at: 10.7).cells.count, 1)
        XCTAssertEqual(try settle(game, at: 12.6).evictions, 1)
        XCTAssertEqual(try settle(game, at: 10.7).cells.count, 0)
    }

    func testBoundsVisibilityAndLargeCoordinatesPreserveLocalSeparation() throws {
        let game = Game(terrain: false)
        let base = 1_000_000_000_000.0
        game.camera.position.x = base
        try game.setWorldStreaming(WorldStreaming(cellSize: 32, detailDistance: 16, range: 36))
        try game.upsert(prop("a", D3(base + 1, 0, -6)))
        try game.upsert(prop("b", D3(base + 1.125, 0, -6)))
        try game.upsert(prop("behind", D3(base, 0, 9)))
        try game.upsert(prop("side", D3(base - 25, 0, -3)))
        var span = prop("span", D3(base, 0, -40))
        span.scale.z = 60
        try game.upsert(span)
        let frame = try settle(game, at: 0)
        XCTAssertEqual(frame.manifestCount, 4)
        XCTAssertEqual(frame.objects, 3) // The long prop reaches within 10 m.
        XCTAssertEqual(frame.draws, 2)
        let scene = game.scene(aspect: 1)
        let batch = try XCTUnwrap(scene.allDraws.first { $0.mesh.vertexCount == Mesh.cube().vertexCount * 2 })
        XCTAssertEqual(batch.offset.x, 1.0625, accuracy: 0.00001)
        XCTAssertEqual(batch.mesh.bounds.high.x - batch.mesh.bounds.low.x, 1.125, accuracy: 0.00001)
        game.camera.yaw = .pi
        let turn = try XCTUnwrap(game.scene(aspect: 1).worldFrame)
        XCTAssertEqual(turn.objects, 1)
        XCTAssertTrue(turn.cells.contains { $0.state == .retained })
        XCTAssertEqual(turn.evictions, 0)
    }

    func testSharedTextureBatchesKeepForkedUVsSeparate() throws {
        let game = Game(terrain: false)
        try game.setWorldStreaming(WorldStreaming())
        let texture = try Texture2D(width: 2, height: 1, pixels: [V4(1, 0, 0, 1), V4(0, 1, 0, 1)])
        let plain = Material(albedo: texture)
        var forked = plain
        forked.forked = true
        let cube = Mesh.cube()
        var vertices = cube.vertices
        vertices[0].fork = try XCTUnwrap(Vertex.Fork(difference: V2(0.5, 0), weight: 0.5))
        let branch = Mesh(vertices: vertices, indices: cube.indices)
        game.register(model: Model(parts: [.init(mesh: cube, material: plain)]), as: "plain")
        game.register(model: Model(parts: [.init(mesh: branch, material: forked)]), as: "branch")
        try game.upsert(prop("a", D3(0, 0, -8), mesh: "plain"))
        try game.upsert(prop("b", D3(1, 0, -8), mesh: "branch"))
        try game.upsert(prop("c", D3(2, 0, -8), mesh: "plain"))

        let frame = try settle(game, at: 0)
        XCTAssertEqual(frame.cells.map(\.state), [.detail])
        XCTAssertEqual(frame.draws, 2)
        let draws = game.scene(aspect: 1).allDraws
        XCTAssertEqual(draws.first { !$0.material.forked }?.mesh.indexCount, 2 * cube.indexCount)
        let branchDraw = try XCTUnwrap(draws.first { $0.material.forked })
        XCTAssertEqual(branchDraw.mesh.vertices.map(\.fork), vertices.map(\.fork))
    }

    func testVisibleNearestFirstUnderBothBudgetsAndNoOversizeSubmission() throws {
        let game = Game(terrain: false)
        for i in 0..<8 { try game.upsert(prop("post\(i)", D3(0, 0, -6 - Double(i) * 8))) }
        let cube = Mesh.cube().pageBytes
        var policy = WorldStreaming(cellSize: 4, detailDistance: 80, range: 90, cpuBytes: 1 << 20,
                                    gpuBytes: max(4096, cube * 3), maxPending: 1)
        try game.setWorldStreaming(policy)
        let first = try XCTUnwrap(game.scene(aspect: 1).worldFrame)
        XCTAssertEqual(first.pending, 1)
        XCTAssertEqual(first.cells.first?.center.z, -6)
        let settled = try settle(game, at: 0)
        XCTAssertGreaterThan(settled.limited, 0)
        XCTAssertLessThanOrEqual(settled.gpuBytes, policy.gpuBytes)
        XCTAssertEqual(settled.cells.first?.state, .detail)
        XCTAssertEqual(settled.cells.last?.state, .limited)
        XCTAssertEqual(settled.objects, 8)
        policy.cpuBytes = 4096
        policy.gpuBytes = 1 << 20
        try game.setWorldStreaming(policy)
        let lowCPU = try settle(game, at: 0)
        XCTAssertLessThanOrEqual(lowCPU.cpuBytes, policy.cpuBytes)
        XCTAssertGreaterThan(lowCPU.limited, 0)
        XCTAssertLessThanOrEqual(lowCPU.gpuBytes, policy.gpuBytes)
        XCTAssertEqual(lowCPU.stalls, 0)

        // One cell is too large for either level. Use just the shared proxy
        // even after the worker drains, never enqueue an impossible job.
        policy.cellSize = 128
        try game.setWorldStreaming(policy)
        let denied = try settle(game, at: 0)
        XCTAssertEqual(denied.cells.map(\.state), [.limited])
        XCTAssertEqual(denied.gpuBytes, cube)
        XCTAssertEqual(denied.pending, 0)
        XCTAssertEqual(denied.draws, 8)
    }

    func testGameplayStepsKeepPendingAndResidentPages() throws {
        let game = try world()
        try game.upsert(Entity(id: "zone", position: D3(0, 1, 0), scale: V3(4, 2, 4), body: Body(kind: .trigger)))
        var lamp = prop("lamp", D3(0, 2, -3))
        lamp.hidden = true
        try game.upsert(lamp)
        try game.setTrigger(TriggerBinding(enter: TriggerAction(show: "lamp")), on: "zone")
        try game.setLogic(LogicGraph(name: "Switch", nodes: [
            LogicNode("press", .interact, next: "delay"),
            LogicNode("delay", .wait, next: "off", value: .integer(2)),
            LogicNode("off", .action, action: TriggerAction(hide: "lamp"))
        ]), on: "zone")
        game.setView(.firstPerson, at: .zero)

        let camera = Camera(position: .zero)
        XCTAssertEqual(game.scene(from: camera).worldFrame?.pending, 1)
        WorldTicket.worker.sync {}
        XCTAssertTrue(game.interact())
        for step in 1...3 {
            game.step()
            let scene = game.scene(from: camera)
            let frame = try XCTUnwrap(scene.worldFrame)
            XCTAssertEqual(frame.cells.first?.state, .detail)
            XCTAssertEqual(frame.loads, step == 1 ? 1 : 0)
            XCTAssertEqual(frame.pending, 0)
            XCTAssertEqual(scene.allDraws.contains { $0.object == ObjectMatte.id("lamp") }, step < 3)
        }
    }

    func testEditingGameplayTargetsUpdatesStreamingEligibility() throws {
        let game = try world()
        try game.upsert(Entity(id: "zone", position: .zero, body: Body(kind: .trigger)))
        let hide = TriggerAction(hide: "marker")
        XCTAssertEqual(game.scene().worldFrame?.manifestCount, 1)
        try game.setTrigger(TriggerBinding(enter: hide), on: "zone")
        XCTAssertEqual(game.scene().worldFrame?.manifestCount, 0)
        try game.setTrigger(nil, on: "zone")
        XCTAssertEqual(game.scene().worldFrame?.manifestCount, 1)
        try game.setLogic(LogicGraph(name: "Switch", nodes: [
            LogicNode("enter", .enter, next: "off"),
            LogicNode("off", .action, action: hide)
        ]), on: "zone")
        XCTAssertEqual(game.scene().worldFrame?.manifestCount, 0)
        try game.setLogic(nil, on: "zone")
        XCTAssertEqual(game.scene().worldFrame?.manifestCount, 1)
    }

    func testChangingTheSceneAndEditingCannotResurrectACompletedTicket() throws {
        let game = try world()
        let old = try game.save()
        XCTAssertEqual(game.scene().worldFrame?.pending, 1)
        weak var retired = game.worldPager
        let replacement = try world()
        try replacement.upsert(prop("marker", D3(0, 0, -400)))
        let next = try replacement.save()
        try game.load(next)
        XCTAssertNil(retired)
        WorldTicket.worker.sync {}
        let after = try XCTUnwrap(game.scene().worldFrame)
        XCTAssertEqual(after.objects, 0)
        XCTAssertEqual(after.loads, 0)
        XCTAssertEqual(try game.save(), next)
        try game.load(old)
        _ = game.scene()
        try game.upsert(prop("marker", D3(0, 0, -8)))
        WorldTicket.worker.sync {}
        XCTAssertEqual(game.scene().worldFrame?.loads, 0)
        XCTAssertEqual(try settle(game, at: 0).cells.first?.center.z, -8)
        try game.upsert(Entity(id: "new", position: D3(0, 0, -4)))
        XCTAssertEqual(game.scene().worldFrame?.directObjects, 1)
    }

    func testSelectedAttachedAndCameraTargetsStayDirectAndSolverSurvivesTravel() throws {
        let game = try world()
        try game.upsert(prop("anchor", D3(0, 0, -4)))
        try game.upsert(Entity(id: "bag", position: .zero, parent: "anchor"))
        try game.upsert(prop("focus", D3(0, 0, -5)))
        var lens = Entity(id: "lens", position: .zero)
        lens.camera = CameraRig(focusTarget: "focus")
        try game.upsert(lens)
        var floor = prop("floor", D3(0, -0.5, 0))
        floor.solid = true
        floor.scale = V3(4, 1, 4)
        try game.upsert(floor)
        var box = prop("box", D3(0, 0.5, 0))
        box.body = Body(restitution: 0)
        try game.upsert(box)
        let comparison = try game.fork()
        try comparison.setWorldStreaming(nil)
        game.step(ticks: 60)
        comparison.step(ticks: 60)
        let eye = Camera(position: D3(500, 0, 0))
        let frame = try XCTUnwrap(game.scene(from: eye, pinned: ["marker"]).worldFrame)
        XCTAssertEqual(frame.directObjects, 7)
        XCTAssertEqual(frame.manifestCount, 0)
        XCTAssertEqual(game.scene(from: eye).worldFrame?.manifestCount, 1)
        XCTAssertEqual(game.scene(from: eye).worldFrame?.objects, 0)
        game.step(ticks: 60)
        comparison.step(ticks: 60)
        XCTAssertEqual(game.entities["box"], comparison.entities["box"])
        XCTAssertEqual(game.contacts, comparison.contacts)
        XCTAssertFalse(game.contacts.isEmpty)
        XCTAssertEqual(game.entities["lens"]?.camera?.focusTarget, "focus")
        XCTAssertEqual(game.worldEntity("bag")?.position, D3(0, 0, -4))
        XCTAssertEqual(game.scene(from: eye, forRender: true).allDraws.count, 6)
    }

    func testLegacyRoundTripAndBudgetValidation() throws {
        let legacy = Game(terrain: false)
        try legacy.upsert(Entity(id: "a", position: D3(0, 0, -999)))
        let data = try legacy.save()
        let restored = Game(terrain: false)
        try restored.load(data)
        XCTAssertNil(restored.worldStreaming)
        XCTAssertNil(restored.scene().worldFrame)
        XCTAssertEqual(try restored.save(), data)
        XCTAssertThrowsError(try restored.setWorldStreaming(WorldStreaming(detailDistance: 50, range: 10)))
        XCTAssertThrowsError(try restored.setWorldStreaming(WorldStreaming(cpuBytes: 1)))
        XCTAssertNil(restored.worldStreaming)
        let game = try world()
        let before = try game.save()
        _ = try settle(game, at: 0)
        XCTAssertEqual(try game.save(), before)
        let copy = try game.fork()
        XCTAssertEqual(copy.worldStreaming, game.worldStreaming)
        XCTAssertNil(copy.worldPager)
        XCTAssertEqual(copy.entities["marker"]?.streamed, true)
    }

    func testFrameProfileCountsOnlyTimedFramesWithoutChangingOriginal() throws {
        let game = try world()
        let before = try game.save()
        let renderer = SoftwareRenderer()
        let report = try FrameProfile.measure(game, frames: 3, warmup: 0, settings: RenderSettings(width: 64, height: 36),
                                              renderer: "Software") { scene, settings in
            WorldTicket.worker.sync {}
            return renderer.render(scene, settings: settings)
        }
        let profile = try XCTUnwrap(report.world)
        XCTAssertEqual(profile.loads, 1)
        XCTAssertEqual(profile.stalls, 1)
        XCTAssertEqual(profile.draws, 3)
        XCTAssertGreaterThan(profile.maxCPUBytes, 0)
        XCTAssertGreaterThan(profile.maxGPUBytes, 0)
        XCTAssertNil(game.worldPager)
        XCTAssertEqual(try game.save(), before)
    }

    func testTravelReplayRepeatsCrossingsAndReportsEvictions() throws {
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let level = try Data(contentsOf: examples.appendingPathComponent("WorldTravel.scene.json"))
        let data = try Data(contentsOf: examples.appendingPathComponent("WorldTravel.replay.json"))
        let replay = try JSONDecoder().decode(GameReplay.self, from: data)
        func travel() throws -> ([Int], [D3], Data) {
            let game = Game(terrain: false)
            try game.load(level)
            try game.playReplay(replay)
            var counts = [Int](), centers = [D3]()
            var totals = WorldProfile()
            for _ in 0..<replay.duration {
                game.step()
                let frame = try XCTUnwrap(game.scene(aspect: 1.8).worldFrame)
                totals.record(frame)
                XCTAssertLessThanOrEqual(frame.pending, 2)
                counts.append(frame.objects)
                centers.append(contentsOf: frame.cells.map(\.center))
                WorldTicket.worker.sync {}
            }
            XCTAssertEqual(game.tick, replay.duration)
            XCTAssertTrue(counts.contains(8))
            XCTAssertTrue(counts.contains(2))
            XCTAssertGreaterThan(totals.evictions, 0)
            XCTAssertGreaterThan(totals.loads, 0)
            XCTAssertGreaterThan(totals.draws, 0)
            XCTAssertGreaterThan(totals.stalls, 0)
            return (counts, centers, try game.save())
        }
        let a = try travel(), b = try travel()
        XCTAssertEqual(a.0, b.0)
        XCTAssertEqual(a.1, b.1)
        XCTAssertEqual(a.2, b.2)
    }
}
