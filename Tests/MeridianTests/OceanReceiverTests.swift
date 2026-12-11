import XCTest
@testable import Meridian

final class OceanReceiverTests: XCTestCase {
    private func wall(_ material: String, at x: Double = 0) throws -> Game {
        let g = Game(terrain: false)
        g.usesRecordedAudio = false
        g.environment.ocean = Ocean(height: 0.84, wavelength: 9, direction: V2(1,0), windSpeed: 6.5)
        g.camera = Camera(position: D3(x,1,3))
        var e = Entity(id: "test", position: D3(x,0,0), scale: V3(0.34,2,0.34))
        e.physicalMaterial = material
        e.vibration = Vibration(order: 3)
        try g.upsert(e)
        return g
    }

    func testIncidentWorkCannotDependOnTheNameOrMaterialOfTheWall() throws {
        var hits = [OceanReceiver]()
        for key in ["stone","metal","wood"] {
            let g = try wall(key)
            let hit = try XCTUnwrap(g.oceanReceivers().first)
            let load = hit.response.input
            XCTAssertGreaterThan(load.energy, 0)
            XCTAssertEqual(hit.water.power * Game.timeStep, load.energy, accuracy: 1e-11)
            XCTAssertEqual(hit.water.point, hit.response.point)
            XCTAssertGreaterThan(hit.response.structuralWork, 0)
            XCTAssertLessThanOrEqual(hit.response.structuralWork + hit.response.splashWork, load.energy)
            XCTAssertEqual(hit.response.receiver.material, Game.material(key, library: [:]))
            XCTAssertTrue(SoundScene(g).sources.isEmpty)
            XCTAssertFalse(SoundScene(g).fluids.isEmpty)
            XCTAssertFalse(SoundScene(g).impact.receivers.isEmpty)
            hits.append(hit)
        }
        XCTAssertEqual(Set(hits.map { $0.response.input.energy }).count, 1)
        XCTAssertEqual(Set(hits.map { $0.response.input.impulse }).count, 1)
        XCTAssertEqual(Set(hits.map { $0.response.modes.first?.frequencyHz }).count, 3)
        XCTAssertEqual(Set(hits.map { $0.response.structuralWork }).count, 3)

        let g = try wall("wood")
        try g.setPhysicalMaterial(.preset(.wood), named: "other")
        var shape = g.entities["test"]!
        shape.physicalMaterial = "other"
        shape.surface = .metal
        try g.upsert(shape)
        let unchanged = try XCTUnwrap(g.oceanReceivers().first)
        XCTAssertEqual(unchanged.response.modes, hits.last?.response.modes)
        XCTAssertEqual(unchanged.water, hits.last?.water)
        XCTAssertEqual(unchanged.response.structuralWork, hits.last?.response.structuralWork)
        shape.scale.y *= 1.45
        try g.upsert(shape)
        XCTAssertNotEqual(g.oceanReceivers().first?.response.modes.first?.frequencyHz,
                          unchanged.response.modes.first?.frequencyHz)
    }

    func testFluxIntegratesInMetresAndRejectsRecedingFlowAndZeroGravity() {
        var sea = Ocean()
        let normal = V3(0,0,1)
        func integrate(_ pieces: Int, speed: Float) -> OceanPressure {
            var result = OceanPressure()
            for i in 0..<pieces {
                let a = Float(i) / Float(pieces), b = Float(i+1) / Float(pieces)
                result.intercept(from: V3(a,0,0), to: V3(b,0,0), face: normal, approach: speed, sea: sea)
            }
            return result
        }
        let single = integrate(1, speed: 1), fine = integrate(128, speed: 1)
        XCTAssertEqual(single.flow.energy, fine.flow.energy, accuracy: 1e-12)
        XCTAssertEqual(single.impulse, fine.impulse, accuracy: 1e-12)
        XCTAssertEqual(single.impulse, Double(sea.waterDensity) * Game.timeStep / (2 * Double(sea.gravity)), accuracy: 1e-6)
        XCTAssertEqual(single.flow.center, fine.flow.center)
        XCTAssertEqual(single.impulse, 2 * single.flow.energy, accuracy: 1e-12)
        XCTAssertEqual(integrate(8,speed:-1).flow.energy, 0)
        XCTAssertEqual(integrate(8,speed:0).flow.energy, 0)
        sea.gravity = 0
        XCTAssertEqual(integrate(8,speed:1).impulse, 0)
    }

