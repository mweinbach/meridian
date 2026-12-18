import Foundation
import XCTest
@testable import Meridian

final class SoftwareTests: XCTestCase {
    private let camera = Camera(fovY: .pi / 2)
    private let red = V3(4, 0, 0), blue = V3(0, 0, 6)

    private func vertex(_ x: Float, _ y: Float, _ depth: Float, uv: V2 = .zero, normal: V3 = V3(0, 0, 1)) -> Vertex {
        Vertex(position: V3(x, y, -depth), normal: normal, uv: uv)
    }

    private func triangle(_ vertices: [Vertex], _ material: Material) -> Draw {
        Draw(mesh: Mesh(vertices: vertices, indices: [0, 1, 2]), material: material, offset: .zero)
    }

    /// A flat colour that lights nothing else, so a pixel is exactly its own.
    private func emissive(_ color: V3) -> Material {
        var material = Material(color: .zero, metallic: 1, emission: color)
        material.emissionLight = false
        return material
    }

    private func render(_ draws: [Draw], size: Int = 33, camera: Camera? = nil,
                        sun: V3 = V3(0, 0, 1), light: V3 = .zero, fog: Float = 0) throws -> HDRFrame {
        let scene = RenderScene(camera: camera ?? self.camera, draws: draws,
                                sunDirection: sun, sunColor: light, fogDensity: fog)
        return SoftwareRenderer().render(scene, settings: try RenderSettings(width: size, height: size))
    }

    func testBehindEyeTriangleClipsToNearFarAndBothSides() throws {
        // Depth = 2 + 2y. At the two depth limits, projected y is -1/2
        // and 1/4. All original vertices are outside the frustum.
        let draw = triangle([vertex(-20, -2, -2), vertex(20, -2, -2), vertex(0, 2, 6)], emissive(red))
        let frame = try render([draw], size: 32, camera: Camera(fovY: .pi / 2, near: 1, far: 4))
        for (i, pixel) in frame.pixels.enumerated() {
            XCTAssertEqual(pixel == red, (12..<24).contains(i / 32), "pixel \(i)")
        }
    }

    func testReciprocalDepthChoosesNearestSurfaceRegardlessOfOrder() throws {
        let slope = triangle([vertex(-1, -1, 1), vertex(1, -1, 1), vertex(0, 9, 9)], emissive(red))
        let flat = triangle([vertex(-3, -3, 3), vertex(3, -3, 3), vertex(0, 3, 3)], emissive(blue))
        for draws in [[slope, flat], [flat, slope]] {
            let pixels = try render(draws).pixels
            // Midway up the screen, the sloping triangle is at z=1.8, not 5.
            XCTAssertEqual(pixels[16 * 33 + 16], red)
            XCTAssertEqual(pixels[3 * 33 + 16], blue)
        }
    }

    func testClippedSharedEdgesAreWatertightAndOwnedOnceAcrossTiles() throws {
        let a = vertex(-3, -3, 2), b = vertex(3, -3, 2), c = vertex(3, 3, 2), d = vertex(-3, 3, 2)
        // Opposite winding, shared diagonal through sample centers.
        let lower = triangle([a, b, c], emissive(red)), upper = triangle([a, d, c], emissive(blue))
        let forward = try render([lower, upper], size: 67).pixels
        let reverse = try render([upper, lower], size: 67).pixels
        XCTAssertTrue(forward.allSatisfy { $0 == red || $0 == blue })
        XCTAssertTrue(forward.elementsEqual(reverse))
    }

