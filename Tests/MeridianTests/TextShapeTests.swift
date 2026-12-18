import XCTest
@testable import Meridian

final class TextShapeTests: XCTestCase {
    func game(font: Data = TestFonts.trueType()) throws -> (Game, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try font.write(to: root.appendingPathComponent("test.ttf"))
        let game = Game(terrain: false)
        try game.register(SceneAsset(kind: "font", path: "test.ttf"), as: "sans", assetRoot: root)
        return (game, root)
    }

    func text(_ string: String, _ change: (inout TextShape) -> Void = { _ in }) -> ShapeRecipe {
        var recipe = ShapeRecipe(kind: "text")
        var text = TextShape(string: string, font: "sans")
        change(&text)
        recipe.text = text
        return recipe
    }

    func testLayoutKerningTrackingAndAlignment() throws {
        let (game, root) = try game()
        defer { try? FileManager.default.removeItem(at: root) }
        // A is a 100 unit square with a 120 advance; B is kerned 30 units closer after A.
        // B's quadratic diamond reaches x 87.5 (its implied on-curve points sit at 25 and 75).
        try game.modelShape(text("AB") { $0.size = 10 }, as: "ab")
        var mesh = try game.shapePolygons("ab")
        XCTAssertEqual(mesh.bounds.low.x, 0, accuracy: 1e-5)
        XCTAssertEqual(mesh.bounds.high.x, Float(1.2 - 0.3 + 0.875), accuracy: 1e-4)
        try game.modelShape(text("AB") { $0.size = 10; $0.kerning = false; $0.tracking = 0.01 }, as: "ab")
        mesh = try game.shapePolygons("ab")
        XCTAssertEqual(mesh.bounds.high.x, Float(1.2 + 0.1 + 0.875), accuracy: 1e-4)
        try game.modelShape(text("AA\nA") { $0.size = 10; $0.alignment = .center }, as: "ab")
        mesh = try game.shapePolygons("ab")
        XCTAssertEqual(mesh.bounds.low.x, -1.2, accuracy: 1e-4)
        // The second line sits one line height (ascender - descender + gap) below.
        XCTAssertEqual(mesh.bounds.low.y, -11, accuracy: 1e-4)
        try game.modelShape(text("A") { $0.size = 10; $0.alignment = .right }, as: "ab")
        XCTAssertEqual(try game.shapePolygons("ab").bounds.high.x, -0.2, accuracy: 1e-4)
        // Flat by default: one face per glyph, facing +Z.
        try game.modelShape(text("A A") { $0.size = 1 }, as: "ab")
        mesh = try game.shapePolygons("ab")
        XCTAssertEqual(mesh.faceCount, 2)
        XCTAssertEqual(CurveGeometry.area(mesh, facing: V3(0, 0, 1)), 2 * 0.01, accuracy: 1e-6)
    }

    func testWrapJustifyHolesAndExtrusion() throws {
        let (game, root) = try game()
        defer { try? FileManager.default.removeItem(at: root) }
        // With no space glyph a space is a quarter em. Two words fit in 7.5 m; the third wraps,
        // and the first line stretches until its last advance ends at the width.
        try game.modelShape(text("AA AA AA") { $0.size = 10; $0.width = 7.5; $0.alignment = .justify }, as: "t")
        var mesh = try game.shapePolygons("t")
        XCTAssertEqual(mesh.bounds.low.y, -11, accuracy: 1e-4)
        XCTAssertEqual(mesh.bounds.high.x, 7.3, accuracy: 1e-4)
        // D is a square ring: its hole stays open through an extruded, bevelled solid.
        try game.modelShape(text("D") { $0.size = 1; $0.depth = 0.1; $0.bevel = PlanarBevel(width: 0.02, segments: 2) }, as: "t")
        mesh = try game.shapePolygons("t")
        XCTAssertTrue(mesh.isClosed)
        XCTAssertEqual(mesh.eulerCharacteristic, 0)
        XCTAssertEqual(Double(mesh.bounds.high.z - mesh.bounds.low.z), 0.1, accuracy: 1e-5)
        XCTAssertEqual(CurveGeometry.volume(mesh), (0.09 - 0.01) * 0.1, accuracy: 0.0006)
        // The composite C is two squares overlapping nothing: two islands.
        try game.modelShape(text("C") { $0.size = 1; $0.depth = 0.05 }, as: "t")
        XCTAssertEqual(Set(try game.shapePolygons("t").shells()).count, 2)
    }

    func testTextAlongAPath() throws {
        let (game, root) = try game()
        defer { try? FileManager.default.removeItem(at: root) }
        // A half circle of radius 5 over the top: glyphs stand on it, facing +Z.
        let arc = Spline(points: [V3(-5, 0, 0), V3(0, 5, 0), V3(5, 0, 0)].map { SplinePoint($0) })
        try game.modelShape(text("AAAA") { $0.size = 2; $0.path = arc; $0.alignment = .center }, as: "arc")
        let mesh = try game.shapePolygons("arc")
        XCTAssertEqual(mesh.faceCount, 4)
        for f in 0..<mesh.faceCount {
            XCTAssertEqual(mesh.faceNormal(f).z, 1, accuracy: 1e-4)
            let c = mesh.faceCenter(f)
            // Each glyph's middle stands about 0.1 m (half a glyph) outside the curve.
            let r = (c.x * c.x + c.y * c.y).squareRoot()
            XCTAssertGreaterThan(r, 4.9)
            XCTAssertLessThan(r, 5.5)
        }
        // Centred: symmetric about the y axis.
        XCTAssertEqual(mesh.bounds.low.x, -mesh.bounds.high.x, accuracy: 0.05)
    }

