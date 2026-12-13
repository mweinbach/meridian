import XCTest
@testable import Meridian

final class PolySelectionTests: XCTestCase {
    private let cube = try! PolyMesh(Mesh.cube())
    private let grid = try! PolyMesh(try! ShapeRecipe(kind: "plane", radius: 2, height: 4, segments: 4).build())

    func testConversionsBetweenElements() throws {
        let top = try cube.select(.faces(facing: V3(0, 1, 0)))
        XCTAssertEqual(top.element, .face)
        XCTAssertEqual(top.count, 1)
        XCTAssertEqual(cube.converting(top, to: .vertex).count, 4)
        XCTAssertEqual(cube.converting(top, to: .edge).count, 4)
        let corner = try cube.select(.nearest(.vertex, to: V3(1, 1, 1)))
        XCTAssertEqual(corner.indices.map { cube.positions[$0] }, [V3(0.5, 0.5, 0.5)])
        XCTAssertEqual(cube.converting(corner, to: .face).count, 0)
        XCTAssertEqual(cube.converting(cube.converting(top, to: .vertex), to: .face), top)
        let three = try cube.select(PolySelector(kind: "nearest", element: .face, point: V3(1, 1, 1), count: 3))
        XCTAssertEqual(cube.converting(three, to: .vertex).count, 7)
    }

    func testGrowShrinkAndLinked() throws {
        let top = PolySelector.faces(facing: V3(0, 1, 0))
        XCTAssertEqual(try cube.select(PolySelector(kind: "grow", of: [top])).count, 5)
        XCTAssertEqual(try cube.select(PolySelector(kind: "grow", steps: 2, of: [top])).count, 6)
        let center = PolySelector(kind: "box", element: .face, low: V3(-1.1, -1, -1.1), high: V3(1.1, 1, 1.1))
        XCTAssertEqual(try grid.select(center).count, 4)
        XCTAssertEqual(try grid.select(PolySelector(kind: "grow", of: [center])).count, 16)
        let block = PolySelector(kind: "box", element: .face, low: V3(-2.1, -1, -2.1), high: V3(1.1, 1, 1.1))
        XCTAssertEqual(try grid.select(block).count, 9)
        XCTAssertEqual(try grid.select(PolySelector(kind: "shrink", of: [block])).count, 4)
        XCTAssertEqual(try cube.select(PolySelector(kind: "linked", of: [.nearest(.vertex, to: .zero)])).count, 8)
    }

    func testLoopsRingsAndBoundaries() throws {
        // The plane's middle row of X edges at z = 0.
        let seed = PolySelector.nearest(.edge, to: V3(0.5, 0, 0))
        let loop = try grid.select(PolySelector(kind: "loop", of: [seed]))
        XCTAssertEqual(loop.count, 4)
        XCTAssertTrue(loop.indices.allSatisfy { abs(grid.edgeMidpoint($0).z) < 1e-6 })
        let ring = try grid.select(PolySelector(kind: "ring", of: [seed]))
        XCTAssertEqual(ring.count, 5)
        XCTAssertTrue(ring.indices.allSatisfy { abs(grid.edgeMidpoint($0).x - 0.5) < 1e-6 })
        XCTAssertEqual(try grid.select(PolySelector(kind: "boundary")).count, 16)
        let border = try grid.select(PolySelector(kind: "loop", of: [.nearest(.edge, to: V3(0.5, 0, 2))]))
        XCTAssertEqual(border.count, 16)
        let vertical = try cube.select(PolySelector(kind: "ring", of: [.nearest(.edge, to: V3(0.5, 0, 0.5))]))
        XCTAssertEqual(vertical.count, 4)
    }

