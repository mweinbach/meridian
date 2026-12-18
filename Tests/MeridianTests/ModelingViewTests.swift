import XCTest
@testable import Meridian
#if canImport(MetalKit)
import MetalKit
#endif

/// Scenes and pictures for the modeling view tests: a camera on +z looking
/// at the origin down -z, and square pictures read back as sRGB bytes.
enum ViewFixtures {
    static let eye = D3(0, 0, 2.2)
    static let fov: Float = 0.7

    struct Picture {
        let side: Int
        let frame: HDRFrame
        let bytes: [UInt8]

        subscript(_ x: Int, _ y: Int) -> SIMD3<Int> {
            let at = (y * side + x) * 4
            return SIMD3(Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2]))
        }

        /// The pixel a point of the world lands on.
        func at(_ p: V3) -> SIMD3<Int> {
            let place = ViewFixtures.pixel(p, side: side)
            return self[place.x, place.y]
        }

        func luminance(_ p: V3) -> Float { ViewFixtures.luminance(at(p)) }
    }

    static func luminance(_ c: SIMD3<Int>) -> Float { 0.2126 * Float(c.x) + 0.7152 * Float(c.y) + 0.0722 * Float(c.z) }

    /// An sRGB byte as light, 0...1.
    static func light(_ byte: Int) -> Float {
        let s = Float(byte) / 255
        return s <= 0.04045 ? s / 12.92 : powf((s + 0.055) / 1.055, 2.4)
    }

    static func pixel(_ p: V3, side: Int) -> (x: Int, y: Int) {
        let half = (Float(eye.z) - p.z) * tanf(fov / 2)
        return (Int(Float(side) * (0.5 + 0.5 * p.x / half)), Int(Float(side) * (0.5 - 0.5 * p.y / half)))
    }

    static func draw(_ mesh: Mesh, _ display: ModelingDisplay? = nil, at offset: V3 = .zero,
                     scale: V3 = V3(repeating: 1), yaw: Float = 0) -> Draw {
        var draw = Draw(mesh: mesh, material: Material(color: V3(repeating: 0.6)), offset: offset + V3(D3.zero - eye),
                        scale: scale, yaw: yaw)
        draw.display = display
        return draw
    }

    static func scene(_ draws: [Draw]) -> RenderScene {
        var scene = RenderScene(camera: Camera(position: eye, fovY: fov), draws: draws, fogDensity: 0)
        scene.shadowRadius = 4
        return scene
    }

    static func software(_ draws: [Draw], side: Int = 128, exposure: Float = 0) throws -> Picture {
        let settings = try RenderSettings(width: side, height: side, exposure: exposure)
        let frame = SoftwareRenderer().render(scene(draws), settings: settings)
        return Picture(side: side, frame: frame, bytes: frame.rgba8(settings: settings))
    }

    #if canImport(MetalKit)
    @MainActor static func metal(_ renderer: AppleRenderer, _ draws: [Draw], side: Int = 128) throws -> Picture {
        let settings = try RenderSettings(width: side, height: side)
        let frame = try renderer.render(scene(draws), settings: settings)
        return Picture(side: side, frame: frame, bytes: frame.rgba8(settings: settings))
    }
    #endif

    /// A sheet of quads with the polygon sides of its triangles marked, so a wireframe leaves the diagonals out.
    static func quads(_ side: Int, height: (Float, Float) -> Float = { _, _ in 0 }) -> Mesh {
        let sheet = LiveFixtures.sheet(side, height: height)
        // LiveFixtures cuts each quad a, b, d then a, d, c: the side from d back to a, and from a to d, is the diagonal.
        let sides = (0..<sheet.indices.count / 3).map { UInt8($0 % 2 == 0 ? 3 : 6) }
        return Mesh(vertices: sheet.vertices, indices: sheet.indices, strandColumns: 0, polygonEdges: sides)
    }

    /// The height of a worked surface: a dome with soft lumps, a cut groove, a sharp crest and fine pores.
    static func relief(_ u: Float, _ v: Float) -> Float {
        let x = u - 0.5, y = v - 0.5
        let dome = 0.2 * expf(-5 * (x * x + y * y))
        let lumps = 0.03 * sinf(7 * u + 1.3) * sinf(6 * v + 0.4) + 0.015 * sinf(13 * u - 9 * v)
        let cut = y - 0.1 * sinf(6 * x), crest = x + 0.18 - 0.08 * cosf(5 * y)
        let groove = -0.03 * expf(-(cut * cut) / (0.012 * 0.012))
        let ridge = 0.03 * max(0, 1 - abs(crest) / 0.035)
        let pores = 0.00025 * sinf(260 * u) * sinf(250 * v)
        return dome + lumps + groove + ridge + pores
    }

    /// A dense displaced sheet with the normals of its surface, mapped so a picture on it reads upright.
    static func worked(_ side: Int) -> (vertices: [Vertex], indices: [UInt32]) {
        var sheet = LiveFixtures.sheet(side, height: relief)
        let step: Float = 0.25 / Float(side)
        for i in sheet.vertices.indices {
            let uv = sheet.vertices[i].uv
            let du = (relief(uv.x + step, uv.y) - relief(uv.x - step, uv.y)) / (2 * step)
            let dv = (relief(uv.x, uv.y + step) - relief(uv.x, uv.y - step)) / (2 * step)
            sheet.vertices[i].normal = normalized(V3(-du, -dv, 1))
            sheet.vertices[i].uv.y = 1 - uv.y
        }
        return sheet
    }
}

final class ModelingViewTests: XCTestCase {
    private typealias F = ViewFixtures

    private func clay(_ change: (inout ModelingView) -> Void = { _ in }) -> ModelingDisplay {
        var view = ModelingView(shading: .clay)
        change(&view)
        return ModelingDisplay(view)
    }

    // MARK: Looks

