import XCTest
@testable import Meridian

/// Awkward strings in many installed fonts, bevelled at widths that are wider than
/// the thinnest strokes of most of them. Every case must build a clean solid.
/// macOS only; fonts that are not installed are skipped.
final class TextStressTests: XCTestCase {
    static let fonts = ["Georgia", "Helvetica Neue", "Times New Roman", "Menlo", "Futura", "Didot", "Zapfino", "Avenir Next",
                        "Baskerville", "SF Pro", "Courier New", "Optima", "Palatino", "Copperplate", "Snell Roundhand", "Hiragino Sans"]
    static let strings = ["Qg@&8%$#", "Wäffle ÅÉîõü", "0123456789", "{[(<i;j!?>)]}", "Tofu AVATAR fi fl", "日本語 あい"]

    func installed() throws -> [String] {
        #if os(macOS)
        let found = Self.fonts.filter { (try? TextShape.systemFont($0)) != nil }
        guard !found.isEmpty else { throw XCTSkip("None of the stress fonts is installed") }
        return found
        #else
        throw XCTSkip("Installed fonts are read on macOS")
        #endif
    }

    func recipe(_ string: String, _ font: String, bevel: PlanarBevel?) -> ShapeRecipe {
        var recipe = ShapeRecipe(kind: "text")
        var text = TextShape(string: string, systemFont: font, size: 0.3, depth: 0.08, bevel: bevel)
        text.resolution = nil
        recipe.text = text
        return recipe
    }

    func testBevelledTextInManyFonts() throws {
        let fonts = try installed()
        var problems: [String] = [], built = 0
        for font in fonts {
            for (i, string) in Self.strings.enumerated() {
                let game = Game(terrain: false)
                let plain: PolyMesh
                do {
                    try game.modelShape(recipe(string, font, bevel: nil), as: "plain")
                    plain = try game.shapePolygons("plain")
                } catch {
                    problems.append("\(font) #\(i) unbevelled: \(error)")
                    continue
                }
                let shells = Set(plain.shells()).count
                for width in [0.004, 0.01, 0.03] as [Float] {
                    for segments in [1, 2, 4] {
                        let label = "\(font) #\(i) width \(width) segments \(segments)"
                        let bevel = PlanarBevel(width: width, segments: segments)
                        do {
                            try game.modelShape(recipe(string, font, bevel: bevel), as: "a")
                            try game.modelShape(recipe(string, font, bevel: bevel), as: "b")
                            let mesh = try game.shapePolygons("a"), again = try game.shapePolygons("b")
                            built += 1
                            if !mesh.isClosed { problems.append("\(label): not closed") }
                            if mesh.volume <= 0 { problems.append("\(label): volume \(mesh.volume)") }
                            let count = Set(mesh.shells()).count
                            if count != shells { problems.append("\(label): \(count) shells, unbevelled \(shells)") }
                            if mesh.positions != again.positions { problems.append("\(label): differs between runs") }
                            let crossings = CurveGeometry.selfIntersections(mesh, tolerance: 1e-7, limit: 1)
                            if !crossings.isEmpty { problems.append("\(label): runs through itself") }
                        } catch {
                            problems.append("\(label): \(error)")
                        }
                    }
                }
            }
        }
        print("Text stress: \(fonts.count) fonts, \(built) bevelled builds, \(problems.count) problems")
        for p in problems { print("PROBLEM", p) }
        XCTAssertEqual(problems, [], problems.prefix(40).joined(separator: "\n"))
    }
}
