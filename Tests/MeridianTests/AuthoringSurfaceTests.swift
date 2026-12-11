import Foundation
import XCTest
@testable import Meridian

final class AuthoringSurfaceTests: XCTestCase {
    private typealias Layer = TexturePainting.Layer
    private let red = V3(1, 0, 0), blue = V3(0, 0, 1)
    private let unit = [V2.zero, V2(1, 1)]

    private func paint(_ layers: [Layer], width: Int = 1, height: Int = 1) throws -> [V4] {
        let painting = TexturePainting(width: width, height: height, layers: layers)
        let recipe = try JSONDecoder().decode(TexturePainting.self, from: JSONEncoder().encode(painting))
        return try Texture2D(data: recipe.png()).levels[0].pixels
    }

    func testPaintCompositesLinearLightAndErasesWithoutTinting() throws {
        let pixel = try paint([
            Layer(shape: .rectangle, points: unit, color: red, opacity: 0.5),
            Layer(shape: .rectangle, points: unit, color: blue, opacity: 0.5),
            Layer(shape: .rectangle, points: unit, opacity: 0.5, erase: true)
        ])[0]
        XCTAssertEqual(pixel.x, 1.0 / 3, accuracy: 0.004)
        XCTAssertEqual(pixel.z, 2.0 / 3, accuracy: 0.004)
        XCTAssertEqual(pixel.w, 0.375, accuracy: 0.002)
    }

    func testPaintResolvesComplementaryAndErasedSubpixelCoverage() throws {
        let left = Layer(shape: .rectangle, points: [.zero, V2(0.5, 1)], color: red)
        let right = Layer(shape: .rectangle, points: [V2(0.5, 0), V2(1, 1)], color: blue)
        let split = try paint([left, right])[0]
        XCTAssertEqual(split.w, 1)
        XCTAssertEqual(split.x, 0.5, accuracy: 0.004)
        XCTAssertEqual(split.z, 0.5, accuracy: 0.004)
        XCTAssertEqual(try paint([left, right]), try paint([right, left]))
        var eraser = left
        eraser.erase = true
        XCTAssertEqual(try paint([left, eraser])[0], .zero)
    }

    func testPaintClipsShapesAndSizesStrokesFromTheShortAxis() throws {
        let pixels = try paint([
            Layer(shape: .ellipse, points: [V2(0.5, 0.5), .zero], color: red),
            Layer(shape: .polygon, points: [V2(0.5, 0), V2(1, 0), V2(1, 0.5)], color: blue),
            Layer(shape: .line, points: [V2(0.5, 0.625), V2(1.2, 0.625)], width: 0.25),
            Layer(shape: .rectangle, points: [V2(-1, 0.75), V2(0.25, 2)], color: red)
        ], width: 8, height: 4)
        XCTAssertEqual(pixels[1], V4(red, 1))
        XCTAssertEqual(pixels[7], V4(blue, 1))
        XCTAssertEqual(pixels[8 + 4], .zero)
        XCTAssertEqual(pixels[16 + 6], V4(repeating: 1))
        XCTAssertEqual(pixels[24 + 6], .zero)
        XCTAssertEqual(pixels[24], V4(red, 1))
    }

    func testPaintRejectsInvalidLayersAndWorkLimits() {
        let valid = Layer(shape: .rectangle, points: unit)
        let invalid: [Layer] = [
            Layer(shape: .polygon, points: unit),
            Layer(shape: .ellipse, points: unit + [.zero]),
            Layer(shape: .line, points: unit, width: 0),
            Layer(shape: .line, points: [.zero, V2(.nan, 0)]),
            Layer(shape: .rectangle, points: unit, color: V3(-1, 0, 0)),
            Layer(shape: .rectangle, points: unit, opacity: 1.1),
            Layer(shape: .polygon, points: Array(repeating: .zero, count: 32_769))
        ]
        for layer in invalid {
            XCTAssertThrowsError(try TexturePainting(width: 1, height: 1, layers: [layer]).png())
        }
        XCTAssertThrowsError(try TexturePainting(width: 0, height: 1, layers: [valid]).png())
        XCTAssertThrowsError(try TexturePainting(width: 1, height: 8193, layers: [valid]).png())
        XCTAssertThrowsError(try TexturePainting(width: 1, height: 1, layers: []).png())
        XCTAssertThrowsError(try TexturePainting(width: 1, height: 1, layers: Array(repeating: valid, count: 2049)).png())
    }

    func testOilZonesPackSignedAnisotropicCoverageWithoutChangingRoughness() throws {
        let plane = try ShapeRecipe(kind: "plane", segments: 4).build()
        var pixels = Array(repeating: V4(0.25, 1, 0, 1), count: 64)
        pixels[24].x = 0.75
        let source = try Texture2D(width: 64, height: 1, pixels: pixels)
        let zones = [
            SurfaceZone(center: V2(24.5, 8.5) / 64, spread: V2(4, 2) / 64, weight: 0.8),
            SurfaceZone(center: V2(52.5, 48.5) / 64, spread: V2(1, 1) / 64, weight: -0.8)
        ]
        let data = try plane.bakeORM(size: 64, occlusion: 0, roughness: 0.8, floorRoughness: 0.2,
                                     roughnessMap: source, oilBase: 0.35, oilZones: zones)
        let baked = try Texture2D(data: data, sRGB: false).levels[0].pixels
        func at(_ x: Int, _ y: Int) -> V4 { baked[y * 64 + x] }
        XCTAssertEqual(at(24, 8).x, 1)
        XCTAssertEqual(at(24, 8).y, 0.65, accuracy: 0.002)
        XCTAssertEqual(at(28, 8).y, 0.35, accuracy: 0.002)
        XCTAssertEqual(at(24, 8).z, 1)
        XCTAssertEqual(at(52, 48).z, 0)
        XCTAssertEqual(at(0, 63).z, 0.35, accuracy: 0.002)
        XCTAssertEqual(at(28, 8).z, 0.35 + 0.8 * expf(-0.5), accuracy: 0.002)
        XCTAssertEqual(at(28, 8).z, at(24, 10).z)
    }