    func testAViewWithNothingToShowLeavesThePictureAsItWas() throws {
        let ball = Mesh.sphere(segments: 24), half = V3(repeating: 0.5)
        let plain = try F.software([F.draw(ball, scale: half)])
        let shown = try F.software([F.draw(ball, ModelingDisplay(), scale: half)])
        XCTAssertEqual(plain.frame.pixels, shown.frame.pixels)
        XCTAssertTrue(ModelingView().isScene)
        XCTAssertNil(ModelingLook(F.draw(ball, ModelingDisplay(), scale: half)))
        // The same picture twice is the same bytes, though tiles are shaded in parallel.
        let again = try F.software([F.draw(ball, clay { $0.cavity = 1; $0.wireframe = true }, scale: half)])
        let once = try F.software([F.draw(ball, clay { $0.cavity = 1; $0.wireframe = true }, scale: half)])
        XCTAssertEqual(again.frame.pixels, once.frame.pixels)
        XCTAssertNotEqual(again.frame.pixels, plain.frame.pixels)
    }

    func testClayAndEveryMatcapShowTheFormOfASphere() throws {
        let ball = Mesh.sphere(segments: 48), half = V3(repeating: 0.5)
        // Toward the key light, above the viewer's left shoulder, and its mirror image low on the right.
        let lit = V3(-0.42, 0.58, 0.70) * (0.5 / 1.0016), shaded = V3(0.42, -0.58, 0.70) * (0.5 / 1.0016)
        let clayBall = try F.software([F.draw(ball, clay(), scale: half)])
        XCTAssertGreaterThan(clayBall.luminance(lit) - clayBall.luminance(shaded), 40)
        // A sky corner is no part of the look.
        let plain = try F.software([F.draw(ball, scale: half)])
        XCTAssertEqual(clayBall[2, 2], plain[2, 2])

        var pictures = [ViewFixtures.Picture]()
        for look in Matcap.allCases {
            let picture = try F.software([F.draw(ball, ModelingDisplay(ModelingView(shading: .matcap, matcap: look)), scale: half)])
            var low = Float.infinity, high = -Float.infinity
            for angle in stride(from: Float(0), to: 2 * .pi, by: 0.2) {
                for reach in [Float(0.1), 0.25, 0.4] {
                    let value = picture.luminance(V3(cosf(angle) * reach, sinf(angle) * reach, 0.5 * (1 - reach * reach * 4).squareRoot()))
                    low = min(low, value)
                    high = max(high, value)
                }
            }
            XCTAssertGreaterThan(high - low, 45, "\(look) is too even to show form")
            pictures.append(picture)
        }
        for a in pictures.indices {
            for b in pictures.indices where a < b {
                let apart = zip(pictures[a].bytes, pictures[b].bytes).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
                XCTAssertGreaterThan(apart, pictures[a].bytes.count, "\(Matcap.allCases[a]) and \(Matcap.allCases[b]) look alike")
            }
        }
    }

    func testALookKeepsItsToneWhateverTheSceneLightOrExposure() throws {
        let ball = Mesh.sphere(segments: 32), draws = [F.draw(ball, clay(), scale: V3(repeating: 0.5))]
        let usual = try F.software(draws), bright = try F.software(draws, exposure: 2), dim = try F.software(draws, exposure: -3)
        var dark = F.scene(draws)
        dark.sunColor = .zero
        let settings = try RenderSettings(width: 128, height: 128)
        let unlit = SoftwareRenderer().render(dark, settings: settings).rgba8(settings: settings)
        for p in [V3(0, 0, 0.5), V3(0.2, 0.1, 0.4), V3(-0.3, -0.2, 0.3)] {
            let place = F.pixel(p, side: 128), at = (place.y * 128 + place.x) * 4
            for k in 0..<3 {
                XCTAssertEqual(Int(unlit[at + k]), usual[place.x, place.y][k])
                XCTAssertEqual(Float(bright[place.x, place.y][k]), Float(usual[place.x, place.y][k]), accuracy: 1.5)
                XCTAssertEqual(Float(dim[place.x, place.y][k]), Float(usual[place.x, place.y][k]), accuracy: 1.5)
            }
        }
    }

    func testNormalsShadingShowsTheNormalOnEitherSideOfASurface() throws {
        let normals = ModelingDisplay(ModelingView(shading: .normals))
        let ball = try F.software([F.draw(Mesh.sphere(segments: 64), normals, scale: V3(repeating: 0.5))])
        func close(_ a: SIMD3<Int>, _ b: SIMD3<Int>, file: StaticString = #filePath, line: UInt = #line) {
            for k in 0..<3 { XCTAssertEqual(Float(a[k]), Float(b[k]), accuracy: 6, file: file, line: line) }
        }
        // A normal n is the colour n / 2 + 1 / 2. The display holds a little short of full white.
        close(ball.at(V3(0, 0, 0.5)), SIMD3(128, 128, 253))
        close(ball.at(V3(0.3, 0, 0.4)), SIMD3(204, 128, 230))
        close(ball.at(V3(0, -0.3, 0.4)), SIMD3(128, 51, 230))
        // From behind, and mirrored, a sheet still shows the normal of the side that is seen.
        let sheet = F.quads(5)
        let front = try F.software([F.draw(sheet, normals)]), back = try F.software([F.draw(sheet, normals, yaw: .pi)])
        let mirrored = try F.software([F.draw(sheet, normals, scale: V3(-1, 1, 1))])
        for picture in [front, back, mirrored] { close(picture.at(V3(0.1, 0.2, 0)), SIMD3(128, 128, 253)) }
    }

    func testFlatShadingGivesEachFacetOneTone() throws {
        let ball = Mesh.sphere(segments: 8)
        func tones(flat: Bool) throws -> Int {
            let display = ModelingDisplay(ModelingView(shading: .normals, flat: flat))
            let picture = try F.software([F.draw(ball, display, scale: V3(repeating: 0.5))])
            var seen = Set<SIMD3<Int>>()
            for y in 0..<128 {
                for x in 0..<128 where (x - 64) * (x - 64) + (y - 64) * (y - 64) < 30 * 30 { seen.insert(picture[x, y]) }
            }
            return seen.count
        }
        XCTAssertLessThanOrEqual(try tones(flat: true), ball.indexCount / 3)
        XCTAssertGreaterThan(try tones(flat: false), 400)
        // The scene's own light takes the facets too.
        let lit = try F.software([F.draw(ball, ModelingDisplay(ModelingView(flat: true)), scale: V3(repeating: 0.5))])
        let smooth = try F.software([F.draw(ball, scale: V3(repeating: 0.5))])
        XCTAssertNotEqual(lit.frame.pixels, smooth.frame.pixels)
    }

