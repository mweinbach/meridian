import XCTest
@testable import Meridian

final class UVEditingTests: XCTestCase {
    private let cube = try! ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons()
    private let plane = try! ShapeRecipe(kind: "plane", radius: 0.5, height: 1, segments: 4).polygons()

    private func edit(_ kind: String, _ configure: (inout PolyEdit) -> Void = { _ in }) -> PolyEdit {
        var edit = PolyEdit(kind: kind)
        configure(&edit)
        return edit
    }

    private func count(_ flags: [Bool]) -> Int { flags.filter { $0 }.count }

    /// The planar layout of the 4 by 4 plane in meters, so tests can distort it and measure.
    private func flatPlane() throws -> PolyMesh {
        try plane.applying(edit("uvProject") { $0.mode = "planar"; $0.uv.fit = false })
    }

    // MARK: Seams

    func testSeamsAreSavedOnlyWhenMarkedAndSurviveOtherEdits() throws {
        let top = PolySelector(kind: "box", element: .edge, low: V3(-1, 0.49, -1), high: V3(1, 0.51, 1))
        let marked = try cube.applying(edit("seam") { $0.select = top })
        XCTAssertEqual(count(marked.seams), 4)
        XCTAssertEqual(marked.positions, cube.positions)
        XCTAssertEqual(marked.uvs, cube.uvs)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(cube), as: UTF8.self).contains("seams"))
        let data = try JSONEncoder().encode(marked)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("seams"))
        XCTAssertEqual(try JSONDecoder().decode(PolyMesh.self, from: data).seams, marked.seams)
        XCTAssertEqual(count(try marked.applying(PolyEdit(kind: "subdivide", count: 1)).seams), 8, "each seam edge splits in two")
        let pulled = try marked.applying(PolyEdit(kind: "extrude", select: .faces(facing: V3(0, -1, 0)), amount: 0.3))
        XCTAssertEqual(count(pulled.seams), 4)
        XCTAssertEqual(count(try marked.applying(PolyEdit(kind: "dissolve", select: .faces(facing: V3(1, 0, 0)))).seams), 4)
        XCTAssertEqual(count(try marked.applying(PolySelector.all(.edge).cleared).seams), 0)
        let sphere = try ShapeRecipe(kind: "sphere", segments: 12).polygons()
        XCTAssertEqual(count(sphere.sharp), 0)
        let sharp = try sphere.applying(PolyEdit(kind: "sharp", select: .faces(facing: V3(0, 1, 0), within: 0.3)))
        XCTAssertGreaterThan(count(sharp.sharp), 0)
        XCTAssertEqual(try sharp.applying(edit("seam") { $0.mode = "sharp"; $0.select = .all(.edge) }).seams, sharp.sharp)
        // The box primitive lays each face out alone, so every edge splits the layout.
        XCTAssertEqual(count(try cube.applying(edit("seam") { $0.mode = "islands"; $0.select = .all(.edge) }).seams), 12)
        XCTAssertEqual(try marked.select(PolySelector(kind: "seam")).mask, marked.seams)
    }

    func testUnwrapCutsAtMarkedSeamsByDefault() throws {
        let cylinder = try ShapeRecipe(kind: "cylinder", segments: 16).polygons()
        // The two rims, and one edge down the side.
        var rims: [Int] = []
        for e in 0..<cylinder.edgeCount {
            let (a, b) = cylinder.edgeVertices(e)
            let p = cylinder.positions[a], q = cylinder.positions[b]
            let rim = abs((p.x * p.x + p.z * p.z).squareRoot() - 0.5) < 1e-4 && abs((q.x * q.x + q.z * q.z).squareRoot() - 0.5) < 1e-4
            if rim && p.y == q.y && length(p - q) < 0.25 { rims.append(e) }
        }
        let ys = cylinder.positions.map(\.y)
        let seams = PolySelector(kind: "union", of: [
            PolySelector(kind: "index", element: .edge, indices: rims), .nearest(.edge, to: V3(0.5, (ys.min()! + ys.max()!) / 2, 0)),
        ])
        let marked = try cylinder.applying(edit("seam") { $0.select = seams })
        XCTAssertEqual(count(marked.seams), 33)
        let laid = try marked.applying(edit("uvUnwrap"))
        let metrics = try laid.uvLayout()
        XCTAssertEqual(metrics.islands, 3, "two caps and the side")
        XCTAssertEqual(metrics.flipped, 0)
        XCTAssertEqual(metrics.overlap, 0)
        XCTAssertEqual(metrics.outside, 0)
        XCTAssertLessThan(metrics.angleDistortion, 1.01, "a cylinder side opens flat")
        XCTAssertEqual(metrics.densitySpread, 1, accuracy: 0.02)
        XCTAssertEqual(laid.faceCount, cylinder.faceCount, "no polygon is cut")
        // Without seams the charts grow by facing instead, as `unwrap` does.
        XCTAssertGreaterThan(try cylinder.applying(edit("uvUnwrap")).uvLayout().islands, 3)
    }

    func testFacingChartsFollowPolygonEdges() throws {
        // Smooth curved quads whose two triangles lean apart: charts are chosen per polygon, so none is cut in two.
        for (name, shape) in [("mug", try UVTestModels.mug().applying([PolyEdit(kind: "subdivide", count: 1)])),
                              ("sphere", try ShapeRecipe(kind: "sphere", segments: 24).polygons()),
                              ("box", cube)] {
            let laid = try shape.applying(edit("uvUnwrap") { $0.mode = "charts" })
            let metrics = try laid.uvLayout()
            XCTAssertEqual(laid.faceCount, shape.faceCount, "\(name): no polygon is cut")
            XCTAssertEqual(metrics.overlap, 0, name)
            XCTAssertEqual(metrics.flipped, 0, name)
            XCTAssertLessThan(metrics.stretch, 1.15, name)
        }
        XCTAssertEqual(try cube.applying(edit("uvUnwrap") { $0.mode = "charts" }).uvLayout().islands, 6, "each box side faces its own way")
    }

    func testSelectorsReadTheLayout() throws {
        let layout = try cube.applying(edit("uvUnwrap"))
        let (island, islands) = layout.uvIslands()
        XCTAssertEqual(islands, 6)
        let first = try layout.select(PolySelector(kind: "island", indices: [2]))
        XCTAssertEqual(first.mask, island.map { $0 == 2 })
        let touched = try layout.select(PolySelector(kind: "island", of: [.faces(facing: V3(0, 1, 0))]))
        XCTAssertEqual(count(touched.mask), 1)
        var box = PolySelector(kind: "uvBox", element: .face)
        box.uvLow = V2(0, 0)
        box.uvHigh = V2(0.5, 0.5)
        let corner = try layout.select(box).mask
        XCTAssertGreaterThan(count(corner), 0)
        XCTAssertLessThan(count(corner), 6)
        for f in 0..<layout.faceCount where corner[f] {
            let middle = layout.face(f).reduce(V2.zero) { $0 + layout.uvs[$1] } / Float(layout.face(f).count)
            XCTAssertTrue(middle.x <= 0.5 && middle.y <= 0.5)
        }
        XCTAssertThrowsError(try layout.select(PolySelector(kind: "island", indices: [6])))
        var reversed = box
        reversed.uvLow = V2(1, 1)
        XCTAssertThrowsError(try layout.applying(edit("uvPack") { $0.select = reversed }))
    }

    // MARK: Projection

    func testProjectionsLayFacesOutAtTheirShape() throws {
        let flat = try flatPlane()
        let metrics = try flat.uvLayout()
        XCTAssertEqual(metrics.stretch, 1, accuracy: 1e-5)
        XCTAssertEqual(metrics.mirrored, 0)
        var low = V2(repeating: .infinity), high = -low
        for p in flat.uvs { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
        XCTAssertEqual(high.x - low.x, 1, accuracy: 1e-5, "one unit per meter when not fitted")
        XCTAssertEqual(high.y - low.y, 1, accuracy: 1e-5)
        let fitted = try plane.applying(edit("uvProject") { $0.mode = "planar" })
        XCTAssertTrue(fitted.uvs.allSatisfy { (-1e-5...1.00001).contains($0.x) && (-1e-5...1.00001).contains($0.y) })

        let boxed = try cube.applying(edit("uvProject") { $0.mode = "box" }).uvLayout()
        XCTAssertEqual(boxed.islands, 6)
        XCTAssertEqual(boxed.stretch, 1, accuracy: 1e-4)
        XCTAssertEqual(boxed.mirrored, 0, "no side reads backwards")

        let cylinder = try ShapeRecipe(kind: "cylinder", segments: 24).polygons()
        let wrapped = try cylinder.applying(edit("uvProject") { $0.mode = "cylinder" }).uvLayout()
        XCTAssertEqual(wrapped.islands, 3)
        XCTAssertEqual(wrapped.flipped, 0)
        XCTAssertLessThan(wrapped.perIsland.map(\.angleDistortion).min()!, 1.02)
        let sphere = try ShapeRecipe(kind: "sphere", segments: 24).polygons()
        let globe = try sphere.applying(edit("uvProject") { $0.mode = "sphere" }).uvLayout()
        XCTAssertEqual(globe.islands, 1)
        XCTAssertEqual(globe.flipped, 0)
        XCTAssertEqual(globe.mirrored, 0)

        // Quads follow their grid exactly, and `within` keeps every other face as it was.
        let skewed = try flat.applying(edit("uvTransform") { $0.uv.uvScale = V2(1, 0.3); $0.uv.uvRotation = 0.4 })
        let grid = try skewed.applying(edit("uvProject") { $0.mode = "quads"; $0.uv.fit = false })
        XCTAssertEqual(try grid.uvLayout().angleDistortion, 1, accuracy: 1e-4)
        let half = PolySelector(kind: "box", element: .face, low: V3(-1, -1, -1), high: V3(0, 1, 1))
        let part = try skewed.applying(edit("uvProject") { $0.mode = "planar"; $0.uv.within = half })
        let inside = try skewed.select(half).mask
        for f in 0..<skewed.faceCount where !inside[f] {
            for h in skewed.face(f) { XCTAssertEqual(part.uvs[h], skewed.uvs[h]) }
        }
        XCTAssertThrowsError(try cube.applying(PolyEdit(kind: "triangulate")).applying(edit("uvProject") { $0.mode = "quads" }))

        // A capped tube: the walk stays off the caps at the sharp rims and unrolls the side
        // at its true 6 by 0.5 meters; faces that are not quads keep their coordinates.
        let spine = (0...3).map { V3(Float($0) * 2, 0, 0) }
        let tube = try ShapeRecipe(kind: "sweep", radius: 0.08, segments: 16, spine: spine).polygons()
        let unrolled = try tube.applying(edit("uvProject") { $0.mode = "quads"; $0.uv.fit = false })
        let side = try unrolled.uvLayout().perIsland.max { $0.faces < $1.faces }!
        XCTAssertEqual(side.faces, 48)
        XCTAssertEqual(side.high.x - side.low.x, 0.499, accuracy: 1e-3)
        XCTAssertEqual(side.high.y - side.low.y, 6, accuracy: 1e-4)
        XCTAssertEqual(side.stretch, 1, accuracy: 0.05)
        for f in 0..<tube.faceCount where tube.face(f).count != 4 {
            for h in tube.face(f) { XCTAssertEqual(unrolled.uvs[h], tube.uvs[h]) }
        }
    }

    // MARK: Unwrap and relax

    func testUnwrapOfChosenFacesKeepsPinsAndEveryOtherFace() throws {
        let flat = try flatPlane()
        // Squash the left half, then unwrap it with its border to the right half pinned.
        let left = PolySelector(kind: "box", element: .face, low: V3(-1, -1, -1), high: V3(0, 1, 1))
        let middle = PolySelector(kind: "box", element: .vertex, low: V3(-0.01, -1, -1), high: V3(0.01, 1, 1))
        let squashed = try flat.applying(edit("uvTransform") { $0.select = left; $0.uv.uvScale = V2(0.4, 1); $0.uv.uvPivot = V2(0, 0) })
        let fixed = try squashed.applying(edit("uvUnwrap") { $0.select = left; $0.uv.pins = middle })
        let chosen = try flat.select(left).mask, pinned = try flat.select(middle).mask
        for f in 0..<flat.faceCount {
            for h in flat.face(f) {
                if !chosen[f] { XCTAssertEqual(fixed.uvs[h], squashed.uvs[h], "faces left out stay") }
                if pinned[flat.corners[h]] { XCTAssertEqual(fixed.uvs[h], squashed.uvs[h], "pins hold") }
            }
        }
        let metrics = try fixed.uvLayout()
        XCTAssertEqual(metrics.islands, 1, "the pinned border still joins the halves")
        XCTAssertEqual(metrics.flipped, 0)
        XCTAssertLessThan(metrics.stretch, try squashed.uvLayout().stretch)
        XCTAssertLessThan(metrics.angleDistortion, 1.001, "a flat patch opens without distortion")
        // A lone pin puts the free layout back at its place; none packs a whole mesh.
        let one = PolySelector.nearest(.vertex, to: V3(-0.5, 0, -0.5))
        let moved = try squashed.applying(edit("uvUnwrap") { $0.select = left; $0.uv.pins = one })
        let corner = flat.corners.firstIndex(of: try flat.select(one).mask.firstIndex(of: true)!)!
        XCTAssertEqual(moved.uvs[corner].x, squashed.uvs[corner].x, accuracy: 1e-5)
        XCTAssertEqual(moved.uvs[corner].y, squashed.uvs[corner].y, accuracy: 1e-5)
        XCTAssertThrowsError(try flat.applying(edit("uvUnwrap") { $0.select = PolySelector(kind: "index", element: .face, indices: []) }))
    }

    func testRelaxLowersStretchWithoutTurningFacesOver() throws {
        let sphere = try ShapeRecipe(kind: "sphere", segments: 24).polygons()
        let projected = try sphere.applying(edit("uvProject") { $0.mode = "sphere" })
        let before = try projected.uvLayout()
        let relaxed = try projected.applying(edit("uvRelax") { $0.count = 40 })
        let after = try relaxed.uvLayout()
        XCTAssertLessThan(after.stretch, before.stretch - 0.02)
        XCTAssertEqual(after.flipped, 0)
        XCTAssertEqual(after.islands, before.islands)
        XCTAssertEqual(after.perIsland[0].uvArea, before.perIsland[0].uvArea, accuracy: before.perIsland[0].uvArea * 1e-3, "its size stays")
        // Pinned corners stay where they are.
        let pins = PolySelector(kind: "box", element: .vertex, low: V3(-1, 0.3, -1), high: V3(1, 1, 1))
        let held = try projected.applying(edit("uvRelax") { $0.uv.pins = pins })
        let pinned = try sphere.select(pins).mask
        for h in sphere.corners.indices where pinned[sphere.corners[h]] { XCTAssertEqual(held.uvs[h], projected.uvs[h]) }
        XCTAssertThrowsError(try projected.applying(edit("uvRelax") { $0.count = 0 }))
    }

    // MARK: Transforms

    func testTransformsMoveOnlyTheChosenCorners() throws {
        let layout = try cube.applying(edit("uvUnwrap"))
        let (island, _) = layout.uvIslands()
        let first = PolySelector(kind: "island", indices: [0])
        let moved = try layout.applying(edit("uvTransform") { $0.select = first; $0.uv.uvOffset = V2(0.25, -0.5) })
        for h in layout.corners.indices {
            let expected = island[layout.cornerFaces[h]] == 0 ? layout.uvs[h] + V2(0.25, -0.5) : layout.uvs[h]
            XCTAssertEqual(moved.uvs[h].x, expected.x, accuracy: 1e-6)
            XCTAssertEqual(moved.uvs[h].y, expected.y, accuracy: 1e-6)
        }
        let mirrored = try layout.applying(edit("uvTransform") { $0.select = first; $0.uv.uvScale = V2(-1, 1) }).uvLayout()
        XCTAssertEqual(mirrored.mirrored, 1)
        XCTAssertEqual(mirrored.perIsland[0].low.x, try layout.uvLayout().perIsland[0].low.x, accuracy: 1e-6, "about its own middle")
        // A quarter turn about a given pivot.
        let turned = try layout.applying(edit("uvTransform") { $0.select = first; $0.uv.uvRotation = .pi / 2; $0.uv.uvPivot = .zero })
        let h = island.firstIndex(of: 0).map { layout.face($0).lowerBound }!
        XCTAssertEqual(turned.uvs[h].x, -layout.uvs[h].y, accuracy: 1e-5)
        XCTAssertEqual(turned.uvs[h].y, layout.uvs[h].x, accuracy: 1e-5)
        // Islands mode scales each island about its own middle.
        let shrunk = try layout.applying(edit("uvTransform") { $0.mode = "islands"; $0.uv.uvScale = V2(0.5, 0.5) }).uvLayout()
        for (a, b) in zip(shrunk.perIsland, try layout.uvLayout().perIsland) {
            XCTAssertEqual((a.low + a.high).x / 2, (b.low + b.high).x / 2, accuracy: 1e-5)
            XCTAssertEqual(a.uvArea, b.uvArea / 4, accuracy: 1e-6)
        }
        XCTAssertThrowsError(try layout.applying(edit("uvTransform")))
        XCTAssertThrowsError(try layout.applying(edit("uvTransform") { $0.uv.uvScale = V2(0, 1) }))
    }

    func testAlignWeldSplitAndStitch() throws {
        let flat = try flatPlane()
        let row = PolySelector(kind: "box", element: .vertex, low: V3(-1, -1, -0.01), high: V3(1, 1, 0.01))
        let bent = try flat.applying(edit("uvTransform") { $0.select = row; $0.uv.uvOffset = V2(0, 0.05) })
        let picked = try bent.select(row).mask
        let lined = try bent.applying(edit("uvAlign") { $0.select = row; $0.mode = "v" })
        let vs = Set(bent.corners.indices.filter { picked[bent.corners[$0]] }.map { lined.uvs[$0].y })
        XCTAssertEqual(vs.count, 1, "one v for the whole row")
        let welded = try flat.applying(edit("uvWeld") { $0.select = row; $0.mode = "point" })
        XCTAssertEqual(Set(flat.corners.indices.filter { picked[flat.corners[$0]] }.map { welded.uvs[$0] }).count, 1)

        let one = PolySelector(kind: "index", element: .face, indices: [5])
        let split = try flat.applying(edit("uvSplit") { $0.select = one })
        let parts = try split.uvLayout()
        XCTAssertEqual(parts.islands, 2)
        XCTAssertEqual(parts.overlap, 0, "it moves clear of its island")
        XCTAssertEqual(parts.perIsland.map(\.faces).sorted(), [1, 15])
        // Stitching the edges it shared brings it back exactly.
        let stitched = try split.applying(edit("uvStitch") { $0.select = one })
        XCTAssertEqual(try stitched.uvLayout().islands, 1)
        for h in flat.corners.indices {
            XCTAssertEqual(stitched.uvs[h].x, flat.uvs[h].x, accuracy: 1e-4)
            XCTAssertEqual(stitched.uvs[h].y, flat.uvs[h].y, accuracy: 1e-4)
        }
    }

    func testStraightenLaysQuadsAndChainsOut() throws {
        let flat = try flatPlane()
        let wobbly = try flat.applying(edit("uvTransform") {
            $0.select = PolySelector(kind: "index", element: .vertex, indices: [6, 12])
            $0.uv.uvOffset = V2(0.06, -0.04)
        })
        XCTAssertGreaterThan(try wobbly.uvLayout().angleDistortion, 1.05)
        let grid = try wobbly.applying(edit("uvStraighten") { $0.select = .all(.face) })
        let metrics = try grid.uvLayout()
        XCTAssertEqual(metrics.angleDistortion, 1, accuracy: 1e-4)
        XCTAssertEqual(metrics.flipped, 0)
        XCTAssertEqual(metrics.mirrored, 0)
        // A chain of edges becomes one straight line spaced by its true lengths.
        let row = PolySelector(kind: "box", element: .edge, low: V3(-1, -1, -0.01), high: V3(1, 1, 0.01))
        let straight = try wobbly.applying(edit("uvStraighten") { $0.select = row })
        let chain = try flat.select(row).mask
        var points: [V2] = []
        for e in 0..<flat.edgeCount where chain[e] {
            let h = flat.edgeCorners[e]
            points += [straight.uvs[h], straight.uvs[flat.next(h)]]
        }
        let a = points.min { $0.x < $1.x }!, b = points.max { $0.x < $1.x }!
        for p in points { XCTAssertEqual((b - a).cross(p - a), 0, accuracy: 1e-5) }
        // A sphere's pole triangles are passed over; with no quad at all there is nothing to lay out.
        let sphere = try ShapeRecipe(kind: "sphere", segments: 12).polygons().applying(edit("uvUnwrap"))
        XCTAssertNoThrow(try sphere.applying(edit("uvStraighten") { $0.select = .all(.face) }))
        XCTAssertThrowsError(try cube.applying(PolyEdit(kind: "triangulate")).applying(edit("uvStraighten") { $0.select = .all(.face) }))
    }

    func testDensitySetsTexelsPerMeter() throws {
        let layout = try UVTestModels.crate().applying(edit("uvUnwrap"))
        let first = PolySelector(kind: "island", indices: [1])
        let dense = try layout.applying(edit("uvDensity") { $0.select = first; $0.amount = 300; $0.modifier.resolution = 2048 })
        let metrics = try dense.uvLayout(resolution: 2048)
        XCTAssertEqual(metrics.perIsland[1].texelsPerMeter, 300, accuracy: 0.01)
        XCTAssertEqual(metrics.perIsland[0].texelsPerMeter, try layout.uvLayout(resolution: 2048).perIsland[0].texelsPerMeter, accuracy: 1e-3)
        XCTAssertThrowsError(try layout.applying(edit("uvDensity")))
    }

    // MARK: Packing

    func testPackingBeatsBoxPackingOnModels() throws {
        // Same islands, packed by `unwrap`'s boxes and then by outlines.
        var gains: [String: Double] = [:]
        for (name, shape) in try UVTestModels.all() {
            let boxes = try shape.applying(edit("unwrap"))
            let before = try boxes.uvLayout()
            let packed = try boxes.applying(edit("uvPack") { $0.uv.rotate = "any" })
            let after = try packed.uvLayout()
            XCTAssertEqual(after.islands, before.islands, name)
            XCTAssertEqual(after.overlap, 0, name)
            XCTAssertEqual(after.outside, 0, name)
            XCTAssertEqual(after.densitySpread, 1, accuracy: 0.01, name)
            XCTAssertGreaterThanOrEqual(after.coverage, before.coverage - 1e-5, name)
            gains[name] = after.coverage / before.coverage
        }
        // The crate's six squares fill the same three by two grid either way.
        XCTAssertGreaterThan(gains["mug"]!, 1.05)
        XCTAssertGreaterThan(gains["character"]!, 1.08)
        XCTAssertGreaterThan(gains["pipe"]!, 1.1)
    }

    func testPackKeepsLockedIslandsAndUsesTiles() throws {
        let layout = try UVTestModels.character().applying(edit("uvUnwrap"))
        let (island, _) = layout.uvIslands()
        let locked = PolySelector(kind: "island", indices: [0])
        let packed = try layout.applying(edit("uvPack") { $0.uv.locked = locked; $0.modifier.margin = 8 })
        for h in layout.corners.indices where island[layout.cornerFaces[h]] == 0 { XCTAssertEqual(packed.uvs[h], layout.uvs[h]) }
        XCTAssertEqual(try packed.uvLayout().overlap, 0)
        let tiled = try layout.applying(edit("uvPack") { $0.uv.tiles = 3 })
        let wide = try tiled.uvLayout(tiles: 3)
        XCTAssertEqual(wide.outside, 0)
        XCTAssertEqual(wide.overlap, 0)
        XCTAssertGreaterThan(tiled.uvs.map(\.x).max()!, 2, "the third tile is used")
        XCTAssertGreaterThan(wide.texelsPerMeter, try layout.uvLayout().texelsPerMeter * 1.4)
        // Keep holds the islands' relative sizes; equal gives them one density.
        let uneven = try layout.applying(edit("uvTransform") { $0.select = locked; $0.uv.uvScale = V2(2, 2) })
        XCTAssertGreaterThan(try uneven.applying(edit("uvPack") { $0.mode = "keep" }).uvLayout().densitySpread, 1.9)
        XCTAssertEqual(try uneven.applying(edit("uvPack")).uvLayout().densitySpread, 1, accuracy: 0.01)
        // Without turns every island keeps its orientation.
        let still = try layout.applying(edit("uvPack") { $0.uv.rotate = "none" }).uvLayout()
        for (a, b) in zip(still.perIsland, try layout.uvLayout().perIsland) {
            let ratio = (a.high - a.low) / (b.high - b.low)
            XCTAssertEqual(ratio.x, ratio.y, accuracy: 1e-3)
        }
        XCTAssertThrowsError(try layout.applying(edit("uvPack") { $0.modifier.margin = 200; $0.modifier.resolution = 512 }))
        XCTAssertThrowsError(try layout.applying(edit("uvPack") { $0.uv.rotate = "diagonal" }))
        XCTAssertThrowsError(try layout.applying(edit("uvPack") { $0.uv.tiles = 0 }))
        XCTAssertThrowsError(try layout.applying(edit("uvPack") { $0.uv.pins = locked }), "pack takes no pins")
    }

    func testTinyHugeAndOpenShapesPack() throws {
        for size: Float in [1e-3, 1, 1e3] {
            let crate = try UVTestModels.crate().applying(PolyEdit(kind: "transform", scale: V3(repeating: size)))
            let metrics = try crate.applying(edit("uvUnwrap")).uvLayout()
            XCTAssertEqual(metrics.coverage, 0.65, accuracy: 0.01, "size \(size)")
            XCTAssertEqual(metrics.overlap, 0)
        }
        let open = try plane.applying(edit("uvUnwrap")).uvLayout()
        XCTAssertEqual(open.islands, 1)
        XCTAssertGreaterThan(open.coverage, 0.9)
        // A sliver face and several shells.
        var builder = PolyBuilder(positions: [V3(0, 0, 0), V3(1, 0, 0), V3(1, 0, 1), V3(0, 0, 1), V3(1.00001, 0, 0.5)])
        builder.face([0, 1, 2, 3], [V2](repeating: .zero, count: 4), part: 0)
        builder.face([1, 4, 2], [V2](repeating: .zero, count: 3), part: 0)
        let sliver = try builder.build()
        let laid = try sliver.applying(edit("uvUnwrap")).uvLayout()
        XCTAssertEqual(laid.flipped, 0)
        XCTAssertEqual(laid.overlap, 0)
    }

    func testLayoutsAreTheSameEveryRun() throws {
        let shape = try UVTestModels.character()
        let stack = [edit("uvUnwrap"), edit("uvRelax") { $0.count = 5 }, edit("uvPack") { $0.uv.rotate = "any" }]
        let a = try shape.applying(stack), b = try shape.applying(stack)
        XCTAssertEqual(a.uvs.map(\.x.bitPattern), b.uvs.map(\.x.bitPattern))
        XCTAssertEqual(a.uvs.map(\.y.bitPattern), b.uvs.map(\.y.bitPattern))
        var options = UVPictureOptions()
        options.color = "stretch"
        options.labels = true
        XCTAssertEqual(try a.uvPicture(options).rgb, try b.uvPicture(options).rgb)
    }

    // MARK: Metrics and picture

    func testMetricsMeasureKnownLayouts() throws {
        let flat = try flatPlane()
        let m = try flat.uvLayout(resolution: 512)
        XCTAssertEqual(m.islands, 1)
        XCTAssertEqual(m.perIsland[0].texelsPerMeter, 512, accuracy: 1e-3, "one meter fills one texture width")
        XCTAssertEqual(m.perIsland[0].surfaceArea, 1, accuracy: 1e-6)
        XCTAssertEqual(m.angleDistortion, 1, accuracy: 1e-6)
        XCTAssertEqual(m.areaDistortion, 1, accuracy: 1e-6)
        // A face folded back over its neighbours counts as flipped and overlapping.
        let folded = try flat.applying(edit("uvTransform") {
            $0.select = PolySelector(kind: "index", element: .vertex, indices: [6])
            $0.uv.uvOffset = V2(0.4, 0.4)
        }).uvLayout()
        XCTAssertGreaterThan(folded.flipped, 0)
        XCTAssertGreaterThan(folded.overlap, 0)
        XCTAssertThrowsError(try flat.uvLayout(resolution: 8))
        XCTAssertThrowsError(try flat.uvLayout(tiles: 0))
    }

    func testPictureShowsTheLayout() throws {
        let layout = try cube.applying(edit("uvUnwrap"))
        var options = UVPictureOptions()
        options.width = 200
        let picture = try layout.uvPicture(options)
        XCTAssertEqual(picture.width, 200)
        XCTAssertEqual(picture.rgb.count, picture.width * picture.height * 3)
        XCTAssertEqual(picture.png().prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
        // The window maps back to texture coordinates.
        let middle = picture.uv(at: V2(100, Float(picture.height) / 2))
        XCTAssertEqual(middle.x, 0.5, accuracy: 0.01)
        // A face turned over is drawn red.
        let flat = try flatPlane()
        let folded = try flat.applying(edit("uvTransform") {
            $0.select = PolySelector(kind: "index", element: .face, indices: [0])
            $0.uv.uvScale = V2(-1, 1)
        })
        options.color = "plain"
        let red = try folded.uvPicture(options)
        var reddish = 0
        for i in stride(from: 0, to: red.rgb.count, by: 3) where red.rgb[i] > 150 && red.rgb[i + 1] < 90 { reddish += 1 }
        XCTAssertGreaterThan(reddish, 100)
        options.color = "heat"
        XCTAssertThrowsError(try layout.uvPicture(options))
        options.color = "islands"
        options.width = 4
        XCTAssertThrowsError(try layout.uvPicture(options))
    }

    /// Writes layout pictures of the judged models when UV_PICTURES names a folder.
    func testModelPictures() throws {
        guard let folder = ProcessInfo.processInfo.environment["UV_PICTURES"] else { return }
        for (name, shape) in try UVTestModels.all() {
            for (label, result) in [("unwrap", try shape.applying(edit("uvUnwrap"))),
                                    ("packed", try shape.applying([edit("unwrap"), edit("uvPack") { $0.uv.rotate = "any" }]))] {
                for color in ["islands", "stretch"] {
                    var options = UVPictureOptions()
                    options.color = color
                    options.labels = color == "islands"
                    try result.uvPicture(options).png().write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(label)-\(color).png"))
                }
            }
        }
    }

    /// Prints the cost of each step on the test models and two larger meshes when `UV_TIMINGS` is set.
    func testTimings() throws {
        guard ProcessInfo.processInfo.environment["UV_TIMINGS"] != nil else { return }
        let big = try UVTestModels.character().applying(edit("subdivide"))
        let sphere = try ShapeRecipe(kind: "sphere", radius: 1, segments: 128).polygons()
        for (name, shape) in try UVTestModels.all() + [("character x4", big), ("sphere", sphere)] {
            func time(_ label: String, _ work: () throws -> PolyMesh) rethrows -> PolyMesh {
                let start = DispatchTime.now().uptimeNanoseconds
                let result = try work()
                print(name, shape.faceCount, "faces", label, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9, "s")
                return result
            }
            let unwrapped = try time("uvUnwrap") { try shape.applying(edit("uvUnwrap")) }
            _ = try time("uvRelax 20") { try unwrapped.applying(edit("uvRelax")) }
            _ = try time("uvPack any") { try unwrapped.applying(edit("uvPack") { $0.uv.rotate = "any" }) }
            _ = try time("uvProject box") { try shape.applying(edit("uvProject") { $0.mode = "box" }) }
            _ = try time("uvLayout") { _ = try unwrapped.uvLayout(); return unwrapped }
            _ = try time("uvPicture 512") { _ = try unwrapped.uvPicture(UVPictureOptions()).png(); return unwrapped }
            let boxes = try shape.applying(edit("unwrap"))
            let packed = try boxes.applying(edit("uvPack") { $0.uv.rotate = "any" })
            print(name, "coverage by boxes", try boxes.uvLayout().coverage, "by outlines", try packed.uvLayout().coverage)
        }
    }
}

private extension PolySelector {
    /// An edit that clears seams on these edges, applied to a mesh.
    var cleared: [PolyEdit] { [PolyEdit(kind: "seam", select: self, mode: "clear")] }
}
