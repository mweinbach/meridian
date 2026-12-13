import XCTest
@testable import Meridian

final class PolySelectorFittingTests: XCTestCase {
    private func pick(_ mesh: PolyMesh, _ selector: PolySelector) throws -> PolySelection { try mesh.select(selector) }

    private func fitted(_ mesh: PolyMesh, _ selection: PolySelection, file: StaticString = #filePath, line: UInt = #line) throws -> PolySelector {
        let selector = mesh.selector(for: selection)
        try selector.validate()
        XCTAssertEqual(try mesh.select(selector), selection, "\(selector.kind) resolves to the pick", file: file, line: line)
        let data = try JSONEncoder().encode(selector)
        XCTAssertEqual(try JSONDecoder().decode(PolySelector.self, from: data), selector, file: file, line: line)
        return selector
    }

    func testWholeAndEmptySelections() throws {
        let box = try ShapeRecipe(kind: "box").polygons()
        for element in PolyElement.allCases {
            XCTAssertEqual(try fitted(box, box.select(.all(element))), .all(element))
            let none = PolySelection(element, [Bool](repeating: false, count: box.count(of: element)))
            XCTAssertEqual(try fitted(box, none), PolySelector(kind: "index", element: element, indices: []))
        }
    }

    func testFacesPreferDirectionAndSurviveAResize() throws {
        let box = try ShapeRecipe(kind: "box").polygons()
        let top = try pick(box, .faces(facing: V3(0, 1, 0)))
        let selector = try fitted(box, top)
        XCTAssertEqual(selector.kind, "normal")
        // The same saved selector still means the top after the box changes size.
        let tall = try ShapeRecipe(kind: "box", radius: 2, height: 7).polygons()
        let again = try tall.select(selector)
        XCTAssertEqual(again.count, 1)
        XCTAssertEqual(tall.faceCenter(again.indices[0]).y, 3.5, accuracy: 1e-5)
        var sides = [Bool](repeating: false, count: box.faceCount)
        for f in 0..<box.faceCount where abs(box.faceNormal(f).y) < 0.5 { sides[f] = true }
        let ring = try fitted(box, PolySelection(.face, sides))
        XCTAssertEqual(ring.kind, "union")
        XCTAssertEqual(ring.of?.map(\.kind), ["normal", "normal", "normal", "normal"])
    }

    func testVerticesAndEdgesOfAFaceLowerItsSelector() throws {
        let box = try ShapeRecipe(kind: "box").polygons()
        let top = try pick(box, .faces(facing: V3(0, 1, 0)))
        for element in [PolyElement.vertex, .edge] {
            let selector = try fitted(box, box.converting(top, to: element))
            XCTAssertEqual(selector.kind, "normal")
            XCTAssertEqual(selector.element, element)
            let wide = try ShapeRecipe(kind: "box", radius: 3).polygons()
            XCTAssertEqual(try wide.select(selector).count, 4)
        }
    }

    func testEdgesPreferFlagsLoopsAndRings() throws {
        let cylinder = try ShapeRecipe(kind: "cylinder", segments: 12).polygons()
        XCTAssertEqual(try fitted(cylinder, PolySelection(.edge, cylinder.sharp)).kind, "sharp")
        let cut = try cylinder.applying(PolyEdit(kind: "loopCut", select: .nearest(.edge, to: V3(0.5, 0, 0)), count: 1))
        let seed = try pick(cut, .nearest(.edge, to: V3(0.5, 0, 0.13)))
        let loop = try pick(cut, PolySelector(kind: "loop", of: [.nearest(.edge, to: cut.edgeMidpoint(seed.indices[0]))]))
        XCTAssertEqual(loop.count, 12)
        let selector = try fitted(cut, loop)
        XCTAssertEqual(selector.kind, "loop")
        XCTAssertEqual(selector.of?.first?.kind, "nearest")
        // More segments upstream: the saved loop still runs all the way around.
        let finer = try ShapeRecipe(kind: "cylinder", segments: 20).polygons()
            .applying(PolyEdit(kind: "loopCut", select: .nearest(.edge, to: V3(0.5, 0, 0)), count: 1))
        XCTAssertEqual(try finer.select(selector).count, 20)
        let open = try ShapeRecipe(kind: "plane", segments: 4).polygons()
        XCTAssertEqual(try fitted(open, pick(open, PolySelector(kind: "boundary"))).kind, "boundary")
        let rung = try pick(open, PolySelector(kind: "ring", of: [.nearest(.edge, to: V3(0, 0, -0.5))]))
        XCTAssertEqual(try fitted(open, rung).kind, "ring")
    }

    func testRegionsUseAPaddedBoxAndSmallPicksUseNearest() throws {
        let plane = try ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 8).polygons()
        let region = try pick(plane, PolySelector(kind: "box", element: .face, low: V3(-1, -1, -1), high: V3(0, 1, 0)))
        XCTAssertEqual(region.count, 16)
        let box = try fitted(plane, region)
        XCTAssertEqual(box.kind, "box")
        // Midway to the neighbours: the box is not tight on the selected centroids.
        XCTAssertGreaterThan(try XCTUnwrap(box.high).x, -0.125)
        XCTAssertLessThan(try XCTUnwrap(box.high).x, 0.125)
        // Twice the segments: the same region, now 64 faces.
        let finer = try ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 16).polygons()
        XCTAssertEqual(try finer.select(box).count, 64)
        var two = [Bool](repeating: false, count: plane.vertexCount)
        two[3] = true
        two[40] = true
        let near = try fitted(plane, PolySelection(.vertex, two))
        XCTAssertEqual(near.kind, "union")
        XCTAssertEqual(near.of?.map(\.kind), ["nearest", "nearest"])
    }

    func testScatteredSelectionFallsBackToIndices() throws {
        let plane = try ShapeRecipe(kind: "plane", segments: 16).polygons()
        var mask = [Bool](repeating: false, count: plane.faceCount)
        for f in stride(from: 0, to: plane.faceCount, by: 3) { mask[f] = true }
        let selector = try fitted(plane, PolySelection(.face, mask))
        XCTAssertEqual(selector.kind, "index")
        XCTAssertEqual(selector.indices?.count, mask.filter { $0 }.count)
    }

    func testShellsAndFlatRegions() throws {
        let pair = try ShapeRecipe(kind: "box").polygons().applying(PolyEdit(kind: "array", count: 2, offset: V3(3, 0, 0)))
        let one = try pick(pair, PolySelector(kind: "linked", of: [.nearest(.face, to: V3(3, 0.5, 0))]))
        XCTAssertEqual(one.count, 6)
        XCTAssertEqual(try fitted(pair, one).kind, "linked")
        let slab = try ShapeRecipe(kind: "box").polygons()
            .applying(PolyEdit(kind: "loopCut", select: .nearest(.edge, to: V3(0, 0.5, 0.5)), count: 2))
        let top = try pick(slab, .faces(facing: V3(0, 1, 0)))
        XCTAssertEqual(top.count, 3)
        XCTAssertEqual(try fitted(slab, top).kind, "normal")
    }
}
