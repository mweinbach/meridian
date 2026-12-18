import XCTest
@testable import Meridian

final class SurfacePaintTests: XCTestCase {
    private func cube(_ size: Int = 256, flipped: Bool = false) throws -> PaintSurface {
        var mesh = try Mesh.cube().uvUnwrapped(MeshUnwrapOptions(method: .angle, resolution: size, margin: 6)).mesh
        if flipped {
            var indices = mesh.indices
            for t in stride(from: 0, to: indices.count, by: 3) { indices.swapAt(t + 1, t + 2) }
            mesh = Mesh(vertices: mesh.vertices.map { Vertex(position: $0.position, normal: -$0.normal, uv: $0.uv) }, indices: indices)
        }
        return try PaintSurface(parts: [(0, mesh)])
    }

    private func canvas(_ document: SurfacePaint, _ surface: PaintSurface, textures: [String: Texture2D] = [:],
                        files: [String: Data] = [:], threads: Int? = nil) throws -> SurfacePaintCanvas {
        try SurfacePaintCanvas(document: document, surface: surface, textures: { textures[$0] }, files: { files[$0] }, threads: threads)
    }

    private func dab(_ p: V3, normal: V3, radius: Float, values: PaintValues = PaintValues(color: V3(1, 0, 0)), flow: Float = 1,
                     opacity: Float? = nil, tool: PaintTool? = nil, falloff: BrushFalloff = .constant) -> PaintStroke {
        PaintStroke(brush: BrushStroke(samples: [BrushSample(p, normal: normal)], radius: radius, strength: flow, falloff: falloff),
                    tool: tool, values: tool == nil || tool == .paint ? values : nil, opacity: opacity)
    }

    /// The covered texel at the point of the surface nearest `p`.
    private func texel(_ canvas: SurfacePaintCanvas, _ p: V3) -> Int {
        let hit = canvas.tree.closest(to: p)!, c = canvas.atlas.surface.triangles[hit.triangle], s = canvas.atlas.surface
        let uv = s.uvs[Int(c.x)] * hit.weights.x + s.uvs[Int(c.y)] * hit.weights.y + s.uvs[Int(c.z)] * hit.weights.z
        return Int(canvas.atlas.source[canvas.atlas.texelIndex(uv)])
    }

    /// The composited linear values at the point of the surface nearest `p`.
    private func shown(_ canvas: SurfacePaintCanvas, _ p: V3) -> PaintLanes { canvas.evaluate(texel(canvas, p)) }

    func testDabCrossesASeamByDistanceOnTheSurface() throws {
        let surface = try cube()
        var document = SurfacePaint(name: "cube", source: "cube", width: 256, height: 256, layers: [PaintLayer(name: "paint", kind: .paint)])
        let canvas = try canvas(document, surface)
        // A dab on the edge between the +X and +Y faces reaches both alike.
        try canvas.paint([dab(V3(0.5, 0.5, 0), normal: normalized(V3(1, 1, 0)), radius: 0.2)], layer: "paint")
        for d: Float in [0.02, 0.08, 0.15] {
            let side = shown(canvas, V3(0.5, 0.5 - d, 0)), top = shown(canvas, V3(0.5 - d, 0.5, 0))
            XCTAssertEqual(side[0], 1, accuracy: 1e-4, "painted on the side at \(d)")
            XCTAssertEqual(top[0], 1, accuracy: 1e-4, "painted on the top at \(d)")
        }
        XCTAssertEqual(shown(canvas, V3(0.5, 0.2, 0))[0], SurfacePaintCanvas.defaultBase.color!.x, accuracy: 1e-5)
        XCTAssertEqual(shown(canvas, V3(0.2, 0.5, 0))[0], SurfacePaintCanvas.defaultBase.color!.x, accuracy: 1e-5)
        // Texels on both sides of the seam hold the same values right up to the edge.
        let atlas = canvas.atlas
        var compared = 0
        for i in 0..<(atlas.tileCount << 12) where atlas.triangle[i] >= 0 {
            let p = atlas.texel(i).position
            guard abs(p.x - 0.5) < 1e-4 || abs(p.y - 0.5) < 1e-4, abs(p.z) < 0.25, p.x > 0.25, p.y > 0.25 else { continue }
            let distance = length(p - V3(0.5, 0.5, 0))
            guard abs(distance - 0.2) > 0.01 else { continue }
            XCTAssertEqual(canvas.evaluate(i)[0], distance < 0.2 ? 1 : SurfacePaintCanvas.defaultBase.color!.x, accuracy: 1e-4)
            compared += 1
        }
        XCTAssertGreaterThan(compared, 20)
        document = canvas.document
        XCTAssertEqual(document.layers[0].strokes?.count, 1)
    }

