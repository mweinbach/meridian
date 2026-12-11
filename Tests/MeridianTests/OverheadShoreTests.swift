import XCTest
@testable import Meridian

final class OverheadShoreTests: XCTestCase {
    func testAnOverheadDeckDoesNotDisplaceTheWetShelfBelow() throws {
        let wave = Ocean.Breaker(center: .zero, direction: V2(0, 1), width: 3.1, height: 1.6,
                                 firstTick: 0, duration: 1.48, seed: 804)
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0, breakers: [wave])
        try game.upsert(Entity(id: "Stone", position: D3(0, 0.26, 0.2), scale: V3(1.2, 0.2, 0.9), surface: .stone))
        let reference = try XCTUnwrap(game.breakerBeds[0])
        XCTAssertFalse(reference.deposits.isEmpty)
        for id in ["Deck", "Upper deck"] {
            try game.upsert(Entity(id: id, position: D3(0, 2, 0.2), scale: V3(1.2, 0.2, 0.9), surface: .wood))
            let covered = try XCTUnwrap(game.breakerBeds[0])
            XCTAssertEqual(covered.deposits.map(\.index), reference.deposits.map(\.index))
            let i = covered.index(at: .zero)
            XCTAssertEqual(covered.heights[i], reference.heights[i])
            let owner = try XCTUnwrap(covered.surfaces.indices.first { $0 == Int(covered.owner[i]) })
            XCTAssertEqual(covered.surfaces[owner].kind, .stone)
            XCTAssertTrue(game.remove(id))
        }
    }
}
