import XCTest
@testable import Meridian

final class PolyStackCacheTests: XCTestCase {
    override func tearDown() { PolyStackCache.shared.isEnabled = true }

    private func recipe(seed: Int) -> ShapeRecipe {
        var noise = PolyEdit(kind: "displace", amount: 0.05, mode: "noise")
        noise.modifier.seed = seed
        return ShapeRecipe(kind: "box", edits: [PolyEdit(kind: "bevel", amount: 0.1), PolyEdit(kind: "subdivide", count: 2), noise])
    }

    func testChangingALateEditReusesThePrefixAndMatchesAnUncachedBuild() throws {
        let cache = PolyStackCache.shared
        cache.removeAll()
        let first = try recipe(seed: 1).polygons()
        XCTAssertEqual(cache.misses, 4, "the welded start and three edits")
        XCTAssertEqual(try recipe(seed: 1).polygons(), first)
        XCTAssertEqual(cache.hits, 1)
        let second = try recipe(seed: 2).polygons()
        XCTAssertEqual(cache.hits, 2, "resumed after the subdivision")
        XCTAssertEqual(cache.misses, 5, "only the displacement ran")
        cache.isEnabled = false
        XCTAssertEqual(try recipe(seed: 2).polygons(), second)
        XCTAssertEqual(try recipe(seed: 1).polygons(), first)
        XCTAssertEqual(cache.hits, 2)
        // Operands are part of the key: a different cutter is a different step.
        cache.isEnabled = true
        var cut = PolyEdit(kind: "boolean", offset: V3(0.5, 0.5, 0.5))
        cut.modifier.operand = "cutter"
        let notch = ShapeRecipe(kind: "box", edits: [cut])
        let small = try notch.polygons(inputs: PolyModifierInputs(operands: ["cutter": try ShapeRecipe(kind: "box").polygons()]))
        let large = try notch.polygons(inputs: PolyModifierInputs(operands: ["cutter": try ShapeRecipe(kind: "box", radius: 0.75, height: 1.5).polygons()]))
        XCTAssertEqual(small.volume, 0.875, accuracy: 1e-5)
        XCTAssertEqual(large.volume, 1 - 0.421875, accuracy: 1e-5)
    }
}
