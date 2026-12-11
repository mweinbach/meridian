import XCTest
import Foundation
@testable import Meridian

final class WorkshopTests: XCTestCase {
    func testSweepCarriesNormalsAndArcLengthUVsAcrossBendsAndSeams() throws {
        let path = [V3(0, 0, 0), V3(0, 2, 0), V3(1, 2, 0)]
        let mesh = try ShapeRecipe(kind: "sweep", segments: 8, spine: path, radii: [0.2, 0.18, 0.12]).build()
        XCTAssertEqual(mesh.indices.count / 3, 48)
        XCTAssertEqual(mesh.vertices[9].uv.y, 2.0 / 3, accuracy: 1e-5)
        XCTAssertEqual(mesh.vertices[0].position, mesh.vertices[8].position)
        XCTAssertEqual(length(mesh.vertices[18].position - path.last!), 0.12, accuracy: 1e-5)
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let v = mesh.indices[i..<(i + 3)].map { mesh.vertices[Int($0)] }
            let n = cross(v[1].position - v[0].position, v[2].position - v[0].position)
            XCTAssertGreaterThan(dot(n, v[0].normal + v[1].normal + v[2].normal), 0)
        }
        let loop = [V3.zero, V3(0, 1, 0), V3(0.5, 1.6, 1), V3(1, 0.5, 0.4), V3(1, 0, 0), .zero]
        let closed = try ShapeRecipe(kind: "sweep", radius: 0.04, segments: 6, spine: loop).build()
        XCTAssertEqual(closed.vertices.count, 42)
        XCTAssertEqual(closed.indices.count / 3, 60)
        for i in 0...6 {
            XCTAssertEqual(closed.vertices[i].position, closed.vertices[35 + i].position)
            XCTAssertEqual(closed.vertices[i].normal, closed.vertices[35 + i].normal)
        }
    }

    func testSweepRejectsCollapsedSegmentsReversalsAndMismatchedTapers() {
        let a = V3.zero, b = V3(1, 0, 0)
        for path in [[a], [a, a, b], [a, b, a, b]] {
            XCTAssertThrowsError(try ShapeRecipe(kind: "sweep", spine: path).build())
        }
        XCTAssertThrowsError(try ShapeRecipe(kind: "sweep", spine: [a, b], radii: [0.5]).build())
        XCTAssertThrowsError(try ShapeRecipe(kind: "sweep", spine: [a, b], radii: [0.5, -1]).build())
    }

    func testGeneratedChannelsRepeatAndRespectDataColorSpace() throws {
        for pattern in MaterialRecipe.Pattern.allCases {
            let recipe = MaterialRecipe(pattern: pattern, size: 64, seed: 56)
            let p = recipe.texel(0.1875, 0.25), q = recipe.texel(1.1875, -0.75)
            if pattern == .iris {
                XCTAssertLessThan(length(recipe.texel(0.5, 0.5).base), 0.01)
                XCTAssertGreaterThan(length(recipe.texel(0.79, 0.5).base), 0.1)
            } else {
                XCTAssertEqual(p.height, q.height, accuracy: 0.0001, pattern.rawValue)
                XCTAssertLessThan(length(p.base - q.base), 0.0001, pattern.rawValue)
            }
            let images = try recipe.generate()
            let normal = try Texture2D(data: images.normal, sRGB: false).levels[0]
            XCTAssertEqual(normal.width, 64)
            for p in normal.pixels.prefix(100) {
                XCTAssertEqual(length(V3(p.x, p.y, p.z) * 2 - 1), 1, accuracy: 0.008)
            }
            XCTAssertEqual(try Texture2D(data: images.orm, sRGB: false).levels[0].height, 64)
        }
        let surface = MaterialRecipe(pattern: .paintedSteel, size: 64, seed: 99)
        XCTAssertEqual(try surface.generate().color, try surface.generate().color)
        XCTAssertThrowsError(try MaterialRecipe(pattern: .leather, size: 8193).generate())
    }

    func testUVBakeTracesOcclusionAndPacksLinearChannels() throws {
        let plane = try ShapeRecipe(kind: "plane", segments: 6).build()
        let roof = try plane.transformed(translation: V3(0, 0.03, 0))
        let mesh = try Mesh.merged([plane, roof])
        let source = try Texture2D(width: 1, height: 1, pixels: [V4(0.25, 0.5, 1, 1)])
        let map = try mesh.bakeORM(size: 64, rays: 64, distance: 0.3, roughness: 0.8, floorRoughness: 0.4,
                                   metallic: 0.37, roughnessMap: source)
        let middle = try Texture2D(data: map, sRGB: false).sample(V2(0.5, 0.5), lod: 0)
        XCTAssertLessThan(middle.x, 0.1)
        XCTAssertEqual(middle.y, 0.5, accuracy: 0.003)
        XCTAssertEqual(middle.z, 0.37, accuracy: 0.003)
        let clear = try Texture2D(data: plane.bakeORM(size: 64), sRGB: false)
        XCTAssertEqual(clear.sample(V2(0.5, 0.5), lod: 0).x, 1)
    }

    func testRGBA8ExportPreservesAlphaAndSplitsLongRows() throws {
        let pixels = Array(repeating: V4(0.1, 0.2, 0.3, 0.25), count: 16384)
        let texture = try Texture2D(width: pixels.count, height: 1, pixels: pixels)
        let result = try Texture2D(data: texture.png()).levels[0]
        XCTAssertEqual(result.width, pixels.count)
        XCTAssertEqual(result.pixels[16383].w, 0.25, accuracy: 0.002)
        XCTAssertEqual(result.pixels[0].x, 0.1, accuracy: 0.003)
    }
}
