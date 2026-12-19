import Foundation
import XCTest
@testable import Meridian

final class SmokeVolumeTests: XCTestCase {
    private func makeEmptyGame(seed: UInt64 = 42) -> Game {
        let game = Game(seed: seed, terrain: false)
        return game
    }

    func testCodableOmissionAndRoundTrip() throws {
        let plain = Entity(id: "plain", mesh: "cube", position: .zero)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let plainJSON = String(decoding: try encoder.encode(plain), as: UTF8.self)
        XCTAssertFalse(plainJSON.contains("smokeVolume"))
        XCTAssertFalse(plainJSON.contains("smokeEmitter"))

        var entity = Entity(id: "dom", mesh: "cube", position: D3(1, 2, 3), scale: V3(3, 4, 3))
        var vol = SmokeVolume(
            resolution: [16, 24, 16],
            kind: .fireAndSmoke,
            buoyancy: 3.5,
            smokeWeight: 0.2,
            vorticity: 2.0,
            dissolve: 0.3,
            cooling: 1.5,
            burnRate: 5.0,
            heatRelease: 3.0,
            sootYield: 1.4,
            viscosity: 0.05,
            diffusion: 0.02,
            pressureIterations: 24,
            openBounds: true,
            closedFloor: true,
            color: V3(0.4, 0.45, 0.5),
            densityScale: 6.0,
            anisotropy: 0.5,
            emissionStrength: 20.0,
            blackbodyTint: V3(1.1, 0.95, 0.85),
            temperatureRange: [900, 3500],
            stepSize: 0.5,
            ambientDensity: 0.15,
            noiseAmount: 0.4,
            noiseScale: 4.0,
            enabled: true
        )
        let em = SmokeEmitter(shape: .cylinder, density: 2.5, temperature: 3.0, fuel: 1.2,
                              velocity: V3(0.2, 2.0, -0.1), noise: 0.35, rate: 15.0, enabled: true)
        entity.smokeVolume = vol
        entity.smokeEmitter = em

        let data = try encoder.encode(entity)
        let decoded = try JSONDecoder().decode(Entity.self, from: data)
        XCTAssertEqual(decoded.smokeVolume, vol)
        XCTAssertEqual(decoded.smokeEmitter, em)

        // Optional fields omitted when nil.
        vol.closedFloor = nil
        vol.blackbodyTint = nil
        vol.temperatureRange = nil
        vol.stepSize = nil
        vol.ambientDensity = nil
        vol.noiseAmount = nil
        vol.noiseScale = nil
        vol.enabled = nil
        let minimalJSON = String(decoding: try encoder.encode(vol), as: UTF8.self)
        for key in ["closedFloor", "blackbodyTint", "temperatureRange", "stepSize",
                    "ambientDensity", "noiseAmount", "noiseScale", "enabled"] {
            XCTAssertFalse(minimalJSON.contains("\"\(key)\""), "Expected \(key) omitted when nil")
        }
    }

    func testValidationRefusals() throws {
        let game = makeEmptyGame()
        func expectRefused(_ vol: SmokeVolume, file: StaticString = #filePath, line: UInt = #line) {
            var e = Entity(id: "d", mesh: "cube", position: .zero, scale: V3(2, 2, 2))
            e.smokeVolume = vol
            XCTAssertThrowsError(try game.upsert(e), file: file, line: line)
        }
        func expectEmitterRefused(_ em: SmokeEmitter, file: StaticString = #filePath, line: UInt = #line) {
            var e = Entity(id: "em", mesh: "sphere", position: .zero, scale: V3(1, 1, 1))
            e.smokeEmitter = em
            XCTAssertThrowsError(try game.upsert(e), file: file, line: line)
        }

        expectRefused(SmokeVolume(resolution: [4, 16, 16]))
        expectRefused(SmokeVolume(resolution: [129, 16, 16]))
        expectRefused(SmokeVolume(resolution: [16, 16]))
        expectRefused(SmokeVolume(resolution: [128, 128, 128])) // 2,097,152 > 1,048,576
        expectRefused(SmokeVolume(dissolve: -0.1))
        expectRefused(SmokeVolume(cooling: -1))
        expectRefused(SmokeVolume(anisotropy: 0.95))
        expectRefused(SmokeVolume(anisotropy: -0.95))
        expectRefused(SmokeVolume(densityScale: 0))
        expectRefused(SmokeVolume(pressureIterations: 4))
        expectRefused(SmokeVolume(pressureIterations: 200))
        expectRefused(SmokeVolume(color: V3(1.2, 0.5, 0.5)))
        expectRefused(SmokeVolume(temperatureRange: [3000, 1000]))
        expectRefused(SmokeVolume(stepSize: 0.1))
        expectRefused(SmokeVolume(ambientDensity: -0.5))
        expectRefused(SmokeVolume(noiseAmount: 1.5))
        expectRefused(SmokeVolume(noiseScale: 0.01))
        expectRefused(SmokeVolume(buoyancy: .nan))

        expectEmitterRefused(SmokeEmitter(density: -1))
        expectEmitterRefused(SmokeEmitter(temperature: 25))
        expectEmitterRefused(SmokeEmitter(fuel: -0.1))
        expectEmitterRefused(SmokeEmitter(velocity: V3(200, 0, 0)))
        expectEmitterRefused(SmokeEmitter(noise: 2.0))
        expectEmitterRefused(SmokeEmitter(rate: 100))

        // Valid max-budget domain succeeds.
        var ok = Entity(id: "ok", mesh: "cube", position: .zero, scale: V3(4, 4, 2))
        ok.smokeVolume = SmokeVolume(resolution: [128, 128, 64]) // exactly 1,048,576
        XCTAssertNoThrow(try game.upsert(ok))
    }