    // MARK: Wireframe

    func testWireframeDrawsPolygonSidesAndLeavesOutDiagonals() throws {
        let quads = F.quads(5), plain = LiveFixtures.sheet(5)
        let wire = clay { $0.wireframe = true }
        let base = try F.software([F.draw(quads, clay())], side: 256)
        let drawn = try F.software([F.draw(quads, wire)], side: 256)
        // On a grid line, at the middle of a quad where its diagonal passes, and clear of both.
        let side = V3(-0.25, -0.125, 0), diagonal = V3(-0.125, -0.125, 0), clear = V3(-0.06, -0.19, 0)
        XCTAssertLessThan(drawn.luminance(side), base.luminance(side) - 60)
        XCTAssertEqual(drawn.at(diagonal), base.at(diagonal))
        XCTAssertEqual(drawn.at(clear), base.at(clear))
        // A mesh that does not know its polygons shows every side of every triangle.
        let unknown = try F.software([F.draw(Mesh(vertices: plain.vertices, indices: plain.indices), wire)], side: 256)
        XCTAssertLessThan(unknown.luminance(diagonal), base.luminance(diagonal) - 60)
        XCTAssertEqual(unknown.at(clear), base.at(clear))
        // A live mesh carries the sides with its triangles.
        let live = try LiveMesh(vertices: plain.vertices, indices: plain.indices, polygonEdges: quads.topology.polygonEdges)
        let lively = try F.software([F.draw(live.mesh, wire)], side: 256)
        let unlike = drawn.frame.pixels.indices.filter { lively.frame.pixels[$0] != drawn.frame.pixels[$0] }
        XCTAssertEqual(unlike.count, 0, "first at \(unlike.first.map { [$0 % 256, $0 / 256] } ?? []): "
                       + "\(unlike.first.map { [lively.frame.pixels[$0], drawn.frame.pixels[$0]] } ?? [])")
        // The shapes of the engine know their quads.
        for shape in [Mesh.cube(), Mesh.sphere(segments: 12), try ShapeRecipe(kind: "torus", segments: 12).build(),
                      try ShapeRecipe(kind: "cylinder", segments: 12).build(), try ShapeRecipe(kind: "plane", segments: 4).build()] {
            let sides = try XCTUnwrap(shape.topology.polygonEdges)
            XCTAssertEqual(sides.count, shape.indexCount / 3)
            XCTAssertTrue(sides.contains { $0 != 7 })
        }
    }

    func testWireframeLinesBehindASurfaceAreHidden() throws {
        let wire = clay { $0.wireframe = true }
        let front = F.draw(F.quads(2), clay(), scale: V3(repeating: 1.2))
        let behind = F.draw(F.quads(9), wire, at: V3(0, 0, -0.4))
        let alone = try F.software([front], side: 160), both = try F.software([front, behind], side: 160)
        XCTAssertEqual(alone.frame.pixels, both.frame.pixels)
        // Seen through nothing, the same lines are there.
        let open = try F.software([behind], side: 160), bare = try F.software([F.draw(F.quads(9), clay(), at: V3(0, 0, -0.4))], side: 160)
        XCTAssertNotEqual(open.frame.pixels, bare.frame.pixels)
    }

    // MARK: Cavity

    func testCavityDarkensACreaseAndLightensARidgeAndLeavesFlatsAlone() throws {
        let fold = V3(0.004, 0.1, 0), away = V3(0.3, 0.1, 0.075)
        let valley = LiveFixtures.sheet(65) { u, _ in 0.25 * abs(u - 0.5) }
        let crest = LiveFixtures.sheet(65) { u, _ in -0.25 * abs(u - 0.5) }
        func picture(_ sheet: (vertices: [Vertex], indices: [UInt32]), cavity: Float) throws -> ViewFixtures.Picture {
            try F.software([F.draw(Mesh(vertices: sheet.vertices, indices: sheet.indices), clay { $0.flat = true; $0.cavity = cavity })])
        }
        let plain = try picture(valley, cavity: 0), creased = try picture(valley, cavity: 1), deep = try picture(valley, cavity: 2)
        XCTAssertLessThan(creased.luminance(fold), plain.luminance(fold) - 25)
        XCTAssertLessThan(deep.luminance(fold), creased.luminance(fold) - 10)
        XCTAssertEqual(creased.at(away), plain.at(away))
        let flat = try picture(crest, cavity: 0), ridged = try picture(crest, cavity: 1)
        let top = V3(0.004, 0.1, 0), slope = V3(0.3, 0.1, -0.075)
        XCTAssertGreaterThan(ridged.luminance(top), flat.luminance(top) + 15)
        XCTAssertEqual(ridged.at(slope), flat.at(slope))
        XCTAssertThrowsError(try ModelingView(cavity: 2.5).validate()) { XCTAssertEqual("\($0)", "cavity must be 0...2, not 2.5") }
        XCTAssertThrowsError(try ModelingView(cavity: -0.1).validate())
    }

    func testCavityDoesNotOutlineASurfaceInFrontOfAnother() throws {
        // A tilted card floating before a wall: its outline is where the facing changes, but across a gap.
        let wall = F.quads(2), card = F.quads(2)
        func picture(cavity: Float) throws -> ViewFixtures.Picture {
            let view = clay { $0.flat = true; $0.cavity = cavity }
            return try F.software([F.draw(wall, view), F.draw(card, view, at: V3(0, 0, 0.5), scale: V3(repeating: 0.3), yaw: 0.5)])
        }
        XCTAssertEqual(try picture(cavity: 2).frame.pixels, try picture(cavity: 0).frame.pixels)
    }

    // MARK: Tints

