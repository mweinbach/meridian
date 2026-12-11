import XCTest
@testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class OceanTests: XCTestCase {
    func testDefaultsAndInvalidWaterSettings() throws {
        XCTAssertEqual(try JSONDecoder().decode(Ocean.self, from: Data("{}".utf8)), Ocean())
        let game = Game(terrain: false)
        XCTAssertNil(game.oceanSample(x: 0, z: 0))
        XCTAssertNil(game.waterLevel)
        let shoal = Ocean.Shoal(center: .zero, radius: 1)
        for invalid in [Ocean(level: 1e13), Ocean(height: -0.1), Ocean(wavelength: 0), Ocean(chop: 1.01),
                        Ocean(foam: -1), Ocean(direction: .zero), Ocean(direction: V2(.infinity, 0)),
                        Ocean(color: V3(0, 1, 1.1)), Ocean(shoals: [.init(center: .zero, radius: 0)]),
                        Ocean(shoals: Array(repeating: shoal, count: 65))] {
            game.environment.ocean = invalid
            XCTAssertFalse(invalid.isValid)
            XCTAssertThrowsError(try game.save())
        }
        XCTAssertTrue(Ocean(height: 0, foam: 0, shoals: Array(repeating: shoal, count: 64)).isValid)
        XCTAssertFalse(Body(kind: .kinematic, buoyancy: 1).isValid)
        XCTAssertFalse(Body(kind: .trigger, ballast: 0.5).isValid)
        XCTAssertFalse(Body(buoyancy: 20.1).isValid)
        XCTAssertFalse(Body(ballast: -0.01).isValid)
        XCTAssertFalse(Body(ballast: 1.01).isValid)
    }

    func testCrestsStayAtTheSameWorldPositionWhenTheAnchorChanges() {
        let sea = Ocean(height: 1.25, wavelength: 1.5, direction: V2(0.23, 0.91))
        // Binary fractions remain exactly representable even at the edge of
        // the world. A change here indicates phase loss, not input rounding.
        for (base, time) in [(4096.0, 234.125), (9.9e12, 234.125), (-1e12, 1e12)] {
            let field = WaveField(sea, anchor: SIMD2(base, -base), seconds: time)
            for i in 0..<64 {
                let p = V2(Float(i % 11 - 5), Float(i % 13 - 6)) / 8
                let local = field.sample(p)
                let world = sea.sample(x: base + Double(p.x), z: -base + Double(p.y), seconds: time)
                XCTAssertEqual(local.elevation, world.elevation, accuracy: 0.000002)
                XCTAssertLessThan(length(local.normal - world.normal), 0.00002)
                XCTAssertLessThan(length(local.velocity - world.velocity), 0.00002)
                XCTAssertEqual(local.crest, world.crest, accuracy: 0.00002)
            }
        }
    }

    func testNormalsAndHeaveAreTheSpatialAndTemporalHeightDerivatives() {
        let sea = Ocean(level: -1.64, height: 0.758, wavelength: 11.9, chop: 0.814, direction: V2(-0.801, 0.61))
        let x = 4096.0, z = -4096.0, delta = 0.001
        for t in [0.0, 1.7, 12.3, 4096.0] {
            func h(_ dx: Double, _ dz: Double, _ dt: Double) -> Double {
                sea.sample(x: x + dx, z: z + dz, seconds: t + dt).elevation
            }
            let s = sea.sample(x: x, z: z, seconds: t)
            let dx = (h(delta, 0, 0) - h(-delta, 0, 0)) / (2 * delta)
            let dz = (h(0, delta, 0) - h(0, -delta, 0)) / (2 * delta)
            let dy = (h(0, 0, delta) - h(0, 0, -delta)) / (2 * delta)
            XCTAssertLessThan(length(s.normal - normalized(V3(-Float(dx), 1, -Float(dz)))), 0.0003)
            XCTAssertEqual(Double(s.velocity.y), dy, accuracy: 0.0003)
        }
    }

    func testOceanMeshMatchesSamplesNearCameraAndFiltersTheHorizon() throws {
        let game = Game(terrain: false)
        let eye = D3(4095.94, 3, -4095.94)
        game.camera.position = eye
        game.environment.ocean = Ocean(level: -1.6, wavelength: 18,
                                        shoals: [.init(center: SIMD2(eye.x, eye.z), radius: 2)])
        game.step(ticks: 115)
        let scene = game.scene()
        let draw = try XCTUnwrap(scene.allDraws.first { $0.material.kind == .water })
        let mesh = draw.mesh
        XCTAssertEqual(draw.offset, V3(0, -4.6, 0))
        XCTAssertTrue(try XCTUnwrap(scene.reflection()).allDraws.allSatisfy { $0.material.kind != .water })
        XCTAssertTrue(mesh.vertices.allSatisfy {
            abs(length($0.normal) - 1) < 0.00001 && $0.normal.y > 0 && $0.uv.min() >= 0 && $0.uv.max() <= 1
        })
        let near = mesh.vertices.filter { hypotf($0.position.x, $0.position.z) <= 0.15 }
        XCTAssertTrue(near.contains { eye.x + Double($0.position.x) > 4096 })
        XCTAssertTrue(near.contains { eye.z + Double($0.position.z) < -4096 })
        for v in near {
            let sample = try XCTUnwrap(game.oceanSample(x: eye.x + Double(v.position.x), z: eye.z + Double(v.position.z)))
            XCTAssertEqual(eye.y + Double(draw.transform(v.position).y), sample.elevation, accuracy: 0.00001)
            XCTAssertLessThan(length(v.normal - sample.normal), 0.00001)
            XCTAssertEqual(v.uv.x, sample.crest, accuracy: 0.00001)
            XCTAssertEqual(v.uv.y, 1)
        }
        let far = try XCTUnwrap(mesh.vertices.last)
        XCTAssertEqual(far.position.y, 0)
        XCTAssertEqual(far.normal, V3(0, 1, 0))
        XCTAssertEqual(far.uv, .zero)
        XCTAssertTrue(stride(from: 0, to: mesh.indices.count, by: 3).allSatisfy { i in
            let a = mesh.vertices[Int(mesh.indices[i])].position
            let b = mesh.vertices[Int(mesh.indices[i + 1])].position
            let c = mesh.vertices[Int(mesh.indices[i + 2])].position
            return cross(b - a, c - a).y > 0
        })
        game.camera.position.y += 1
        XCTAssertTrue(game.scene().allDraws.first?.mesh === mesh)
        game.camera.position.x += 0.25
        let shifted = try XCTUnwrap(game.scene().allDraws.first?.mesh)
        XCTAssertFalse(shifted === mesh)
        XCTAssertTrue(shifted.topology === mesh.topology)
        game.step()
        XCTAssertFalse(game.scene().allDraws.first?.mesh === shifted)
        game.environment.ocean?.reflections = false
        XCTAssertNil(game.scene().reflection())
        game.environment.ocean = nil
        XCTAssertFalse(game.scene().allDraws.contains { $0.material.kind == .water })
    }

    func testRainSprayWrapsAndTracksChangingWaterWithoutAdvancingATick() throws {
        let game = Game(terrain: false)
        game.camera.position = D3(RainField.side / 2 - 0.00001, 2.5, -4096.25)
        game.environment.weather = Weather(rain: 1)
        game.environment.weatherSystem = WeatherSystem(gustSpeed: 0)
        game.environment.ocean = Ocean(level: 0.5, height: 0)
        func spray() throws -> [V3] {
            let draw = try XCTUnwrap(game.rainDraw(camera: game.camera, weather: game.currentEnvironment.weather))
            let vertices = draw.mesh.vertices
            return stride(from: 0, to: vertices.count, by: 3).compactMap { i in
                let base = (vertices[i].position + vertices[i + 1].position) * 0.5
                // Impact droplets have short tails. Falling streaks are longer.
                guard vertices[i + 2].position.y - base.y < 0.012 else { return nil }
                return base + V3(0, Float(game.camera.position.y), 0)
            }
        }
        let original = try spray()
        XCTAssertGreaterThan(original.count, 20)
        XCTAssertTrue(original.allSatisfy { (0.5...0.576).contains($0.y) })
        game.camera.position.x += 0.00002
        let wrapped = try spray()
        XCTAssertEqual(wrapped.count, original.count)
        XCTAssertTrue(zip(wrapped, original).allSatisfy { length($0 - $1) < 0.001 })
        game.environment.ocean?.level = 1.5
        let raised = try spray()
        XCTAssertGreaterThan(raised.count, 20)
        XCTAssertTrue(raised.allSatisfy { (1.5...1.576).contains($0.y) })
        game.environment.ocean?.height = 0.7
        let breaking = try spray()
        XCTAssertTrue(breaking.contains { $0.y > 1.75 })
        XCTAssertTrue(breaking.contains { $0.y < 1.25 })
        for p in breaking {
            let at = game.camera.position + D3(Double(p.x),0,Double(p.z))
            let sea = try XCTUnwrap(game.oceanSample(x:at.x,z:at.z))
            XCTAssertTrue((-0.0001...0.076).contains(Double(p.y)-sea.elevation))
        }
    }

    func testFoamIsContinuousAtTheSoftwareOriginWrap() {
        func color(_ x: Double, _ z: Float) -> V3 {
            let camera = Camera(position: D3(x, 2, 0), pitch: -0.6)
            var scene = RenderScene(camera: camera, draws: [], sunColor: .zero, fogDensity: 0, time: 37)
            scene.ocean = Ocean(foam: 1)
            let lighting = SoftwareLighting(scene, extent: V2(repeating: 1), shadows: nil, reflection: nil)
            let p = V3(Float(4096 - x), -2, z)
            let water = Material(color: Ocean().color, kind: .water)
            let uv = SoftwareUV(uv: V2(0.2, 1), dx: .zero, dy: .zero)
            return lighting.water(water, uv: uv, position: p, ray: normalized(p), depth: 16, path: 100, bed: nil)
        }
        for i in 1...100 {
            let z = -Float(i) / 8
            XCTAssertLessThan(length(color(4096 - 0.0001, z) - color(4096 + 0.0001, z)), 0.015)
        }
    }

    func testShoalFoamChangesTheRenderedSurface() throws {
        let game = Game(terrain: false)
        game.camera = Camera(position: D3(0, 2, 0), pitch: -0.8, fovY: 0.7)
        game.environment.ocean = Ocean(foam: 0, shoals: [.init(center: SIMD2(0, -2), radius: 6)], reflections: false)
        let clear = game.scene()
        game.environment.ocean?.foam = 1
        let white = game.scene()
        let settings = try RenderSettings(width: 72, height: 48)
        func verify(_ render: (RenderScene) throws -> HDRFrame) throws {
            let a = try render(clear), b = try render(white)
            XCTAssertTrue(b.pixels.allSatisfy { length($0).isFinite })
            let change = zip(a.pixels, b.pixels).reduce(Float.zero) { $0 + length($1.0 - $1.1) }
            XCTAssertGreaterThan(change, 1)
        }
        let cpu = SoftwareRenderer()
        try verify { cpu.render($0, settings: settings) }
        #if canImport(MetalKit)
        if MTLCreateSystemDefaultDevice() != nil {
            let gpu = try MetalRenderer()
            try verify { try gpu.render($0, settings: settings) }
        }
        #endif
    }
}
