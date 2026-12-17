import XCTest
@testable import Meridian

final class BrushStrokeTests: XCTestCase {
    func testDabsAreEvenAndDoNotDependOnReporting() throws {
        func point(_ t: Float) -> BrushSample { BrushSample(V3(t, 0.1 * t, 0), pressure: 1) }
        let stroke = BrushStroke(samples: [point(0), point(1)], radius: 0.1, spacing: 0.5)
        let dabs = try stroke.dabs()
        XCTAssertEqual(dabs.count, 21)
        for (a, b) in zip(dabs, dabs.dropFirst()) { XCTAssertEqual(length(b.position - a.position), 0.05, accuracy: 1e-5) }
        XCTAssertEqual(dabs[0].travel, .zero)
        XCTAssertEqual(length(dabs[5].travel), 0.05, accuracy: 1e-5)

        // Fed one at a time, however finely cut, the spacing stays and the first dab is immediate.
        var fine = BrushSampler(stroke), pieces: [BrushDab] = []
        XCTAssertEqual(fine.add(point(0)).count, 1)
        for i in 1...97 { pieces += fine.add(point(Float(i) / 97)) }
        XCTAssertEqual(pieces.count, 20)
        XCTAssertEqual(length(pieces[19].position - dabs[20].position), 0, accuracy: 1e-4)

        // Feeding the stroke's own samples live is exactly the whole stroke.
        var live = BrushSampler(stroke)
        XCTAssertEqual(stroke.samples.flatMap { live.add($0) }, dabs)
    }

    func testPressureScalesRadiusAndStrength() throws {
        let stroke = BrushStroke(samples: [BrushSample(.zero, pressure: 0.5)], radius: 1, strength: 0.8, pressureRadius: 1, pressureStrength: 0.5)
        let dab = try XCTUnwrap(stroke.dabs().first)
        XCTAssertEqual(dab.radius, 0.5, accuracy: 1e-6)
        XCTAssertEqual(dab.strength, 0.6, accuracy: 1e-6)
    }

    func testFalloffRunsFromOneToZero() {
        for falloff in BrushFalloff.allCases {
            XCTAssertEqual(falloff.weight(at: 0), 1, accuracy: 1e-6)
            XCTAssertEqual(falloff.weight(at: 1), 0)
            XCTAssertEqual(falloff.weight(at: 0.4, hardness: 0.5), 1, accuracy: 1e-6)
            for i in 1..<50 { XCTAssertLessThanOrEqual(falloff.weight(at: Float(i + 1) / 50), falloff.weight(at: Float(i) / 50)) }
        }
    }

    func testSymmetryCopies() throws {
        let mirror = BrushSymmetry(mirror: ["x", "z"], pivot: V3(1, 0, 0)).copies
        XCTAssertEqual(mirror.map { $0.point(V3(3, 2, 5)) }, [V3(3, 2, 5), V3(-1, 2, 5), V3(3, 2, -5), V3(-1, 2, -5)])
        XCTAssertEqual(mirror.map(\.reflected), [false, true, true, false])
        let radial = BrushSymmetry(radial: 4, axis: "y").copies.map { $0.point(V3(1, 2, 0)) }
        XCTAssertEqual(radial.count, 4)
        XCTAssertEqual(length(radial[1] - V3(0, 2, -1)), 0, accuracy: 1e-6)
        XCTAssertEqual(length(radial[2] - V3(-1, 2, 0)), 0, accuracy: 1e-6)
        XCTAssertThrowsError(try BrushSymmetry(mirror: ["x", "x"]).validate())
    }