    func testTintsShowMasksWeightsAndGroupsAndChangeInPart() throws {
        let sheet = LiveFixtures.sheet(33)
        var live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
        let left = V3(-0.25, 0.2, 0), right = V3(0.25, 0.2, 0), low = V3(-0.25, -0.42, 0)
        let bare = try F.software([F.draw(live.mesh, clay())])
        XCTAssertFalse(live.hasTints)
        // A mask over the left half.
        try live.tint([0..<sheet.vertices.count], with: sheet.vertices.map { VertexTint.mask($0.uv.x < 0.5 ? 1 : 0) })
        let masked = try F.software([F.draw(live.mesh, clay())])
        XCTAssertEqual(masked.at(right), bare.at(right))
        for k in 0..<3 {
            XCTAssertEqual(F.light(masked.at(left)[k]) / F.light(bare.at(left)[k]), 0.4, accuracy: 0.03)
        }
        // Clearing the first page of vertices, the lowest rows, changes those pixels and no others.
        try live.tint([0..<LiveMesh.pageSize], with: [VertexTint](repeating: .none, count: LiveMesh.pageSize))
        let cleared = try F.software([F.draw(live.mesh, clay())])
        XCTAssertEqual(cleared.at(low), bare.at(low))
        XCTAssertEqual(cleared.at(left), masked.at(left))
        // Weights run from blue through green to red.
        try live.tint([0..<sheet.vertices.count], with: sheet.vertices.map { VertexTint.weight($0.uv.x) })
        let weighted = try F.software([F.draw(live.mesh, clay())])
        let cold = weighted.at(V3(-0.45, 0, 0)), middle = weighted.at(V3(0, 0, 0)), hot = weighted.at(V3(0.45, 0, 0))
        XCTAssertGreaterThan(cold.z, cold.x + 60)
        XCTAssertGreaterThan(middle.y, max(middle.x, middle.z) + 40)
        XCTAssertGreaterThan(hot.x, hot.z + 60)
        // Face groups on either side differ in hue, and a tint shows over the scene's own shading too.
        try live.tint([0..<sheet.vertices.count], with: sheet.vertices.map { VertexTint.group($0.uv.x < 0.5 ? 0 : 1) })
        let grouped = try F.software([F.draw(live.mesh, ModelingDisplay())])
        let a = grouped.at(left), b = grouped.at(right)
        XCTAssertGreaterThan(abs(a.x - b.x) + abs(a.y - b.y) + abs(a.z - b.z), 60)
        live.clearTints()
        XCTAssertEqual(try F.software([F.draw(live.mesh, clay())]).frame.pixels, bare.frame.pixels)
    }

    // MARK: Rings and planes

    func testABrushRingLiesOnTheSurfaceItFaces() throws {
        let sheet = F.quads(9)
        let ring = BrushRing(point: .zero, normal: V3(0, 0, 1), radius: 0.3, innerRadius: 0.15)
        let plain = try F.software([F.draw(sheet, clay())], side: 256)
        let ringed = try F.software([F.draw(sheet, ModelingDisplay(ModelingView(shading: .clay), rings: [ring]))], side: 256)
        let on = ringed.at(V3(0.3, 0, 0))
        XCTAssertGreaterThan(on.x, 225)
        XCTAssertGreaterThan(on.x, on.z + 10)
        // The inner ring is fainter, inside is washed a little, and outside is untouched.
        let inner = V3(0, 0.15, 0), inside = V3(0.06, 0.05, 0), outside = V3(0.44, 0.44, 0)
        XCTAssertGreaterThan(ringed.luminance(inner), plain.luminance(inner) + 15)
        XCTAssertLessThan(ringed.luminance(inner), F.luminance(on) - 15)
        XCTAssertNotEqual(ringed.at(inside), plain.at(inside))
        XCTAssertLessThan(abs(ringed.luminance(inside) - plain.luminance(inside)), 25)
        XCTAssertEqual(ringed.at(outside), plain.at(outside))
        // A ring for the far wall of a thin part does not mark the near one.
        let far = BrushRing(point: .zero, normal: V3(0, 0, -1), radius: 0.3)
        let unmarked = try F.software([F.draw(sheet, ModelingDisplay(ModelingView(shading: .clay), rings: [far]))], side: 256)
        XCTAssertEqual(unmarked.frame.pixels, plain.frame.pixels)
        // It is part of the picture: a nearer surface hides it.
        let cover = F.draw(F.quads(2), at: V3(0.3, 0, 0.3), scale: V3(repeating: 0.4))
        let hidden = try F.software([F.draw(sheet, ModelingDisplay(ModelingView(shading: .clay), rings: [ring])), cover], side: 256)
        let covered = try F.software([F.draw(sheet, clay()), cover], side: 256)
        let place = F.pixel(V3(0.3, 0, 0.3), side: 256)
        XCTAssertEqual(hidden[place.x, place.y], covered[place.x, place.y])
        // Over the scene's own shading the ring is the same colour.
        let overScene = try F.software([F.draw(sheet, ModelingDisplay(rings: [ring]))], side: 256)
        XCTAssertGreaterThan(overScene.at(V3(0.3, 0, 0)).x, 225)
    }