    func testGeometricSelectors() throws {
        let cylinder = try PolyMesh(try ShapeRecipe(kind: "cylinder", segments: 12).build())
        XCTAssertEqual(try cylinder.select(PolySelector(kind: "sharp", angle: 0.6)).count, 24)
        XCTAssertEqual(try cylinder.select(PolySelector(kind: "sharp")).count, 24)
        let cap = try cylinder.select(PolySelector(kind: "coplanar", of: [.nearest(.face, to: V3(0, 1, 0))]))
        XCTAssertTrue(cap.indices.allSatisfy { cylinder.faceNormal($0).y > 0.999 })
        XCTAssertGreaterThan(cap.count, 0)
        XCTAssertEqual(try cube.select(PolySelector(kind: "coplanar", of: [.faces(facing: V3(1, 0, 0))])).count, 1)
        XCTAssertEqual(try grid.select(PolySelector(kind: "coplanar", of: [.nearest(.face, to: .zero)])).count, 16)
        let upper = PolySelector(kind: "box", low: V3(-1, 0, -1), high: V3(1, 1, 1))
        XCTAssertEqual(try cube.select(upper).count, 4)
        XCTAssertEqual(try cube.select(PolySelector(kind: "invert", of: [upper])).count, 4)
        let sides = PolySelector(kind: "subtract", of: [.all(.face), .faces(facing: V3(0, 1, 0)), .faces(facing: V3(0, -1, 0))])
        XCTAssertEqual(try cube.select(sides).count, 4)
        XCTAssertEqual(try cube.select(PolySelector(kind: "intersect", of: [.all(.face), upper])).count, 1)
        XCTAssertEqual(try cube.select(PolySelector(kind: "union", of: [upper, .nearest(.vertex, to: V3(0, -1, 0))])).count, 5)
        XCTAssertEqual(try cube.select(PolySelector(kind: "part", part: 0)).count, 6)
        XCTAssertEqual(try cube.select(PolySelector(kind: "index", element: .edge, indices: [0, 3])).count, 2)
    }

    func testInvalidSelectorsAreRejected() throws {
        XCTAssertThrowsError(try cube.select(PolySelector(kind: "bogus")))
        XCTAssertThrowsError(try cube.select(PolySelector(kind: "normal")))
        XCTAssertThrowsError(try cube.select(PolySelector(kind: "box", low: V3(1, 1, 1), high: .zero)))
        XCTAssertThrowsError(try cube.select(PolySelector(kind: "index", element: .face, indices: [6]))) {
            XCTAssertTrue("\($0)".contains("does not exist"))
        }
        XCTAssertThrowsError(try cube.select(PolySelector(kind: "loop")))
        var deep = PolySelector.all(.face)
        for _ in 0..<20 { deep = PolySelector(kind: "invert", of: [deep]) }
        XCTAssertThrowsError(try cube.select(deep))
        let json = #"{"kind":"normal","direction":[0,1,0],"angel":0.1}"#
        XCTAssertThrowsError(try JSONDecoder().decode(PolySelector.self, from: Data(json.utf8)))
        let good = #"{"kind":"loop","of":[{"kind":"nearest","element":"edge","point":[0.5,0,0]}]}"#
        let selector = try JSONDecoder().decode(PolySelector.self, from: Data(good.utf8))
        XCTAssertEqual(try grid.select(selector).count, 4)
    }

    /// A geometric selection keeps its meaning when the base recipe's resolution changes.
    func testSelectorsSurviveRecipeChanges() throws {
        let rim = PolySelector(kind: "intersect", of: [PolySelector(kind: "sharp"),
                                                      PolySelector(kind: "box", element: .edge, low: V3(-2, 0.9, -2), high: V3(2, 1.1, 2))])
        for segments in [8, 12, 24] {
            let mesh = try PolyMesh(try ShapeRecipe(kind: "cylinder", radius: 1, height: 2, segments: segments).build())
            let loop = try mesh.select(rim)
            XCTAssertEqual(loop.count, segments)
            XCTAssertTrue(loop.indices.allSatisfy { abs(mesh.edgeMidpoint($0).y - 1) < 1e-5 })
        }
    }
}