    func testPerspectiveUVAndNormalAtUnequalDepths() throws {
        let image = try Texture2D(width: 4, height: 1, pixels: [
            V4(1, 0, 0, 1), V4(0, 1, 0, 1), V4(0, 0, 1, 1), V4(1, 1, 1, 1)
        ])
        let vertices = [vertex(-1, -1, 1), vertex(1, -1, 1),
                        vertex(0, 7, 7, uv: V2(1, 0), normal: V3(0, 1, 0))]
        let draw = triangle(vertices, Material(albedo: image))
        // At screen center the top vertex contributes 1/8, not 1/2. That
        // samples the first texel center and tilts the normal toward +Y.
        let normal = normalized(V3(0, 1, 7))
        var reference = vertices
        for i in reference.indices { reference[i].normal = normal }
        let expected = triangle(reference, Material(color: V3(1, 0, 0)))
        let center = 16 * 33 + 16
        let color = try render([draw]).pixels[center]
        let target = try render([expected]).pixels[center]
        XCTAssertLessThan(length(color - target), 0.0001)
    }

    func testMinificationUsesMipFootprint() throws {
        let stripes = try Texture2D(width: 2, height: 1, pixels: [V4(1, 0, 0, 1), V4(0, 1, 0, 1)])
        let vertices = [vertex(-1, -1, 1, uv: V2(0.25, 0)), vertex(1, -1, 1, uv: V2(128.25, 0)),
                        vertex(0, 1, 1, uv: V2(64.25, 0))]
        let textured = triangle(vertices, Material(albedo: stripes))
        let average = triangle(vertices, Material(color: V3(0.5, 0.5, 0)))
        let center = 16 * 33 + 16
        let color = try render([textured]).pixels[center]
        let target = try render([average]).pixels[center]
        XCTAssertLessThan(length(color - target), 0.0001)
    }

    func testMirroredNormalMapAndCollapsedUVs() throws {
        let map = try Texture2D(width: 1, height: 1, pixels: [V4(0.5, 1, 0.5, 1)])
        let material = Material(normalMap: map)
        let down = V3(0, -1, 0)
        let vertices = [vertex(-1, -1, 1, uv: V2(0, 1)), vertex(1, -1, 1, uv: V2(1, 1)),
                        vertex(0, 1, 1, uv: V2(0.5, 0))]
        let mapped = triangle(vertices, material)
        let reference = triangle(vertices.map { Vertex(position: $0.position, normal: down, uv: .zero) }, Material())
        let center = 16 * 33 + 16
        let color = try render([mapped], sun: down, light: V3(repeating: 4)).pixels[center]
        let expected = try render([reference], sun: down, light: V3(repeating: 4)).pixels[center]
        XCTAssertLessThan(length(color - expected), 0.0001)
        let collapsed = triangle(reference.mesh.vertices, material)
        let fallback = try render([collapsed], sun: down, light: V3(repeating: 4)).pixels[center]
        XCTAssertLessThan(length(fallback - expected), 0.0001)
    }

    func testSunAndAtmosphericAttenuationStayLinearAboveWhite() throws {
        let light = V3(repeating: 3), sun = V3(0, 0, -1)
        let verts = [vertex(-2, -2, 2), vertex(2, -2, 2), vertex(0, 2, 2)]
        let center = 16 * 33 + 16
        let sky = try render([], sun: sun, light: light).pixels[center]
        XCTAssertGreaterThan(sky.x, 1)
        // Fog mixes toward atmospheric haze (without the solar disc), matching Metal.
        let density = logf(2) / 2
        let inscatter = try render([triangle(verts, emissive(.zero))], sun: sun, light: light, fog: density).pixels[center]
        let fogged = try render([triangle(verts, emissive(red))], sun: sun, light: light, fog: density).pixels[center]
        XCTAssertLessThan(length(fogged - (inscatter + red / 2)), 0.0001)
    }

    func testSmoothMetalHighlightIsFiniteAndBrighterThanRoughMetal() throws {
        let vertices = [vertex(-1, -1, 1), vertex(1, -1, 1), vertex(0, 1, 1)]
        let smooth = triangle(vertices, Material(metallic: 1, roughness: 0))
        let rough = triangle(vertices, Material(metallic: 1, roughness: 1))
        let center = 16 * 33 + 16
        let light = V3(repeating: 1)
        let highlight = try render([smooth], light: light).pixels[center]
        let matte = try render([rough], light: light).pixels[center]
        XCTAssertTrue(highlight.x.isFinite)
        XCTAssertGreaterThan(highlight.x, 1)
        XCTAssertGreaterThan(highlight.x, matte.x)
    }