    func testRisingPlumeAndNoNaN() throws {
        let game = makeEmptyGame()
        var dom = Entity(id: "dom", mesh: "cube", position: D3(0, 2, 0), scale: V3(3, 4, 3))
        dom.smokeVolume = SmokeVolume(resolution: [16, 24, 16], buoyancy: 4.0, vorticity: 1.2, dissolve: 0.1, cooling: 0.8)
        try game.upsert(dom)

        var em = Entity(id: "em", mesh: "sphere", position: D3(0, 0.6, 0), scale: V3(0.7, 0.7, 0.7), hidden: true)
        em.smokeEmitter = SmokeEmitter(density: 2.0, temperature: 3.0, velocity: V3(0, 1.0, 0), noise: 0.15, rate: 15.0)
        try game.upsert(em)

        game.step(ticks: 10)
        let comEarly = try XCTUnwrap(game.smokeDensityCenterOfMass("dom"))
        game.step(ticks: 50)
        let comLate = try XCTUnwrap(game.smokeDensityCenterOfMass("dom"))
        XCTAssertGreaterThan(comLate.y, comEarly.y + 0.35, "Expected plume center of mass to rise")

        let report = try game.smokeReport("dom")
        XCTAssertEqual(report.stepTick, 60)
        XCTAssertGreaterThan(report.totalDensity, 1.0)
        XCTAssertGreaterThan(report.activeCellCount, 10)
        XCTAssertTrue(report.maxDensity.isFinite && report.maxTemperature.isFinite && report.maxSpeed.isFinite)
        let state = try XCTUnwrap(game.smokeStates["dom"])
        XCTAssertTrue(state.density.allSatisfy(\.isFinite))
        XCTAssertTrue(state.temperature.allSatisfy(\.isFinite))
        XCTAssertTrue(state.u.allSatisfy(\.isFinite))
        XCTAssertTrue(state.v.allSatisfy(\.isFinite))
        XCTAssertTrue(state.w.allSatisfy(\.isFinite))
    }

    func testDivergenceReduction() throws {
        let game = makeEmptyGame()
        var dom = Entity(id: "dom", mesh: "cube", position: D3(0, 2, 0), scale: V3(3, 3, 3))
        dom.smokeVolume = SmokeVolume(resolution: [16, 16, 16], buoyancy: 4.5, vorticity: 1.5, pressureIterations: 48)
        try game.upsert(dom)

        var em = Entity(id: "em", mesh: "sphere", position: D3(0, 1.0, 0), scale: V3(0.9, 0.9, 0.9), hidden: true)
        em.smokeEmitter = SmokeEmitter(density: 2.0, temperature: 3.0, velocity: V3(0, 2.5, 0), rate: 20.0)
        try game.upsert(em)

        game.step(ticks: 15)
        let report = try game.smokeReport("dom")
        XCTAssertGreaterThan(report.preProjectionRMSDivergence, 0.01)
        let ratio = report.preProjectionRMSDivergence / max(1e-9, report.postProjectionRMSDivergence)
        print(String(format: "[SmokeBench] Divergence RMS: pre=%.5f post=%.5f reduction=%.1fx",
                     report.preProjectionRMSDivergence, report.postProjectionRMSDivergence, ratio))
        XCTAssertGreaterThan(ratio, 15.0, "Expected RMS divergence to drop by at least 15x")
    }

    func testDissolveAndCooling() throws {
        let game = makeEmptyGame()
        var dom = Entity(id: "dom", mesh: "cube", position: D3(0, 2, 0), scale: V3(3, 3, 3))
        dom.smokeVolume = SmokeVolume(resolution: [16, 16, 16], buoyancy: 0.0, smokeWeight: 0.0,
                                      vorticity: 0.0, dissolve: 4.0, cooling: 5.0, openBounds: false)
        try game.upsert(dom)

        var em = Entity(id: "em", mesh: "sphere", position: D3(0, 2, 0), scale: V3(1.2, 1.2, 1.2), hidden: true)
        em.smokeEmitter = SmokeEmitter(density: 3.0, temperature: 4.0, velocity: .zero, noise: 0, rate: 40.0)
        try game.upsert(em)
        game.step(ticks: 10)
        let peak = try game.smokeReport("dom")
        XCTAssertGreaterThan(peak.totalDensity, 10.0)
        XCTAssertGreaterThan(peak.maxTemperature, 1.0)

        em.smokeEmitter?.enabled = false
        try game.upsert(em)
        game.step(ticks: 90)
        let decayed = try game.smokeReport("dom")
        XCTAssertLessThan(decayed.totalDensity, peak.totalDensity * 0.02)
        XCTAssertLessThan(decayed.maxTemperature, peak.maxTemperature * 0.01)
    }

