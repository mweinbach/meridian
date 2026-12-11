import XCTest
@testable import Meridian

final class FloatingAssemblyTests: XCTestCase {
    private func floating() throws -> Game {
        let game = Game(terrain:false)
        game.usesRecordedAudio = false
        game.camera = Camera(position:D3(0,0.8,3))
        game.environment.ocean = Ocean(height:0,windSpeed:7)
        var hull = Entity(id:"float",position:.zero,velocity:D3(2.5,0,0),
                          body:Body(mass:240,displacement:0.5,waterDrag:0.73,
                                    radiusOfGyration:V3(0.55,0.4,0.55),waveDamping:0.65))
        hull.physicalMaterial = "metal"
        hull.wallThickness = 0.005
        try game.upsert(hull)
        var band = Entity(id:"outer",position:.zero,scale:V3(1.08,0.19,0.6), parent:hull.id)
        band.physicalMaterial = "rubber"
        try game.upsert(band)
        return game
    }

    func testAllFixturesShareOneHydraulicAndImpulseBudget() throws {
        let game = try floating()
        XCTAssertTrue(game.oceanReceivers().isEmpty)
        game.step()
        let flow = try XCTUnwrap(game.dragWork["float"])
        let work = try XCTUnwrap(game.bodyReport("float")?.hydraulicWork)
        let pressure = game.oceanReceivers(involving:"float")
        XCTAssertEqual(pressure.count,2)
        let loads = pressure.map { $0.response.input }
        let summed = loads.reduce(0) { $0 + $1.energy }
        let impulse = loads.reduce(0) { $0 + $1.impulse }
        XCTAssertGreaterThan(summed,0)
        XCTAssertLessThanOrEqual(summed,flow.oceanEnergy + 1e-10)
        XCTAssertLessThanOrEqual(impulse,flow.oceanImpulse + 1e-10)
        let remainder = game.fluidRadiation("float")
        XCTAssertEqual(summed + (remainder?.power ?? 0)*Game.timeStep, work,accuracy:1e-10)
        let coating = try XCTUnwrap(pressure.first { $0.response.input.collider == "outer" })
        XCTAssertEqual(coating.response.receiver.material, .preset(.rubber))
        XCTAssertEqual(coating.response.receiver.resonantMaterial, .preset(.metal))
        let isolated = try XCTUnwrap(game.oceanReceivers(involving:"outer").first)
        XCTAssertEqual(isolated.water, coating.water)
        XCTAssertEqual(isolated.response.structuralWork,coating.response.structuralWork)
        XCTAssertEqual(game.oceanReceivers(involving:"outer").count,1)
        let face = try XCTUnwrap(pressure.first { $0.response.input.collider == "float" })
        let hullOnly = game.oceanTransfers(involving:nil,contacts:["float"]).receivers
        XCTAssertEqual(hullOnly.map(\.water),[face.water])
        let assembly = game.oceanTransfers(involving:nil,contacts:["outer","float"]).receivers
        XCTAssertEqual(assembly.map(\.water),pressure.map(\.water))
        let k = face.response
        let dry = LiquidResonance(source:k.tank,load:k.input,point:k.point,normal:k.normal,
                                  receiver:k.receiver,density:game.physics.waterDensity,physics:game.physics)
        XCTAssertGreaterThan(k.addedMassPerArea,dry.addedMassPerArea)
        XCTAssertLessThan(try XCTUnwrap(k.modes.first?.frequencyHz),try XCTUnwrap(dry.modes.first?.frequencyHz))
        XCTAssertGreaterThan(try XCTUnwrap(k.modes.first?.decayRate),try XCTUnwrap(dry.modes.first?.decayRate))
        XCTAssertEqual(k.structuralWork,dry.structuralWork)
        XCTAssertEqual(k.splashWork,dry.splashWork)
    }

    func testRotationWithoutTranslationStillDrivesOpposingFaces() throws {
        let g = try floating()
        var e = g.entities["float"]!
        e.velocity = .zero
        e.body?.angularVelocity = V3(0,2,0)
        try g.upsert(e)
        g.step()
        let work = try XCTUnwrap(g.dragWork["float"])
        XCTAssertGreaterThan(work.oceanImpulse,0)
        let loads = g.oceanReceivers()
        XCTAssertFalse(loads.isEmpty)
        XCTAssertGreaterThan(loads.reduce(0) { $0 + $1.water.power },0)
        XCTAssertLessThanOrEqual(loads.reduce(0) { $0 + $1.response.input.impulse },work.oceanImpulse+1e-10)
    }

