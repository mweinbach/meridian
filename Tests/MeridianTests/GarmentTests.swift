import Foundation
import XCTest
@testable import Meridian

final class GarmentTests: XCTestCase {
    func testWetCoatOverShirtPreservesPinsAndResumesFromRandomCacheSeek() throws {
        let model = tube(), game = Game(terrain: false)
        game.register(model: model, as: actor.mesh)
        game.environment.weather = Weather(wind: V3(0.5, 0, 1.5), rain: 1, wetness: 1)
        var shirt = Entity(id: "zShirt", mesh: actor.mesh, position: .zero)
        shirt.garment = settings
        var coat = Entity(id: "aCoat", mesh: actor.mesh, position: .zero)
        coat.garment = settings
        coat.garment?.contactLayer = 1
        coat.garment?.fabric = .wool
        coat.garment?.contactResponse = WearableResponse(clearance: 0.004)
        try game.upsert(coat)
        try game.upsert(shirt)
        try game.modelShape(ShapeRecipe(kind: "hair", radius: 0.1, height: 0.4,
                                       thickness: 0.01, segments: 4), as: "fringe")
        var locks = Entity(id: "fringe", mesh: "fringe", position: D3(0, 1.1, 0.16))
        locks.hair = HairSettings(clothCollisions: true, contactResponse: .init())
        try game.upsert(locks)
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.15, height: 0.3, segments: 4), as: "collar")
        var panel = Entity(id: "collar", mesh: "collar", position: D3(0, 1.05, 0.2),
                           velocity: D3(0.08, 0, 0), pitch: .pi / 2)
        panel.cloth = ClothSettings(collisions: false, fabric: FabricSettings(substeps: 3))
        try game.upsert(panel)
        let initial = try game.fork()
        game.step()
        let first = try XCTUnwrap(game.wearableContacts(for: coat.id))
        XCTAssertGreaterThan(first.fabric, 0)
        XCTAssertNil(game.wearableContacts(for: shirt.id))
        let wet = try XCTUnwrap(game.garments.motion[coat.id])
        XCTAssertGreaterThan(wet.saturation, 0.95)
        XCTAssertTrue(wet.particles.prefix(GarmentRig.columns).allSatisfy { $0.offset == .zero && $0.velocity == .zero })
        let hem = GarmentRig.columns * GarmentRig.spans
        let lining = try XCTUnwrap(game.garments.motion[shirt.id])
        XCTAssertGreaterThan(length(wet.particles[hem].offset - lining.particles[hem].offset), 0.0005)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("layered.\(SimulationCache.fileExtension)")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let source = SimulationCacheSource()
        try SimulationCache.bake(initial, source: source, frames: 10, to: file, options: .init(keyInterval: 3))
        let player = try SimulationCachePlayer(url: file, scene: initial)
        let end = try player.seek(9).save()
        let resumed = try player.seek(4).fork()
        resumed.step(ticks: 5)
        game.step(ticks: 8)
        XCTAssertEqual(try game.save(), end)
        XCTAssertEqual(try resumed.save(), end)
        XCTAssertEqual(game.wearableContacts(for: coat.id), resumed.wearableContacts(for: coat.id))
        XCTAssertNotNil(game.wearableContacts(for: locks.id))
        XCTAssertEqual(game.wearableContacts(for: locks.id), resumed.wearableContacts(for: locks.id))

        let saved = try game.save(), restored = Game(terrain: false)
        restored.register(model: model, as: actor.mesh)
        try restored.load(saved)
        XCTAssertNil(restored.wearableContacts(for: coat.id))
        game.step(ticks: 8)
        restored.step(ticks: 8)
        XCTAssertEqual(try game.save(), try restored.save())
    }

    func testScarfHitsSuspendedLanternAndStaysWithinItsImpulseBudget() throws {
        let game = Game(terrain: false), model = tube()
        game.register(model: model, as: actor.mesh)
        var scarf = Entity(id: "scarf", mesh: actor.mesh, position: .zero)
        scarf.garment = settings
        scarf.garment?.collisions = true
        scarf.garment?.contactResponse = WearableResponse(impulseLimit: 0.0001)
        let scarfSettings = try XCTUnwrap(scarf.garment)
        try game.upsert(scarf)
        let lamp = Entity(id: "lantern", position: D3(0, 0.825, 0.258), scale: V3(0.12, 0.08, 0.08),
                          velocity: D3(0, 0, -0.7), body: Body(mass: 0.18))
        try game.upsert(lamp)
        try game.setJoint(DistanceJoint(a: lamp.id, anchorB: lamp.position + D3(0, 0.4, 0), length: 0.4), named: "wire")
        let copy = try game.fork()
        var transferred = 0.0
        for _ in 0..<36 {
            game.step()
            let report = try XCTUnwrap(game.wearableContacts(for: scarf.id))
            transferred += report.impulse
            XCTAssertLessThanOrEqual(report.impulse, 0.000100001)
            let bob = try XCTUnwrap(game.entities[lamp.id])
            XCTAssertLessThan(bob.velocity.norm, 3)
            XCTAssertLessThan(length(bob.body?.angularVelocity ?? .zero), 20)
            let cage = try XCTUnwrap(game.garments.motion[scarf.id])
            XCTAssertTrue(cage.valid(for: scarfSettings))
        }
        XCTAssertGreaterThan(transferred, 0)
        copy.step(ticks: 36)
        XCTAssertEqual(try game.save(), try copy.save())
    }

    private let actor = Entity(id: "coat", mesh: "person", position: D3(1e12, 0, -1e12))
    private let settings = GarmentSettings(parts: [0, 1], pinY: 1, hemY: 0.8)

    /// Two overlapping materials, a duplicated UV seam and an unselected part.
    private func tube() -> Model {
        var vertices = [Vertex](), indices = [UInt32]()
        for row in 0...5 {
            for column in 0...20 {
                let angle = Float(column % 20) * .pi / 10
                let normal = V3(sinf(angle), 0, cosf(angle))
                let position = normal * 0.2 + V3(0, 1 - Float(row) / 25, 0)
                vertices.append(Vertex(position: position, normal: normal, uv: V2(Float(column) / 20, Float(row) / 5)))
                if column < 20, row < 5 {
                    let i = UInt32(row * 21 + column)
                    indices += [i, i + 21, i + 1, i + 1, i + 21, i + 22]
                }
            }
        }
        let mesh = Mesh(vertices: vertices, indices: indices)
        return Model(parts: ["Outer", "Trim", "Body"].map { Model.Part(mesh: mesh, material: Material(), materialName: $0) })
    }

    func testOpenSeamRigidHardwareAndFoldContact() throws {
        let model = tube()
        var open = settings
        open.openSeam = 0.05
        open.rigidParts = [1]
        open.selfCollision = true
        let rig = try XCTUnwrap(GarmentRig(model: model, settings: open))
        let width = GarmentRig.columns
        XCTAssertEqual(rig.triangles.count, (width - 1) * GarmentRig.spans * 2)
        XCTAssertFalse(rig.links.contains { abs($0.a % width - $0.b % width) > 2 })
        XCTAssertEqual(rig.left(width), width)
        XCTAssertEqual(rig.right(2 * width - 1), 2 * width - 1)
        XCTAssertNotNil(rig.rigid[1])

        // Put a non-adjacent point exactly on the first face. Its old side
        // selects the sign of the correction. Two face corners are pinned.
        let old = rig.rest
        let probe = old.count - 8
        var folded = old
        folded[probe] = (old[0] + old[width] + old[1]) / 3
        let before = folded[probe]
        rig.separateFolds(&folded, previous: old, gap: 0.003)
        XCTAssertGreaterThan(length(folded[probe] - before), 0.001)
        XCTAssertEqual(Array(folded.prefix(width)), Array(old.prefix(width)))

        var runtime = GarmentRuntime()
        for _ in 0..<8 {
            runtime.step(actor, settings: open, model: model, pose: nil, source: nil,
                         weather: Weather(wind: V3(0, 0, 5)))
        }
        let parts = runtime.parts(model.parts, model: model, settings: open, id: actor.id)
        let original = model.parts[1].mesh.vertices, hardware = parts[1].mesh.vertices
        XCTAssertNotEqual(original.map(\.position), hardware.map(\.position))
        for i in hardware.indices {
            let distance = length(original[i].position - original[0].position)
            XCTAssertEqual(length(hardware[i].position - hardware[0].position), distance, accuracy: 2e-6)
        }
        XCTAssertTrue(parts[2].mesh === model.parts[2].mesh)
        open.rigidParts = [0]
        XCTAssertFalse(open.valid(for: model))
        open.rigidParts = []
        open.contactLayer = 16
        XCTAssertFalse(open.valid(for: model))
    }

    func testMovingPropPushesAnimatedHemAndForkContinues() throws {
        let model = tube(), game = Game(terrain: false)
        game.register(model: model, as: actor.mesh)
        var coat = actor
        coat.position = .zero
        coat.garment = settings
        coat.garment?.collisions = true
        coat.velocity = D3(0.03, 0, 0)
        try game.upsert(coat)
        let bar = Entity(id: "rail", position: D3(0, 0.8, 0.25), scale: V3(0.15, 0.055, 0.08),
                         velocity: D3(0, 0, -0.24), solid: true)
        try game.upsert(bar)
        game.step(ticks: 6)
        let sample = try XCTUnwrap(game.garments.motion[coat.id]?.particles[GarmentRig.columns * GarmentRig.spans])
        let moved = try XCTUnwrap(game.presentedEntity(bar.id))
        XCTAssertLessThan(moved.position.z, bar.position.z)
        XCTAssertLessThan(sample.offset.z, -0.01)
        XCTAssertLessThanOrEqual(Double(sample.anchor.z + sample.offset.z), moved.position.z - 0.04 + 0.0001)
        let restored = Game(terrain: false)
        restored.register(model: model, as: actor.mesh)
        try restored.load(game.save())
        game.step(ticks: 3)
        restored.step(ticks: 3)
        XCTAssertEqual(try game.save(), try restored.save())
    }

    func testContactLayerOrderIsIndependentOfEntityNames() throws {
        let game = Game(terrain: false)
        game.register(model: tube(), as: actor.mesh)
        var inner = Entity(id: "zInner", mesh: actor.mesh, position: .zero)
        inner.garment = settings
        var outer = Entity(id: "aOuter", mesh: actor.mesh, position: .zero)
        outer.garment = settings
        outer.garment?.contactLayer = 1
        try game.upsert(outer)
        try game.upsert(inner)
        let layers = game.updateGarments()
        XCTAssertEqual(layers.map(\.layer), [0, 1])
        let i = GarmentRig.columns * GarmentRig.spans
        let a = try XCTUnwrap(game.garments.motion[inner.id]?.particles[i])
        let b = try XCTUnwrap(game.garments.motion[outer.id]?.particles[i])
        XCTAssertGreaterThan(length(a.offset - b.offset), 0.0001)
        // A lock displaced by the carrier crosses the front of the fitted
        // band in one step. Only the solved cage is available to this probe.
        let edge = V3(0.025, 0.89, 0)
        let tip = edge + V3(0, 0, 0.18)
        let guide = Entity(id: "tip", position: .zero)
        let start = edge + V3(0, 0, 0.23)
        let fabric = WearableContacts(guide, game: game, reach: length(start), solids: false, surfaces: layers)
        let held = fabric.project(tip, from: start, padding: 0.002)
        XCTAssertGreaterThan(held.z, 0.198)
        XCTAssertEqual(fabric.project(V3(0.3, 0.9, 0.2), from: V3(0.3, 0.9, 0.2), padding: 0.002),
                       V3(0.3, 0.9, 0.2))
        let restored = try JSONDecoder().decode(GarmentSettings.self,
            from: Data(#"{"parts":[0,1],"pinY":1,"hemY":0.8}"#.utf8))
        XCTAssertEqual(restored, settings)
    }

    func testSplitMaterialsPinsNormalsAndWind() throws {
        let model = tube()
        var runtime = GarmentRuntime()
        let weather = Weather(wind: V3(4.8, 0, 0))
        for _ in 0..<48 {
            runtime.step(actor, settings: settings, model: model, pose: nil, source: nil, weather: weather)
        }
        let output = runtime.parts(model.parts, model: model, settings: settings, id: actor.id)
        let repeated = runtime.parts(model.parts, model: model, settings: settings, id: actor.id)
        let source = model.parts[0].mesh, moved = output[0].mesh
        XCTAssertTrue(moved.topology === source.topology)
        XCTAssertTrue(moved === repeated[0].mesh)
        XCTAssertTrue(output[2].mesh === source)
        XCTAssertEqual(output.map(\.materialName), model.parts.map(\.materialName))
        XCTAssertEqual(moved.vertices.map(\.uv), source.vertices.map(\.uv))
        XCTAssertEqual(moved.vertices.map(\.position), output[1].mesh.vertices.map(\.position))
        XCTAssertTrue(moved.vertices.allSatisfy { abs(length($0.normal) - 1) < 1e-5 })
        XCTAssertTrue(zip(moved.vertices, source.vertices).contains { length($0.normal - $1.normal) > 0.01 })
        for i in 0...20 { XCTAssertEqual(moved.vertices[i].position, source.vertices[i].position) }
        for row in 0...5 { XCTAssertEqual(moved.vertices[row * 21].position, moved.vertices[row * 21 + 20].position) }
        let downwind = zip(moved.vertices.suffix(21), source.vertices.suffix(21)).map { $0.position.x - $1.position.x }
        XCTAssertGreaterThan(downwind.reduce(0, +) / 21, 0.002)
        let motion = try XCTUnwrap(runtime.motion[actor.id])
        XCTAssertTrue(motion.valid(for: settings))
        runtime.reset(actor.id)
        XCTAssertNil(runtime.motion[actor.id])
        XCTAssertTrue(runtime.parts(model.parts, model: model, settings: settings, id: actor.id)[0].mesh === source)
    }

    func testInertiaContactTurnAndTeleport() throws {
        let rig = try XCTUnwrap(GarmentRig(model: tube(), settings: settings))
        var motion = GarmentMotion(), moving = actor
        func step(_ contacts: [CollisionCapsule] = []) {
            motion.step(moving, settings: settings, rig: rig, anchors: rig.rest, capsules: contacts, weather: nil)
        }
        step()
        moving.position.x += 0.035
        step()
        XCTAssertLessThan(motion.particles.suffix(20).map(\.offset.x).reduce(0, +) / 20, -0.003)
        for _ in 0..<6 {
            moving.yaw += 1.43
            step()
            XCTAssertTrue(motion.valid(for: settings))
        }
        moving.position.z += 500
        step()
        var reference = GarmentMotion()
        reference.step(moving, settings: settings, rig: rig, anchors: rig.rest, capsules: [], weather: nil)
        XCTAssertEqual(motion.particles.map(\.offset), reference.particles.map(\.offset))
        let center = V3(0, 0.8, 0.18)
        step([CollisionCapsule(start: center, end: center, radius: 0.042)])
        let p = motion.particles[100]
        XCTAssertGreaterThanOrEqual(length(p.anchor + p.offset - center), 0.042)
        XCTAssertTrue(motion.valid(for: settings))
    }

    func testTrimFollowsHemWithoutPullingSleevesOrBoots() throws {
        let outer = tube().parts[0], hem = outer.mesh.vertices[105]
        var piping = hem, boot = hem, sleeve = hem
        piping.position.y -= 0.001
        boot.position.y = 0.2
        sleeve.position.x = 0.48
        let trim = Mesh(vertices: [piping, boot, sleeve], indices: [0, 1, 2])
        let model = Model(parts: [outer, Model.Part(mesh: trim, material: Material())])
        var runtime = GarmentRuntime()
        for _ in 0..<20 {
            runtime.step(actor, settings: settings, model: model, pose: nil, source: nil, weather: Weather(wind: V3(0, 0, 5)))
        }
        let result = runtime.parts(model.parts, model: model, settings: settings, id: actor.id)
        let motion = result[0].mesh.vertices[105].position - hem.position
        XCTAssertGreaterThan(length(motion), 0.001)
        XCTAssertLessThan(length(result[1].mesh.vertices[0].position - piping.position - motion), 1e-6)
        XCTAssertEqual(result[1].mesh.vertices[1].position, boot.position)
        XCTAssertEqual(result[1].mesh.vertices[2].position, sleeve.position)
    }

    func testMoistureAddsMassAndSurvivesRoundTrip() throws {
        let model = tube()
        let rig = try XCTUnwrap(GarmentRig(model: model, settings: settings))
        var dry = GarmentMotion(), wet = GarmentMotion()
        func blow(_ motion: inout GarmentMotion, _ wetness: Float) {
            let weather = Weather(wind: V3(-3, 0, 0), wetness: wetness)
            motion.step(actor, settings: settings, rig: rig, anchors: rig.rest, capsules: [], weather: weather)
        }
        for _ in 0..<45 { blow(&dry, 0); blow(&wet, 1) }
        XCTAssertGreaterThan(wet.saturation, 0.98)
        XCTAssertLessThan(dry.particles.suffix(20).map(\.offset.x).reduce(0, +),
                          wet.particles.suffix(20).map(\.offset.x).reduce(0, +))
        var copy = try JSONDecoder().decode(GarmentMotion.self, from: JSONEncoder().encode(wet))
        for _ in 0..<25 { blow(&wet, 0); blow(&copy, 0) }
        XCTAssertEqual(copy.particles.map(\.offset), wet.particles.map(\.offset))
        XCTAssertEqual(copy.saturation, wet.saturation)
        XCTAssertLessThan(wet.saturation, 1)
        XCTAssertGreaterThan(wet.saturation, 0.95)
    }

    func testFixedTickSavesReplayAndCameraIndependence() throws {
        let game = Game(terrain: false), model = tube()
        game.register(model: model, as: actor.mesh)
        var moving = actor
        moving.garment = settings
        moving.spin = 1.7
        moving.velocity = D3(0.85, 0, 0.6)
        try game.upsert(moving)
        game.environment.weather = Weather(wind: V3(1, 0, 3), rain: 0.7)
        try game.markLevelStart()
        try game.playReplay(GameReplay(duration: 45, keys: [.init(tick: 7, look: V2(0.8, 0.25))]))
        game.step(ticks: 15)
        let midpoint = try game.save()
        let restored = Game(terrain: false)
        restored.register(model: model, as: actor.mesh)
        try restored.load(midpoint)
        let branched = try game.fork()
        let posed = try XCTUnwrap(game.presentedEntity(actor.id))
        let before = game.draws(for: posed, eye: .zero)[0].mesh
        let after = game.draws(for: posed, eye: D3(2, 3, 4))[0].mesh
        XCTAssertTrue(before === after)
        XCTAssertEqual(before.vertices.map(\.position), restored.draws(for: posed)[0].mesh.vertices.map(\.position))
        XCTAssertEqual(midpoint, try game.save())
        game.step(ticks: 30)
        for _ in 0..<30 {
            restored.step()
            _ = restored.scene(indirect: false)
        }
        for _ in 0..<6 { branched.advance(Input(), seconds: 5 * Game.timeStep) }
        XCTAssertEqual(try game.save(), try restored.save())
        XCTAssertEqual(try game.save(), try branched.save())
        XCTAssertTrue(game.playAgain())
        XCTAssertTrue(game.garments.motion.isEmpty)
        game.step()
        game.register(model: tube(), as: actor.mesh)
        XCTAssertTrue(game.garments.motion.isEmpty)
        game.step()
        XCTAssertTrue(game.remove(actor.id))
        XCTAssertTrue(game.garments.motion.isEmpty)
    }

    func testInvalidSettingsAndCorruptSavesAreAtomic() throws {
        let game = Game(terrain: false), model = tube()
        game.register(model: model, as: actor.mesh)
        var moving = actor
        moving.garment = try JSONDecoder().decode(GarmentSettings.self,
            from: Data(#"{"parts":[0,1],"pinY":1,"hemY":0.8}"#.utf8))
        XCTAssertEqual(moving.garment, settings)
        try game.upsert(moving)
        game.step(ticks: 2)
        let before = try game.save()
        for ids in [[], [0, 0], [0, 4], [-1]] {
            moving.garment?.parts = ids
            XCTAssertThrowsError(try game.upsert(moving))
        }
        moving.garment = settings
        moving.garment?.hemY = 2
        XCTAssertThrowsError(try game.upsert(moving))
        moving.garment = settings
        moving.garment?.capsules = [GarmentCapsule(joint: "missing", start: .zero, end: .zero, radius: 0.1)]
        XCTAssertThrowsError(try game.upsert(moving))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: before) as? [String: Any])
        var entry = try XCTUnwrap((object["garmentMotion"] as? [String: [String: Any]])?[actor.id])
        var particles = try XCTUnwrap(entry["particles"] as? [[String: Any]])
        particles[0]["offset"] = [0.25, 0, 0]
        entry["particles"] = particles
        object["garmentMotion"] = [actor.id: entry]
        XCTAssertThrowsError(try game.load(JSONSerialization.data(withJSONObject: object))) { error in
            XCTAssertEqual(error as? SceneError, .invalidSnapshot)
        }
        XCTAssertEqual(before, try game.save())
        moving.garment = nil
        try game.upsert(moving)
        game.step()
        XCTAssertTrue(game.garments.motion.isEmpty)
        XCTAssertTrue(game.draws(for: moving)[0].mesh === model.parts[0].mesh)
    }

    func testSparseAnchorsAndCapsulesFollowNativeAndRetargetedCrossfades() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models")
        func load(_ name: String) throws -> Model {
            try Model(data: Data(contentsOf: root.appendingPathComponent(name)), baseURL: root)
        }
        let courier = try load("Courier.gltf"), atlas = try load("Atlas.gltf")
        let pose = PoseSample(current: ClipSample(clip: "Stride", time: 0.37, loop: true),
                              previous: ClipSample(clip: "Wave", time: 0.2, loop: true), weight: 0.63)
        for transfer in [false, true] {
            let model = transfer ? atlas : courier
            let binding = transfer ? Retarget(source: "source", clip: "Stride", rootMotion: true) : nil
            let source = transfer ? courier : nil
            let joint = transfer ? "thigh.L" : "mixamorig:LeftUpLeg"
            let cap = GarmentCapsule(joint: joint, start: V3(0.1, 0.95, 0), end: V3(0.1, 0.63, 0), radius: 0.08)
            let band = GarmentSettings(parts: [0, 1], pinY: 1.32, hemY: 0.91, radius: 0.31, capsules: [cap])
            let rig = try XCTUnwrap(GarmentRig(model: model, settings: band))
            let frame = rig.sample(model: model, pose: pose, retarget: binding, source: source, settings: band)
            let full = model.parts(sample: pose, binding: binding, source: source)
            XCTAssertNotEqual(frame.anchors, rig.rest)
            for i in rig.indices.indices {
                XCTAssertLessThan(length(frame.anchors[i] - full[0].mesh.vertices[rig.indices[i]].position), 1e-6)
            }
            let delta = try XCTUnwrap(model.jointDelta(joint, animation: nil, retarget: binding,
                                                       source: source, time: 0, sample: pose))
            XCTAssertLessThan(length(frame.capsules[0].start - delta.point(cap.start)), 1e-6)
            XCTAssertLessThan(length(frame.capsules[0].end - delta.point(cap.end)), 1e-6)
        }
    }

    func testMaraSkinnedHemAndThighContacts() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_VERIFY_MARA"] == "1",
                          "Set MERIDIAN_VERIFY_MARA=1 to include the full Breakwater asset")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Breakwater/Art/Models/Mara")
        let model = try Model(data: Data(contentsOf: root.appendingPathComponent("Mara.glb"), options: .mappedIfSafe),
                              baseURL: root)
        let garment = GarmentSettings(parts: [20, 21, 22, 23, 26, 27, 28, 29], pinY: 1.025, hemY: 0.81,
                                      center: V2(0, -0.047), radius: 0.26, maxDisplacement: 0.042, capsules: [
            GarmentCapsule(joint: "LeftUpLeg", start: V3(0.095, 0.946, -0.051), end: V3(0.106, 0.65, -0.048), radius: 0.107),
            GarmentCapsule(joint: "RightUpLeg", start: V3(-0.095, 0.946, -0.053), end: V3(-0.106, 0.65, -0.048), radius: 0.107)
        ])
        let rig = try XCTUnwrap(GarmentRig(model: model, settings: garment))
        XCTAssertEqual(Set(rig.indices).count, GarmentRig.count)
        XCTAssertTrue(model.parts[rig.driver].materialName?.contains("Oilskin") == true)
        let weather = Weather(wind: V3(-3.1, 0.08, -1.32), rain: 0.45, wetness: 0.19)
        var runtime = GarmentRuntime()
        func sample(_ tick: Int) -> PoseSample {
            PoseSample(current: ClipSample(clip: "Hurry", time: Float(tick) / 60, loop: true))
        }
        for tick in 1...19 {
            runtime.step(actor, settings: garment, model: model, pose: sample(tick), source: nil, weather: weather)
        }
        let motion = try XCTUnwrap(runtime.motion[actor.id])
        XCTAssertTrue(motion.valid(for: garment))
        let frame = rig.sample(model: model, pose: sample(19), retarget: nil, source: nil, settings: garment)
        XCTAssertGreaterThan(length(frame.capsules[0].end - garment.capsules[0].end), 0.01)
        let source = model.parts(sample: sample(19), binding: nil, source: nil)
        let output = runtime.parts(source, model: model, settings: garment, id: actor.id)
        // This running pose used to cut a notch in the left hem. Sweep the
        // actual cloth movement against the trouser triangles underneath.
        XCTAssertTrue(source[40].materialName?.contains("Trousers") == true)
        let legs = RayCache().world([Draw(mesh: source[40].mesh, material: Material(), offset: .zero)])
        let active = rig.layers.map(\.part)
        XCTAssertEqual(active, [20, 21, 22, 23, 27, 28, 29])
        for i in rig.indices.indices {
            let anchor = source[rig.driver].mesh.vertices[rig.indices[i]].position
            XCTAssertLessThan(length(motion.particles[i].anchor - anchor), 1e-6)
        }
        for part in source.indices {
            let input = source[part].mesh, result = output[part].mesh
            if !active.contains(part) { XCTAssertTrue(input === result); continue }
            XCTAssertTrue(input.topology === result.topology)
            if model.control?.refinements[part] != nil {
                checkRefinedTriangles(result, context: "Running hem, part \(part)")
            }
            var peak: Float = 0
            for i in input.vertices.indices {
                let delta = result.vertices[i].position - input.vertices[i].position
                let d = length(delta)
                if (20...22).contains(part), d > 0,
                   legs.occluded(origin: input.vertices[i].position, direction: delta, minimum: 0, maximum: 1) {
                    XCTFail("Coat crossed the trouser surface on part \(part) at vertex \(i)")
                    break
                }
                let p = model.parts[part].mesh.vertices[i].position
                if (p.y >= garment.pinY || !garment.containsXZ(p)) && d != 0 {
                    XCTFail("Unexpected movement above the belt or outside the torso")
                    break
                }
                peak = max(peak, d)
            }
            XCTAssertLessThanOrEqual(peak, garment.maxDisplacement + 1e-6)
            XCTAssertGreaterThan(peak, 0.001, "Stationary coat layer \(part)")
        }
        let game = Game(terrain: false)
        game.register(model: model, as: actor.mesh)
        var mara = Entity(id: actor.id, mesh: actor.mesh, position: .zero, yaw: .pi)
        mara.garment = garment
        try game.upsert(mara)
        try game.upsert(Entity(id: "low", position: D3(-2, -0.5, 0), scale: V3(4, 1, 10), solid: true))
        try game.upsert(Entity(id: "high", position: D3(2, -0.32, 0), scale: V3(4, 1, 10), solid: true))
        try game.setAvatar(PlayerAvatar(entity: actor.id, idle: "On watch", walk: "Headway", run: "Hurry", air: "Vault",
                                        leftFoot: "LeftFoot", rightFoot: "RightFoot", groundFeet: true))
        game.setView(.thirdPerson, at: D3(0, 0.18, 0))
        game.step()
        let subject = try XCTUnwrap(game.presentedEntity(actor.id))
        let posed = try XCTUnwrap(game.poseClock.sample(subject))
        XCTAssertNotNil(posed.grounded)
        let left = try XCTUnwrap(game.jointPosition("LeftFoot", on: actor.id))
        let right = try XCTUnwrap(game.jointPosition("RightFoot", on: actor.id))
        XCTAssertEqual(abs(left.y - right.y), 0.18, accuracy: 0.002)
        let grounded = model.parts(sample: posed, binding: nil, source: nil)
        let controls = try XCTUnwrap(game.garments.motion[actor.id]?.particles)
        for i in rig.indices.indices {
            let anchor = grounded[rig.driver].mesh.vertices[rig.indices[i]].position
            XCTAssertLessThan(length(controls[i].anchor - anchor), 1e-6)
        }
    }
}