    func testCutoutPreservesGeometryBehindEitherDrawOrder() throws {
        let mask = try Texture2D(width: 2, height: 1, pixels: [V4(1, 1, 1, 0.25), V4(1, 1, 1, 0.75)])
        var material = emissive(red)
        material.albedo = mask
        material.alphaCutoff = 0.5
        let front = triangle([vertex(-2, -2, 2), vertex(2, -2, 2, uv: V2(1, 0)),
                              vertex(0, 2, 2, uv: V2(0.5, 0))], material)
        let back = triangle([vertex(-4, -4, 4), vertex(4, -4, 4), vertex(0, 4, 4)], emissive(blue))
        for order in [[front, back], [back, front]] {
            let image = try render(order)
            XCTAssertEqual(image.pixels[16 * 33 + 11], blue)
            XCTAssertEqual(image.pixels[16 * 33 + 21], red)
        }
    }

    func testPackedORMScalesMaterialAndOccludesOnlyIndirectLight() throws {
        let vertices = [vertex(-2, -2, 2), vertex(2, -2, 2), vertex(0, 2, 2)]
        let packed = try Texture2D(width: 1, height: 1, pixels: [V4(0, 0.5, 0.75, 1)])
        let material = Material(metallic: 0.8, roughness: 0.8, emission: red, orm: packed)
        let lit = triangle(vertices, material)
        let reference = triangle(vertices, Material(metallic: 0.6, roughness: 0.4, emission: red))
        let center = 16 * 33 + 16
        let light = V3(repeating: 1)
        XCTAssertEqual(try render([lit]).pixels[center], red)
        let actual = try render([lit], light: light).pixels[center] - red
        let expected = try render([reference], light: light).pixels[center] - render([reference]).pixels[center]
        XCTAssertGreaterThan(actual.x, 0)
        XCTAssertLessThan(length(actual - expected), 0.0001)
    }

    func testPointLightsUseWorldPositionAndFiniteRadiusAtLargeOrigins() throws {
        let draw = triangle([vertex(-2, -2, 2), vertex(2, -2, 2), vertex(0, 2, 2)], Material())
        let eye = D3(1e12, 3, -1e12)
        let settings = try RenderSettings(width: 1, height: 1)
        func pixel(_ lights: [PointLight]) -> V3 {
            let scene = RenderScene(camera: Camera(position: eye), draws: [draw], sunColor: .zero,
                                    fogDensity: 0, lights: lights)
            return SoftwareRenderer().render(scene, settings: settings).pixels[0]
        }
        let local = PointLight(position: eye + D3(0, 0, -1), color: V3(1, 0, 0), intensity: 8, radius: 2)
        let outside = PointLight(position: eye, color: V3(0, 0, 1), intensity: 100, radius: 2)
        let difference = pixel([local, outside]) - pixel([])
        XCTAssertGreaterThan(difference.x, 1)
        XCTAssertEqual(difference.y, 0)
        XCTAssertEqual(difference.z, 0)
    }

    func testOffscreenCasterAndItsAlphaAffectDirectionalShadows() throws {
        let receiver = triangle([vertex(-4, -4, 4), vertex(4, -4, 4), vertex(0, 4, 4)], Material())
        let mesh = Mesh(vertices: [vertex(-2, -2, 0), vertex(2, -2, 0), vertex(0, 2, 0)], indices: [0, 1, 2])
        // The sun ray from the receiver passes through (5.25, 0, 3), behind the eye.
        let offset = V3(5.25, 0, 3)
        let blocker = Draw(mesh: mesh, material: Material(), offset: offset)
        let alpha = try Texture2D(width: 1, height: 1, pixels: [V4(1, 1, 1, 0)])
        let hole = Draw(mesh: mesh, material: Material(albedo: alpha, alphaCutoff: 0.5), offset: offset)
        func brightness(_ draws: [Draw]) throws -> Float {
            try render(draws, sun: V3(0.6, 0, 0.8), light: V3(repeating: 5)).pixels[16 * 33 + 16].x
        }
        let open = try brightness([receiver])
        XCTAssertLessThan(try brightness([receiver, blocker]), open * 0.6)
        XCTAssertEqual(try brightness([receiver, hole]), open, accuracy: 0.0001)
    }

