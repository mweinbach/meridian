import XCTest
@testable import Meridian

final class LiquidOpticsTests: XCTestCase {
    private let center = D3(1e12, 0, -1e12)

    private func tank(velocity: V3 = .zero, air: Float? = nil) throws -> Game {
        let game = Game(terrain: false)
        var item = Entity(id: "tank", position: center)
        item.liquid = LiquidSettings(size: V3(1.44, 0.72, 0.96), fillMax: V3(1, 0.5, 1),
                                     initialVelocity: velocity, aeration: air)
        try game.upsert(item)
        game.camera = Camera(position: center + D3(0, 0.8, 1.5), pitch: -0.5, fovY: 0.8)
        return game
    }

    func testCoherentTranslationStaysClearAndStirInvalidatesTheOptics() throws {
        let falling = try tank(velocity: V3(1, -2, 0), air: 1)
        let uniform = try XCTUnwrap(falling.liquidMesh("tank"))
        XCTAssertTrue(uniform.vertices.allSatisfy { $0.uv.y == 0 })
        XCTAssertGreaterThan(uniform.vertices.map(\.uv.x).max()!, 2)

        let game = try tank(air: 1)
        let rest = try XCTUnwrap(game.liquidMesh("tank"))
        XCTAssertTrue(rest.vertices.allSatisfy { $0.uv == .zero })
        try game.stirLiquid("tank", at: center + D3(0.32, -0.045, 0), velocity: V3(0, -3, 0), radius: 0.25)
        let stirred = try XCTUnwrap(game.liquidMesh("tank"))
        XCTAssertFalse(rest === stirred)
        XCTAssertEqual(rest.indices, stirred.indices)
        XCTAssertEqual(rest.vertices.map(\.position), stirred.vertices.map(\.position))
        XCTAssertTrue(stirred.vertices.contains { $0.position.x > 0 && $0.uv.y > 0.5 })
        XCTAssertTrue(stirred.vertices.filter { $0.position.x < -0.3 }.allSatisfy { $0.uv.y == 0 })
    }

    func testOpticalEditChangesShadingWithoutReseedingOrChangingReplay() throws {
        let game = try tank()
        try game.stirLiquid("tank", at: center, velocity: V3(0, -2.8, 0), radius: 0.3)
        let state = try XCTUnwrap(game.liquidState("tank"))
        let clear = try XCTUnwrap(game.liquidMesh("tank"))
        let renderer = SoftwareRenderer(), output = try RenderSettings(width: 128, height: 80)
        let original = renderer.render(game.scene(), settings: output)
        var item = try XCTUnwrap(game.entities["tank"])
        item.liquid?.aeration = 0.85
        try game.upsert(item)
        let mixed = try XCTUnwrap(game.liquidMesh("tank"))
        XCTAssertEqual(state, game.liquidState("tank"))
        XCTAssertEqual(clear.indices, mixed.indices)
        XCTAssertTrue(clear.vertices.allSatisfy { $0.uv.y == 0 })
        XCTAssertTrue(mixed.vertices.contains { $0.uv.y > 0.1 })
        let aerated = renderer.render(game.scene(), settings: output)
        XCTAssertNotEqual(original.pixels, aerated.pixels)
        let restored = Game(terrain: false)
        try restored.load(game.save())
        XCTAssertEqual(renderer.render(restored.scene(), settings: output).pixels, aerated.pixels)
        game.step(ticks: 5)
        restored.step(ticks: 5)
        XCTAssertEqual(game.liquidState("tank"), restored.liquidState("tank"))
        XCTAssertEqual(game.liquidReport("tank")?.particles, state.positions.count)
    }

    func testTextureProjectionCannotCreateFoamOrExportSpeedAsTextureCoordinates() throws {
        let game = try tank(air: 1)
        var item = try XCTUnwrap(game.entities["tank"])
        item.uv = UVMapping(offset: V2(3, 4))
        try game.upsert(item)
        let live = try XCTUnwrap(game.scene().draws.first?.mesh)
        XCTAssertTrue(live.vertices.allSatisfy { $0.uv == .zero })
        let glb = try game.exportGLB(entity: item.id)
        let model = try Model(data: glb, baseURL: FileManager.default.temporaryDirectory)
        let exported = try XCTUnwrap(model.parts.first?.mesh)
        XCTAssertFalse(exported.vertices.isEmpty)
        XCTAssertTrue(exported.vertices.allSatisfy { v in
            abs(v.uv.x - v.position.x - 3) < 0.00001 && abs(v.uv.y - v.position.z - 4) < 0.00001
        })
    }
}
