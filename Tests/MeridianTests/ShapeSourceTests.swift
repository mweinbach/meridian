import XCTest
@testable import Meridian

final class ShapeSourceTests: XCTestCase {
    private let lift = PolyEdit(kind: "extrude", select: .faces(facing: V3(0, 1, 0)), amount: 0.5)
    private let crease = PolyEdit(kind: "crease", select: PolySelector(kind: "sharp", angle: 1), amount: 1)

    private func copy(of source: String, edits: [PolyEdit]? = nil) -> ShapeRecipe {
        ShapeRecipe(kind: "mesh", edits: edits, source: source)
    }

    /// block → copy → detail, each starting from the one before; detail is drawn.
    private func scene() throws -> Game {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "box", edits: [lift, crease]), as: "block")
        try game.modelShape(copy(of: "block", edits: [PolyEdit(kind: "transform", scale: V3(2, 1, 1))]), as: "copy")
        try game.modelShape(copy(of: "copy", edits: [PolyEdit(kind: "bevel", amount: 0.05)]), as: "detail")
        try game.upsert(Entity(id: "prop", mesh: "detail", position: .zero))
        return game
    }

    func testStartsFromTheSourcePolygonsAsTheyAre() throws {
        let game = try scene()
        let block = try game.shapePolygons("block"), copied = try game.shapePolygons("copy")
        XCTAssertEqual(copied.faceCount, block.faceCount)
        XCTAssertEqual(copied.creases, block.creases, "creases come through, not a welded triangle mesh")
        XCTAssertEqual(copied.volume, 2 * block.volume, accuracy: 1e-5)
        XCTAssertEqual(try game.shapePolygons("copy", upTo: 0), block)
        XCTAssertEqual(game.shapeDependants(of: "block"), ["copy", "detail"])
    }

    func testChangingTheSourceRebuildsReadersWithoutStaleCache() throws {
        let game = try scene()
        let before = try game.shapePolygons("detail")
        try game.modelShape(ShapeRecipe(kind: "box", radius: 1, edits: [lift, crease]), as: "block")
        let after = try game.shapePolygons("detail")
        XCTAssertNotEqual(after, before)
        PolyStackCache.shared.isEnabled = false
        defer { PolyStackCache.shared.isEnabled = true }
        XCTAssertEqual(try game.shapePolygons("detail"), after)
        XCTAssertEqual(game.assets.meshes["detail"]?.indices.count, after.triangleCount * 3)
        // A source change that breaks a reader is refused and names it.
        try game.modelShape(copy(of: "block", edits: [PolyEdit(kind: "part", select: PolySelector(kind: "index", element: .face, indices: [9]), part: 1)]), as: "copy")
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "box"), as: "block")) { error in
            XCTAssertTrue("\(error)".contains("Shape copy, which reads block, no longer builds"), "\(error)")
        }
        XCTAssertEqual(game.shapes["block"]?.edits?.count, 2)
    }

    func testCyclesThroughSourcesAndOperandsAreRefused() throws {
        let game = try scene()
        XCTAssertThrowsError(try game.modelShape(copy(of: "detail"), as: "block")) { error in
            XCTAssertTrue("\(error)".contains("block → detail → copy → block"), "\(error)")
        }
        XCTAssertThrowsError(try game.modelShape(copy(of: "loop"), as: "loop")) { error in
            XCTAssertTrue("\(error)".contains("Shape loop reads itself"), "\(error)")
        }
        var cut = PolyEdit(kind: "boolean", offset: V3(0.5, 0.5, 0.5))
        cut.modifier.operand = "detail"
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "box", edits: [cut]), as: "block"))
        XCTAssertEqual(game.shapes["block"], ShapeRecipe(kind: "box", edits: [lift, crease]))
        try game.modelShape(ShapeRecipe(kind: "hair"), as: "fur")
        XCTAssertThrowsError(try game.modelShape(copy(of: "fur"), as: "shaved"))
        var part = copy(of: "block")
        part.sourcePart = .index(0)
        XCTAssertThrowsError(try game.modelShape(part, as: "piece"))
    }

    func testRenameRemoveAndSaveFollowTheSource() throws {
        let game = try scene()
        XCTAssertThrowsError(try game.removeShape("block")) { error in
            XCTAssertTrue("\(error)".contains("shapes copy"), "\(error)")
        }
        let digest = game.assets.meshes["detail"].map(StackDigest.init)
        try game.renameShape("block", to: "brick")
        XCTAssertEqual(game.shapes["copy"]?.source, "brick")
        XCTAssertEqual(game.assets.meshes["detail"].map(StackDigest.init), digest)
        let saved = try game.save()
        let loaded = Game(terrain: false)
        PolyStackCache.shared.removeAll()
        try loaded.load(saved)
        XCTAssertEqual(loaded.assets.meshes["detail"].map(StackDigest.init), digest)
        XCTAssertEqual(try loaded.save(), saved)
    }
}
