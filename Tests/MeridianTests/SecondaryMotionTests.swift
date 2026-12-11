import XCTest
@testable import Meridian

final class SecondaryMotionTests: XCTestCase {
    func testClothAndIndependentTanksMatchSerialTicks() throws {
        let game = Game(terrain: false)
        game.environment.weather = Weather(wind: V3(3,0,1), rain: 0.32)
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.24, height: 0.6, segments: 12), as: "canvas")
        var sheet = Entity(id: "Flag", mesh: "canvas", position: D3(0,0.5,0))
        sheet.cloth = ClothSettings(fabric: FabricSettings(foldProfile: [0.35,-0.45], dropProfile: [-0.2,0.1]))
        try game.upsert(sheet)
        sheet.id = "Service pennant"
        sheet.position.x += 1.8
        sheet.cloth?.collisions = false
        try game.upsert(sheet)
        let fill = V3(0.8,0.6,0.8)
        for (i, name) in ["A drop", "B basin", "C basin"].enumerated() {
            var tank = Entity(id: name, position: D3(Double(i-1)*2,0,0))
            tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
                                         fillMax: i == 0 ? V3(repeating: 0.1) : fill)
            try game.upsert(tank)
        }
        try game.upsert(Entity(id: "Paddle", position: D3(0,-0.08,0), scale: V3(0.12,0.3,0.3),
                               velocity: D3(0.25,0,0), body: Body(kind: .kinematic)))
        game.step()
        let initial = game.liquidStates
        try game.preRoll(ticks: 3, liquids: false)
        XCTAssertEqual(game.liquidStates, initial)
        let serial = try game.fork()
        for _ in 0..<8 {
            XCTAssertNil(serial.advanceLiquids(overlapCloth: false))
            serial.updateCloth()
            try game.preRoll(ticks: 1)
            XCTAssertEqual(try game.save(), try serial.save())
        }
        XCTAssertNotEqual(game.liquidStates, initial)
        game.step(ticks: 6)
        serial.step(ticks: 6)
        XCTAssertEqual(try game.save(), try serial.save())
    }
}
