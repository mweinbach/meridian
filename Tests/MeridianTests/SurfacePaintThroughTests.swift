import Foundation
import XCTest
@testable import Meridian

final class SurfacePaintThroughTests: XCTestCase {
    private func unwrappedSurface(_ mesh: Mesh, resolution: Int = 256) throws -> PaintSurface {
        let unwrapped = try mesh.uvUnwrapped(MeshUnwrapOptions(method: .angle, resolution: resolution, margin: 6)).mesh
        return try PaintSurface(parts: [(0, unwrapped)])
    }

    private func makeCanvas(_ surface: PaintSurface, size: Int = 256, threads: Int? = nil) throws -> SurfacePaintCanvas {
        let doc = SurfacePaint(name: "test", source: "m", width: size, height: size,
                               base: PaintValues(color: .zero),
                               layers: [PaintLayer(name: "p", kind: .paint)])
        return try SurfacePaintCanvas(document: doc, surface: surface, textures: { _ in nil }, files: { _ in nil }, threads: threads)
    }

    private func sampleColor(_ canvas: SurfacePaintCanvas, at p: V3) -> V3 {
        let hit = canvas.tree.closest(to: p)!
        let c = canvas.atlas.surface.triangles[hit.triangle], s = canvas.atlas.surface
        let uv = s.uvs[Int(c.x)] * hit.weights.x + s.uvs[Int(c.y)] * hit.weights.y + s.uvs[Int(c.z)] * hit.weights.z
        let lanes = canvas.evaluate(Int(canvas.atlas.source[canvas.atlas.texelIndex(uv)]))
        return V3(lanes[0], lanes[1], lanes[2])
    }

    private func dab(_ p: V3, normal: V3, radius: Float, depth: Float? = nil, through: Bool = true,
                     falloff: BrushFalloff = .constant) -> PaintStroke {
        PaintStroke(brush: BrushStroke(samples: [BrushSample(p, normal: normal)], radius: radius, strength: 1, falloff: falloff),
                    values: PaintValues(color: V3(1, 0, 0)), paintThrough: through ? true : nil, depth: depth)
    }

    func testTiltedThinPlatePaintedAndThickBlockNotPainted() throws {
        // 6 mm plate tilted about Z by 0.6 rad.
        let roll: Float = 0.6
        let plate = try Mesh.cube().transformed(scale: V3(0.006, 0.2, 0.2), roll: roll)
        let surface = try unwrappedSurface(plate)
        let canvas = try makeCanvas(surface)
        let n = normalized(V3(cosf(roll), sinf(roll), 0))
        let front = n * 0.003, back = -n * 0.003
        try canvas.paint([dab(front, normal: n, radius: 0.03)], layer: "p")
        XCTAssertEqual(sampleColor(canvas, at: front).x, 1, accuracy: 1e-4)
        XCTAssertEqual(sampleColor(canvas, at: back).x, 1, accuracy: 1e-4)
        // Far from dab on back face remains clean.
        let tangent = V3(-sinf(roll), cosf(roll), 0)
        XCTAssertEqual(sampleColor(canvas, at: back + tangent * 0.07).x, 0, accuracy: 1e-4)

        // 30 cm block: back face is far past default depth (0.06 m).
        let block = try Mesh.cube().transformed(scale: V3(repeating: 0.3))
        let bCanvas = try makeCanvas(try unwrappedSurface(block))
        try bCanvas.paint([dab(V3(0.15, 0, 0), normal: V3(1, 0, 0), radius: 0.03)], layer: "p")
        XCTAssertEqual(sampleColor(bCanvas, at: V3(0.15, 0, 0)).x, 1, accuracy: 1e-4)
        XCTAssertEqual(sampleColor(bCanvas, at: V3(-0.15, 0, 0)).x, 0, accuracy: 1e-4)
    }

    func testStopsAfterFirstExitOnParallelWallsAndOverhangingEdge() throws {
        // Wall 1 (narrower than the brush): x in [-0.004, 0.004], y in [-0.012, 0.012].
        // Wall 2 (wide, 12 mm behind wall 1): x in [-0.024, -0.016], y in [-0.12, 0.12].
        let wall1 = try Mesh.cube().transformed(scale: V3(0.008, 0.024, 0.2))
        let wall2 = try Mesh.cube().transformed(translation: V3(-0.020, 0, 0), scale: V3(0.008, 0.24, 0.2))
        let surface = try unwrappedSurface(try Mesh.merged([wall1, wall2]))
        let canvas = try makeCanvas(surface)
        try canvas.paint([dab(V3(0.004, 0, 0), normal: V3(1, 0, 0), radius: 0.04, depth: 0.08)], layer: "p")

        XCTAssertEqual(sampleColor(canvas, at: V3(0.004, 0, 0)).x, 1, accuracy: 1e-4, "wall 1 front")
        XCTAssertEqual(sampleColor(canvas, at: V3(-0.004, 0, 0)).x, 1, accuracy: 1e-4, "wall 1 back")
        // Directly behind wall 1 AND in the overhang region (y = 0.025 < radius 0.04).
        for y: Float in [0, 0.025, -0.025] {
            XCTAssertEqual(sampleColor(canvas, at: V3(-0.016, y, 0)).x, 0, accuracy: 1e-4, "wall 2 front y=\(y)")
            XCTAssertEqual(sampleColor(canvas, at: V3(-0.024, y, 0)).x, 0, accuracy: 1e-4, "wall 2 back y=\(y)")
        }
    }