    func testOnlyTheOutsideOfACompoundBodyCanReceiveAPressureLoad() throws {
        let game = try floating()
        var skin = game.entities["outer"]!
        skin.scale = V3(1.08,0.19,1.08)
        try game.upsert(skin)
        game.step()
        func struck() -> [String] {
            game.oceanReceivers().map { $0.response.input.collider }
        }
        XCTAssertEqual(struck(),["outer"])
        XCTAssertTrue(game.oceanTransfers(involving:nil,contacts:["float"]).receivers.isEmpty)
        game.setVisibility("outer",hidden:true)
        XCTAssertEqual(struck(),["float"])
        game.setVisibility("outer",hidden:false)
        XCTAssertEqual(struck(),["outer"])
        skin.scale = V3(repeating:0.75)
        try game.upsert(skin)
        XCTAssertEqual(struck(),["float"])
    }

    func testSegmentCanEnterAndLeaveTheSameCoverWithBothEndsOutside() throws {
        let cube = RayMesh(Mesh.cube())
        let axes = Basis(pitch:0.31,yaw:0.6,roll:0.2)
        let cover = OceanCover(geometry:cube,offset:D3(1,-3,5),axes:axes,scale:V3(2,1,3))
        let a = V3(cover.offset - 2*axes.x), b = V3(cover.offset + 2*axes.x)
        var intervals = [Range<Float>]()
        cover.occluded(a,b,normal:V3(axes.z),into:&intervals)
        XCTAssertEqual(intervals.count,1)
        let interior = try XCTUnwrap(intervals.first)
        XCTAssertEqual(interior.lowerBound,0.25,accuracy:1e-6)
        XCTAssertEqual(interior.upperBound,0.75,accuracy:1e-6)
    }

    func testACompoundSplashLeavesTheExposedMaterialAtItsMovingFace() throws {
        let g = try floating()
        g.environment.ocean?.spray = 1
        var band = g.entities["outer"]!
        band.scale = V3(1.12,0.35,1.12)
        try g.upsert(band)
        g.step(ticks:2)
        let jet = try XCTUnwrap(g.oceanSpray.first { $0.tick == g.tick })
        let face = try XCTUnwrap(g.worldEntity("outer"))
        let local = Basis(face).inverse(jet.point-face.position)
        XCTAssertEqual(local.x,Double(face.visualScale.x)*0.5,accuracy:1e-5)
        XCTAssertEqual(jet.point.y,0,accuracy:1e-5)
        XCTAssertGreaterThan(jet.outward.x,0.99)
        XCTAssertEqual(g.oceanReceivers().map { $0.response.input.collider },["outer"])
        XCTAssertTrue(jet.valid(at:g.tick))
    }

    func testDampingFollowsWaterVelocityAndAccountsForLoss() throws {
        let g = try floating()
        var rigid = RigidBody(g.entities["float"]!)
        var wet = Immersion()
        wet.waterplane = [(.zero,0.2,1)]
        rigid.motion.linear.y = 3
        let work = rigid.dampWaterplane(wet,settings:g.physics,dt:Game.timeStep)
        let after = rigid.motion.linear.y - 0.2
        XCTAssertGreaterThan(after,0)
        XCTAssertLessThan(after,2.8)
        XCTAssertEqual(work,0.5*240*(2.8*2.8-after*after),accuracy:1e-10)
        XCTAssertEqual(rigid.motion.linear.x,2.5)
        XCTAssertEqual(rigid.motion.angular,.zero)
        rigid.motion.linear.y = 0.2
        XCTAssertEqual(rigid.dampWaterplane(wet,settings:g.physics,dt:Game.timeStep),0)
        wet.waterplane = [(D3(0.3,0,0),1,0.5),(D3(-0.3,0,0),-0.6,0.5)]
        XCTAssertGreaterThan(rigid.dampWaterplane(wet,settings:g.physics,dt:Game.timeStep),0)
        XCTAssertGreaterThan(rigid.motion.angular.z,0)
    }