    func testObstacleBlocking() throws {
        let game = makeEmptyGame()
        var dom = Entity(id: "dom", mesh: "cube", position: D3(0, 2, 0), scale: V3(3, 3, 3))
        dom.smokeVolume = SmokeVolume(resolution: [16, 16, 16], buoyancy: 2.0, dissolve: 0.1)
        try game.upsert(dom)

        let wall = Entity(id: "wall", mesh: "cube", position: D3(0, 2.0, 0), scale: V3(1.2, 1.2, 1.2), solid: true)
        try game.upsert(wall)

        var em = Entity(id: "em", mesh: "sphere", position: D3(0, 0.9, 0), scale: V3(1.4, 1.4, 1.4), hidden: true)
        em.smokeEmitter = SmokeEmitter(density: 3.0, temperature: 2.0, velocity: V3(0, 2.0, 0), rate: 25.0)
        try game.upsert(em)

        game.step(ticks: 30)
        let report = try game.smokeReport("dom")
        XCTAssertGreaterThan(report.solidCellCount, 20)
        let state = try XCTUnwrap(game.smokeStates["dom"])
        for i in 0..<state.cellCount where state.solid[i] != 0 {
            XCTAssertEqual(state.density[i], 0, "Solid cell must have zero density")
            XCTAssertEqual(state.temperature[i], 0, "Solid cell must have zero temperature")
        }
    }

    func testForceFieldWindCoupling() throws {
        func run(withWind: Bool) throws -> D3 {
            let game = makeEmptyGame()
            var dom = Entity(id: "dom", mesh: "cube", position: D3(0, 2, 0), scale: V3(5, 4, 3))
            dom.smokeVolume = SmokeVolume(resolution: [24, 20, 16], buoyancy: 2.0, vorticity: 0.5, dissolve: 0.1)
            try game.upsert(dom)
            var em = Entity(id: "em", mesh: "sphere", position: D3(0, 0.6, 0), scale: V3(0.7, 0.7, 0.7), hidden: true)
            em.smokeEmitter = SmokeEmitter(density: 2.0, temperature: 2.0, velocity: V3(0, 1.2, 0), noise: 0.1, rate: 15.0)
            try game.upsert(em)
            if withWind {
                // ForceField wind blows along local -Z. yaw = -pi/2 rotates -Z to -(-sin(-pi/2), 0, cos) -> check:
                // Basis.z = (-sin(yaw), 0, cos(yaw)) => -z = (sin(yaw), 0, -cos(yaw)). yaw = +pi/2 => +X.
                var wind = Entity(id: "wind", mesh: "cube", position: D3(0, 2, 0), yaw: .pi * 0.5, hidden: true)
                wind.forceField = ForceField(kind: .wind, strength: 8.0, falloff: .none, shape: .infinite)
                try game.upsert(wind)
            }
            game.step(ticks: 45)
            return try XCTUnwrap(game.smokeDensityCenterOfMass("dom"))
        }
        let calm = try run(withWind: false)
        let windy = try run(withWind: true)
        XCTAssertGreaterThan(windy.x, calm.x + 0.4, "Expected +X wind to push plume center of mass in +X")
    }

    func testCombustionConsumesFuelAndProducesHeatAndSoot() throws {
        let game = makeEmptyGame()
        var dom = Entity(id: "dom", mesh: "cube", position: D3(0, 2, 0), scale: V3(3, 3, 3))
        dom.smokeVolume = SmokeVolume(
            resolution: [16, 16, 16], kind: .fireAndSmoke,
            buoyancy: 0, smokeWeight: 0, vorticity: 0, dissolve: 0, cooling: 0,
            burnRate: 10.0, heatRelease: 4.0, sootYield: 2.0, openBounds: false
        )
        try game.upsert(dom)

        var em = Entity(id: "em", mesh: "sphere", position: D3(0, 2, 0), scale: V3(1.0, 1.0, 1.0), hidden: true)
        em.smokeEmitter = SmokeEmitter(density: 0.0, temperature: 1.0, fuel: 2.0, velocity: .zero, noise: 0, rate: 50.0)
        try game.upsert(em)
        game.step(ticks: 3)
        em.smokeEmitter?.enabled = false
        try game.upsert(em)
        let initial = try game.smokeReport("dom")
        XCTAssertGreaterThan(initial.totalFuel, 1.0)

        game.step(ticks: 20)
        let after = try game.smokeReport("dom")
        XCTAssertLessThan(after.totalFuel, initial.totalFuel * 0.25, "Fuel should be consumed")
        XCTAssertGreaterThan(after.totalDensity, initial.totalDensity + 1.0, "Soot should be generated")
        XCTAssertGreaterThan(after.maxTemperature, initial.maxTemperature, "Heat should be released")
    }

