import Foundation
import XCTest
@testable import Meridian

final class SculptUXPolishTests: XCTestCase {
    private func makeSphere(subdivide: Int = 2) throws -> Sculpt {
        try Sculpt(Mesh.sphere()).subdivided(levels: subdivide)
    }

    private func makeFlatPlane(subdivide: Int = 2) throws -> Sculpt {
        let poly = try ShapeRecipe(kind: "plane", radius: 2, height: 2, segments: 16).polygons()
        return try Sculpt(poly, subdivide: subdivide)
    }

    // MARK: 1. Non-uniform scale (lens, trim, transform, object-space ring)

    func testSculptLensWithNonUniformScaleMatchesWorldProjection() throws {
        let scale = V3(1, 3, 0.5)
        let posePos = D3(0.4, -0.2, 0.8)
        let camera = Camera(position: D3(2.2, 1.5, 4.5), yaw: 0.38, pitch: -0.22)
        let aspect: Float = 16 / 9
        let eyeObj = V3((camera.position - posePos) / D3(scale))
        let lens = SculptLens(eye: eyeObj, forward: camera.forward, up: camera.up, fovY: camera.fovY, aspect: aspect, scale: scale)
        try lens.validate()
        let samples = [V3(0, 0, 0), V3(0.5, 0.3, -0.4), V3(-0.7, -0.2, 0.6), V3(0.2, 0.8, 0.2)]
        for p in samples {
            let world = posePos + D3(p * scale)
            let offset = V3(world - camera.position)
            let depth = dot(offset, camera.forward)
            XCTAssertGreaterThan(depth, 0)
            let reach = tanf(camera.fovY * 0.5) * depth
            let expected = V2(0.5 + dot(offset, camera.right) / (2 * reach * aspect),
                              0.5 - dot(offset, camera.up) / (2 * reach))
            let got = try XCTUnwrap(lens.project(p))
            XCTAssertEqual(got.x, expected.x, accuracy: 1e-4)
            XCTAssertEqual(got.y, expected.y, accuracy: 1e-4)
        }
        // Round-trip JSON and omit scale when uniform.
        let encoded = try JSONEncoder().encode(lens)
        let decoded = try JSONDecoder().decode(SculptLens.self, from: encoded)
        XCTAssertEqual(decoded, lens)
        let uniform = SculptLens(eye: eyeObj, forward: camera.forward, up: camera.up, fovY: camera.fovY, aspect: aspect, scale: V3(1, 1, 1))
        XCTAssertNil(uniform.scale)
        let uniformJSON = String(decoding: try JSONEncoder().encode(uniform), as: UTF8.self)
        XCTAssertFalse(uniformJSON.contains("\"scale\""))
        // Round-trip unproject on the internal frame.
        let frame = lens.frame
        let p = V3(0.25, -0.4, 0.3)
        let uv = try XCTUnwrap(frame.project(p))
        let back = frame.unproject(centered: V2(uv.x - 0.5, 0.5 - uv.y), depth: frame.depth(p), scaleDepth: frame.depth(p))
        XCTAssertEqual(length(back - p), 0, accuracy: 1e-4)
    }

    func testSculptTrimWithNonUniformScaleMatchesWorldOutline() throws {
        let scale = V3(1, 3, 0.5)
        var sculpt = try Sculpt(Mesh.cube()).subdivided(levels: 2)
        let camera = Camera(position: D3(0, 0, 6), yaw: 0, pitch: 0)
        let lens = SculptLens(eye: V3(camera.position / D3(scale)), forward: camera.forward, up: camera.up,
                              fovY: camera.fovY, aspect: 1, scale: scale)
        // Cut the top half of the screen (v in [0.1, 0.45]) in world space.
        let outline = [V2(0.1, 0.1), V2(0.9, 0.1), V2(0.9, 0.45), V2(0.1, 0.45)]
        let beforeMaxY = sculpt.bounds.high.y
        try sculpt.apply(SculptTrim(outline: outline, lens: lens, mode: .remove, orthographic: false))
        XCTAssertLessThan(sculpt.bounds.high.y, beforeMaxY - 0.1)
        // Keep-inside check: remaining vertices should have been projected outside [0.1, 0.45] (up to cut border).
        let bottomMinY = sculpt.bounds.low.y
        XCTAssertLessThan(bottomMinY, -0.4)
    }