    func testRemovingTheContactRemovesItsSource() throws {
        let g = try wall("wood")
        let initial = try XCTUnwrap(g.oceanReceivers().first)
        var shape = g.entities["test"]!
        shape.hidden = true
        try g.upsert(shape)
        XCTAssertTrue(g.oceanReceivers().isEmpty)
        shape.hidden = false
        for y in [-4.0,4] {
            shape.position.y = y
            try g.upsert(shape)
            XCTAssertTrue(g.oceanReceivers().isEmpty)
        }
        shape.position.y = 0
        try g.upsert(shape)
        g.camera.position = D3(1e8,200,-90)
        XCTAssertEqual(g.oceanReceivers().first?.water, initial.water)
        XCTAssertTrue(SoundScene(g).fluids.isEmpty)
        g.physics.gravity = 0
        XCTAssertTrue(g.oceanReceivers().isEmpty)
        g.physics.gravity = WorldPhysics.standardGravity
        g.environment.ocean?.height = 0
        XCTAssertTrue(g.oceanReceivers().isEmpty)
        g.environment.ocean?.height = 0.84
        XCTAssertFalse(g.oceanReceivers().isEmpty)
        g.remove("test")
        XCTAssertTrue(g.oceanReceivers().isEmpty)
    }

    func testStillAirDoesNotStopARealSwellOrChangePresetData() throws {
        let g = try wall("wood")
        g.environment.ocean?.windSpeed = nil
        let stored = try g.save()
        XCTAssertFalse(try XCTUnwrap(g.environment.ocean).hasCoastalSurface)
        XCTAssertGreaterThan(try XCTUnwrap(g.oceanReceivers().first).water.power,0)
        XCTAssertNotNil(g.oceanSample(x:0.17,z:0,includeContact:true)?.contact)
        XCTAssertTrue(try XCTUnwrap(g.scene().ocean).hasCoastalSurface)
        XCTAssertEqual(stored,try g.save())
        g.remove("test")
        XCTAssertFalse(try XCTUnwrap(g.scene().ocean).hasCoastalSurface)
    }

    func testAnOffsetExportPivotCannotMoveTheAcousticSensorAwayFromTheMesh() throws {
        let g = try wall("metal")
        let first = try XCTUnwrap(g.oceanReceivers().first)
        let original = try XCTUnwrap(g.mesh("cube"))
        let vertices = original.vertices.map { v -> Vertex in
            var result = v
            result.position.x += 100
            return result
        }
        g.register(mesh:Mesh(vertices:vertices,indices:original.indices),as:"other")
        var part = g.entities["test"]!
        part.mesh = "other"
        part.position.x = -100 * Double(part.scale.x)
        part.vibration = nil
        try g.upsert(part)
        let moved = try XCTUnwrap(g.oceanReceivers().first)
        XCTAssertEqual(first.water.power,moved.water.power,accuracy:max(1e-5,first.water.power*0.001))
        XCTAssertLessThan((first.water.point-moved.water.point).norm,0.0001)
    }

    func testCompactMemberLaunchesFromTheSameHistoricalFluxEvenOnFineMeshes() throws {
        let sea = Ocean(height: 1.25, wavelength: 9, direction: V2(1,0), spray: 1, windSpeed: 7)
        func post(_ count: Int) throws -> OceanObstacle {
            let mesh = try ShapeRecipe(kind:"lathe", segments:count, profile:[V2(0.16,-2),V2(0.16,2)]).build()
            return OceanObstacle(draw:Draw(mesh:mesh,material:Material(),offset:.zero),surface:.wood,id:"post")
        }
        let fine = try post(84), coarse = try post(14)
        func sample(_ wall: OceanObstacle, _ tick: Int, _ ocean: Ocean) -> [HullSplash] {
            let w = WaveField(ocean,anchor:.zero,seconds:Double(tick)*Game.timeStep)
            return OceanContact(field:w,obstacles:[wall],tick:tick)?.spray ?? []
        }
        let tick = try XCTUnwrap(stride(from:30, through:240, by:15).first { !sample(fine,$0,sea).isEmpty })
        let jets = sample(fine,tick,sea)
        XCTAssertEqual(jets, sample(fine,tick,sea))
        XCTAssertFalse(sample(coarse,tick,sea).isEmpty)
        XCTAssertLessThanOrEqual(jets.count,5)
        for jet in jets {
            let field = WaveField(sea,anchor:.zero,seconds:Double(jet.tick)*Game.timeStep)
            let load = OceanContact.pressure([fine], field:field)
            XCTAssertGreaterThan(load.impulse,0)
            XCTAssertEqual(jet.point.x, Double(load.flow.center.x), accuracy: 0.0001)
            XCTAssertEqual(jet.point.z, Double(load.flow.center.z), accuracy: 0.0001)
            XCTAssertTrue(jet.valid(at:tick))
        }
        var off = sea
        off.spray = 0
        XCTAssertTrue(sample(fine,tick,off).isEmpty)
        off = sea
        off.height = 0
        XCTAssertTrue(sample(fine,tick,off).isEmpty)
    }