    func testDeterminismAndSingleVsMultiThreadBytes() throws {
        func run(singleThreaded: Bool) throws -> SmokeGridState {
            let game = makeEmptyGame(seed: 1234)
            game.smokeForceSingleThreaded = singleThreaded
            var dom = Entity(id: "dom", mesh: "cube", position: D3(0, 2, 0), scale: V3(3, 4, 3))
            dom.smokeVolume = SmokeVolume(
                resolution: [20, 24, 20], kind: .fireAndSmoke,
                buoyancy: 3.0, vorticity: 1.8, dissolve: 0.2, cooling: 1.4, pressureIterations: 24
            )
            try game.upsert(dom)
            let box = Entity(id: "obs", mesh: "cube", position: D3(0.4, 2.2, 0), scale: V3(0.6, 0.6, 0.6), solid: true)
            try game.upsert(box)
            var em = Entity(id: "em", mesh: "sphere", position: D3(0, 0.6, 0), scale: V3(0.8, 0.6, 0.8), hidden: true)
            em.smokeEmitter = SmokeEmitter(density: 1.2, temperature: 2.0, fuel: 1.4, velocity: V3(0.1, 1.5, 0), noise: 0.35, rate: 14.0)
            try game.upsert(em)
            var wind = Entity(id: "wind", mesh: "cube", position: D3(0, 2, 0), yaw: .pi * 0.5, hidden: true)
            wind.forceField = ForceField(kind: .wind, strength: 2.5, noise: 0.2)
            try game.upsert(wind)
            game.step(ticks: 20)
            return try XCTUnwrap(game.smokeStates["dom"])
        }
        let multiA = try run(singleThreaded: false)
        let multiB = try run(singleThreaded: false)
        let single = try run(singleThreaded: true)
        XCTAssertEqual(multiA.density.map(\.bitPattern), multiB.density.map(\.bitPattern))
        XCTAssertEqual(multiA.temperature.map(\.bitPattern), multiB.temperature.map(\.bitPattern))
        XCTAssertEqual(multiA.u.map(\.bitPattern), multiB.u.map(\.bitPattern))
        XCTAssertEqual(multiA.v.map(\.bitPattern), multiB.v.map(\.bitPattern))
        XCTAssertEqual(multiA.w.map(\.bitPattern), multiB.w.map(\.bitPattern))
        XCTAssertEqual(multiA.density.map(\.bitPattern), single.density.map(\.bitPattern))
        XCTAssertEqual(multiA.temperature.map(\.bitPattern), single.temperature.map(\.bitPattern))
        XCTAssertEqual(multiA.u.map(\.bitPattern), single.u.map(\.bitPattern))
        XCTAssertEqual(multiA.v.map(\.bitPattern), single.v.map(\.bitPattern))
        XCTAssertEqual(multiA.w.map(\.bitPattern), single.w.map(\.bitPattern))
    }

    private func meanCenterLuminance(_ frame: HDRFrame) -> Float {
        let cx = frame.width / 2, cy = frame.height / 2
        var sum: Float = 0
        var count = 0
        for y in (cy - 3)...(cy + 3) {
            for x in (cx - 3)...(cx + 3) {
                let p = frame.pixels[y * frame.width + x]
                sum += 0.2126 * p.x + 0.7152 * p.y + 0.0722 * p.z
                count += 1
            }
        }
        return sum / Float(max(1, count))
    }

    private func bitEqual(_ a: HDRFrame, _ b: HDRFrame) -> Bool {
        guard a.width == b.width && a.height == b.height && a.pixels.count == b.pixels.count else { return false }
        for i in a.pixels.indices {
            if a.pixels[i].x.bitPattern != b.pixels[i].x.bitPattern ||
               a.pixels[i].y.bitPattern != b.pixels[i].y.bitPattern ||
               a.pixels[i].z.bitPattern != b.pixels[i].z.bitPattern {
                return false
            }
        }
        return true
    }

