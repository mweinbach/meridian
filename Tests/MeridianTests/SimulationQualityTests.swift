import Foundation
import XCTest
@testable import Meridian

/// Offline rate: substeps multiply, authored timing stays on 60 Hz.
final class SimulationQualityTests: XCTestCase {
    static func stack() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        for i in 0..<10 {
            // A slight lean, so a soft solver lets the column walk.
            try game.upsert(Entity(id: "box\(i)", position: D3(0.012 * Double(i), 0.5 + Double(i) * 1.001, 0), body: Body(mass: 1)))
        }
        return game
    }

    static func cloth() throws -> Game {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.8, height: 1.2, segments: 12), as: "sheet")
        var banner = Entity(id: "banner", mesh: "sheet", position: D3(0, 3, 0), pitch: .pi / 2)
        banner.cloth = ClothSettings(fabric: FabricSettings(preset: .canvas))
        try game.upsert(banner)
        game.environment.weather = Weather(wind: V3(6, 0, 2), rain: 0, wetness: 0)
        return game
    }

    static func liquid() throws -> Game {
        let game = Game(terrain: false)
        var tank = Entity(id: "tank", position: D3(0, 1, 0))
        tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1, fillMin: V3(0.05, 0.05, 0.05), fillMax: V3(0.45, 0.8, 0.95))
        try game.upsert(tank)
        return game
    }

    /// A few numbers that describe each solver's outcome.
    static func measure(_ game: Game) -> [String: Double] {
        var out = [String: Double]()
        if let top = game.entities["box9"] {
            out["top height"] = top.position.y
            out["top drift"] = (top.position.x * top.position.x + top.position.z * top.position.z).squareRoot()
            out["standing"] = Double((0..<10).filter { (game.entities["box\($0)"]?.position.y ?? 0) > 0.5 + Double($0) * 0.9 }.count)
        }
        if let motion = game.clothMotion["banner"] {
            let points = motion.particles.map(\.point)
            let n = Double(points.count)
            out["cloth mean y"] = points.reduce(0) { $0 + Double($1.y) } / n
            out["cloth mean x"] = points.reduce(0) { $0 + Double($1.x) } / n
            let ys = points.map { Double($0.y) }
            out["cloth spread y"] = (ys.max() ?? 0) - (ys.min() ?? 0)
        }
        if let state = game.liquidStates["tank"] {
            let n = Double(state.positions.count)
            out["liquid mean y"] = state.positions.reduce(0) { $0 + Double($1.y) } / n
            out["liquid top y"] = Double(state.positions.map(\.y).max() ?? 0)
            out["liquid kinetic"] = state.velocities.reduce(0) { $0 + Double(($1 * $1).sum()) } / (2 * n)
        }
        return out
    }

    static func run(_ make: () throws -> Game, quality: SimulationQuality?, ticks: Int) throws -> (state: [String: Double], seconds: Double) {
        let game = try make()
        game.simulationQuality = quality
        let clock = ContinuousClock()
        let elapsed = clock.measure { game.step(ticks: ticks) }
        return (measure(game), Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18)
    }

    func testRateOneIsExactAndHigherRatesChangeOnlyTheSolverWork() throws {
        let plain = try Self.stack(), exact = try Self.stack(), fine = try Self.stack()
        exact.simulationQuality = SimulationQuality(rate: 1)
        fine.simulationQuality = SimulationQuality(rate: 2, velocityIterations: 12)
        for game in [plain, exact, fine] { game.step(ticks: 30) }
        XCTAssertEqual(try exact.save(), try plain.save())
        XCTAssertNotEqual(try fine.save(), try plain.save())
        XCTAssertEqual(fine.tick, plain.tick, "authored time stays on the 60 Hz clock")
        XCTAssertEqual(fine.physics, plain.physics, "quality is not saved into the scene")
        XCTAssertThrowsError(try SimulationQuality(rate: 17).validate())
    }

    func testLiquidRunsPastItsAuthoredLimitsOnlyOffline() throws {
        let game = try Self.liquid()
        game.simulationQuality = SimulationQuality(rate: 4, liquidIterations: 16)
        game.step(ticks: 3)
        let count = try XCTUnwrap(game.entities["tank"]?.liquid).particleCount
        let state = try XCTUnwrap(game.liquidStates["tank"])
        XCTAssertGreaterThan(count, 0)
        XCTAssertEqual(state.positions.count, count, "8 substeps and 16 iterations must not drop the tank")
        XCTAssertTrue(state.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        var authored = try XCTUnwrap(game.entities["tank"]?.liquid)
        authored.substeps = 8
        XCTAssertFalse(authored.isValid, "saved scenes keep the authored limits")
    }

    /// Prints how each solver responds to the offline rate. Set
    /// MERIDIAN_MEASURE_QUALITY=1 to run it; it takes about a minute.
    func testMeasureHowSolversRespondToTheOfflineRate() throws {
        guard ProcessInfo.processInfo.environment["MERIDIAN_MEASURE_QUALITY"] == "1" else {
            throw XCTSkip("Set MERIDIAN_MEASURE_QUALITY=1 to measure offline rates")
        }
        let cases: [(String, () throws -> Game, Int)] = [("stack", Self.stack, 300), ("cloth", Self.cloth, 180), ("liquid", Self.liquid, 120)]
        let variants: [(String, SimulationQuality?)] = [
            ("rate 1", nil), ("rate 2", SimulationQuality(rate: 2)), ("rate 4", SimulationQuality(rate: 4)),
            ("rate 8", SimulationQuality(rate: 8)),
            ("rate 1 · 4× iterations", SimulationQuality(velocityIterations: 32, positionIterations: 12, liquidIterations: 16, fabricSubsteps: nil))
        ]
        for (name, make, ticks) in cases {
            print("== \(name), \(ticks) ticks ==")
            for (label, quality) in variants {
                let (state, seconds) = try Self.run(make, quality: quality, ticks: ticks)
                let fields = state.keys.sorted().map { "\($0) \(String(format: "%.4f", state[$0]!))" }.joined(separator: " · ")
                print("  \(label): \(fields) · \(String(format: "%.2f", seconds * 1000 / Double(ticks))) ms/tick")
            }
        }
    }
}