    func testStrokeRoundTripsAndRefusesUnknownFields() throws {
        let stroke = BrushStroke(samples: [BrushSample(V3(1, 2, 3), normal: V3(0, 1, 0), pressure: 0.25)], radius: 0.2, falloff: .sharp,
                                 symmetry: BrushSymmetry(mirror: ["x"]))
        XCTAssertEqual(try JSONDecoder().decode(BrushStroke.self, from: JSONEncoder().encode(stroke)), stroke)
        XCTAssertThrowsError(try JSONDecoder().decode(BrushStroke.self, from: Data(#"{"radius":1,"size":2}"#.utf8)))
        XCTAssertThrowsError(try BrushStroke(radius: 0).validate())
        XCTAssertThrowsError(try BrushStroke(samples: [BrushSample(V3(.nan, 0, 0))], radius: 1).validate())
    }
}

final class SurfaceTreeTests: XCTestCase {
    private struct Source {
        var state: UInt64
        mutating func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(state >> 40) / Float(1 << 24)
        }
        mutating func point(_ scale: Float = 1) -> V3 { (V3(next(), next(), next()) * 2 - 1) * scale }
    }

    func testMatchesBruteForce() throws {
        let mesh = try ShapeRecipe(kind: "torus", radius: 0.6, thickness: 0.25, segments: 24).build()
        let surface = SurfaceTree(mesh)
        func corners(_ t: Int) -> (V3, V3, V3) {
            let i = surface.triangles[t]
            return (surface.positions[Int(i.x)], surface.positions[Int(i.y)], surface.positions[Int(i.z)])
        }
        var random = Source(state: 7), hits = 0
        for _ in 0..<400 {
            let p = random.point()
            var best = Float.infinity, found = -1
            for t in surface.triangles.indices {
                let (a, b, c) = corners(t), d = TriangleGrid.closest(p, a, b, c).distance
                if d < best { (best, found) = (d, t) }
            }
            let near = try XCTUnwrap(surface.closest(to: p))
            XCTAssertEqual(near.triangle, found)
            XCTAssertEqual(near.distance, best)
            XCTAssertNil(surface.closest(to: p, within: best * 0.99))
            let within = surface.triangles.indices.filter { t in
                let (a, b, c) = corners(t)
                return TriangleGrid.closest(p, a, b, c).distance <= 0.2
            }
            XCTAssertEqual(surface.triangles(within: 0.2, of: p), within)

            let origin = random.point(2), direction = normalized(random.point() * 0.4 - origin)
            let ray = TriangleRay(origin, normalized(direction))
            var first = Float.infinity, struck = -1
            for t in surface.triangles.indices {
                let (a, b, c) = corners(t)
                if let (d, _) = ray.intersect(a, b, c, 0, .greatestFiniteMagnitude), d < first { (first, struck) = (d, t) }
            }
            let hit = surface.raycast(from: origin, direction: direction)
            XCTAssertEqual(hit?.triangle ?? -1, struck)
            if let hit {
                hits += 1
                XCTAssertEqual(hit.distance, first)
                XCTAssertTrue(surface.blocks(from: origin, to: hit.position + direction * 0.01))
                XCTAssertFalse(surface.blocks(from: origin, to: hit.position))
            }
        }
        XCTAssertGreaterThan(hits, 60)
    }

    func testPolygonTrianglesNameTheirFace() throws {
        let box = try PolyMesh(Mesh.cube()), surface = SurfaceTree(box)
        XCTAssertEqual(surface.triangles.count, 12)
        XCTAssertEqual(Set(surface.faces).count, 6)
        let hit = try XCTUnwrap(surface.raycast(from: V3(0.1, 5, 0.1), direction: V3(0, -1, 0)))
        XCTAssertEqual(hit.normal, V3(0, 1, 0))
        XCTAssertEqual(box.faceNormal(Int(surface.faces[hit.triangle])), V3(0, 1, 0))
        XCTAssertNil(surface.raycast(from: .zero, direction: V3(0, 1, 0), frontOnly: true))
        XCTAssertNotNil(surface.raycast(from: .zero, direction: V3(0, 1, 0)))
        XCTAssertNil(SurfaceTree(positions: [], triangles: []).closest(to: .zero))
    }

    func testAPictureCanBePointedAt() throws {
        let sphere = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 96).build(), surface = SurfaceTree(sphere)
        for (yaw, pitch, zoom, width) in [(Float(0.26), Float(-0.065), Float(1), 640), (2.1, 0.7, 3, 960), (-1.2, -1.1, 0.5, 400)] {
            let view = InspectionView(framing: V3(repeating: -0.5), V3(repeating: 0.5), yaw: yaw, pitch: pitch, zoom: zoom, width: width, height: 640)
            try view.validate()
            let middle = view.ray(through: V2(0.5, 0.5))
            let hit = try XCTUnwrap(surface.raycast(from: middle.origin, direction: middle.direction))
            XCTAssertEqual(length(hit.position + view.camera.forward * 0.5), 0, accuracy: 2e-3)
            let place = try XCTUnwrap(view.project(hit.position))
            XCTAssertEqual(place.uv.x, 0.5, accuracy: 1e-5)
            let side = view.ray(through: V2(0.56, 0.41)), other = try XCTUnwrap(view.project(side.origin + side.direction * 2))
            XCTAssertEqual(other.uv.x, 0.56, accuracy: 1e-5)
            XCTAssertEqual(other.uv.y, 0.41, accuracy: 1e-5)
        }
    }

    func testPathsLieOnTheSurface() throws {
        let surface = SurfaceTree(try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 128).build())
        let view = InspectionView(framing: V3(repeating: -0.5), V3(repeating: 0.5))
        let drawn = try BrushPath(pixels: [V2(0.4, 0.5), V2(0.5, 0.4), V2(0.6, 0.5)], view: view, pressure: [0, 1, 0], curved: true)
            .samples(on: surface, step: 0.01)
        XCTAssertEqual(drawn.count, 1)
        for (a, b) in zip(drawn[0], drawn[0].dropFirst()) { XCTAssertLessThan(length(a.position - b.position), 0.03) }
        XCTAssertTrue(drawn[0].allSatisfy { abs(length($0.position) - 0.5) < 2e-3 })
        XCTAssertEqual(drawn[0].map(\.pressure).max(), 1)
        // A path across the background is two strokes; one that never meets the object is refused.
        let split = try BrushPath(pixels: [V2(0.5, 0.5), V2(0.5, -1), V2(0.52, 0.5)], view: view).samples(on: surface, step: 0.02)
        XCTAssertEqual(split.count, 2)
        XCTAssertThrowsError(try BrushPath(pixels: [V2(0, 0)], view: view).samples(on: surface, step: 0.02))
        XCTAssertThrowsError(try BrushPath(pixels: [V2(0.5, 0.5)]).samples(on: surface, step: 0.02))
        let points = try BrushPath(points: [V3(0, 1, 0), V3(1, 0, 0)]).samples(on: surface, step: 0.05)
        XCTAssertEqual(points[0].count, 30, accuracy: 3)
        XCTAssertTrue(points[0].allSatisfy { abs(length($0.position) - 0.5) < 2e-3 })
    }
}