    func testParallelWavePressureKeepsReceiverOrderAndIdenticalWork() throws {
        let post = try ShapeRecipe(kind:"lathe",segments:72,profile:[V2(0.2,-1),V2(0.2,1)]).build()
        let sites = (0..<24).map { i in
            let origin = D3(1e10+Double(i)*1.74,0,-0.45)
            let draw = Draw(mesh:post,material:Material(),offset:.zero)
            let wall = OceanObstacle(draw:draw,surface:.wood,id:String(i))
            return OceanPressureSite(id:wall.id,owner:nil,origin:origin,walls:[wall])
        }
        func pressures(_ concurrent:Bool) -> [OceanPressure] {
            OceanPressureSite.measure(sites,sea:Ocean(height:0.84,windSpeed:8),seconds:6.2,
                                      returning:[:],beds:[:],concurrent:concurrent)
        }
        let serial = pressures(false), parallel = pressures(true)
        XCTAssertEqual(serial.count,sites.count)
        XCTAssertGreaterThan(Set(serial.map { $0.flow.energy }).count,12)
        XCTAssertEqual(serial.map(\.flow.energy),parallel.map(\.flow.energy))
        XCTAssertEqual(serial.map(\.flow.center),parallel.map(\.flow.center))
        XCTAssertEqual(serial.map(\.normal),parallel.map(\.normal))
        XCTAssertEqual(serial.map(\.impulse),parallel.map(\.impulse))
    }

    func testAPosedColliderIndexLivesOnlyForTheAcousticSnapshot() throws {
        let g = try wall("wood")
        var carrier = Entity(id:"parent",position:D3(0,0,1.5),body:Body(mass:18))
        try g.upsert(carrier)
        try g.upsert(Entity(id:"shield",position:.zero,scale:V3(2,2,0.12),parent:carrier.id,solid:true))
        let a = SoundScene(g)
        XCTAssertFalse(a.fluids.isEmpty)
        carrier.position.x = 8
        try g.upsert(carrier)
        let b = SoundScene(g)
        XCTAssertGreaterThan(try XCTUnwrap(b.fluids.first?.pressure.sum()),try XCTUnwrap(a.fluids.first?.pressure.sum()))
        let trace = g.acousticPath(from:g.camera.position,to:.zero,includeReflections:false)
        XCTAssertEqual(trace.barriers,0)
    }

    func testWaterAndStructureAreBothAudibleWithNoLoadedClips() throws {
        let g = try wall("wood")
        g.camera.position = D3(-1.4,0.8,1.65)
        let prior = try g.save()
        func take(_ water: Bool, _ solid: Bool) throws -> Data {
            try GameSound.preview(g,frames:16_000,simulating:Input(),solo:"test",waterOnly:water,receiverOnly:solid)
        }
        let wet = try take(true,false), solid = try take(false,true), full = try take(false,false)
        for clip in [wet,solid,full] { XCTAssertTrue(clip.dropFirst(44).contains { $0 != 0 }) }
        XCTAssertNotEqual(full, wet)
        XCTAssertNotEqual(full, solid)
        XCTAssertEqual(full,try take(false,false))
        XCTAssertEqual(prior,try g.save())
        let before = try XCTUnwrap(g.oceanReceivers().first)
        let near = try XCTUnwrap(SoundScene(g).fluids.first)
        g.camera.position = D3(3,1,6)
        let distant = try XCTUnwrap(SoundScene(g).fluids.first)
        XCTAssertGreaterThan(near.pressure.y,near.pressure.x)
        XCTAssertLessThan(distant.pressure.y,distant.pressure.x)
        XCTAssertGreaterThan(distant.delayedFrames, near.delayedFrames)
        XCTAssertLessThan(distant.pressure.sum(),near.pressure.sum())
        XCTAssertEqual(g.oceanReceivers().first?.water,before.water)
    }
}