    private func lake(depth: Float, material: Material = Material(roughness: 0.12, kind: .water),
                      y: Float = -1) -> Draw {
        let vertices = [V2(-20, -0.1), V2(20, -0.1), V2(20, -25), V2(-20, -25)].map { p in
            Vertex(position: V3(p.x, y, p.y), normal: V3(0, depth, 0), uv: p / 48)
        }
        return Draw(mesh: Mesh(vertices: vertices, indices: [0, 1, 2, 2, 3, 0]), material: material, offset: .zero)
    }

    func testWaterReflectsMovingViewOfAboveWaterGeometryOnly() throws {
        let camera = Camera(position: D3(0, 1, 0), pitch: -atanf(0.25))
        let water = lake(depth: 4)
        let beacon = triangle([vertex(-4, -1, 10), vertex(4, -1, 10), vertex(0, 3, 10)], emissive(red))
        let submerged = triangle([vertex(-1, -1.9, 2), vertex(1, -1.9, 2), vertex(0, -1.1, 2)], emissive(blue))
        let settings = try RenderSettings(width: 97, height: 97)
        func image(_ draws: [Draw], time: Float = 0) -> HDRFrame {
            let scene = RenderScene(camera: camera, draws: draws, sunColor: .zero, fogDensity: 0,
                                    time: time, waterLevel: 0)
            return SoftwareRenderer().render(scene, settings: settings)
        }
        let reflection = image([water, beacon, submerged])
        let plain = image([water, beacon])
        let center = 48 * 97 + 48
        XCTAssertGreaterThan(reflection.pixels[center].x, image([water]).pixels[center].x + 0.3)
        // Matching Metal's `lake`, unmapped albedo defaults to white (blue lake
        // scatter ~0.34 rather than the old hardcoded teal), and lake water does
        // not reflect or read the submerged blue triangle below the surface.
        XCTAssertEqual(reflection.pixels[center].z, plain.pixels[center].z, accuracy: 0.001)
        let moved = image([water, beacon, submerged], time: 1.5)
        let change = (40...56).reduce(Float.zero) { sum, x in
            let i = 48 * 97 + x
            return sum + abs(moved.pixels[i].x - reflection.pixels[i].x)
        }
        XCTAssertGreaterThan(change, 0.1)
    }

    func testShallowBedTransmissionAndFoamUseSeparateWaterAndOpaqueDepths() throws {
        let eye = Camera(position: D3(0, 1, 0), pitch: -.pi / 4)
        let water = lake(depth: 5)
        let bed = lake(depth: 1, material: emissive(red), y: -1.9)
        let center = 16 * 33 + 16
        let deep = try render([water], camera: eye).pixels[center]
        let foam = try render([lake(depth: 0)], camera: eye).pixels[center]
        XCTAssertGreaterThan(foam.y, deep.y)
        // Matching Metal's `lake`, lakes render opaque and derive their shallow
        // gravel/caustics bed from `normal.y` bathymetry rather than reading
        // opaque geometry underneath; submerged meshes stay hidden in either order.
        let shallow = try render([lake(depth: 0.5)], camera: eye).pixels[center]
        XCTAssertGreaterThan(shallow.x, deep.x + 0.05)
        XCTAssertLessThan(shallow.z, deep.z - 0.05)
        let withBed = try render([water, bed], camera: eye).pixels[center]
        XCTAssertEqual(withBed, deep)
        XCTAssertEqual(try render([bed, water], camera: eye).pixels[center], deep)
    }
}
