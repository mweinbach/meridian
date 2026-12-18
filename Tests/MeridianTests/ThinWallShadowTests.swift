import Foundation
import XCTest
@testable import Meridian

/// Thin-wall and multi-scale shadow checks: 8 cm mug (5 mm wall), 1 cm ring
/// (0.5 mm wall), 50 m tank (0.2 m wall), and a box resting on a floor.
final class ThinWallShadowTests: XCTestCase {
    private static func shape(_ json: String) throws -> Mesh {
        try JSONDecoder().decode(ShapeRecipe.self, from: Data(json.utf8)).build()
    }

    private static func mugMesh() throws -> Mesh {
        try shape(#"""
        {"kind":"cylinder","radius":0.04,"height":0.1,"segments":16,"edits":[
          {"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0.04,0,0]},"count":3},
          {"kind":"inset","select":{"kind":"normal","direction":[0,1,0]},"amount":0.005},
          {"kind":"extrude","select":{"kind":"shrink","of":[{"kind":"normal","direction":[0,1,0]}]},"amount":-0.09},
          {"kind":"extrude","select":{"kind":"union","of":[{"kind":"box","element":"face","low":[0.03,0.026,-0.01],"high":[0.05,0.049,0.01]},{"kind":"box","element":"face","low":[0.03,-0.049,-0.01],"high":[0.05,-0.026,0.01]}]},"amount":0.03},
          {"kind":"transform","select":{"kind":"box","element":"face","low":[0.06,0.026,-0.01],"high":[0.08,0.049,0.01]},"rotation":[0,0,-1.5708],"pivot":[0.0685,0.025,0]},
          {"kind":"transform","select":{"kind":"box","element":"face","low":[0.06,-0.049,-0.01],"high":[0.08,-0.026,0.01]},"rotation":[0,0,1.5708],"pivot":[0.0685,-0.025,0]},
          {"kind":"delete","select":{"kind":"box","element":"face","low":[0.06,-0.03,-0.01],"high":[0.1,0.03,0.01]}},
          {"kind":"bridge","select":{"kind":"boundary"},"count":2},
          {"kind":"crease","select":{"kind":"union","of":[{"kind":"box","element":"edge","low":[-1,0.049,-1],"high":[1,0.051,1]},{"kind":"box","element":"edge","low":[-1,-0.051,-1],"high":[1,-0.049,1]}]},"amount":1},
          {"kind":"subdivide","count":2}
        ]}
        """#)
    }

    private static func cupMesh(radius: Float, height: Float, wall: Float, depth: Float) throws -> Mesh {
        let top = height * 0.5, eps = max(wall * 0.2, height * 0.01)
        return try shape(#"""
        {"kind":"cylinder","radius":\#(radius),"height":\#(height),"segments":32,"edits":[
          {"kind":"inset","select":{"kind":"normal","direction":[0,1,0]},"amount":\#(wall)},
          {"kind":"extrude","select":{"kind":"shrink","of":[{"kind":"normal","direction":[0,1,0]}]},"amount":\#(-depth)},
          {"kind":"crease","select":{"kind":"union","of":[
            {"kind":"box","element":"edge","low":[\#(-radius*3),\#(top-eps),\#(-radius*3)],"high":[\#(radius*3),\#(top+eps),\#(radius*3)]},
            {"kind":"box","element":"edge","low":[\#(-radius*3),\#(-top-eps),\#(-radius*3)],"high":[\#(radius*3),\#(-top+eps),\#(radius*3)]}
          ]},"amount":1},
          {"kind":"subdivide","count":1}
        ]}
        """#)
    }

    private static func camera(from eye: D3, at target: D3, near: Float, far: Float) -> Camera {
        let d = normalized(V3(target - eye))
        return Camera(position: eye, yaw: atan2f(d.x, -d.z), pitch: asinf(d.y), fovY: 0.56, near: near, far: far)
    }

    private static func mugScene() throws -> RenderScene {
        let mesh = try mugMesh()
        let eye = D3(0.0, 0.22, 0.14)
        let cam = camera(from: eye, at: D3(0, 0.06, 0), near: 0.01, far: 10)
        let draw = Draw(mesh: mesh, material: Material(color: V3(repeating: 0.52), roughness: 0.7), offset: -V3(eye) + V3(0, 0.05, 0))
        return RenderScene(camera: cam, draws: [draw], sunDirection: normalized(V3(-0.5, 0.72, 0.87)),
                           sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0)
    }

    private static func saveIfRequested(_ frame: HDRFrame, settings: RenderSettings, name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["MERIDIAN_SAVE_SHADOW_TESTS"] else { return }
        let url = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name + ".png")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try frame.png(settings: settings).write(to: url)
    }

    private static func luminance(_ bytes: [UInt8], width: Int, x: Int, y: Int) -> Float {
        let i = (y * width + x) * 4
        return (0.2126 * Float(bytes[i]) + 0.7152 * Float(bytes[i + 1]) + 0.0722 * Float(bytes[i + 2])) / 255
    }

    private static func regionStats(_ bytes: [UInt8], width: Int, xs: Range<Int>, ys: Range<Int>) -> (mean: Float, std: Float, min: Float, max: Float) {
        var vals: [Float] = []
        vals.reserveCapacity(xs.count * ys.count)
        for y in ys { for x in xs { vals.append(luminance(bytes, width: width, x: x, y: y)) } }
        let mean = vals.reduce(0, +) / Float(vals.count)
        let variance = vals.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(vals.count)
        return (mean, variance.squareRoot(), vals.min() ?? 0, vals.max() ?? 0)
    }

    func testNearShadowFitsSmallAndLargeBoundedScenes() throws {
        let sun = normalized(V3(-0.5, 0.72, 0.87))
        let right = normalized(cross(V3(0, 1, 0), sun)), up = cross(sun, right)

        // 8 cm mug fits tightly instead of keeping the 44/60 m landscape radius.
        let mug = try Self.mugScene()
        let mugFit = mug.nearShadow(defaultRadius: 60, x: right, y: up, z: sun)
        XCTAssertLessThan(mugFit.halfWidth, 0.15)
        XCTAssertNotNil(mugFit.center)

        // 1 cm ring with 0.5 mm wall fits tightly below 0.02 m.
        let ringMesh = try Self.cupMesh(radius: 0.005, height: 0.006, wall: 0.0005, depth: 0.005)
        let ringEye = D3(0.01, 0.022, 0.016)
        let ring = RenderScene(camera: Self.camera(from: ringEye, at: D3(0, 0.003, 0), near: 0.001, far: 1),
                               draws: [Draw(mesh: ringMesh, material: Material(), offset: -V3(ringEye) + V3(0, 0.003, 0))],
                               sunDirection: sun)
        let ringFit = ring.nearShadow(defaultRadius: 44, x: right, y: up, z: sun)
        XCTAssertLessThan(ringFit.halfWidth, 0.015)

        // 50 m tank viewed from 116 m back is centered on the tank even with explicit radius 60.
        let tankMesh = try Self.cupMesh(radius: 25, height: 18, wall: 0.2, depth: 16)
        let tankEye = D3(45, 85, 65)
        let tankOffset = -V3(tankEye) + V3(0, 9, 0)
        var tank = RenderScene(camera: Self.camera(from: tankEye, at: D3(0, 9, 0), near: 0.5, far: 500),
                               draws: [Draw(mesh: tankMesh, material: Material(), offset: tankOffset)],
                               sunDirection: sun)
        let tankAuto = tank.nearShadow(defaultRadius: 60, x: right, y: up, z: sun)
        XCTAssertLessThan(tankAuto.halfWidth, 60)
        XCTAssertLessThan(length((tankAuto.center ?? .zero) - tankOffset), 5)
        tank.shadowRadius = 60
        let tankExplicit = tank.nearShadow(defaultRadius: 60, x: right, y: up, z: sun)
        XCTAssertEqual(tankExplicit.halfWidth, 60)
        XCTAssertLessThan(length((tankExplicit.center ?? .zero) - tankOffset), 5)

        // A 400 m ground fits the visible frustum slice when automatic, and keeps
        // the explicit radius and forward offset when `shadowRadius` is set.
        var ground = RenderScene(camera: Camera(position: D3(0, 5, 0)),
                                 draws: [Draw(mesh: .cube(), material: Material(), offset: V3(0, -0.5, 0), scale: V3(400, 0.5, 400))],
                                 sunDirection: sun)
        let groundFit = ground.nearShadow(defaultRadius: 60, x: right, y: up, z: sun)
        XCTAssertLessThan(groundFit.halfWidth, 60)
        XCTAssertNotNil(groundFit.center)
        ground.shadowRadius = 60
        let groundExplicit = ground.nearShadow(defaultRadius: 60, x: right, y: up, z: sun)
        XCTAssertEqual(groundExplicit.halfWidth, 60)
        XCTAssertNil(groundExplicit.center)
    }

    @MainActor func testMugInnerRimAndDeterminismAcrossBackends() async throws {
        let scene = try Self.mugScene()
        let settings = try RenderSettings(width: 240, height: 240)

        func checkMug(_ frame: HDRFrame, label: String, maxStd: Float = 0.035) throws {
            try Self.saveIfRequested(frame, settings: settings, name: "mug-\(label)")
            let bytes = frame.rgba8(settings: settings)
            // Back-right lit inner wall (above the diagonal shadow cast by the front rim).
            let lit = Self.regionStats(bytes, width: 240, xs: 125..<175, ys: 30..<60)
            // Front-left inner wall in shadow of the front rim.
            let dark = Self.regionStats(bytes, width: 240, xs: 65..<115, ys: 78..<100)
            XCTAssertGreaterThan(lit.mean - dark.mean, 0.20, "\(label): inner rim shadow missing or flat (lit=\(lit.mean), dark=\(dark.mean))")
            XCTAssertLessThan(lit.std, maxStd, "\(label): lit inner wall has blotches (std=\(lit.std), min=\(lit.min), max=\(lit.max))")
        }

        let sw1 = SoftwareRenderer().render(scene, settings: settings)
        let sw2 = SoftwareRenderer().render(scene, settings: settings)
        XCTAssertEqual(sw1.pixels, sw2.pixels, "software raster must be deterministic")
        try checkMug(sw1, label: "software")

        #if canImport(MetalKit)
        let classic = try AppleRenderer(backend: .classic)
        let c1 = try classic.render(scene, settings: settings)
        let c2 = try classic.render(scene, settings: settings)
        XCTAssertEqual(c1.rgba8(settings: settings), c2.rgba8(settings: settings), "classic Metal must be deterministic")
        try checkMug(c1, label: "metal-classic")

        if let direct = try? AppleRenderer(backend: .metal4) {
            let d1 = try direct.render(scene, settings: settings)
            let d2 = try direct.render(scene, settings: settings)
            XCTAssertEqual(d1.rgba8(settings: settings), d2.rgba8(settings: settings), "Metal 4.1 must be deterministic")
            try checkMug(d1, label: "metal4")
            // Classic and Metal 4.1 share the shadow math and must stay close.
            let cb = c1.rgba8(settings: settings), db = d1.rgba8(settings: settings)
            var sum = 0
            for i in stride(from: 0, to: cb.count, by: 4) {
                sum += abs(Int(cb[i]) - Int(db[i])) + abs(Int(cb[i + 1]) - Int(db[i + 1])) + abs(Int(cb[i + 2]) - Int(db[i + 2]))
            }
            let meanDiff = Float(sum) / Float(240 * 240 * 3)
            XCTAssertLessThan(meanDiff, 1.5, "classic vs Metal 4.1 diverged: \(meanDiff)")
        }
        #endif

        // CPU path tracer (small sample count for speed).
        let raySettings = try RenderSettings(width: 240, height: 240)
        let cpuRay = try RayRenderer().render(scene, settings: raySettings, samples: 4, bounces: 1)
        try checkMug(cpuRay, label: "cpuray", maxStd: 0.08)

        #if os(macOS)
        if let gpuRay = try? MetalRayRenderer() {
            let mr = try gpuRay.render(scene, settings: raySettings, samples: 8, bounces: 1)
            try checkMug(mr, label: "metalray", maxStd: 0.08)
        }
        #endif
    }

    @MainActor func testRingTankAndContactShadow() async throws {
        let sun = normalized(V3(-0.5, 0.72, 0.87))
        let settings = try RenderSettings(width: 240, height: 240)

        // 1 cm ring (0.5 mm wall) with default nil shadowRadius.
        let ringMesh = try Self.cupMesh(radius: 0.005, height: 0.006, wall: 0.0005, depth: 0.005)
        let ringEye = D3(0.01, 0.022, 0.016)
        let ringScene = RenderScene(camera: Self.camera(from: ringEye, at: D3(0, 0.003, 0), near: 0.001, far: 1),
                                    draws: [Draw(mesh: ringMesh, material: Material(color: V3(repeating: 0.52)), offset: -V3(ringEye) + V3(0, 0.003, 0))],
                                    sunDirection: sun, sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0)
        let ringFrame = SoftwareRenderer().render(ringScene, settings: settings)
        try Self.saveIfRequested(ringFrame, settings: settings, name: "ring-software")
        let ringSW = ringFrame.rgba8(settings: settings)
        let ringLit = Self.regionStats(ringSW, width: 240, xs: 145..<180, ys: 55..<85)
        let ringDark = Self.regionStats(ringSW, width: 240, xs: 58..<95, ys: 95..<120)
        XCTAssertGreaterThan(ringLit.mean - ringDark.mean, 0.15, "ring inner shadow missing (lit=\(ringLit.mean), dark=\(ringDark.mean))")
        XCTAssertLessThan(ringLit.std, 0.035, "ring lit inner wall blotchy: \(ringLit.std)")

        // 50 m tank (0.2 m wall) with default nil shadowRadius (viewed from 116 m back).
        let tankMesh = try Self.cupMesh(radius: 25, height: 18, wall: 0.2, depth: 16)
        let tankEye = D3(45, 85, 65)
        let tankScene = RenderScene(camera: Self.camera(from: tankEye, at: D3(0, 9, 0), near: 0.5, far: 500),
                                    draws: [Draw(mesh: tankMesh, material: Material(color: V3(repeating: 0.52)), offset: -V3(tankEye) + V3(0, 9, 0))],
                                    sunDirection: sun, sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0)
        let tankFrame = SoftwareRenderer().render(tankScene, settings: settings)
        try Self.saveIfRequested(tankFrame, settings: settings, name: "tank-software")
        let tankSW = tankFrame.rgba8(settings: settings)
        let tankLit = Self.regionStats(tankSW, width: 240, xs: 140..<180, ys: 88..<128)
        let tankDark = Self.regionStats(tankSW, width: 240, xs: 56..<96, ys: 112..<148)
        XCTAssertGreaterThan(tankLit.mean - tankDark.mean, 0.15, "tank inner shadow missing (lit=\(tankLit.mean), dark=\(tankDark.mean))")
        XCTAssertLessThan(tankLit.std, 0.035, "tank lit inner wall blotchy: \(tankLit.std)")

        // Box resting on a floor: no floating contact shadow gap, no lit-wall seam acne.
        let eye = D3(1.9, 0.75, 2.2)
        let cam = Camera(position: eye, yaw: -0.628796, pitch: -0.234547, fovY: 0.56, near: 0.05, far: 100)
        let floor = Draw(mesh: .cube(), material: Material(color: V3(repeating: 0.6), roughness: 0.8),
                         offset: -V3(eye) + V3(0, -0.25, 0), scale: V3(20, 0.5, 20))
        let box = Draw(mesh: .cube(), material: Material(color: V3(repeating: 0.52), roughness: 0.7),
                       offset: -V3(eye) + V3(0, 0.5, 0), scale: V3(repeating: 1))
        var contact = RenderScene(camera: cam, draws: [floor, box], sunDirection: normalized(V3(-0.6, 0.65, 0.45)),
                                  sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0)
        contact.shadowRadius = 6
        let cSettings = try RenderSettings(width: 640, height: 640)
        func checkContact(_ frame: HDRFrame, label: String) throws {
            let bytes = frame.rgba8(settings: cSettings)
            let floorLum = Self.luminance(bytes, width: 640, x: 320, y: 500)
            let shadowLum = Self.luminance(bytes, width: 640, x: 520, y: 400)
            let boxDark = Self.luminance(bytes, width: 640, x: 350, y: 350)
            let midShadow = (floorLum + shadowLum) * 0.5
            // Just right of the bottom corner (x=264), no lit-floor pixel between dark box face and shadow.
            var litGap = 0
            var seenBox = false, seenShadow = false
            for y in 415..<435 {
                let l = Self.luminance(bytes, width: 640, x: 264, y: y)
                if !seenBox {
                    if abs(l - boxDark) < 0.05 { seenBox = true }
                } else if !seenShadow {
                    if l > midShadow { litGap += 1 }
                    else if l > boxDark + 0.05 { seenShadow = true }
                }
            }
            XCTAssertTrue(seenBox && seenShadow, "\(label): expected box-to-shadow contact")
            XCTAssertLessThanOrEqual(litGap, 1, "\(label): contact shadow floated by \(litGap) px")
            // Lit left face near the floor (x=250): no dark acne dip along the bottom seam.
            let wallLum = Self.luminance(bytes, width: 640, x: 250, y: 380)
            var minWall: Float = 1
            for y in 405..<423 {
                let l = Self.luminance(bytes, width: 640, x: 250, y: y)
                if l < floorLum - 0.05 { minWall = min(minWall, l) }
            }
            XCTAssertGreaterThan(minWall, wallLum - 0.08, "\(label): lit wall corner acne (wall=\(wallLum), min=\(minWall))")
        }
        try checkContact(SoftwareRenderer().render(contact, settings: cSettings), label: "software")
        #if canImport(MetalKit)
        try checkContact(try AppleRenderer(backend: .classic).render(contact, settings: cSettings), label: "metal-classic")
        #endif
    }
}