    func testPlateStandingOnBlockLeavesBlockTopUnpainted() throws {
        // Vertical 8 mm plate unioned onto a 0.24 m block at y = 0.
        let block = try ShapeRecipe(kind: "box", radius: 0.12, height: 0.10).polygons()
            .placed(offset: V3(0, -0.05, 0), rotation: nil, scale: nil)
        let plate = try ShapeRecipe(kind: "box", radius: 0.004, height: 0.092).polygons()
            .placed(offset: V3(0, 0.044, 0), rotation: nil, scale: V3(1, 1, 15))
        var unionEdit = PolyEdit(kind: "boolean", mode: "union")
        unionEdit.modifier.operand = "p"
        let stand = try block.applying(unionEdit, inputs: PolyModifierInputs(operands: ["p": plate]))
        let surface = try unwrappedSurface(try stand.mesh(), resolution: 512)
        let canvas = try makeCanvas(surface, size: 512)

        // Stroke along the plate's +X side down close to y = 0 with radius overlapping the block top.
        let samples = (0...8).map { i in
            BrushSample(V3(0.004, 0.015 + Float(i) * 0.005, 0), normal: V3(1, 0, 0))
        }
        let stroke = PaintStroke(brush: BrushStroke(samples: samples, radius: 0.025, strength: 1, hardness: 0.7),
                                 values: PaintValues(color: V3(1, 0, 0)), paintThrough: true, depth: 0.08)
        try canvas.paint([stroke], layer: "p")

        // Both faces of the plate are painted.
        XCTAssertGreaterThan(sampleColor(canvas, at: V3(0.004, 0.035, 0)).x, 0.99)
        XCTAssertGreaterThan(sampleColor(canvas, at: V3(-0.004, 0.035, 0)).x, 0.99)

        // Every texel on the block top (y near 0, facing +Y) remains unpainted.
        var blockTopPainted = 0
        let atlas = canvas.atlas
        for i in 0..<(atlas.tileCount << 12) where atlas.triangle[i] >= 0 {
            let tx = atlas.texel(i)
            if abs(tx.position.y) < 1e-4, tx.normal.y > 0.9, abs(tx.position.x) > 0.0045 {
                if canvas.evaluate(i)[0] > 1e-4 { blockTopPainted += 1 }
            }
        }
        XCTAssertEqual(blockTopPainted, 0, "block top must stay unpainted")

        // Tilted 45-degree 6 mm plate resting on a block (separate shells).
        let roll: Float = -0.6
        let tiltedPlate = try Mesh.cube().transformed(translation: V3(0.03, 0.04, 0), scale: V3(0.006, 0.1, 0.12), roll: roll)
        let tiltedBlock = try Mesh.cube().transformed(translation: V3(0, -0.05, 0), scale: V3(0.24, 0.10, 0.24))
        let tSurface = try unwrappedSurface(try Mesh.merged([tiltedBlock, tiltedPlate]), resolution: 512)
        let tCanvas = try makeCanvas(tSurface, size: 512)
        let tn = normalized(V3(cosf(roll), sinf(roll), 0))
        // Pick the upward-facing normal so -tn shoots down-left toward the block top.
        let upN = tn.y > 0 ? tn : -tn
        let center = V3(0.03, 0.04, 0) + upN * 0.003
        try tCanvas.paint([dab(center, normal: upN, radius: 0.025, depth: 0.12)], layer: "p")
        XCTAssertEqual(sampleColor(tCanvas, at: center).x, 1, accuracy: 1e-4)
        XCTAssertEqual(sampleColor(tCanvas, at: V3(0.03, 0.04, 0) - upN * 0.003).x, 1, accuracy: 1e-4)
        var tiltedBlockPainted = 0
        let tAtlas = tCanvas.atlas
        for i in 0..<(tAtlas.tileCount << 12) where tAtlas.triangle[i] >= 0 {
            let tx = tAtlas.texel(i)
            if abs(tx.position.y) < 1e-4, tx.normal.y > 0.9 {
                if tCanvas.evaluate(i)[0] > 1e-4 { tiltedBlockPainted += 1 }
            }
        }
        XCTAssertEqual(tiltedBlockPainted, 0, "block top behind tilted plate must stay unpainted")
    }