    func testThinWallsAndFarSidesStayClean() throws {
        // A plate 2 mm thick: front faces +Z, back faces -Z, in two halves of the texture.
        func quad(z: Float, flip: Bool, u0: Float) -> [Vertex] {
            let n = V3(0, 0, flip ? -1 : 1)
            return [V3(-0.5, -0.5, z), V3(0.5, -0.5, z), V3(0.5, 0.5, z), V3(-0.5, 0.5, z)].enumerated().map { k, p in
                Vertex(position: p, normal: n, uv: V2(u0 + 0.45 * (p.x + 0.5) + 0.02, 0.05 + 0.9 * (0.5 - p.y)))
            }
        }
        let vertices = quad(z: 0.001, flip: false, u0: 0) + quad(z: -0.001, flip: true, u0: 0.5)
        let mesh = Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3, 4, 6, 5, 4, 7, 6])
        let surface = try PaintSurface(parts: [(0, mesh)])
        let canvas = try canvas(SurfacePaint(name: "plate", source: "plate", width: 256, height: 256,
                                             layers: [PaintLayer(name: "paint", kind: .paint)]), surface)
        try canvas.paint([dab(V3(0, 0, 0.001), normal: V3(0, 0, 1), radius: 0.3)], layer: "paint")
        XCTAssertEqual(shown(canvas, V3(0, 0, 0.0011))[0], 1, accuracy: 1e-4)
        XCTAssertEqual(shown(canvas, V3(0, 0, -0.0011))[0], SurfacePaintCanvas.defaultBase.color!.x, accuracy: 1e-5)
        XCTAssertEqual(shown(canvas, V3(0.2, 0.1, -0.0011))[0], SurfacePaintCanvas.defaultBase.color!.x, accuracy: 1e-5)
    }

    func testFlowAddsUpToTheStrokeOpacityAndNoFurther() throws {
        let surface = try cube()
        let canvas = try canvas(SurfacePaint(name: "c", source: "c", width: 256, height: 256, base: PaintValues(color: .zero),
                                             layers: [PaintLayer(name: "paint", kind: .paint)]), surface)
        // Twenty passes over one spot at flow 0.3 within one stroke stop at the opacity.
        var samples: [BrushSample] = []
        for k in 0...20 { samples.append(BrushSample(V3(k.isMultiple(of: 2) ? -0.05 : 0.05, 0, 0.5), normal: V3(0, 0, 1))) }
        var stroke = PaintStroke(brush: BrushStroke(samples: samples, radius: 0.1, strength: 0.3, falloff: .constant, spacing: 0.5),
                                 values: PaintValues(color: V3(1, 1, 1)), opacity: 0.6)
        try canvas.paint([stroke], layer: "paint")
        XCTAssertEqual(shown(canvas, V3(0, 0, 0.5))[0], 0.6, accuracy: 1e-3)
        // A second stroke starts again from what is there: 0.6 + 0.4 * 0.6.
        try canvas.paint([stroke], layer: "paint")
        XCTAssertEqual(shown(canvas, V3(0, 0, 0.5))[0], 0.84, accuracy: 1e-3)
        // One dab at flow 0.3 lays 0.3 of the opacity.
        stroke.brush.samples = [samples[0]]
        try canvas.paint([stroke], layer: "paint")
        XCTAssertEqual(shown(canvas, V3(-0.05, 0, 0.5))[0], 0.84 + 0.16 * 0.18, accuracy: 1e-3)
    }

    func testLiveStrokeReplayAndThreadsGiveTheSameBytes() throws {
        let surface = try cube()
        let samples = (0...30).map { k -> BrushSample in
            let a = Float(k) / 30 * 3
            return BrushSample(V3(0.5, 0.3 * sinf(a), 0.3 * cosf(a)), normal: V3(1, 0, 0), pressure: 0.5 + 0.5 * Float(k % 3) / 2)
        }
        let stroke = PaintStroke(brush: BrushStroke(samples: samples, radius: 0.06, strength: 0.7, pressureRadius: 0.5,
                                                    symmetry: BrushSymmetry(mirror: ["x"])),
                                 values: PaintValues(color: V3(0.1, 0.6, 0.2), roughness: 0.2, height: 0.5))
        let empty = SurfacePaint(name: "c", source: "c", width: 300, height: 260, layers: [PaintLayer(name: "paint", kind: .paint)])
        let live = try canvas(empty, surface)
        let session = try live.beginStroke(PaintStroke(brush: stroke.brush.emptied, values: stroke.values), layer: "paint")
        var uploaded = Set<Int>()
        for sample in samples { uploaded.formUnion(session.add(sample)) }
        session.finish()
        XCTAssertFalse(uploaded.isEmpty)
        XCTAssertLessThan(uploaded.count, live.tileCount)
        let batch = try canvas(empty, surface, threads: 1)
        try batch.paint([stroke], layer: "paint")
        XCTAssertEqual(live.document, batch.document)
        let replayed = try canvas(live.document, surface, threads: 7)
        let maps = live.maps()
        XCTAssertEqual(maps, batch.maps())
        XCTAssertEqual(maps, replayed.maps())
        XCTAssertEqual(Set(maps.keys), ["color", "normal", "orm", "height"])
        // The mirror copy painted the -X face too.
        XCTAssertEqual(shown(live, V3(-0.5, 0, 0.3))[1], 0.6, accuracy: 0.05)
    }

    func testCurvatureFindsOuterEdgesAndCavityInnerOnes() throws {
        let radius: Float = 0.1
        let mask = PaintMask(generators: [PaintMaskGenerator(kind: .curvature, radius: radius)])
        let layers = [PaintLayer(name: "wear", kind: .fill, mask: mask, fill: PaintFill(values: PaintValues(color: V3(1, 1, 1))))]
        let outward = try canvas(SurfacePaint(name: "c", source: "c", width: 256, height: 256, base: PaintValues(color: .zero),
                                              layers: layers), try cube())
        // Middle of an edge: a right angle reads 1. Half the radius away: (1 - 1/4)^(5/2) of it. Face centres: 0.
        XCTAssertEqual(shown(outward, V3(0.5, 0.5, 0))[0], 1, accuracy: 0.03)
        let near = texel(outward, V3(0.5, 0.45, 0)), d = 0.5 - outward.atlas.texel(near).position.y
        XCTAssertEqual(outward.evaluate(near)[0], powf(1 - d * d / (radius * radius), 2.5), accuracy: 0.02)
        XCTAssertEqual(shown(outward, V3(0.5, 0, 0))[0], 0, accuracy: 1e-6)
        // Inside out, every edge is a hollow.
        let hollow = PaintMask(generators: [PaintMaskGenerator(kind: .cavity, radius: radius)])
        let inward = try canvas(SurfacePaint(name: "c", source: "c", width: 256, height: 256, base: PaintValues(color: .zero),
                                             layers: [PaintLayer(name: "dirt", kind: .fill, mask: hollow, fill: PaintFill(values: PaintValues(color: V3(1, 1, 1))))]),
                                try cube(flipped: true))
        XCTAssertEqual(shown(inward, V3(0.5, 0.5, 0))[0], 1, accuracy: 0.03)
        XCTAssertEqual(shown(inward, V3(0.5, 0, 0))[0], 0, accuracy: 1e-6)
        let none = try canvas(SurfacePaint(name: "c", source: "c", width: 256, height: 256, base: PaintValues(color: .zero),
                                           layers: [PaintLayer(name: "dirt", kind: .fill, mask: hollow, fill: PaintFill(values: PaintValues(color: V3(1, 1, 1))))]),
                              try cube())
        XCTAssertEqual(shown(none, V3(0.5, 0.5, 0))[0], 0, accuracy: 1e-6)
    }

    func testGeneratorsShapeAndCombine() throws {
        let surface = try cube()
        func value(_ generators: [PaintMaskGenerator], base: Float? = nil, at p: V3) throws -> Float {
            let c = try canvas(SurfacePaint(name: "c", source: "c", width: 256, height: 256, base: PaintValues(color: .zero),
                                            layers: [PaintLayer(name: "f", kind: .fill, mask: PaintMask(base: base, generators: generators),
                                                                fill: PaintFill(values: PaintValues(color: V3(1, 1, 1))))]), surface)
            return shown(c, p)[0]
        }
        XCTAssertEqual(try value([.init(kind: .facing)], at: V3(0, 0.5, 0)), 1, accuracy: 1e-4)
        XCTAssertEqual(try value([.init(kind: .facing)], at: V3(0.5, 0, 0)), 0, accuracy: 1e-4)
        XCTAssertEqual(try value([.init(kind: .height)], at: V3(0.5, 0.25, 0)), 0.75, accuracy: 0.01)
        XCTAssertEqual(try value([.init(kind: .height, levels: V2(0.5, 1))], at: V3(0.5, 0.25, 0)), 0.5, accuracy: 0.02)
        XCTAssertEqual(try value([.init(kind: .height, invert: true)], at: V3(0.5, 0.25, 0)), 0.25, accuracy: 0.01)
        XCTAssertEqual(try value([.init(kind: .height, gamma: 2)], at: V3(0.5, -0.25, 0)), 0.5, accuracy: 0.01)
        // Base 0, add facing up, subtract the high half.
        XCTAssertEqual(try value([.init(kind: .facing, combine: .add), .init(kind: .height, levels: V2(0.5, 1), combine: .subtract)],
                                 base: 0, at: V3(0, 0.5, 0)), 0, accuracy: 1e-3)
        XCTAssertEqual(try value([.init(kind: .part, part: 0)], at: V3(0, 0.5, 0)), 1)
        let noise = try value([.init(kind: .noise, scale: 7, seed: 3)], at: V3(0.1, 0.5, 0.2))
        XCTAssertGreaterThan(noise, 0)
        XCTAssertLessThan(noise, 1)
        // Blur softens the edge that levels made: a step across the middle of the +Z face.
        let step = PaintMaskGenerator(kind: .height, levels: V2(0.5, 0.501))
        var soft = step
        soft.blur = 0.1
        XCTAssertEqual(try value([step], at: V3(0, -0.03, 0.5)), 0, accuracy: 1e-4)
        XCTAssertEqual(try value([step], at: V3(0, 0.03, 0.5)), 1, accuracy: 1e-4)
        let below = try value([soft], at: V3(0, -0.03, 0.5)), above = try value([soft], at: V3(0, 0.03, 0.5))
        XCTAssertGreaterThan(below, 0.1)
        XCTAssertLessThan(above, 0.9)
        XCTAssertEqual(below + above, 1, accuracy: 0.05)
        XCTAssertThrowsError(try value([.init(kind: .part, part: 3)], at: .zero)) { error in
            XCTAssertTrue("\(error)".contains("layer f mask generator 0"))
        }
    }

    func testOcclusionDarkensAnInnerCorner() throws {
        // A floor and a wall meeting at a right angle, each its own half of the texture.
        let floor = [V3(-1, 0, 0), V3(1, 0, 0), V3(1, 0, 1), V3(-1, 0, 1)], wall = [V3(-1, 0, 0), V3(-1, 1, 0), V3(1, 1, 0), V3(1, 0, 0)]
        var vertices: [Vertex] = []
        for (k, p) in floor.enumerated() { vertices.append(Vertex(position: p, normal: V3(0, 1, 0), uv: V2(0.02 + 0.96 * Float(k == 1 || k == 2 ? 1 : 0), 0.52 + 0.46 * p.z))) }
        for (k, p) in wall.enumerated() { vertices.append(Vertex(position: p, normal: V3(0, 0, 1), uv: V2(0.02 + 0.96 * Float(k >= 2 ? 1 : 0), 0.48 - 0.46 * p.y))) }
        let mesh = Mesh(vertices: vertices, indices: [0, 3, 2, 0, 2, 1, 4, 5, 6, 4, 6, 7])
        let surface = try PaintSurface(parts: [(0, mesh)])
        let c = try canvas(SurfacePaint(name: "c", source: "c", width: 256, height: 256, base: PaintValues(color: .zero),
                                        layers: [PaintLayer(name: "ao", kind: .fill, mask: PaintMask(generators: [.init(kind: .occlusion, radius: 0.5, rays: 64)]),
                                                            fill: PaintFill(values: PaintValues(color: V3(1, 1, 1))))]), surface)
        let corner = shown(c, V3(0, 0.02, 0.02))[0], open = shown(c, V3(0, 0, 0.9))[0]
        XCTAssertGreaterThan(corner, 0.3)
        XCTAssertLessThan(open, 0.05)
        XCTAssertLessThan(corner, 0.7)
    }

    func testHeightBecomesNormalDetailOverTheMeshNormalMap() throws {
        let surface = try cube()
        let bump = dab(V3(0, 0, 0.5), normal: V3(0, 0, 1), radius: 0.2, values: PaintValues(height: 1), falloff: .smooth)
        let document = SurfacePaint(name: "c", source: "c", width: 256, height: 256, heightScale: 0.02, layers: [PaintLayer(name: "p", kind: .paint)])
        let c = try canvas(document, surface)
        try c.paint([bump], layer: "p")
        func normal(at p: V3) -> V3 {
            let hit = c.tree.closest(to: p)!, t = c.atlas.surface.triangles[hit.triangle], s = c.atlas.surface
            let uv = s.uvs[Int(t.x)] * hit.weights.x + s.uvs[Int(t.y)] * hit.weights.y + s.uvs[Int(t.z)] * hit.weights.z
            let n = c.composite.normal[c.atlas.texelIndex(uv)]
            let v = V3(Float(n.x), Float(n.y), Float(n.z)) / 255 * 2 - 1
            // Into object space through the chart's own directions.
            let u = normalized(c.atlas.alongU[hit.triangle]), w = normalized(c.atlas.alongV[hit.triangle])
            return normalized(u * v.x + w * v.y + V3(0, 0, 1) * v.z)
        }
        // On the slopes of the bump the normal leans away from its middle; on top and off it, straight out.
        XCTAssertGreaterThan(normal(at: V3(0.1, 0, 0.5)).x, 0.05)
        XCTAssertLessThan(normal(at: V3(-0.1, 0, 0.5)).x, -0.05)
        XCTAssertGreaterThan(normal(at: V3(0, 0.1, 0.5)).y, 0.05)
        XCTAssertEqual(normal(at: V3(0, 0, 0.5)).z, 1, accuracy: 0.01)
        XCTAssertEqual(normal(at: V3(0.4, 0.4, 0.5)).z, 1, accuracy: 0.01)
        // The slope matches the height: the falloff's steepest drop, 1.5 / radius, times heightScale.
        XCTAssertEqual(atanf(normal(at: V3(0.1, 0, 0.5)).x / normal(at: V3(0.1, 0, 0.5)).z), atanf(1.5 * 0.02 / 0.2), accuracy: 0.03)
        // A mesh normal map tilted toward +X carries the detail with it.
        let tilt = try Texture2D(width: 1, height: 1, pixels: [V4(V3(0.3, 0, 1) / length(V3(0.3, 0, 1)) * 0.5 + 0.5, 1)])
        var tilted = document
        tilted.normalMap = "tilt"
        let d = try canvas(tilted, surface, textures: ["tilt": tilt])
        try d.paint([bump], layer: "p")
        let flat = d.composite.normal[d.atlas.texelIndex(V2(0.5, 0.5))]
        XCTAssertGreaterThan(flat.x, 128 + 30)
        XCTAssertEqual(d.maps()["color"], c.maps()["color"])
    }

    func testEveryTexelOffTheChartsCopiesTheNearestChart() throws {
        let surface = try cube()
        let c = try canvas(SurfacePaint(name: "c", source: "c", width: 256, height: 256, layers: [PaintLayer(name: "p", kind: .paint)]), surface)
        try c.paint([dab(V3(0, 0, 0.5), normal: V3(0, 0, 1), radius: 0.7)], layer: "p")
        let atlas = c.atlas
        // Live, the texels near a chart follow it at once.
        var near = 0
        for i in 0..<(atlas.tileCount << 12) where atlas.triangle[i] < 0 && !atlas.isFar(i) && atlas.source[i] >= 0 {
            XCTAssertEqual(c.composite.color[i], c.composite.color[Int(atlas.source[i])])
            near += 1
        }
        XCTAssertGreaterThan(near, 1000)
        // Written maps fill the rest too.
        _ = c.maps()
        var uncovered = 0
        for y in 0..<256 {
            for x in 0..<256 {
                let i = atlas.index(x, y)
                guard atlas.triangle[i] < 0 else { continue }
                uncovered += 1
                let s = Int(atlas.source[i])
                XCTAssertGreaterThanOrEqual(atlas.triangle[s], 0)
                XCTAssertEqual(c.composite.color[i], c.composite.color[s])
                XCTAssertEqual(c.composite.normal[i], c.composite.normal[s])
            }
        }
        XCTAssertGreaterThan(uncovered, 1000)
        XCTAssertGreaterThan(atlas.coveredTexels, 256 * 256 / 3)
    }

    func testFillsBlendModesGroupsAndMasks() throws {
        let surface = try cube()
        func top(_ layers: [PaintLayer], textures: [String: Texture2D] = [:]) throws -> PaintLanes {
            shown(try canvas(SurfacePaint(name: "c", source: "c", width: 256, height: 256, base: PaintValues(color: V3(0.5, 0.5, 0.5)),
                                          layers: layers), surface, textures: textures), V3(0, 0.5, 0))
        }
        let red = PaintFill(values: PaintValues(color: V3(1, 0, 0), roughness: 0.3))
        XCTAssertEqual(try top([PaintLayer(name: "a", kind: .fill, fill: red)])[0], 1, accuracy: 1e-5)
        XCTAssertEqual(try top([PaintLayer(name: "a", kind: .fill, fill: red)])[3], 0.3, accuracy: 1e-5)
        XCTAssertEqual(try top([PaintLayer(name: "a", kind: .fill, blend: .multiply, fill: red)])[0], 0.5, accuracy: 1e-5)
        XCTAssertEqual(try top([PaintLayer(name: "a", kind: .fill, blend: .screen, fill: PaintFill(values: PaintValues(color: V3(0.5, 0.5, 0.5))))])[0], 0.75, accuracy: 1e-5)
        XCTAssertEqual(try top([PaintLayer(name: "a", kind: .fill, opacity: 0.25, blend: .add, fill: red)])[0], 0.75, accuracy: 1e-5)
        XCTAssertEqual(try top([PaintLayer(name: "a", kind: .fill, channelBlend: ["color": .subtract], fill: red)])[0], 0, accuracy: 1e-5)
        XCTAssertEqual(try top([PaintLayer(name: "a", kind: .fill, channels: [.roughness], fill: red)])[0], 0.5, accuracy: 1e-5)
        XCTAssertEqual(PaintBlend.allCases.count, 8)
        let base = PaintLanes(repeating: 0.25), over = PaintLanes(repeating: 0.6)
        XCTAssertEqual(SurfacePaintCanvas.blend(.overlay, base, over)[0], 2 * 0.25 * 0.6, accuracy: 1e-6)
        XCTAssertEqual(SurfacePaintCanvas.blend(.max, base, over)[0], 0.6)
        XCTAssertEqual(SurfacePaintCanvas.blend(.min, base, over)[0], 0.25)
        // A group lays its layers straight on the stack, then fades the result by its own opacity and mask.
        let group = PaintLayer(name: "g", kind: .group, opacity: 0.5, layers: [PaintLayer(name: "a", kind: .fill, fill: red)])
        XCTAssertEqual(try top([group])[0], 0.75, accuracy: 1e-5)
        XCTAssertEqual(try top([group])[1], 0.25, accuracy: 1e-5)
        var hidden = group
        hidden.visible = false
        XCTAssertEqual(try top([hidden])[0], 0.5, accuracy: 1e-5)
        // A material set read by the UVs, and a texture graph by box projection.
        let set = ["oak/color": try Texture2D(width: 1, height: 1, pixels: [V4(0.2, 0.1, 0.05, 1)]),
                   "oak/orm": try Texture2D(width: 1, height: 1, pixels: [V4(1, 0.8, 0, 1)])]
        let oak = try top([PaintLayer(name: "a", kind: .fill, fill: PaintFill(material: "oak"))], textures: set)
        XCTAssertEqual(oak[0], 0.2, accuracy: 1e-5)
        XCTAssertEqual(oak[3], 0.8, accuracy: 1e-5)
        let graph = PaintFill.Graph(nodes: [:], outputs: ["color": "#ff0000", "roughness": 0.25], size: 64)
        let drawn = try top([PaintLayer(name: "a", kind: .fill, fill: PaintFill(graph: graph, projection: .box, scale: 3))])
        XCTAssertEqual(drawn[0], 1, accuracy: 0.01)
        XCTAssertEqual(drawn[3], 0.25, accuracy: 0.01)
        XCTAssertThrowsError(try top([PaintLayer(name: "a", kind: .fill, fill: PaintFill(material: "none"))])) { error in
            XCTAssertTrue("\(error)".contains("layer a"))
        }
    }

    func testToolsEraseBlurSmudgeCloneAndMasks() throws {
        let surface = try cube()
        let document = SurfacePaint(name: "c", source: "c", width: 256, height: 256, base: PaintValues(color: .zero),
                                    layers: [PaintLayer(name: "p", kind: .paint)])
        let c = try canvas(document, surface)
        try c.paint([dab(V3(0, 0, 0.5), normal: V3(0, 0, 1), radius: 0.2, values: PaintValues(color: V3(1, 1, 1)))], layer: "p")
        XCTAssertEqual(shown(c, V3(0.1, 0, 0.5))[0], 1, accuracy: 1e-5)
        // Erase half of it away.
        try c.paint([dab(V3(0.1, 0, 0.5), normal: V3(0, 0, 1), radius: 0.05, flow: 0.5, tool: .erase)], layer: "p")
        XCTAssertEqual(shown(c, V3(0.1, 0, 0.5))[0], 0.5, accuracy: 1e-4)
        // Blur softens the rim of the disc.
        let rim = V3(0, 0.2 - 0.004, 0.5)
        let before = shown(c, rim)[0]
        try c.paint([dab(V3(0, 0.2, 0.5), normal: V3(0, 0, 1), radius: 0.05, tool: .blur)], layer: "p")
        XCTAssertLessThan(shown(c, rim)[0], before - 0.05)
        // Smudge drags the white out along the travel.
        let out = V3(-0.3, 0, 0.5)
        XCTAssertEqual(shown(c, out)[0], 0, accuracy: 1e-5)
        let path = (0...20).map { BrushSample(V3(-0.15 - 0.01 * Float($0), 0, 0.5), normal: V3(0, 0, 1)) }
        try c.paint([PaintStroke(brush: BrushStroke(samples: path, radius: 0.06, strength: 1, spacing: 0.1), tool: .smudge)], layer: "p")
        XCTAssertGreaterThan(shown(c, V3(-0.26, 0, 0.5))[0], 0.05)
        // Clone copies the disc onto another face.
        try c.paint([PaintStroke(brush: BrushStroke(samples: [BrushSample(V3(0.5, 0, 0), normal: V3(1, 0, 0))], radius: 0.1, strength: 1, falloff: .constant),
                                 tool: .clone, clone: V3(-0.5, 0, 0.5))], layer: "p")
        XCTAssertEqual(shown(c, V3(0.5, 0.02, 0.02))[0], 1, accuracy: 0.02)
        // A painted mask hides the layer, and erasing the mask stroke shows it again.
        try c.paint([PaintStroke(brush: BrushStroke(samples: [BrushSample(V3(0, 0, 0.5), normal: V3(0, 0, 1))], radius: 0.05, strength: 1, falloff: .constant),
                                 mask: 0)], layer: "p", mask: true)
        XCTAssertEqual(shown(c, V3(0, 0, 0.5))[0], 0, accuracy: 1e-5)
        try c.paint([PaintStroke(brush: BrushStroke(samples: [BrushSample(V3(0, 0, 0.5), normal: V3(0, 0, 1))], radius: 0.05, strength: 1, falloff: .constant),
                                 tool: .erase)], layer: "p", mask: true)
        XCTAssertEqual(shown(c, V3(0, 0, 0.5))[0], 1, accuracy: 1e-5)
        XCTAssertEqual(c.document.layers[0].mask?.strokes?.count, 2)
        // Everything replays to the same bytes.
        XCTAssertEqual(try canvas(c.document, surface).maps(), c.maps())
    }

    func testStampShapesEachDab() throws {
        let surface = try cube()
        // Left half white, right half black.
        let stamp = try Texture2D(width: 4, height: 1, pixels: [V4(1, 1, 1, 1), V4(1, 1, 1, 1), V4(0, 0, 0, 1), V4(0, 0, 0, 1)])
        let c = try canvas(SurfacePaint(name: "c", source: "c", width: 256, height: 256, base: PaintValues(color: .zero),
                                        layers: [PaintLayer(name: "p", kind: .paint)]), surface, textures: ["half": stamp])
        var stroke = dab(V3(0, 0, 0.5), normal: V3(0, 0, 1), radius: 0.3, values: PaintValues(color: V3(1, 1, 1)))
        stroke.stamp = PaintStamp(texture: "half", rotation: .fixed)
        try c.paint([stroke], layer: "p")
        // A fixed stamp stands upright: seen from the front of the +Z face its left half is on the -X side.
        XCTAssertEqual(shown(c, V3(-0.15, 0.1, 0.5))[0], 1, accuracy: 1e-4)
        XCTAssertEqual(shown(c, V3(0.15, -0.1, 0.5))[0], 0, accuracy: 1e-4)
        // Turned a quarter turn, the white half moves to the top.
        var turned = stroke
        turned.stamp = PaintStamp(texture: "half", rotation: .fixed, angle: .pi / 2)
        let d = try canvas(SurfacePaint(name: "c", source: "c", width: 256, height: 256, base: PaintValues(color: .zero),
                                        layers: [PaintLayer(name: "p", kind: .paint)]), surface, textures: ["half": stamp])
        try d.paint([turned], layer: "p")
        let top = shown(d, V3(0.1, 0.15, 0.5))[0], bottom = shown(d, V3(-0.1, -0.15, 0.5))[0]
        XCTAssertEqual(max(top, bottom), 1, accuracy: 1e-4)
        XCTAssertEqual(min(top, bottom), 0, accuracy: 1e-4)
        XCTAssertThrowsError(try c.paint([{ var s = stroke; s.stamp = PaintStamp(texture: "missing"); return s }()], layer: "p"))
    }

    func testFlattenAndCacheKeepTheMapsAndANewMeshReplaysStrokes() throws {
        let surface = try cube()
        let strokes = (0..<40).map { k -> PaintStroke in
            let a = Float(k) * 0.3
            return dab(V3(0.3 * cosf(a), 0.3 * sinf(a), 0.5), normal: V3(0, 0, 1), radius: 0.05,
                       values: PaintValues(color: V3(Float(k % 5) / 5, 0.5, 0.2)), flow: 0.6, falloff: .smooth)
        }
        let document = SurfacePaint(name: "c", source: "c", width: 256, height: 256, layers: [PaintLayer(name: "p", kind: .paint, strokes: strokes)])
        let c = try canvas(document, surface)
        let maps = c.maps()
        // The replay cache rebuilds the same maps without laying a stroke.
        let cache = c.replayCache()
        let cached = try canvas(document, surface, files: [SurfacePaintCanvas.cacheFile: cache])
        XCTAssertEqual(cached.maps(), maps)
        // A cache made for other strokes is ignored.
        var other = document
        other.layers[0].strokes?.removeLast()
        XCTAssertNotEqual(try canvas(other, surface, files: [SurfacePaintCanvas.cacheFile: cache]).maps(), maps)
        // Flattened, the layer keeps no strokes and the maps stay.
        let files = try c.flatten(["p"])
        XCTAssertEqual(Array(files.keys), ["layers/p.tiles"])
        XCTAssertNil(c.document.layers[0].strokes)
        XCTAssertEqual(c.document.layers[0].pixels, "layers/p.tiles")
        XCTAssertEqual(c.maps(), maps)
        let reopened = try canvas(c.document, surface, files: files)
        XCTAssertEqual(reopened.maps(), maps)
        XCTAssertThrowsError(try canvas(c.document, surface)) { XCTAssertTrue("\($0)".contains("missing")) }
        // The same strokes on a finer layout of the same cube land in the same places.
        let finer = try PaintSurface(parts: [(0, try Mesh.cube().uvUnwrapped(MeshUnwrapOptions(method: .angle, resolution: 512, margin: 20)).mesh)])
        let moved = try canvas(document, finer)
        for k in [0, 7, 21] {
            let a = Float(k) * 0.3, p = V3(0.3 * cosf(a), 0.3 * sinf(a), 0.5)
            XCTAssertEqual(shown(moved, p)[0], shown(c, p)[0], accuracy: 0.03)
        }
    }

    func testDocumentChecksNameTheLayer() throws {
        let surface = try cube()
        func fails(_ layers: [PaintLayer], _ text: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertThrowsError(try canvas(SurfacePaint(name: "c", source: "c", width: 256, height: 256, layers: layers), surface), file: file, line: line) {
                XCTAssertTrue("\($0)".contains(text), "\($0)", file: file, line: line)
            }
        }
        fails([PaintLayer(name: "a", kind: .paint, opacity: 2)], "layer a: opacity")
        fails([PaintLayer(name: "a", kind: .paint), PaintLayer(name: "a", kind: .paint)], "Two layers are named a")
        fails([PaintLayer(name: "a", kind: .fill)], "layer a: a fill layer needs fill")
        fails([PaintLayer(name: "g", kind: .group, blend: .multiply)], "layer g")
        fails([PaintLayer(name: "a", kind: .fill, fill: PaintFill(values: PaintValues(roughness: 3)))], "layer a: roughness")
        fails([PaintLayer(name: "a", kind: .fill, mask: PaintMask(generators: [.init(kind: .noise, part: 1)]), fill: PaintFill(values: PaintValues(roughness: 0.3)))],
              "layer a mask generator 0: a noise generator takes no part")
        XCTAssertThrowsError(try canvas(SurfacePaint(name: "c", source: "c", width: 100, height: 256), surface))
        let c = try canvas(SurfacePaint(name: "c", source: "c", width: 256, height: 256, layers: [PaintLayer(name: "f", kind: .fill, fill: PaintFill(values: PaintValues(roughness: 0.3)))]), surface)
        XCTAssertThrowsError(try c.paint([dab(.zero, normal: V3(0, 1, 0), radius: 0.1)], layer: "f")) { XCTAssertTrue("\($0)".contains("layer f is a fill layer")) }
        XCTAssertThrowsError(try c.paint([dab(.zero, normal: V3(0, 1, 0), radius: 0.1)], layer: "nothing"))
        let json = Data(##"{"name":"c","source":"c","width":256,"height":256,"layers":[{"name":"a","kind":"paint","strokes":[{"brush":{"radius":0.1,"samples":[{"position":[0,0,0.5]}]},"values":{"color":"#ff8000"}}]}]}"##.utf8)
        let decoded = try SurfacePaint.decode(json)
        XCTAssertEqual(decoded.layers[0].strokes?[0].values?.color?.x ?? 0, 1, accuracy: 1e-6)
        XCTAssertEqual(decoded.layers[0].strokes?[0].values?.color?.y ?? 0, 0.2158, accuracy: 1e-3)
        XCTAssertEqual(try SurfacePaint.decode(decoded.encoded()), decoded)
        XCTAssertThrowsError(try SurfacePaint.decode(Data(#"{"name":"c","source":"c","width":256,"height":256,"extra":1}"#.utf8)))
    }
}

final class SurfacePaintSpeedTests: XCTestCase {
    /// Costs at 4096 x 4096 on a sphere: one 200 px dab on every channel, and a 1,000 stroke replay.
    func testSpeedAt4096() throws {
        func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
        let mesh = try Mesh.sphere(segments: 48).uvUnwrapped(MeshUnwrapOptions(method: .angle, resolution: 4096, margin: 8)).mesh
        let surface = try PaintSurface(parts: [(0, mesh)])
        let empty = SurfacePaint(name: "s", source: "s", width: 4096, height: 4096, layers: [PaintLayer(name: "p", kind: .paint)])
        var start = now()
        let canvas = try SurfacePaintCanvas(document: empty, surface: surface, textures: { _ in nil })
        let open = now() - start
        let texel = canvas.atlas.medianTexelMeters
        let all = PaintValues(color: V3(0.8, 0.2, 0.1), roughness: 0.3, metallic: 1, height: 0.5, emission: V3(1, 0.5, 0), occlusion: 0.5)
        let session = try canvas.beginStroke(PaintStroke(brush: BrushStroke(samples: [], radius: 100 * texel, strength: 0.5, spacing: 0.25), values: all), layer: "p")
        var times: [Double] = [], tiles: [Int] = []
        // One dab per sample: each sample moves a quarter of the radius, the brush's spacing.
        for k in 0..<120 {
            let a = Float(k) * 25 * texel
            let p = normalized(V3(cosf(a), 0.2, sinf(a)))
            start = now()
            let changed = session.add(BrushSample(p, normal: normalized(p)))
            times.append(now() - start)
            tiles.append(changed.count)
        }
        session.finish()
        let dabs = times.dropFirst().sorted()
        let median = dabs[dabs.count / 2], late = dabs[dabs.count * 95 / 100], worst = dabs.last!
        // 1,000 strokes of 16 samples each, 20 to 80 px across, spread over the sphere.
        var strokes: [PaintStroke] = []
        var seed: UInt32 = 7
        func random() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(seed >> 8) * 0x1p-24
        }
        for _ in 0..<1000 {
            let theta = random() * 2 * .pi, phi = (random() - 0.5) * 2.6
            let radius = (10 + 30 * random()) * texel
            var samples: [BrushSample] = []
            for j in 0..<16 {
                let t = theta + Float(j) * 0.01, f = phi + Float(j) * 0.004
                let p = V3(cosf(t) * cosf(f), sinf(f), sinf(t) * cosf(f))
                samples.append(BrushSample(p, normal: normalized(p)))
            }
            strokes.append(PaintStroke(brush: BrushStroke(samples: samples, radius: radius, strength: 0.6),
                                       values: PaintValues(color: V3(random(), random(), random()), roughness: random())))
        }
        var document = empty
        document.layers[0].strokes = strokes
        start = now()
        let replayed = try SurfacePaintCanvas(document: document, surface: surface, textures: { _ in nil }, reusing: canvas)
        let replay = now() - start
        start = now()
        let maps = canvas.maps()
        let write = now() - start
        print(String(format: "SurfacePaint 4096: open %.2f s, dab median %.2f ms, 95th %.2f ms, worst %.2f ms, first %.2f ms, %d tiles per dab at most, 1000 strokes replay %.2f s, 5 maps %.2f s, %d MB resident",
                     open, median * 1000, late * 1000, worst * 1000, times[0] * 1000, tiles.dropFirst().max()!, replay, write, replayed.residentBytes / 1_000_000))
        XCTAssertEqual(maps.count, 5)
        // The dab target was set on Apple silicon outside CI; a CI runner only reports it.
        if timedHere { XCTAssertLessThan(median, 0.008) }
        XCTAssertLessThan(replay, 10)
    }
}