    func testSculptTransformSpaceScaleRotatesRigidlyInScaledWorld() throws {
        let scale = V3(1, 3, 0.5)
        var sculpt = try Sculpt(Mesh.cube())
        let beforeWorld = sculpt.positions.map { $0 * scale }
        let angle = Float.pi / 4
        let transform = SculptTransform(axis: V3(0, 0, 1), angle: angle, spaceScale: scale)
        try sculpt.apply(transform)
        let afterWorld = sculpt.positions.map { $0 * scale }
        let c = cosf(angle), s = sinf(angle)
        for (a, b) in zip(beforeWorld, afterWorld) {
            let expected = V3(a.x * c - a.y * s, a.x * s + a.y * c, a.z)
            XCTAssertEqual(length(b - expected), 0, accuracy: 1e-4)
        }
        // Uniform spaceScale omitted from JSON.
        let plain = SculptTransform(angle: 0.5, spaceScale: V3(1, 1, 1))
        XCTAssertNil(plain.spaceScale)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("spaceScale"))
    }

    func testObjectSpaceBrushRingRendersAsEllipseMatchingScale() throws {
        let scale = V3(1, 3, 0.5)
        let plane = try ShapeRecipe(kind: "plane", radius: 2, height: 2, segments: 3).build()
        let vertical = plane.applyingTransform(scale: V3(1, 1, 1), pitch: .pi / 2, roll: 0)
        var display = ModelingDisplay(ModelingView(shading: .clay, cavity: 0))
        display.addRing(at: .zero, normal: V3(0, 0, 1), radius: 0.25, objectSpace: true)
        let game = Game(seed: 1, terrain: false)
        game.register(mesh: vertical, as: "wall")
        var entity = Entity(id: "wall", mesh: "wall", position: .zero)
        entity.scale = scale
        try game.upsert(entity)
        game.camera = Camera(position: D3(0, 0, 4), yaw: 0, pitch: 0)
        game.display(display, for: "wall")
        let settings = try RenderSettings(width: 256, height: 256)
        let withRing = SoftwareRenderer().render(game.scene(indirect: false, aspect: 1), settings: settings)
        game.display(ModelingDisplay(ModelingView(shading: .clay, cavity: 0)), for: "wall")
        let plain = SoftwareRenderer().render(game.scene(indirect: false, aspect: 1), settings: settings)

        func maxBrightOffset(alongVertical: Bool) -> Int {
            var best = 0
            var bestDiff: Float = 0
            for d in 1..<120 {
                let x = alongVertical ? 128 : 128 + d
                let y = alongVertical ? 128 - d : 128
                let i = y * 256 + x
                let diff = length(withRing.pixels[i] - plain.pixels[i])
                if diff > bestDiff { bestDiff = diff; best = d }
            }
            XCTAssertGreaterThan(bestDiff, 0.05)
            return best
        }
        let rx = Float(maxBrightOffset(alongVertical: false))
        let ry = Float(maxBrightOffset(alongVertical: true))
        // Y is scaled 3x relative to X, so the ring on screen should be ~3x taller than wide.
        XCTAssertEqual(ry / rx, 3.0, accuracy: 0.25, "rx=\(rx) ry=\(ry)")
    }

    // MARK: 2. Model materials round-trip

    func testSculptPreservesMultiPartModelMaterials() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let game = Game(seed: 1, terrain: false)
        let leftMesh = try ShapeRecipe(kind: "box", radius: 0.4, height: 0.8).build().applyingTransform(scale: V3(1, 1, 1), pitch: 0, roll: 0)
        let rightMesh = Mesh(vertices: leftMesh.vertices.map { Vertex(position: $0.position + V3(1.5, 0, 0), normal: $0.normal, uv: $0.uv) },
                             indices: leftMesh.indices)
        let red = Material(color: V3(0.9, 0.1, 0.1), metallic: 0.2, roughness: 0.35)
        let blue = Material(color: V3(0.1, 0.2, 0.9), metallic: 0.8, roughness: 0.2)
        let model = Model(parts: [
            Model.Part(mesh: leftMesh, material: red, materialName: "Red"),
            Model.Part(mesh: rightMesh, material: blue, materialName: "Blue"),
        ])
        _ = game.register(model: model, as: "twoPart")
        try game.createSculpt("twoSculpt", from: .model("twoPart", part: nil), subdivide: 1, path: "Sculpts/two.sculpt")

        let mats = game.sculptMaterials("twoSculpt")
        XCTAssertEqual(mats.count, 2)
        XCTAssertEqual(mats[0].name, "Red")
        XCTAssertEqual(mats[0].material.color.x, 0.9, accuracy: 1e-4)
        XCTAssertEqual(mats[1].name, "Blue")
        XCTAssertEqual(mats[1].material.metallic, 0.8, accuracy: 1e-4)

        // Scene draws both parts with their respective materials.
        try game.upsert(Entity(id: "e", mesh: "twoSculpt", position: .zero))
        game.camera = Camera(position: D3(0.75, 0, 4), yaw: 0, pitch: 0)
        let draws = game.scene(indirect: false).draws
        XCTAssertEqual(draws.count, 2)
        XCTAssertEqual(draws[0].material.color.x, 0.9, accuracy: 1e-4)
        XCTAssertEqual(draws[1].material.color.z, 0.9, accuracy: 1e-4)

        // sculptModel returns both parts.
        let asModel = try XCTUnwrap(game.sculptModel("twoSculpt"))
        XCTAssertEqual(asModel.parts.count, 2)
        XCTAssertEqual(asModel.parts[1].materialName, "Blue")

        // A shape referencing the sculpt keeps its materials.
        var recipe = ShapeRecipe(kind: "mesh")
        recipe.source = "twoSculpt"
        try game.modelShape(recipe, as: "twoShape")
        XCTAssertEqual(game.sculptMaterials("twoShape").count, 2)
        XCTAssertEqual(game.sculptBackedParts("twoShape")?.count, 2)

        // In-memory save/load round-trip preserves materials and fallback.
        let saved = try game.save()
        try game.load(saved)
        XCTAssertEqual(game.sculptMaterials("twoSculpt").count, 2)
        XCTAssertEqual(game.sculptMaterials("twoSculpt")[1].material.color.z, 0.9, accuracy: 1e-4)

        // Single-part extraction keeps only that part's material.
        try game.createSculpt("onePart", from: .model("twoPart", part: .index(1)), subdivide: 0, path: "Sculpts/one.sculpt")
        XCTAssertEqual(game.sculptMaterials("onePart").count, 1)
        XCTAssertEqual(game.sculptMaterials("onePart")[0].name, "Blue")
    }

    // MARK: 3. Pen tilt and rotation

    func testPenTiltAndRotationAffectDirectionalBrushesDeterministically() throws {
        // Backward compatibility: decoding without tilt/rotation works and re-encoding omits them.
        let oldJSON = #"{"position":[0,1,0],"pressure":0.5}"#
        let decoded = try JSONDecoder().decode(BrushSample.self, from: Data(oldJSON.utf8))
        XCTAssertNil(decoded.tilt)
        XCTAssertNil(decoded.rotation)
        let reencoded = String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self)
        XCTAssertFalse(reencoded.contains("tilt"))
        XCTAssertFalse(reencoded.contains("rotation"))

        // Plain stroke with nil tilt == identical to zero tilt.
        let base = try makeSphere(subdivide: 2)
        var withNil = base, withZero = base, withTilt = base
        let nilStroke = SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 0, 1))], radius: 0.35, strength: 0.8))
        let zeroStroke = SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 0, 1), tilt: .zero, rotation: 0)], radius: 0.35, strength: 0.8))
        let tiltStroke = SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 0, 1), tilt: V2(1, 0), rotation: 0)], radius: 0.35, strength: 0.8))
        try withNil.apply(nilStroke)
        try withZero.apply(zeroStroke)
        try withTilt.apply(tiltStroke)
        XCTAssertEqual(withNil.contentKey(), withZero.contentKey())
        XCTAssertNotEqual(withNil.contentKey(), withTilt.contentKey())

        // Determinism: repeating tilt stroke yields exact same content key.
        var repeatTilt = base
        try repeatTilt.apply(tiltStroke)
        XCTAssertEqual(withTilt.contentKey(), repeatTilt.contentKey())

        // tiltStrength == 0 suppresses tilt.
        var suppressed = base
        var offStroke = tiltStroke
        offStroke.tiltStrength = 0
        try suppressed.apply(offStroke)
        XCTAssertEqual(withNil.contentKey(), suppressed.contentKey())

        // Flatten plane leans under tilt.
        var flat0 = try makeFlatPlane(subdivide: 0), flat1 = flat0
        try flat0.apply(SculptStroke(.flatten, BrushStroke(samples: [BrushSample(V3(0, 0, 0))], radius: 0.8, strength: 1)))
        try flat1.apply(SculptStroke(.flatten, BrushStroke(samples: [BrushSample(V3(0, 0, 0), tilt: V2(0.9, 0))], radius: 0.8, strength: 1)))
        XCTAssertNotEqual(flat0.contentKey(), flat1.contentKey())

        // Alpha rotation `.tilt` and barrel rotation `.fixed` differ across angles.
        let halfTex = try Texture2D(width: 8, height: 8, pixels: (0..<64).map { $0 % 8 < 4 ? V4(1, 1, 1, 1) : V4(0, 0, 0, 1) })
        var a0 = try makeFlatPlane(subdivide: 0), a1 = a0
        let alpha = SculptAlpha(texture: "half", rotation: .tilt)
        try a0.apply(SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 0, 0), tilt: V2(1, 0))], radius: 0.8, strength: 1), alpha: alpha), alphas: ["half": halfTex])
        try a1.apply(SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 0, 0), tilt: V2(0, 1))], radius: 0.8, strength: 1), alpha: alpha), alphas: ["half": halfTex])
        XCTAssertNotEqual(a0.contentKey(), a1.contentKey())

        // clayStrips responds to barrel rotation.
        var c0 = try makeFlatPlane(subdivide: 0), c1 = c0
        try c0.apply(SculptStroke(.clayStrips, BrushStroke(samples: [BrushSample(V3(0, 0, 0), rotation: 0)], radius: 0.8, strength: 1)))
        try c1.apply(SculptStroke(.clayStrips, BrushStroke(samples: [BrushSample(V3(0, 0, 0), rotation: .pi / 4)], radius: 0.8, strength: 1)))
        XCTAssertNotEqual(c0.contentKey(), c1.contentKey())

        // BrushPath validates tilt and rotation lengths and ranges.
        let badTilt = BrushPath(points: [V3(0, 0, 0)], tilt: [V2(2, 0)])
        XCTAssertThrowsError(try badTilt.validate())
        let badRot = BrushPath(points: [V3(0, 0, 0)], rotation: [2000])
        XCTAssertThrowsError(try badRot.validate())
        let badLen = BrushPath(points: [V3(0, 0, 0), V3(1, 0, 0)], tilt: [V2(0, 0)])
        XCTAssertThrowsError(try badLen.validate())
    }

    // MARK: 5. Human-readable formatting

    func testSculptFormatHandlesNearZeroAndScales() {
        XCTAssertEqual(SculptFormat.length(-2.434e-10), "0 m")
        XCTAssertEqual(SculptFormat.length(-0.0), "0 m")
        XCTAssertEqual(SculptFormat.length(0.0007), "0.700 mm")
        XCTAssertEqual(SculptFormat.length(0.025), "25.00 mm")
        XCTAssertEqual(SculptFormat.length(0.5), "0.500 m")
        XCTAssertEqual(SculptFormat.length(12.346), "12.35 m")
        XCTAssertEqual(SculptFormat.length(250.0), "250.0 m")
        XCTAssertEqual(SculptFormat.length(1500.0), "1.50 km")
        XCTAssertEqual(SculptFormat.length(Double.nan), "—")

        let pos = SculptFormat.position(V3(-2.434e-10, 0.5, -1e-12))
        XCTAssertFalse(pos.contains("e"))
        XCTAssertFalse(pos.contains("-0"))
        XCTAssertEqual(pos, "(0.000, 0.500, 0.000) m")
        XCTAssertEqual(SculptFormat.position(V3(-1e-11, 2e-11, 0)), "(0, 0, 0) m")

        XCTAssertEqual(SculptFormat.angle(-1e-8), "0.0°")
        XCTAssertEqual(SculptFormat.angle(0.25), "0.25°")
        XCTAssertEqual(SculptFormat.angle(45.12), "45.1°")

        XCTAssertEqual(SculptFormat.curvature(-1e-6), "0 /m")
        XCTAssertEqual(SculptFormat.curvature(2.5), "+2.50 /m")
        XCTAssertEqual(SculptFormat.percent(-1e-9), "0%")

        XCTAssertEqual(SculptFormat.number(-0.0), "0")
        XCTAssertEqual(SculptFormat.number(0.000734), "0.000734")
        XCTAssertEqual(SculptFormat.number(Double(Float(0.0000734))), "0.0000734")
        XCTAssertEqual(SculptFormat.number(0.000001), "0.000001")
    }

    // MARK: 8. Ray miss classification and nearest point to ray

    func testCastRayClassifiesOutsideHiddenAndBehind() throws {
        var sculpt = try makeSphere(subdivide: 2)
        // Put all faces into group 1.
        try sculpt.setGroups([Int32](repeating: 1, count: sculpt.faceCount))

        if case .hit(let h) = sculpt.castRay(from: V3(0, 0, 3), direction: V3(0, 0, -1)) {
            XCTAssertEqual(h.position.z, 1, accuracy: 0.02)
        } else {
            XCTFail("Expected hit")
        }

        if case .miss(let reason, let nearest, let dist) = sculpt.castRay(from: V3(0, 0, 3), direction: V3(0, 0, -1), hiding: [1]) {
            XCTAssertEqual(reason, .hidden)
            XCTAssertNotNil(nearest)
            XCTAssertEqual(try XCTUnwrap(dist), 0, accuracy: 1e-4)
        } else {
            XCTFail("Expected hidden miss")
        }

        if case .miss(let reason, let nearest, let dist) = sculpt.castRay(from: V3(0, 0, 3), direction: V3(0, 0, 1)) {
            XCTAssertEqual(reason, .behind)
            XCTAssertEqual(try XCTUnwrap(nearest).z, 1, accuracy: 0.02)
            XCTAssertEqual(try XCTUnwrap(dist), 2, accuracy: 0.02)
        } else {
            XCTFail("Expected behind miss")
        }

        if case .miss(let reason, let nearest, let dist) = sculpt.castRay(from: V3(2.5, 0, 3), direction: V3(0, 0, -1)) {
            XCTAssertEqual(reason, .outside)
            let n = try XCTUnwrap(nearest)
            XCTAssertEqual(n.x, 1, accuracy: 0.03)
            XCTAssertEqual(try XCTUnwrap(dist), 1.5, accuracy: 0.03)
        } else {
            XCTFail("Expected outside miss")
        }

        // Dynamic topology sculpt also classifies outside miss accurately.
        try sculpt.enableDynamicTopology()
        if case .miss(let reason, _, let dist) = sculpt.castRay(from: V3(2.5, 0, 3), direction: V3(0, 0, -1)) {
            XCTAssertEqual(reason, .outside)
            XCTAssertEqual(try XCTUnwrap(dist), 1.5, accuracy: 0.03)
        } else {
            XCTFail("Expected outside miss on dynamic sculpt")
        }
    }

    func testMeasureRayMissAndMultiPartSpeed() throws {
        guard ProcessInfo.processInfo.environment["MERIDIAN_UX_POLISH_BENCH"] != nil else {
            throw XCTSkip("Set MERIDIAN_UX_POLISH_BENCH=1 to print timing")
        }
        let dense = try Sculpt(Mesh.sphere()).subdivided(levels: 4) // ~184k vertices
        let t0 = Date()
        for i in 0..<200 {
            let x: Float = 1.2 + Float(i % 10) * 0.1
            _ = dense.castRay(from: V3(x, 0.2, 4), direction: V3(0, 0, -1))
        }
        let rayMs = Date().timeIntervalSince(t0) * 1000 / 200
        let left = try ShapeRecipe(kind: "box", radius: 0.4, height: 0.8).build()
        let right = Mesh(vertices: left.vertices.map { Vertex(position: $0.position + V3(1.4, 0, 0), normal: $0.normal, uv: $0.uv) }, indices: left.indices)
        let two = try Sculpt.build([(left, 0), (right, 1)]).subdivided(levels: 4)
        let t1 = Date()
        let pieces = try two.partMeshes()
        let splitMs = Date().timeIntervalSince(t1) * 1000
        print(String(format: "BENCH castRay(outside) on %d verts: %.3f ms/ray; partMeshes(%d parts) on %d verts: %.2f ms",
                     dense.vertexCount, rayMs, pieces.count, two.vertexCount, splitMs))
    }
}
