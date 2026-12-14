import XCTest
@testable import Meridian

/// Spacing measured by copy size, exact counts, and that the old behaviour
/// is untouched when neither is asked for.
final class ScatterSizeTests: XCTestCase {
    /// A 20 m square of level ground.
    private var field: ScatterSurface {
        let up = V3(0, 1, 0)
        let ground = Mesh(vertices: [Vertex(position: V3(0, 0, 0), normal: up, uv: V2(0, 0)), Vertex(position: V3(0, 0, 20), normal: up, uv: V2(0, 1)),
                                     Vertex(position: V3(20, 0, 20), normal: up, uv: V2(1, 1)), Vertex(position: V3(20, 0, 0), normal: up, uv: V2(1, 0))],
                          indices: [0, 1, 2, 0, 2, 3])
        return ScatterSurface([ground])
    }

    private func recipe(_ json: String) throws -> ScatterRecipe { try JSONDecoder().decode(ScatterRecipe.self, from: Data(json.utf8)) }

    func testSpacingBySizeGivesBigCopiesMoreRoom() throws {
        let sized = try recipe(#"{"count":120,"spacing":0.6,"spacingBySize":true,"scale":[0.5,3],"seed":2}"#).place(on: field, sources: 1)
        XCTAssertEqual(sized.placements.count, 120)
        var tightest = Double.infinity
        for (i, a) in sized.placements.enumerated() {
            for b in sized.placements[(i + 1)...] {
                let d = a.position - b.position, apart = (d * d).sum().squareRoot()
                XCTAssertGreaterThanOrEqual(apart, 0.6 * Double(a.scale + b.scale) / 2 - 1e-9)
                tightest = min(tightest, apart)
            }
        }
        // Small copies may sit closer than the plain spacing; plain spacing never allows that.
        XCTAssertLessThan(tightest, 0.6)
        let plain = try recipe(#"{"count":120,"spacing":0.6,"scale":[0.5,3],"seed":2}"#).place(on: field, sources: 1)
        let explicit = try recipe(#"{"count":120,"spacing":0.6,"spacingBySize":false,"exact":false,"scale":[0.5,3],"seed":2}"#).place(on: field, sources: 1)
        XCTAssertEqual(plain.placements, explicit.placements, "leaving the new fields false changes nothing")
        XCTAssertNotEqual(plain.placements, sized.placements)
    }

    func testExactPlacesTheWholeCountOrSaysHowManyFit() throws {
        let loose = try recipe(#"{"density":0.5,"seed":3}"#).place(on: field, mask: { $0.x < 0.5 ? 1 : 0 }, sources: 1)
        XCTAssertLessThan(loose.placements.count, 200, "density alone keeps only the tries that pass")
        let exact = try recipe(#"{"density":0.5,"exact":true,"seed":3}"#).place(on: field, mask: { $0.x < 0.5 ? 1 : 0 }, sources: 1)
        XCTAssertEqual(exact.placements.count, 200)
        XCTAssertTrue(exact.placements.allSatisfy { $0.position.x < 10 })
        XCTAssertThrowsError(try recipe(#"{"count":500,"spacing":2,"exact":true}"#).place(on: field, sources: 1)) { error in
            XCTAssertTrue("\(error)".contains("of 500 copies fit"), "\(error)")
        }
    }
}