    func testOpenSheetsAndSameFacingLayer() throws {
        func quad(z: Float, flip: Bool, u0: Float, width uSpan: Float = 0.28) -> [Vertex] {
            let n = V3(0, 0, flip ? -1 : 1)
            return [V3(-0.2, -0.2, z), V3(0.2, -0.2, z), V3(0.2, 0.2, z), V3(-0.2, 0.2, z)].map { p in
                Vertex(position: p, normal: n, uv: V2(u0 + uSpan * (p.x + 0.2) / 0.4 + 0.02, 0.05 + 0.9 * (0.2 - p.y) / 0.4))
            }
        }
        // Front (+Z) at 0.002, back (-Z) at -0.002, third (+Z) at -0.02.
        let v = quad(z: 0.002, flip: false, u0: 0) + quad(z: -0.002, flip: true, u0: 0.33) + quad(z: -0.02, flip: false, u0: 0.66)
        let idx: [UInt32] = [0, 1, 2, 0, 2, 3, 4, 6, 5, 4, 7, 6, 8, 9, 10, 8, 10, 11]
        let canvas = try makeCanvas(try PaintSurface(parts: [(0, Mesh(vertices: v, indices: idx))]))
        try canvas.paint([dab(V3(0, 0, 0.002), normal: V3(0, 0, 1), radius: 0.05, depth: 0.1)], layer: "p")
        XCTAssertEqual(sampleColor(canvas, at: V3(0, 0, 0.002)).x, 1, accuracy: 1e-4)
        XCTAssertEqual(sampleColor(canvas, at: V3(0, 0, -0.002)).x, 1, accuracy: 1e-4)
        XCTAssertEqual(sampleColor(canvas, at: V3(0, 0, -0.02)).x, 0, accuracy: 1e-4)

        // Two same-facing (+Z) open sheets: second is not an exit and is occluded.
        let v2 = quad(z: 0.002, flip: false, u0: 0, width: 0.42) + quad(z: -0.01, flip: false, u0: 0.5, width: 0.42)
        let idx2: [UInt32] = [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7]
        let c2 = try makeCanvas(try PaintSurface(parts: [(0, Mesh(vertices: v2, indices: idx2))]))
        try c2.paint([dab(V3(0, 0, 0.002), normal: V3(0, 0, 1), radius: 0.05, depth: 0.1)], layer: "p")
        XCTAssertEqual(sampleColor(c2, at: V3(0, 0, 0.002)).x, 1, accuracy: 1e-4)
        XCTAssertEqual(sampleColor(c2, at: V3(0, 0, -0.01)).x, 0, accuracy: 1e-4)
    }

    func testDeterministicAndThreadIndependentAcrossScales() throws {
        for s: Float in [0.001, 1, 1000] {
            let wall1 = try Mesh.cube().transformed(scale: V3(0.008, 0.2, 0.2) * s)
            let wall2 = try Mesh.cube().transformed(translation: V3(-0.025, 0, 0) * s, scale: V3(0.008, 0.2, 0.2) * s)
            let surface = try unwrappedSurface(try Mesh.merged([wall1, wall2]))
            let stroke = PaintStroke(
                brush: BrushStroke(samples: [BrushSample(V3(0.004, -0.02, 0) * s, normal: V3(1, 0, 0)),
                                             BrushSample(V3(0.004, 0.02, 0) * s, normal: V3(1, 0, 0))],
                                   radius: 0.025 * s, strength: 0.8),
                values: PaintValues(color: V3(0.2, 0.7, 0.9)), paintThrough: true, depth: 0.06 * s
            )
            let c1 = try makeCanvas(surface, threads: 1)
            try c1.paint([stroke], layer: "p")
            let cN = try makeCanvas(surface, threads: 8)
            try cN.paint([stroke], layer: "p")
            XCTAssertEqual(c1.maps(), cN.maps(), "thread determinism at scale \(s)")
            XCTAssertGreaterThan(sampleColor(c1, at: V3(-0.004, 0, 0) * s).z, 0.5, "wall 1 back painted at scale \(s)")
            XCTAssertEqual(sampleColor(c1, at: V3(-0.021, 0, 0) * s).z, 0, accuracy: 1e-5, "wall 2 front clean at scale \(s)")
        }
    }
}