    func testSymmetryPlanesAreDrawnInTheColourOfTheirAxis() throws {
        let sheet = F.quads(9)
        let plain = try F.software([F.draw(sheet, clay())], side: 256)
        func picture(_ planes: [SymmetryPlane]) throws -> ViewFixtures.Picture {
            try F.software([F.draw(sheet, ModelingDisplay(ModelingView(shading: .clay), planes: planes))], side: 256)
        }
        let up = V3(0.002, 0.2, 0), down = V3(0.002, -0.2, 0), level = V3(0.2, 0.002, 0), off = V3(0.2, 0.2, 0)
        let x = try picture([SymmetryPlane(point: .zero, normal: V3(1, 0, 0))])
        XCTAssertGreaterThan(x.at(up).x, x.at(up).y + 60)
        XCTAssertGreaterThan(x.at(down).x, x.at(down).y + 60)
        XCTAssertEqual(x.at(off), plain.at(off))
        let y = try picture([SymmetryPlane(point: .zero, normal: V3(0, 1, 0))])
        XCTAssertGreaterThan(y.at(level).y, y.at(level).x + 40)
        // A spoke is the half of a plane on one side.
        let spoke = try picture([SymmetryPlane(point: .zero, normal: V3(1, 0, 0), side: V3(0, 1, 0))])
        XCTAssertGreaterThan(spoke.at(up).x, spoke.at(up).y + 60)
        XCTAssertEqual(spoke.at(down), plain.at(down))

        var display = ModelingDisplay(ModelingView(shading: .clay))
        let mirror = BrushSymmetry(mirror: ["x"])
        display.addRing(at: V3(0.2, 0, 0), normal: V3(0, 0, 1), radius: 0.1, symmetry: mirror)
        display.addPlanes(of: mirror)
        XCTAssertEqual(display.rings.map(\.point), [V3(0.2, 0, 0), V3(-0.2, 0, 0)])
        XCTAssertEqual(display.planes, [SymmetryPlane(point: .zero, normal: V3(1, 0, 0))])
        var spokes = ModelingDisplay()
        spokes.addPlanes(of: BrushSymmetry(radial: 3, axis: "z"))
        XCTAssertEqual(spokes.planes.count, 3)
        XCTAssertTrue(spokes.planes.allSatisfy { $0.side != .zero })
        spokes = ModelingDisplay()
        spokes.addPlanes(of: BrushSymmetry(radial: 4, axis: "z"))
        XCTAssertEqual(spokes.planes.count, 2)
        spokes = ModelingDisplay()
        spokes.addPlanes(of: BrushSymmetry(mirror: ["x", "y", "z"], radial: 16, axis: "y"))
        XCTAssertEqual(spokes.planes.count, ModelingDisplay.mostPlanes)
        for _ in 0..<12 { spokes.addRing(at: .zero, normal: V3(0, 1, 0), radius: 1) }
        XCTAssertEqual(spokes.rings.count, ModelingDisplay.mostRings)
    }

    func testAViewOfADrawWithoutAPlainMaterialIsStillOpaque() throws {
        var glass = Draw(mesh: Mesh.sphere(segments: 16), material: Material(color: V3(repeating: 1), kind: .glass),
                         offset: V3(D3.zero - F.eye), scale: V3(repeating: 0.5))
        glass.display = clay()
        let ready = glass.modelingReady
        XCTAssertEqual(ready.material.kind, .standard)
        XCTAssertEqual(ready.display, glass.display)
        var kept = glass
        kept.display = ModelingDisplay(ModelingView(wireframe: true))
        XCTAssertEqual(kept.modelingReady.material.kind, .glass)
        let shown = try F.software([glass]), solid = try F.software([F.draw(Mesh.sphere(segments: 16), clay(), scale: V3(repeating: 0.5))])
        XCTAssertEqual(shown.at(V3(0, 0, 0.5)), solid.at(V3(0, 0, 0.5)))
    }

    // MARK: Metal

    #if canImport(MetalKit)
    /// The mean difference of two pictures over the middle of the picture, in sRGB steps, and the share of pixels far apart.
    private func apart(_ a: ViewFixtures.Picture, _ b: ViewFixtures.Picture) -> (mean: Float, far: Float) {
        var total = 0, count = 0, far = 0
        for y in a.side * 3 / 10..<a.side * 7 / 10 {
            for x in a.side * 3 / 10..<a.side * 7 / 10 {
                let d = a[x, y] &- b[x, y], worst = max(abs(d.x), abs(d.y), abs(d.z))
                total += abs(d.x) + abs(d.y) + abs(d.z)
                count += 1
                if worst > 40 { far += 1 }
            }
        }
        return (Float(total) / Float(3 * count), Float(far) / Float(count))
    }

