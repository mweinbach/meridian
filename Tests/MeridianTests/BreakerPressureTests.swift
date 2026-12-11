import XCTest
@testable import Meridian

final class BreakerPressureTests: XCTestCase {
    private func coast() throws -> Game {
        let g = Game(terrain:false)
        let packet = Ocean.Breaker(center:.zero,direction:V2(0,1),width:2.35,height:1.32,
                                   firstTick:90,duration:0.91,interval:720,seed:401)
        g.environment.ocean = Ocean(height:0,breakers:[packet])
        g.camera = Camera(position:D3(0,1.4,4),pitch:-0.25)
        var shelf = Entity(id:"shelf",position:D3(0,0.45,0.5),scale:V3(2.5,0.25,2))
        shelf.physicalMaterial = "stone"
        try g.upsert(shelf)
        return g
    }

    func testLandedWorkAndReturningWaterAreMeasuredOnceRegardlessOfRendering() throws {
        let g = try coast()
        g.step(ticks:60)
        XCTAssertTrue(g.oceanReceivers().isEmpty)
        let bed = try XCTUnwrap(g.breakerBeds[0])
        XCTAssertTrue(g.resolvesShore(bed))
        g.step(ticks:120)
        let before = try g.save()
        XCTAssertTrue(g.breakerRadiation().isEmpty)
        let coast = g.oceanTransfers(involving:nil)
        let measured = try XCTUnwrap(g.breakerStates[0])
        let deposits = coast.receivers.filter { $0.breaker == 0 }
        XCTAssertFalse(deposits.isEmpty)
        XCTAssertTrue(deposits.allSatisfy { $0.response.input.collider == "shelf" })
        let delivered = deposits.reduce(0) { $0 + $1.response.input.energy }
        XCTAssertEqual(delivered,measured.shoreWork.values.reduce(0) { $0 + $1.flow.energy },accuracy:1e-9)
        XCTAssertGreaterThan(delivered,0)
        XCTAssertGreaterThan(measured.returnWork.flow.energy,0)
        XCTAssertEqual(coast.returns.reduce(0) { $0 + $1.flow.power } * Game.timeStep,
                       measured.returnWork.flow.energy,accuracy:1e-9)
        XCTAssertTrue(g.oceanTransfers(involving:"shelf").returns.isEmpty)
        let image = g.scene()
        XCTAssertTrue(image.allDraws.contains { $0.material.kind == .whitewater })
        XCTAssertEqual(g.breakerStates[0]?.water,measured.water)
        XCTAssertEqual(g.oceanReceivers().map(\.water),coast.receivers.map(\.water))
        XCTAssertEqual(try g.save(),before)
        let restored = Game(terrain:false)
        try restored.load(before)
        _ = restored.scene()
        XCTAssertEqual(restored.oceanReceivers().map(\.water),coast.receivers.map(\.water))
        XCTAssertEqual(restored.breakerStates[0]?.water,measured.water)
        g.setVisibility("shelf",hidden:true)
        XCTAssertTrue(g.oceanReceivers().isEmpty)
        XCTAssertTrue(g.oceanTransfers(involving:nil).returns.isEmpty)
    }

    func testZeroGravityAndAHighShelfCannotTriggerAnImpactFromThePacketClock() throws {
        let g = try coast()
        g.physics.gravity = 0
        g.step(ticks:180)
        XCTAssertTrue(g.oceanReceivers().isEmpty)
        XCTAssertTrue(g.oceanTransfers(involving:nil).returns.isEmpty)
        g.physics.gravity = WorldPhysics.standardGravity
        var e = try XCTUnwrap(g.entities["shelf"])
        e.position.y = 7
        try g.upsert(e)
        XCTAssertTrue(g.oceanReceivers().isEmpty)
        XCTAssertTrue(g.oceanTransfers(involving:nil).returns.isEmpty)
    }
}
