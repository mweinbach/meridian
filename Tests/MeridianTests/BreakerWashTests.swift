import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class BreakerWashTests: XCTestCase {
    func testTallFaceKeepsTheBreakingLipWithoutAnArtificialShelterOrOvertopping() throws {
        let wave = Ocean.Breaker(center:.zero,direction:V2(0,1),width:2,height:1,firstTick:10)
        let game = Game(terrain:false)
        game.environment.ocean = Ocean(height:0,breakers:[wave])
        game.camera = Camera(position:D3(0,1,4),pitch:-0.4)
        try game.upsert(Entity(id:"Quay",position:D3(0,0.9,1.02),scale:V3(9,4.3,0.24),surface:.stone))
        game.step(ticks:61)
        let frame = game.scene(indirect:false,aspect:16.0/9)
        let wash = try XCTUnwrap(frame.allDraws.first { $0.material.kind == .water }?.material.albedo)
        let n = OceanContact.side
        XCTAssertEqual(wash.levels[0].height, n*2)
        let front = (n/2-27)*n+n/2
        let behind = (n/2-21)*n+n/2
        let texels = wash.levels[0].pixels
        XCTAssertGreaterThan(texels[front].w,0.8)
        XCTAssertEqual(texels[front].x,0)
        XCTAssertGreaterThan(texels[front+n*n].y,0.5)
        XCTAssertEqual(texels[behind],.zero)
        XCTAssertEqual(texels[behind+n*n],.zero)
        XCTAssertTrue(game.breakerStates.isEmpty)
    }

    func testPackedCrestWashRespectsTheSameBarrierAsTheSheet() throws {
        let wave = Ocean.Breaker(center:.zero,direction:V2(0,1),width:3.1,height:1.6,
                                 firstTick:0,duration:1.48,seed:804,shelter:0.18)
        for shelf in [false,true] {
            let game = Game(terrain:false)
            game.environment.ocean = Ocean(height:0,breakers:[wave])
            game.camera = Camera(position:D3(0.125,1.1,4),pitch:-0.4)
            if shelf {
                try game.upsert(Entity(id:"Shelf",position:D3(0,0.52,0.05),scale:V3(2.66,0.24,1.62),surface:.stone))
            }
            try game.upsert(Entity(id:"Wall",position:D3(0,0.9,1.32),scale:V3(18,4.3,0.24),surface:.metal))
            game.step(ticks:115)
            func sample(_ z: Float) throws -> V4 {
                let frame = game.scene(indirect:false,aspect:16.0/9.0)
                let wash = try XCTUnwrap(frame.allDraws.first { $0.material.kind == .water }?.material.albedo)
                let n = OceanContact.side
                let row = Int((z-4)*OceanContact.density+Float(n)/2)
                return wash.levels[0].pixels[row*n+n/2]
            }
            let ahead = try sample(1.08)
            XCTAssertGreaterThan(ahead.w,0.5)
            if shelf { XCTAssertGreaterThan(ahead.x,0.5) }
            let behind = try sample(1.57)
            XCTAssertEqual(behind.x,0)
            XCTAssertEqual(behind.z,0)
            XCTAssertEqual(behind.w,0)
            game.setVisibility("Wall",hidden:true)
            let open = try sample(1.57)
            XCTAssertGreaterThan(open.w,0.7)
            if shelf { XCTAssertGreaterThan(open.x,0.1) }
        }
    }
}