    @MainActor func testBothMetalRenderersDrawEveryViewAsTheSoftwareRendererDoes() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        guard MetalModelingAssets.isSupported(device) else { throw XCTSkip("This GPU draws no modeling views") }
        let worked = F.worked(96)
        let sides = (0..<worked.indices.count / 3).map { UInt8($0 % 2 == 0 ? 3 : 6) }
        var live = try LiveMesh(vertices: worked.vertices, indices: worked.indices, polygonEdges: sides)
        try live.tint([0..<worked.vertices.count], with: worked.vertices.map { vertex in
            vertex.uv.y > 0.6 ? VertexTint.weight(vertex.uv.x) : vertex.uv.y < 0.35 && vertex.uv.x < 0.5 ? VertexTint.mask(1) : .none
        })
        let ring = BrushRing(point: V3(0.05, 0.02, F.relief(0.55, 0.52)), normal: V3(0, 0, 1), radius: 0.12, innerRadius: 0.06)
        let plane = SymmetryPlane(point: .zero, normal: V3(1, 0, 0))
        var views = [ModelingView(shading: .clay), ModelingView(shading: .normals), ModelingView(shading: .uvCheck),
                     ModelingView(shading: .clay, wireframe: true), ModelingView(shading: .clay, flat: true),
                     ModelingView(shading: .clay, cavity: 1.5), ModelingView(shading: .normals, cavity: 1, wireframe: true, flat: true)]
        views += Matcap.allCases.map { ModelingView(shading: .matcap, matcap: $0) }
        let bare = try LiveMesh(vertices: worked.vertices, indices: worked.indices, polygonEdges: sides)
        func draws(_ view: ModelingView?, marks: Bool = true) -> [Draw] {
            let display = view.map { ModelingDisplay($0, rings: marks ? [ring] : [], planes: marks ? [plane] : []) }
            return [F.draw(marks ? live.mesh : bare.mesh, display, scale: V3(1.6, 1.6, 1), yaw: 0.35)]
        }
        for backend in [AppleRenderer.Backend.classic, .automatic] {
            let renderer = try AppleRenderer(backend: backend)
            for view in views {
                let software = try F.software(draws(view), side: 192), metal = try F.metal(renderer, draws(view), side: 192)
                let gap = apart(software, metal)
                XCTAssertLessThan(gap.mean, 4, "\(backend) \(view): mean \(gap.mean), far \(gap.far)")
                XCTAssertLessThan(gap.far, 0.03, "\(backend) \(view): mean \(gap.mean), far \(gap.far)")
            }
            // Over the scene's own light each renderer keeps its own shading; what the view adds is the same.
            let over = ModelingView(cavity: 1, wireframe: true)
            let base = try F.metal(renderer, draws(nil, marks: false), side: 192)
            let added = try F.metal(renderer, draws(over, marks: false), side: 192)
            let softBase = try F.software(draws(nil, marks: false), side: 192)
            let softAdded = try F.software(draws(over, marks: false), side: 192)
            // A mark of one renderer has a mark of the other on it or beside it: Metal measures a line by
            // screen derivatives, the software renderer by distances on the triangle.
            func marks(_ added: ViewFixtures.Picture, _ base: ViewFixtures.Picture) -> Set<Int> {
                var marks = Set<Int>()
                for y in 58..<134 {
                    for x in 58..<134 where abs(F.luminance(added[x, y]) - F.luminance(base[x, y])) > 25 { marks.insert(y * 192 + x) }
                }
                return marks
            }
            func met(_ a: Set<Int>, by b: Set<Int>) -> Float {
                let found = a.filter { at in [-193, -192, -191, -1, 0, 1, 191, 192, 193].contains { b.contains(at + $0) } }
                return Float(found.count) / Float(max(1, a.count))
            }
            let onMetal = marks(added, base), onSoftware = marks(softAdded, softBase)
            XCTAssertGreaterThan(onSoftware.count, 300, "\(backend)")
            XCTAssertGreaterThan(met(onMetal, by: onSoftware), 0.9, "\(backend): \(onMetal.count) marks on Metal")
            XCTAssertGreaterThan(met(onSoftware, by: onMetal), 0.9, "\(backend): \(onSoftware.count) marks in software")
            // A view with nothing to show changes nothing.
            let untouched = try F.metal(renderer, [F.draw(Mesh.sphere(segments: 16), ModelingDisplay(), scale: V3(repeating: 0.5))])
            let usual = try F.metal(renderer, [F.draw(Mesh.sphere(segments: 16), scale: V3(repeating: 0.5))])
            XCTAssertEqual(untouched.frame.pixels, usual.frame.pixels, "\(backend)")
            // Facets under the scene's light.
            let coarse = Mesh.sphere(segments: 8)
            let faceted = try F.metal(renderer, [F.draw(coarse, ModelingDisplay(ModelingView(flat: true)), scale: V3(repeating: 0.5))])
            let rounded = try F.metal(renderer, [F.draw(coarse, scale: V3(repeating: 0.5))])
            let softFaceted = try F.software([F.draw(coarse, ModelingDisplay(ModelingView(flat: true)), scale: V3(repeating: 0.5))])
            XCTAssertGreaterThan(apart(faceted, rounded).mean, 1.5, "\(backend)")
            XCTAssertLessThan(apart(faceted, softFaceted).mean, apart(rounded, softFaceted).mean, "\(backend)")
        }
    }

    @MainActor func testMetalShowsEitherSideAndAMirroredSurfaceAsSoftwareDoes() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        guard MetalModelingAssets.isSupported(device) else { throw XCTSkip("This GPU draws no modeling views") }
        let normals = ModelingDisplay(ModelingView(shading: .normals)), sheet = F.quads(5)
        for backend in [AppleRenderer.Backend.classic, .automatic] {
            let renderer = try AppleRenderer(backend: backend)
            for draw in [F.draw(sheet, normals), F.draw(sheet, normals, yaw: .pi), F.draw(sheet, normals, scale: V3(-1, 1, 1))] {
                let seen = try F.metal(renderer, [draw]).at(V3(0.1, 0.2, 0))
                for (value, wanted) in zip([seen.x, seen.y, seen.z], [128, 128, 253]) {
                    XCTAssertEqual(Float(value), Float(wanted), accuracy: 6, "\(backend)")
                }
            }
        }
    }

    @MainActor func testATintChangeUploadsOnlyItsPagesOnMetal() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        guard MetalModelingAssets.isSupported(device) else { throw XCTSkip("This GPU draws no modeling views") }
        let sheet = LiveFixtures.sheet(48)
        let low = V3(-0.25, -0.44, 0), high = V3(-0.25, 0.3, 0)
        for backend in [AppleRenderer.Backend.classic, .automatic] {
            let renderer = try AppleRenderer(backend: backend)
            var live = try LiveMesh(vertices: sheet.vertices, indices: sheet.indices)
            let view = ModelingDisplay(ModelingView(shading: .clay))
            let bare = try F.metal(renderer, [F.draw(live.mesh, view)])
            try live.tint([0..<sheet.vertices.count], with: [VertexTint](repeating: .mask(1), count: sheet.vertices.count))
            // Every submission slot takes the whole mesh once.
            var masked = try F.metal(renderer, [F.draw(live.mesh, view)])
            for _ in 0..<3 { masked = try F.metal(renderer, [F.draw(live.mesh, view)]) }
            XCTAssertEqual(renderer.liveUploadBytes, 0, "\(backend)")
            XCTAssertLessThan(masked.luminance(low), bare.luminance(low) - 30, "\(backend)")
            // Then a change to one page of tints is one page of four bytes a vertex.
            try live.tint([0..<LiveMesh.pageSize], with: [VertexTint](repeating: .none, count: LiveMesh.pageSize))
            let cleared = try F.metal(renderer, [F.draw(live.mesh, view)])
            XCTAssertEqual(renderer.liveUploadBytes, LiveMesh.pageSize * MemoryLayout<VertexTint>.stride, "\(backend)")
            XCTAssertEqual(MemoryLayout<VertexTint>.stride, 4)
            XCTAssertEqual(Float(cleared.luminance(low)), Float(bare.luminance(low)), accuracy: 2, "\(backend)")
            XCTAssertEqual(Float(cleared.luminance(high)), Float(masked.luminance(high)), accuracy: 2, "\(backend)")
        }
    }
    #endif

    // MARK: Pictures to look at

    /// Writes the pictures this lane was judged by to the folder named by
    /// `MERIDIAN_VIEW_PICTURES`, from the software renderer and from Metal.
    @MainActor func testWritePicturesToLookAt() async throws {
        guard let folder = ProcessInfo.processInfo.environment["MERIDIAN_VIEW_PICTURES"] else {
            throw XCTSkip("Set MERIDIAN_VIEW_PICTURES to a folder to write the pictures")
        }
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let side = 640, settings = try RenderSettings(width: side, height: side)
        let worked = F.worked(700)
        let sides = (0..<worked.indices.count / 3).map { UInt8($0 % 2 == 0 ? 3 : 6) }
        var live = try LiveMesh(vertices: worked.vertices, indices: worked.indices, polygonEdges: sides)
        // A standing plaque turned a little from the camera; `close` looks through a long lens at a tenth of it.
        func scene(_ display: ModelingDisplay?, close: Bool = false) -> RenderScene {
            var draw = Draw(mesh: live.mesh, material: Material(color: V3(repeating: 0.6)), offset: V3(0, 0, -2.3),
                            scale: V3(repeating: 1.3), yaw: 0.5)
            draw.display = display
            var scene = RenderScene(camera: Camera(fovY: close ? 0.06 : 0.7), draws: [draw], fogDensity: 0)
            scene.shadowRadius = 4
            return scene
        }
        var jobs: [(String, RenderScene)] = [
            ("worked-scene", scene(nil)),
            ("worked-clay", scene(ModelingDisplay(ModelingView(shading: .clay)))),
            ("worked-clay-cavity", scene(ModelingDisplay(ModelingView(shading: .clay, cavity: 1)))),
            ("worked-clay-flat-close", scene(ModelingDisplay(ModelingView(shading: .clay, wireframe: true, flat: true)), close: true)),
            ("worked-scene-cavity-wire", scene(ModelingDisplay(ModelingView(cavity: 1, wireframe: true)))),
            ("worked-normals", scene(ModelingDisplay(ModelingView(shading: .normals)))),
            ("worked-uv", scene(ModelingDisplay(ModelingView(shading: .uvCheck)))),
        ]
        for look in Matcap.allCases {
            jobs.append(("worked-matcap-\(look.rawValue)", scene(ModelingDisplay(ModelingView(shading: .matcap, matcap: look, cavity: 0.5)))))
        }
        var marked = ModelingDisplay(ModelingView(shading: .matcap, matcap: .clay, cavity: 0.7))
        let mirror = BrushSymmetry(mirror: ["x"])
        marked.addRing(at: V3(0.18, 0.08, F.relief(0.68, 0.58)), normal: V3(0, 0, 1), radius: 0.09, innerRadius: 0.045, symmetry: mirror)
        marked.addPlanes(of: mirror)
        jobs.append(("worked-ring-symmetry", scene(marked)))
        try live.tint([0..<worked.vertices.count], with: worked.vertices.map { vertex in
            let d = (vertex.uv - V2(0.4, 0.55)), reach = (d * d).sum().squareRoot()
            return .mask(1 - softwareSmooth(0.1, 0.2, reach))
        })
        jobs.append(("worked-mask", scene(ModelingDisplay(ModelingView(shading: .clay, cavity: 0.5)))))
        try live.tint([0..<worked.vertices.count], with: worked.vertices.map { .weight(softwareSmooth(0.2, 0.8, $0.uv.x + 0.2 * sinf(9 * $0.uv.y))) })
        jobs.append(("worked-weights", scene(ModelingDisplay(ModelingView(shading: .clay)))))
        let groups = (0..<worked.indices.count / 3).map { triangle -> Int in
            let uv = worked.vertices[Int(worked.indices[triangle * 3])].uv
            return min(3, Int(uv.x * 4)) + 4 * min(3, Int(uv.y * 4))
        }
        let slots = try FaceGroupColors.slots(groups: groups, indices: worked.indices, vertexCount: worked.vertices.count)
        var colours = [VertexTint](repeating: .none, count: worked.vertices.count)
        for (triangle, group) in groups.enumerated() {
            for k in 0..<3 { colours[Int(worked.indices[triangle * 3 + k])] = .group(slots[group]) }
        }
        try live.tint([0..<worked.vertices.count], with: colours)
        jobs.append(("worked-groups", scene(ModelingDisplay(ModelingView(shading: .clay, wireframe: true)))))

        let software = SoftwareRenderer()
        for (name, scene) in jobs {
            try software.render(scene, settings: settings).png(settings: settings)
                .write(to: root.appendingPathComponent("\(name)-software.png"))
        }
        #if canImport(MetalKit)
        if let device = MTLCreateSystemDefaultDevice(), MetalModelingAssets.isSupported(device) {
            let renderer = try AppleRenderer()
            for (name, scene) in jobs {
                try renderer.render(scene, settings: settings).png(settings: settings)
                    .write(to: root.appendingPathComponent("\(name)-metal.png"))
            }
        }
        #endif
    }
}