    func testRoughnessMinificationTreatsBothMapAxesEqually() throws {
        let plane = try ShapeRecipe(kind: "plane", segments: 4).build()
        let stripes = (0..<256).map { V4($0 % 4 == 0 || $0 % 4 == 3 ? 1 : 0, 0, 0, 1) }
        for (width, height) in [(256, 1), (1, 256)] {
            let source = try Texture2D(width: width, height: height, pixels: stripes)
            let data = try plane.bakeORM(size: 64, occlusion: 0, roughness: 1, roughnessMap: source)
            let baked = try Texture2D(data: data, sRGB: false)
            XCTAssertEqual(baked.levels[0].pixels[0].y, 0.5, accuracy: 0.002, "\(width) × \(height)")
        }
    }

    func testOcclusionHonorsRayDistanceStrengthAndFourTexelChartGutters() throws {
        let plane = try ShapeRecipe(kind: "plane", segments: 4).build()
        let chart = plane.vertices.map { Vertex(position: $0.position, normal: $0.normal, uv: 0.25 + $0.uv * 0.5) }
        // A large, uncharted ceiling blocks every ray that reaches its height.
        let ceiling = plane.vertices.map {
            Vertex(position: $0.position * 8 + V3(0, 0.03, 0), normal: $0.normal, uv: .zero)
        }
        let mesh = try Mesh.merged([Mesh(vertices: chart, indices: plane.indices),
                                    Mesh(vertices: ceiling, indices: plane.indices)])
        func row(_ distance: Float) throws -> [Float] {
            let data = try mesh.bakeORM(size: 64, rays: 16, distance: distance, occlusion: 0.75)
            let pixels = try Texture2D(data: data, sRGB: false).levels[0].pixels
            return pixels[(32 * 64)..<(33 * 64)].map(\.x)
        }
        XCTAssertTrue(try row(0.01).allSatisfy { $0 == 1 })
        let blocked = try row(0.5)
        for x in blocked.indices {
            XCTAssertEqual(blocked[x], (12...51).contains(x) ? 0.25 : 1, accuracy: 0.002, "column \(x)")
        }
    }

    func testBakeRejectsMissingChartsBadFinishAndCompetingBlueChannels() throws {
        let plane = try ShapeRecipe(kind: "plane", segments: 4).build()
        let zone = SurfaceZone(center: V2(0.5, 0.5), spread: V2(0.2, 0.1), weight: 0.4)
        XCTAssertThrowsError(try plane.bakeORM(size: 63))
        XCTAssertThrowsError(try plane.bakeORM(size: 64, rays: 0))
        XCTAssertThrowsError(try plane.bakeORM(size: 64, distance: .infinity))
        XCTAssertThrowsError(try plane.bakeORM(size: 64, roughness: 0.2, floorRoughness: 0.3))
        XCTAssertThrowsError(try plane.bakeORM(size: 64, metallic: 0.1, oilBase: 0.3))
        XCTAssertThrowsError(try plane.bakeORM(size: 64, metallic: 0.1, oilZones: [zone]))
        XCTAssertThrowsError(try plane.bakeORM(size: 64, oilZones: Array(repeating: zone, count: 65)))
        for invalid in [SurfaceZone(center: .zero, spread: .zero, weight: 0.5),
                        SurfaceZone(center: V2(0, 2), spread: zone.spread, weight: 0.5),
                        SurfaceZone(center: .zero, spread: zone.spread, weight: .nan)] {
            XCTAssertThrowsError(try plane.bakeORM(size: 64, oilZones: [invalid]))
        }
        for uv in [V2.zero, V2(0, -0.1), V2(.nan, 0)] {
            let vertices = plane.vertices.map { Vertex(position: $0.position, normal: $0.normal, uv: uv) }
            let mesh = Mesh(vertices: vertices, indices: plane.indices)
            XCTAssertThrowsError(try mesh.bakeORM(size: 64, occlusion: 0))
        }
    }

    func testHairAtlasProtectsEachGutterAndTapersTowardTheTop() throws {
        let data = try HairGroom.atlasPNG(size: 512, seed: .max, color: V3(0, 0.25, 0))
        let pixels = try Texture2D(data: data).levels[0].pixels
        XCTAssertEqual(pixels[0].y, 0.25 * 0.57, accuracy: 0.003)
        XCTAssertTrue(pixels.allSatisfy { $0.x == 0 && $0.z == 0 })
        for column in 0..<8 {
            XCTAssertTrue((0..<512).allSatisfy { y in
                let i = y * 512 + 64 * column
                return pixels[i].w == 0 && pixels[i + 63].w == 0
            }, "column \(column)")
            func coverage(_ rows: Range<Int>) -> Float {
                rows.reduce(0) { sum, y in
                    let i = y * 512 + 64 * column
                    return sum + pixels[i..<(i + 64)].reduce(0) { $0 + $1.w }
                }
            }
            XCTAssertGreaterThan(coverage(496..<512), coverage(0..<16) * 3, "column \(column)")
        }
        for pigment in [V3(-0.1, 0, 0), V3(0, 1.1, 0), V3(0, 0, .nan)] {
            XCTAssertThrowsError(try HairGroom.atlasPNG(size: 512, color: pigment))
        }
    }
}
