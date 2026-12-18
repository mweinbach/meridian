import XCTest
@testable import Meridian

final class SplineEditTests: XCTestCase {
    func scroll() throws -> Game {
        let game = Game(terrain: false)
        var recipe = ShapeRecipe(kind: "curve")
        recipe.curve = CurveShape(splines: [Spline(points: [V3(0, 0, 0), V3(1, 1, 0), V3(2, 0, 0)].map { SplinePoint($0) })],
                                  bevel: CurveBevel(radius: 0.05))
        try game.modelShape(recipe, as: "scroll")
        return game
    }

    func splines(_ game: Game) -> [Spline] { game.shapes["scroll"]!.curve!.splines }

    func testEditsByIndexAndNear() throws {
        let game = try scroll()
        let length = splines(game)[0].arcLength
        var insert = SplineEdit(.insert)
        insert.near = V3(1.5, 1, 0)
        try game.editCurve("scroll", insert)
        XCTAssertEqual(splines(game)[0].points.count, 4)
        XCTAssertEqual(splines(game)[0].arcLength, length, accuracy: 1e-5)
        try game.editCurve("scroll", SplineEdit(.move, near: V3(2, 0, 0), position: V3(3, -1, 0)))
        XCTAssertEqual(splines(game)[0].points.last?.position, V3(3, -1, 0))
        try game.editCurve("scroll", SplineEdit(.add, position: V3(3, 1, 0)))
        XCTAssertEqual(splines(game)[0].points.count, 5)
        var handle = SplineEdit(.handle, point: 1)
        handle.kind = .vector
        try game.editCurve("scroll", handle)
        XCTAssertEqual(splines(game)[0].points[1].handle, .vector)
        var free = SplineEdit(.handle, point: 2)
        free.side = .out
        free.offset = V3(0.5, 0, 0)
        try game.editCurve("scroll", free)
        XCTAssertEqual(splines(game)[0].points[2].handleOut, V3(0.5, 0, 0))
        var radius = SplineEdit(.radius, point: 0)
        radius.value = 3
        try game.editCurve("scroll", radius)
        XCTAssertEqual(try game.shapePolygons("scroll").bounds.low.x, -0.15, accuracy: 0.02)
        try game.editCurve("scroll", SplineEdit(.close))
        XCTAssertTrue(splines(game)[0].isClosed)
        XCTAssertTrue(try game.shapePolygons("scroll").isClosed)
        var add = SplineEdit(.addSpline)
        add.points = [SplinePoint(V3(0, 5, 0)), SplinePoint(V3(1, 5, 0))]
        try game.editCurve("scroll", add)
        XCTAssertEqual(splines(game).count, 2)
        var join = SplineEdit(.join, spline: 1)
        join.other = 0
        XCTAssertThrowsError(try game.editCurve("scroll", join))
        try game.editCurve("scroll", SplineEdit(.removeSpline, spline: 1))
        XCTAssertEqual(splines(game).count, 1)
    }

    func testFailedEditsLeaveTheShape() throws {
        let game = try scroll()
        let before = game.shapes["scroll"]
        XCTAssertThrowsError(try game.editCurve("scroll", SplineEdit(.move, point: 9, position: V3(0, 0, 0))))
        XCTAssertThrowsError(try game.editCurve("scroll", SplineEdit(.move, point: 1, position: V3(1e7, 0, 0))))
        XCTAssertThrowsError(try game.editCurve("scroll", SplineEdit(.weight, point: 1)))
        XCTAssertThrowsError(try game.editCurve("nothing", SplineEdit(.close)))
        XCTAssertThrowsError(try game.editCurve("scroll", SplineEdit(.close), target: .path))
        XCTAssertEqual(game.shapes["scroll"], before)
    }

    func testSectionsRailAndBevelTargets() throws {
        let game = Game(terrain: false)
        var recipe = ShapeRecipe(kind: "loft")
        recipe.loft = LoftShape(sections: [SplineTests.circle(0.5), SplineTests.circle(0.3, z: 1)])
        try game.modelShape(recipe, as: "vase")
        var move = SplineEdit(.move, spline: 1, point: 0)
        move.by = V3(0.2, 0, 0)
        try game.editCurve("vase", move)
        XCTAssertEqual(game.shapes["vase"]?.loft?.sections?[1].points[0].position.x ?? 0, 0.5, accuracy: 1e-6)
        var rail = SplineEdit(.addSpline)
        rail.points = [SplinePoint(V3(0, 0, 0)), SplinePoint(V3(0, 0, 2))]
        try game.editCurve("vase", rail, target: .rail)
        XCTAssertNotNil(game.shapes["vase"]?.loft?.rail)
        XCTAssertThrowsError(try game.editCurve("vase", rail, target: .rail)) { XCTAssertTrue("\($0)".contains("one spline"), "\($0)") }
    }
}
