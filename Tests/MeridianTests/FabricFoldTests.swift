import XCTest
@testable import Meridian

final class FabricFoldTests: XCTestCase {
    private func sheet(_ turns: [Float]?, pins: ClothSettings.Pins = .top, n: Int = 10) throws -> Game {
        let game = Game(terrain: false)
        let left = pins == .left
        try game.modelShape(ShapeRecipe(kind: "plane", radius: left ? 0.18 : 0.06, height: left ? 0.12 : 0.36,
                                        segments: n), as: "material")
        var sheet = Entity(id: "strip", mesh: "material", position: D3(1e12, 1, -1e12))
        sheet.cloth = ClothSettings(pins: pins, damping: 0.08, gravity: 0, fabric:
            FabricSettings(preset: .wool, drag: 0, foldProfile: turns), closedHem: true)
        try game.upsert(sheet)
        return game
    }

    func testTurnsAreConservedAcrossResolutionsAndZeroIsTheOriginalSolver() throws {
        for count in [3, 6, 15, 16, 32] {
            let angles = FabricFold.turns([-0.6, 1.05, -0.25], segments: count)
            XCTAssertEqual(angles.count, count - 1)
            XCTAssertEqual(angles.reduce(0, +), 0.2, accuracy: 0.00001)
        }
        let flat = try sheet(nil), zero = try sheet([0, 0])
        for game in [flat, zero] {
            game.environment.weather = Weather(wind: V3(1, 2, 3), rain: 0.3)
            game.step(ticks: 16)
        }
        XCTAssertEqual(flat.clothMotion["strip"]?.particles.map(\.point), zero.clothMotion["strip"]?.particles.map(\.point))
        for invalid: [Float] in [[], [0, 1, 2, 1, 0], [.pi + 0.01], [-4], [.nan]] {
            XCTAssertThrowsError(try sheet(invalid))
        }
    }

    func testSignedFoldFollowsTheSeamAndDoesNotMoveItsPins() throws {
        for pins: ClothSettings.Pins in [.top, .left] {
            var heights = [Float]()
            for turn: Float in [-1.4, 1.4] {
                let game = try sheet([turn], pins: pins)
                game.step(ticks: 72)
                let p = try XCTUnwrap(game.clothMotion["strip"]?.particles)
                let grid = try XCTUnwrap(game.clothGrids["strip"])
                for i in grid.fixed.indices where grid.fixed[i] {
                    XCTAssertEqual(p[i].point, grid.rest.vertices[i].position)
                }
                let start = pins == .top ? 110 : 10, step = pins == .top ? 1 : 11
                let chord = (p[start].point + p[start + 10 * step].point) * 0.5
                heights.append(p[start + 5 * step].point.y - chord.y)
                let posed = try XCTUnwrap(game.presentedEntity("strip"))
                let draw = game.clothMesh(posed, rest: grid.rest)
                XCTAssertGreaterThan(draw.vertices.count, 2 * p.count)
                XCTAssertTrue(draw.vertices.allSatisfy { abs(length($0.normal) - 1) < 1e-5 })
            }
            XCTAssertGreaterThan(heights[0], 0.002)
            XCTAssertLessThan(heights[1], -0.002)
            XCTAssertEqual(heights[0], -heights[1], accuracy: 0.00002)
        }
    }