    func testPendulumInternalDampingConservesMomentumAndNeverDrivesTheCarrier() throws {
        let rod = DistanceJoint(a:"tip",b:"base",length:1,swingDamping:0.91)
        let link = JointLink(name:"rod",joint:rod,i:1,j:2)
        let a = Entity(id:"tip",position:D3(0,-1,0),velocity:D3(2,0,0),body:Body(mass:2))
        let b = Entity(id:"base",position:.zero,body:Body(mass:4,radiusOfGyration:V3(repeating:0.5)))
        var bodies = [RigidBody(Entity(id:"world",position:.zero)),RigidBody(a),RigidBody(b)]
        link.dampSwing(&bodies,dt:Game.timeStep)
        let first = bodies[1].motion, second = bodies[2].motion
        let p = first.linear * 2 + second.linear * 4
        let angular = a.position.crossed(with:first.linear * 2) + second.angular
        XCTAssertLessThan((p-D3(4,0,0)).norm,1e-12)
        XCTAssertLessThan((angular-D3(0,0,4)).norm,1e-12)
        let energy = first.linear.norm * first.linear.norm + 2 * second.linear.norm * second.linear.norm +
                     0.5 * second.angular.norm * second.angular.norm
        XCTAssertLessThan(energy,4)
        bodies[1].motion.linear = D3(1,0,0)
        bodies[2].motion.linear = .zero
        bodies[2].motion.angular = D3(0,0,1)
        link.dampSwing(&bodies,dt:Game.timeStep)
        XCTAssertEqual(bodies[1].motion.linear,D3(1,0,0))
        XCTAssertEqual(bodies[2].motion.angular,D3(0,0,1))
    }

    func testInertiaAndWaveControlsRoundTrip() throws {
        XCTAssertFalse(Body(radiusOfGyration:V3(0,1,1)).isValid)
        XCTAssertFalse(Body(radiusOfGyration:V3(1,2,1)).isValid)
        XCTAssertFalse(Body(kind:.kinematic,radiusOfGyration:V3(repeating:1)).isValid)
        XCTAssertFalse(Body(waveDamping:0.2).isValid)
        XCTAssertFalse(Body(displacement:0.4,waveDamping:4.01).isValid)
        let g = try floating(), checkpoint = try g.save()
        let copy = Game(terrain:false)
        try copy.load(checkpoint)
        let i = try XCTUnwrap(copy.bodyReport("float")?.principalInertia)
        XCTAssertEqual(i.x,240*0.55*0.55,accuracy:1e-5)
        XCTAssertEqual(i.y,240*0.4*0.4,accuracy:1e-5)
        XCTAssertEqual(i.z,i.x)
        XCTAssertEqual(g.entities["float"]?.body,copy.entities["float"]?.body)
        g.step(ticks:20)
        copy.step(ticks:20)
        XCTAssertEqual(try g.save(),try copy.save())
    }

    func testCheckpointKeepsTheCurrentWaterlineButCannotReplayStaleDrag() throws {
        let g = try floating()
        g.step()
        let data = try g.save()
        let original = g.oceanReceivers()
        XCTAssertFalse(original.isEmpty)
        let copy = Game(terrain:false)
        try copy.load(data)
        XCTAssertEqual(copy.oceanReceivers().map(\.water),original.map(\.water))
        XCTAssertEqual(copy.fluidRadiation("float"),g.fluidRadiation("float"))
        XCTAssertEqual(try GameSound.preview(copy,frames:1600,oceanContacts:["float"]),
                       try GameSound.preview(g,frames:1600,oceanContacts:["float"]))
        var bad = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        var work = try XCTUnwrap(bad["waterDragWork"] as? [String:[String:Any]])
        work["float"]?["oceanImpulse"] = -1
        bad["waterDragWork"] = work
        XCTAssertThrowsError(try copy.load(JSONSerialization.data(withJSONObject:bad)))
        XCTAssertEqual(try copy.save(),data)
        var body = copy.entities["float"]!
        body.position.y += 6
        try copy.upsert(body)
        XCTAssertNil(copy.fluidRadiation("float"))
        XCTAssertTrue(copy.oceanReceivers().isEmpty)
    }
}
