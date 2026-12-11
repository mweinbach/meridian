#if canImport(MetalKit)
import MetalKit
import XCTest
@testable import Meridian

final class MetalTests: XCTestCase {
    @MainActor func testOcclusionIgnoresDepthQuantizationButKeepsTheContactShadow() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let settings = try RenderSettings(width:480,height:264)
        let white = Material(color:.zero,emission:V3(repeating:0.55))
        let panel = Draw(mesh:.cube(),material:white,offset:V3(0,0,-4.61),scale:V3(2,2,0.02),yaw:0.264)
        let lip = Draw(mesh:.cube(),material:white,offset:V3(0.09,0,-4.55),scale:V3(0.18,2,0.016))
        for backend in [AppleRenderer.Backend.classic,.automatic] {
            let renderer = try AppleRenderer(backend:backend)
            for angle: Float in [0.065,0.188] {
                let camera = Camera(fovY:angle,near:0.02,far:300)
                func capture(_ draws: [Draw], _ amount: Float) throws -> HDRFrame {
                    var s = RenderScene(camera:camera,draws:draws,sunColor:.zero,fogDensity:0)
                    s.effects = SceneEffects(occlusion:amount,vignette:0,bloom:false)
                    return try renderer.render(s,settings:settings)
                }
                let clear = try capture([panel],0)
                let flat = try capture([panel],1)
                let step = try capture([panel,lip],1)
                var falseShadow: Float = 0, contact: Float = 0
                // Look at the panel to the left of the raised lip. Each
                // pixel spans less depth than an RGBA16F quantization step.
                for y in 50..<214 {
                    for x in 104..<237 {
                        let i = y*settings.width+x
                        falseShadow = max(falseShadow,abs(clear.pixels[i].y-flat.pixels[i].y))
                        contact = max(contact,flat.pixels[i].y-step.pixels[i].y)
                    }
                }
                XCTAssertLessThan(falseShadow,0.001)
                XCTAssertGreaterThan(contact,0.055)
            }
        }
    }

    private func renderer() throws -> MetalRenderer {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        return try MetalRenderer()
    }

    func testRepeatedCapturesOwnTheirPixelsAcrossFilterAndSizeChanges() throws {
        let renderer = try renderer()
        let mesh = triangle()
        func capture(_ color: V3, width: Int = 65, filtered: Bool = true) throws -> HDRFrame {
            let panel = Draw(mesh: mesh, material: Material(color: .zero, emission: color), offset: V3(0, 0, -1))
            let scene = RenderScene(camera: Camera(), draws: [panel], sunColor: .zero, fogDensity: 0,
                                    waterLevel: filtered ? -1 : nil)
            return try renderer.render(scene, settings: RenderSettings(width: width, height: 37))
        }
        let red = try capture(V3(1, 0, 0))
        let first = red.pixels.map { $0 }
        let green = try capture(V3(0, 1, 0))
        let second = green.pixels.map { $0 }
        let blue = try capture(V3(0, 0, 1), filtered: false)
        let third = blue.pixels.map { $0 }
        _ = try capture(V3(0, 1, 0), width: 41)
        let center = red.pixels.count / 2
        XCTAssertEqual(red.pixels, first)
        XCTAssertEqual(green.pixels, second)
        XCTAssertEqual(blue.pixels, third)
        // The dielectric also reflects a small amount of skylight.
        for (i, frame) in [red, green, blue].enumerated() {
            let color = frame.pixels[center]
            XCTAssertGreaterThan(color[i], 0.99)
            XCTAssertLessThan(color.sum() - color[i], 0.03)
        }
    }

    private func triangle(uvScale: V2 = V2(repeating: 1)) -> Mesh {
        let points = [V3(-2, -2, 0), V3(2, -2, 0), V3(0, 2, 0)]
        let vertices = points.map { point in
            Vertex(position: point, normal: V3(0, 0, 1),
                   uv: V2(point.x, point.y) * uvScale + V2(0.0625, 0.125))
        }
        return Mesh(vertices: vertices, indices: [0, 1, 2])
    }

    func testAnimatedVerticesShareImmutableGPUIndicesUntilEviction() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let rest = triangle()
        var points = rest.vertices
        points[0].position.x += 0.25
        let posed = Mesh(deforming: rest, vertices: points)
        var cache = MetalGeometryCache()
        let first = try cache.resource(for: rest, device: device)
        cache.endFrame()
        let second = try cache.resource(for: posed, device: device)
        XCTAssertTrue(first.indices === second.indices)
        XCTAssertFalse(first.vertices === second.vertices)
        cache.endFrame()
        cache.endFrame()
        let reloaded = try cache.resource(for: rest, device: device)
        XCTAssertFalse(reloaded.indices === first.indices)
    }

    func testPosesReuseOnlyTheirOwnCompletedSubmissionSlot() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let rest = triangle()
        func pose(_ x: Float) -> Mesh {
            var vertices = rest.vertices
            vertices[0].position.x = x
            return Mesh(deforming: rest, vertices: vertices)
        }
        func x(_ m: MetalMesh) -> Float { m.vertices.contents().load(as: Vertex.self).position.x }
        var cache = MetalGeometryCache()
        let slot = MetalPoseBuffers(), other = MetalPoseBuffers()
        let original = try cache.resource(for: rest, device: device, poses: slot)
        slot.endFrame()
        cache.endFrame()
        let a = pose(1), b = pose(2)
        let one = try cache.resource(for: a, device: device, poses: slot)
        let two = try cache.resource(for: b, device: device, poses: slot)
        XCTAssertTrue(one.indices === two.indices)
        XCTAssertFalse(one.vertices === two.vertices)
        XCTAssertFalse(one.vertices === original.vertices)
        XCTAssertTrue(try cache.resource(for: a, device: device, poses: slot).vertices === one.vertices)
        XCTAssertEqual(x(one), 1)
        XCTAssertEqual(x(two), 2)
        slot.endFrame()
        cache.endFrame()
        let three = try cache.resource(for: pose(3), device: device, poses: other)
        XCTAssertFalse(three.vertices === one.vertices)
        XCTAssertEqual(x(one), 1)
        other.endFrame()
        cache.endFrame()
        let four = try cache.resource(for: pose(4), device: device, poses: slot)
        XCTAssertTrue(four.vertices === one.vertices)
        XCTAssertEqual(x(four), 4)
        XCTAssertEqual(x(three), 3)
        XCTAssertEqual(x(two), 2)
        slot.endFrame()
        slot.endFrame()
        XCTAssertFalse(try cache.resource(for: pose(5), device: device, poses: slot).vertices === four.vertices)
    }

    func testDistantOcclusionAndRawHDRSurviveResizeAndPaddedRows() throws {
        let renderer = try renderer()
        let camera = Camera(near: 0.001, far: 100_000_000)
        let mesh = triangle()
        func plane(_ distance: Float, _ emission: V3) -> Draw {
            Draw(mesh: mesh, material: Material(color: .zero, emission: emission),
                 offset: V3(0, 0, -distance), scale: V3(repeating: distance))
        }
        // A conventional forward Float32 depth buffer cannot separate these two surfaces.
        let front = plane(1_000_000, V3(8, 0, 0))
        let back = plane(1_000_010, V3(0, 8, 0))
        for draws in [[front, back], [back, front]] {
            let scene = RenderScene(camera: camera, draws: draws, sunColor: .zero, fogDensity: 0)
            let settings = try RenderSettings(width: 34, height: 18, scale: 0.5, exposure: -12)
            let frame = try renderer.render(scene, settings: settings)
            XCTAssertEqual(frame.width, 17)
            XCTAssertEqual(frame.height, 9)
            let center = frame.pixels[4 * frame.width + 8]
            XCTAssertEqual(center.x, 8, accuracy: 0.03)
            XCTAssertLessThan(center.y, 0.03)
        }
        let sky = RenderScene(camera: Camera(), draws: [], sunDirection: V3(0, 0, -1))
        let pixel = try renderer.render(sky, settings: RenderSettings(width: 1, height: 1))
        XCTAssertGreaterThan(pixel.pixels[0].x, 70)
        let settings = try RenderSettings(width: 7, height: 5)
        let resized = try renderer.render(sky, settings: settings)
        let reference = SoftwareRenderer().render(sky, settings: settings)
        for index in [0, 17, 34] {
            XCTAssertEqual(resized.pixels[index].x, reference.pixels[index].x, accuracy: 0.08)
        }
    }

    func testMipFilteringTangentHandednessAndCollapsedUVs() throws {
        let renderer = try renderer()
        let settings = try RenderSettings(width: 17, height: 17)
        let checker = (0..<32).map { i in
            (i + i / 8).isMultiple(of: 2) ? V4(1, 0, 0, 1) : V4(0, 1, 0, 1)
        }
        let albedo = try Texture2D(width: 8, height: 4, pixels: checker)
        let normal = try Texture2D(width: 1, height: 1, pixels: [V4(0.5, 1, 0.5, 1)])
        func center(_ scale: V2, mapped: Bool = true) throws -> V3 {
            let material = Material(albedo: albedo, normalMap: mapped ? normal : nil)
            let draw = Draw(mesh: triangle(uvScale: scale), material: material, offset: V3(0, 0, -2))
            let scene = RenderScene(camera: Camera(), draws: [draw], sunDirection: V3(0, 1, 0),
                                    sunColor: V3(repeating: 5), fogDensity: 0)
            return try renderer.render(scene, settings: settings).pixels[144]
        }
        let lit = try center(V2(128, 128))
        // Minification must resolve both checker colors, not just the red texel at the center.
        XCTAssertGreaterThan(lit.x, 0.8)
        XCTAssertGreaterThan(lit.y, 0.8)
        XCTAssertEqual(lit.x, lit.y, accuracy: 0.06)
        // Flip just V: bitangent handedness must reverse even though dP/du is unchanged.
        XCTAssertLessThan(try center(V2(128, -128)).x, 0.3)
        let collapsed = try center(.zero)
        let authored = try center(.zero, mapped: false)
        XCTAssertEqual(collapsed.x, authored.x, accuracy: 0.001)
        XCTAssertGreaterThan(collapsed.x, 0.1)
        XCTAssertLessThan(collapsed.y, 0.02)
    }

    func testOffscreenFoliageCastsOnlyOpaqueShadows() throws {
        let renderer = try renderer()
        let settings = try RenderSettings(width: 17, height: 17)
        let mesh = triangle()
        let wall = Draw(mesh: mesh, material: Material(), offset: V3(0, 0, -4))
        func center(alpha: Float, offset: V3) throws -> V3 {
            let albedo = try Texture2D(width: 1, height: 1, pixels: [V4(1, 1, 1, alpha)])
            let leaf = Material(color: .zero, emission: V3(0, 6, 0), albedo: albedo, kind: .foliage, alphaCutoff: 0.5)
            let blocker = Draw(mesh: mesh, material: leaf, offset: offset, scale: V3(repeating: 0.32))
            let scene = RenderScene(camera: Camera(), draws: [wall, blocker], sunDirection: V3(1, 0, 1), fogDensity: 0)
            return try renderer.render(scene, settings: settings).pixels[144]
        }
        // The blocker is entirely outside the frustum but lies on the sun ray to the center of the wall.
        let offscreen = V3(3, 0, -1)
        let lit = try center(alpha: 0.25, offset: offscreen)
        let shaded = try center(alpha: 0.75, offset: offscreen)
        XCTAssertGreaterThan(lit.x, shaded.x + 0.8)
        let front = V3(0, 0, -2)
        XCTAssertEqual(try center(alpha: 0.25, offset: front).x, lit.x, accuracy: 0.01)
        XCTAssertGreaterThan(try center(alpha: 0.75, offset: front).y, 5)
    }

    func testORMAndBoundedLocalLightingAtDistantOrigin() throws {
        let renderer = try renderer()
        let settings = try RenderSettings(width: 9, height: 9)
        let mesh = triangle()
        let eye = D3(1e12, 0, -1e12)
        func center(_ channels: V3, radius: Float) throws -> V3 {
            let map = try Texture2D(width: 1, height: 1, pixels: [V4(channels, 1)])
            let finish = Material(metallic: 1, roughness: 1, orm: map)
            let wall = Draw(mesh: mesh, material: finish, offset: V3(0, 0, -2))
            let light = PointLight(position: eye, color: V3(1, 0, 0), intensity: 20, radius: radius)
            let scene = RenderScene(camera: Camera(position: eye), draws: [wall], sunColor: .zero,
                                    fogDensity: 0, lights: [light])
            return try renderer.render(scene, settings: settings).pixels[40]
        }
        let occluded = try center(V3(0, 1, 0), radius: 2)
        XCTAssertLessThan(Meridian.length(occluded), 0.001)
        XCTAssertGreaterThan(try center(V3(1, 1, 0), radius: 2).x, 0.1)
        let diffuse = try center(V3(0, 1, 0), radius: 8)
        XCTAssertGreaterThan(diffuse.x, 1)
        XCTAssertLessThan(diffuse.y, 0.001)
        let rough = try center(V3(0, 1, 1), radius: 8)
        XCTAssertLessThan(rough.x, diffuse.x * 0.5)
        XCTAssertGreaterThan(try center(V3(0, 0.4, 1), radius: 8).x, diffuse.x * 4)
    }

    func testWaterReflectsGeometryButClipsSubmergedObjects() throws {
        let renderer = try renderer()
        let settings = try RenderSettings(width: 65, height: 65)
        let camera = Camera(position: D3(0, 2, 0), pitch: -0.23)
        let corners = [V3(-30, 0, 0), V3(30, 0, 0), V3(30, 0, -40), V3(-30, 0, -40)]
        let vertices = corners.map { Vertex(position: $0, normal: V3(0, 6, 0), uv: V2($0.x, $0.z) / 48) }
        let lake = Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3])
        let water = Material(color: V3(0.03, 0.12, 0.17), roughness: 0.13, kind: .water)
        let plane = Draw(mesh: lake, material: water, offset: V3(0, -2, 0))
        // The center ray hits water 8.5 m ahead. Only the mirrored camera sees the red sign there.
        let sign = Draw(mesh: triangle(), material: Material(color: .zero, emission: V3(16, 0, 0)),
                        offset: V3(0, 0, -18), scale: V3(4, 0.8, 1))
        let submerged = Draw(mesh: triangle(), material: Material(color: .zero, emission: V3(0, 0, 32)),
                             offset: V3(0, -3.3, -3), scale: V3(1, 0.45, 1))
        func center(_ draws: [Draw]) throws -> V3 {
            let scene = RenderScene(camera: camera, draws: draws, sunColor: .zero, fogDensity: 0, waterLevel: 0)
            return try renderer.render(scene, settings: settings).pixels[32 * 65 + 32]
        }
        let reference = try center([plane])
        let reflection = try center([plane, sign, submerged])
        XCTAssertGreaterThan(reflection.x, reference.x + 1)
        XCTAssertLessThan(reflection.z, reference.z + 0.01)
        XCTAssertEqual(try center([plane]).x, reference.x, accuracy: 0.001)
    }

    func testBloomSpreadsBeyondEdgeWithoutExposingOrContaminatingRawFrames() throws {
        let renderer = try renderer()
        let mesh = triangle()
        let wall = Draw(mesh: mesh, material: Material(color: .zero, metallic: 1),
                        offset: V3(0, 0, -4), scale: V3(repeating: 12))
        let lamp = Draw(mesh: mesh, material: Material(color: .zero, metallic: 1, emission: V3(16, 0, 0)),
                        offset: V3(0, 0, -2), scale: V3(repeating: 0.125))
        func render(_ draws: [Draw], level: Double?, exposure: Float) throws -> HDRFrame {
            let scene = RenderScene(camera: Camera(fovY: .pi / 2), draws: draws,
                                    sunColor: .zero, fogDensity: 0, waterLevel: level)
            return try renderer.render(scene, settings: RenderSettings(width: 129, height: 97, exposure: exposure))
        }
        let center = 48 * 129 + 64
        let lit = try render([wall, lamp], level: 0, exposure: -12)
        let raw = try render([wall, lamp], level: nil, exposure: 0)
        XCTAssertEqual(raw.pixels[center].x, 16, accuracy: 0.02)
        XCTAssertGreaterThan(lit.pixels[center].x, 15)
        // The emitter ends three pixels from center. Both samples are well outside any AA footprint.
        XCTAssertGreaterThan(lit.pixels[center + 7].x, lit.pixels[center + 18].x)
        XCTAssertGreaterThan(lit.pixels[center + 18].x, raw.pixels[center + 18].x + 0.0005)
        XCTAssertEqual(lit.pixels[center + 7].z, raw.pixels[center + 7].z, accuracy: 0.001)
        let bright = try render([wall, lamp], level: 0, exposure: 8)
        XCTAssertEqual(bright.pixels[center + 7].x, lit.pixels[center + 7].x, accuracy: 0.001)
        let dark = try render([wall], level: 0, exposure: 0)
        XCTAssertEqual(dark.pixels[center + 7].x, raw.pixels[center + 7].x, accuracy: 0.001)
    }

    func testAAReconstructsDiagonalCoverageButNotFlatInteriors() throws {
        let renderer = try renderer()
        let mesh = triangle()
        let wall = Draw(mesh: mesh, material: Material(color: .zero, metallic: 1),
                        offset: V3(0, 0, -4), scale: V3(repeating: 12))
        let sign = Draw(mesh: mesh, material: Material(color: .zero, metallic: 1, emission: V3(0, 0.75, 0)),
                        offset: V3(0, 0, -2), scale: V3(repeating: 0.5))
        func render(_ level: Double?) throws -> HDRFrame {
            let scene = RenderScene(camera: Camera(fovY: .pi / 2), draws: [wall, sign],
                                    sunColor: .zero, fogDensity: 0, waterLevel: level)
            return try renderer.render(scene, settings: RenderSettings(width: 65, height: 65))
        }
        let raw = try render(nil), filtered = try render(0)
        let row = 32 * 65
        let diagonal = (22...26).map { row + $0 }
        XCTAssertFalse(diagonal.contains { (0.03...0.72).contains(raw.pixels[$0].y) })
        XCTAssertTrue(diagonal.contains { (0.03...0.72).contains(filtered.pixels[$0].y) })
        for x in [10, 32, 54] {
            XCTAssertEqual(filtered.pixels[row + x].y, raw.pixels[row + x].y, accuracy: 0.001)
        }
    }

    func testExtremeAspectAndSinglePixelBloomStayFinite() throws {
        let renderer = try renderer()
        let lamp = Material(color: .zero, metallic: 1, roughness: 1, emission: V3(65504, 0, 0))
        let draw = Draw(mesh: triangle(), material: lamp, offset: V3(0, 0, -2), scale: V3(30_000, 8, 1))
        let scene = RenderScene(camera: Camera(), draws: [draw], sunColor: .zero, fogDensity: 0, waterLevel: 0)
        for width in [16_384, 1] {
            let frame = try renderer.render(scene, settings: RenderSettings(width: width, height: 1))
            for x in [0, width - 1] {
                XCTAssertEqual(frame.pixels[x].x, 65504)
                XCTAssertLessThan(frame.pixels[x].z, 0.01)
            }
        }
    }

    func testReplacedSceneReleasesMeshAndTexture() throws {
        let renderer = try renderer()
        let settings = try RenderSettings(width: 3, height: 3)
        weak var oldMesh: Mesh?
        weak var oldMap: Texture2D?
        try autoreleasepool {
            let mesh = triangle()
            let map = try Texture2D(width: 1, height: 1, pixels: [V4(1, 0, 0, 1)])
            oldMesh = mesh
            oldMap = map
            let draw = Draw(mesh: mesh, material: Material(albedo: map), offset: V3(0, 0, -2))
            let scene = RenderScene(camera: Camera(), draws: [draw])
            _ = try renderer.render(scene, settings: settings)
        }
        _ = try renderer.render(RenderScene(camera: Camera(), draws: []), settings: settings)
        XCTAssertNil(oldMesh)
        XCTAssertNil(oldMap)
    }
}
#endif