    func testFreeHingePreservesLinearAndAngularMomentum() {
        let points = [V3(-1, 0.32, 1.12), V3(0, 0, 1), V3(1.2, -0.12, 0.88), V3(0.05, 0.03, 0)]
        let weights: [Float] = [1, 0.5, 2, 0.3]
        var state = points.map { ClothMotion.Particle(point: $0, prior: $0) }, lambda: Float = 0
        let fold = FabricFold(a: 0, b: 1, c: 2, hinge: 3, length: 1, turn: 0.8, compliance: 0.1)
        state.withUnsafeMutableBufferPointer { fold.solve($0, weight: weights, massScale: 1, lambda: &lambda) }
        XCTAssertGreaterThan(abs(lambda), 0.001)
        func angle(_ p: [V3]) -> Float {
            let axis = normalized(p[1] - p[3])
            let u = p[1] - p[0], v = p[2] - p[1]
            let a = normalized(u - axis * dot(axis, u))
            let b = normalized(v - axis * dot(axis, v))
            return atan2f(dot(cross(a, b), axis), dot(a, b))
        }
        var linear = V3.zero, angular = V3.zero
        for i in points.indices {
            let impulse = (state[i].point - points[i]) / weights[i]
            linear += impulse
            angular += cross(points[i], impulse)
            for axis in 0..<3 {
                var plus = points, minus = points
                plus[i][axis] += 0.001
                minus[i][axis] -= 0.001
                let gradient = (angle(plus) - angle(minus)) / 0.002
                XCTAssertEqual(impulse[axis] / lambda, gradient, accuracy: 0.0003)
            }
        }
        XCTAssertLessThan(length(linear), 1e-5)
        XCTAssertLessThan(length(angular), 1e-5)
    }

    func testLengthwiseRestTurnBowsTheDropWithoutChangingTheSeam() throws {
        for seam: ClothSettings.Pins in [.top, .left] {
            var bends = [Float]()
            for sign: Float in [-1, 1] {
                let game = try sheet(nil, pins: seam)
                var item = game.entities["strip"]!
                item.cloth?.fabric?.dropProfile = [sign * 0.65, sign * 0.65]
                try game.upsert(item)
                game.step(ticks: 54)
                let points = try XCTUnwrap(game.clothMotion["strip"]?.particles)
                let start = seam == .top ? 5 : 55, step = seam == .top ? 11 : 1
                let a = points[start].point, b = points[start + 5 * step].point, c = points[start + 10 * step].point
                XCTAssertEqual(a, try XCTUnwrap(game.mesh("material")?.vertices[start].position))
                bends.append(b.y - (a.y + c.y) / 2)
            }
            XCTAssertGreaterThan(bends[0], 0.002)
            XCTAssertEqual(bends[0], -bends[1], accuracy: 1e-5)
        }
    }

    func testMovingScarfLimitsTravelRelativeToItsCarrier() throws {
        let game = try sheet([0.45, -0.65])
        var strip = game.entities["strip"]!
        strip.velocity = D3(0, 0, -8)
        try game.upsert(strip)
        game.step(ticks: 48)
        let report = try XCTUnwrap(game.clothReport("strip"))
        XCTAssertEqual(report.peakSpeed, 8, accuracy: 0.1)
        XCTAssertLessThan(report.maxWarpStrain, 0.06)
        XCTAssertLessThan(report.maxWeftStrain, 0.06)
    }

    func testFoldedSheetKeepsContactAndReplaysThroughACut() throws {
        let game = try sheet([-0.7, 1.4, -0.5])
        var strip = game.entities["strip"]!
        let cap = CollisionCapsule(start: V3(-0.04, -0.028, 0), end: V3(0.04, -0.028, 0), radius: 0.032)
        strip.cloth?.capsules = [cap]
        strip.cloth?.fabric?.drag = 1.1
        strip.cloth?.fabric?.dropProfile = [0.65, -0.4]
        strip.cloth?.fabric?.selfCollision = true
        try game.upsert(strip)
        game.environment.weather = Weather(wind: V3(0.3, -2, 1), rain: 0.6, wetness: 0.1)
        game.step(ticks: 20)
        let state = try XCTUnwrap(game.clothMotion[strip.id])
        for p in state.particles.dropFirst(11) {
            XCTAssertLessThan(length(cap.project(p.point, padding: 0.0014) - p.point), 1e-5)
        }
        var next = strip
        next.position += D3(200, 0, 0)
        next.yaw = 1.1
        next.pitch = 0.4
        var moved = state
        moved.placeAfterCut(next)
        for i in state.particles.indices {
            let local = V3(Basis(next).inverse(D3(moved.particles[i].point)))
            XCTAssertLessThan(length(local - state.particles[i].point), 1e-5)
        }
        let copy = Game()
        try copy.load(game.save())
        for world in [game, copy] { world.step(ticks: 23) }
        XCTAssertEqual(try game.save(), try copy.save())
    }
}