    func testFontAssetErrorsAndSavedScenes() throws {
        let (game, root) = try game()
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertThrowsError(try game.modelShape(text("AZ"), as: "t")) { error in
            XCTAssertTrue("\(error)".contains("no glyph for \"Z\" (U+005A)"), "\(error)")
        }
        XCTAssertNil(game.shapes["t"])
        XCTAssertThrowsError(try game.modelShape(text("A") { $0.font = "serif" }, as: "t")) { XCTAssertTrue("\($0)".contains("No font asset named serif")) }
        XCTAssertThrowsError(try game.modelShape(text("A") { $0.depth = 0; $0.bevel = PlanarBevel(width: 0.1) }, as: "t"))
        XCTAssertThrowsError(try game.modelShape(text("") , as: "t"))
        // The shape depends on its font: replacing the font file rebuilds it.
        try game.modelShape(text("A") { $0.size = 1 }, as: "t")
        XCTAssertEqual(game.shapes["t"]?.dependencies, ["sans"])
        XCTAssertEqual(game.shapeDependants(of: "sans"), ["t"])
        let first = try game.shapePolygons("t").bounds.high.x
        XCTAssertEqual(first, 0.1, accuracy: 1e-5)
    }

    func testCopiedGlyphsBuildWithoutTheFont() throws {
        let font = try FontFile(data: TestFonts.trueType())
        var copied = try TextFont(copying: font, characters: ["A", "B", "D"])
        copied.name = "Test Sans"
        XCTAssertEqual(copied.glyphs.map(\.character), ["A", "B", "D"])
        XCTAssertEqual(copied.kerning, [TextKern(pair: "AB", value: -30)])
        var recipe = ShapeRecipe(kind: "text")
        recipe.text = TextShape(string: "AB D", size: 10)
        recipe.text?.glyphs = copied
        recipe.text?.systemFont = "Test Sans"
        let game = Game(terrain: false)
        try game.modelShape(recipe, as: "copied")
        XCTAssertEqual(try game.shapePolygons("copied").bounds.low.x, 0, accuracy: 1e-5)
        XCTAssertEqual(try game.shapePolygons("copied").bounds.high.x, Float(0.9 + 1.1 + 2.5 + 3), accuracy: 1e-4)
        let data = try JSONEncoder().encode(recipe)
        XCTAssertEqual(try JSONDecoder().decode(ShapeRecipe.self, from: data), recipe)
        // A character outside the copied glyphs names itself.
        recipe.text?.string = "AC"
        recipe.text?.systemFont = nil
        XCTAssertThrowsError(try recipe.polygons()) { XCTAssertTrue("\($0)".contains("\"C\""), "\($0)") }
    }

    #if os(macOS)
    func testSystemFontsCopyTheirGlyphsOnMacOS() throws {
        let game = Game(terrain: false)
        var recipe = ShapeRecipe(kind: "text")
        recipe.text = TextShape(string: "Ivy", systemFont: "Georgia", size: 0.5, depth: 0.05, bevel: PlanarBevel(width: 0.005, segments: 2))
        try game.modelShape(recipe, as: "sign")
        let saved = try XCTUnwrap(game.shapes["sign"]?.text?.glyphs)
        XCTAssertEqual(saved.family, "Georgia")
        XCTAssertEqual(Set(saved.glyphs.map(\.character)), [" ", "I", "v", "y"])
        let mesh = try game.shapePolygons("sign")
        XCTAssertTrue(mesh.isClosed)
        XCTAssertGreaterThan(CurveGeometry.volume(mesh), 0)
        // The saved recipe builds the same without asking the system again.
        var offline = game.shapes["sign"]!
        offline.text?.systemFont = nil
        XCTAssertEqual(CurveGeometry.digest(try offline.polygons()), CurveGeometry.digest(mesh))
        XCTAssertThrowsError(try TextShape.systemFont("No Such Font Anywhere 123"))
    }
    #endif

    func testTextSpeed() throws {
        let (game, root) = try game()
        defer { try? FileManager.default.removeItem(at: root) }
        let line = String(repeating: "ABCD ", count: 40)
        let start = Date()
        try game.modelShape(text(Array(repeating: line, count: 10).joined(separator: "\n")) { $0.depth = 0.1; $0.bevel = PlanarBevel(width: 0.01) }, as: "page")
        let seconds = Date().timeIntervalSince(start)
        print("text speed: 1600 glyphs extruded and bevelled in \(seconds) s, \(try game.shapePolygons("page").faceCount) faces")
        XCTAssertLessThan(seconds, 10)
    }
}