final class PreviewSheetTests: XCTestCase {
    func testPicturesAreLaidOutNearestToSquare() throws {
        let seven = try PreviewSheet.cells(7, width: 640, height: 640)
        XCTAssertEqual(seven.count, 7)
        XCTAssertEqual(seven[0], PreviewSheet.Cell(x: 0, y: 0, width: 212, height: 212))
        XCTAssertEqual(seven[3], PreviewSheet.Cell(x: 0, y: 214, width: 212, height: 212))
        XCTAssertEqual(seven[6].rect, [0, 428, 212, 212])
        XCTAssertEqual(try PreviewSheet.cells(1, width: 300, height: 200), [PreviewSheet.Cell(x: 0, y: 0, width: 300, height: 200)])
        XCTAssertEqual(try PreviewSheet.cells(4, width: 400, height: 400).map(\.x), [0, 200, 0, 200])
        XCTAssertEqual(try PreviewSheet.cells(3, width: 900, height: 300).map(\.y), [0, 0, 0])
        // Four pictures in a wide image go two by two: no larger on the shorter side as three and one, and no place empty.
        XCTAssertEqual(try PreviewSheet.cells(4, width: 960, height: 640).map(\.rect),
                       [[0, 0, 479, 319], [481, 0, 479, 319], [0, 321, 479, 319], [481, 321, 479, 319]])
        XCTAssertEqual(try PreviewSheet.cells(5, width: 640, height: 200).map(\.rect.first), [0, 128, 256, 384, 512])
        for count in 1...PreviewSheet.mostPictures {
            let cells = try PreviewSheet.cells(count, width: 1280, height: 720)
            for (i, a) in cells.enumerated() {
                XCTAssertTrue(a.x >= 0 && a.y >= 0 && a.x + a.width <= 1280 && a.y + a.height <= 720)
                for b in cells[(i + 1)...] {
                    XCTAssertTrue(a.x + a.width <= b.x || b.x + b.width <= a.x || a.y + a.height <= b.y || b.y + b.height <= a.y)
                }
            }
        }
        XCTAssertThrowsError(try PreviewSheet.cells(0, width: 640, height: 640)) {
            XCTAssertEqual("\($0)", "a sheet takes 1...16 pictures, not 0")
        }
        XCTAssertThrowsError(try PreviewSheet.cells(17, width: 640, height: 640))
        XCTAssertThrowsError(try PreviewSheet.cells(7, width: 100, height: 100)) {
            XCTAssertEqual("\($0)", "7 pictures need at least 48 pixels each way; 100 x 100 is too small")
        }
    }