    func testZeroRegressionBitIdenticalAndRenderVisibilityOcclusion() throws {
        let settings = try RenderSettings(width: 96, height: 64)
        let cam = Camera(position: D3(0, 1.5, 6), yaw: 0, pitch: 0)

        func makeScene(withSmoke: Bool, withOccluder: Bool, withBackdrop: Bool = true) throws -> RenderScene {
            let game = makeEmptyGame()
            game.camera = cam
            game.environment.sunDirection = normalized(V3(0.4, 0.8, 0.5))
            game.environment.sunColor = V3(5.0, 4.5, 4.0)
            if withBackdrop {
                let wall = Entity(id: "backdrop", mesh: "cube", position: D3(0, 1.5, -6),
                                  scale: V3(20, 14, 0.4), color: V3(0.02, 0.02, 0.03), roughness: 0.95)
                try game.upsert(wall)
            }
            if withSmoke {
                var fog = Entity(id: "fog", mesh: "cube", position: D3(0, 1.5, 0), scale: V3(3.0, 3.0, 3.0))
                fog.smokeVolume = SmokeVolume(
                    resolution: [16, 16, 16], color: V3(0.9, 0.92, 0.95),
                    densityScale: 3.0, ambientDensity: 1.4, noiseAmount: 0.25, noiseScale: 2.5
                )
                try game.upsert(fog)
            }
            if withOccluder {
                let block = Entity(id: "block", mesh: "cube", position: D3(0, 1.5, 3.0),
                                   scale: V3(1.8, 1.8, 0.4), color: V3(0.01, 0.01, 0.01), roughness: 0.95)
                try game.upsert(block)
            }
            return game.scene(indirect: false)
        }

        let emptyA = try makeScene(withSmoke: false, withOccluder: false)
        let emptyB = try makeScene(withSmoke: false, withOccluder: false)
        let smoke = try makeScene(withSmoke: true, withOccluder: false)
        let occluded = try makeScene(withSmoke: true, withOccluder: true)
        let skyOnlySmoke = try makeScene(withSmoke: true, withOccluder: false, withBackdrop: false)
        XCTAssertTrue(emptyA.volumes.isEmpty)
        XCTAssertEqual(smoke.volumes.count, 1)

        // Software raster
        let sw = SoftwareRenderer()
        let swA = sw.render(emptyA, settings: settings)
        let swB = sw.render(emptyB, settings: settings)
        XCTAssertTrue(bitEqual(swA, swB), "Software raster should be bit-identical without volumes")
        let swSmoke = sw.render(smoke, settings: settings)
        let swOcc = sw.render(occluded, settings: settings)
        XCTAssertGreaterThan(meanCenterLuminance(swSmoke), meanCenterLuminance(swA) + 0.08, "Software raster must show smoke")
        XCTAssertLessThan(meanCenterLuminance(swOcc), meanCenterLuminance(swSmoke) * 0.4, "Software raster must occlude smoke")

        // CPU path tracer
        let ray = RayRenderer()
        let rayA = try ray.render(emptyA, settings: settings, samples: 1, bounces: 1)
        let rayB = try ray.render(emptyB, settings: settings, samples: 1, bounces: 1)
        XCTAssertTrue(bitEqual(rayA, rayB), "CPU PT should be bit-identical without volumes")
        let raySmoke = try ray.render(smoke, settings: settings, samples: 2, bounces: 1)
        let rayOcc = try ray.render(occluded, settings: settings, samples: 2, bounces: 1)
        XCTAssertGreaterThan(meanCenterLuminance(raySmoke), meanCenterLuminance(rayA) + 0.05, "CPU PT must show smoke")
        XCTAssertLessThan(meanCenterLuminance(rayOcc), meanCenterLuminance(raySmoke) * 0.4, "CPU PT must occlude smoke")
        let raySkyOnly = try ray.render(skyOnlySmoke, settings: settings, samples: 1, bounces: 1)
        XCTAssertTrue(raySkyOnly.pixels.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })

        #if canImport(MetalKit)
        if let mtl = try? MetalRenderer() {
            let mA = try mtl.render(emptyA, settings: settings)
            let mB = try mtl.render(emptyB, settings: settings)
            XCTAssertTrue(bitEqual(mA, mB), "Metal raster should be bit-identical without volumes")
            let mSmoke = try mtl.render(smoke, settings: settings)
            let mOcc = try mtl.render(occluded, settings: settings)
            XCTAssertGreaterThan(meanCenterLuminance(mSmoke), meanCenterLuminance(mA) + 0.08, "Metal raster must show smoke")
            XCTAssertLessThan(meanCenterLuminance(mOcc), meanCenterLuminance(mSmoke) * 0.4, "Metal raster must occlude smoke")
        }
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported,
           let direct = try? DirectMetalRenderer() {
            let dA = try direct.render(emptyA, settings: settings)
            let dB = try direct.render(emptyB, settings: settings)
            XCTAssertTrue(bitEqual(dA, dB), "Metal 4 raster should be bit-identical without volumes")
            let dSmoke = try direct.render(smoke, settings: settings)
            let dOcc = try direct.render(occluded, settings: settings)
            XCTAssertGreaterThan(meanCenterLuminance(dSmoke), meanCenterLuminance(dA) + 0.08, "Metal 4 raster must show smoke")
            XCTAssertLessThan(meanCenterLuminance(dOcc), meanCenterLuminance(dSmoke) * 0.4, "Metal 4 raster must occlude smoke")
        }
        #endif
        #endif

        #if os(macOS)
        if MetalRayRenderer.isSupported, let mpt = try? MetalRayRenderer() {
            let pA = try mpt.render(emptyA, settings: settings, samples: 1, bounces: 1)
            let pB = try mpt.render(emptyB, settings: settings, samples: 1, bounces: 1)
            XCTAssertTrue(bitEqual(pA, pB), "Metal PT should be bit-identical without volumes")
            let pSmoke = try mpt.render(smoke, settings: settings, samples: 2, bounces: 1)
            let pOcc = try mpt.render(occluded, settings: settings, samples: 2, bounces: 1)
            XCTAssertGreaterThan(meanCenterLuminance(pSmoke), meanCenterLuminance(pA) + 0.05, "Metal PT must show smoke")
            XCTAssertLessThan(meanCenterLuminance(pOcc), meanCenterLuminance(pSmoke) * 0.4, "Metal PT must occlude smoke")
            let pSkyOnly = try mpt.render(skyOnlySmoke, settings: settings, samples: 1, bounces: 1)
            XCTAssertTrue(pSkyOnly.pixels.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        }
        #endif
    }

