import Foundation
import XCTest
@testable import Meridian

final class DeformableSceneTests: XCTestCase {
    /// One of each kind, all of them touching something: a cloth falling on
    /// a ball, a rope swinging a box, a jelly on the floor under the wind.
    private func yard() throws -> Game {
        let game = try deformableStage()
        try game.upsert(Entity(id: "ball", position: D3(0, 0.55, 0), body: Body(kind: .kinematic, shape: .sphere)))
        try addCloth(game, cells: 10, at: D3(0, 1.3, 0), Deformable(kind: .cloth, selfCollision: true))
        try game.upsert(Entity(id: "box", position: D3(5, 3, 0), scale: V3(0.4, 0.4, 0.4), body: Body(mass: 5)))
        var rope = Entity(id: "rope", position: D3(3.5, 3, 0))
        rope.deformable = Deformable(kind: .rope, pins: [DeformablePin(vertices: [0]), DeformablePin(vertices: [12], to: "box", attach: true)],
                                     rope: DeformableRope(points: [.zero, D3(1.5, 0, 0)], segments: 12))
        try game.upsert(rope)
        var jelly = Entity(id: "jelly", position: D3(-4, 1.2, 0), roll: 0.3)
        jelly.deformable = Deformable(kind: .soft)
        try game.upsert(jelly)
        game.environment.weather = Weather(wind: V3(2, 0, 1))
        try game.setCutscene(Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 3, 9), yaw: 0, pitch: -0.2)]),
                             named: "take")
        return game
    }

    func testTwoRunsAForkAndASaveAndLoadAreBitIdentical() throws {
        let game = try yard(), again = try yard()
        game.step(ticks: 25)
        again.step(ticks: 25)
        let midpoint = try game.save()
        XCTAssertEqual(midpoint, try again.save(), "two runs of one scene")
        let forked = try game.fork()
        XCTAssertEqual(try forked.save(), midpoint)
        XCTAssertEqual(try game.save(), midpoint, "forking and saving leave the game as it was")
        let loaded = Game(terrain: false)
        loaded.usesRecordedAudio = false
        loaded.register(mesh: gridMesh(cells: 10), as: "sheet10")
        try loaded.load(midpoint)
        XCTAssertEqual(try loaded.save(), midpoint)
        // Drawing between ticks must not change what is simulated.
        for _ in 0..<35 {
            game.step()
            forked.step()
            loaded.step()
            _ = loaded.scene(indirect: false)
        }
        let end = try game.save()
        XCTAssertEqual(try forked.save(), end, "a fork continues identically")
        XCTAssertEqual(try loaded.save(), end, "so does a loaded save")
        XCTAssertNotEqual(end, midpoint)
        for id in ["cloth", "rope", "jelly"] {
            XCTAssertNotEqual(game.deformables.states[id]?.points, try yard().deformableParticles(id), "\(id) has moved")
        }
        XCTAssertEqual(game.deformableParticles("cloth"), loaded.deformableParticles("cloth"))
    }

    func testABakedCachePlaysBackTheParticlesSteppingGives() throws {
        let game = try yard()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("deformables-\(UUID().uuidString).mcache")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let source = SimulationCacheSource(sequence: "take")
        let report = try SimulationCache.bake(game, source: source, frames: 41, to: url, options: SimulationBakeOptions(keyInterval: 8))
        XCTAssertTrue(report.lossless)
        let stepped = try game.cacheStart(source), player = try SimulationCachePlayer(url: url, scene: game)
        var particles = [[String: [D3]]](), saves = [Data](), columns = [SimulationColumns]()
        for tick in 0...40 {
            if tick > 0 { stepped.step() }
            particles.append(Dictionary(uniqueKeysWithValues: try ["cloth", "rope", "jelly"].map {
                ($0, try XCTUnwrap(stepped.deformableParticles($0)))
            }))
            saves.append(try stepped.save())
            columns.append(try stepped.simulationColumns())
        }
        for tick in [40, 5, 17, 16, 1, 33] {
            let frame = try player.seek(tick)
            for id in ["cloth", "rope", "jelly"] {
                XCTAssertEqual(frame.deformableParticles(id), particles[tick][id], "\(id) at frame \(tick)")
            }
            XCTAssertEqual(try frame.save(), saves[tick], "frame \(tick)")
        }
        let resumed = try player.seek(20).fork()
        resumed.step(ticks: 20)
        XCTAssertEqual(try resumed.save(), saves[40], "a cached frame continues like the stepped game")
        // Between two ticks the particles lie between their places at both.
        let view = try game.fork()
        try view.restoreSimulation(SimulationBlend.blend(columns[12], columns[13], 0.25), blended: true)
        for id in ["cloth", "rope", "jelly"] {
            let a = try XCTUnwrap(particles[12][id]), b = try XCTUnwrap(particles[13][id])
            let shown = try XCTUnwrap(view.deformableParticles(id))
            XCTAssertNotEqual(a, b)
            for i in a.indices { XCTAssertLessThan((shown[i] - (a[i] + (b[i] - a[i]) * 0.25)).norm, 1e-12) }
            // What is drawn is that state: one mesh vertex for each of the source's.
            let entity = try XCTUnwrap(view.presentedEntity(id)), draw = try XCTUnwrap(view.draws(for: entity).first)
            XCTAssertFalse(draw.mesh.vertices.contains { !$0.position.x.isFinite })
        }
    }

    func testOnlyScenesWithDeformablesSaveAnythingNew() throws {
        let plain = try deformableStage()
        try plain.upsert(Entity(id: "crate", position: D3(0, 2, 0), body: Body(mass: 1)))
        plain.step(ticks: 3)
        let text = String(decoding: try plain.save(), as: UTF8.self)
        XCTAssertFalse(text.contains("deformable"), "a scene without deformables saves no trace of them")
        let made = try deformableStage()
        try addCloth(made, cells: 4, at: D3(0, 1, 0))
        let before = String(decoding: try made.save(), as: UTF8.self)
        XCTAssertTrue(before.contains("\"deformable\""))
        XCTAssertFalse(before.contains("deformableStates"), "nothing has moved yet, so no particles are saved")
        XCTAssertFalse(before.contains("\"substeps\""), "settings left at their defaults are absent")
        made.step()
        XCTAssertTrue(String(decoding: try made.save(), as: UTF8.self).contains("deformableStates"))
        // A save whose particles are not the mesh's is refused whole.
        var broken = try JSONSerialization.jsonObject(with: try made.save()) as! [String: Any]
        var states = broken["deformableStates"] as! [String: Any], cloth = states["cloth"] as! [String: Any]
        cloth["points"] = Array((cloth["points"] as! [Any]).dropLast())
        states["cloth"] = cloth
        broken["deformableStates"] = states
        let other = try deformableStage()
        other.register(mesh: gridMesh(cells: 4), as: "sheet4")
        XCTAssertThrowsError(try other.load(try JSONSerialization.data(withJSONObject: broken)))
        XCTAssertNoThrow(try other.load(try made.save()))
    }

    func testWhatCannotBeADeformableIsRefusedWithAReason() throws {
        let game = try deformableStage()
        game.register(mesh: gridMesh(cells: 4), as: "sheet")
        try game.upsert(Entity(id: "post", position: D3(3, 0.5, 0), solid: true))
        try game.upsert(Entity(id: "crate", position: D3(5, 0.5, 0), body: Body(mass: 1)))
        func fault(_ edit: (inout Entity) -> Void) -> DeformableFault? {
            var entity = Entity(id: "thing", mesh: "sheet", position: D3(0, 2, 0))
            entity.deformable = Deformable(kind: .cloth)
            edit(&entity)
            let found = game.deformableFault(for: entity)
            XCTAssertEqual(found == nil, (try? game.upsert(entity)) != nil, "upsert agrees with the reason given")
            game.remove("thing")
            return found
        }
        XCTAssertNil(fault { _ in })
        XCTAssertEqual(fault { $0.deformable?.kind = .soft }, .open)
        XCTAssertNil(fault { $0.mesh = "cube"; $0.deformable?.kind = .soft })
        XCTAssertEqual(fault { $0.deformable?.pins = [DeformablePin(vertices: [25])] }, .pinOutOfRange(25))
        XCTAssertEqual(fault { $0.deformable?.pins = [DeformablePin(vertices: [0, 1]), DeformablePin(vertices: [1])] }, .pinnedTwice(1))
        XCTAssertEqual(fault { $0.deformable?.pins = [DeformablePin(vertices: [0], to: "nobody")] }, .missingTarget("nobody"))
        XCTAssertEqual(fault { $0.deformable?.pins = [DeformablePin(vertices: [0], to: "thing")] }, .ownTarget)
        XCTAssertEqual(fault { $0.deformable?.pins = [DeformablePin(vertices: [0], to: "post", attach: true)] }, .notDynamic("post"))
        XCTAssertNil(fault { $0.deformable?.pins = [DeformablePin(vertices: [0], to: "crate", attach: true)] })
        XCTAssertEqual(fault { $0.body = Body(mass: 1) }, .conflict("a body or a solid collider"))
        XCTAssertEqual(fault { $0.cloth = ClothSettings() }, .conflict("cloth, garment or hair settings"))
        XCTAssertEqual(fault { $0.deformable?.stiffness = 0.5 }, .settings, "a soft body's option on a cloth")
        XCTAssertEqual(fault { $0.deformable?.substeps = 0 }, .settings)
        XCTAssertEqual(fault { $0.deformable?.rope = DeformableRope(points: [.zero, D3(1, 0, 0)], segments: 4) }, .settings)
        XCTAssertEqual(fault { $0.deformable = Deformable(kind: .rope) }, .settings, "a rope needs its path")
        // What a pin holds on to cannot be removed from under it.
        var flag = Entity(id: "flag", mesh: "sheet", position: D3(5, 2, 0))
        flag.deformable = Deformable(kind: .cloth, pins: [DeformablePin(vertices: [0], to: "crate")])
        try game.upsert(flag)
        XCTAssertFalse(game.remove("crate"))
        XCTAssertTrue(game.remove("flag"))
        XCTAssertTrue(game.remove("crate"))
    }

    func testEditsKeepTheParticlesUnlessTheShapeOrPlaceChanges() throws {
        let game = try deformableStage()
        var cloth = try addCloth(game, cells: 6, at: D3(0, 1, 0))
        game.step(ticks: 20)
        let fallen = try XCTUnwrap(game.deformableParticles("cloth"))
        cloth.deformable?.friction = 1
        cloth.deformable?.density = 2
        cloth.deformable?.pins = [DeformablePin(vertices: [0])]
        try game.upsert(cloth)
        XCTAssertEqual(game.deformableParticles("cloth"), fallen, "a new material or pin keeps the particles where they are")
        XCTAssertEqual(try XCTUnwrap(game.deformableReport("cloth")).mass, 2 * 4, accuracy: 1e-9)
        cloth.position.x = 3
        try game.upsert(cloth)
        let moved = try XCTUnwrap(game.deformableParticles("cloth"))
        XCTAssertEqual(moved.map(\.y), [Double](repeating: 1, count: 49), "moving the entity starts again from the rest shape")
        XCTAssertEqual(moved[0].x, 2, accuracy: 1e-12)
        // The drawn mesh has the source's vertices, moved to the particles.
        game.step(ticks: 5)
        let entity = try XCTUnwrap(game.presentedEntity("cloth")), draw = try XCTUnwrap(game.draws(for: entity).first)
        XCTAssertEqual(draw.mesh.vertices.count, 49)
        XCTAssertEqual(draw.mesh.indices, gridMesh(cells: 6).indices)
        XCTAssertEqual(draw.material.kind, .fabric)
    }
}
