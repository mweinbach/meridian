import XCTest
@testable import Meridian

final class DetailBakeTests: XCTestCase {
    typealias F = DetailBakeFixtures

    /// Texel centers spread evenly over the image, for sampling a bake.
    private func probes(_ result: DetailBakeResult, step: Int) -> [(x: Int, y: Int, uv: V2)] {
        stride(from: step / 2, to: result.height, by: step).flatMap { y in
            stride(from: step / 2, to: result.width, by: step).map { x in
                (x, y, V2((Float(x) + 0.5) / Float(result.width), (Float(y) + 0.5) / Float(result.height)))
            }
        }
    }

    func testDisplacedSphereMatchesTheTrueNormalsAndHeights() throws {
        let high = F.sphere(segments: 512, rings: 256, radius: F.bumpRadius, normal: F.bumpNormal)
        let low = F.sphere(segments: 48, rings: 24)
        let options = DetailBakeOptions(maps: [.normal, .height, .objectNormal], width: 512, height: 256, samples: 4)
        let result = try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)], options: options)
        let report = result.report
        XCTAssertEqual(report.missedTexels, 0)
        XCTAssertGreaterThan(report.coverage, 0.95)
        let range = try XCTUnwrap(report.heightRange), amount = try XCTUnwrap(report.heightAmount)
        XCTAssertLessThan(range[0], -0.03)
        XCTAssertGreaterThan(range[1], 0.04)
        var angles: [Float] = [], heights: [Float] = []
        for probe in probes(result, step: 7) where probe.uv.y > 0.08 && probe.uv.y < 0.92 {
            guard let shaded = F.shade(low, at: probe.uv, encoded: result.texel(.normal, x: probe.x, y: probe.y)) else { continue }
            let d = normalized(shaded.point)
            angles.append(F.degrees(shaded.normal, F.bumpNormal(d)))
            // The ray runs along the low normal; the true surface is met there.
            let n = normalized(shaded.point)
            let height = (result.texel(.height, x: probe.x, y: probe.y).x - 0.5) * amount
            let truth = F.bumpRadius(d) - dot(shaded.point, n)
            heights.append(abs(height - truth))
        }
        XCTAssertGreaterThan(angles.count, 1500)
        let mean = angles.reduce(0, +) / Float(angles.count)
        XCTAssertLessThan(mean, 0.35, "mean angle error in degrees")
        XCTAssertLessThan(angles.max()!, 2.5)
        XCTAssertLessThan(heights.reduce(0, +) / Float(heights.count), 4e-4)
        XCTAssertLessThan(heights.max()!, 2e-3)
    }

    func testBumpyPlaneGivesTheAnalyticMaps() throws {
        func h(_ x: Float, _ z: Float) -> Float { 0.05 * sinf(2 * .pi * x) * sinf(2 * .pi * z) }
        func n(_ x: Float, _ z: Float) -> V3 {
            let hx = 0.1 * .pi * cosf(2 * .pi * x) * sinf(2 * .pi * z), hz = 0.1 * .pi * sinf(2 * .pi * x) * cosf(2 * .pi * z)
            return normalized(V3(-hx, 1, -hz))
        }
        let high = F.grid(400, height: h, normal: n), low = F.grid(1)
        let result = try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)],
                                         options: DetailBakeOptions(maps: [.normal, .height], width: 128, height: 128, samples: 1))
        XCTAssertEqual(result.report.coverage, 1)
        let amount = try XCTUnwrap(result.report.heightAmount)
        XCTAssertEqual(amount, 0.1, accuracy: 0.002)
        var worst: Float = 0, worstHeight: Float = 0
        for y in 0..<128 {
            for x in 0..<128 {
                let px = 2 * (Float(x) + 0.5) / 128 - 1, pz = 2 * (Float(y) + 0.5) / 128 - 1
                let truth = n(px, pz)
                // On this layout u runs along +x and v along +z, so the stored vector is (x, z, y).
                let expected = V3(truth.x, truth.z, truth.y) * 0.5 + V3(repeating: 0.5)
                worst = max(worst, length(result.texel(.normal, x: x, y: y) - expected))
                worstHeight = max(worstHeight, abs((result.texel(.height, x: x, y: y).x - 0.5) * amount - h(px, pz)))
            }
        }
        XCTAssertLessThan(worst, 0.004)
        XCTAssertLessThan(worstHeight, 2e-4)

        // The green channel flips, and nothing else does.
        var flipped = DetailBakeOptions(maps: [.normal], width: 128, height: 128, samples: 1)
        flipped.flipGreen = true
        let other = try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)], options: flipped)
        let a = result.texel(.normal, x: 40, y: 20), b = other.texel(.normal, x: 40, y: 20)
        XCTAssertEqual(a.x, b.x, accuracy: 1e-6)
        XCTAssertEqual(a.y, 1 - b.y, accuracy: 1e-6)
        XCTAssertEqual(a.z, b.z, accuracy: 1e-6)
    }

    func testMirroredChartsShadeAlikeOnBothHalves() throws {
        // Symmetric bumps; the low plane's two halves share one chart, the left one mirrored.
        func h(_ x: Float, _ z: Float) -> Float { 0.04 * cosf(3 * .pi * x) * sinf(2 * .pi * z) }
        func n(_ x: Float, _ z: Float) -> V3 {
            let hx = -0.12 * .pi * sinf(3 * .pi * x) * sinf(2 * .pi * z), hz = 0.08 * .pi * cosf(3 * .pi * x) * cosf(2 * .pi * z)
            return normalized(V3(-hx, 1, -hz))
        }
        let high = F.grid(300, height: h, normal: n)
        var vertices: [Vertex] = []
        for (x0, x1) in [(Float(-1), Float(0)), (0, 1)] {
            for (x, z) in [(x0, Float(-1)), (x1, -1), (x1, 1), (x0, 1)] {
                vertices.append(Vertex(position: V3(x, 0, z), normal: V3(0, 1, 0), uv: V2(abs(x), (z + 1) / 2)))
            }
        }
        // Wound to face +Y on both halves.
        let low = Mesh(vertices: vertices, indices: [0, 3, 2, 0, 2, 1, 4, 7, 6, 4, 6, 5])
        let result = try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)],
                                         options: DetailBakeOptions(maps: [.normal], width: 128, height: 128, samples: 4))
        XCTAssertGreaterThan(result.report.overlap, 0.97)
        XCTAssertFalse(result.report.overlapRegions.isEmpty)
        var worst: Float = 0, chain: Float = 0, checked = 0
        for probe in probes(result, step: 5) {
            let encoded = result.texel(.normal, x: probe.x, y: probe.y)
            // Shade the right half (triangles 2 and 3) from the map baked on the left.
            guard let right = F.shade(low, at: probe.uv, encoded: encoded, skip: [0, 1]),
                  let left = F.shade(low, at: probe.uv, encoded: encoded, skip: [2, 3]) else { continue }
            worst = max(worst, F.degrees(right.normal, n(right.point.x, right.point.z)), F.degrees(left.normal, n(left.point.x, left.point.z)))
            checked += 1
        }
        XCTAssertGreaterThan(checked, 500)
        XCTAssertLessThan(worst, 1)
    }

    func testHardEdgedBoxFromRoundedBox() throws {
        let r: Float = 0.2
        let high = F.roundedBox(128, r: r), low = F.cube()
        let maps: [DetailBakeMap] = [.normal, .objectNormal, .position]
        let smooth = try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)],
                                         options: DetailBakeOptions(maps: maps, width: 192, height: 128, samples: 1))
        var split = DetailBakeOptions(maps: maps, width: 192, height: 128, samples: 1)
        split.hardEdges = true
        let hard = try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)], options: split)
        XCTAssertEqual(smooth.report.missedTexels, 0)
        XCTAssertGreaterThanOrEqual(hard.report.missedTexels, smooth.report.missedTexels)
        XCTAssertEqual(smooth.report.overlapTexels, 0)
        let bounds = try XCTUnwrap(smooth.report.positionBounds)
        var worst: Float = 0, chain: Float = 0, checked = 0
        for probe in probes(smooth, step: 3) where smooth.texel(.position, x: probe.x, y: probe.y) != .zero {
            guard let shaded = F.shade(low, at: probe.uv, encoded: smooth.texel(.normal, x: probe.x, y: probe.y)) else { continue }
            let p = bounds[0] + smooth.texel(.position, x: probe.x, y: probe.y) * (bounds[1] - bounds[0])
            let truth = F.roundedNormal(p, r: r)
            worst = max(worst, F.degrees(shaded.normal, truth))
            // What the renderers rebuild from the tangent map is the high normal the ray met.
            chain = max(chain, F.degrees(shaded.normal, smooth.texel(.objectNormal, x: probe.x, y: probe.y) * 2 - V3(repeating: 1)))
            checked += 1
        }
        XCTAssertGreaterThan(checked, 1000)
        XCTAssertLessThan(chain, 0.05)
        // The map turns the flat faces into the rounded ones within a degree and a half.
        XCTAssertLessThan(worst, 1.5)
        // Near the edges the stored normals lean by up to 45° toward the neighbouring face.
        var lean: Float = 0
        for probe in probes(smooth, step: 1) {
            let m = smooth.texel(.normal, x: probe.x, y: probe.y) * 2 - V3(repeating: 1)
            if smooth.texel(.position, x: probe.x, y: probe.y) != .zero { lean = max(lean, acosf(min(1, m.z)) * 180 / .pi) }
        }
        XCTAssertGreaterThan(lean, 40)
    }

    func testSameInputGivesTheSameBytes() throws {
        let high = F.sphere(segments: 96, rings: 48, radius: F.bumpRadius, normal: F.bumpNormal)
        let low = F.sphere(segments: 24, rings: 12)
        let options = DetailBakeOptions(maps: [.normal, .height, .occlusion, .curvature, .thickness], width: 128, height: 64, samples: 4, rays: 16)
        let a = try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)], options: options)
        let b = try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)], options: options)
        for map in options.maps {
            XCTAssertEqual(try a.png(map, bits: 16), try b.png(map, bits: 16), map.rawValue)
        }
    }

    func testScaleDoesNotChangeTheMaps() throws {
        let high = F.sphere(segments: 128, rings: 64, radius: F.bumpRadius, normal: F.bumpNormal)
        let low = F.sphere(segments: 24, rings: 12)
        func scaled(_ mesh: Mesh, _ k: Float) -> Mesh {
            Mesh(vertices: mesh.vertices.map { Vertex(position: $0.position * k, normal: $0.normal, uv: $0.uv) }, indices: mesh.indices)
        }
        let options = DetailBakeOptions(maps: [.normal, .height, .occlusion], width: 128, height: 64, samples: 1, rays: 16)
        let unit = try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)], options: options)
        for k: Float in [0.001, 1000] {
            let other = try DetailBake.bake(high: [DetailBakePart(mesh: scaled(high, k))], low: [DetailBakePart(mesh: scaled(low, k))],
                                            options: options)
            XCTAssertEqual(try XCTUnwrap(other.report.heightAmount) / k, try XCTUnwrap(unit.report.heightAmount), accuracy: 1e-4)
            var worst: Float = 0
            for y in 0..<64 { for x in 0..<128 { worst = max(worst, length(other.texel(.normal, x: x, y: y) - unit.texel(.normal, x: x, y: y))) } }
            XCTAssertLessThan(worst, 0.01, "scale \(k)")
        }
    }

    func testOcclusionCavityThicknessAndCurvatureReadTheShape() throws {
        // A floor with a tall thin wall standing on it, baked onto itself.
        let floor = F.grid(32)
        var wall: [Vertex] = []
        for (x, y) in [(Float(-0.6), Float(0)), (0.6, 0), (0.6, 0.8), (-0.6, 0.8)] {
            wall.append(Vertex(position: V3(x, y, 0.02), normal: V3(0, 0, 1), uv: .zero))
            wall.append(Vertex(position: V3(x, y, -0.02), normal: V3(0, 0, -1), uv: .zero))
        }
        let wallMesh = Mesh(vertices: wall, indices: [0, 2, 4, 0, 4, 6, 1, 5, 3, 1, 7, 5])
        let options = DetailBakeOptions(maps: [.occlusion, .cavity], width: 64, height: 64, samples: 1, cageDistance: 0.01, rays: 64,
                                        occlusionDistance: 1, cavityDistance: 0.05)
        let result = try DetailBake.bake(high: [DetailBakePart(mesh: floor), DetailBakePart(mesh: wallMesh)],
                                         low: [DetailBakePart(mesh: floor)], options: options)
        // v = (z + 1) / 2: the wall stands along v = 0.5. Next to it the sky is half hidden; far away it is open.
        let near = result.texel(.occlusion, x: 32, y: 32).x, far = result.texel(.occlusion, x: 32, y: 2).x
        XCTAssertLessThan(near, 0.75)
        XCTAssertGreaterThan(far, 0.97)
        XCTAssertGreaterThan(result.texel(.cavity, x: 32, y: 8).x, 0.99)
        XCTAssertLessThan(result.texel(.cavity, x: 32, y: 31).x, result.texel(.cavity, x: 32, y: 8).x)

        // Curvature of a sphere of radius 1 with curvatureRadius 0.5 reads 0.5 + 0.5 · 0.5 = 0.75.
        let ball = F.sphere(segments: 96, rings: 48), lowBall = F.sphere(segments: 32, rings: 16)
        var curved = DetailBakeOptions(maps: [.curvature, .thickness], width: 128, height: 64, samples: 1, rays: 64)
        curved.curvatureRadius = 0.5
        curved.thicknessDistance = 4
        let round = try DetailBake.bake(high: [DetailBakePart(mesh: ball)], low: [DetailBakePart(mesh: lowBall)], options: curved)
        XCTAssertEqual(round.texel(.curvature, x: 40, y: 32).x, 0.75, accuracy: 0.01)
        // Cosine-weighted chords through a unit ball average 4/3 m: a third of 4 m.
        XCTAssertEqual(round.texel(.thickness, x: 40, y: 32).x, 1.0 / 3, accuracy: 0.03)
    }

    func testMatchingKeepsAButtonOffTheShirtBehindIt() throws {
        // A shirt plane at y = 0 with a high bump, and a button disc floating 1 cm above it.
        let shirt = F.grid(64, height: { x, z in 0.01 * cosf(4 * x) }, normal: { _, _ in V3(0, 1, 0) })
        let button = F.grid(8, height: { _, _ in 0.012 }, normal: { _, _ in V3(0, 1, 0) })
        let buttonLow = F.grid(1, height: { _, _ in 0.01 })
        func part(_ mesh: Mesh, _ name: String) -> DetailBakePart { DetailBakePart(mesh: mesh, name: name) }
        var options = DetailBakeOptions(maps: [.height, .id], width: 64, height: 64, samples: 1, cageDistance: 0.05)
        // Unmatched, the shirt's low part sees the button 1 cm above and bakes its height.
        let mixed = try DetailBake.bake(high: [part(shirt, "shirt"), part(button, "button")], low: [part(F.grid(1), "shirt")], options: options)
        let amount = try XCTUnwrap(mixed.report.heightAmount)
        XCTAssertEqual((mixed.texel(.height, x: 32, y: 32).x - 0.5) * amount, 0.012, accuracy: 0.001)
        options.match = .name
        let matched = try DetailBake.bake(high: [part(shirt, "shirt"), part(button, "button")],
                                          low: [part(F.grid(1), "shirt"), part(buttonLow, "button")], options: options)
        XCTAssertEqual(matched.report.identities?.map(\.name), ["part 0 (shirt)", "part 1 (button)"])
        XCTAssertThrowsError(try DetailBake.bake(high: [part(shirt, "shirt")], low: [part(F.grid(1), "coat")], options: options)) { error in
            XCTAssertEqual("\(error)", "No high part is named coat, which low part 0 needs")
        }
        options.match = .number
        XCTAssertThrowsError(try DetailBake.bake(high: [part(shirt, "shirt")], low: [part(F.grid(1), "a"), part(buttonLow, "b")], options: options))
    }

    func testMarginFillsWithoutBleedingAndMissedTexelsAreFilled() throws {
        // Two charts side by side with a gap of 20 texels; each samples a different flat colour.
        var red = Material(), blue = Material()
        red.color = V3(1, 0, 0)
        blue.color = V3(0, 0, 1)
        func quad(_ x0: Float, _ x1: Float, u0: Float, u1: Float) -> Mesh {
            let v = [(x0, Float(-1), u0, Float(0.1)), (x1, -1, u1, 0.1), (x1, 1, u1, 0.9), (x0, 1, u0, 0.9)].map {
                Vertex(position: V3($0.0, 0, $0.1), normal: V3(0, 1, 0), uv: V2($0.2, $0.3))
            }
            return Mesh(vertices: v, indices: [0, 3, 2, 0, 2, 1])
        }
        let leftHigh = quad(-1, 0, u0: 0, u1: 0), rightHigh = quad(0, 1, u0: 0, u1: 0)
        let low = Mesh(vertices: quad(-1, 0, u0: 0.1, u1: 0.4).vertices + quad(0, 1, u0: 0.6, u1: 0.9).vertices,
                       indices: [0, 3, 2, 0, 2, 1, 4, 7, 6, 4, 6, 5])
        var options = DetailBakeOptions(maps: [.color], width: 100, height: 100, samples: 4, margin: 16, cageDistance: 0.1)
        let result = try DetailBake.bake(high: [DetailBakePart(mesh: leftHigh, material: red), DetailBakePart(mesh: rightHigh, material: blue)],
                                         low: [DetailBakePart(mesh: low)], options: options)
        XCTAssertEqual(result.texel(.color, x: 45, y: 50), V3(1, 0, 0))
        XCTAssertEqual(result.texel(.color, x: 54, y: 50), V3(0, 0, 1))
        XCTAssertEqual(result.texel(.color, x: 49, y: 50), V3(1, 0, 0))
        XCTAssertEqual(result.texel(.color, x: 50, y: 50), V3(0, 0, 1))
        XCTAssertEqual(result.texel(.color, x: 30, y: 5), V3(1, 0, 0))
        // Beyond a narrower margin the image stays empty: the left chart ends at texel 39.
        options.margin = 6
        let narrow = try DetailBake.bake(high: [DetailBakePart(mesh: leftHigh, material: red), DetailBakePart(mesh: rightHigh, material: blue)],
                                         low: [DetailBakePart(mesh: low)], options: options)
        XCTAssertEqual(narrow.texel(.color, x: 45, y: 50), V3(1, 0, 0))
        XCTAssertEqual(narrow.texel(.color, x: 47, y: 50), V3(0, 0, 0))
        XCTAssertEqual(narrow.texel(.color, x: 50, y: 99), V3(0, 0, 0))

        // A low quad wider than the high one misses at its far end, and those texels copy their neighbours.
        let wide = quad(-1, 2, u0: 0.1, u1: 0.9)
        let missed = try DetailBake.bake(high: [DetailBakePart(mesh: leftHigh, material: red)], low: [DetailBakePart(mesh: wide)],
                                         options: options)
        XCTAssertGreaterThan(missed.report.missed, 0.6)
        XCTAssertFalse(missed.report.missedRegions.isEmpty)
        XCTAssertGreaterThan(missed.report.missedRegions[0].low.x, 0.3)
        XCTAssertEqual(missed.texel(.color, x: 80, y: 50), V3(1, 0, 0))
    }

    func testAntialiasingAveragesOnlyCoveredSamples() throws {
        // A chart edge crossing texels diagonally keeps its colour at full strength.
        var white = Material()
        white.color = V3(repeating: 1)
        let high = F.grid(1)
        let low = Mesh(vertices: [V3(-1, 0, -1), V3(1, 0, -1), V3(-1, 0, 1)].map {
            Vertex(position: $0, normal: V3(0, 1, 0), uv: V2(($0.x + 1) / 2 * 0.93, ($0.z + 1) / 2 * 0.93))
        }, indices: [0, 2, 1])
        let result = try DetailBake.bake(high: [DetailBakePart(mesh: high, material: white)], low: [DetailBakePart(mesh: low)],
                                         options: DetailBakeOptions(maps: [.color], width: 64, height: 64, samples: 16, margin: 0, cageDistance: 0.1))
        for y in 0..<64 {
            for x in 0..<64 {
                let c = result.texel(.color, x: x, y: y)
                XCTAssertTrue(c == .zero || c == V3(repeating: 1), "\(x) \(y) \(c)")
            }
        }
        XCTAssertGreaterThan(result.report.coverage, 0.4)
    }

    func testTransfersAndPacking() throws {
        let pixels = (0..<16).map { i in V4(Float(i % 4) / 3, 0.5, 0.25, 1) }
        var material = Material(color: V3(1, 1, 1), metallic: 0.8, roughness: 0.6)
        material.albedo = try Texture2D(width: 4, height: 4, pixels: pixels)
        material.orm = try Texture2D(width: 1, height: 1, pixels: [V4(1, 0.5, 0.5, 1)])
        material.emission = V3(0.5, 0.25, 0)
        let result = try DetailBake.bake(high: [DetailBakePart(mesh: F.grid(4), material: material)], low: [DetailBakePart(mesh: F.grid(1))],
                                         options: DetailBakeOptions(maps: [.color, .roughness, .metallic, .emission, .orm, .id, .position],
                                                                    width: 64, height: 64, samples: 1, cageDistance: 0.1))
        XCTAssertEqual(result.texel(.roughness, x: 10, y: 10).x, 0.3, accuracy: 1e-5)
        XCTAssertEqual(result.texel(.metallic, x: 10, y: 10).x, 0.4, accuracy: 1e-5)
        XCTAssertEqual(result.texel(.orm, x: 10, y: 10), V3(1, 0.3, 0.4))
        XCTAssertEqual(result.texel(.emission, x: 10, y: 10), V3(0.5, 0.25, 0))
        XCTAssertEqual(result.texel(.color, x: 40, y: 40).y, 0.5, accuracy: 1e-5)
        XCTAssertEqual(result.report.identities?.count, 1)
        let png = try result.png(.id)
        let decoded = try Texture2D(data: png, sRGB: true)
        let reported = try XCTUnwrap(result.report.identities?.first?.color)
        let texel = decoded.levels[0][32 * 64 + 32]
        func code(_ c: Float) -> Int { Int(((c <= 0.0031308 ? 12.92 * c : 1.055 * powf(c, 1 / 2.4) - 0.055) * 255).rounded()) }
        XCTAssertEqual(SIMD3(code(texel.x), code(texel.y), code(texel.z)), reported)
        let p = result.texel(.position, x: 0, y: 0)
        XCTAssertEqual(p.x, 0.5 / 64, accuracy: 1e-4)
        XCTAssertEqual(p.z, 0.5 / 64, accuracy: 1e-4)
    }

    func testFilesRoundTrip() throws {
        let high = F.sphere(segments: 64, rings: 32, radius: F.bumpRadius, normal: F.bumpNormal), low = F.sphere(segments: 16, rings: 8)
        let result = try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)],
                                         options: DetailBakeOptions(maps: [.normal, .height], width: 64, height: 64, samples: 1))
        let deep = try Texture2D(data: result.png(.normal, bits: 16), sRGB: false)
        let height = try Texture2D(data: result.png(.height, bits: 16), sRGB: false)
        let exr = try Texture2D(data: result.exr(.height))
        for (x, y) in [(10, 30), (40, 20), (63, 63)] {
            let n = result.texel(.normal, x: x, y: y), d = deep.levels[0][y * 64 + x]
            XCTAssertEqual(length(V3(d.x, d.y, d.z) - n), 0, accuracy: 2e-5)
            XCTAssertEqual(height.levels[0][y * 64 + x].x, result.texel(.height, x: x, y: y).x, accuracy: 1e-5)
            XCTAssertEqual(exr.levels[0][y * 64 + x].x, result.texel(.height, x: x, y: y).x, accuracy: 1e-6)
        }
        let eight = try Texture2D(data: result.png(.normal), sRGB: false)
        XCTAssertEqual(eight.levels[0].width, 64)
    }

    func testExplicitCageAndRefusals() throws {
        let high = F.sphere(segments: 64, rings: 32, radius: F.bumpRadius, normal: F.bumpNormal), low = F.sphere(segments: 16, rings: 8)
        let cage = Mesh(vertices: low.vertices.map { Vertex(position: $0.position * 1.1, normal: $0.normal, uv: $0.uv) }, indices: low.indices)
        let options = DetailBakeOptions(maps: [.normal], width: 64, height: 64, samples: 1)
        let viaCage = try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)], options: options, cage: [cage])
        XCTAssertEqual(viaCage.report.missedTexels, 0)
        XCTAssertEqual(viaCage.report.cageOffsets[1], 0.1, accuracy: 1e-5)
        let outline = try DetailBake.cage(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)], options: options)
        XCTAssertEqual(outline.count, 1)
        XCTAssertEqual(outline[0].vertices.count, low.vertices.count)
        // The automatic cage encloses the bumps: every cage vertex lies beyond the high surface.
        for v in outline[0].vertices { XCTAssertGreaterThan(length(v.position), F.bumpRadius(normalized(v.position)) - 0.002) }
        XCTAssertThrowsError(try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)], options: options,
                                                 cage: [high]))
        func refuses(_ change: (inout DetailBakeOptions) -> Void, _ message: String) {
            var o = options
            change(&o)
            XCTAssertThrowsError(try o.validate()) { XCTAssertEqual("\($0)", message) }
        }
        refuses({ $0.width = 32 }, "Bake width and height must each be 64...8192 pixels, not 32 × 64")
        refuses({ $0.samples = 2 }, "samples must be 1, 4 or 16, not 2")
        refuses({ $0.maps = [] }, "Choose at least one map to bake")
        refuses({ $0.maps = [.normal, .normal] }, "Name each map once")
        refuses({ $0.rays = 0 }, "rays must be 1...1024, not 0")
        refuses({ $0.margin = 300 }, "margin must be 0...256 texels, not 300")
        refuses({ $0.cageDistance = -1 }, "cageDistance must be above 0 and at most 1000000 metres, not -1.0")
        XCTAssertThrowsError(try DetailBake.bake(high: [], low: [DetailBakePart(mesh: low)], options: options)) {
            XCTAssertEqual("\($0)", "Give at least one high part")
        }
        let empty = Mesh(vertices: [], indices: [])
        XCTAssertThrowsError(try DetailBake.bake(high: [DetailBakePart(mesh: empty)], low: [DetailBakePart(mesh: low)], options: options)) {
            XCTAssertEqual("\($0)", "The high model has no triangles")
        }
    }

    func testProgressReportsAndCancels() throws {
        let high = F.sphere(segments: 64, rings: 32), low = F.sphere(segments: 16, rings: 8)
        let options = DetailBakeOptions(maps: [.normal], width: 64, height: 64, samples: 1)
        XCTAssertThrowsError(try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)], options: options) { _ in false }) {
            XCTAssertEqual("\($0)", "The bake was cancelled")
        }
        let last = LockedValue(0.0)
        _ = try DetailBake.bake(high: [DetailBakePart(mesh: high)], low: [DetailBakePart(mesh: low)], options: options) { share in
            last.update { $0 = max($0, share) }
            return true
        }
        XCTAssertEqual(last.value, 1)
    }
}

/// A value shared with progress callbacks on other threads.
final class LockedValue<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.lock(); defer { lock.unlock() }; return stored }
    func update(_ change: (inout T) -> Void) { lock.lock(); change(&stored); lock.unlock() }
}