    func testSmokeVolumeAndAreaLightCoexistAndAttenuate() throws {
        let settings = try RenderSettings(width: 64, height: 48)
        func makeScene(withSmoke: Bool, withMesh: Bool) throws -> RenderScene {
            let game = makeEmptyGame()
            game.camera = Camera(position: D3(0, 1.5, 4), yaw: 0, pitch: 0)
            game.environment.sunDirection = normalized(V3(0.4, 0.8, 0.5))
            game.environment.sunColor = V3(0.05, 0.05, 0.05)
            game.environment.fogDensity = 0
            var light = Entity(id: "softbox", mesh: "cube", position: D3(0, 1.5, -5), hidden: true)
            light.areaLight = AreaLight(
                shape: .rectangle, color: V3(1, 1, 1), intensity: 40,
                width: 6, height: 6, twoSided: true, visibleInCamera: true, castsShadow: true
            )
            try game.upsert(light)
            if withMesh {
                try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -1.0, 0),
                                       scale: V3(12, 0.2, 12), color: V3(0.4, 0.4, 0.4), roughness: 0.7))
            }
            if withSmoke {
                var fog = Entity(id: "smoke", mesh: "cube", position: D3(0, 1.5, 0), scale: V3(4, 4, 2))
                fog.smokeVolume = SmokeVolume(
                    resolution: [8, 8, 8], color: V3(0.02, 0.02, 0.02),
                    densityScale: 4.0, ambientDensity: 2.0, noiseAmount: 0, noiseScale: 1
                )
                try game.upsert(fog)
            }
            return game.scene(indirect: false)
        }

        let clearMesh = try makeScene(withSmoke: false, withMesh: true)
        let hazyMesh = try makeScene(withSmoke: true, withMesh: true)
        let clearSky = try makeScene(withSmoke: false, withMesh: false)
        let hazySky = try makeScene(withSmoke: true, withMesh: false)

        let ray = RayRenderer()
        let cpuClearMesh = try ray.render(clearMesh, settings: settings, samples: 1, bounces: 1)
        let cpuHazyMesh = try ray.render(hazyMesh, settings: settings, samples: 1, bounces: 1)
        XCTAssertLessThan(meanCenterLuminance(cpuHazyMesh), meanCenterLuminance(cpuClearMesh) * 0.25)

        let sw = SoftwareRenderer()
        let swHazy = sw.render(hazyMesh, settings: settings)
        XCTAssertTrue(swHazy.pixels.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })

        #if canImport(MetalKit)
        if let mtl = try? MetalRenderer() {
            let mHazy = try mtl.render(hazyMesh, settings: settings)
            XCTAssertTrue(mHazy.pixels.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        }
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported,
           let direct = try? DirectMetalRenderer() {
            let dHazy = try direct.render(hazyMesh, settings: settings)
            XCTAssertTrue(dHazy.pixels.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        }
        #endif
        #endif

        #if os(macOS)
        if MetalRayRenderer.isSupported, let mpt = try? MetalRayRenderer() {
            let gpuClearMesh = try mpt.render(clearMesh, settings: settings, samples: 1, bounces: 1)
            let gpuHazyMesh = try mpt.render(hazyMesh, settings: settings, samples: 1, bounces: 1)
            XCTAssertLessThan(meanCenterLuminance(gpuHazyMesh), meanCenterLuminance(gpuClearMesh) * 0.25)
            let gpuClearSky = try mpt.render(clearSky, settings: settings, samples: 1, bounces: 1)
            let gpuHazySky = try mpt.render(hazySky, settings: settings, samples: 1, bounces: 1)
            XCTAssertLessThan(meanCenterLuminance(gpuHazySky), meanCenterLuminance(gpuClearSky) * 0.25)
        }
        #endif
    }

    func testReleaseTimingAndOptionalVisualCapture() throws {
        let game = makeEmptyGame()
        game.environment.sunDirection = normalized(V3(-0.35, 0.15, 0.92))
        game.environment.sunColor = V3(0.08, 0.10, 0.18)
        game.environment.fogDensity = 0.0
        game.environment.lights = [
            PointLight(position: D3(0, 0.85, 0.45), color: V3(1.0, 0.46, 0.14), intensity: 22.0, radius: 8.5),
            PointLight(position: D3(-3.2, 4.2, 3.2), color: V3(0.45, 0.62, 1.0), intensity: 14.0, radius: 14.0)
        ]
        var effects = SceneEffects()
        effects.bloom = true
        game.environment.effects = effects
        game.camera = Camera(position: D3(0.1, 2.0, 5.2), yaw: 0, pitch: -0.04)

        try game.upsert(Entity(id: "backdrop", mesh: "cube", position: D3(0, 3.5, -5.5), scale: V3(22, 14, 0.4),
                               color: V3(0.018, 0.022, 0.042), emission: V3(0.008, 0.012, 0.028), roughness: 0.98))
        try game.upsert(Entity(id: "ground", mesh: "cube", position: D3(0, -0.25, 0), scale: V3(18, 0.5, 18),
                               color: V3(0.10, 0.09, 0.08), roughness: 0.95, solid: true))
        try game.upsert(Entity(id: "logA", mesh: "cube", position: D3(-0.18, 0.09, 0.05), scale: V3(0.85, 0.16, 0.18),
                               yaw: 0.45, color: V3(0.09, 0.05, 0.03), roughness: 0.95))
        try game.upsert(Entity(id: "logB", mesh: "cube", position: D3(0.06, 0.11, -0.04), scale: V3(0.82, 0.16, 0.18),
                               yaw: -0.62, color: V3(0.08, 0.045, 0.025), roughness: 0.95))
        try game.upsert(Entity(id: "pillar", mesh: "cube", position: D3(0.95, 1.8, 0.0), scale: V3(0.65, 3.6, 0.65),
                               color: V3(0.32, 0.30, 0.28), roughness: 0.88, solid: true))
        var dom = Entity(id: "fire", mesh: "cube", position: D3(0, 2.0, 0), scale: V3(3.0, 4.0, 3.0))
        dom.smokeVolume = SmokeVolume(
            resolution: [48, 64, 48], kind: .fireAndSmoke,
            buoyancy: 3.8, smokeWeight: 0.10, vorticity: 11.5,
            dissolve: 0.24, cooling: 4.8, burnRate: 5.5, heatRelease: 2.0, sootYield: 3.4,
            pressureIterations: 32, openBounds: true, closedFloor: true,
            color: V3(0.42, 0.44, 0.50), densityScale: 5.2, anisotropy: 0.35,
            emissionStrength: 12.0, temperatureRange: [850, 2900], stepSize: 0.75
        )
        try game.upsert(dom)
        var em = Entity(id: "source", mesh: "sphere", position: D3(-0.08, 0.34, 0), scale: V3(0.95, 0.42, 0.95), hidden: true)
        em.smokeEmitter = SmokeEmitter(shape: .sphere, density: 0.9, temperature: 1.35, fuel: 1.15,
                                       velocity: V3(0.08, 1.5, 0), noise: 0.75, rate: 22.0)
        try game.upsert(em)
        var turb = Entity(id: "turb", mesh: "cube", position: D3(0, 1.8, 0), hidden: true)
        turb.forceField = ForceField(kind: .turbulence, strength: 1.8, noiseFrequency: 1.6, noiseSpeed: 1.3, seed: 7)
        try game.upsert(turb)

        // Warmup 10 ticks, then measure average tick cost.
        game.step(ticks: 10)
        let visualDir = ProcessInfo.processInfo.environment["MERIDIAN_SMOKE_VISUAL_DIR"]
        let measureTicks = visualDir != nil ? 80 : 5
        let t0 = Date()
        game.step(ticks: measureTicks)
        let stepMs = Date().timeIntervalSince(t0) * 1000.0 / Double(measureTicks)
        print(String(format: "[SmokeBench] 48x64x48 1-tick step: %.2f ms (avg over %d ticks)", stepMs, measureTicks))

        let settings = try RenderSettings(width: 512, height: 384)
        let scene = game.scene(indirect: false)
        let sw = SoftwareRenderer()
        let swStart = Date()
        let swFrame = sw.render(scene, settings: settings)
        let swMs = Date().timeIntervalSince(swStart) * 1000.0
        print(String(format: "[SmokeBench] 512x384 Software raster: %.2f ms", swMs))

        #if canImport(MetalKit)
        var metalFrame: HDRFrame?
        if let mtl = try? MetalRenderer() {
            _ = try mtl.render(scene, settings: settings) // warmup pipeline
            let mStart = Date()
            metalFrame = try mtl.render(scene, settings: settings)
            let mMs = Date().timeIntervalSince(mStart) * 1000.0
            print(String(format: "[SmokeBench] 512x384 Metal raster: %.2f ms", mMs))
        }
        #endif

        guard let outPath = visualDir, !outPath.isEmpty else { return }
        let outURL = URL(fileURLWithPath: outPath, isDirectory: true)
        try swFrame.png(settings: settings).write(to: outURL.appendingPathComponent("campfire_software.png"))
        #if canImport(MetalKit)
        if let metalFrame {
            try metalFrame.png(settings: settings).write(to: outURL.appendingPathComponent("campfire_metal.png"))
        }
        #endif
        #if os(macOS)
        if MetalRayRenderer.isSupported, let mpt = try? MetalRayRenderer() {
            let ptFrame = try mpt.render(scene, settings: settings, samples: 16, bounces: 2)
            try ptFrame.png(settings: settings).write(to: outURL.appendingPathComponent("campfire_metal_pt.png"))
        }
        #endif

        // 2. Wind-blown smoke plume (calm vs wind).
        func renderPlume(withWind: Bool, filename: String) throws {
            let g = makeEmptyGame()
            g.environment.sunDirection = normalized(V3(0.5, 0.75, 0.45))
            g.environment.sunColor = V3(5.5, 4.8, 4.0)
            g.camera = Camera(position: D3(0.2, 2.0, 5.2), yaw: 0, pitch: -0.04)
            try g.upsert(Entity(id: "backdrop", mesh: "cube", position: D3(0.4, 3.5, -5.5), scale: V3(26, 14, 0.4),
                                color: V3(0.03, 0.05, 0.09), roughness: 0.95))
            try g.upsert(Entity(id: "ground", mesh: "cube", position: D3(0, -0.25, 0), scale: V3(24, 0.5, 24),
                                color: V3(0.14, 0.15, 0.17), roughness: 0.9, solid: true))
            var d = Entity(id: "plume", mesh: "cube", position: D3(0.4, 2.0, 0), scale: V3(5.2, 4.0, 3.0))
            d.smokeVolume = SmokeVolume(
                resolution: [52, 40, 30], kind: .smoke,
                buoyancy: 3.6, smokeWeight: 0.08, vorticity: 14.0,
                dissolve: 0.14, cooling: 0.75, pressureIterations: 32,
                color: V3(0.90, 0.91, 0.93), densityScale: 5.0, anisotropy: 0.35, emissionStrength: 0
            )
            try g.upsert(d)
            var s = Entity(id: "vent", mesh: "cube", position: D3(-1.0, 0.35, 0), scale: V3(0.75, 0.35, 0.75), hidden: true)
            s.smokeEmitter = SmokeEmitter(shape: .cylinder, density: 2.6, temperature: 2.6,
                                          velocity: V3(0, 1.9, 0), noise: 0.75, rate: 20.0)
            try g.upsert(s)
            if withWind {
                var w = Entity(id: "wind", mesh: "cube", position: D3(0, 2, 0), yaw: .pi * 0.5, hidden: true)
                w.forceField = ForceField(kind: .wind, strength: 3.4, falloff: .none, shape: .infinite)
                try g.upsert(w)
            }
            g.step(ticks: 115)
            let sc = g.scene(indirect: false)
            #if canImport(MetalKit)
            if let mtl = try? MetalRenderer() {
                let f = try mtl.render(sc, settings: settings)
                try f.png(settings: settings).write(to: outURL.appendingPathComponent(filename))
                return
            }
            #endif
            let f = sw.render(sc, settings: settings)
            try f.png(settings: settings).write(to: outURL.appendingPathComponent(filename))
        }
        try renderPlume(withWind: false, filename: "plume_calm.png")
        try renderPlume(withWind: true, filename: "plume_wind.png")

        // 3. Static heterogeneous fog box with a solid pillar passing through the middle.
        let fg = makeEmptyGame()
        fg.environment.sunDirection = normalized(V3(0.55, 0.65, 0.52))
        fg.environment.sunColor = V3(5.2, 4.6, 3.8)
        fg.camera = Camera(position: D3(1.8, 2.2, 6.2), yaw: -0.27, pitch: -0.1)
        try fg.upsert(Entity(id: "ground", mesh: "cube", position: D3(0, -0.25, 0), scale: V3(20, 0.5, 20),
                             color: V3(0.16, 0.17, 0.19), roughness: 0.9, solid: true))
        try fg.upsert(Entity(id: "pillar", mesh: "cube", position: D3(0, 2.0, 0), scale: V3(0.7, 4.0, 0.7),
                             color: V3(0.65, 0.28, 0.18), roughness: 0.6, solid: true))
        try fg.upsert(Entity(id: "frontPillar", mesh: "cube", position: D3(-1.3, 1.5, 2.8), scale: V3(0.5, 3.0, 0.5),
                             color: V3(0.22, 0.42, 0.72), roughness: 0.5, solid: true))
        var fogBox = Entity(id: "fog", mesh: "cube", position: D3(0, 1.5, 0), scale: V3(4.2, 2.8, 4.2))
        fogBox.smokeVolume = SmokeVolume(
            resolution: [24, 24, 24], kind: .smoke,
            color: V3(0.76, 0.80, 0.86), densityScale: 1.15, anisotropy: 0.45, emissionStrength: 0,
            stepSize: 0.5, ambientDensity: 0.55, noiseAmount: 0.9, noiseScale: 3.5
        )
        try fg.upsert(fogBox)
        let fScene = fg.scene(indirect: false)
        #if canImport(MetalKit)
        if let mtl = try? MetalRenderer() {
            let f = try mtl.render(fScene, settings: settings)
            try f.png(settings: settings).write(to: outURL.appendingPathComponent("static_fog_metal.png"))
        }
        #endif
        let fSw = sw.render(fScene, settings: settings)
        try fSw.png(settings: settings).write(to: outURL.appendingPathComponent("static_fog_software.png"))
    }
}