    func testASheetHoldsItsTilesAndMarksOnlyWhereItWrites() throws {
        let cells = try PreviewSheet.cells(2, width: 201, height: 100)
        let red = HDRFrame(width: 100, height: 100, pixels: [V3](repeating: V3(0.5, 0, 0), count: 10_000))
        let green = HDRFrame(width: 100, height: 100, pixels: [V3](repeating: V3(0, 0.5, 0), count: 10_000))
        let sheet = PreviewSheet.assemble([red, green], in: cells, width: 201, height: 100, backdrop: V3(repeating: 0.01))
        XCTAssertEqual(sheet.pixels[50 * 201 + 50], V3(0.5, 0, 0))
        XCTAssertEqual(sheet.pixels[50 * 201 + 100], V3(repeating: 0.01))
        XCTAssertEqual(sheet.pixels[50 * 201 + 150], V3(0, 0.5, 0))

        let named = PreviewSheet.marked(sheet, cells: cells, labels: ["front", nil], grid: false, exposure: 0)
        let changed = named.pixels.indices.filter { named.pixels[$0] != sheet.pixels[$0] }
        XCTAssertFalse(changed.isEmpty)
        // The name is in the bottom left corner of its own picture and nowhere else.
        XCTAssertTrue(changed.allSatisfy { $0 % 201 < 60 && $0 / 201 > 80 })
        XCTAssertTrue(changed.contains { ModelingTone.display(named.pixels[$0]).x > 0.8 })

        let ruled = PreviewSheet.marked(sheet, cells: cells, labels: [nil, nil], grid: true, exposure: 0)
        // A line every tenth of each picture, the middle one stronger, and nothing on the gap between pictures.
        func shown(_ x: Int, _ y: Int) -> V3 { ModelingTone.display(ruled.pixels[y * 201 + x]) }
        let base = ModelingTone.display(V3(0.5, 0, 0))
        XCTAssertGreaterThan(shown(30, 57).y, base.y + 0.2)
        XCTAssertGreaterThan(shown(50, 57).y, shown(30, 57).y + 0.1)
        XCTAssertEqual(ruled.pixels[57 * 201 + 35], sheet.pixels[57 * 201 + 35])
        XCTAssertEqual(ruled.pixels[57 * 201 + 100], sheet.pixels[57 * 201 + 100])
        // The marks are the same shown colour at another exposure.
        let brighter = PreviewSheet.marked(sheet, cells: cells, labels: ["front", nil], grid: true, exposure: 2)
        let usual = PreviewSheet.marked(sheet, cells: cells, labels: ["front", nil], grid: true, exposure: 0)
        let at = 57 * 201 + 30
        XCTAssertEqual(ModelingTone.display(brighter.pixels[at] * 4).y, ModelingTone.display(usual.pixels[at]).y, accuracy: 0.02)
        XCTAssertEqual(PreviewSheet.marked(sheet, cells: cells, labels: ["front", nil], grid: true, exposure: 0).pixels, usual.pixels)
    }

    func testEachSideLooksAtTheObjectFromWhereItsNameSays() throws {
        let low = V3(-0.5, -0.25, -1), high = V3(0.5, 0.25, 1)
        func eye(_ side: InspectionSide) -> V3 {
            var view = InspectionView(framing: low, high)
            (view.yaw, view.pitch) = side.angles
            XCTAssertNoThrow(try view.validate(), "\(side)")
            return view.eye / view.size
        }
        func near(_ a: V3, _ b: V3, file: StaticString = #filePath, line: UInt = #line) {
            for k in 0..<3 { XCTAssertEqual(a[k], b[k], accuracy: 1e-4, file: file, line: line) }
        }
        near(eye(.front), V3(0, 0, 2.24))
        near(eye(.back), V3(0, 0, -2.24))
        near(eye(.right), V3(2.24, 0, 0))
        near(eye(.left), V3(-2.24, 0, 0))
        near(eye(.top), V3(0, 2.24, 0))
        near(eye(.bottom), V3(0, -2.24, 0))
        let quarter = eye(.threeQuarter)
        XCTAssertTrue(quarter.x > 0.5 && quarter.y > 0.5 && quarter.z > 0.5)
        // In the front view +x is to the right; from the top the front of the object is at the bottom.
        var front = InspectionView(framing: low, high), top = front
        (front.yaw, front.pitch) = InspectionSide.front.angles
        (top.yaw, top.pitch) = InspectionSide.top.angles
        XCTAssertGreaterThan(try XCTUnwrap(front.project(V3(0.4, 0, 0))).uv.x, 0.5)
        XCTAssertGreaterThan(try XCTUnwrap(top.project(V3(0, 0, 0.8))).uv.y, 0.5)
        XCTAssertGreaterThan(try XCTUnwrap(top.project(V3(0.4, 0, 0))).uv.x, 0.5)
        XCTAssertEqual(InspectionSide.threeQuarter.label, "3/4")
        // A pixel of the whole image is a place in its picture.
        let picture = PreviewPicture(name: "top", view: top, rect: [214, 0, 212, 212])
        XCTAssertEqual(picture.place(ofPixel: V2(320, 106)), V2(0.5, 0.5))
        let decoded = try JSONDecoder().decode(PreviewPicture.self, from: JSONEncoder().encode(picture))
        XCTAssertEqual(decoded, picture)
    }
}
